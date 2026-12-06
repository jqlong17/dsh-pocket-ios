import Foundation

/// 繁忙期点击发送时的本地调度动作。
public enum BusySubmitAction: Equatable, Sendable {
    case sendImmediately(PromptMode)
    case enqueueLocally
}

/// 排队等待在当前回复结束后自动发送的轻量条目（与 UIKit 图片解耦，供 `DSHKit` 单测验证）。
public struct LocalQueuedMessageItem: Equatable, Sendable, Identifiable {
    public let id: String
    public let sessionId: String
    public let text: String
    public let imageCount: Int
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString.lowercased(),
        sessionId: String,
        text: String,
        imageCount: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.sessionId = sessionId
        self.text = text
        self.imageCount = imageCount
        self.createdAt = createdAt
    }
}

/// 按会话隔离的纯逻辑 FIFO 本地排队存储与提交动作判定。
public struct LocalMessageQueue: Equatable, Sendable {
    private var itemsBySession: [String: [LocalQueuedMessageItem]] = [:]

    public init() {}

    /// 空闲期一律直接以 `.queue` 新开一轮；运行期按用户偏好决定本地排队展示或立即 `.steer` 插话。
    public static func resolveSubmitAction(isTurnRunning: Bool, preference: PromptMode) -> BusySubmitAction {
        guard isTurnRunning else { return .sendImmediately(.queue) }
        return preference == .queue ? .enqueueLocally : .sendImmediately(.steer)
    }

    public func items(forSessionId sessionId: String) -> [LocalQueuedMessageItem] {
        itemsBySession[sessionId] ?? []
    }

    public func count(forSessionId sessionId: String) -> Int {
        itemsBySession[sessionId]?.count ?? 0
    }

    public mutating func enqueue(_ item: LocalQueuedMessageItem) {
        var list = itemsBySession[item.sessionId] ?? []
        list.append(item)
        itemsBySession[item.sessionId] = list
    }

    @discardableResult
    public mutating func popNext(forSessionId sessionId: String) -> LocalQueuedMessageItem? {
        guard var list = itemsBySession[sessionId], !list.isEmpty else { return nil }
        let first = list.removeFirst()
        if list.isEmpty {
            itemsBySession.removeValue(forKey: sessionId)
        } else {
            itemsBySession[sessionId] = list
        }
        return first
    }

    @discardableResult
    public mutating func takeForEdit(id: String, sessionId: String) -> LocalQueuedMessageItem? {
        removeAndReturn(id: id, sessionId: sessionId)
    }

    @discardableResult
    public mutating func takeForImmediateSend(id: String, sessionId: String) -> LocalQueuedMessageItem? {
        removeAndReturn(id: id, sessionId: sessionId)
    }

    public mutating func remove(id: String, sessionId: String) {
        _ = removeAndReturn(id: id, sessionId: sessionId)
    }

    public mutating func clear(forSessionId sessionId: String) {
        itemsBySession.removeValue(forKey: sessionId)
    }

    private mutating func removeAndReturn(id: String, sessionId: String) -> LocalQueuedMessageItem? {
        guard var list = itemsBySession[sessionId],
              let idx = list.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = list.remove(at: idx)
        if list.isEmpty {
            itemsBySession.removeValue(forKey: sessionId)
        } else {
            itemsBySession[sessionId] = list
        }
        return removed
    }
}
