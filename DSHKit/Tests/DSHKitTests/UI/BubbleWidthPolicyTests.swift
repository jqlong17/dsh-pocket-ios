import XCTest
@testable import DSHKit

final class BubbleWidthPolicyTests: XCTestCase {
    func testIPhoneWidthReservesPaddingAndLeadingGap() {
        // 393 - 40（左右各 20pt）- 44 = 309：5 张 88pt 缩略图（+间距）铺不满一行，必须换行。
        XCTAssertEqual(BubbleWidthPolicy.maxBubbleWidth(containerWidth: 393), 309)
    }

    func testUnmeasuredContainerFallsBackToPhoneWidth() {
        XCTAssertEqual(BubbleWidthPolicy.maxBubbleWidth(containerWidth: 0), 309)
        XCTAssertEqual(BubbleWidthPolicy.maxBubbleWidth(containerWidth: .nan), 309)
        XCTAssertEqual(BubbleWidthPolicy.maxBubbleWidth(containerWidth: .infinity), 309)
    }

    func testIPadUseCaseCapsColumnAtSevenTwenty() {
        XCTAssertEqual(BubbleWidthPolicy.maxBubbleWidth(containerWidth: 1_366),
                       720 - 40 - 44)
    }

    func testVeryNarrowSplitViewNeverGoesNegative() {
        XCTAssertEqual(BubbleWidthPolicy.maxBubbleWidth(containerWidth: 120),
                       BubbleWidthPolicy.minimumBubbleWidth)
    }

    func testFallbackIsConfigurable() {
        XCTAssertEqual(BubbleWidthPolicy.maxBubbleWidth(containerWidth: 0, fallbackContainerWidth: 430), 346)
    }

    // MARK: - 助手无框通栏阅读宽度

    func testAssistantContentWidthUsesFullColumnWithoutBubbleLeadingGap() {
        // 393 - 40（左右各 20pt）= 353，比用户气泡 309 多出 44pt。
        XCTAssertEqual(BubbleWidthPolicy.assistantContentWidth(containerWidth: 393), 353)
        XCTAssertGreaterThan(BubbleWidthPolicy.assistantContentWidth(containerWidth: 393),
                             BubbleWidthPolicy.maxBubbleWidth(containerWidth: 393))
    }

    func testAssistantContentWidthHandlesFallbackIPadAndNarrow() {
        XCTAssertEqual(BubbleWidthPolicy.assistantContentWidth(containerWidth: 0), 353)
        XCTAssertEqual(BubbleWidthPolicy.assistantContentWidth(containerWidth: .nan), 353)
        XCTAssertEqual(BubbleWidthPolicy.assistantContentWidth(containerWidth: 1_366), 720 - 40)
        XCTAssertEqual(BubbleWidthPolicy.assistantContentWidth(containerWidth: 120),
                       BubbleWidthPolicy.minimumBubbleWidth)
    }
}
