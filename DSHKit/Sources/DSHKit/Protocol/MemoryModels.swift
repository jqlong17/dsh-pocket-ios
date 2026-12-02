import Foundation

/// 一条长期记忆。字段与连接器的 `memory.json` 一一对应。
public struct MemoryEntry: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public var text: String
    public var category: String
    /// `global` 或 `project:<绝对路径>`。决定它只影响所有会话，还是某个工作区。
    public var scope: String
    public var source: String
    public var createdAt: TimeInterval
    public var updatedAt: TimeInterval

    public init(id: String, text: String, category: String, scope: String = "global",
                source: String, createdAt: TimeInterval, updatedAt: TimeInterval) {
        self.id = id
        self.text = text
        self.category = category
        self.scope = scope
        self.source = source
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// `agent` 表示这条是它自己记的，其余按用户记的展示。
    public var isFromAgent: Bool { source == "agent" }
}

/// 一次拉取的结果：条目 + 这台电脑是否真的会把记忆注入对话。
public struct MemorySnapshot: Equatable, Sendable {
    public let entries: [MemoryEntry]
    /// 这台电脑上记忆总开关是否打开。关闭时不注入，也不允许编辑。
    public let enabled: Bool
    public let injected: Bool
    /// 宿主上的绝对路径（只有读得到时才显示）。
    public let file: String?

    public init(entries: [MemoryEntry], enabled: Bool, injected: Bool, file: String? = nil) {
        self.entries = entries
        self.enabled = enabled
        self.injected = injected
        self.file = file
    }
}

/// 记忆端点的业务错误。连接器返回 `{ ok: false, error: { code, message } }`。
public enum MemoryAPIFailure: Error, Equatable, LocalizedError {
    case server(code: String, message: String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case let .server(_, message): return message
        case .invalidResponse: return "服务器响应格式无效"
        }
    }
}

public enum MemoryDecoding {
    /// 解析 `{ ok, entries, injected }`。脏条目逐条丢弃，不整份失败。
    public static func snapshot(from data: Data) throws -> MemorySnapshot {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MemoryAPIFailure.invalidResponse
        }
        let rawEntries = root["entries"] as? [[String: Any]] ?? []
        return MemorySnapshot(
            entries: rawEntries.compactMap(entry(from:)),
            enabled: root["enabled"] as? Bool ?? false,
            injected: root["injected"] as? Bool ?? true,
            file: root["file"] as? String
        )
    }

    public static func entry(from raw: [String: Any]) -> MemoryEntry? {
        guard let id = raw["id"] as? String, !id.isEmpty,
              let text = raw["text"] as? String, !text.isEmpty else { return nil }
        let createdAt = number(raw["createdAt"]) ?? 0
        return MemoryEntry(
            id: id,
            text: text,
            category: raw["category"] as? String ?? "other",
            scope: raw["scope"] as? String ?? "global",
            source: raw["source"] as? String ?? "user",
            createdAt: createdAt,
            updatedAt: number(raw["updatedAt"]) ?? createdAt
        )
    }

    private static func number(_ raw: Any?) -> TimeInterval? {
        switch raw {
        case let value as NSNumber: return value.doubleValue
        case let value as Double: return value
        case let value as Int: return TimeInterval(value)
        default: return nil
        }
    }
}
