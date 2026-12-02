import Foundation

/// 自动记忆触发器：每 N 轮，或每天 HH:mm。
public struct AutoMemoryTrigger: Codable, Equatable, Sendable {
    public let kind: String
    public let every: Int?
    public let hour: Int?
    public let minute: Int?

    public init(kind: String, every: Int? = nil, hour: Int? = nil, minute: Int? = nil) {
        self.kind = kind
        self.every = every
        self.hour = hour
        self.minute = minute
    }

    public static func turns(every: Int = 10) -> AutoMemoryTrigger {
        AutoMemoryTrigger(kind: "turns", every: every)
    }

    public static func daily(hour: Int = 22, minute: Int = 0) -> AutoMemoryTrigger {
        AutoMemoryTrigger(kind: "daily", hour: hour, minute: minute)
    }

    /// 列表/表单里的一句话描述。
    public var summary: String {
        switch kind {
        case "daily": return String(format: "%02d:%02d", hour ?? 22, minute ?? 0)
        default: return "\(every ?? 10)"
        }
    }
}

public struct AutoMemoryTask: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let sessionId: String
    public let title: String
    public let trigger: AutoMemoryTrigger
    public let scope: String
    public let path: String?
    public let enabled: Bool
    public let runs: Int
    public let saved: Int
    public let lastTurn: Int
    public let createdAt: Double
    public let lastRunAt: Double?
    public let lastError: String?

    public init(id: String, sessionId: String, title: String, trigger: AutoMemoryTrigger,
                scope: String, path: String?, enabled: Bool, runs: Int, saved: Int,
                lastTurn: Int, createdAt: Double, lastRunAt: Double?, lastError: String?) {
        self.id = id
        self.sessionId = sessionId
        self.title = title
        self.trigger = trigger
        self.scope = scope
        self.path = path
        self.enabled = enabled
        self.runs = runs
        self.saved = saved
        self.lastTurn = lastTurn
        self.createdAt = createdAt
        self.lastRunAt = lastRunAt
        self.lastError = lastError
    }
}

struct AutoTasksResponse: Decodable {
    let tasks: [AutoMemoryTask]
}

struct AutoTaskResponse: Decodable {
    let task: AutoMemoryTask
}
