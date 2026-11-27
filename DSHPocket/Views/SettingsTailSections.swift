// SettingsTailSections
//
// 设置的「数据与隐私」「语言」两段（从 AppSettingsSheet 抽出，2026-11-27）。
// 为什么拆：原文件加了两段后到 618 行，超过 app 层 600 行阈值。

import SwiftUI

struct SettingsTailSections: View {
    @Bindable var model: ConnectionModel
    @Binding var showingPrivacy: Bool
    @Binding var languageRevision: Int

    var body: some View {
        Group {
                    // 数据与隐私：Apple 要求「发送前有明确授权，且可撤回」。这里能看到状态、重看说明、撤回。
                    Section(L10n.t("介绍")) {
                    Button(L10n.t("重新查看功能介绍")) {
                        OnboardingStore.reset()
                        // 直接置为未看过，由根视图在下次进入时展示
                        NotificationCenter.default.post(name: .replayOnboarding, object: nil)
                    }
                }
                Section(L10n.t("数据与隐私")) {
                        HStack {
                            Text(L10n.t("已同意数据说明"))
                            Spacer()
                            if PrivacyConsent.hasAccepted {
                                Image(systemName: "checkmark.seal.fill")
                                    .foregroundStyle(Color(red: 0.08, green: 0.48, blue: 0.37))
                            }
                        }
                        Button(L10n.t("查看数据如何流动")) { showingPrivacy = true }
                        Button(L10n.t("撤回同意"), role: .destructive) {
                            PrivacyConsent.revoke()
                            model.disconnect()
                            showingPrivacy = true
                        }
                        .accessibilityIdentifier("privacy-revoke")
                    }
                    Section(L10n.t("语言")) {
                        ForEach(AppLanguage.allCases) { language in
                            Button {
                                LanguageStore.shared.code = language
                            } label: {
                                HStack {
                                    Text(language.title())
                                    Spacer()
                                    if LanguageStore.shared.code == language {
                                        Image(systemName: "checkmark").foregroundStyle(Color(red: 0.08, green: 0.48, blue: 0.37))
                                    }
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
        }
    }
}
