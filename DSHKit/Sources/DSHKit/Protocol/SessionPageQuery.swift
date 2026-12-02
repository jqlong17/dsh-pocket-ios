import Foundation

/// `session/page` 的请求体构造。
///
/// 为什么单独抽出来：历史页**不能按消息条数取**。一个工具密集的轮次里，
/// 大量助手消息只有 `tool-call`、没有正文，客户端解码时会丢弃（它们属于「过程」，不是气泡）；
/// 按 24 条消息取一页，可能只换来 1 条可见消息，往上翻 10 条又回到同一段——
/// 表现就是「历史是空的、上滑也加载不出东西」（2026-12-02 真机）。
///
/// DSH 提供了 `turnWindow`：先满足「至少 N 条消息」，再向前跨过 M 个 turn/start 才停。
/// 这里固定为「至少 50 条、跨 2 轮」，与 DSH 自己客户端的取法一致。
public enum SessionPageQuery {
    public static let windowMinMessages = 50
    public static let windowMinTurns = 2

    /// - Parameter maxMessages: 本页消息上限；`turnWindow.minMessages` 不能超过它。
    public static func request(sessionId: String,
                               maxMessages: Int,
                               beforeSeq: Int? = nil,
                               throughSeq: Int? = nil) -> [String: Any] {
        var request: [String: Any] = [
            "address": ["kind": "session", "sessionId": sessionId],
            "maxMessages": maxMessages,
            "turnWindow": [
                "minMessages": min(windowMinMessages, maxMessages),
                "minTurns": windowMinTurns
            ]
        ]
        if let beforeSeq { request["beforeSeq"] = beforeSeq }
        if let throughSeq { request["throughSeq"] = throughSeq }
        return request
    }
}
