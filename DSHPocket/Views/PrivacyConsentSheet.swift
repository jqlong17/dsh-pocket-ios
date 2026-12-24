// PrivacyConsentSheet

import SwiftUI

/// 首次使用前必须看过的数据与隐私说明（App Review 5.1.1(i) / 5.1.2(i)）。
struct PrivacyConsentSheet: View {
    let onAccept: () -> Void
    let onDecline: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var brand: Color { PocketTheme.brand }
    private var card: Color { Color(uiColor: .secondarySystemGroupedBackground) }
    private var pageBackground: Color { Color(uiColor: .systemGroupedBackground) }

    private let sections: [(icon: String, title: String, body: String)] = [
        ("arrow.up.doc",
         "会发送哪些数据",
         "你输入的消息文本、你主动选择的图片、以及会话上下文（含你选择的工作区路径与其中的文本）。不发送通讯录、定位、相册全量、设备标识或广告数据。"),
        ("lock.shield",
         "发送给谁",
         "默认直连你自己运行的 DSH 主机；如你主动选用「Pocket 中继 (E2EE)」，中继服务器仅转发端到端加密的密文帧，我们无法解密，也不存储或收集你的内容。"),
        ("cpu",
         "之后的 AI 处理",
         "那台 DSH 主机上配置的模型提供方（例如 DeepSeek）会处理这些内容。具体是哪一家，由你在自己的 DSH 里配置，App 无法更改。"),
        ("internaldrive",
         "我们保存什么",
         "账号、主机地址与设备凭证保存在你的设备钥匙串/本地；我们没有任何服务端存储你的对话内容。"),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(L10n.t("在你开始使用前，请了解数据如何流动"))
                        .font(.headline)
                        .padding(.horizontal, 2)

                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(sections.enumerated()), id: \.element.title) { index, item in
                            if index > 0 {
                                Divider().padding(.leading, 48)
                            }
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: item.icon)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(brand)
                                    .frame(width: 28, height: 28)
                                    .background(brand.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(L10n.t(item.title))
                                        .font(.subheadline.weight(.semibold))
                                    Text(L10n.t(item.body))
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(14)
                        }
                    }
                    .background(card, in: RoundedRectangle(cornerRadius: 14))

                    Text(L10n.t("继续即表示你同意按上述方式处理数据。你可以随时在「设置 → 数据与隐私」里撤回。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .background(pageBackground.ignoresSafeArea())
            .navigationTitle(L10n.t("数据与隐私"))
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button {
                        onAccept()
                        dismiss()
                    } label: {
                        Text(L10n.t("同意并继续"))
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .foregroundStyle(.white)
                            .background(brand, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("privacy-accept")

                    Button {
                        onDecline()
                        dismiss()
                    } label: {
                        Text(L10n.t("暂不同意"))
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .foregroundStyle(.secondary)
                            .background(card, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("privacy-decline")
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 10)
                .background(.bar)
            }
        }
        .interactiveDismissDisabled()
    }
}

/// 首次启动/需要重新确认时统一从这里判断。
enum PrivacyConsent {
    private static let key = "privacyConsent.v1"
    static var hasAccepted: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    static func revoke() { UserDefaults.standard.removeObject(forKey: key) }
}
