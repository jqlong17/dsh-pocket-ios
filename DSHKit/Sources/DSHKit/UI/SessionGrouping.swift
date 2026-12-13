import Foundation

/// 会话列表的分组与排序。
///
/// 规则（原先内联在模型里，无测试）：
/// - 置顶单独成一组，永远在最上方，组内按置顶顺序；
/// - 其余按工作区目录（cwd）分组，组的顺序 = 目录在列表里首次出现的顺序；
/// - 没有 cwd 的会话归入「其他」。
public enum SessionGrouping {
    public struct Item: Equatable, Sendable {
        public let sessionId: String
        public let cwd: String?
        /// 最后活跃时间戳（支持毫秒或秒，默认 0 保持原序）。
        public let updatedAt: Double
        public init(sessionId: String, cwd: String?, updatedAt: Double = 0) {
            self.sessionId = sessionId
            self.cwd = cwd
            self.updatedAt = updatedAt
        }
    }

    /// 统一毫秒与秒两种时间戳格式，便于排序比较。
    public static func normalizedTimestampMs(_ value: Double) -> Double {
        guard value > 0 else { return 0 }
        return value > 10_000_000_000 ? value : value * 1000
    }

    /// 按最后活跃时间降序稳定排序（相同时间戳保持原序）。
    public static func sortedByRecentActivity(_ items: [Item]) -> [Item] {
        items.enumerated()
            .sorted { lhs, rhs in
                let lt = normalizedTimestampMs(lhs.element.updatedAt)
                let rt = normalizedTimestampMs(rhs.element.updatedAt)
                if lt != rt { return lt > rt }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    public struct Group: Equatable, Sendable {
        /// 置顶组用固定 id；其它组用目录路径。
        public let id: String
        /// 目录名（未本地化）；调用方负责把 "__pinned__" / "__other__" / "default-workspace" 翻成文案。
        public let folder: String?
        public let sessionIds: [String]
        public let isPinned: Bool
    }

    public static let pinnedGroupId = "__pinned__"
    public static let otherGroupId = "__other__"
    public static let defaultWorkspaceFolder = "default-workspace"

    /// - Parameter directoryOrder: 目录的优先顺序（来自工作区列表的手动顺序）。
    ///   为空时退回「目录在会话列表里首次出现的顺序」，即旧行为。
    ///   拖动会话列表的工作区分组后，这个参数让顺序与 DSH 桌面端一致。
    public static func groups(items: [Item], pinnedIds: [String],
                              directoryOrder: [String] = []) -> [Group] {
        let sortedItems = sortedByRecentActivity(items)
        var result: [Group] = []
        let byId = Dictionary(sortedItems.map { ($0.sessionId, $0) }, uniquingKeysWith: { first, _ in first })
        let pinned = pinnedIds.compactMap { byId[$0] }
        if !pinned.isEmpty {
            result.append(Group(id: pinnedGroupId, folder: nil,
                                sessionIds: pinned.map(\.sessionId), isPinned: true))
        }
        let pinnedSet = Set(pinnedIds)
        var order: [String] = []
        var buckets: [String: [String]] = [:]
        for item in sortedItems where !pinnedSet.contains(item.sessionId) {
            let path = item.cwd?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let key = path.isEmpty ? otherGroupId : path
            if buckets[key] == nil {
                order.append(key)
                buckets[key] = []
            }
            buckets[key]?.append(item.sessionId)
        }
        // 有显式顺序时按它排（未在列表里的目录按最近活跃出现顺序排在后面）。
        var finalOrder = order
        if !directoryOrder.isEmpty {
            let rank = Dictionary(directoryOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            let fallbackRank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            finalOrder = order.sorted { lhs, rhs in
                let l = rank[lhs] ?? Int.max
                let r = rank[rhs] ?? Int.max
                if l != r { return l < r }
                return (fallbackRank[lhs] ?? Int.max) < (fallbackRank[rhs] ?? Int.max)
            }
        }
        for key in finalOrder {
            let folder: String? = key == otherGroupId ? nil : URL(fileURLWithPath: key).lastPathComponent
            result.append(Group(id: key, folder: folder, sessionIds: buckets[key] ?? [], isPinned: false))
        }
        return result
    }

    /// 展示顺序：置顶在前（按 pinnedIds 顺序），其余按最后活跃时间降序排列。
    public static func displayOrder(items: [Item], pinnedIds: [String]) -> [String] {
        let sortedItems = sortedByRecentActivity(items)
        guard !pinnedIds.isEmpty else { return sortedItems.map(\.sessionId) }
        let byId = Dictionary(sortedItems.map { ($0.sessionId, $0) }, uniquingKeysWith: { first, _ in first })
        let pinned = pinnedIds.compactMap { byId[$0]?.sessionId }
        let pinnedSet = Set(pinnedIds)
        return pinned + sortedItems.map(\.sessionId).filter { !pinnedSet.contains($0) }
    }
}
