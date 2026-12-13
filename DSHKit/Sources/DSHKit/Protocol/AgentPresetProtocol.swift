import Foundation

/// 官方 DSH 内置的 5 种对话模式（Agent Preset）。
///
/// 与 `deepseek-harness` `packages/bundle/web-app/presets/*.patch.yml` 的 `id` 保持一致。
public enum DSHBuiltInAgentPreset: String, CaseIterable, Equatable, Hashable, Sendable {
    /// 标准模式：日常编程、文件处理与资料整理。
    case standard
    /// 聊天模式：接近网页端对话与联网搜索，不操作本地文件或终端。
    case chat
    /// PTC 模式（Programmatic Tool Calling）：批量调用工具并整理汇总。
    case ptc
    /// 极简模式：终端 + 图片读取 + 上下文压缩，适合测试与对比基础表现。
    case minimal
    /// 创造模式（`cordis`）：通过对话编写插件或定制 DSH 模式。
    case cordis
}

/// 单条 Agent 预设（对应官方 `AgentPresetRow`）。
public struct DSHAgentPreset: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let isDefault: Bool
    /// 预设声明自身发布的名称；官方内置预设在协议层省略该字段，由客户端按 locale 渲染。
    public let name: String?
    public let description: String?
    /// 激活失败诊断；健康预设为 nil。
    public let broken: String?

    public init(id: String, isDefault: Bool, name: String? = nil,
                description: String? = nil, broken: String? = nil) {
        self.id = id
        self.isDefault = isDefault
        self.name = name
        self.description = description
        self.broken = broken
    }

    public var isBroken: Bool { broken != nil }

    /// 对应的官方内置预设枚举；仅当 `id` 匹配且未发布自定义 `name` 时返回。
    ///
    /// 对齐官方 `packages/preset/agent-preset-registry/src/display.ts` 的 `isBuiltInPreset`：
    /// 用户若按内置 id 覆盖并自定义了 `name`，该条目拥有自己的文案，不走内置翻译表。
    public var builtInKind: DSHBuiltInAgentPreset? {
        guard name == nil else { return nil }
        return DSHBuiltInAgentPreset(rawValue: id)
    }

    public var isBuiltIn: Bool { builtInKind != nil }
}

/// 官方 DSH 对话模式（Agent Preset）的协议常量、解析与参数构造。
///
/// 底层能力归属：
/// - 名单查询：`agentPresets/list`（`@deepseek-ai/dsh-agent-preset-registry`）
/// - 新任务默认值：`settings/update` 写 `agent-preset-registry.selectedDefault`（volatile，立即生效）
/// - 空白会话切换：`agentPresets/select`（参数 `agentId` + `agentPreset`，返回字符串，调用方须用 `rpcVoid`）
public enum AgentPresetSetting {
    public static let listMethod = "agentPresets/list"
    public static let selectMethod = "agentPresets/select"
    public static let readMethod = "agentPresets/read"
    public static let composedMethod = "agentPresets/composed"
    public static let settingsUpdateMethod = "settings/update"
    public static let settingsNamespace = "agent-preset-registry"
    public static let selectedDefaultField = "selectedDefault"

    /// 解析 `agentPresets/list` 返回体。保留服务端顺序并按 `id` 去重（避免重复 key 崩溃）。
    public static func parseRoster(from value: [String: Any]) -> [DSHAgentPreset] {
        let rawList = value["presets"] as? [[String: Any]] ?? []
        var seen = Set<String>()
        var result: [DSHAgentPreset] = []
        result.reserveCapacity(rawList.count)

        for item in rawList {
            guard let rawId = item["id"] as? String else { continue }
            let id = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            let isDefault = (item["isDefault"] as? Bool) ?? false
            result.append(DSHAgentPreset(
                id: id,
                isDefault: isDefault,
                name: normalizedOptional(item["name"] as? String),
                description: normalizedOptional(item["description"] as? String),
                broken: normalizedOptional(item["broken"] as? String)
            ))
        }
        return result
    }

    /// 名单中当前被标记为默认的预设 id。
    public static func defaultPresetId(in presets: [DSHAgentPreset]) -> String? {
        presets.first(where: \.isDefault)?.id
    }

    /// 构造 `settings/update` 参数，将 `selectedDefault` 持久化到 DSH Host。
    public static func updateDefaultArgs(presetId: String) -> [String: Any] {
        [
            "ns": settingsNamespace,
            "patch": [selectedDefaultField: presetId]
        ]
    }

    /// 构造 `agentPresets/select` 参数，用于同步当前已打开但尚未开始的空白会话。
    public static func selectSessionArgs(sessionId: String, presetId: String) -> [String: Any] {
        [
            "agentId": sessionId,
            "agentPreset": presetId
        ]
    }

    /// 乐观更新：返回把目标 preset 设为唯一默认项后的新列表。
    public static func applyingDefault(_ presetId: String, to presets: [DSHAgentPreset]) -> [DSHAgentPreset] {
        presets.map { row in
            DSHAgentPreset(
                id: row.id,
                isDefault: row.id == presetId,
                name: row.name,
                description: row.description,
                broken: row.broken
            )
        }
    }

    /// 判断远端错误是否属于「目标服务器未挂载 AgentPresetRegistry」（旧版 DSH 或 ACP 桥接）。
    public static func isUnavailableError(message: String?) -> Bool {
        guard let raw = message?.lowercased(), !raw.isEmpty else { return false }
        return raw.contains("invocation-unavailable")
            || raw.contains("unknown method")
            || raw.contains("not found")
            || raw.contains("not registered")
            || raw.contains("unimplemented")
    }

    /// 演示模式内置名单（顺序对齐官方 `web-app` bundle）。
    public static var demoPresets: [DSHAgentPreset] {
        [
            DSHAgentPreset(id: DSHBuiltInAgentPreset.standard.rawValue, isDefault: true),
            DSHAgentPreset(id: DSHBuiltInAgentPreset.chat.rawValue, isDefault: false),
            DSHAgentPreset(id: DSHBuiltInAgentPreset.ptc.rawValue, isDefault: false),
            DSHAgentPreset(id: DSHBuiltInAgentPreset.minimal.rawValue, isDefault: false),
            DSHAgentPreset(id: DSHBuiltInAgentPreset.cordis.rawValue, isDefault: false),
        ]
    }

    private static func normalizedOptional(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
