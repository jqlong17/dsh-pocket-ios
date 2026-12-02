import Foundation
import Observation
import DSHKit

/// 记忆的作用域。只有这一根轴：它决定这条记忆在哪些会话里生效。
enum MemoryScopeChoice: Hashable, Sendable {
    case global
    case session(String)
    case project(String)

    /// 传给 host 的作用域词：global / project / session（路径与 id 另传）。
    var apiScope: String {
        switch self {
        case .global: return "global"
        case .session: return "session"
        case .project: return "project"
        }
    }

    /// 作用域是否可保存（选了工作区/会话但还没选具体项时不可）。
    var isValid: Bool {
        switch self {
        case .global: return true
        case .project(let path): return !path.isEmpty
        case .session(let id): return !id.isEmpty
        }
    }

    /// 存储里的完整作用域字符串。
    var scopeValue: String {
        switch self {
        case .global: return "global"
        case .session(let id): return "session:\(id)"
        case .project(let path): return "project:\(path)"
        }
    }

    var sessionId: String? {
        if case .session(let id) = self { return id }
        return nil
    }

    var projectPath: String? {
        if case .project(let path) = self { return path }
        return nil
    }

    static func from(scope: String) -> MemoryScopeChoice {
        if scope.hasPrefix("session:") {
            return .session(String(scope.dropFirst("session:".count)))
        }
        if scope.hasPrefix("project:") {
            return .project(String(scope.dropFirst("project:".count)))
        }
        return .global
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
    private(set) var fileSize = 0
    private(set) var journeySize = 0
    private(set) var autoTasks: [AutoMemoryTask] = []

    var fileSizeText: String { Self.sizeText(fileSize) }
    var journeySizeText: String { Self.sizeText(journeySize) }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    private static func sizeText(_ bytes: Int) -> String {
        byteFormatter.string(fromByteCount: Int64(bytes))
    }
    private(set) var isLoading = false
    private(set) var didLoad = false
    private(set) var isOffline = false
    var errorMessage: String?

    private var client: DSHClient?
    private let cacheKey = "memory.cache.v1"

    func attach(_ client: DSHClient?) {
        self.client = client
    }

    /// 全局记忆。
    var globalEntries: [MemoryEntry] {
        entries.filter { $0.scope == "global" }.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// 按项目分组的记忆，按路径排序；组内按更新时间倒序。
    var projectGroups: [(path: String, entries: [MemoryEntry])] {
        grouped(prefix: "project:").map { (path: $0.key, entries: $0.entries) }
    }

    /// 按会话分组的记忆，按会话 id 排序；组内按更新时间倒序。
    var sessionGroups: [(id: String, entries: [MemoryEntry])] {
        grouped(prefix: "session:").map { (id: $0.key, entries: $0.entries) }
    }

    var isEmpty: Bool { entries.isEmpty }

    private func grouped(prefix: String) -> [(key: String, entries: [MemoryEntry])] {
        var buckets: [String: [MemoryEntry]] = [:]
        for entry in entries where entry.scope.hasPrefix(prefix) {
            let key = String(entry.scope.dropFirst(prefix.count))
            buckets[key, default: []].append(entry)
        }
        return buckets.keys.sorted().map { key in
            (key, buckets[key, default: []].sorted { $0.updatedAt > $1.updatedAt })
        }
    }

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
            fileSize = snapshot.fileSize
            journeySize = snapshot.journeySize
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

    func loadAutoTasks() async {
        guard let client else { return }
        do {
            autoTasks = try await client.autoTasks()
        } catch {
            // 任务列表失败不覆盖记忆内容，保留上一次结果。
        }
    }

    func setAutoTask(_ id: String, enabled: Bool) async -> Bool {
        guard let client else { return false }
        do {
            _ = try await client.updateAutoTask(id, enabled: enabled)
            await loadAutoTasks()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func deleteAutoTask(_ id: String) async -> Bool {
        guard let client else { return false }
        do {
            try await client.deleteAutoTask(id)
            await loadAutoTasks()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func add(text: String, choice: MemoryScopeChoice) async -> Bool {
        guard let client else { return false }
        do {
            _ = try await client.addMemory(
                text: text,
                scope: choice.apiScope,
                projectPath: choice.projectPath,
                sessionId: choice.sessionId
            )
            await load()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func update(id: String, text: String, choice: MemoryScopeChoice) async -> Bool {
        guard let client else { return false }
        do {
            _ = try await client.updateMemory(
                id: id,
                text: text,
                scope: choice.apiScope,
                projectPath: choice.projectPath,
                sessionId: choice.sessionId
            )
            await load()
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

    /// 清理旅程（keepEntries=true）或重置全部记忆（false）。
    func reset(keepEntries: Bool) async -> Bool {
        guard let client else { return false }
        do {
            _ = try await client.resetMemory(keepEntries: keepEntries)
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
