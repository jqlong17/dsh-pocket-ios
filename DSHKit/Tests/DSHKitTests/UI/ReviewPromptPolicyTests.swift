import XCTest
@testable import DSHKit

final class ReviewPromptPolicyTests: XCTestCase {
    private let baseDate = Date(timeIntervalSince1970: 1_760_000_000)

    private func makeContext(
        isDemoMode: Bool = false,
        hasActiveError: Bool = false,
        isComposing: Bool = false,
        currentVersion: String = "1.2.8",
        now: Date? = nil
    ) -> ReviewPromptPolicy.Context {
        ReviewPromptPolicy.Context(
            isDemoMode: isDemoMode,
            hasActiveError: hasActiveError,
            isComposing: isComposing,
            currentVersion: currentVersion,
            now: now ?? baseDate
        )
    }

    func testRequiresAtLeastFiveRealCompletedTurns() {
        var state = ReviewPromptPolicy.State()
        for _ in 0..<4 {
            ReviewPromptPolicy.recordCompletedTurn(state: &state, isDemoMode: false, hadFailure: false)
        }
        XCTAssertFalse(ReviewPromptPolicy.shouldRequestReview(state: state, context: makeContext()))

        // Demo 轮次与失败轮次不得计入
        ReviewPromptPolicy.recordCompletedTurn(state: &state, isDemoMode: true, hadFailure: false)
        ReviewPromptPolicy.recordCompletedTurn(state: &state, isDemoMode: false, hadFailure: true)
        XCTAssertEqual(state.completedRealTurns, 4)
        XCTAssertFalse(ReviewPromptPolicy.shouldRequestReview(state: state, context: makeContext()))

        ReviewPromptPolicy.recordCompletedTurn(state: &state, isDemoMode: false, hadFailure: false)
        XCTAssertEqual(state.completedRealTurns, 5)
        XCTAssertTrue(ReviewPromptPolicy.shouldRequestReview(state: state, context: makeContext()))
    }

    func testBlockedInDemoModeErrorOrComposingState() {
        let eligible = ReviewPromptPolicy.State(completedRealTurns: 8)
        XCTAssertFalse(ReviewPromptPolicy.shouldRequestReview(state: eligible, context: makeContext(isDemoMode: true)))
        XCTAssertFalse(ReviewPromptPolicy.shouldRequestReview(state: eligible, context: makeContext(hasActiveError: true)))
        XCTAssertFalse(ReviewPromptPolicy.shouldRequestReview(state: eligible, context: makeContext(isComposing: true)))
        XCTAssertFalse(ReviewPromptPolicy.shouldRequestReview(state: eligible, context: makeContext(currentVersion: "")))
    }

    func testRespectsNinetyDayCooldownAndNoRepeatPerVersion() {
        var state = ReviewPromptPolicy.State(completedRealTurns: 6)
        ReviewPromptPolicy.markPrompted(state: &state, version: "1.2.8", at: baseDate)

        // 同版本即使超过 90 天也不重复
        let after100Days = baseDate.addingTimeInterval(100 * 24 * 60 * 60)
        XCTAssertFalse(ReviewPromptPolicy.shouldRequestReview(
            state: state,
            context: makeContext(currentVersion: "1.2.8", now: after100Days)
        ))

        // 新版本但未满 90 天仍不请求
        let after89Days = baseDate.addingTimeInterval(89 * 24 * 60 * 60)
        XCTAssertFalse(ReviewPromptPolicy.shouldRequestReview(
            state: state,
            context: makeContext(currentVersion: "1.2.9", now: after89Days)
        ))

        // 新版本且满 90 天允许再次温和请求
        let after90Days = baseDate.addingTimeInterval(90 * 24 * 60 * 60)
        XCTAssertTrue(ReviewPromptPolicy.shouldRequestReview(
            state: state,
            context: makeContext(currentVersion: "1.2.9", now: after90Days)
        ))
    }
}
