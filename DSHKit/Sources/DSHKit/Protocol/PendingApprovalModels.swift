import Foundation

/// 官方 DSH `approval/request` 交互端允许回传的决议值。
///
/// 契约来源：`@deepseek-ai/dsh-user-approval/types`（`ApprovalOutcome`）与
/// `@deepseek-ai/dsh-client-ui-approval`（`ApprovalDecision`）。
public enum ApprovalDecision: String, Equatable, Sendable {
    case allowOnce = "allowed-once"
    case reject = "rejected"
}

/// 一条挂起中的工具越权/跨目录授权审批请求。
public struct PendingApprovalRequest: Identifiable, Equatable, Sendable {
    public var id: String { eventId }
    public let clientId: String
    public let eventId: String
    public let sessionId: String?
    public let toolName: String
    public let callId: String?
    public let reason: String?
    public let displayReason: [String: String]

    public init(
        clientId: String,
        eventId: String,
        sessionId: String?,
        toolName: String,
        callId: String?,
        reason: String?,
        displayReason: [String: String]
    ) {
        self.clientId = clientId
        self.eventId = eventId
        self.sessionId = sessionId
        self.toolName = toolName
        self.callId = callId
        self.reason = reason
        self.displayReason = displayReason
    }

    /// 按界面语言挑选最适合展示的审批原因：优先 `displayReason` 对应语种，再回退到 `reason`。
    public func resolvedReason(preferEnglish: Bool) -> String? {
        if preferEnglish {
            if let en = Self.nonEmpty(displayReason["en"]) { return en }
            if let enPrefix = displayReason.first(where: { $0.key.lowercased().hasPrefix("en") }),
               let text = Self.nonEmpty(enPrefix.value) {
                return text
            }
        } else {
            if let zh = Self.nonEmpty(displayReason["zh"]) { return zh }
            if let zhPrefix = displayReason.first(where: { $0.key.lowercased().hasPrefix("zh") }),
               let text = Self.nonEmpty(zhPrefix.value) {
                return text
            }
        }
        if let raw = Self.nonEmpty(reason) { return raw }
        if let en = Self.nonEmpty(displayReason["en"]) { return en }
        return displayReason.values.compactMap(Self.nonEmpty).first
    }

    /// 从 `$events` 的 `waterfall` 原始字典解码一条审批请求。
    public static func decode(clientId: String, eventId: String, raw: [String: Any]) -> PendingApprovalRequest? {
        guard !clientId.isEmpty, !eventId.isEmpty else { return nil }
        guard let args = RemoteEventProtocol.arguments(in: raw),
              let toolName = nonEmpty(args["toolName"] as? String) else {
            return nil
        }
        let sessionId = RemoteEventProtocol.agentId(in: raw)
        let callId = nonEmpty(args["callId"] as? String)
        let reason = nonEmpty(args["reason"] as? String)
        var localized: [String: String] = [:]
        if let map = args["displayReason"] as? [String: Any] {
            for (locale, value) in map {
                if let text = nonEmpty(value as? String) {
                    localized[locale] = text
                }
            }
        }
        return PendingApprovalRequest(
            clientId: clientId,
            eventId: eventId,
            sessionId: sessionId,
            toolName: toolName,
            callId: callId,
            reason: reason,
            displayReason: localized
        )
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// 纯逻辑审批队列：管理多条并发审批的 FIFO 顺序、按会话分流与重连代际清理。
public struct PendingApprovalQueue: Equatable, Sendable {
    public private(set) var items: [PendingApprovalRequest] = []

    public init(items: [PendingApprovalRequest] = []) {
        self.items = items
    }

    /// 入队（同 `eventId` 幂等覆盖，不重复展示）。
    public mutating func enqueue(_ item: PendingApprovalRequest) {
        if let index = items.firstIndex(where: { $0.eventId == item.eventId }) {
            items[index] = item
        } else {
            items.append(item)
        }
    }

    /// 按 `eventId` 移除（用户已决议、留给电脑端或服务端下发 `cancel`）。
    @discardableResult
    public mutating func remove(eventId: String) -> PendingApprovalRequest? {
        guard let index = items.firstIndex(where: { $0.eventId == eventId }) else { return nil }
        return items.remove(at: index)
    }

    /// `$events` 断线重连收到新 `ready(clientId:)` 时清掉上一代失效连接的残留条目；
    /// 仍挂起的审批会由 Gateway 在新连接上自动重放。
    public mutating func resetForClientGeneration(_ newClientId: String) {
        items.removeAll { $0.clientId != newClientId }
    }

    /// 断开或切换主机时清空全部审批状态。
    public mutating func clear() {
        items.removeAll()
    }

    /// 当前打开会话对应的最早一条待审批请求（没有会话时不返回）。
    public func current(forSessionId sessionId: String?) -> PendingApprovalRequest? {
        guard let sessionId, !sessionId.isEmpty else { return nil }
        return items.first { $0.sessionId == sessionId || $0.sessionId == nil }
    }

    /// 不在当前可见会话中的最早一条待审批请求：
    /// - 在会话列表页（`visibleSessionId == nil`）：返回任意最早待审批项；
    /// - 在某个会话页：返回属于其它会话的最早待审批项。
    public func otherSessionPending(excluding visibleSessionId: String?) -> PendingApprovalRequest? {
        guard let visibleSessionId, !visibleSessionId.isEmpty else {
            return items.first
        }
        return items.first { item in
            guard let target = item.sessionId else { return false }
            return target != visibleSessionId
        }
    }

    /// 某会话是否存在挂起审批（可用于列表状态提示）。
    public func hasPending(forSessionId sessionId: String) -> Bool {
        items.contains { $0.sessionId == sessionId }
    }

    /// 按 `eventId` 查找当前队列中的最新条目（用于检测重连后是否已换代为新 `clientId`）。
    public func item(forEventId eventId: String) -> PendingApprovalRequest? {
        items.first { $0.eventId == eventId }
    }
}
