// 对话模式（Agent Preset）状态容器

import Foundation
import Observation
import DSHKit

/// 当前已连接 DSH 主机的对话模式名单与读写状态。
///
/// 独立成状态对象（与 `SessionStore` / `ApprovalInbox` 同构），
/// 避免给 `ConnectionModel` 堆叠更多存储属性。
@Observable
final class AgentPresetStore {
    var presets: [DSHAgentPreset] = []
    var isLoading = false
    var isSaving = false
    /// 正在写入的预设 id，用于在对应行显示进度指示。
    var savingPresetId: String?
    /// 目标服务器未挂载 `agentPresets`（例如旧版 DSH 或 Antigravity ACP 桥接）。
    var isUnsupported = false
    var hasLoaded = false
    var errorMessage: String?

    var defaultPreset: DSHAgentPreset? {
        presets.first(where: \.isDefault)
    }

    var defaultPresetId: String? {
        AgentPresetSetting.defaultPresetId(in: presets)
    }

    var builtInPresets: [DSHAgentPreset] {
        presets.filter(\.isBuiltIn)
    }

    var customPresets: [DSHAgentPreset] {
        presets.filter { !$0.isBuiltIn }
    }

    @MainActor
    func reset() {
        presets = []
        isLoading = false
        isSaving = false
        savingPresetId = nil
        isUnsupported = false
        hasLoaded = false
        errorMessage = nil
    }

    @MainActor
    func seedDemo() {
        presets = AgentPresetSetting.demoPresets
        isLoading = false
        isSaving = false
        savingPresetId = nil
        isUnsupported = false
        hasLoaded = true
        errorMessage = nil
    }
}
