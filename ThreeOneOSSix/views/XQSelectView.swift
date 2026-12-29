import SwiftUI
import UIKit

/// 「选择」页（3.2.26）：勾选功能 + 武器 → 下一步 · 进入注入
struct XQSelectView: View {
    @StateObject private var service = XQInjectService()
    @State private var picked: Set<String> = []
    @State private var colorID: Int = 3
    @State private var configFile: String?
    @State private var configZone: String = ""
    @State private var guns: Set<String> = []
    @State private var didInit = false
    @State private var accessReady = true
    @State private var showLegacy = false
    @State private var fovDraft = "1.1"
    @State private var speedDraft = "1.5"

    private let accent = Color(red: 1.0, green: 0.45, blue: 0.18)
    private let accentDeep = Color(red: 0.96, green: 0.26, blue: 0.36)
    private let weaponOptions = ["M134 强锁", "AUG", "M249", "QBZ191", "M416", "AA12_Boss"]

    private var presets: [XQPreset] {
        (service.clientConfig?.presets ?? []).filter { $0.hidden != true }
    }
    private var colors: [XQColor] {
        (service.clientConfig?.colors ?? []).filter { $0.id != 1 }
    }
    private var pickedPresets: [XQPreset] {
        presets.filter { picked.contains($0.id) }
    }
    private var needsColor: Bool {
        pickedPresets.contains { $0.page == "nertou" || $0.page == "beauty" || $0.color != nil }
    }
    private var needsBeauty: Bool {
        pickedPresets.contains { $0.page == "beauty" }
    }
    private var needsFov: Bool {
        pickedPresets.contains { $0.id == "fov" || $0.tune == "fov" }
    }
    private var needsSpeed: Bool {
        pickedPresets.contains { $0.id == "speed" || $0.tune == "speed" }
    }
    private var officialConfigs: [String] {
        service.clientConfig?.configs ?? []
    }
    private var myConfigs: [String] {
        service.clientConfig?.myConfigs ?? []
    }
    private var pickedColor: XQColor? {
        guard needsColor else { return nil }
        return colors.first { $0.id == colorID } ?? colors.first
    }
    private var canInject: Bool {
        !pickedPresets.isEmpty && !service.busy
    }

    var body: some View {
        ZStack {
            backgroundLayer
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    headerHint
                    if !accessReady { accessBanner }
                    if presets.isEmpty {
                        loadingCard
                    } else {
                        sectionLabel("功能", "可多选")
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: 10),
                                GridItem(.flexible(), spacing: 10)
                            ],
                            spacing: 10
                        ) {
                            ForEach(presets) { p in
                                tile(p)
                            }
                        }
                        if needsColor { colorSection }
                        if needsFov || needsSpeed { tuneSection }
                        if needsBeauty { configSection }
                    }
                    sectionLabel("武器", "可多选，不选则不改枪")
                    weaponSection
                    aiCard
                    if service.busy || !service.logLines.isEmpty { statusCard }
                    injectButton
                    if !pickedPresets.isEmpty {
                        Text(selectionSummary)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("选择")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button("重置") { resetSelection() }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.secondary)
                Button {
                    showLegacy = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .tint(accent)
            }
        }
        .sheet(isPresented: $showLegacy) { XQInjectView() }
        .task {
            fovDraft = UserDefaults.standard.string(forKey: "xq.fovMul") ?? "1.1"
            speedDraft = UserDefaults.standard.string(forKey: "xq.speed") ?? "1.5"
            await service.loadConfig()
            initSelectionIfNeeded()
            let ok = await Task.detached(priority: .userInitiated) { SandboxAccess.probe() }.value
            await MainActor.run { accessReady = ok }
        }
    }

    // MARK: - Background

    private var backgroundLayer: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()
            LinearGradient(
                colors: [accent.opacity(0.16), Color.clear],
                startPoint: .topTrailing,
                endPoint: .center
            )
            .ignoresSafeArea()
            Circle()
                .fill(Color(red: 0.62, green: 0.36, blue: 0.98).opacity(0.12))
                .frame(width: 280, height: 280)
                .blur(radius: 80)
                .offset(x: -150, y: 220)
        }
    }

    // MARK: - Header

    private var headerHint: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(accent)
                .frame(width: 8, height: 8)
            Text("勾选这次要注入的功能")
                .font(.system(size: 12.5, weight: .bold))
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .bold))
                Text("AI 观察中")
                    .font(.system(size: 10.5, weight: .bold))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(.tertiarySystemGroupedBackground))
            .foregroundColor(.secondary)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.primary.opacity(0.05), lineWidth: 1)
        )
        .cornerRadius(14)
    }

    private var accessBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .foregroundColor(.orange)
            Text("文件权限暂不可用：请先在首页完成解锁授权，或重开 App 后重试")
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.orange.opacity(0.10))
        .cornerRadius(14)
    }

    private var loadingCard: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("正在从云端读取功能列表…")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(18)
    }

    private func sectionLabel(_ title: String, _ sub: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(size: 14, weight: .heavy))
            Text(sub)
                .font(.caption2)
                .foregroundColor(.secondary)
            Spacer()
        }
        .padding(.leading, 2)
    }

    // MARK: - Tiles

    private func tile(_ p: XQPreset) -> some View {
        let on = picked.contains(p.id)
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if on { picked.remove(p.id) } else { picked.insert(p.id) }
            saveSelection()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: iconName(for: p))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(on ? .white : accent)
                        .frame(width: 27, height: 27)
                        .background(on ? Color.white.opacity(0.22) : accent.opacity(0.14))
                        .cornerRadius(8)
                    Spacer()
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(on ? .white : Color.primary.opacity(0.18))
                }
                Text(p.name)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(on ? .white : .primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let d = p.desc, !d.isEmpty {
                    Text(d)
                        .font(.system(size: 10.5))
                        .foregroundColor(on ? Color.white.opacity(0.88) : .secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
            .padding(11)
            .background(
                Group {
                    if on {
                        LinearGradient(
                            colors: [accent, accent.opacity(0.78)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    } else {
                        Color(.secondarySystemGroupedBackground)
                    }
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(on ? accent : Color.primary.opacity(0.06), lineWidth: on ? 1.5 : 1)
            )
            .cornerRadius(16)
            .shadow(
                color: on ? accent.opacity(0.30) : Color.black.opacity(0.04),
                radius: on ? 10 : 6, x: 0, y: on ? 5 : 2
            )
        }
        .buttonStyle(.plain)
    }

    private func iconName(for p: XQPreset) -> String {
        switch p.id {
        case "nertou": return "eye.fill"
        case "nertou_toushi": return "eye"
        case "nertou_erji": return "headphones"
        case "classic": return "wand.and.stars"
        case "weishiti": return "cube.transparent"
        case "antenna": return "antenna.radiowaves.left.and.right"
        case "broadcast": return "megaphone.fill"
        case "metro_white": return "tram.fill"
        case "metro_gold": return "crown.fill"
        case "quality": return "square.stack.3d.up.fill"
        case "cover": return "shield.lefthalf.filled"
        case "fov": return "viewfinder"
        case "speed": return "bolt.fill"
        default:
            switch p.page {
            case "nertou": return "eye.fill"
            case "beauty": return "sparkles"
            case "func": return "slider.horizontal.3"
            default: return "cube.fill"
            }
        }
    }

    // MARK: - Color

    private var colorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("颜色", "透视 / 美化生效")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(colors) { c in
                        let on = (pickedColor?.id ?? -1) == c.id
                        Button {
                            colorID = c.id
                            UserDefaults.standard.set(c.id, forKey: "xq.sel.color")
                        } label: {
                            Text(c.name)
                                .font(.system(size: 12.5, weight: .bold))
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .background(
                                    Group {
                                        if on {
                                            LinearGradient(
                                                colors: [accent, accentDeep],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        } else {
                                            Color(.secondarySystemGroupedBackground)
                                        }
                                    }
                                )
                                .foregroundColor(on ? .white : .primary)
                                .overlay(
                                    Capsule().stroke(on ? Color.clear : Color.primary.opacity(0.08), lineWidth: 1)
                                )
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - Tune (fov / speed)

    private var tuneSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("参数", "已选广角 / 加速")
            VStack(alignment: .leading, spacing: 10) {
                if needsFov {
                    HStack(spacing: 8) {
                        Text("广角倍数")
                            .font(.system(size: 13, weight: .bold))
                        Spacer(minLength: 4)
                        TextField("1.1", text: $fovDraft)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.center)
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .frame(width: 70)
                            .padding(.vertical, 6)
                            .background(Color(.tertiarySystemGroupedBackground))
                            .cornerRadius(8)
                        Text("倍")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .onChange(of: fovDraft) { v in
                        UserDefaults.standard.set(v, forKey: "xq.fovMul")
                    }
                }
                if needsSpeed {
                    HStack(spacing: 8) {
                        Text("加速倍率")
                            .font(.system(size: 13, weight: .bold))
                        Spacer(minLength: 4)
                        TextField("1.5", text: $speedDraft)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.center)
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .frame(width: 70)
                            .padding(.vertical, 6)
                            .background(Color(.tertiarySystemGroupedBackground))
                            .cornerRadius(8)
                        Text("倍")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .onChange(of: speedDraft) { v in
                        UserDefaults.standard.set(v, forKey: "xq.speed")
                    }
                }
                Text("广角 1.0~1.4，加速 1.0~3.0（1.0 = 原版）")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Color.primary.opacity(0.05), lineWidth: 1)
            )
            .cornerRadius(14)
        }
    }

    // MARK: - Beauty config

    private var configSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("美化配置", "经典 / 伪实体需要")
            VStack(alignment: .leading, spacing: 8) {
                if officialConfigs.isEmpty && myConfigs.isEmpty {
                    Text("云端暂无美化配置，可在「高级」完整页面里上传到我的云端")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                if !officialConfigs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(officialConfigs, id: \.self) { n in
                                configChip(n, zone: "shared")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                if !myConfigs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(myConfigs, id: \.self) { n in
                                configChip(n, zone: "mine")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                if let cf = configFile, !cf.isEmpty {
                    Text("已选：\(cf)（\(configZone == "shared" ? "官方共享" : "我的云端")）")
                        .font(.caption2)
                        .foregroundColor(accent)
                }
            }
        }
    }

    private func configChip(_ n: String, zone: String) -> some View {
        let on = configFile == n && configZone == zone
        return Button {
            if on {
                configFile = nil
                configZone = ""
            } else {
                configFile = n
                configZone = zone
            }
            saveSelection()
        } label: {
            Text(n)
                .font(.system(size: 12, weight: .bold))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    Group {
                        if on {
                            LinearGradient(
                                colors: [accent, accentDeep],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        } else {
                            Color(.secondarySystemGroupedBackground)
                        }
                    }
                )
                .foregroundColor(on ? .white : .primary)
                .overlay(
                    Capsule().stroke(on ? Color.clear : Color.primary.opacity(0.08), lineWidth: 1)
                )
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Weapons

    private var weaponSection: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(weaponOptions, id: \.self) { w in
                    let on = guns.contains(w)
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        if on { guns.remove(w) } else { guns.insert(w) }
                        saveSelection()
                    } label: {
                        Text(w)
                            .font(.system(size: 12.5, weight: .bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                Group {
                                    if on {
                                        LinearGradient(
                                            colors: [accent, accentDeep],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    } else {
                                        Color(.secondarySystemGroupedBackground)
                                    }
                                }
                            )
                            .foregroundColor(on ? .white : .primary)
                            .overlay(
                                Capsule().stroke(on ? Color.clear : Color.primary.opacity(0.08), lineWidth: 1)
                            )
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - AI entry

    private var aiCard: some View {
        NavigationLink {
            XQAIChatView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(accent)
                    .frame(width: 34, height: 34)
                    .background(accent.opacity(0.18))
                    .cornerRadius(11)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("让 AI 帮我选")
                            .font(.system(size: 13.5, weight: .heavy))
                            .foregroundColor(.primary)
                        Text("待接入")
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.08))
                            .foregroundColor(.secondary)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    Text("说一句话，自动勾选功能 + 选武器")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.secondary)
            }
            .padding(13)
            .background(
                LinearGradient(
                    colors: [accent.opacity(0.16),
                             Color(red: 0.62, green: 0.36, blue: 0.98).opacity(0.14)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18)
                    .stroke(Color(red: 1.0, green: 0.72, blue: 0.52).opacity(0.42), lineWidth: 1)
            )
            .cornerRadius(18)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Status / Log

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(service.busy ? Color.orange : Color(red: 0.20, green: 0.72, blue: 0.45))
                    .frame(width: 7, height: 7)
                Text("状态：\(service.statusText)")
                    .font(.caption.bold())
            }
            if !service.logLines.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(service.logLines, id: \.self) { line in
                            Text(line)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                .padding(10)
                .background(Color(.tertiarySystemGroupedBackground))
                .cornerRadius(12)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(Color.primary.opacity(0.05), lineWidth: 1)
        )
        .cornerRadius(18)
    }

    // MARK: - CTA

    private var injectButton: some View {
        Button {
            guard canInject else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            saveSelection()
            let ps = pickedPresets
            let c = pickedColor
            let beauty = needsBeauty
            Task {
                await service.inject(
                    presets: ps,
                    color: c,
                    pakID: nil,
                    configFile: beauty ? configFile : nil,
                    configZone: beauty ? configZone : nil,
                    guns: Array(guns)
                )
            }
        } label: {
            HStack(spacing: 9) {
                if service.busy {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 17, weight: .bold))
                }
                Text(service.busy ? service.statusText : "下一步 · 进入注入")
                    .font(.system(size: 17, weight: .heavy))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(
                Group {
                    if canInject || service.busy {
                        LinearGradient(
                            colors: [accent, accentDeep],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    } else {
                        LinearGradient(
                            colors: [Color.gray.opacity(0.55), Color.gray.opacity(0.45)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    }
                }
            )
            .foregroundColor(.white)
            .cornerRadius(18)
            .shadow(color: canInject ? accent.opacity(0.35) : Color.clear, radius: 12, x: 0, y: 6)
        }
        .disabled(!canInject)
        .buttonStyle(.plain)
    }

    // MARK: - Selection helpers

    private var selectionSummary: String {
        let feats = pickedPresets.map { $0.name }.joined(separator: " · ")
        if guns.isEmpty {
            return "已选 \(pickedPresets.count) 项：\(feats)"
        }
        let g = weaponOptions.filter { guns.contains($0) }.joined(separator: " · ")
        return "已选 \(pickedPresets.count) 项：\(feats) ｜ 武器：\(g)"
    }

    private func initSelectionIfNeeded() {
        guard !didInit else { return }
        didInit = true
        let ids = Set(presets.map { $0.id })
        let saved = UserDefaults.standard.stringArray(forKey: "xq.sel.picked") ?? []
        var set = Set(saved.filter { ids.contains($0) })
        if set.isEmpty {
            if ids.contains("nertou") {
                set = ["nertou"]
            } else if let f = presets.first {
                set = [f.id]
            }
        }
        picked = set
        let c = UserDefaults.standard.integer(forKey: "xq.sel.color")
        colorID = c == 0 ? 3 : c
        let g = UserDefaults.standard.stringArray(forKey: "xq.sel.guns") ?? []
        guns = Set(g)
        let cf = UserDefaults.standard.string(forKey: "xq.sel.configFile") ?? ""
        let cz = UserDefaults.standard.string(forKey: "xq.sel.configZone") ?? ""
        if !cf.isEmpty {
            configFile = cf
            configZone = cz
        } else if let first = officialConfigs.first {
            configFile = first
            configZone = "shared"
        }
    }

    private func saveSelection() {
        let d = UserDefaults.standard
        d.set(Array(picked), forKey: "xq.sel.picked")
        d.set(colorID, forKey: "xq.sel.color")
        d.set(Array(guns), forKey: "xq.sel.guns")
        if let cf = configFile, !cf.isEmpty {
            d.set(cf, forKey: "xq.sel.configFile")
            d.set(configZone, forKey: "xq.sel.configZone")
        } else {
            d.removeObject(forKey: "xq.sel.configFile")
            d.removeObject(forKey: "xq.sel.configZone")
        }
    }

    private func resetSelection() {
        var set: Set<String> = []
        if presets.contains(where: { $0.id == "nertou" }) {
            set = ["nertou"]
        } else if let f = presets.first {
            set = [f.id]
        }
        picked = set
        colorID = 3
        guns = []
        configFile = officialConfigs.first
        configZone = officialConfigs.isEmpty ? "" : "shared"
        saveSelection()
    }
}
