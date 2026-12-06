import XCTest
@testable import DSHKit

final class PocketThemeTokensTests: XCTestCase {
    func testLightModeBrandAndTextMeetWCAGAA() {
        let white = PocketRGB(red: 1, green: 1, blue: 1)
        // 品牌绿底上的白色文字（用户气泡 / 主按钮）必须达到 WCAG AA (>= 4.5:1)
        XCTAssertGreaterThanOrEqual(
            PocketThemeTokens.brandLight.contrastRatio(against: white),
            4.5,
            "浅色模式品牌底色上的白字对比度不足 4.5:1"
        )
        // 浅色画布上的品牌文字/链接必须达到 WCAG AA (>= 4.5:1)
        XCTAssertGreaterThanOrEqual(
            PocketThemeTokens.brandTextLight.contrastRatio(against: PocketThemeTokens.canvasLight),
            4.5,
            "浅色画布上的品牌文字对比度不足 4.5:1"
        )
    }

    func testDarkModeBrandAndTextMeetWCAGAA() {
        let white = PocketRGB(red: 1, green: 1, blue: 1)
        // 深色模式品牌底色上的白字同样必须达到 WCAG AA (>= 4.5:1)
        XCTAssertGreaterThanOrEqual(
            PocketThemeTokens.brandDark.contrastRatio(against: white),
            4.5,
            "深色模式品牌底色上的白字对比度不足 4.5:1"
        )
        // 深色模式卡片底（#1C1C1E）与纯黑底上的品牌文字/链接必须清晰可读 (>= 7.0:1 AAA)
        XCTAssertGreaterThanOrEqual(
            PocketThemeTokens.brandTextDark.contrastRatio(against: PocketThemeTokens.surfaceDark),
            7.0,
            "深色模式卡片底上的品牌文字对比度不足 7.0:1"
        )
        XCTAssertGreaterThanOrEqual(
            PocketThemeTokens.brandTextDark.contrastRatio(against: PocketThemeTokens.canvasDark),
            7.0,
            "深色模式纯黑画布上的品牌文字对比度不足 7.0:1"
        )
    }

    func testLinkOnUserBubbleIsHighContrastInBothModes() {
        XCTAssertGreaterThanOrEqual(
            PocketThemeTokens.linkOnUserBubble.contrastRatio(against: PocketThemeTokens.brandLight),
            4.0
        )
        XCTAssertGreaterThanOrEqual(
            PocketThemeTokens.linkOnUserBubble.contrastRatio(against: PocketThemeTokens.brandDark),
            4.0
        )
    }

    func testRadiusHierarchyIsMonotonic() {
        XCTAssertLessThan(PocketRadius.chip, PocketRadius.control)
        XCTAssertLessThan(PocketRadius.control, PocketRadius.card)
        XCTAssertLessThan(PocketRadius.card, PocketRadius.userBubble)
    }

    func testSettingsIconBadgeMetricsMatchAppleHIG() {
        XCTAssertEqual(PocketSettingsMetrics.badgeSize, 29)
        XCTAssertEqual(PocketSettingsMetrics.badgeCornerRadius, 7)
        XCTAssertEqual(PocketSettingsMetrics.glyphSize, 15)
        XCTAssertEqual(PocketSettingsMetrics.rowSpacing, 12)
        // 分割线起点 = 徽章宽度 + 间距，与文字左边缘精准对齐
        XCTAssertEqual(
            PocketSettingsMetrics.separatorLeadingInset,
            PocketSettingsMetrics.badgeSize + PocketSettingsMetrics.rowSpacing
        )
    }

    func testSessionListTypographyHierarchyPreventsInversion() {
        // 默认 `.small` 档位下：会话标题(.body=15pt) 必须严格大于分组头(.footnote=12pt)与副标题(.footnote=12pt)
        XCTAssertEqual(PocketSessionListTypography.titleBaseSize, 15)
        XCTAssertEqual(PocketSessionListTypography.groupHeaderBaseSize, 12)
        XCTAssertEqual(PocketSessionListTypography.subtitleBaseSize, 12)
        XCTAssertGreaterThan(
            PocketSessionListTypography.titleBaseSize,
            PocketSessionListTypography.groupHeaderBaseSize,
            "会话标题字号必须严格大于工作区分组头，避免层级倒挂"
        )
        XCTAssertGreaterThanOrEqual(
            PocketSessionListTypography.titleBaseSize - PocketSessionListTypography.subtitleBaseSize,
            3,
            "会话标题与副标题应至少拉开 3pt 梯级"
        )
    }

    func testTabChromeMetricsMatchSessionsStyle() {
        XCTAssertEqual(PocketTabChromeMetrics.horizontalPadding, 20)
        XCTAssertEqual(PocketTabChromeMetrics.navTitleSize, 17)
        XCTAssertEqual(PocketTabChromeMetrics.navTitleTracking, 0.2, accuracy: 0.001)
        XCTAssertEqual(PocketTabChromeMetrics.rowVerticalPadding, 11)
        XCTAssertEqual(PocketTabChromeMetrics.sectionHeaderTopPadding, 20)
        XCTAssertEqual(PocketTabChromeMetrics.tabBarTopCushion, 12)
        XCTAssertEqual(PocketTabChromeMetrics.listBottomPadding, 16)
        XCTAssertGreaterThanOrEqual(
            PocketTabChromeMetrics.tabBarTopCushion,
            10,
            "底部分割线与悬浮 TabBar 之间必须保留 >= 10pt 呼吸间距，避免擦边局促"
        )
    }
}
