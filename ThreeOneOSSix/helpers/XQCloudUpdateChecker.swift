import Foundation
import SwiftUI
import UIKit

/// 云端强制更新 / 公告检查器。
/// 云端下发配置的 latest / force / update_url / update_note /
/// announce / announce_ver 由 POST /api/client 热更新，App 冷启动与回前台各拉取一次。
enum XQCloudUpdateChecker {
    static let announceSeenKey = "xq.announce_seen"
    static let lastCheckKey = "xq.cloud_update_check"

    struct Prompt: Identifiable {
        let id = UUID()
        let version: String
        let force: Bool
        let url: URL?
        let note: String
    }

    private struct CloudPayload: Decodable {
        let latest: String?
        let force: Bool?
        let updateURL: String?
        let updateNote: String?
        let announce: String?
        let announceVer: Int?

        enum CodingKeys: String, CodingKey {
            case latest, force, announce
            case updateURL = "update_url"
            case updateNote = "update_note"
            case announceVer = "announce_ver"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // latest 既兼容旧整数（2），也兼容语义版本号（"3.2.14"）
            if let n = try? c.decode(Int.self, forKey: .latest) {
                latest = String(n)
            } else {
                latest = try? c.decode(String.self, forKey: .latest)
            }
            force = try? c.decode(Bool.self, forKey: .force)
            updateURL = try? c.decode(String.self, forKey: .updateURL)
            updateNote = try? c.decode(String.self, forKey: .updateNote)
            announce = try? c.decode(String.self, forKey: .announce)
            announceVer = try? c.decode(Int.self, forKey: .announceVer)
        }
    }

    struct Result {
        var prompt: Prompt?
        var announce: String?
        /// 云端给过有效响应（即便无需更新）；此时不再回退 Gitee 更新检查
        var reachable = false
    }

    static func fetch() async -> Result {
        var out = Result()
        let base = XQInjectService.defaultServer
        guard let url = URL(string: base + "/api/client") else { return out }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(XQInjectService.deviceUID, forHTTPHeaderField: "X-XQ-UID")
        req.setValue("xq-ios", forHTTPHeaderField: "X-XQ-Client")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let cfg = try? JSONDecoder().decode(CloudPayload.self, from: data) else {
            return out
        }
        out.reachable = true

        if let latest = cfg.latest?.trimmingCharacters(in: .whitespacesAndNewlines),
           !latest.isEmpty,
           isNewer(latest, than: AppInfo.appVersion) {
            let link = cfg.updateURL?.trimmingCharacters(in: .whitespacesAndNewlines)
            let u = link.flatMap { $0.hasPrefix("itms-services://") || $0.hasPrefix("http") ? URL(string: $0) : nil }
            out.prompt = Prompt(
                version: latest,
                force: cfg.force ?? false,
                url: u,
                note: cfg.updateNote ?? ""
            )
        }

        // 公告每次进入 App / 回到前台都弹，不做已读去重
        let text = (cfg.announce ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            out.announce = text
        }
        _ = cfg.announceVer ?? 0
        return out
    }

    /// 版本比较：兼容云端旧整数版本（1/2）与语义版本（"3.2.14"）。
    static func isNewer(_ remote: String, than local: String) -> Bool {
        let r = parts(remote)
        let l = parts(local)
        guard !r.isEmpty, !l.isEmpty else { return false }
        // 旧云端整数 1/2 是网页时代版本号，App 已是 3.x，避免误弹
        if r.count == 1 && r[0] <= 2 && l[0] >= 3 { return false }
        let n = max(r.count, l.count)
        for i in 0..<n {
            let a = i < r.count ? r[i] : 0
            let b = i < l.count ? l[i] : 0
            if a != b { return a > b }
        }
        return false
    }

    private static func parts(_ v: String) -> [Int] {
        let core = v.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "v", with: "")
            .split(separator: "-").first.map(String.init) ?? v
        return core.split(separator: ".").compactMap { Int($0.filter(\.isNumber)) }
    }
}

/// 强制更新遮罩：没有取消按钮、不允许滑动关闭，只有「立即更新」。
struct XQForceUpdateScreen: View {
    let prompt: XQCloudUpdateChecker.Prompt

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "arrow.triangle.2.circlepath.icloud.fill")
                .font(.system(size: 56))
                .foregroundColor(.blue)
            Text("发现新版本 \(prompt.version)")
                .font(.title2.bold())
            Text("当前版本 \(AppInfo.appVersion) · 必须更新后才能继续使用")
                .font(.subheadline)
                .foregroundColor(.secondary)
            if !prompt.note.isEmpty {
                Text(prompt.note)
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(14)
            }
            if let url = prompt.url {
                Button {
                    UIApplication.shared.open(url)
                } label: {
                    Text("立即更新")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
            } else {
                Text("更新地址尚未配置，请联系管理员")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(24)
        .background(Color(.systemBackground).ignoresSafeArea())
        .interactiveDismissDisabled(true)
    }
}
