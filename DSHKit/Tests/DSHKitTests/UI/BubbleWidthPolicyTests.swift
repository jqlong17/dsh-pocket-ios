import XCTest
@testable import DSHKit

final class BubbleWidthPolicyTests: XCTestCase {
    func testIPhoneWidthReservesPaddingAndLeadingGap() {
        // 393 - 32（左右各 16pt）- 44 = 317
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

    // MARK: - 助手气泡阅读宽度

    func testAssistantContentWidthReservesCompactTrailingBreathingGap() {
        // 393 - 32（左右各 16pt）- 20（助手气泡右侧留白）= 341
        XCTAssertEqual(BubbleWidthPolicy.assistantContentWidth(containerWidth: 393), 341)
        XCTAssertGreaterThan(BubbleWidthPolicy.assistantContentWidth(containerWidth: 393),
                             BubbleWidthPolicy.maxBubbleWidth(containerWidth: 393))
    }

    func testAssistantContentWidthHandlesFallbackIPadAndNarrow() {
        XCTAssertEqual(BubbleWidthPolicy.assistantContentWidth(containerWidth: 0), 341)
        XCTAssertEqual(BubbleWidthPolicy.assistantContentWidth(containerWidth: .nan), 341)
        XCTAssertEqual(BubbleWidthPolicy.assistantContentWidth(containerWidth: 1_366), 720 - 32 - 20)
        XCTAssertEqual(BubbleWidthPolicy.assistantContentWidth(containerWidth: 120),
                       BubbleWidthPolicy.minimumBubbleWidth)
    }
}
