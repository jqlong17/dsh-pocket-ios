import Foundation
import CoreGraphics

/// sRGB 颜色值（0...1），用于在纯逻辑层定义主题色板并验证 WCAG 对比度。
public struct PocketRGB: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// WCAG 2.1 相对亮度。
    public var relativeLuminance: Double {
        let r = Self.linearize(red)
        let g = Self.linearize(green)
        let b = Self.linearize(blue)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /// 与另一个颜色之间的 WCAG 2.1 对比度（1.0 ... 21.0）。
    public func contrastRatio(against other: PocketRGB) -> Double {
        let l1 = max(relativeLuminance, other.relativeLuminance)
        let l2 = min(relativeLuminance, other.relativeLuminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }

    private static func linearize(_ channel: Double) -> Double {
        channel <= 0.03928 ? (channel / 12.92) : pow((channel + 0.055) / 1.055, 2.4)
    }
}

/// 明暗双态语义色板单真源（App 层通过 `PocketTheme` 桥接为动态 `Color` / `UIColor`）。
///
/// 未来切换为 Notta 家族色系时只需调整此处常量，全 App 自动联动，且 `PocketThemeTokensTests` 会守护明暗模式对比度不退化。
public enum PocketThemeTokens {
    /// 浅色模式品牌主色（翡翠绿 `#147A5E`，白字对比度 ~5.1:1 >= 4.5:1）。
    public static let brandLight = PocketRGB(red: 0.08, green: 0.48, blue: 0.37)
    /// 深色模式品牌主色（克制翡翠绿 `#158063`，白字对比度 ~4.7:1 >= 4.5:1，暗底不刺眼）。
    public static let brandDark = PocketRGB(red: 0.082, green: 0.502, blue: 0.388)

    /// 浅色画布上的品牌文字/图标/链接色（深墨绿 `#0D5C47`，白底对比度 ~7.8:1 AAA）。
    public static let brandTextLight = PocketRGB(red: 0.05, green: 0.36, blue: 0.28)
    /// 深色画布上的品牌文字/图标/链接色（柔薄荷绿 `#4AD4AC`，暗底对比度 ~9.8:1 AAA）。
    public static let brandTextDark = PocketRGB(red: 0.29, green: 0.83, blue: 0.67)

    /// 品牌绿用户气泡内的链接与选区高亮色（浅薄荷 `#B8FCE3`）。
    public static let linkOnUserBubble = PocketRGB(red: 0.72, green: 0.99, blue: 0.89)

    /// 对比度测试参考画布色：浅色纯白、深色纯黑与系统二级暗灰（`#1C1C1E`）。
    public static let canvasLight = PocketRGB(red: 1.0, green: 1.0, blue: 1.0)
    public static let canvasDark = PocketRGB(red: 0.0, green: 0.0, blue: 0.0)
    public static let surfaceDark = PocketRGB(red: 0.11, green: 0.11, blue: 0.118)
}

/// 全 App 统一圆角阶梯，消除 8pt / 14pt / 17pt 混用。
public enum PocketRadius {
    /// 小标签、引用竖条容器、小缩略图。
    public static let chip: CGFloat = 8
    /// 按钮、代码块、表格、会话列表图标。
    public static let control: CGFloat = 10
    /// 审批卡、提问卡、内嵌媒体卡片。
    public static let card: CGFloat = 14
    /// 用户消息气泡（纯文字与图文消息统一）。
    public static let userBubble: CGFloat = 16
}

/// Apple 原生设置页图标徽章与列表行度量单真源。
public enum PocketSettingsMetrics {
    /// Apple 系统设置标准圆角方徽章边长（29×29pt）。
    public static let badgeSize: CGFloat = 29
    /// Apple 系统设置标准徽章连续圆角（7pt）。
    public static let badgeCornerRadius: CGFloat = 7
    /// 徽章内 SF Symbol 字号（15pt medium）。
    public static let glyphSize: CGFloat = 15
    /// 图标徽章与行标题间距。
    public static let rowSpacing: CGFloat = 12
    /// 列表行分割线起点（与标题文字左边缘对齐，不穿过图标徽章）。
    public static let separatorLeadingInset: CGFloat = badgeSize + rowSpacing
}

/// 会话列表字号层级单真源（以 App 默认 `.small` Dynamic Type 档位为基准 pt）。
///
/// 对应 `ConnectedView` 语义字号：
/// - 会话标题：`.body.weight(.medium)`（15pt，与对话正文和设置页行标题齐平）
/// - 工作区分组头：`.footnote.weight(.semibold)`（12pt，低于标题避免主次倒挂）
/// - 副标题（时间/状态）：`.footnote`（12pt，与标题保持 3pt 清晰梯级）
public enum PocketSessionListTypography {
    public static let titleBaseSize: CGFloat = 15
    public static let groupHeaderBaseSize: CGFloat = 12
    public static let subtitleBaseSize: CGFloat = 12
}

/// 跨 Tab（会话 / 设置）共享的顶部导航、水平边距与纯平列表韵律单真源。
public enum PocketTabChromeMetrics {
    /// 会话列表与设置列表统一左右边距（20pt）。
    public static let horizontalPadding: CGFloat = 20
    /// 顶部 inline 居中导航标题字号（17pt semibold）。
    public static let navTitleSize: CGFloat = 17
    /// 顶部导航标题字距（0.2pt）。
    public static let navTitleTracking: CGFloat = 0.2
    /// 纯平列表行上下内边距（11pt，保证舒展呼吸感）。
    public static let rowVerticalPadding: CGFloat = 11
    /// 非首个分组头顶部间距（20pt，组间清晰呼吸）。
    public static let sectionHeaderTopPadding: CGFloat = 20
    /// 列表底部分割线与悬浮玻璃 TabBar 顶边之间的呼吸缓冲（12pt，杜绝擦边局促）。
    public static let tabBarTopCushion: CGFloat = 12
    /// 列表滚到底部时的额外内容留白（16pt）。
    public static let listBottomPadding: CGFloat = 16
}
