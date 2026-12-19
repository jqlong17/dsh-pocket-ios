// ConnectHeaderCard

import SwiftUI

/// 连接页顶部的标题卡：图标、标题、使用说明链接。
///
/// 单独成文件是为了让 ConnectView 回到 400 行以内（架构规范阈值），
/// 内容仍是纯展示，只有「使用说明」链接一个外部依赖。
struct ConnectHeaderCard: View {
    /// 使用说明文档地址。
    static let usageDocURL = URL(string: "https://dsh-pocket.pobbot.com/docs")!

    private var brand: Color { PocketTheme.brand }
    private var card: Color { Color(uiColor: .secondarySystemGroupedBackground) }

    var body: some View {
        HStack(spacing: 12) {
            PobAvatarView(mood: .idle, style: .creamBrandBadge, size: 40, cornerRadius: 10, animateWhenIdle: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("连接你的电脑与 Agent")).font(.headline)
            }
            Spacer(minLength: 8)
            Link(destination: Self.usageDocURL) {
                HStack(spacing: 4) {
                    Image(systemName: "book").font(.caption)
                    Text(L10n.t("使用说明")).font(.footnote.weight(.medium))
                }
                .foregroundStyle(brand)
                .padding(.vertical, 6)
                .padding(.horizontal, 8)
                .background(brand.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
            .accessibilityLabel(L10n.t("打开 DSH Pocket iOS 使用说明"))
        }
        .padding(14)
        .background(card, in: RoundedRectangle(cornerRadius: 12))
    }
}
