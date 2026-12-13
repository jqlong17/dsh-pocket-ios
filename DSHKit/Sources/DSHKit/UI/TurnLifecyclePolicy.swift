import Foundation

/// 单会话回合生命周期与倒置时间线增量差异的纯逻辑策略（无 UI 依赖、可单测）。
public enum TurnLifecyclePolicy {
    /// 收到 `turn/start` 时是否应该把回合置为「运行中」。
    /// 历史重放或重连快照若已包含同轮或更大序号的 `turn/end`，必须拦截，防止复活「深度求索中」。
    public static func shouldActivateTurn(
        sequence: Int,
        turn: Int,
        endedTurns: Set<Int>,
        turnEndSequences: [Int]
    ) -> Bool {
        if endedTurns.contains(turn) { return false }
        if turnEndSequences.contains(where: { $0 > sequence }) { return false }
        return true
    }

    public struct TimelineDiff: Equatable, Sendable {
        public let structureChanged: Bool
        public let reconfiguredIDs: [String]
        public var needsApply: Bool { structureChanged || !reconfiguredIDs.isEmpty }
    }

    /// 计算新旧行快照的结构变化与按需 `reconfigureItems` ID 集合（流式输出只命中 1 行）。
    public static func diffTimeline(
        oldIDs: [String],
        oldDigests: [String: Int],
        newRows: [(id: String, digest: Int)]
    ) -> TimelineDiff {
        let nextIDs = newRows.map(\.id)
        var reconfigured: [String] = []
        for row in newRows {
            if let oldDigest = oldDigests[row.id], oldDigest != row.digest {
                reconfigured.append(row.id)
            }
        }
        return TimelineDiff(
            structureChanged: nextIDs != oldIDs,
            reconfiguredIDs: reconfigured
        )
    }
}
