// SettingsTailSections
//
// 设置页的尾部四段：数据与隐私、语言、关于、调试（从 AppSettingsSheet 抽出，2026-11-27；
// 2026-12-02 重排时把「调试」也并进来，主文件因此回到 600 行阈值内）。
//
// 位置理由（与主文件的四条原则一致）：
// - **数据与隐私**：涉及授权与撤回，属于「合规但低频」，放在设置项之后、语言之前；
// - **语言**：按 iOS 惯例靠尾（系统设置的「语言与地区」在「通用」里也靠后）。
//   改语言会重建整个界面，放太靠前容易被误触；
// - **关于**：版本、功能介绍——用户偶尔才看；
// - **调试**：只有排查问题才用，永远最后。

import SwiftUI

struct SettingsTailSections: View {
    @Bindable var model: ConnectionModel
    @Binding var showingPrivacy: Bool
    @Binding var languageRevision: Int
    /// 版本号由调用方传入：只有主文件读 Bundle 已经够用，避免两处各读一遍。
    let versionText: String

    /// 品牌色（与主文件里的对勾保持一致）。
    private let accent = Color(red: 0.08, green: 0.48, blue: 0.37)

    var body: some View {
        Group {
            privacy
            language
            about
            debug
        }
    }

    // MARK: - 数据与隐私

    /// Apple 要求「发送前有明确授权，且可随时撤回」。
    /// 这里三件事：看状态、重看说明、撤回——顺序与用户实际的心理顺序一致。
    private var privacy: some View {
        Section {
            HStack {
                Text(L10n.t("已同意数据说明"))
                Spacer()
                if PrivacyConsent.hasAccepted {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(accent)
                }
            }
            Button(L10n.t("查看数据如何流动")) { showingPrivacy = true }
            Button(L10n.t("撤回同意"), role: .destructive) {
                PrivacyConsent.revoke()
                model.disconnect()
                showingPrivacy = true
            }
            .accessibilityIdentifier("privacy-revoke")
        } header: {
            Text(L10n.t("数据与隐私"))
        } footer: {
            Text(L10n.t("所有对话内容只在你的手机和电脑之间传输，不经过第三方服务器。"))
        }
    }

    // MARK: - 语言

    private var language: some View {
        Section {
            ForEach(AppLanguage.allCases) { language in
                Button {
                    LanguageStore.shared.code = language
                } label: {
                    HStack {
                        Text(language.title())
                        Spacer()
                        if LanguageStore.shared.code == language {
                            Image(systemName: "checkmark").foregroundStyle(accent)
                        }
                    }
                }
                .foregroundStyle(.primary)
            }
        } header: {
            Text(L10n.t("语言"))
        } footer: {
            Text(L10n.t("切换后界面立即生效。"))
        }
    }

    // MARK: - 关于

    private var about: some View {
        Section {
            LabeledContent(L10n.t("版本")) {
                Text(versionText).foregroundStyle(.secondary)
            }
            Button {
                model.replayOnboardingRequested = true
            } label: {
                HStack {
                    Text(L10n.t("重新查看功能介绍"))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(.primary)
            .accessibilityIdentifier("settings-replay-onboarding")
        } header: {
            Text(L10n.t("关于"))
        }
    }

    // MARK: - 调试

    private var debug: some View {
        Section {
            Button {
                UIPasteboard.general.string = model.diagnosticReport()
            } label: {
                Label(L10n.t("复制诊断信息"), systemImage: "stethoscope")
            }
            Button {
                Task { await model.diagnoseBusyEnterWrite() }
            } label: {
                Label(L10n.t("诊断发送方式写入"), systemImage: "stethoscope")
            }
            Toggle(isOn: Binding(
                get: { LayoutDebug.enabled },
                set: { LayoutDebug.enabled = $0 }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("布局调试模式"))
                    Text(L10n.t("给关键组件画红框并标编号，方便沟通间距"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: Binding(
                get: { model.probeRunner.testMode },
                set: { model.probeRunner.testMode = $0 }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("连接探测测试模式"))
                    Text(L10n.t("每 10 秒探测一次（默认 60 秒），用于排查连接问题"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(L10n.t("调试"))
        } footer: {
            Text(L10n.t("连不上时把诊断信息复制发给开发者，能省掉一轮来回。"))
        }
    }
}
