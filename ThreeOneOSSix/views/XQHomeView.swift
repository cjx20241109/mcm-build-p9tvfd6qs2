import SwiftUI
import UIKit

/// 小秋首页（3.2.40）：小秋一键注入入口 + 使用教程；AI 小助手改到底部第二个 Tab
struct XQHomeView: View {
    @State private var showLegacy = false

    private let accent = Color(red: 1.0, green: 0.45, blue: 0.18)
    private let accentDeep = Color(red: 0.96, green: 0.26, blue: 0.36)

    var body: some View {
        NavigationStack {
            ZStack {
                backgroundLayer
                ScrollView {
                    VStack(spacing: 14) {
                        NavigationLink {
                            XQSelectView()
                        } label: {
                            injectCard
                        }
                        .buttonStyle(.plain)

                        tutorialCard

                        Text("注入前请先彻底退出游戏；原 pak 会自动备份为 .xqbak_ 开头的文件，注入完成后重开游戏即可。")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 6)
                            .padding(.top, 2)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("小秋一键注入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showLegacy = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .tint(accent)
                }
            }
            .sheet(isPresented: $showLegacy) {
                XQInjectView()
            }
        }
    }

    // MARK: - Background

    private var backgroundLayer: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()
            LinearGradient(
                colors: [accent.opacity(0.18), Color.clear],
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

    // MARK: - 小秋一键注入卡片

    private var injectCard: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.22))
                    .frame(width: 40, height: 40)
                Image(systemName: "bolt.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(.white)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("小秋一键注入")
                    .font(.system(size: 17, weight: .heavy))
                    .foregroundColor(.white)
                Text("选功能、选武器 → 下一步进入注入")
                    .font(.caption)
                    .foregroundColor(Color.white.opacity(0.88))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(.white)
        }
        .padding(16)
        .background(
            LinearGradient(
                colors: [Color(red: 1.0, green: 0.62, blue: 0.38),
                         Color(red: 0.90, green: 0.38, blue: 0.18)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .cornerRadius(20)
        .shadow(color: accent.opacity(0.32), radius: 14, x: 0, y: 7)
    }

    // MARK: - 使用教程

    private var tutorialCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("使用教程")
                    .font(.system(size: 15, weight: .heavy))
                Text("三步搞定")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
            }
            .padding(.leading, 2)
            VStack(spacing: 0) {
                tutorialStep(1, "勾选功能与武器", "进入「小秋一键注入」，选要改的功能和枪")
                Divider()
                tutorialStep(2, "点「下一步 · 进入注入」", "等待服务器处理，自动匹配原版 pak")
                Divider()
                tutorialStep(3, "下载改好的 pak 替换", "覆盖进游戏目录，重进对局即生效")
            }
            .padding(.horizontal, 14)
            .background(Color(.secondarySystemGroupedBackground))
            .overlay(
                RoundedRectangle(cornerRadius: 18)
                    .stroke(Color.primary.opacity(0.05), lineWidth: 1)
            )
            .cornerRadius(18)
        }
    }

    private func tutorialStep(_ n: Int, _ title: String, _ desc: String) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Text("\(n)")
                .font(.system(size: 12, weight: .heavy))
                .foregroundColor(accent)
                .frame(width: 24, height: 24)
                .background(accent.opacity(0.15))
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .bold))
                Text(desc)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12)
    }
}
