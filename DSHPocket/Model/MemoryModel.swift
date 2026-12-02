import Foundation
import Observation
import DSHKit

/// 记忆的四种分类。host 只存字符串，中文标题属于 App 的展示层。
enum MemoryCategory: String, CaseIterable, Identifiable, Sendable {
    case about
    case preference
    case project
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .about: return L10n.t("关于你")
        case .preference: return L10n.t("偏好")
        case .project: return L10n.t("项目")
        case .other: return L10n.t("其他")
        }
    }

    var symbol: String {
        switch self {
        case .about: return "person"
        case .preference: return "slider.horizontal.3"
        case .project: return "folder"
        case .other: return "ellipsis.circle"
        }
    }

    static func from(_ raw: String) -> MemoryCategory {
        MemoryCategory(rawValue: raw) ?? .other
    }
}

/// 记忆 tab 的状态机：加载、增删改、离线缓存。
///
/// 为什么单独一个模型而不是塞进 ConnectionModel：记忆是这台电脑上的内容，
/// 与会话/连接状态无关；分开之后 tab 可以独立刷新、独立缓存，也不用改主模型。
@MainActor
@Observable
final class MemoryModel {
    private(set) var entries: [MemoryEntry] = []
    /// 这台电脑上的总开关。关闭时 tab 只显示引导，不展示/编辑条目。
    private(set) var enabled = false
    private(set) var injected = true
    /// 宿主上的记忆文件绝对路径（由 host 返回；拿不到时为 nil）。
    private(set) var file: String?
    private(set) var isLoading = false
    private(set) var didLoad = false
    private(set) var isOffline = false
    var errorMessage: String?

    private var client: DSHClient?
    private let cacheKey = "memory.cache.v1"

    func attach(_ client: DSHClient?) {
        self.client = client
    }

    /// 全局记忆（`scope == "global"`）。
    var globalEntries: [MemoryEntry] {
        entries.filter { $0.scope == "global" }.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// 按项目分组的记忆，按路径排序；组内按更新时间倒序。
    var projectGroups: [(path: String, entries: [MemoryEntry])] {
        var byPath: [String: [MemoryEntry]] = [:]
        for entry in entries where entry.scope.hasPrefix("project:") {
            let path = String(entry.scope.dropFirst("project:".count))
            byPath[path, default: []].append(entry)
        }
        return byPath.keys.sorted().map { path in
            (path, byPath[path, default: []].sorted { $0.updatedAt > $1.updatedAt })
        }
    }

    var isEmpty: Bool { entries.isEmpty }

    func load() async {
        guard let client else {
            isOffline = true
            restoreCacheIfNeeded()
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let snapshot = try await client.memory()
            entries = snapshot.entries.sorted { $0.updatedAt > $1.updatedAt }
            enabled = snapshot.enabled
            injected = snapshot.injected
            file = snapshot.file
            isOffline = false
            didLoad = true
            errorMessage = nil
            saveCache()
        } catch {
            isOffline = true
            errorMessage = error.localizedDescription
            restoreCacheIfNeeded()
            didLoad = true
        }
    }

    func add(text: String, category: MemoryCategory,
             projectPath: String? = nil) async -> Bool {
        guard let client else { return false }
        do {
            _ = try await client.addMemory(
                text: text,
                category: category.rawValue,
                scope: projectPath == nil ? "global" : "project",
                projectPath: projectPath
            )
            await load()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func update(id: String, text: String, category: MemoryCategory,
                projectPath: String? = nil) async -> Bool {
        guard let client else { return false }
        do {
            _ = try await client.updateMemory(
                id: id,
                text: text,
                category: category.rawValue,
                scope: projectPath == nil ? "global" : "project",
                projectPath: projectPath
            )
            await load()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func setEnabled(_ value: Bool) async -> Bool {
        guard let client else { return false }
        do {
            enabled = try await client.setMemoryEnabled(value)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func delete(id: String) async -> Bool {
        guard let client else { return false }
        do {
            try await client.deleteMemory(id: id)
            await load()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - 离线缓存

    private struct Cache: Codable {
        var entries: [MemoryEntry]
        var injected: Bool
        /// 旧缓存没有这个字段；nil 按关闭处理，不误报「已开启」。
        var enabled: Bool?
    }

    private func saveCache() {
        let cache = Cache(entries: entries, injected: injected, enabled: enabled)
        guard let data = try? JSONEncoder().encode(cache) else { return }
        UserDefaults.standard.set(data, forKey: cacheKey)
    }

    private func restoreCacheIfNeeded() {
        guard entries.isEmpty,
              let data = UserDefaults.standard.data(forKey: cacheKey),
              let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return }
        entries = cache.entries.sorted { $0.updatedAt > $1.updatedAt }
        injected = cache.injected
        enabled = cache.enabled ?? false
    }
}
