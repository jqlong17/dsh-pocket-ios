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
}
