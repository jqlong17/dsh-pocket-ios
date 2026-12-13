import Foundation

/// 实时连接状态（模块 02）。
public enum SyncConnectionState: Equatable, Sendable {
    case idle
    case connecting
    case connected
    case reconnecting(attempt: Int)
    case disconnected(reason: String?)

    public var isConnected: Bool { self == .connected }
}

/// 协调者输出的增量（视图/Store 消费）。
public enum SessionUpdate: Equatable, Sendable {
    case snapshot(messages: [DSHMessage], steps: [DSHStepEvent], hasMore: Bool)
    case messages([DSHMessage])
    case step(DSHStepEvent)
    case title(seq: Int, title: String)
    case assistantStreamStart(attemptId: String, turn: Int)
    case assistantDelta(attemptId: String, text: String)
    case assistantStreamEnd(attemptId: String)
    case connection(SyncConnectionState)
    /// 更早历史是否还有（true = 还能继续 loadOlder）。
    case hasMore(Bool)
    /// HTTP 历史基线拉取成功（含重试后成功）。
    ///
    /// 为什么要单独发：基线失败会让会话只剩 WS 快照的尾部几条，界面看起来像「历史丢了」。
    /// 上层要靠这个信号把「历史没加载出来」的提示收起来。
    case baselineLoaded
    /// HTTP 历史基线重试后仍失败。`reason` 只进诊断日志，不直接展示给用户。
    case baselineFailed(reason: String)
}

public struct SyncConfig: Sendable {
    /// follow 首屏的消息上限。**故意比历史页小**：WS 单帧太大在公网隧道上会被拒，
    /// 而历史由 HTTP 基线负责，不需要让首帧背。
    public var maxMessages: Int
    /// HTTP 历史页（基线 / 更早一页）的消息上限。配合 `SessionPageQuery.turnWindow`，
    /// 保证一页至少能跨过两轮，不会取回一整页「只有工具调用」的助手消息。
    public var historyPageSize: Int
    /// 历史页是否保留过程步骤（工具调用/结果）。
    /// 精简模式（不显示过程）下置 false：这些步骤既不上屏也不参与分组，只占内存和首帧时间。
    /// 问答调用例外，始终保留（见 `DSHStepEvent.isQuestionCall`）。
    public var historyIncludesSteps: Bool
    public var watchdog: Duration
    public var baseBackoff: Duration
    public var maxBackoff: Duration
    public var pollInterval: Duration
    /// 首次连上时要不要再走一次 HTTP 基线。
    /// 会话内容已经在内存里（再次进入同一条会话）时置 false：只靠 WS 快照补齐，少拉一次整页。
    public var fetchHTTPBaseline: Bool

    public init(maxMessages: Int = 30,
                historyPageSize: Int = 100,
                historyIncludesSteps: Bool = true,
                watchdog: Duration = .seconds(25),
                baseBackoff: Duration = .seconds(1),
                maxBackoff: Duration = .seconds(15),
                pollInterval: Duration = .seconds(5),
                fetchHTTPBaseline: Bool = true) {
        self.maxMessages = maxMessages
        self.historyPageSize = historyPageSize
        self.historyIncludesSteps = historyIncludesSteps
        self.watchdog = watchdog
        self.baseBackoff = baseBackoff
        self.maxBackoff = maxBackoff
        self.pollInterval = pollInterval
        self.fetchHTTPBaseline = fetchHTTPBaseline
    }

    public static let `default` = SyncConfig()
}

public enum SyncError: Error, Equatable, Sendable {
    case timeout
    case closed
    case protocolViolation(String)
}

/// 可注入时钟：让看门狗/退避在测试中即时完成。
public protocol SyncClock: Sendable {
    func sleep(_ duration: Duration) async throws
    /// 超时竞速：超时抛 `SyncError.timeout`。
    func timeout(_ duration: Duration) async throws
    func now() -> Date
}

public struct RealSyncClock: SyncClock {
    public init() {}
    public func sleep(_ duration: Duration) async throws { try await Task.sleep(for: duration) }
    public func timeout(_ duration: Duration) async throws {
        try await Task.sleep(for: duration)
        throw SyncError.timeout
    }
    public func now() -> Date { Date() }
}

/// 协调者依赖的传输抽象（可 Mock）。
public protocol SyncTransport: Sendable {
    func snapshotPage(sessionId: String, maxMessages: Int) async throws -> DSHSessionPage
    func openFollow(sessionId: String, maxMessages: Int) async throws -> DSHWebSocketConnection
    func olderPage(sessionId: String, beforeSeq: Int, maxMessages: Int) async throws -> DSHSessionPage
}


/// 重连退避：指数增长、封顶、至少 1 秒。
/// 抽成纯函数是为了单测（协调器里只保留调用）。
public enum SyncBackoff {
    public static func delay(attempt: Int, max maxBackoff: Duration) -> Duration {
        let seconds = min(pow(2.0, Double(max(0, attempt - 1))),
                          Double(maxBackoff.components.seconds))
        return .seconds(max(seconds, 1))
    }
}
