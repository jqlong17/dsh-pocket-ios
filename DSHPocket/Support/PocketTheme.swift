// PocketTheme

import SwiftUI
import UIKit
import DSHKit

/// 应用级明暗双态语义主题层（单真源：`DSHKit.PocketThemeTokens` + `DSHKit.PocketRadius`）。
///
/// 所有视图统一从这里取色与取圆角，彻底消除散落的 `Color(red:)` 硬编码，
/// 同时自动保证 Light / Dark Mode 下的对比度与表面层次。
enum PocketTheme {
    // MARK: - 动态品牌色（Light / Dark 自适应）

    /// 品牌主色：用于用户消息气泡、主操作按钮、选中态与全局 `.tint`。
    static let brand = Color(uiColor: uiBrand)

    /// 品牌文字/图标/链接色：浅色底压深、深色底提亮，双态均达 WCAG AAA。
    static let brandText = Color(uiColor: uiBrandText)

    /// 品牌色用户气泡上的高对比度链接与选区高亮色。
    static let linkOnUserBubble = Color(uiColor: uiLinkOnUserBubble)

    /// UIKit 层动态品牌主色。
    static let uiBrand = dynamic(light: PocketThemeTokens.brandLight,
                                 dark: PocketThemeTokens.brandDark)

    /// UIKit 层动态品牌文字/链接色（`UITextView` 选词模式与链接色共用）。
    static let uiBrandText = dynamic(light: PocketThemeTokens.brandTextLight,
                                     dark: PocketThemeTokens.brandTextDark)

    /// UIKit 层用户气泡内的选区与链接高亮色。
    static let uiLinkOnUserBubble = uiColor(PocketThemeTokens.linkOnUserBubble)

    // MARK: - 动态画布与表面色（原生适配 Dark Mode）

    /// 对话与主列表画布背景（替代此前写死的浅灰 `0.95`）。
    static let chatBackground = Color(uiColor: .systemBackground)

    /// 助手消息圆角气泡底色（浅色柔和浅灰，深色柔和暗灰，还原 v1.2.1 边界感且原生支持 Dark Mode）。
    static let assistantBubble = Color(uiColor: .secondarySystemBackground)

    /// 助手气泡极细轮廓线。
    static let assistantBubbleStroke = Color.primary.opacity(0.06)

    /// 卡片表面色（审批卡、提问卡、代码块、表格）。
    static let surfaceCard = Color(uiColor: .secondarySystemGroupedBackground)

    /// 次级控件底色（工具名标签、次按钮、胶囊背景）。
    static let surfaceSubtle = Color(uiColor: .tertiarySystemBackground)

    /// 0.5pt 极细语义描边。
    static let hairline = Color(uiColor: .separator).opacity(0.45)

    /// 置顶会话行的极淡品牌底色。
    static let pinnedRowBackground = brand.opacity(0.08)

    // MARK: - 统一圆角尺度

    enum Radius {
        static let chip: CGFloat = PocketRadius.chip
        static let control: CGFloat = PocketRadius.control
        static let card: CGFloat = PocketRadius.card
        static let userBubble: CGFloat = PocketRadius.userBubble
    }

    // MARK: - Helpers

    private static func dynamic(light: PocketRGB, dark: PocketRGB) -> UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark ? uiColor(dark) : uiColor(light)
        }
    }

    private static func uiColor(_ rgb: PocketRGB) -> UIColor {
        UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
    }
}

/// 外观模式偏好：默认跟随系统，也可在设置里强制浅色或深色。
enum AppearancePreference: String, CaseIterable, Identifiable {
    static let storageKey = "dsh-pocket.appearance"

    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return L10n.t("跟随系统")
        case .light: return L10n.t("浅色")
        case .dark: return L10n.t("深色")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}
