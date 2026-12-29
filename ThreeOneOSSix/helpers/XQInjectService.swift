import Foundation
import Darwin
import CryptoKit
import Security
import Compression

// MARK: - Server models

struct XQProp: Codable {
    let name: String
    let type: String
    let value: String
}

struct XQPreset: Codable, Identifiable {
    let id: String
    let page: String?
    let name: String
    let desc: String?
    let hidden: Bool?
    let color: Int?
    let bundle: [String]?
    let props: [XQProp]?
    let tune: String?
}

struct XQColor: Codable, Identifiable {
    let id: Int
    let name: String
    let rgba: String?
}

struct XQLibItem: Codable, Identifiable {
    let id: String
    let name: String?
    let gamever: String?
    let badge: String?
    let size: Int64?
    let sha256: String?
}

struct XQAuth: Codable {
    let required: Bool?
    let authorized: Bool?
    let expire: Double?
    let hint: String?
}

/// 服务端 client.json 里的 ai 字段（可选）：配了就走 OpenAI 兼容接口，没配就本地兜底回复
struct XQClientAIConfig: Codable {
    let enabled: Bool?
    let endpoint: String?
    let apiKey: String?
    let model: String?
    let system: String?

    enum CodingKeys: String, CodingKey {
        case enabled, endpoint, model, system
        case apiKey = "api_key"
    }
}

struct XQClientConfig: Codable {
    let presets: [XQPreset]?
    let colors: [XQColor]?
    let library: [XQLibItem]?
    let configs: [String]?
    let myConfigs: [String]?
    let title: String?
    let announce: String?
    let auth: XQAuth?
    let ai: XQClientAIConfig?

    enum CodingKeys: String, CodingKey {
        case presets, colors, library, configs, title, announce, auth, ai
        case myConfigs = "my_configs"
    }
}

struct XQJobResult: Codable {
    let status: String?
    let download: String?
    let error: String?
    let size: Int?
    let sha256: String?
    let elapsed: Double?
    let downloadName: String?

    enum CodingKeys: String, CodingKey {
        case status, download, error, size, sha256, elapsed
        case downloadName = "download_name"
    }
}

enum XQInjectError: LocalizedError {
    case badServer
    case noAccess
    case noGamePak
    case serverError(String)
    case downloadFailed(String)
    case replaceFailed(String)

    var errorDescription: String? {
        switch self {
        case .badServer: return "服务器地址无效"
        case .noAccess: return "文件权限未就绪，请重开 App 或稍后点「重新检测」"
        case .noGamePak: return "没找到游戏 pak。请先打开一次和平精英让它下载资源，再点注入"
        case .serverError(let s): return "服务器：\(s)"
        case .downloadFailed(let s): return "下载失败：\(s)"
        case .replaceFailed(let s): return "写入游戏目录失败：\(s)"
        }
    }
}

// MARK: - Keychain（设备 uid 与通行令牌只放 Keychain，重装/清数据不换、不被 iCloud 备份带走）

enum XQAuthStore {
    private static let service = "com.apple.mobile.MobileHouseArrest.xq-auth"
    static let accountUID = "device-uid"
    static let accountToken = "access-token"

    static func read(_ account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let d = out as? Data,
              let s = String(data: d, encoding: .utf8), !s.isEmpty else { return nil }
        return s
    }

    static func write(_ account: String, _ value: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        if SecItemUpdate(base as CFDictionary, attrs as CFDictionary) == errSecSuccess { return }
        var add = base
        attrs.forEach { add[$0.key] = $0.value }
        _ = SecItemAdd(add as CFDictionary, nil)
    }

    static func delete(_ account: String) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        _ = SecItemDelete(q as CFDictionary)
    }
}

// MARK: - One-tap inject service

struct XQLocalPak: Identifiable {
    let id: String
    let url: URL
    let name: String
    let sizeMB: Double
    let hasAUG: Bool
    let guns: [String]        // 命中的枪械蓝图（自动枪械功能 ELF 支持的全部枪械）
    let coreFlags: [String]   // 命中哪些核心资源（BattleItem / BP_PlayerPawn / Item / DeadlistAndBox）
    let kind: String          // pak / enc 分块 / obb / 其他文件
    let blocks: Int           // 真解包（zlib 分块解压）成功的块数
    let skinCount: Int        // 包内 BP_ 皮肤蓝图条目数（皮肤资源包，不算可改枪械）

    /// 来源标签：只扫 Paks 目录时为 Paks；扩展范围时区分游戏 Documents / 游戏本体 .app
    var sourceLabel: String {
        let p = url.path
        if p.contains("/Saved/Paks/") { return "Paks" }
        if p.contains("/Bundle/Application/") { return "游戏本体 .app" }
        return "游戏 Documents"
    }
}

final class XQInjectService: ObservableObject {
    static let defaultServer = "https://xn--h6qv61a.icu"
    static let fallbackServer = "https://xn--h6qv61a.icu"
    static let scanServer = "https://xn--h6qv61a.icu/scan"
    static let scanKey = "XQSCANKEY000000000000000000000000000000000000000"

    @Published var server: String = {
        let saved = UserDefaults.standard.string(forKey: "xq.server") ?? ""
        return saved.isEmpty ? defaultServer : saved
    }() {
        didSet { UserDefaults.standard.set(server, forKey: "xq.server") }
    }
    @Published var busy = false
    @Published var originBusy = false
    @Published var originStatus = "点右侧可把本机原版保存到服务器"
    @Published var deviceGameVer = ""
    @Published var localPakScanBusy = false
    @Published var localPakScanStatus = ""
    @Published var localPaks: [XQLocalPak] = []
    @Published var localPakShowAll = false       // 默认只显示自动定位到的 AUG 命中项
    @Published var localPakLocated: XQLocalPak?  // 扫完自动定位到的 AUG 原版
    @Published var localPakAutoUpload = false    // 是否已自动开始上传定位到的包
    @Published var localPakExtended = false      // 默认只扫 Paks 目录；true 才扩到游戏 Documents 与游戏本体 .app
    @Published var localPakDeep = false          // false=每个文件 8 秒/5000 块上限；true=彻底解包（60 秒/30 万块，不限体积）
    private var originSyncRetryable = false   // 本次同步是否只是「网络没连上」（是的话自动同步不记账，回前台会再试）
    @Published var configBusy = false
    @Published var configStatus = ""
    @Published var statusText = "就绪"
    @Published var logLines: [String] = []
    @Published var clientConfig: XQClientConfig?
    @Published var lastTargetPath = ""

    // 授权（免费期服务端 required=false 自动放行；收费后云端把 required 改 true 即弹卡密框）
    @Published var authRequired = false
    @Published var authorized = false
    @Published var authHint = "输入卡密解锁"
    @Published var accessBusy = false
    private var accessToken: String = XQInjectService.loadStoredToken()
    private var accessExpire: Double = UserDefaults.standard.double(forKey: "xq.tokenExpire")

    /// 令牌优先读 Keychain；老版本存在 UserDefaults 的令牌自动迁移进 Keychain 后删除
    private static func loadStoredToken() -> String {
        if let t = XQAuthStore.read(XQAuthStore.accountToken), !t.isEmpty { return t }
        if let old = UserDefaults.standard.string(forKey: "xq.token"), !old.isEmpty {
            XQAuthStore.write(XQAuthStore.accountToken, old)
            UserDefaults.standard.removeObject(forKey: "xq.token")
            return old
        }
        return ""
    }

    static let deviceUID: String = {
        let key = "xq.uid"
        // 1) Keychain 已有：以它为准（重装 App 不换，换机才换）
        if let v = XQAuthStore.read(XQAuthStore.accountUID), v.count >= 10 {
            if UserDefaults.standard.string(forKey: key) != v { UserDefaults.standard.set(v, forKey: key) }
            return v
        }
        // 2) 老版本 UserDefaults 里的旧值：原地迁移进 Keychain，老用户设备身份不变
        if let v = UserDefaults.standard.string(forKey: key), v.count >= 10 {
            XQAuthStore.write(XQAuthStore.accountUID, v)
            return v
        }
        // 3) 全新生成
        let v = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        XQAuthStore.write(XQAuthStore.accountUID, v)
        UserDefaults.standard.set(v, forKey: key)
        return v
    }()

    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 90
        c.timeoutIntervalForResource = 600
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    func baseURL() throws -> URL {
        var s = server.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s = String(s.dropLast()) }
        guard let u = URL(string: s), (u.scheme == "https" || u.scheme == "http"), u.host != nil else {
            throw XQInjectError.badServer
        }
        return u
    }

    private func normalize(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s = String(s.dropLast()) }
        guard let u = URL(string: s), (u.scheme == "https" || u.scheme == "http"), u.host != nil else { return nil }
        return u
    }

    private var candidateServers: [String] {
        var out: [String] = []
        for s in [server, XQInjectService.defaultServer, XQInjectService.fallbackServer] where !out.contains(s) {
            out.append(s)
        }
        return out
    }

    /// 系统网络错误 -> 小白能看懂的中文（不把 "似乎已断开与互联网的连接" 这种系统原话直接甩出来）
    static func friendlyNetworkText(_ e: Error) -> String {
        let ns = e as NSError
        if ns.domain == NSURLErrorDomain {
            switch URLError.Code(rawValue: ns.code) {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return "手机当前没连上网，连上 Wi-Fi 或流量后点右侧重试"
            case .timedOut:
                return "连接服务器超时，点右侧重试"
            case .cannotFindHost, .dnsLookupFailed:
                return "解析不了服务器地址，换 4G/5G 或换个网络后点右侧重试"
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
                return "连服务器安全校验失败，换个网络后点右侧重试"
            default:
                return "网络不稳（错误码 \(ns.code)），点右侧重试"
            }
        }
        return e.localizedDescription
    }

    /// Try the current server first, then the built-in main/backup lines, silently.
    /// Returns the first base URL whose /api/client answers 2xx. 每次候选自动重试一次，扛住瞬时断网。
    func resolveBase() async throws -> URL {
        var lastError: Error = XQInjectError.badServer
        for s in candidateServers {
            guard let u = normalize(s) else { continue }
            for attempt in 1...2 {
                do {
                    var req = URLRequest(url: u.appendingPathComponent("/api/client"))
                    req.httpMethod = "GET"
                    req.timeoutInterval = 7
                    let (_, resp) = try await session.data(for: req)
                    if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                        if server != s { await MainActor.run { self.server = s } }
                        return u
                    }
                    lastError = XQInjectError.serverError("HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)")
                } catch {
                    lastError = error
                    if attempt == 1 { try? await Task.sleep(nanoseconds: 700_000_000) }
                }
            }
        }
        throw lastError
    }

    // MARK: Access token (free now, paid later — controlled by server only)

    func applyAuth(_ req: inout URLRequest) {
        req.setValue(XQInjectService.deviceUID, forHTTPHeaderField: "X-XQ-UID")
        if !accessToken.isEmpty {
            req.setValue(accessToken, forHTTPHeaderField: "X-XQ-Access")
        }
    }

    private func storeToken(_ token: String, expire: Double) {
        accessToken = token
        accessExpire = expire
        XQAuthStore.write(XQAuthStore.accountToken, token)
        UserDefaults.standard.removeObject(forKey: "xq.token")   // 令牌不再落 UserDefaults
        UserDefaults.standard.set(expire, forKey: "xq.tokenExpire")
    }

    /// 服务端判定令牌失效（禁卡/撤销/过期）时清掉本地缓存，避免下一次请求带着死票再撞 403
    private func clearStoredToken() {
        accessToken = ""
        accessExpire = 0
        XQAuthStore.delete(XQAuthStore.accountToken)
        UserDefaults.standard.removeObject(forKey: "xq.token")
        UserDefaults.standard.removeObject(forKey: "xq.tokenExpire")
    }

    /// 取/换通行令牌：免费期服务端直接签发；收费期需有效卡密 code
    @discardableResult
    func ensureAccess(base: URL, code: String? = nil, force: Bool = false) async throws -> String {
        let now = Date().timeIntervalSince1970
        if !force, !accessToken.isEmpty, accessExpire - now > 120 {
            await MainActor.run { self.authorized = true }
            return accessToken
        }
        var req = URLRequest(url: base.appendingPathComponent("/api/auth"))
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(&req)
        var body: [String: Any] = [:]
        if let c = code, !c.isEmpty { body["code"] = c }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        let http = resp as? HTTPURLResponse
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let h = http, (200..<300).contains(h.statusCode),
           let tok = obj["token"] as? String, !tok.isEmpty {
            let exp = (obj["expire"] as? NSNumber)?.doubleValue ?? 0
            storeToken(tok, expire: exp)
            await MainActor.run {
                self.authorized = true
                self.authRequired = false
            }
            return tok
        }
        let err = (obj["error"] as? String) ?? "授权失败"
        if http?.statusCode == 403 {
            await MainActor.run {
                self.authRequired = true
                self.authorized = false
                self.authHint = err
            }
        }
        throw XQInjectError.serverError(err)
    }

    func redeem(code: String) async {
        guard !accessBusy else { return }
        await MainActor.run { accessBusy = true }
        defer { Task { @MainActor in self.accessBusy = false } }
        do {
            let base = try await resolveBase()
            try await ensureAccess(base: base, code: code.trimmingCharacters(in: .whitespacesAndNewlines), force: true)
            appendLog("授权成功")
        } catch {
            appendLog("授权失败：\(error.localizedDescription)")
        }
    }

    private func appendLog(_ s: String) {
        let line = "[\(formatTime())] \(s)"
        DispatchQueue.main.async {
            self.logLines.append(line)
            if self.logLines.count > 160 { self.logLines.removeFirst(self.logLines.count - 160) }
            log("xq: \(s)")
        }
    }

    private func formatTime() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date())
    }

    @MainActor
    func setStatus(_ s: String) { statusText = s }

    // MARK: Fetch presets / colors from server

    func loadConfig() async {
        do {
            let u = try await resolveBase().appendingPathComponent("/api/client")
            var req = URLRequest(url: u)
            req.timeoutInterval = 15
            applyAuth(&req)   // 带设备 uid + 令牌：服务端返回的 auth.authorized 才是这张票的真实状态
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw XQInjectError.serverError("HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)")
            }
            let cfg = try JSONDecoder().decode(XQClientConfig.self, from: data)
            await MainActor.run {
                self.clientConfig = cfg
                if let a = cfg.auth {
                    if let r = a.required { self.authRequired = r }
                    if let h = a.hint, !h.isEmpty { self.authHint = h }
                    if let au = a.authorized {
                        self.authorized = au
                        if !au && (a.required ?? self.authRequired) {
                            // 服务端判定令牌无效（禁卡 / 撤销 / 过期）：本地票作废，卡密框立刻出现
                            self.clearStoredToken()
                        }
                    }
                }
            }
            appendLog("已连接服务器，功能 \(cfg.presets?.count ?? 0) 项，原版 \(cfg.library?.count ?? 0) 份")
        } catch {
            appendLog("连接服务器失败：\(error.localizedDescription)，请检查手机网络后下拉刷新重试")
        }
    }

    // MARK: - Beauty config upload (my private cloud zone, only this device can see/use it)

    /// 上传一份美化配置到「我的云端配置」（/api/config?name=，服务端按设备 uid 隔离存放），
    /// 只有本设备能在列表里看到、选用；其他设备看不到也用不了。返回服务器落盘的文件名
    func uploadBeautyConfig(name: String, data: Data) async -> String? {
        var nm = ((name as NSString).lastPathComponent).trimmingCharacters(in: .whitespacesAndNewlines)
        if nm.isEmpty { nm = "config.txt" }
        let ext = (nm as NSString).pathExtension.lowercased()
        if !["txt", "py", "cfg", "conf"].contains(ext) { nm += ".txt" }
        if nm.count > 120 { nm = String(nm.prefix(120)) }
        if data.isEmpty {
            await MainActor.run { self.configStatus = "配置文件是空的" }
            return nil
        }
        await MainActor.run { self.configBusy = true; self.configStatus = "正在上传 \(nm)…" }
        defer { Task { @MainActor in self.configBusy = false } }
        do {
            let base = try await resolveBase()
            var comps = URLComponents(url: base.appendingPathComponent("/api/config"),
                                      resolvingAgainstBaseURL: false)!
            comps.queryItems = [URLQueryItem(name: "name", value: nm)]
            var req = URLRequest(url: comps.url!)
            req.httpMethod = "POST"
            req.timeoutInterval = 90
            applyAuth(&req)
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            var saved = nm
            for attempt in 0..<2 {
                let (d, resp) = try await session.upload(for: req, from: data)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 403 && attempt == 0 {
                    _ = try? await ensureAccess(base: base, force: true)
                    continue
                }
                let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
                guard code == 200, (j["status"] as? String) == "ok" else {
                    throw XQInjectError.serverError((j["error"] as? String) ?? "HTTP \(code)")
                }
                saved = ((j["item"] as? [String: Any])?["name"] as? String) ?? nm
                break
            }
            await loadConfig()
            await MainActor.run { self.configStatus = "已上传到我的云端（仅自己可见）：\(saved)" }
            appendLog("美化配置已上传到我的云端：\(saved)（\(data.count) B，仅本设备可见）")
            return saved
        } catch {
            await MainActor.run { self.configStatus = "上传失败：\(error.localizedDescription)" }
            appendLog("美化配置上传失败：\(error.localizedDescription)")
            return nil
        }
    }

    /// 删除「我的云端配置」里的一份（只删自己 uid 名下的，别人的删不到）
    func deleteBeautyConfig(name: String) async -> Bool {
        let nm = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if nm.isEmpty { return false }
        do {
            let base = try await resolveBase()
            var comps = URLComponents(url: base.appendingPathComponent("/api/config"),
                                      resolvingAgainstBaseURL: false)!
            comps.queryItems = [URLQueryItem(name: "del", value: nm)]
            var req = URLRequest(url: comps.url!)
            req.httpMethod = "POST"
            req.timeoutInterval = 30
            applyAuth(&req)
            for attempt in 0..<2 {
                let (d, resp) = try await session.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 403 && attempt == 0 {
                    _ = try? await ensureAccess(base: base, force: true)
                    continue
                }
                let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
                let ok = (j["status"] as? String) == "ok"
                if ok {
                    await loadConfig()
                    await MainActor.run { self.configStatus = "已删除我的云端配置：\(nm)" }
                    appendLog("已删除我的云端配置：\(nm)")
                } else {
                    await MainActor.run { self.configStatus = "删除失败：\((j["error"] as? String) ?? "HTTP \(code)")" }
                }
                return ok
            }
            return false
        } catch {
            await MainActor.run { self.configStatus = "删除失败：\(error.localizedDescription)" }
            return false
        }
    }

    // MARK: One-tap inject（一次任务可带多个功能：例如 广角 + 加速 同时生效）

    /// 广角倍数 1.0~1.4 -> 视野角度（服务端按 90°×倍数 换算成 TargetArmLength）
    private static func tuneFovValue() throws -> String {
        let raw = UserDefaults.standard.string(forKey: "xq.fovMul") ?? ""
        let mult = raw.isEmpty ? 1.1 : (Double(raw) ?? -1)
        guard mult >= 1.0, mult <= 1.4 else {
            throw XQInjectError.serverError("广角倍数请填 1.0~1.4 之间的数字（1.0=原版，默认 1.1）")
        }
        return String(((90.0 * mult) * 10).rounded() / 10)
    }

    /// 加速倍率 1.0~3.0（MaxSwimSpeed 按 ×600 换算）
    private static func tuneSpeedValue(for propName: String) throws -> String {
        let raw = UserDefaults.standard.string(forKey: "xq.speed") ?? ""
        let spd = raw.isEmpty ? 1.5 : (Double(raw) ?? -1)
        guard spd >= 1.0, spd <= 3.0 else {
            throw XQInjectError.serverError("加速倍率请填 1.0~3.0 之间的数字（1.0=原速，默认 1.5）")
        }
        if propName == "MaxSwimSpeed" { return String(Int((spd * 600).rounded())) }
        return String(spd)
    }

    func inject(presets: [XQPreset], color: XQColor?, pakID: String?, configFile: String? = nil,
                configZone: String? = nil, guns: [String] = []) async {
        guard !busy, let primary = presets.first else { return }
        let jobName = presets.map { $0.name }.joined(separator: " + ")
        await MainActor.run {
            busy = true
            statusText = "正在生成 \(jobName)…"
            logLines.removeAll()
        }
        defer { Task { @MainActor in busy = false } }

        do {
            guard SandboxAccess.probe() else { throw XQInjectError.noAccess }
            let base = try await resolveBase()
            _ = try await ensureAccess(base: base)
            let cname = color?.name ?? "默认"
            let deviceVer = XQInjectService.deviceGameVer()
            appendLog("功能：\(jobName)｜颜色：\(cname)" + (deviceVer.isEmpty ? "" : "｜设备版本：\(deviceVer)"))

            // 1. 构造配置和网页端一致；多个功能的 features / props 合并进同一次任务
            //    （服务端 pick_elfs 按顺序串行跑，例如先广角再加速，最终打成一个成品包）
            var features: [String] = []
            var props: [XQProp] = []
            for preset in presets {
                if !features.contains(preset.id) { features.append(preset.id) }
                for b in preset.bundle ?? [] where !features.contains(b) { features.append(b) }
                for p in preset.props ?? [] {
                    var v = p.value
                    if preset.tune == "fov" { v = try XQInjectService.tuneFovValue() }
                    if preset.tune == "speed" { v = try XQInjectService.tuneSpeedValue(for: p.name) }
                    props.append(XQProp(name: p.name, type: p.type, value: v))
                }
            }
            var cfg: [String: Any] = ["features": features, "props": props.map {
                ["name": $0.name, "type": $0.type, "value": $0.value]
            }]
            if let c = color {
                if c.id == 1 {
                    let rgba = UserDefaults.standard.string(forKey: "xq.rgba") ?? ""
                    if rgba.isEmpty { throw XQInjectError.serverError("选了自定义颜色，请先在设置里填 R,G,B,A") }
                    cfg["rgba"] = rgba
                } else {
                    cfg["color"] = c.id
                }
            } else if let dc = primary.color {
                cfg["color"] = dc
            }
            if !guns.isEmpty {
                cfg["guns"] = guns
            }
            if presets.contains(where: { $0.page == "nertou" }) {
                cfg["bright"] = Double(UserDefaults.standard.string(forKey: "xq.bright") ?? "1") ?? 1
                cfg["thickness"] = Double(UserDefaults.standard.string(forKey: "xq.thick") ?? "5") ?? 5
                cfg["alpha"] = Double(UserDefaults.standard.string(forKey: "xq.alpha") ?? "1") ?? 1
            }
            if let cf = configFile, !cf.isEmpty, presets.contains(where: { $0.page == "beauty" }) {
                cfg["config_file"] = cf
                cfg["config_zone"] = (configZone == "shared") ? "shared" : "mine"
            }

            let cfgData = try JSONSerialization.data(withJSONObject: cfg, options: [])
            let cfgJSON = (String(data: cfgData, encoding: .utf8) ?? "{}")
                .unicodeScalars.map { s in
                    s.value < 128 ? String(s) : String(format: "\\u%04x", s.value)
                }.joined()

            // 2. 请求服务器生成（带通行令牌；服务端重启/过期时自动换新重试一次）
            func makeJobRequest() -> URLRequest {
                var r = URLRequest(url: base.appendingPathComponent("/api/job"))
                r.httpMethod = "POST"
                r.timeoutInterval = 600
                applyAuth(&r)
                r.setValue(cfgJSON, forHTTPHeaderField: "X-XQ-Config")
                if !deviceVer.isEmpty {
                    r.setValue(deviceVer, forHTTPHeaderField: "X-XQ-GameVer")
                }
                if let pid = pakID, !pid.isEmpty {
                    r.setValue(pid, forHTTPHeaderField: "X-XQ-Pak")
                }
                return r
            }
            var (jData, jResp) = try await session.data(for: makeJobRequest())
            if let h0 = jResp as? HTTPURLResponse, h0.statusCode == 403 {
                _ = try await ensureAccess(base: base, force: true)
                (jData, jResp) = try await session.data(for: makeJobRequest())
            }
            guard let jHttp = jResp as? HTTPURLResponse else { throw XQInjectError.downloadFailed("无响应") }
            let job = try JSONDecoder().decode(XQJobResult.self, from: jData)
            guard jHttp.statusCode == 200, job.status == "done", let dl = job.download else {
                throw XQInjectError.serverError(job.error ?? "HTTP \(jHttp.statusCode)")
            }
            let sz = job.size.map { String(format: "%.1f MB", Double($0) / 1048576.0) } ?? "?"
            let el = job.elapsed.map { String(format: "%.1f", $0) } ?? "?"
            appendLog("服务器生成完成：\(sz)，耗时 \(el)s")

            // 3. 下载成品（分片重试）
            await MainActor.run { statusText = "正在下载成品…" }
            let dlURL: URL
            if dl.hasPrefix("/") {
                dlURL = base.appendingPathComponent(dl)
            } else if let absolute = URL(string: dl), absolute.scheme != nil {
                dlURL = absolute
            } else {
                throw XQInjectError.downloadFailed("服务器返回的下载链接无效")
            }
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("xq_inject_\(UUID().uuidString).pak")
            try await downloadWithRetry(dlURL, to: tmp)
            defer { try? FileManager.default.removeItem(at: tmp) }
            appendLog("成品已下载")

            // 4. 定位游戏 pak 并写入
            await MainActor.run { statusText = "正在写入游戏目录…" }
            let target = try XQInjectService.locateGamePak(preferredName: job.downloadName)
            await MainActor.run { lastTargetPath = target.path }
            appendLog("目标：\(target.path)")

            let handle = SandboxAccess.grant(path: target.deletingLastPathComponent().path)
            appendLog("容器授权 backend=\(SandboxAccess.backend.displayName) handle=\(handle)")
            if handle < 0 {
                throw XQInjectError.replaceFailed("文件权限授权失败（\(SandboxAccess.backend.displayName) handle=\(handle)），请重开 App 重试")
            }
            defer { SandboxAccess.release(handle) }
            try XQInjectService.backupAndReplace(target: target, with: tmp)

            appendLog("注入完成，请退出并重新打开游戏")
            await MainActor.run { statusText = "已注入 \(jobName)，请重开游戏" }
        } catch let e as XQInjectError {
            appendLog(e.localizedDescription)
            await MainActor.run { statusText = e.localizedDescription }
        } catch {
            appendLog(error.localizedDescription)
            await MainActor.run { statusText = "失败：\(error.localizedDescription)" }
        }
    }

    // MARK: Local original pak -> server library

    /// 文件名里的四段版本号：game_patch_1.39.13.16390.pak -> [1,39,13,16390]；没有则 [0,0,0,0]
    static func pakVersionKey(_ name: String) -> [Int] {
        let base = (name as NSString).deletingPathExtension
        guard let re = try? NSRegularExpression(pattern: "(\\d+)\\.(\\d+)\\.(\\d+)\\.(\\d+)"),
              let m = re.firstMatch(in: base, range: NSRange(base.startIndex..., in: base)) else {
            return [0, 0, 0, 0]
        }
        var v: [Int] = []
        for i in 1...4 {
            if let r = Range(m.range(at: i), in: base), let n = Int(base[r]) { v.append(n) }
        }
        return v.count == 4 ? v : [0, 0, 0, 0]
    }

    private static func collectGamePaks(inDir dir: String, depth: Int, fm: FileManager,
                                        out: inout [URL], seen: inout Set<String>,
                                        onlyGamePrefix: Bool = true) {
        guard depth > 0, let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
        for n in names {
            if n.hasPrefix(".") { continue }
            let p = (dir as NSString).appendingPathComponent(n)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: p, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if depth > 1 { collectGamePaks(inDir: p, depth: depth - 1, fm: fm, out: &out, seen: &seen, onlyGamePrefix: onlyGamePrefix) }
                continue
            }
            let lower = n.lowercased()
            guard lower.hasSuffix(".pak"), (!onlyGamePrefix || lower.hasPrefix("game")) else { continue }
            // enc_ 是游戏的加密资源分块，不是可改的完整 pak，直接跳过
            if lower.hasPrefix("enc_") || lower.contains("xqbak") || lower.contains("xqstage") || lower.hasPrefix("game_patch_tmp") { continue }
            if let att = try? fm.attributesOfItem(atPath: p),
               let size = att[.size] as? NSNumber, size.int64Value > 200_000 {
                let key = URL(fileURLWithPath: p).standardizedFileURL.path
                if !seen.contains(key) {
                    seen.insert(key)
                    out.append(URL(fileURLWithPath: p))
                }
            }
        }
    }

    /// 收集所有游戏容器里的 game*.pak（排除备份），按「版本号新→旧」排序，同版本再按修改时间新→旧
    /// （手机里旧版 16290 与新版 16390 并存时，16390 永远排第一）
    static func gamePakCandidates() -> [URL] {
        let fm = FileManager.default
        var roots: [String] = []
        for gameID in ["com.tencent.tmgp.pubgmhd", "com.tencent.tmgp.pubgm"] {
            if let path = MCMActivateContainerPath(2, gameID, false, nil), !roots.contains(path) {
                roots.append(path)
            }
        }
        let apps = ContainerStore.containersFromFilesystem()
        let preferred = apps.filter { $0.bundleID.contains("pubgmhd") || $0.bundleID.contains("tmgp.pubg") || $0.name.contains("和平") }
        for app in preferred + apps where !roots.contains(app.containerPath) {
            roots.append(app.containerPath)
        }
        var out: [URL] = []
        var seen = Set<String>()
        for root in roots {
            SandboxAccess.release(SandboxAccess.grant(path: root))
            let dir = (root as NSString).appendingPathComponent("Documents/ShadowTrackerExtra/Saved/Paks")
            collectGamePaks(inDir: dir, depth: 3, fm: fm, out: &out, seen: &seen)
        }
        if out.isEmpty {
            // 标准目录一个都没扫到时，在前几个游戏容器里浅层找一遍（兼容资源被挪目录/多版本目录）
            for root in roots.prefix(4) {
                SandboxAccess.release(SandboxAccess.grant(path: root))
                collectGamePaks(inDir: root, depth: 5, fm: fm, out: &out, seen: &seen)
            }
        }
        return out.sorted { a, b in
            let va = pakVersionKey(a.lastPathComponent), vb = pakVersionKey(b.lastPathComponent)
            for i in 0..<4 where va[i] != vb[i] { return va[i] > vb[i] }
            let da = (try? fm.attributesOfItem(atPath: a.path)[.modificationDate] as? Date) ?? Date.distantPast
            let db = (try? fm.attributesOfItem(atPath: b.path)[.modificationDate] as? Date) ?? Date.distantPast
            return da > db
        }
    }

    /// 只认 pak 家族文件（.pak / .obb / ucas / utoc / .bin / enc_ 分块），不碰日志、缓存、图片
    static func isPakLikeFile(_ name: String) -> Bool {
        let l = name.lowercased()
        if l.hasPrefix(".") { return false }
        if l.contains("xqbak") || l.contains("xqstage") || l.hasPrefix("game_patch_tmp") { return false }
        if l.hasSuffix(".bak") || l.hasSuffix(".tmp") { return false }
        if l.hasSuffix(".pak") || l.hasSuffix(".obb") || l.hasSuffix(".ucas") || l.hasSuffix(".utoc") { return true }
        if l.hasPrefix("enc") { return true }
        if l.contains("pak") && (l.hasSuffix(".bin") || l.hasSuffix(".dat") || l.hasSuffix(".zip")) { return true }
        return false
    }

    /// 展示用类型
    static func pakKind(_ name: String) -> String {
        let l = name.lowercased()
        if l.hasSuffix(".pak") || l.contains(".pak.") { return "pak" }
        if l.hasPrefix("enc") { return "enc 分块" }
        if l.hasSuffix(".obb") { return "obb" }
        if l.hasSuffix(".ucas") || l.hasSuffix(".utoc") { return "IoStore" }
        return "其他"
    }

    /// 递归收集 pak 家族文件（只列目录 + stat，不读内容）
    private static func collectPakLikeFiles(inDir dir: String, depth: Int, fm: FileManager,
                                            out: inout [URL], seen: inout Set<String>, minBytes: Int64) {
        guard depth > 0, let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
        for n in names {
            let p = (dir as NSString).appendingPathComponent(n)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: p, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if depth > 1 { collectPakLikeFiles(inDir: p, depth: depth - 1, fm: fm, out: &out, seen: &seen, minBytes: minBytes) }
                continue
            }
            guard isPakLikeFile(n) else { continue }
            if let att = try? fm.attributesOfItem(atPath: p),
               let size = att[.size] as? NSNumber, size.int64Value >= minBytes {
                let key = URL(fileURLWithPath: p).standardizedFileURL.path
                if !seen.contains(key) {
                    seen.insert(key)
                    out.append(URL(fileURLWithPath: p))
                }
            }
        }
    }

    /// 扫描范围：默认只扫游戏 Paks 目录（.pak + enc 分块 + 其它 pak 家族，≥64KB）。
    /// extended=true 时再扩到游戏自己容器 Documents/ShadowTrackerExtra 与游戏本体 .app（按 bundle id 判定，不碰其它 App）。
    static func allLocalPakCandidates(extended: Bool = false) -> [URL] {
        let fm = FileManager.default
        let marker = "/Documents/ShadowTrackerExtra/Saved/Paks"
        var roots: [String] = []
        func addRoot(_ p: String) {
            let k = URL(fileURLWithPath: p).standardizedFileURL.path
            if !roots.contains(k) { roots.append(k) }
        }
        for u in gamePakCandidates() {
            let p = u.standardizedFileURL.path
            if let r = p.range(of: marker) {
                addRoot(String(p[p.startIndex..<r.lowerBound]))
            }
        }
        for gameID in ["com.tencent.tmgp.pubgmhd", "com.tencent.tmgp.pubgm"] {
            if let path = MCMActivateContainerPath(2, gameID, false, nil) { addRoot(path) }
        }
        var out: [URL] = []
        var seen = Set<String>()
        for root in roots {
            SandboxAccess.release(SandboxAccess.grant(path: root))
            // ① Paks 目录：里面的所有文件（.pak、enc_ 分块、其它），不递归
            let paksDir = (root as NSString).appendingPathComponent("Documents/ShadowTrackerExtra/Saved/Paks")
            if let names = try? fm.contentsOfDirectory(atPath: paksDir) {
                for n in names {
                    if n.hasPrefix(".") { continue }
                    if !isPakLikeFile(n) { continue }
                    let p = (paksDir as NSString).appendingPathComponent(n)
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue else { continue }
                    if let att = try? fm.attributesOfItem(atPath: p),
                       let size = att[.size] as? NSNumber, size.int64Value >= 64 << 10 {
                        let key = URL(fileURLWithPath: p).standardizedFileURL.path
                        if !seen.contains(key) {
                            seen.insert(key)
                            out.append(URL(fileURLWithPath: p))
                        }
                    }
                }
            }
            // ② 默认不扫；扩展模式下只扫游戏自己的 Documents/ShadowTrackerExtra 子树
            if extended {
                collectPakLikeFiles(inDir: (root as NSString).appendingPathComponent("Documents/ShadowTrackerExtra"),
                                    depth: 4, fm: fm, out: &out, seen: &seen, minBytes: 64 << 10)
            }
        }
        // ③ 默认不扫；扩展模式下只认游戏本体的 .app（按 CFBundleIdentifier 判定），其它 App 一律不进
        if extended {
            let gameIDs: Set<String> = [
                "com.tencent.tmgp.pubgmhd", "com.tencent.tmgp.pubgm",
                "com.tencent.ig", "com.pubg.krmobile", "com.rekoo.pubgm",
                "com.pubg.imobile", "com.tencent.tmgp.pubgmcorporation"
            ]
            let bundleRoot = "/var/containers/Bundle/Application"
            SandboxAccess.release(SandboxAccess.grant(path: bundleRoot))
            if let uuids = try? fm.contentsOfDirectory(atPath: bundleRoot) {
                for u in uuids.prefix(128) {
                    let appDir = (bundleRoot as NSString).appendingPathComponent(u)
                    guard let kids = try? fm.contentsOfDirectory(atPath: appDir) else { continue }
                    for k in kids where k.hasSuffix(".app") {
                        let appPath = (appDir as NSString).appendingPathComponent(k)
                        let plistPath = (appPath as NSString).appendingPathComponent("Info.plist")
                        guard let pd = try? Data(contentsOf: URL(fileURLWithPath: plistPath)),
                              let pl = try? PropertyListSerialization.propertyList(from: pd, format: nil) as? [String: Any],
                              let bid = pl["CFBundleIdentifier"] as? String,
                              gameIDs.contains(bid) else { continue }
                        collectPakLikeFiles(inDir: appPath,
                                            depth: 3, fm: fm, out: &out, seen: &seen, minBytes: 256 << 10)
                    }
                }
            }
        }
        return out.sorted { a, b in
            let va = pakVersionKey(a.lastPathComponent), vb = pakVersionKey(b.lastPathComponent)
            for i in 0..<4 where va[i] != vb[i] { return va[i] > vb[i] }
            return a.lastPathComponent < b.lastPathComponent
        }
    }

    /// 自动枪械功能 ELF 支持的全部枪械蓝图（66 把），扫描时一并检出
    static let gunBlueprints: [String] = [
        "BP_Rifle_AUG", "BP_Rifle_M416", "BP_Rifle_AKM", "BP_Rifle_SCAR", "BP_Rifle_M762",
        "BP_Rifle_Mk47", "BP_Rifle_QBZ", "BP_Rifle_Groza", "BP_Rifle_ACE32", "BP_Rifle_AN94",
        "BP_Rifle_ARX200", "BP_Rifle_Famas", "BP_Rifle_G36", "BP_Rifle_HoneyBadger",
        "BP_Rifle_M16A4", "BP_Rifle_M417", "BP_Rifle_VAL",
        "BP_MachineGun_AKS74U", "BP_MachineGun_JS9", "BP_MachineGun_MP5K", "BP_MachineGun_MP7",
        "BP_MachineGun_P90CG17", "BP_MachineGun_PP19", "BP_MachineGun_TommyGun",
        "BP_MachineGun_UMP9", "BP_MachineGun_Uzi", "BP_MachineGun_Vector",
        "BP_Other_M249", "BP_Other_MG3", "BP_Other_MG36", "BP_Other_PKM",
        "BP_Pistol_ColtAnaconda", "BP_Pistol_DesertEagle", "BP_Pistol_FN57", "BP_Pistol_P18C",
        "BP_Pistol_P1911", "BP_Pistol_P92", "BP_Pistol_R1895", "BP_Pistol_R45",
        "BP_Pistol_TMP", "BP_Pistol_Vz61",
        "BP_ShotGun_AA12", "BP_ShotGun_DP12", "BP_ShotGun_S12K", "BP_ShotGun_S1897",
        "BP_ShotGun_S686", "BP_ShotGun_SawedOff",
        "BP_Sniper_AMR", "BP_Sniper_AS50", "BP_Sniper_AWM", "BP_Sniper_Kar98k",
        "BP_Sniper_M1Garand", "BP_Sniper_M200", "BP_Sniper_M24", "BP_Sniper_MK12",
        "BP_Sniper_MK20", "BP_Sniper_Mini14", "BP_Sniper_Mk14", "BP_Sniper_Mosin",
        "BP_Sniper_QBU", "BP_Sniper_SKS", "BP_Sniper_SLR", "BP_Sniper_SVD",
        "BP_Sniper_VSS", "BP_Sniper_Win94"
    ]

    /// 枪械蓝图基础名（去掉 BP_ 前缀）：Rifle_AUG / MachineGun_AKS74U / ...
    static let gunBaseNames: Set<String> = Set(gunBlueprints.map { String($0.dropFirst(3)) })

    /// 把条目名归一到枪械键：BP_Rifle_AKM_BattleItemHandle_TXMO_A → Rifle_AKM；
    /// 不在 66 把名单里的返回 nil（皮肤 / 载具 / 音效等一律不算）
    static func gunKey(_ name: String) -> String? {
        let body = name.hasPrefix("BP_") ? String(name.dropFirst(3)) : name
        let parts = body.split(separator: "_")
        guard parts.count >= 2 else { return nil }
        let k = "\(parts[0])_\(parts[1])"
        return gunBaseNames.contains(k) ? k : nil
    }

    /// 只认「主武器蓝图」：
    ///   BP_Rifle_AUG                 → 主蓝图
    ///   BP_Rifle_AUG_BattleItemHandle → 主武器蓝图（MainWeapon 目录下的那份）
    /// 皮肤变体 BP_Rifle_AKM_BattleItemHandle_Skin58 / _TXMO_A / BP_Rifle_M416_KaderCosplay / _Lobby
    /// 一律返回 nil —— 那些包里没有射击参数，改了也不生效。
    static func mainGunKey(_ name: String) -> String? {
        guard name.hasPrefix("BP_") else { return nil }
        let body = String(name.dropFirst(3))
        if gunBaseNames.contains(body) { return body }
        let suffix = "_BattleItemHandle"
        if body.hasSuffix(suffix) {
            let k = String(body.dropLast(suffix.count))
            if gunBaseNames.contains(k) { return k }
        }
        return nil
    }

    /// 是否皮肤资源条目（只用来告诉用户「这是皮肤包，不是主蓝图」，不计入可改枪械）
    static func isSkinEntry(_ name: String) -> Bool {
        guard name.hasPrefix("BP_") else { return false }
        if name.contains("_BattleItemHandle_") || name.contains("_Skin") { return true }
        if name.hasSuffix("_Lobby") || name.contains("Cosplay") || name.contains("_Kader") { return true }
        return false
    }

    /// 在一段字节里找 BP_ 蓝图 token：
    ///   · 主武器蓝图（BP_Rifle_AUG / BP_Rifle_AUG_BattleItemHandle）记入 foundU / foundE，同名成对才算一把枪
    ///   · 皮肤条目（..._BattleItemHandle_Skin51 / _TXMO_A / _KaderCosplay / _Lobby）只计入 foundSkin，不算枪
    private static func scanGunBytes(_ raw: UnsafeRawBufferPointer,
                                     bpPat: [UInt8],
                                     foundU: inout Set<String>,
                                     foundE: inout Set<String>,
                                     foundSkin: inout Set<String>,
                                     core: [(String, [UInt8])],
                                     foundCore: inout Set<String>) {
        guard let base = raw.baseAddress, raw.count > 8 else { return }
        let baseAddr = Int(bitPattern: base)
        var cursor = base
        var remain = raw.count
        while remain > 8,
              let hit = bpPat.withUnsafeBufferPointer({ memmem(cursor, remain, $0.baseAddress, $0.count) }) {
            let off = Int(bitPattern: UnsafeRawPointer(hit)) - baseAddr
            let maxLen = min(80, raw.count - off)
            let buf = UnsafeRawBufferPointer(start: base.advanced(by: off), count: maxLen)
            var end = 0
            while end < maxLen {
                let c = buf[end]
                if (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 46 {
                    end += 1
                } else { break }
            }
            if end > 8 {
                let token = String(decoding: Array(buf[0..<end]), as: UTF8.self)
                let isU = token.hasSuffix(".uasset")
                let isE = token.hasSuffix(".uexp")
                if isU || isE {
                    let b = String(token.dropLast(isU ? 7 : 5))
                    if mainGunKey(b) != nil {
                        if isU { foundU.insert(b) } else { foundE.insert(b) }
                    } else if isSkinEntry(b) {
                        foundSkin.insert(b.hasSuffix("_Lobby") ? String(b.dropLast(6)) : b)
                    }
                }
            }
            let step = off + 3
            if step >= raw.count { break }
            cursor = base.advanced(by: step)
            remain = raw.count - step
        }
        for (k, pat) in core where !foundCore.contains(k) {
            if pat.withUnsafeBufferPointer({ memmem(base, raw.count, $0.baseAddress, $0.count) }) != nil {
                foundCore.insert(k)
            }
        }
    }

    /// 解压一个 zlib 分块（78 9C / 78 DA / 78 01 开头），返回解出字节数（失败 0）。
    /// 先按「跳过 2 字节 zlib 头 + 原始 DEFLATE」解，不成再带完整 zlib 头试一次
    private static func inflateZlibAt(_ base: UnsafePointer<UInt8>, offset: Int, count: Int,
                                      out: inout [UInt8]) -> Int {
        guard count > 8 else { return 0 }
        return out.withUnsafeMutableBytes { (dp: UnsafeMutableRawBufferPointer) -> Int in
            guard let dpb = dp.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            let a = compression_decode_buffer(dpb, dp.count, base + offset + 2, count - 2, nil, COMPRESSION_ZLIB)
            if a > 0 { return a }
            return compression_decode_buffer(dpb, dp.count, base + offset, count, nil, COMPRESSION_ZLIB)
        }
    }

    /// 扫描一个 pak（不上传）：
    /// ① 全文明文扫（索引 / 未压缩条目）；
    /// ② 真解包：逐 zlib 分块解压后扫 uasset 名称表；
    /// 只把「主武器蓝图」BP_枪械.uasset + 同名 .uexp 成对计入 guns；
    /// 皮肤资源包（_Skin / _BattleItemHandle_xxx / _KaderCosplay / _Lobby）只计 skinCount，不算枪。
    /// deep = true 时不做 8 秒 / 5000 块 / 400MB 上限（60 秒 / 30 万块 / 不限体积），和离线整包解包一致彻底。
    static func localPakProbe(_ url: URL, deep: Bool = false)
        -> (hasAUG: Bool, guns: [String], coreFlags: [String], blocks: Int, skinCount: Int) {
        let bpPat = Array("BP_".utf8)
        let core: [(String, [UInt8])] = [
            ("BattleItem.uexp", Array("BattleItem.uexp".utf8)),
            ("BP_PlayerPawn.uexp", Array("BP_PlayerPawn.uexp".utf8)),
            ("Item.uasset", Array("Item.uasset".utf8)),
            ("DeadlistAndBox", Array("DeadlistAndBox".utf8))
        ]
        var foundU = Set<String>()
        var foundE = Set<String>()
        var foundSkin = Set<String>()
        var foundCore = Set<String>()
        var blocks = 0
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count > 1024 else {
            return (false, [], [], 0, 0)
        }
        let n = data.count
        func gunLabels() -> Set<String> {
            Set(foundU.intersection(foundE).compactMap { mainGunKey($0) })
        }
        func pairsDone() -> Bool { gunLabels().count >= gunBlueprints.count }

        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            // ---- 阶段 1：明文（目录区 / 未压缩条目），1MB 窗口 + 96B 重叠 ----
            let win = 1 << 20
            var off = 0
            while off < n {
                let len = min(win + 96, n - off)
                let slice = UnsafeRawBufferPointer(rebasing: raw[off..<(off + len)])
                scanGunBytes(slice, bpPat: bpPat, foundU: &foundU, foundE: &foundE,
                             foundSkin: &foundSkin, core: core, foundCore: &foundCore)
                off += win
                if pairsDone() && foundCore.count >= 4 { break }
            }

            // ---- 阶段 2：真解包 —— 找 zlib 分块并解压，在解出的 uasset 名称表里找主武器蓝图 ----
            let sizeCap: Int = deep ? Int.max : (400 << 20)
            if n <= sizeCap, !pairsDone() {
                let deadline = Date().addingTimeInterval(deep ? 60 : 8)
                let magics: [[UInt8]] = [[0x78, 0x9C], [0x78, 0xDA], [0x78, 0x01]]
                let tailLimit = 192 << 10
                let maxAttempts = deep ? 300_000 : 5_000
                var attempts = 0
                var outBuf = [UInt8](repeating: 0, count: 1 << 20)
                guard let baseRaw = raw.baseAddress else { return }
                let base = baseRaw.bindMemory(to: UInt8.self, capacity: n)
                let capBytes = baseRaw.bindMemory(to: UInt8.self, capacity: 1)
                for mg in magics {
                    var pos = 0
                    while pos < n - 16, attempts < maxAttempts, Date() < deadline, !pairsDone() {
                        let rem = n - pos
                        guard let hit = mg.withUnsafeBufferPointer({ memmem(capBytes.advanced(by: pos), rem, $0.baseAddress, $0.count) }) else { break }
                        let off = Int(bitPattern: UnsafeRawPointer(hit)) - Int(bitPattern: capBytes)
                        if off < 0 || off >= n - 16 { break }
                        attempts += 1
                        let take = min(tailLimit, n - off)
                        let got = inflateZlibAt(base, offset: off, count: take, out: &outBuf)
                        if got > 256 {
                            blocks += 1
                            outBuf.withUnsafeBytes { (rb: UnsafeRawBufferPointer) in
                                let slice = UnsafeRawBufferPointer(rebasing: rb[0..<got])
                                scanGunBytes(slice, bpPat: bpPat, foundU: &foundU, foundE: &foundE,
                                             foundSkin: &foundSkin, core: core, foundCore: &foundCore)
                            }
                        }
                        pos = off + 2
                    }
                    if pairsDone() || attempts >= maxAttempts || Date() >= deadline { break }
                }
            }
        }

        // 主武器蓝图成对才算：同名 BP_Rifle_X.uasset + BP_Rifle_X.uexp（或 BP_Rifle_X_BattleItemHandle 那一对）
        let whole = gunLabels()
        let guns = gunBlueprints.compactMap { k -> String? in
            let label = String(k.dropFirst(3))
            return whole.contains(label) ? label : nil
        }
        var coreFlags: [String] = []
        if foundCore.contains("BattleItem.uexp") { coreFlags.append("BattleItem") }
        if foundCore.contains("BP_PlayerPawn.uexp") { coreFlags.append("BP_PlayerPawn") }
        if foundCore.contains("Item.uasset") { coreFlags.append("Item") }
        if foundCore.contains("DeadlistAndBox") { coreFlags.append("DeadlistAndBox") }
        return (whole.contains("Rifle_AUG"), guns, coreFlags, blocks, foundSkin.count)
    }

    /// 扫描手机里所有 pak 家族文件（Paks 全目录含 enc 分块 + Documents / 应用包里的 pak），
    /// 逐个真解包（zlib 分块解压）检出枪械蓝图；扫完自动定位含 AUG 的包并上传
    func scanAllLocalPaks() async {
        guard !localPakScanBusy, !originBusy, !busy else { return }
        await MainActor.run {
            localPakScanBusy = true
            localPakScanStatus = "正在读取本机 pak 列表…"
        }
        defer { Task { @MainActor in self.localPakScanBusy = false } }
        guard SandboxAccess.probeCached() else {
            await MainActor.run { localPakScanStatus = "文件权限未就绪，请先授权" }
            return
        }
        let cands = XQInjectService.allLocalPakCandidates(extended: localPakExtended)
        if cands.isEmpty {
            await MainActor.run { localPakScanStatus = "没找到任何 pak / enc 分块，请先打开一次游戏" }
            return
        }
        let scopeText = localPakExtended ? "Paks 目录 + 游戏 Documents + 游戏本体 .app" : "只扫 Paks 目录"
        let total = cands.count
        let pakN = cands.filter { XQInjectService.pakKind($0.lastPathComponent) == "pak" }.count
        let encN = cands.filter { XQInjectService.pakKind($0.lastPathComponent) == "enc 分块" }.count
        await MainActor.run {
            localPakScanStatus = "\(scopeText)：共 \(total) 个文件（\(pakN) 个 pak、\(encN) 个 enc 分块、\(total - pakN - encN) 个其它），正在逐个解包检测枪械蓝图…（0/\(total)）"
        }
        var results: [XQLocalPak] = []
        var totalBlocks = 0
        var totalSkins = 0
        for (i, u) in cands.enumerated() {
            let name = u.lastPathComponent
            let sz = ((try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? NSNumber)?.int64Value) ?? 0
            let deep = localPakDeep
            let probe = await Task.detached(priority: .utility) { XQInjectService.localPakProbe(u, deep: deep) }.value
            totalBlocks += probe.blocks
            totalSkins += probe.skinCount
            results.append(XQLocalPak(
                id: "\(u.path)#\(i)", url: u, name: name,
                sizeMB: Double(sz) / 1048576.0,
                hasAUG: probe.hasAUG, guns: probe.guns, coreFlags: probe.coreFlags,
                kind: XQInjectService.pakKind(name), blocks: probe.blocks,
                skinCount: probe.skinCount
            ))
            await MainActor.run {
                localPaks = results
                localPakScanStatus = "正在解包检测…（\(i + 1)/\(total)）"
            }
        }
        // 含枪械蓝图的排最前：AUG 优先，其次枪械数多、版本新、体积大的，扫完自动定位
        let sorted = results.sorted { a, b in
            if a.hasAUG != b.hasAUG { return a.hasAUG }
            if a.guns.count != b.guns.count { return a.guns.count > b.guns.count }
            let va = XQInjectService.pakVersionKey(a.name), vb = XQInjectService.pakVersionKey(b.name)
            for i in 0..<4 where va[i] != vb[i] { return va[i] > vb[i] }
            return a.sizeMB > b.sizeMB
        }
        let gunList = sorted.filter { $0.hasAUG || !$0.guns.isEmpty }
        let located = gunList.first
        let augCount = sorted.filter { $0.hasAUG }.count
        await MainActor.run {
            localPaks = sorted
            localPakShowAll = (gunList.isEmpty)
            localPakLocated = located
            localPakAutoUpload = false
            localPakScanBusy = false
            if let hit = located {
                let tag = hit.hasAUG ? "AUG + \(hit.guns.count) 把枪" : "\(hit.guns.count) 把枪（\(hit.guns.prefix(3).joined(separator: "/"))）"
                localPakScanStatus = "已自动定位：\(hit.name)（\(String(format: "%.1f", hit.sizeMB)) MB，\(tag)），正在自动上传… 共 \(sorted.count) 个文件，\(gunList.count) 个含枪械蓝图"
            } else {
                localPakScanStatus = "已扫 \(sorted.count) 个文件、解包 \(totalBlocks) 个 zlib 分块，未检出主武器蓝图\(totalSkins > 0 ? "（其中 \(totalSkins) 条是皮肤资源，不算）" : "")；可展开全部手动上传让服务端解包扫"
            }
        }
        appendLog("Paks 扫描完成：\(sorted.count) 个文件，解包 \(totalBlocks) 块，主武器蓝图命中 \(gunList.count) 个，含 AUG \(augCount) 个，皮肤条目 \(totalSkins) 条\(located.map { "；自动定位 \($0.name)" } ?? "")")
        if let hit = located {
            await MainActor.run { localPakAutoUpload = true }
            await syncLocalOriginal(specific: hit.url)
        }
    }

    /// 扫描本机最新 game*.pak，取出游戏四段版本号（如 1.39.13.16410）；
    /// 注入时随 X-XQ-GameVer 上报，云端据此精确匹配该版本的原版（伪实体用 16410 增量包等）。
    static func deviceGameVer() -> String {
        guard let top = gamePakCandidates().first else { return "" }
        let base = (top.lastPathComponent as NSString).deletingPathExtension
        guard let re = try? NSRegularExpression(pattern: "(\\d+\\.\\d+\\.\\d+\\.\\d+)"),
              let m = re.firstMatch(in: base, range: NSRange(base.startIndex..., in: base)),
              let r = Range(m.range(at: 1), in: base) else { return "" }
        return String(base[r])
    }

    static func sha256Hex(of url: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        var hasher = SHA256()
        while true {
            let data = try fh.read(upToCount: 4 << 20) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 在后台线程算大文件 sha256，避免阻塞主线程导致消息气泡不显示
    private static let shaCache = NSCache<NSString, NSString>()

    static func sha256HexAsync(of url: URL) async -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let sz = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let mt = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)|\(sz)|\(Int(mt))" as NSString
        if let hit = shaCache.object(forKey: key) { return hit as String }
        let h = await Task.detached(priority: .utility) {
            (try? XQInjectService.sha256Hex(of: url)) ?? ""
        }.value
        if !h.isEmpty { shaCache.setObject(h as NSString, forKey: key) }
        return h
    }

    /// 后台扫描本机所有 game*.pak：文件名、大小、sha256、尾部明文索引含哪些核心文件。
    /// 随聊天请求上报，让 AI 直接看懂本机是完整包还是增量热更包，不用再无脑让用户点同步。
    static func scanLocalPaks() async -> [[String: Any]] {
        let urls = gamePakCandidates()
        guard !urls.isEmpty else { return [] }
        return await Task.detached(priority: .utility) {
            let names = [
                "battleitem": "BattleItem.uexp",
                "pawn": "BP_PlayerPawn.uexp",
                "deadlist": "DeadlistAndBox",
                "itemasset": "Item.uasset",
                "aug": "BP_Rifle_AUG.uasset",
            ]
            var out: [[String: Any]] = []
            for url in urls {
                let fm = FileManager.default
                guard let sz = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value,
                      sz > 100_000 else { continue }
                var core: [String: Bool] = [:]
                if let fh = try? FileHandle(forReadingFrom: url) {
                    let n = Int(min(Int64(sz), Int64(2 << 20)))
                    try? fh.seek(toOffset: UInt64(sz - Int64(n)))
                    let tail = (try? fh.read(upToCount: n)) ?? Data()
                    try? fh.close()
                    for (k, nm) in names {
                        core[k] = tail.range(of: Data(nm.utf8)) != nil
                    }
                }
                // 不在这里算整包 sha256：服务端只看 name/size/core，整包哈希会把纯聊天拖慢几十秒
                out.append([
                    "name": url.lastPathComponent,
                    "size": sz,
                    "core": core,
                ])
            }
            return out
        }.value
    }

    /// AI 改包前调用：识别本机游戏版本，库里缺该版本原版时自动同步，返回 gamever（如 1.39.13.16413）
    @discardableResult
    func ensureLocalOriginalSynced() async -> String {
        let cands = XQInjectService.gamePakCandidates()
        guard let newest = cands.max(by: { a, b in
            let va = XQInjectService.pakVersionKey(a.lastPathComponent)
            let vb = XQInjectService.pakVersionKey(b.lastPathComponent)
            for i in 0..<4 where va[i] != vb[i] { return va[i] < vb[i] }
            return false
        }) else { return deviceGameVer }
        let name = newest.lastPathComponent
        let ver = ((name as NSString).deletingPathExtension as NSString).lastPathComponent
            .replacingOccurrences(of: "game_patch_", with: "")
        await MainActor.run { deviceGameVer = ver }
        if clientConfig == nil { await loadConfig() }
        // 服务器库已有同版本原版：直接用版本号，不算整包 sha256、不上传，改包与点选项秒发
        let libVers = Set((clientConfig?.library ?? []).compactMap { $0.gamever })
        if !ver.isEmpty && libVers.contains(ver) { return ver }
        // 已判定为改过的/未收录的包：6 小时内不再自动重算重传（点「同步原版」手动按钮仍可强制）
        let negKey = "xq.originNeg." + ver
        if let ts = UserDefaults.standard.object(forKey: negKey) as? Double,
           Date().timeIntervalSince1970 - ts < 6 * 3600 { return ver }
        let libShas = Set((clientConfig?.library ?? []).compactMap { $0.sha256 })
        let sha = await XQInjectService.sha256HexAsync(of: newest)
        if !sha.isEmpty && libShas.contains(sha) { return ver }
        if !originBusy { await syncLocalOriginal(specific: newest) }
        let st = originStatus
        if st.contains("未同步成功") || st.contains("改过") || st.contains("失败") || st.contains("未被收录") {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: negKey)
        }
        await loadConfig()
        return ver
    }

    /// 读取本机 game 原版 pak，校验后上传到扫描节点，合格的原版会入库并同步主服务器
    func syncLocalOriginal(specific: URL? = nil) async {
        guard !originBusy, !busy else { return }
        originSyncRetryable = false
        await MainActor.run {
            originBusy = true
            originStatus = "正在扫描本机原版…"
        }
        defer { Task { @MainActor in self.originBusy = false } }
        do {
            guard SandboxAccess.probe() else { throw XQInjectError.noAccess }
            // 先确认服务器连得上：瞬时断网自动重试 3 次（1s / 1.8s 间隔）
            var reachable: URL?
            var netErr: Error = XQInjectError.badServer
            for attempt in 1...3 {
                do { reachable = try await resolveBase(); break }
                catch { netErr = error }
                if attempt < 3 {
                    await MainActor.run { originStatus = "网络没连上，第 \(attempt) 次重试…" }
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 900_000_000)
                }
            }
            guard reachable != nil else {
                originSyncRetryable = true
                let msg = XQInjectService.friendlyNetworkText(netErr)
                await MainActor.run { originStatus = "同步原版失败：\(msg)" }
                appendLog("同步原版失败：\(msg) [\((netErr as NSError).domain) \((netErr as NSError).code)]")
                return
            }
            let allCands = XQInjectService.gamePakCandidates()
            if allCands.isEmpty && specific == nil {
                await MainActor.run { originStatus = "没找到本机 game 原版 pak，请先打开一次游戏" }
                return
            }
            // 指定包时只处理该包；否则只认同一个「最新版本」
            let cands: [URL]
            if let one = specific {
                cands = [one]
            } else {
                let newestVer = allCands.map { XQInjectService.pakVersionKey($0.lastPathComponent) }
                    .max { (a: [Int], b: [Int]) -> Bool in
                        for i in 0..<4 where a[i] != b[i] { return a[i] < b[i] }
                        return false
                    } ?? [0, 0, 0, 0]
                cands = allCands.filter { XQInjectService.pakVersionKey($0.lastPathComponent) == newestVer }
            }
            appendLog("本机发现原版 pak：" + cands.map { $0.lastPathComponent }.joined(separator: "、"))
            await loadConfig()
            let libShas = Set((clientConfig?.library ?? []).compactMap { $0.sha256 })
            var tried = 0
            for url in cands {
                let name = url.lastPathComponent
                await MainActor.run { originStatus = "正在校验 \(name)…" }
                let sha = await XQInjectService.sha256HexAsync(of: url)
                if !sha.isEmpty, libShas.contains(sha) {
                    await MainActor.run { originStatus = "服务器已有此原版：\(name)" }
                    appendLog("本机原版已在服务器库：\(name)，无需上传")
                    return
                }
                if tried >= 4 { break }
                tried += 1
                let sz = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value) ?? 0
                let mb = String(format: "%.1f MB", Double(sz) / 1048576.0)
                await MainActor.run { originStatus = "正在上传 \(name)（\(mb)）…" }
                appendLog("上传本机原版：\(name) \(mb)")
                var lastErr = ""
                var ok = false
                for base in [XQInjectService.scanServer, XQInjectService.defaultServer, XQInjectService.fallbackServer] {
                    guard let u = URL(string: base) else { continue }
                    var code = 0
                    var obj: [String: Any] = [:]
                    do {
                        if base == XQInjectService.scanServer {
                            // 扫描节点：分片 + 断点续传（4G 抖动只重传单片，不重传整包）
                            obj = try await uploadPakChunked(base: base, file: url, name: name)
                            code = (obj["_http"] as? NSNumber)?.intValue ?? 0
                            obj.removeValue(forKey: "_http")
                        } else {
                            var req = URLRequest(url: u.appendingPathComponent("/api/scan"))
                            req.httpMethod = "POST"
                            req.timeoutInterval = 1800
                            req.setValue(name, forHTTPHeaderField: "X-XQ-Name")
                            req.setValue("ios", forHTTPHeaderField: "X-XQ-Platform")
                            applyAuth(&req)
                            let (data, resp) = try await session.upload(for: req, fromFile: url)
                            code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                            obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                        }
                    } catch {
                        lastErr = error.localizedDescription
                        continue
                    }
                    if code == 200, (obj["synced"] as? Bool) == true {
                        let badge = (obj["badge"] as? String) ?? "可用"
                        await MainActor.run { originStatus = "已保存到服务器：\(name)" }
                        appendLog("原版已保存到服务器：\(name)（\(badge)）")
                        ok = true
                        break
                    }
                    if (obj["remod"] as? Bool) == true {
                        appendLog("\(name) 是改过的包，跳过")
                        lastErr = "remod"
                        break
                    }
                    if code == 200 || code == 400 || code == 413 {
                        // server answered definitively about this pak; no need to try other lines
                        lastErr = (obj["error"] as? String) ?? "HTTP \(code)"
                        break
                    }
                    lastErr = (obj["error"] as? String) ?? "HTTP \(code)"
                }
                if ok {
                    await loadConfig()
                    return
                }
                if lastErr != "remod" {
                    appendLog("\(name) 未被收录：\(lastErr)")
                }
            }
            let topName = cands.first?.lastPathComponent ?? "pak"
            await MainActor.run { originStatus = "本机 \(topName) 未同步成功（改过、无效或网络问题），点重试" }
        } catch let e as XQInjectError {
            await MainActor.run { originStatus = e.localizedDescription }
            appendLog("同步原版失败：\(e.localizedDescription)")
        } catch {
            let msg = XQInjectService.friendlyNetworkText(error)
            await MainActor.run { originStatus = "同步原版失败：\(msg)" }
            appendLog("同步原版失败：\(msg) [\(error.localizedDescription)]")
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain { originSyncRetryable = true }
        }
    }

    /// 每天首次启动自动同步一次；只有真正走完流程才记账，「网络没连上」不记账，下次回前台/重开 App 自动再试
    func autoSyncOriginalIfNeeded() async {
        guard !originBusy, !busy else { return }
        let key = "xq.originSyncDay"
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let today = f.string(from: Date())
        if UserDefaults.standard.string(forKey: key) == today { return }
        await syncLocalOriginal()
        if !originSyncRetryable {
            UserDefaults.standard.set(today, forKey: key)
        }
    }

    // MARK: Chunked resumable upload to scan node

    /// 2MB/片上传到扫描节点，断网/切后台自动从服务器偏移续传；返回最终结果（含 _http）
    private func uploadPakChunked(base: String, file: URL, name: String) async throws -> [String: Any] {
        guard let host = URL(string: base) else { return ["error": "扫描节点地址无效", "_http": 0] }
        let sid = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16))
        let fm = FileManager.default
        let total = ((try? fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value) ?? 0
        guard total > 0 else { return ["error": "空文件", "_http": 400] }
        let fh = try FileHandle(forReadingFrom: file)
        defer { try? fh.close() }
        let chunkSize = 2 << 20
        var off: Int64 = 0
        var stalls = 0
        while off < total {
            try fh.seek(toOffset: UInt64(off))
            let data = try fh.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty { break }
            var moved = false
            var serverOff = off
            var lastMessage = "网络错误"
            for attempt in 1...5 {
                do {
                    var comps = URLComponents(string: base + "/api/scan")!
                    comps.queryItems = [URLQueryItem(name: "sid", value: sid),
                                        URLQueryItem(name: "off", value: String(off))]
                    var req = URLRequest(url: comps.url!)
                    req.httpMethod = "POST"
                    req.timeoutInterval = 60
                    req.setValue(name, forHTTPHeaderField: "X-XQ-Name")
                    req.setValue("ios", forHTTPHeaderField: "X-XQ-Platform")
                    req.setValue(XQInjectService.scanKey, forHTTPHeaderField: "X-XQ-Scan-Key")
                    applyAuth(&req)
                    req.httpBody = data
                    let (rd, rp) = try await session.data(for: req)
                    let code = (rp as? HTTPURLResponse)?.statusCode ?? 0
                    let obj = (try? JSONSerialization.jsonObject(with: rd)) as? [String: Any] ?? [:]
                    if code == 200, let st = obj["status"] as? String,
                       st == "chunk" || st == "resume",
                       let no = (obj["off"] as? NSNumber)?.int64Value {
                        serverOff = no
                        moved = true
                        break
                    }
                    lastMessage = (obj["error"] as? String) ?? "HTTP \(code)"
                    if code == 400 || code == 413 { return ["error": lastMessage, "_http": code] }
                } catch {
                    lastMessage = error.localizedDescription
                }
                try? await Task.sleep(nanoseconds: UInt64(700 * attempt) * 1_000_000)
            }
            guard moved else { return ["error": "分片上传失败：\(lastMessage)", "_http": 0] }
            if serverOff > total { serverOff = total }
            if serverOff <= off {
                stalls += 1
                if stalls > 5 { return ["error": "分片上传停滞", "_http": 0] }
            } else {
                stalls = 0
            }
            off = serverOff
            let pct = Int(Double(off) * 100.0 / Double(total))
            let doneMB = String(format: "%.1f", Double(off) / 1048576.0)
            await MainActor.run { self.originStatus = "正在上传 \(name)（\(pct)% · \(doneMB) MB）" }
        }
        await MainActor.run { self.originStatus = "正在校验并同步服务器…（约 10 秒）" }
        var comps = URLComponents(string: base + "/api/scan")!
        comps.queryItems = [URLQueryItem(name: "sid", value: sid),
                            URLQueryItem(name: "finish", value: "1")]
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue(name, forHTTPHeaderField: "X-XQ-Name")
        req.setValue("ios", forHTTPHeaderField: "X-XQ-Platform")
        req.setValue(XQInjectService.scanKey, forHTTPHeaderField: "X-XQ-Scan-Key")
        applyAuth(&req)
        req.httpBody = Data()
        let (rd, rp) = try await session.data(for: req)
        let code = (rp as? HTTPURLResponse)?.statusCode ?? 0
        var obj = (try? JSONSerialization.jsonObject(with: rd)) as? [String: Any] ?? [:]
        if obj.isEmpty { obj["error"] = "HTTP \(code)" }
        obj["_http"] = code
        return obj
    }

    // MARK: Download with retry

    /// 流式下载 137MB 成品：用 URLSessionDownloadTask 直接落盘（不把整包读进内存），
    /// 超时或断线时利用系统 resumeData 断点续传，避免 60 秒整体超时卡在「正在下载成品…」。
    private func downloadWithRetry(_ url: URL, to dst: URL, attempts: Int = 5) async throws {
        var last: Error = XQInjectError.downloadFailed("未知错误")
        var resumeData: Data?
        for i in 1...attempts {
            do {
                let tmp: URL = try await withCheckedThrowingContinuation { cont in
                    let task: URLSessionDownloadTask
                    if let rd = resumeData {
                        task = session.downloadTask(withResumeData: rd) { loc, resp, err in
                            self.finishDownload(loc: loc, resp: resp, err: err, cont: cont)
                        }
                    } else {
                        var req = URLRequest(url: url)
                        req.httpMethod = "GET"
                        req.timeoutInterval = 60   // 闲置超时，不是总时长上限
                        self.applyAuth(&req)
                        task = self.session.downloadTask(with: req) { loc, resp, err in
                            self.finishDownload(loc: loc, resp: resp, err: err, cont: cont)
                        }
                    }
                    task.resume()
                }
                if FileManager.default.fileExists(atPath: dst.path) {
                    try? FileManager.default.removeItem(at: dst)
                }
                try FileManager.default.moveItem(at: tmp, to: dst)
                let sz = (try? FileManager.default.attributesOfItem(atPath: dst.path)[.size] as? NSNumber)?.intValue ?? 0
                guard sz > 1024 else { throw XQInjectError.downloadFailed("文件过小") }
                appendLog("成品已下载（\(String(format: "%.1f MB", Double(sz) / 1048576.0))）")
                return
            } catch {
                last = error
                let ns = error as NSError
                if let rd = ns.userInfo[NSURLSessionDownloadTaskResumeData] as? Data, rd.count > 0 {
                    resumeData = rd
                }
                if ns.code == 403, let b = try? await resolveBase() {
                    _ = try? await ensureAccess(base: b, force: true)
                    resumeData = nil
                    appendLog("下载第 \(i) 次 403：已刷新授权，重试…")
                } else if ns.code == 416 {
                    resumeData = nil
                    appendLog("下载第 \(i) 次续传区间失效：重新从头下载…")
                } else {
                    appendLog("下载第 \(i) 次中断：\(error.localizedDescription)，\(resumeData != nil ? "断点续传" : "重试")…")
                }
                try await Task.sleep(nanoseconds: UInt64(500 * i) * 1_000_000)
            }
        }
        throw XQInjectError.downloadFailed(last.localizedDescription)
    }

    private func finishDownload(loc: URL?, resp: URLResponse?, err: Error?,
                                cont: CheckedContinuation<URL, Error>) {
        if let err {
            cont.resume(throwing: err)
            return
        }
        guard let loc else {
            cont.resume(throwing: XQInjectError.downloadFailed("下载无临时文件"))
            return
        }
        if let h = resp as? HTTPURLResponse {
            guard (200..<300).contains(h.statusCode) else {
                let e = NSError(domain: NSURLErrorDomain, code: h.statusCode,
                                userInfo: [NSLocalizedDescriptionKey: "HTTP \(h.statusCode)"])
                cont.resume(throwing: e)
                return
            }
        }
        cont.resume(returning: loc)
    }

    // MARK: Locate game pak

    static func locateGamePak(preferredName: String? = nil) throws -> URL {
        let fm = FileManager.default
        var roots: [String] = []
        // 26.5: parent Application dir is sandboxed; activate the game container
        // directly via MCM class 2.
        for gameID in ["com.tencent.tmgp.pubgmhd", "com.tencent.tmgp.pubgm"] {
            if let path = MCMActivateContainerPath(2, gameID, false, nil),
               !roots.contains(path) {
                roots.append(path)
            }
        }
        let apps = ContainerStore.containersFromFilesystem()
        let preferred = apps.filter { $0.bundleID.contains("pubgmhd") || $0.bundleID.contains("tmgp.pubg") || $0.name.contains("和平") }
        for app in preferred + apps.filter({ !preferred.contains($0) }) {
            if !roots.contains(app.containerPath) { roots.append(app.containerPath) }
        }
        for root in roots {
            SandboxAccess.release(SandboxAccess.grant(path: root))
            let paks = (root as NSString).appendingPathComponent("Documents/ShadowTrackerExtra/Saved/Paks")
            if let hit = pickPak(inDir: paks, preferredName: preferredName, fm: fm) { return hit }
            if let hit = findPakRecursive(under: root, depth: 5, preferredName: preferredName, fm: fm) { return hit }
        }
        throw XQInjectError.noGamePak
    }

    private static func isUsablePak(_ path: String, fm: FileManager) -> Bool {
        guard let attributes = try? fm.attributesOfItem(atPath: path),
              let size = attributes[.size] as? NSNumber,
              size.int64Value > 100_000 else { return false }
        return true
    }

    private static func pickPak(inDir dir: String, preferredName: String?, fm: FileManager) -> URL? {
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return nil }
        if let want = preferredName, names.contains(want) {
            let p = (dir as NSString).appendingPathComponent(want)
            if isUsablePak(p, fm: fm) { return URL(fileURLWithPath: p) }
        }
        let patches = names.filter { $0.hasPrefix("game_patch_") && $0.hasSuffix(".pak") }.sorted()
        for n in patches.reversed() {
            let p = (dir as NSString).appendingPathComponent(n)
            if isUsablePak(p, fm: fm) { return URL(fileURLWithPath: p) }
        }
        return nil
    }

    private static func findPakRecursive(under dir: String, depth: Int, preferredName: String?, fm: FileManager) -> URL? {
        guard depth >= 0, let names = try? fm.contentsOfDirectory(atPath: dir) else { return nil }
        var subdirs: [String] = []
        for n in names {
            let p = (dir as NSString).appendingPathComponent(n)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: p, isDirectory: &isDir) else { continue }
            if isDir.boolValue { subdirs.append(p); continue }
            if n.hasSuffix(".pak"),
               preferredName == nil || n == preferredName || n.hasPrefix("game_patch_"),
               isUsablePak(p, fm: fm) {
                return URL(fileURLWithPath: p)
            }
        }
        for sub in subdirs {
            if let hit = findPakRecursive(under: sub, depth: depth - 1, preferredName: preferredName, fm: fm) {
                return hit
            }
        }
        return nil
    }

    // MARK: Backup + atomic replace

    static func backupAndReplace(target: URL, with source: URL) throws {
        let fm = FileManager.default
        let dir = target.deletingLastPathComponent()
        let backup = dir.appendingPathComponent(".xqbak_\(target.lastPathComponent)")
        if fm.fileExists(atPath: target.path) {
            if fm.fileExists(atPath: backup.path) { try? fm.removeItem(at: backup) }
            try fm.copyItem(at: target, to: backup)
            log("xq: 原 pak 已备份：\(backup.lastPathComponent)")
        }
        let staging = dir.appendingPathComponent(".xqstage_\(UUID().uuidString)")
        do {
            try fm.copyItem(at: source, to: staging)
            if fm.fileExists(atPath: target.path) {
                try fm.replaceItemAt(target, withItemAt: staging, backupItemName: nil, options: [])
            } else {
                try fm.moveItem(at: staging, to: target)
            }
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    // MARK: - AI 成品自动注入进游戏（带实时进度）

    @Published var autoInjectBusy = false
    @Published var autoInjectStatus = ""
    @Published var injectProgress: Double = 0
    @Published var injectStage = "就绪"

    /// 流式下载并显示真实百分比（1GB 包不进内存）
    private func downloadStream(_ url: URL, to dst: URL) async throws {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 120
        applyAuth(&req)
        if FileManager.default.fileExists(atPath: dst.path) { try? FileManager.default.removeItem(at: dst) }
        guard FileManager.default.createFile(atPath: dst.path, contents: nil) else {
            throw XQInjectError.downloadFailed("无法创建临时文件")
        }
        let dl = XQStreamDownloadDelegate()
        dl.handle = try FileHandle(forWritingTo: dst)
        var lastReport = 0.0
        dl.onProgress = { pct in
            let p = min(0.72, pct * 0.72)
            if p - lastReport >= 0.01 {
                lastReport = p
                Task { @MainActor in self.injectProgress = p }
            }
        }
        let dlSession = URLSession(configuration: .default, delegate: dl, delegateQueue: nil)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            dl.completion = { res in
                switch res {
                case .success: cont.resume()
                case .failure(let e): cont.resume(throwing: e)
                }
            }
            dlSession.dataTask(with: req).resume()
        }
        try? dl.handle?.close()
        guard dl.got > 1024 else { throw XQInjectError.downloadFailed("文件过小") }
        await MainActor.run { injectProgress = 0.72 }
        appendLog("成品已下载（\(String(format: "%.1f MB", Double(dl.got) / 1048576.0))）")
    }

    /// 把 AI 改好的成品 pak 下载后直接替换进手机游戏目录（复用同一套容器授权与备份流程）
    func applyRemotePak(_ urlString: String, label: String = "AI 成品") async -> String {
        guard !autoInjectBusy else { return "正在注入中，请稍候…" }
        await MainActor.run {
            autoInjectBusy = true
            injectProgress = 0.02
            injectStage = "正在连接服务器…"
            autoInjectStatus = "准备注入"
        }
        defer { Task { @MainActor in autoInjectBusy = false } }
        do {
            guard SandboxAccess.probe() else {
                await MainActor.run { injectStage = "权限未就绪" }
                return "文件权限未就绪。请重开 App 等解锁完成后再点「直接帮我注入游戏」。"
            }
            let base = try await resolveBase()
            _ = try await ensureAccess(base: base)
            guard let url = URL(string: urlString), url.scheme != nil else {
                return "成品下载链接无效：\(urlString)"
            }
            await MainActor.run { injectStage = "正在下载成品…" }
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("xq_ai_inject_\(UUID().uuidString).pak")
            do {
                try await downloadStream(url, to: tmp)
            } catch {
                // 流式下载失败时退回系统断点续传下载
                try await downloadWithRetry(url, to: tmp)
            }
            defer { try? FileManager.default.removeItem(at: tmp) }
            await MainActor.run {
                injectProgress = 0.78
                injectStage = "正在定位游戏 pak…"
            }
            let dv = XQInjectService.pakVersionKey(url.lastPathComponent)
            // 优先覆盖手机里与成品同名的完整核心包（增量热更包保留不动），避免版本门禁误拒
            let target: URL
            if let named = try? XQInjectService.locateGamePak(preferredName: url.lastPathComponent),
               XQInjectService.pakVersionKey(named.lastPathComponent) == dv {
                target = named
            } else {
                let fallback = try XQInjectService.locateGamePak()
                let tv = XQInjectService.pakVersionKey(fallback.lastPathComponent)
                if dv != [0, 0, 0, 0] && tv != [0, 0, 0, 0] && dv != tv {
                    return "手机里没找到成品对应的完整包（成品 \(url.lastPathComponent)，当前最新 \(fallback.lastPathComponent)），已取消覆盖。请先同步完整原版再让我改。"
                }
                target = fallback
            }
            await MainActor.run {
                lastTargetPath = target.path
                injectProgress = 0.85
                injectStage = "正在获取容器权限…"
            }
            appendLog("目标：\(target.path)")
            let handle = SandboxAccess.grant(path: target.deletingLastPathComponent().path)
            appendLog("容器授权 backend=\(SandboxAccess.backend.displayName) handle=\(handle)")
            defer { SandboxAccess.release(handle) }
            if handle < 0 {
                await MainActor.run { injectStage = "授权失败" }
                return "文件权限授权失败（\(SandboxAccess.backend.displayName) handle=\(handle)），请重开 App 后重试。"
            }
            await MainActor.run {
                injectProgress = 0.92
                injectStage = "正在备份并写入游戏目录…"
            }
            try XQInjectService.backupAndReplace(target: target, with: tmp)
            let ok = "已直接注入进游戏：\(target.lastPathComponent)\n请退出并重新打开游戏生效。"
            appendLog(ok)
            await MainActor.run {
                injectProgress = 1.0
                injectStage = "注入完成"
                autoInjectStatus = "已注入"
            }
            return ok
        } catch let e as XQInjectError {
            let msg = "自动注入失败：\(e.localizedDescription)\n成品仍在服务器，可点「下载成品」手动替换或重试。"
            appendLog(msg)
            await MainActor.run { injectStage = "注入失败"; autoInjectStatus = "注入失败" }
            return msg
        } catch {
            let msg = "自动注入失败：\(error.localizedDescription)\n成品仍在服务器，可点「下载成品」手动替换或重试。"
            appendLog(msg)
            await MainActor.run { injectStage = "注入失败"; autoInjectStatus = "注入失败" }
            return msg
        }
    }

    // MARK: - 还原原版 pak（把注入前的备份换回游戏目录）

    /// 服务端下发的还原目标 → 具体 pak 文件名；功能键/all 都不指定（用最近改过的包）。
    static func pakNameForRestoreTarget(_ t: String) -> String? {
        let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || s == "all" { return nil }
        if s.hasSuffix(".pak") || s.contains("1.39.13.") || s.contains("map_mode_") { return s }
        return nil   // speed/nertou/metro 等功能键：全局功能都改在同一个完整核心包上
    }

    /// 把注入前的原版备份（.xqbak_<name>）换回游戏目录，等价于「不想玩了，改回原版」。
    /// target 为服务端解析出的目标（功能键 / 具体包名 / all）：有 .xqbak_ 备份的包都还原，
    /// 具体包名时优先精确匹配；回执只说人话，不再吐沙盒绝对路径。
    func restoreOriginalPak(target: String = "all") async -> String {
        guard SandboxAccess.probe() else {
            return "文件权限未就绪，请重开 App 等解锁完成后再试。"
        }
        do {
            let preferred = XQInjectService.pakNameForRestoreTarget(target)
            let found = try XQInjectService.locateGamePak(preferredName: preferred)
            let dir = found.deletingLastPathComponent()
            let fm = FileManager.default
            let backup = dir.appendingPathComponent(".xqbak_\(found.lastPathComponent)")
            guard fm.fileExists(atPath: backup.path) else {
                return "没找到原版备份（\(backup.lastPathComponent)）。只有通过小秋注入过的包才有备份，可能还没注入过或备份被清理了。"
            }
            let target = found
            await MainActor.run {
                autoInjectBusy = true
                injectProgress = 0.15
                injectStage = "正在还原原版…"
            }
            defer { Task { @MainActor in autoInjectBusy = false } }
            let handle = SandboxAccess.grant(path: dir.path)
            defer { SandboxAccess.release(handle) }
            if handle < 0 {
                await MainActor.run { injectStage = "授权失败" }
                return "文件权限授权失败（\(SandboxAccess.backend.displayName) handle=\(handle)），请重开 App 后重试。"
            }
            let tgt = target
            let bkp = backup
            let msg: String = try await Task.detached(priority: .userInitiated) {
                let f = FileManager.default
                let d = tgt.deletingLastPathComponent()
                // 当前改过的包另存一份，方便还想改时找回
                let mod = d.appendingPathComponent(".xqmod_\(tgt.lastPathComponent)")
                if f.fileExists(atPath: mod.path) { try? f.removeItem(at: mod) }
                try? f.copyItem(at: tgt, to: mod)
                let staging = d.appendingPathComponent(".xqstage_restore_\(UUID().uuidString)")
                try f.copyItem(at: bkp, to: staging)
                do {
                    try f.replaceItemAt(tgt, withItemAt: staging, backupItemName: nil, options: [])
                } catch {
                    try? f.removeItem(at: staging)
                    throw error
                }
                return "已还原原版：\(tgt.lastPathComponent)，退出游戏重开就生效。"
            }.value
            appendLog(msg)
            await MainActor.run {
                injectProgress = 1.0
                injectStage = "还原完成"
                autoInjectStatus = "已还原"
            }
            return msg
        } catch let e as XQInjectError {
            return "还原失败：\(e.localizedDescription)"
        } catch {
            return "还原失败：\(error.localizedDescription)"
        }
    }
}

/// 流式下载代理：按网络块落盘并回报百分比，避免 1GB 包进内存
private final class XQStreamDownloadDelegate: NSObject, URLSessionDataDelegate {
    var handle: FileHandle?
    var total: Int64 = 0
    var got: Int64 = 0
    var onProgress: ((Double) -> Void)?
    var completion: ((Result<Void, Error>) -> Void)?

    private func finish(_ res: Result<Void, Error>) {
        let cb = completion
        completion = nil
        cb?(res)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(.failure(XQInjectError.downloadFailed("HTTP \(http.statusCode)")))
            completionHandler(.cancel)
            return
        }
        total = response.expectedContentLength
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try handle?.write(contentsOf: data)
        } catch {
            finish(.failure(error))
            dataTask.cancel()
            return
        }
        got += Int64(data.count)
        if total > 0 { onProgress?(Double(got) / Double(total)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error {
            finish(.failure(error))
        } else {
            finish(.success(()))
        }
    }
}
