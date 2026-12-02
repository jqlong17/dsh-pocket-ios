import Foundation

/// 「已完成，等待你的回复」是否还成立。
///
/// 背景（2026-12-02 用户反馈）：在电脑端已经回复过之后，iOS 会话列表仍然显示等待回复。
/// 原因：完成标记是本地状态，只在两种情况下清除——「看到会话又在运行」或「点进会话」。
/// 如果 App 在后台错过了运行中的那一刻（电脑端回复 → 跑完 → 回来），
/// 状态机只看到 false → false，标记就一直留着。
///
/// 判据：标记等待时记下当时的 `updatedAt`；之后该会话的 `updatedAt` 又前进了，
/// 说明别的端产生过新事件（每轮都以用户消息开始）——用户已经回复过，等待态应当消失。
public enum FinishedAwaitingPolicy {
    /// 毫秒时间戳的容差：同一事件的毫秒级抖动不算「新活动」。
    public static let toleranceMilliseconds: Double = 1_000

    /// - Parameters:
    ///   - markedUpdatedAt: 标记「等待回复」时会话的 updatedAt（毫秒）；0 表示旧版本没有记录。
    ///   - latestUpdatedAt: 本次刷新拿到的 updatedAt（毫秒）。
    /// - Returns: 是否应清除等待态。
    public static func shouldClear(markedUpdatedAt: Double,
                                   latestUpdatedAt: Double,
                                   tolerance: Double = toleranceMilliseconds) -> Bool {
        guard latestUpdatedAt > 0 else { return false }
        // 旧版本只存了 id、没存时间：无法证明它还成立，直接清掉，避免永远挂着。
        guard markedUpdatedAt > 0 else { return true }
        return latestUpdatedAt > markedUpdatedAt + tolerance
    }
}
