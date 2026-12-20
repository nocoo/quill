import AppKit
import QuillCore
import SwiftUI

struct SettingsAboutPage: View {
    private static let repoURL = URL(string: "https://github.com/nocoo/quill")
    private static let licenseURL = URL(string: "https://github.com/nocoo/quill/blob/main/LICENSE")
    private static let issuesURL = URL(string: "https://github.com/nocoo/quill/issues")

    @State private var copiedRepo = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader("关于") {
                Text(QuillVersion.displayVersionText)
                    .font(QuillTheme.label.monospacedDigit())
                    .foregroundStyle(QuillVersion.isLocalDevLaunch ? QuillTheme.caution : QuillTheme.detail)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(QuillTheme.inset.opacity(0.75), in: Capsule())
            }
            hero
            linksGroup
            specsGroup
            attribution
        }
    }

    private var hero: some View {
        HStack(spacing: 24) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [QuillTheme.accent.opacity(0.32), .clear],
                            center: .center,
                            startRadius: 8,
                            endRadius: 68
                        )
                    )
                    .frame(width: 132, height: 132)
                BrandLogoView(size: 98, large: true)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Quill")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                Text("面向 macOS 的轻量灵动岛原生云端语音输入法")
                    .font(.system(size: 14.5))
                    .foregroundStyle(QuillTheme.detail)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    badge("Swift 6 · SwiftPM", symbol: "swift")
                    badge("零第三方依赖", symbol: "shippingbox")
                    badge("macOS 14+", symbol: "macbook")
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 24)
        .preferenceSurface()
    }

    private func badge(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(QuillTheme.caption)
            .foregroundStyle(QuillTheme.accent)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(QuillTheme.accent.opacity(0.11), in: Capsule())
    }

    private var linksGroup: some View {
        PreferenceGroup("项目与开源") {
            PreferenceRow("GitHub 仓库", detail: "github.com/nocoo/quill", symbol: "chevron.left.forwardslash.chevron.right") {
                Button {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString("https://github.com/nocoo/quill", forType: .string)
                    copiedRepo = true
                } label: {
                    Text(copiedRepo ? "已复制" : "复制地址")
                        .frame(minWidth: 56)
                }
                .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
                Button("打开仓库") {
                    if let url = Self.repoURL { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(QuillButtonStyle(role: .primary, compact: true))
            }
            Divider()
            PreferenceRow("开源协议", detail: "MIT License · © 2026 Zheng Li", symbol: "doc.text") {
                Button("查看协议") {
                    if let url = Self.licenseURL { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
            }
            Divider()
            PreferenceRow("问题反馈", detail: "提交故障报告或体验建议", symbol: "exclamationmark.bubble") {
                Button("打开 Issues") {
                    if let url = Self.issuesURL { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
            }
        }
    }

    private var specsGroup: some View {
        PreferenceGroup("核心架构") {
            PreferenceRow("语音识别网关", detail: "MAI-Transcribe-2-RT 流式与 MAI-Transcribe-2.5 批处理", symbol: "waveform") {
                Text("Larky Gateway").font(QuillTheme.label).foregroundStyle(QuillTheme.detail)
            }
            Divider()
            PreferenceRow("本地精校与热词", detail: "group/fast 去口糊融合 · gemini-decision-2 热词判定", symbol: "sparkles") {
                Text("Local Magpie").font(QuillTheme.label).foregroundStyle(QuillTheme.detail)
            }
            Divider()
            PreferenceRow("本地隐私边界", detail: "凭据仅存于钥匙串或 0600 配置文件，默认关闭远端缓存", symbol: "lock.shield") {
                Text("无遥测上报").font(QuillTheme.label).foregroundStyle(QuillTheme.detail)
            }
        }
    }

    private var attribution: some View {
        Text("品牌标识采用喜马拉雅棕尾虹雉（Himalayan monal）原生绘制方案；形态参考 CC BY-SA 4.0 公开影像资料。")
            .font(QuillTheme.caption)
            .foregroundStyle(QuillTheme.detail.opacity(0.85))
            .padding(.horizontal, 6)
            .fixedSize(horizontal: false, vertical: true)
    }
}
