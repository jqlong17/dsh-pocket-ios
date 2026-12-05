import XCTest
@testable import DSHKit

final class BubbleWidthPolicyTests: XCTestCase {
    func testIPhoneWidthReservesPaddingAndLeadingGap() {
        // 393 - 32 - 44 = 317：5 张 88pt 缩略图（+间距）铺不满一行，必须换行。
        XCTAssertEqual(BubbleWidthPolicy.maxBubbleWidth(containerWidth: 393), 317)
    }

    func testUnmeasuredContainerFallsBackToPhoneWidth() {
        XCTAssertEqual(BubbleWidthPolicy.maxBubbleWidth(containerWidth: 0), 317)
        XCTAssertEqual(BubbleWidthPolicy.maxBubbleWidth(containerWidth: .nan), 317)
        XCTAssertEqual(BubbleWidthPolicy.maxBubbleWidth(containerWidth: .infinity), 317)
    }

    func testIPadUseCaseCapsColumnAtSevenTwenty() {
        XCTAssertEqual(BubbleWidthPolicy.maxBubbleWidth(containerWidth: 1_366),
                       720 - 32 - 44)
    }

    func testVeryNarrowSplitViewNeverGoesNegative() {
        XCTAssertEqual(BubbleWidthPolicy.maxBubbleWidth(containerWidth: 120),
                       BubbleWidthPolicy.minimumBubbleWidth)
    }

    func testFallbackIsConfigurable() {
        XCTAssertEqual(BubbleWidthPolicy.maxBubbleWidth(containerWidth: 0, fallbackContainerWidth: 430), 354)
    }

    // MARK: - 助手无框通栏阅读宽度

    func testAssistantContentWidthUsesFullColumnWithoutBubbleLeadingGap() {
        // 393 - 32 = 361，比用户气泡 317 多出 44pt（且无气泡内边距与头像列浪费）。
        XCTAssertEqual(BubbleWidthPolicy.assistantContentWidth(containerWidth: 393), 361)
        XCTAssertGreaterThan(BubbleWidthPolicy.assistantContentWidth(containerWidth: 393),
                             BubbleWidthPolicy.maxBubbleWidth(containerWidth: 393))
    }

    func testAssistantContentWidthHandlesFallbackIPadAndNarrow() {
        XCTAssertEqual(BubbleWidthPolicy.assistantContentWidth(containerWidth: 0), 361)
        XCTAssertEqual(BubbleWidthPolicy.assistantContentWidth(containerWidth: .nan), 361)
        XCTAssertEqual(BubbleWidthPolicy.assistantContentWidth(containerWidth: 1_366), 720 - 32)
        XCTAssertEqual(BubbleWidthPolicy.assistantContentWidth(containerWidth: 120),
                       BubbleWidthPolicy.minimumBubbleWidth)
    }
}
