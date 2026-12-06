// SettingsTailSections
//
// 设置根页第三组：数据与隐私 / 关于 / 开发者与诊断。
// 统一收拢为 Apple 原生二级入口，让根页面保持清爽的一屏视觉，把详细说明、撤回操作与调试开关下沉到对应子页。

import SwiftUI

struct SettingsTailSections: View {
    @Bindable var model: ConnectionModel
    @Binding var showingPrivacy: Bool
    /// 版本号由调用方传入，避免多处重复读取 Bundle。
    let versionText: String

    var body: some View {
        SettingsPlainSectionHeader(title: L10n.t("其他"))

        NavigationLink {
            PrivacySettingsView(model: model, showingPrivacy: $showingPrivacy)
        } label: {
            SettingsNavRow(
                title: L10n.t("数据与隐私"),
                icon: "hand.raised.fill",
                iconColor: .green,
                value: PrivacyConsent.hasAccepted ? L10n.t("已同意") : L10n.t("未同意")
            )
        }
        .settingsRowSeparatorInset()
        .settingsPlainRowInsets()

        NavigationLink {
            AboutSettingsView(model: model, versionText: versionText)
        } label: {
            SettingsNavRow(
                title: L10n.t("关于"),
                icon: "info.circle.fill",
                iconColor: Color(uiColor: .systemGray),
                value: versionText
            )
        }
        .settingsRowSeparatorInset()
        .settingsPlainRowInsets()

        NavigationLink {
            DebugSettingsView(model: model)
        } label: {
            SettingsNavRow(
                title: L10n.t("开发者与诊断"),
                icon: "wrench.and.screwdriver.fill",
                iconColor: Color(uiColor: .systemGray2)
            )
        }
        .settingsRowSeparatorInset()
        .settingsPlainRowInsets()
        .listRowSeparator(.hidden, edges: .bottom)
    }
}
