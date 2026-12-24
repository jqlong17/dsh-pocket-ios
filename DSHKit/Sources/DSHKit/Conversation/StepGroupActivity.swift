import Foundation

/// 过程组「是不是当前正在进行的那一组」的判定（纯逻辑，可单测）。
///
/// 背景（2026-12-24 用户反馈）：一轮还没结束时，同一轮里被助手文字拆开的**每一组**
/// 都显示「正在处理… · N 步」。原因是只比了 turn。一个 turn 里只有包含
/// **最后一个步骤**的那一组才是进行中，之前的组应该显示已完成摘要。
public enum StepGroupActivity {
    public static func isCurrentGroup(turn: Int,
                                      stepIds: [String],
                                      lastStepTurn: Int?,
                                      lastStepId: String?,
                                      isTurnRunning: Bool) -> Bool {
        guard isTurnRunning, let lastStepTurn, let lastStepId else { return false }
        return turn == lastStepTurn && stepIds.contains(lastStepId)
    }
}
