import XCTest
@testable import DSHKit

final class StepGroupActivityTests: XCTestCase {
    func testOnlyTheGroupContainingLastStepIsCurrent() {
        // 同一 turn 的两组：第一组（19 步）已经完成，第二组（含最后一步）才是进行中
        XCTAssertFalse(StepGroupActivity.isCurrentGroup(turn: 5, stepIds: ["a", "b"],
                                                         lastStepTurn: 5, lastStepId: "c",
                                                         isTurnRunning: true))
        XCTAssertTrue(StepGroupActivity.isCurrentGroup(turn: 5, stepIds: ["c", "d"],
                                                        lastStepTurn: 5, lastStepId: "d",
                                                        isTurnRunning: true))
    }

    func testOtherTurnIsNeverCurrent() {
        XCTAssertFalse(StepGroupActivity.isCurrentGroup(turn: 4, stepIds: ["c"],
                                                         lastStepTurn: 5, lastStepId: "c",
                                                         isTurnRunning: true))
    }

    func testNotRunningMeansNoCurrentGroup() {
        XCTAssertFalse(StepGroupActivity.isCurrentGroup(turn: 5, stepIds: ["c"],
                                                         lastStepTurn: 5, lastStepId: "c",
                                                         isTurnRunning: false))
    }

    func testMissingLastStep() {
        XCTAssertFalse(StepGroupActivity.isCurrentGroup(turn: 5, stepIds: [],
                                                         lastStepTurn: nil, lastStepId: nil,
                                                         isTurnRunning: true))
    }
}
