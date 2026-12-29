import SwiftUI
import UIKit

/// Single-page first-launch screen (小秋版).
///
/// One screen answers the only two things a new user cares about:
/// 1. 我的手机能不能用小秋？
/// 2. 哪些系统能用？
///
/// Kept deliberately plain: big status card, short sentences, no jargon.
struct OnboardingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appLanguage) private var language
    var onComplete: () -> Void

    private var versions: (major: Int, minor: Int, patch: Int) { AppInfo.versionTuple }

    private var supported: Bool {
        ExploitSupportPolicy.isSupported(
            major: versions.major,
            minor: versions.minor,
            patch: versions.patch,
            build: AppInfo.osBuild,
            isA10: DeviceCPU.isA10
        )
    }

    private var rejection: RejectionReason.Reason? {
        RejectionReason.make(
            major: versions.major,
            minor: versions.minor,
            patch: versions.patch,
            build: AppInfo.osBuild,
            osVersion: "iOS \(AppInfo.osVersion) (\(AppInfo.osBuild))",
            isA10: DeviceCPU.isA10
        )
    }

    /// The App Group requirement only applies where worse_query is the backend.
    /// Older devices work without it, so showing the paragraph there would be
    /// a warning about a constraint that does not exist for them.
    private var showsSigningRequirement: Bool { SandboxAccess.needsWorseQuery }

    var body: some View {
        ZStack {
            AppTheme.pageBackground
                .ignoresSafeArea()

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 18) {
                    header
                    statusBadge
                    if let rejection {
                        rejectionNotice(rejection)
                    }
                    if showsSigningRequirement {
                        signingRequirement
                    }
                    versionMatrix
                }
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.top, 36)
                .padding(.bottom, 28)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            controls
        }
        .tint(AppTheme.accent)
    }

    // MARK: - Header（照片 + 名字）

    private var header: some View {
        VStack(spacing: 14) {
            heroPhoto
            Text(language.text("onboarding.versions_title"))
                .font(.title.weight(.bold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(language.text("onboarding.versions_subtitle"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var heroPhoto: some View {
        Group {
            if let ui = UIImage(named: "XQHeroPhoto") {
                Image(uiImage: ui)
                    .resizable()
                    .scaledToFill()
            } else {
                AppLogo(size: 104)
            }
        }
        .frame(width: 104, height: 104)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.white.opacity(0.65), lineWidth: 2)
        )
        .shadow(color: Color.black.opacity(0.16), radius: 12, x: 0, y: 6)
        .accessibilityHidden(true)
    }

    // MARK: - 能不能用（一句话结论）

    private var statusBadge: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill((supported ? Color.green : Color.red).opacity(0.16))
                    .frame(width: 44, height: 44)
                Image(systemName: supported ? "checkmark.seal.fill" : "xmark.octagon.fill")
                    .foregroundStyle(supported ? Color.green : Color.red)
                    .font(.system(size: 20, weight: .bold))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(language.text(supported ? "onboarding.support_ok" : "onboarding.support_no"))
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text("iOS \(AppInfo.osVersion) (\(AppInfo.osBuild))")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(
            (supported ? Color.green : Color.red).opacity(0.10),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder((supported ? Color.green : Color.red).opacity(0.28), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }

    private func rejectionNotice(_ reason: RejectionReason.Reason) -> some View {
        Text(language.text(reason.key, arguments: reason.arguments))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                Color(uiColor: .secondarySystemBackground),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
    }

    // MARK: - 哪些系统能用

    private var versionMatrix: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(language.text("onboarding.list_title"))
                    .font(.subheadline.weight(.semibold))
                Text(language.text("onboarding.list_note"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 2)

            versionRow(
                title: "iOS 17",
                value: ExploitSupportPolicy.verifiedIOS17Range
            )
            versionRow(
                title: "iOS 18",
                value: ExploitSupportPolicy.verifiedIOS18Range
            )
            versionRow(
                title: "iOS 26",
                value: "\(ExploitSupportPolicy.verifiedIOS26BadQueryRange) · \(ExploitSupportPolicy.verifiedIOS26WorseQueryRange)"
            )
            versionRow(
                title: "iOS 27",
                value: ExploitSupportPolicy.verifiedIOS27Range
            )
            // 27.3 stays a separate row because its boundary is a build number.
            versionRow(
                title: "iOS 27.3",
                value: ExploitSupportPolicy.ios27BuildGatedDisplayValue
            )
        }
    }

    private var signingRequirement: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(language.text("onboarding.app_group_note"), systemImage: "signature")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Text(language.text("onboarding.install_message"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(language.text("onboarding.install_footer"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    // MARK: - 底部按钮

    private var controls: some View {
        VStack(spacing: 10) {
            Button {
                onComplete()
            } label: {
                HStack(spacing: 6) {
                    Text(language.text("onboarding.start"))
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .frame(maxWidth: 560)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func versionRow(title: String, value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(title).fontWeight(.semibold)
                Spacer()
                Text(value)
                    .font(.subheadline.monospaced())
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(title)
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)
                }
                Text(value)
                    .font(.subheadline.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.leading, 26)
            }
        }
        .font(.subheadline)
        .padding(12)
        .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }
}
