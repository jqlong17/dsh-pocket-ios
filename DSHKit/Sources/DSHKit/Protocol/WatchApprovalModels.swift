import Foundation

/// 高危操作分类器：与 Mac 插件 `plugin/lib/approval-bridge.js` 的 `HIGH_RISK_PATTERNS` 保持规则一致。
public enum ApprovalRiskClassifier {
    private static let patterns: [NSRegularExpression] = [
        #"\brm\s+(?:[^;&|\n]*\s)?(?:-[a-z]*r[a-z]*f|-[a-z]*f[a-z]*r|--recursive\b)"#,
        #"\brm(?=\s)[^;&|\n]*(?:\s-[a-z]*r\b[^;&|\n]*\s-[a-z]*f\b|\s-[a-z]*f\b[^;&|\n]*\s-[a-z]*r\b)"#,
        #"\brm\s+-[a-z]*r[a-z]*\s+/(?:\s|$|\*)"#,
        #"\bsudo\b"#,
        #"\bgit\s+push\b[^;&|\n]*(?:--force(?:-with-lease)?|\s-f(?:\s|$)|\s\+[A-Za-z0-9_./-]+)"#,
        #"\bgit\s+reset\s+--hard\b"#,
        #"\bgit\s+clean\b[^;&|\n]*-[a-z]*f[a-z]*d[a-z]*x|-[a-z]*d[a-z]*f[a-z]*x"#,
        #"\bchmod\s+(?:-[a-zA-Z]+\s+)*(?:0?777|a\+rwx)\b"#,
        #"(?:~|/root|/Users/[^/\s]+|/home/[^/\s]+)?/\.(?:ssh|aws|kube|gnupg)\b"#,
        #"(?:^|[\s/])\.env(?:\.[a-z0-9_-]+)?(?:\s|$)"#,
        #"\bmkfs(?:\.[a-z0-9]+)?\b"#,
        #"\bdd\s+if="#,
        #"\bdiskutil\b"#,
        #"\bfind\b[^;&|\n]*\s-delete\b"#,
        #"\b(?:curl|wget)\b[^|\n]*\|\s*(?:/(?:usr/)?bin/)?(?:sh|bash|zsh|python3?)\b"#,
        #"<\s*\(\s*(?:curl|wget)\b"#,
        #"\bbase64\s+(?:-d|--decode)\b[^|\n]*\|\s*(?:/(?:usr/)?bin/)?(?:sh|bash|zsh|python3?)\b"#,
        #"\bsecurity\s+(?:find-generic-password|find-internet-password|dump-keychain)\b"#,
        #"\b(?:shutdown|reboot|halt)\b"#,
        #"\bdrop\s+(?:table|database)\b"#,
        #"\bkillall\b"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private static func normalize(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\\r\n", with: "")
            .replacingOccurrences(of: "\\\n", with: "")
            .replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\'", with: "'")
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "`", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public static func isHighRisk(toolName: String, reason: String?) -> Bool {
        let combined = normalize("\(toolName)\n\(reason ?? "")")
        let range = NSRange(combined.startIndex..<combined.endIndex, in: combined)
        return patterns.contains { $0.firstMatch(in: combined, options: [], range: range) != nil }
    }
}

/// 精简后的 Watch 审批项（严格裁剪文本长度以控制 WatchConnectivity 负载与 Watch 内存）。
public struct WatchApprovalItem: Identifiable, Codable, Equatable, Sendable {
    public static let maxReasonLength = 120
    public static let maxTitleLength = 32

    public let id: String
    public let tool: String
    public let reason: String
    public let title: String
    public let risk: Bool
    public let at: Int64

    public init(id: String, tool: String, reason: String, title: String, risk: Bool, at: Int64) {
        self.id = id
        self.tool = tool
        self.reason = Self.truncate(reason, limit: Self.maxReasonLength)
        self.title = Self.truncate(title, limit: Self.maxTitleLength)
        self.risk = risk
        self.at = at
    }

    /// 从 iOS 端 `PendingApprovalRequest` 构造精简 Watch 条目。
    public init(from request: PendingApprovalRequest, sessionTitle: String?, preferEnglish: Bool, at: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        let resolvedReason = request.resolvedReason(preferEnglish: preferEnglish) ?? ""
        let rawReason = [resolvedReason, request.reason ?? ""].joined(separator: "\n")
        self.init(
            id: request.eventId,
            tool: request.toolName,
            reason: resolvedReason,
            title: sessionTitle ?? "",
            risk: ApprovalRiskClassifier.isHighRisk(toolName: request.toolName, reason: rawReason),
            at: at
        )
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let tool = try container.decodeIfPresent(String.self, forKey: .tool) ?? ""
        let reason = try container.decodeIfPresent(String.self, forKey: .reason) ?? ""
        let title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        let risk = try container.decodeIfPresent(Bool.self, forKey: .risk) ?? false
        let at = try container.decodeIfPresent(Int64.self, forKey: .at) ?? 0
        self.init(id: id, tool: tool, reason: reason, title: title, risk: risk, at: at)
    }

    private static func truncate(_ value: String, limit: Int) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit))
    }
}

/// 精简后的已完成会话提醒卡片项（严格裁剪长度以保证 WatchConnectivity 单帧 < 3 KB）。
public struct WatchCompletedItem: Codable, Equatable, Hashable, Identifiable, Sendable {
    public static let maxTitleLength = 32
    public static let maxSummaryLength = 120

    public var id: String { sessionId }
    public let sessionId: String
    public let eventId: String
    public let title: String
    public let summary: String
    public let at: Int64

    public init(sessionId: String, eventId: String, title: String, summary: String, at: Int64) {
        self.sessionId = sessionId
        self.eventId = eventId
        self.title = Self.truncate(title, limit: Self.maxTitleLength)
        self.summary = Self.truncate(summary, limit: Self.maxSummaryLength)
        self.at = at
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let sessionId = try container.decode(String.self, forKey: .sessionId)
        let eventId = try container.decodeIfPresent(String.self, forKey: .eventId) ?? ""
        let title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        let summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        let at = try container.decodeIfPresent(Int64.self, forKey: .at) ?? 0
        self.init(sessionId: sessionId, eventId: eventId, title: title, summary: summary, at: at)
    }

    private static func truncate(_ value: String, limit: Int) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit))
    }
}

/// Watch 与 iPhone 之间同步的审批与已完成会话快照（忽略未知字段以保持向前兼容）。
public struct WatchApprovalSnapshot: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let maxItems = 20
    public static let maxCompleted = 10

    public let v: Int
    public let rev: Int
    public let ts: Int64
    public let host: String
    public let items: [WatchApprovalItem]
    public let completed: [WatchCompletedItem]

    public init(
        v: Int = Self.currentVersion,
        rev: Int,
        ts: Int64,
        host: String,
        items: [WatchApprovalItem],
        completed: [WatchCompletedItem] = []
    ) {
        self.v = v
        self.rev = rev
        self.ts = ts
        self.host = host
        self.items = Array(items.prefix(Self.maxItems))
        self.completed = Array(completed.prefix(Self.maxCompleted))
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let v = try container.decodeIfPresent(Int.self, forKey: .v) ?? Self.currentVersion
        let rev = try container.decodeIfPresent(Int.self, forKey: .rev) ?? 0
        let ts = try container.decodeIfPresent(Int64.self, forKey: .ts) ?? 0
        let host = try container.decodeIfPresent(String.self, forKey: .host) ?? ""
        let items = try container.decodeIfPresent([WatchApprovalItem].self, forKey: .items) ?? []
        let completed = try container.decodeIfPresent([WatchCompletedItem].self, forKey: .completed) ?? []
        self.init(v: v, rev: rev, ts: ts, host: host, items: items, completed: completed)
    }

    public func encodedDictionary() -> [String: Any]? {
        guard let data = try? JSONEncoder().encode(self),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return dict
    }

    public static func decode(from dictionary: [String: Any]) -> WatchApprovalSnapshot? {
        guard JSONSerialization.isValidJSONObject(dictionary),
              let data = try? JSONSerialization.data(withJSONObject: dictionary) else {
            return nil
        }
        return try? JSONDecoder().decode(WatchApprovalSnapshot.self, from: data)
    }
}

/// 纯值类型 Watch 审批与已完成会话队列状态机。
public struct WatchApprovalDeck: Equatable, Sendable {
    public private(set) var items: [WatchApprovalItem]
    public private(set) var completed: [WatchCompletedItem]
    public private(set) var currentIndex: Int
    public private(set) var lastRevision: Int
    public private(set) var host: String

    public init(
        items: [WatchApprovalItem] = [],
        completed: [WatchCompletedItem] = [],
        currentIndex: Int = 0,
        lastRevision: Int = 0,
        host: String = ""
    ) {
        self.items = Array(items.prefix(WatchApprovalSnapshot.maxItems))
        self.completed = Array(completed.prefix(WatchApprovalSnapshot.maxCompleted))
        self.currentIndex = self.items.isEmpty ? 0 : min(max(0, currentIndex), self.items.count - 1)
        self.lastRevision = lastRevision
        self.host = host
    }

    public var count: Int { items.count }
    public var isEmpty: Bool { items.isEmpty }
    public var isAllClear: Bool { items.isEmpty && completed.isEmpty }
    public var current: WatchApprovalItem? {
        guard !items.isEmpty, items.indices.contains(currentIndex) else { return nil }
        return items[currentIndex]
    }

    /// 顶部页码显示（例如 `1/3`；空队列返回 `0/0`）。
    public var positionDisplay: String {
        items.isEmpty ? "0/0" : "\(currentIndex + 1)/\(items.count)"
    }

    /// 动作：循环切换到下一条。
    public mutating func next() {
        guard items.count > 1 else { return }
        currentIndex = (currentIndex + 1) % items.count
    }

    /// 乐观移除单条（同意或拒绝后立即切换），返回可回滚快照。
    @discardableResult
    public mutating func applyOptimisticSingle(id: String) -> WatchApprovalDeck {
        let rollback = self
        items.removeAll { $0.id == id }
        clampIndex()
        return rollback
    }

    /// 乐观移除多条（同意全部或拒绝全部），返回可回滚快照。
    @discardableResult
    public mutating func applyOptimisticBatch(ids: [String]) -> WatchApprovalDeck {
        let rollback = self
        let target = Set(ids)
        items.removeAll { target.contains($0.id) }
        clampIndex()
        return rollback
    }

    /// 检查给定 ID 列表是否包含任意高危操作（用于「同意全部」前弹一次确认）。
    public func containsHighRisk(ids: [String]) -> Bool {
        let target = Set(ids)
        return items.contains { target.contains($0.id) && $0.risk }
    }

    @discardableResult
    public mutating func applyOptimisticContinue(sessionId: String) -> WatchApprovalDeck {
        applyOptimisticDismiss(sessionId: sessionId)
    }

    @discardableResult
    public mutating func applyOptimisticContinueAll(sessionIds: [String]) -> WatchApprovalDeck {
        applyOptimisticDismissAll(sessionIds: sessionIds)
    }

    @discardableResult
    public mutating func applyOptimisticDismiss(sessionId: String) -> WatchApprovalDeck {
        let rollback = self
        completed.removeAll { $0.sessionId == sessionId }
        return rollback
    }

    @discardableResult
    public mutating func applyOptimisticDismissAll(sessionIds: [String]) -> WatchApprovalDeck {
        let rollback = self
        let target = Set(sessionIds)
        completed.removeAll { target.contains($0.sessionId) }
        return rollback
    }

    /// 用服务端/手机端最新快照对齐状态；仅当 revision >= 当前（或强制覆盖）时更新。
    public mutating func reconcile(with snapshot: WatchApprovalSnapshot, force: Bool = false) {
        let emptinessChanged = (snapshot.items.isEmpty != items.isEmpty) || (snapshot.completed.isEmpty != completed.isEmpty)
        guard force || snapshot.rev >= lastRevision || emptinessChanged else { return }
        let previousId = current?.id
        items = Array(snapshot.items.prefix(WatchApprovalSnapshot.maxItems))
        completed = Array(snapshot.completed.prefix(WatchApprovalSnapshot.maxCompleted))
        lastRevision = max(lastRevision, snapshot.rev)
        if !snapshot.host.isEmpty {
            host = snapshot.host
        }
        if let previousId, let keptIndex = items.firstIndex(where: { $0.id == previousId }) {
            currentIndex = keptIndex
        } else {
            clampIndex()
        }
    }

    private mutating func clampIndex() {
        if items.isEmpty {
            currentIndex = 0
        } else if currentIndex >= items.count {
            currentIndex = 0
        } else if currentIndex < 0 {
            currentIndex = 0
        }
    }
}
