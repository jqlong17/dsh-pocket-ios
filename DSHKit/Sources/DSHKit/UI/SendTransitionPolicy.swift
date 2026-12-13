import Foundation

/// 发送状态迁移、引用格式化与待发态优先级的纯逻辑策略（无 UI 依赖、可单测）。
public enum SendTransitionPolicy {
    public struct EntryFlags: Equatable, Sendable {
        public var heldOffline: Bool
        public var sendFailed: Bool
        public var accepted: Bool

        public init(heldOffline: Bool = false, sendFailed: Bool = false, accepted: Bool = false) {
            self.heldOffline = heldOffline
            self.sendFailed = sendFailed
            self.accepted = accepted
        }
    }

    public enum EntryTransition: Equatable, Sendable {
        case holdOffline
        case markFailed
        case markAccepted
        case clearHeldOffline
    }

    /// 计算发件箱条目的互斥状态迁移；若状态无变化返回 `nil`（避免无意义写盘）。
    public static func transition(_ flags: EntryFlags, event: EntryTransition) -> EntryFlags? {
        let next: EntryFlags
        switch event {
        case .holdOffline:
            next = EntryFlags(heldOffline: true, sendFailed: false, accepted: false)
        case .markFailed:
            next = EntryFlags(heldOffline: false, sendFailed: true, accepted: false)
        case .markAccepted:
            next = EntryFlags(heldOffline: false, sendFailed: false, accepted: true)
        case .clearHeldOffline:
            guard flags.heldOffline else { return nil }
            next = EntryFlags(heldOffline: false, sendFailed: flags.sendFailed, accepted: flags.accepted)
        }
        return next == flags ? nil : next
    }

    /// 把引用原文转成 DSH 原生 Markdown 引用块前缀。
    public static func quotedPrefix(for text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.map { "> \($0)" }.joined(separator: "\n") + "\n\n"
    }
}
