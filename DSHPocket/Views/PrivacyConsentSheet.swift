// PrivacyConsentSheet

import SwiftUI

/// 首次使用前必须看过的数据与隐私说明（App Review 5.1.1(i) / 5.1.2(i)，2026-11-27 被拒）。
///
/// 为什么必须做成**显式授权**而不是只放隐私政策链接：
/// 审核明确要求「disclose what data / who / permission before sending」，
/// 只写在隐私政策或服务条款里不算。所以这里在发送任何内容前先让用户确认。
///
/// 我们不是「把数据卖给第三方」的产品：App 只连你**自己**运行的 DSH 主机，
/// 由那台机器上你配置的模型提供方处理消息。这一点必须对用户和审核都说清楚。
struct PrivacyConsentSheet: View {
    /// 用户点了「同意并继续」。
    let onAccept: () -> Void
    /// 用户点了「暂不」。
    let onDecline: () -> Void
    @Environment(\.dismiss) private var dismiss

    private let sections: [(String, String)] = [
        (L10n.t("会发送哪些数据"),
         L10n.t("你输入的消息文本、你主动选择的图片、以及会话上下文（含你选择的工作区路径与其中的文本）。不发送通讯录、定位、相册全量、设备标识或广告数据。")),
        (L10n.t("发送给谁"),
         L10n.t("只发送给你自己运行的 DSH 主机（扫码配对时你指定的那台电脑或服务器）。我们不运营任何中转服务器，也不收集你的内容。")),
        (L10n.t("之后的 AI 处理"),
         L10n.t("那台 DSH 主机上配置的模型提供方（例如 DeepSeek）会处理这些内容。具体是哪一家，由你在自己的 DSH 里配置，App 无法更改。")),
        (L10n.t("我们保存什么"),
         L10n.t("账号、主机地址与设备凭证保存在你的设备钥匙串/本地；我们没有任何服务端存储你的对话内容。")),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L10n.t("在你开始使用前，请了解数据如何流动"))
                        .font(.headline)
                    ForEach(sections, id: \.0) { title, body in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(title).font(.subheadline.weight(.semibold))
                            Text(body).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Text(L10n.t("继续即表示你同意按上述方式处理数据。你可以随时在「设置 → 数据与隐私」里撤回。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(18)
            }
            .navigationTitle(L10n.t("数据与隐私"))
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button {
                        onAccept()
                        dismiss()
                    } label: {
                        Text(L10n.t("同意并继续")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("privacy-accept")
                    Button {
                        onDecline()
                        dismiss()
                    } label: {
                        Text(L10n.t("暂不同意")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("privacy-decline")
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 8)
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
