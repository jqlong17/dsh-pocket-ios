import Foundation

/// 会话（用例 P30–P33）。
public struct DSHSession: Identifiable, Hashable, Sendable {
    public let sessionId: String
    public let updatedAt: Double
    public let running: Bool
    public let blank: Bool
    public let title: String?
    public let cwd: String?
    public let origin: String?
    public let parentSessionId: String?
    public let logPath: String?
    public let archived: Bool

    public var id: String { sessionId }

    public var isSubagent: Bool { origin == "subagent" || parentSessionId != nil }

    /// 对齐 DSH 桌面侧边栏：隐藏归档（外部过滤与单项标记）、subagent、空会话。
    public var isVisibleInList: Bool {
        guard !archived, !isSubagent, !blank else { return false }
        guard let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return true
    }

    /// 列表可见性：排除归档 id、subagent、空会话。
    public static func visible(in sessions: [DSHSession], archivedSessionIds: Set<String>) -> [DSHSession] {
        sessions.filter { !archivedSessionIds.contains($0.sessionId) && $0.isVisibleInList }
    }

    public init(sessionId: String, updatedAt: Double, running: Bool, blank: Bool,
                title: String? = nil, cwd: String? = nil,
                origin: String? = nil, parentSessionId: String? = nil,
                logPath: String? = nil, archived: Bool = false) {
        self.sessionId = sessionId
        self.updatedAt = updatedAt
        self.running = running
        self.blank = blank
        self.title = title
        self.cwd = cwd
        self.origin = origin
        self.parentSessionId = parentSessionId
        self.logPath = logPath
        self.archived = archived
    }
}

public struct DSHImageRef: Hashable, Sendable {
    public let attachmentId: String
    public let mediaType: String?
    public let bytes: Int?
    public let width: Int?
    public let height: Int?
    public let name: String?

    public init(attachmentId: String, mediaType: String? = nil, bytes: Int? = nil,
                width: Int? = nil, height: Int? = nil, name: String? = nil) {
        self.attachmentId = attachmentId
        self.mediaType = mediaType
        self.bytes = bytes
        self.width = width
        self.height = height
        self.name = name
    }
}

/// 一条聊天消息（用例 P20–P22、P26）。
public struct DSHMessage: Identifiable, Equatable, Sendable {
    public let id: String
    public let sequence: Int
    /// 所属回合号（DSH 的 `data.turn`）。
    /// 同一个 turn 的多条助手消息在界面上合并成一个回复块，与桌面端一致；
    /// App 端做合并，所以这里必须从解码层带出来，否则实时消息永远拿不到 turn。
    public let turn: Int?
    public let kind: String
    public let text: String
    public let isUser: Bool
    public let rpcId: String?
    public let images: [DSHImageRef]
    /// `source.kind`：`user` = 用户发出的消息；`user-question-reply` = 问答卡的回答
    /// （内容是一段 JSON，不是给人读的气泡）；nil = 老服务端没给。
    /// 为什么要在解码层带出来：重进会话时要靠它判断「这个问题已经答过了」
    /// （2026-11-24 卡片反复弹出的 bug）。
    public let sourceKind: String?
    /// `source.callId`：问答回复对应的问题调用，用来结算卡片。
    public let sourceCallId: String?

    public init(id: String, sequence: Int, kind: String, text: String,
                isUser: Bool, rpcId: String? = nil, images: [DSHImageRef] = [],
                turn: Int? = nil, sourceKind: String? = nil, sourceCallId: String? = nil) {
        self.id = id
        self.sequence = sequence
        self.turn = turn
        self.kind = kind
        self.text = text
        self.isUser = isUser
        self.rpcId = rpcId
        self.images = images
        self.sourceKind = sourceKind
        self.sourceCallId = sourceCallId
    }
}

/// `turn/end` 的失败原因。成功结束时为 nil。
public struct DSHTurnFailure: Equatable, Sendable {
    public let message: String
    public let code: String?

    public init(message: String, code: String?) {
        self.message = message
        self.code = code
    }
}

/// 工具过程事件（用例 P23–P24）。
public enum DSHStepEvent: Equatable, Sendable {
    case toolCall(seq: Int, turn: Int, callId: String, name: String, detail: String, arguments: String)
    case toolResult(seq: Int, turn: Int, callId: String, text: String, isError: Bool, images: [DSHImageRef])
    case turnStart(seq: Int, turn: Int)
    case turnEnd(seq: Int, turn: Int, failure: DSHTurnFailure?)

    /// 是否是问答卡的调用（`ask_user_question`）。
    ///
    /// 用途：精简模式不保留过程步骤，但问答卡不是「过程」——它是需要用户操作的卡片，
    /// 历史里的这类调用必须留下，否则重新打开会话时待答卡片会消失。
    public var isQuestionCall: Bool {
        if case .toolCall(_, _, _, let name, _, _) = self { return name == "ask_user_question" }
        return false
    }

    /// 是否是回合边界事件（`turn/start` 或 `turn/end`）。
    ///
    /// 精简模式下绝对不能过滤回合边界，否则重连或快照回放会丢掉 `turn/end`，
    /// 导致底部状态栏永久卡在「深度求索中」。
    public var isTurnBoundary: Bool {
        switch self {
        case .turnStart, .turnEnd: return true
        case .toolCall, .toolResult: return false
        }
    }

    /// 事件在会话里的序号。分页按序号切时用得到。
    public var sequence: Int {
        switch self {
        case .toolCall(let seq, _, _, _, _, _): return seq
        case .toolResult(let seq, _, _, _, _, _): return seq
        case .turnStart(let seq, _): return seq
        case .turnEnd(let seq, _, _): return seq
        }
    }

    var sortSeq: Int { sequence }

    var tag: String {
        switch self {
        case .toolCall: return "call"
        case .toolResult: return "result"
        case .turnStart: return "turnStart"
        case .turnEnd: return "turnEnd"
        }
    }
}

/// 历史分页（用例 P40）。
public struct DSHSessionPage: Sendable {
    public let records: [DSHRecord]
    public let hasMore: Bool

    public init(records: [DSHRecord], hasMore: Bool) {
        self.records = records
        self.hasMore = hasMore
    }
}

public enum DSHRecord: Equatable, Sendable {
    case message(DSHMessage)
    case step(DSHStepEvent)
    case title(seq: Int, title: String)
    case unknown
}

/// 实时 assistant 增量帧（用例 P25）。
public enum DSHStreamFrame: Equatable, Sendable {
    case start(attemptId: String, turn: Int, step: Int)
    case textDelta(attemptId: String, index: Int, text: String)
    case end(attemptId: String, outcome: String?)
    case other
}


public extension DSHSessionPage {
    /// 一页里最小的事件序号；没有可用记录时返回 nil（`beforeSeq` 游标用）。
    ///
    /// 放在协议层而不是协调器里：它只依赖记录本身，可单测，
    /// 也让「翻页游标」这件事有一个明确的名字（2026-12-02 分页修复）。
    var minSequence: Int? {
        records.compactMap { record -> Int? in
            switch record {
            case .message(let message): return message.sequence
            case .step(let step): return step.sequence
            case .title(let seq, _): return seq
            case .unknown: return nil
            }
        }.min()
    }
}
