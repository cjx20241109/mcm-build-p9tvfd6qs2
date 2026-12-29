import SwiftUI
import UIKit
import Foundation

// MARK: - 纯 UI 数据（全部内容来自服务端）

struct XQMsg: Identifiable, Codable, Equatable {
    let id: String
    let kind: String
    let text: String
    let url: String?
    let ts: Double
}

struct XQStatusStep: Identifiable, Equatable {
    let id = UUID()
    let t: Double
    let name: String
    let detail: String
}

struct XQSSEClient: NSObject, URLSessionDataDelegate {
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var cont: AsyncThrowingStream<String, Error>.Continuation?
    private var buf = Data()
    private var finished = false
    private let lock = NSLock()

    func stream(_ req: URLRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { c in
            lock.lock()
            if let old = cont { finished = true; cont = nil; lock.unlock(); old.finish() }
            else { lock.unlock() }
            finished = false
            cont = c
            c.onTermination = { [weak self] _ in
                guard let self = self else { return }
                self.lock.lock()
                let t = self.task
                self.task = nil
                self.cont = nil
                self.finished = true
                self.lock.unlock()
                t?.cancel()
            }
            lock.unlock()
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 120
            cfg.timeoutIntervalForResource = 600
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
            let t = s.dataTask(with: req)
            lock.lock(); session = s; task = t; lock.unlock()
            t.resume()
        }
    }

    private func takeCont() -> AsyncThrowingStream<String, Error>.Continuation? {
        lock.lock()
        guard !finished else { lock.unlock(); return nil }
        let c = cont
        lock.unlock()
        return c
    }

    private func finish(_ e: Error?) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let c = cont
        cont = nil
        let t = task
        task = nil
        session = nil
        lock.unlock()
        t?.cancel()
        if let e = e { c?.finish(throwing: e) } else { c?.finish() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); buf.append(data)
        var lines: [String] = []
        while let idx = buf.firstIndex(of: 10) {
            let part = buf.prefix(upTo: idx)
            lines.append(String(data: part, encoding: .utf8) ?? "")
            buf.removeSubrange(buf.startIndex...idx)
        }
        lock.unlock()
        let c = takeCont()
        for ln in lines { c?.yield(ln) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let e = error, (e as NSError).code != NSURLErrorCancelled {
            finish(e)
        } else {
            finish(nil)
        }
    }

    func cancel() {
        finish(nil)
    }
}

@MainActor
final class XQAIChatStore: ObservableObject {
    @Published var messages: [XQMsg] = []
    @Published var sending = false
    @Published var statusText = "正在准备请求"
    @Published var statusDetail = ""
    @Published var statusElapsed: Double = 0
    @Published var statusSteps = 0
    @Published var statusLog: [XQStatusStep] = []
    @Published var streamText = ""
    @Published var showStatusDetail = false

    private let storeKey = "xq.ai.chat.history.v2"
    private let seenKey = "xq.ai.inbox.seen.v1"
    private var seenInbox: Set<String> = []
    private var activeClient: XQSSEClient?
    private var inboxClient: XQSSEClient?
    private var generation = 0
    private var lastUI = 0.0

    init() {
        load()
        seenInbox = Set(UserDefaults.standard.stringArray(forKey: seenKey) ?? [])
    }

    /// inbox 事件按 eid 去重：服务端重连补发也不重复显示人工回复 / 通知。
    private func markInbox(_ eid: String?) -> Bool {
        guard let e = eid, !e.isEmpty else { return true }
        if seenInbox.contains(e) { return false }
        seenInbox.insert(e)
        if seenInbox.count > 500 { seenInbox = Set(Array(seenInbox).suffix(300)) }
        UserDefaults.standard.set(Array(seenInbox), forKey: seenKey)
        return true
    }

    private func load() {
        guard let d = UserDefaults.standard.data(forKey: storeKey),
              let arr = try? JSONDecoder().decode([XQMsg].self, from: d) else { return }
        messages = Array(arr.suffix(100))
    }

    private func persist() {
        let capped = Array(messages.suffix(100))
        if let d = try? JSONEncoder().encode(capped) {
            UserDefaults.standard.set(d, forKey: storeKey)
        }
    }

    func clear() {
        messages = []
        persist()
    }

    func append(_ m: XQMsg) {
        messages.append(m)
        if messages.count > 100 { messages = Array(messages.suffix(100)) }
        persist()
    }

    func stop() {
        generation += 1
        activeClient?.cancel()
        activeClient = nil
        sending = false
        streamText = ""
        statusLog = []
        XQAIChatStore.postStop()
        Task {
            await XQAIChatStore.postJSON("/api/ai/stop", body: [:])
        }
    }

    func startInbox(uid: String) {
        inboxClient?.cancel()
        let client = XQSSEClient()
        inboxClient = client
        let req = XQAIChatStore.request("/api/console/inbox", uid: uid, stream: true)
        Task { [weak self] in
            guard let self = self else { return }
            do {
                for try await line in client.stream(req) {
                    let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard s.hasPrefix("data: ") else { continue }
                    let js = String(s.dropFirst(6))
                    guard let d = js.data(using: .utf8),
                          let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                          let typ = o["type"] as? String else { continue }
                    await MainActor.run { self.handleInbox(typ, o) }
                }
            } catch {
                // 网络抖动后自动重连
            }
            await MainActor.run {
                if self.inboxClient === client {
                    self.startInbox(uid: uid)
                }
            }
        }
    }

    private func handleInbox(_ typ: String, _ o: [String: Any]) {
        guard markInbox(o["eid"] as? String) else { return }
        switch typ {
        case "hello":
            if let n = o["notice"] as? [String: Any], let text = n["text"] as? String, !text.isEmpty {
                append(XQMsg(id: UUID().uuidString, kind: "notice", text: text, url: nil,
                             ts: Date().timeIntervalSince1970))
                if let nid = n["id"] {
                    Task { await XQAIChatStore.postJSON("/api/console/ack", body: ["id": nid]) }
                }
            }
        case "reply":
            let text = (o["text"] as? String) ?? ""
            if !text.isEmpty {
                interruptForManual()
                append(XQMsg(id: UUID().uuidString, kind: "manual", text: text, url: nil,
                             ts: Date().timeIntervalSince1970))
            }
        case "file":
            let name = (o["name"] as? String) ?? "文件"
            let size = (o["size"] as? Int) ?? 0
            let token = (o["token"] as? String) ?? ""
            let url = XQAIChatStore.absolute("/api/console/file/" + token)
            interruptForManual()
            append(XQMsg(id: UUID().uuidString, kind: "file",
                         text: "\(name)（\(size) B）", url: url,
                         ts: Date().timeIntervalSince1970))
        case "notice":
            let text = (o["text"] as? String) ?? ""
            if !text.isEmpty {
                append(XQMsg(id: UUID().uuidString, kind: "notice", text: text, url: nil,
                             ts: Date().timeIntervalSince1970))
                if let nid = o["id"] {
                    Task { await XQAIChatStore.postJSON("/api/console/ack", body: ["id": nid]) }
                }
            }
        case "ban":
            interruptForManual()
            append(XQMsg(id: UUID().uuidString, kind: "ban", text: "该账号已被限制使用。", url: nil,
                         ts: Date().timeIntervalSince1970))
        case "pause":
            append(XQMsg(id: UUID().uuidString, kind: "notice",
                         text: (o["message"] as? String) ?? "AI 暂时维护中，请稍后再试。",
                         url: nil, ts: Date().timeIntervalSince1970))
        default:
            break
        }
    }

    private func interruptForManual() {
        if sending { stopSilently() }
    }

    private func stopSilently() {
        generation += 1
        activeClient?.cancel()
        activeClient = nil
        sending = false
        streamText = ""
        statusLog = []
    }

    func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !sending else { return }
        append(XQMsg(id: UUID().uuidString, kind: "user", text: t, url: nil,
                     ts: Date().timeIntervalSince1970))
        let history = Array(messages.suffix(20)).map { m -> [String: String] in
            ["role": (m.kind == "user" ? "user" : "assistant"), "content": m.text]
        }
        generation += 1
        let myGen = generation
        sending = true
        streamText = ""
        statusText = "正在准备请求"
        statusDetail = "建立上游连接"
        statusElapsed = 0
        statusSteps = 0
        statusLog = []
        showStatusDetail = false
        let client = XQSSEClient()
        activeClient = client
        let body: [String: Any] = ["messages": history, "stream": true]
        let req = XQAIChatStore.request("/api/ai/chat", body: body, stream: true)
        let began = Date()
        Task { [weak self] in
            guard let self = self else { return }
            var answer = ""
            do {
                for try await line in client.stream(req) {
                    let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if s.isEmpty { continue }
                    if s.hasPrefix(": xq_status ") {
                        let js = String(s.dropFirst(12))
                        if let d = js.data(using: .utf8),
                           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                            let elapsed = (o["elapsed"] as? Double) ?? Date().timeIntervalSince(began)
                            let steps = (o["steps"] as? Int) ?? 0
                            let cur = (o["current"] as? String) ?? "正在执行"
                            let det = (o["detail"] as? String) ?? ""
                            await MainActor.run {
                                guard myGen == self.generation else { return }
                                self.statusElapsed = elapsed
                                self.statusSteps = steps
                                self.statusText = cur
                                self.statusDetail = det
                                if !self.statusLog.contains(where: { $0.name == cur && $0.detail == det }) {
                                    self.statusLog.append(XQStatusStep(t: elapsed, name: cur, detail: det))
                                }
                            }
                        }
                        continue
                    }
                    guard s.hasPrefix("data: ") else { continue }
                    let js = String(s.dropFirst(6))
                    if js == "[DONE]" { break }
                    guard let d = js.data(using: .utf8),
                          let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                          let ch = (o["choices"] as? [[String: Any]])?.first,
                          let delta = (ch["delta"] as? [String: Any])?["content"] as? String,
                          !delta.isEmpty else { continue }
                    answer += delta
                    let now = Date().timeIntervalSince1970
                    if now - self.lastUI > 0.08 {
                        self.lastUI = now
                        await MainActor.run {
                            guard myGen == self.generation else { return }
                            self.streamText = answer
                        }
                    }
                }
            } catch {
                // 网络异常：不造本地假回复
            }
            await MainActor.run {
                guard myGen == self.generation else { return }
                if !answer.isEmpty {
                    self.append(XQMsg(id: UUID().uuidString, kind: "ai", text: answer, url: nil,
                                      ts: Date().timeIntervalSince1970))
                }
                self.sending = false
                self.streamText = ""
                self.statusLog = []
                self.activeClient = nil
            }
        }
    }

    nonisolated static func validServer(_ s: String) -> String? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasSuffix("/") { t = String(t.dropLast()) }
        if let u = URL(string: t), (u.scheme == "https" || u.scheme == "http"),
           let h = u.host, !h.isEmpty { return t }
        return nil
    }

    /// 服务端 /api/client 下发 ai_server 即可整体迁移 AI 链路，永不重打包。
    nonisolated static func refreshAIServer() async {
        let u = baseURL().appendingPathComponent("/api/client")
        var req = URLRequest(url: u)
        req.httpMethod = "GET"
        req.timeoutInterval = 8
        do {
            let (d, r) = try await URLSession.shared.data(for: req)
            guard (r as? HTTPURLResponse)?.statusCode == 200,
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            let v = (o["ai_server"] as? String) ?? ""
            if let ok = validServer(v) {
                UserDefaults.standard.set(ok, forKey: "xq.ai.server")
            } else if v.isEmpty {
                UserDefaults.standard.removeObject(forKey: "xq.ai.server")
            }
        } catch { /* 沿用上次成功地址 */ }
    }

    nonisolated static func baseURL() -> URL {
        let cloud = UserDefaults.standard.string(forKey: "xq.ai.server") ?? ""
        let saved = UserDefaults.standard.string(forKey: "xq.server") ?? ""
        for s in [cloud, saved, XQInjectService.defaultServer, XQInjectService.fallbackServer] {
            guard let t = validServer(s), let u = URL(string: t) else { continue }
            return u
        }
        return URL(string: XQInjectService.defaultServer)!
    }

    nonisolated static func absolute(_ path: String) -> String {
        baseURL().appendingPathComponent(path).absoluteString
    }

    nonisolated static func request(_ path: String, body: [String: Any]? = nil,
                        uid: String = XQInjectService.deviceUID,
                        stream: Bool = false) -> URLRequest {
        var req = URLRequest(url: baseURL().appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(uid, forHTTPHeaderField: "X-XQ-UID")
        if let tk = XQAuthStore.read(XQAuthStore.accountToken), !tk.isEmpty {
            req.setValue(tk, forHTTPHeaderField: "X-XQ-Access")
        }
        if stream { req.setValue("text/event-stream", forHTTPHeaderField: "Accept") }
        if let b = body { req.httpBody = try? JSONSerialization.data(withJSONObject: b) }
        return req
    }

    nonisolated static func postStop() {
        var req = request("/api/ai/stop", body: [:])
        req.httpMethod = "POST"
        URLSession.shared.dataTask(with: req).resume()
    }

    @discardableResult
    nonisolated static func postJSON(_ path: String, body: [String: Any]) async -> [String: Any] {
        let req = request(path, body: body)
        do {
            let (d, _) = try await URLSession.shared.data(for: req)
            return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        } catch {
            return [:]
        }
    }
}

struct XQAIChatView: View {
    @StateObject private var store = XQAIChatStore()
    @AppStorage("xq.ai.userName") private var userName: String = ""
    @State private var nameDraft = ""
    @State private var draft = ""
    @State private var showName = false
    @State private var showPicker = false
    @State private var attachment: (name: String, text: String, url: String)? = nil
    @State private var uploadHint = ""
    @FocusState private var focused: Bool

    private let accent = Color(red: 0.18, green: 0.49, blue: 0.96)
    private let green = Color(red: 0.07, green: 0.66, blue: 0.42)
    private let purple = Color(red: 0.54, green: 0.36, blue: 0.96)
    private let amber = Color(red: 0.90, green: 0.61, blue: 0.08)
    private let red = Color(red: 0.90, green: 0.28, blue: 0.30)

    var body: some View {
        Group {
            if userName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                onboarding
            } else {
                mainView
            }
        }
        .navigationTitle("小秋 AI")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showName) { nameSheet }
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.data],
                      allowsMultipleSelection: false) { res in
            if case .success(let urls) = res, let u = urls.first { pickFile(u) }
        }
        .task {
            await XQAIChatStore.refreshAIServer()
            if !userName.isEmpty {
                store.startInbox(uid: XQInjectService.deviceUID)
                _ = await XQAIChatStore.postJSON("/api/console/register",
                                                body: ["name": userName])
            }
        }
    }

    private var onboarding: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "sparkles").font(.system(size: 38, weight: .bold)).foregroundColor(accent)
            Text("小秋 AI").font(.system(size: 22, weight: .heavy))
            Text("先给自己起个名字，后台点名字就能看到你的对话")
                .font(.system(size: 13)).foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            TextField("输入你的名字", text: $nameDraft)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 280)
                .submitLabel(.done)
                .onSubmit { saveName() }
            Button("进入") { saveName() }
                .buttonStyle(.borderedProminent).tint(accent)
                .disabled(nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Spacer()
        }
        .padding(24)
    }

    private var nameSheet: some View {
        VStack(spacing: 16) {
            Text("修改名字").font(.headline)
            TextField("输入你的名字", text: $nameDraft).textFieldStyle(.roundedBorder)
            HStack {
                Button("取消") { showName = false }
                Button("保存") { saveName(); showName = false }
                    .buttonStyle(.borderedProminent).tint(accent)
            }
        }
        .padding(24)
    }

    private func saveName() {
        let n = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        userName = n
        Task {
            await XQAIChatStore.refreshAIServer()
            await MainActor.run { store.startInbox(uid: XQInjectService.deviceUID) }
            _ = await XQAIChatStore.postJSON("/api/console/register", body: ["name": n])
        }
    }

    private var mainView: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(store.messages) { m in bubble(m).id(m.id) }
                        if store.sending {
                            statusCard.id("__status__")
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: store.messages.count) { _ in
                    proxy.scrollTo(store.messages.last?.id ?? "__status__", anchor: .bottom)
                }
                .onTapGesture { focused = false }
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button { nameDraft = userName; showName = true } label: {
                    HStack(spacing: 4) {
                        Circle().fill(accent).frame(width: 18, height: 18)
                            .overlay(Text(String(userName.prefix(1))).font(.system(size: 10, weight: .bold)).foregroundColor(.white))
                        Text(userName).font(.system(size: 12, weight: .semibold))
                    }
                }.buttonStyle(.plain)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("清空") { store.clear() }
                    .font(.system(size: 13))
                    .disabled(store.messages.isEmpty || store.sending)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
    }

    private func bubble(_ m: XQMsg) -> some View {
        HStack(alignment: .bottom, spacing: 6) {
            if m.kind == "user" { Spacer(minLength: 44) }
            VStack(alignment: m.kind == "user" ? .trailing : .leading, spacing: 5) {
                if m.kind == "user" {
                    Text(m.text).font(.system(size: 14)).foregroundColor(.white)
                        .padding(.horizontal, 13).padding(.vertical, 10)
                        .background(accent)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else {
                    let (col, label) = style(m.kind)
                    HStack(spacing: 4) {
                        Circle().fill(col).frame(width: 6, height: 6)
                        Text(label).font(.system(size: 10, weight: .bold)).foregroundColor(col)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(m.text).font(.system(size: 14)).foregroundColor(.primary)
                        if let u = m.url, !u.isEmpty, let link = URL(string: u) {
                            Link("下载文件", destination: link)
                                .font(.system(size: 13, weight: .semibold)).foregroundColor(purple)
                        }
                    }
                    .padding(.horizontal, 13).padding(.vertical, 10)
                    .background(Color(.secondarySystemGroupedBackground))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(col.opacity(0.45), lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            if m.kind != "user" { Spacer(minLength: 44) }
        }
    }

    private func style(_ kind: String) -> (Color, String) {
        switch kind {
        case "manual": return (green, "人工回复")
        case "file": return (purple, "文件")
        case "notice": return (amber, "通知")
        case "ban", "paused": return (red, "系统通知")
        default: return (accent, "AI")
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("💭 思考中…").font(.system(size: 15, weight: .bold))
                Spacer()
            }
            Text("已运行 \(Int(store.statusElapsed)) 秒 · 已完成 \(store.statusSteps) 步")
                .font(.system(size: 13)).foregroundColor(.secondary)
            Text(store.statusText + (store.statusDetail.isEmpty ? "" : " · " + store.statusDetail))
                .font(.system(size: 13)).foregroundColor(.primary)
            if !store.streamText.isEmpty {
                Text(store.streamText)
                    .font(.system(size: 13)).foregroundColor(.secondary)
                    .lineLimit(3)
            }
            if store.showStatusDetail && !store.statusLog.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(store.statusLog) { s in
                        HStack(alignment: .top, spacing: 6) {
                            Text(String(format: "%.1fs", s.t)).font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(s.name).font(.system(size: 12, weight: .semibold))
                                if !s.detail.isEmpty {
                                    Text(s.detail).font(.system(size: 11)).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
                .padding(10)
                .background(Color(.tertiarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            HStack(spacing: 10) {
                Button {
                    withAnimation { store.showStatusDetail.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Text("💭").font(.system(size: 14))
                        Text("思考中").font(.system(size: 13, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(Color(.tertiarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }.buttonStyle(.plain)
                Button {
                    store.stop()
                } label: {
                    HStack(spacing: 5) {
                        Text("🛑").font(.system(size: 14))
                        Text("停止").font(.system(size: 13, weight: .semibold)).foregroundColor(.white)
                    }
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(red)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }.buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var composer: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.5)
            if let att = attachment {
                HStack(spacing: 8) {
                    Image(systemName: "paperclip").font(.system(size: 12)).foregroundColor(purple)
                    Text(att.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Spacer()
                    Button { attachment = nil } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                    }.buttonStyle(.plain)
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
            }
            if !uploadHint.isEmpty {
                Text(uploadHint).font(.system(size: 11)).foregroundColor(.secondary)
                    .padding(.horizontal, 14)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button { showPicker = true } label: {
                    Image(systemName: "paperclip").font(.system(size: 17, weight: .semibold))
                        .foregroundColor(accent).frame(width: 34, height: 34)
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(Circle())
                }.buttonStyle(.plain)
                TextField("", text: $draft, axis: .vertical)
                    .lineLimit(1...4).focused($focused)
                    .font(.system(size: 14))
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                Button { sendNow() } label: {
                    ZStack {
                        Circle().fill(accent).frame(width: 42, height: 42)
                        Image(systemName: "arrow.up").font(.system(size: 17, weight: .heavy)).foregroundColor(.white)
                    }
                }.buttonStyle(.plain)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.sending)
                .opacity(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.sending ? 0.45 : 1)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .background(.bar)
    }

    private func sendNow() {
        var text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let att = attachment {
            let body = att.text.isEmpty ? "" : ("\n" + att.text)
            text = "\(text)\n[附件：\(att.name)\(att.url.isEmpty ? "" : " \(att.url)")]\(body)"
                .trimmingCharacters(in: .whitespacesAndNewlines)
            attachment = nil
        }
        guard !text.isEmpty else { return }
        draft = ""
        focused = false
        store.send(text)
    }

    private func pickFile(_ url: URL) {
        let did = url.startAccessingSecurityScopedResource()
        Task.detached(priority: .userInitiated) {
            defer { if did { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url), data.count <= (20 << 20) else {
                await MainActor.run { uploadHint = "读取失败或超过 20MB" }
                return
            }
            let name = url.lastPathComponent
            var req = XQAIChatStore.request("/api/ai/upload", body: [
                "name": name, "b64": data.base64EncodedString()
            ])
            req.timeoutInterval = 60
            do {
                let (rd, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    await MainActor.run { uploadHint = "上传失败" }
                    return
                }
                let o = (try? JSONSerialization.jsonObject(with: rd) as? [String: Any]) ?? [:]
                let txt = (o["text"] as? String) ?? ""
                let rel = (o["url"] as? String) ?? ""
                await MainActor.run {
                    attachment = (name, txt, rel.isEmpty ? "" : XQAIChatStore.absolute(rel))
                    uploadHint = ""
                }
            } catch {
                await MainActor.run { uploadHint = "上传失败" }
            }
        }
    }
}
