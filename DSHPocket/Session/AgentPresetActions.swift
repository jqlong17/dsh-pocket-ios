// 对话模式（Agent Preset）读写与空白会话同步

import Foundation
import DSHKit

extension ConnectionModel {
    /// 当前连接是否支持进入「对话模式」设置。
    ///
    /// 演示模式可直接体验；真实连接下仅官方 DSH 主机支持（Antigravity ACP 桥接不提供 DSH preset）。
    var canConfigureAgentPresets: Bool {
        if demo.isDemoMode { return true }
        guard connection.isConnected else { return false }
        return connectedHost?.isAcp != true
    }

    /// 切换机器或断开连接时清空已缓存的对话模式名单：每台 DSH 的预设与默认值各自独立。
    @MainActor
    func invalidateAgentPresets() {
        agentPresets.reset()
    }

    /// 从当前连接的 DSH 拉取全部可用对话模式及默认值（`agentPresets/list`）。
    @MainActor
    func loadAgentPresets(force: Bool = false) async {
        if demo.isDemoMode {
            if !agentPresets.hasLoaded || agentPresets.presets.isEmpty {
                agentPresets.seedDemo()
            }
            return
        }
        guard connection.isConnected else { return }
        if connectedHost?.isAcp == true {
            agentPresets.presets = []
            agentPresets.isUnsupported = true
            agentPresets.hasLoaded = true
            agentPresets.errorMessage = nil
            return
        }
        if agentPresets.isLoading { return }
        if !force, agentPresets.hasLoaded { return }

        agentPresets.isLoading = true
        agentPresets.errorMessage = nil
        defer { agentPresets.isLoading = false }

        do {
            let value = try await rpcClient.rpcAdapted(AgentPresetSetting.listMethod, args: [:])
            let parsed = AgentPresetSetting.parseRoster(from: value)
            agentPresets.presets = parsed
            agentPresets.isUnsupported = parsed.isEmpty
            agentPresets.hasLoaded = true
            agentPresets.errorMessage = nil
        } catch {
            if isAgentPresetUnavailableError(error) {
                agentPresets.presets = []
                agentPresets.isUnsupported = true
                agentPresets.hasLoaded = true
                agentPresets.errorMessage = nil
                return
            }
            agentPresets.errorMessage = Self.isTransientNetworkError(error)
                ? L10n.t("现在没网，连上之后再试")
                : error.localizedDescription
            recordDiagnostic("对话模式列表加载失败：\(error.localizedDescription)")
        }
    }

    /// 将选中的模式设为 DSH 新任务默认模式（`settings/update` → `agent-preset-registry.selectedDefault`）。
    ///
    /// 乐观更新 + 失败回滚；保存后再回读服务端名单保证权威一致，
    /// 若当前已打开一条空白会话则同步调用 `agentPresets/select`。
    @MainActor
    func selectDefaultAgentPreset(_ preset: DSHAgentPreset) async {
        guard !preset.isBroken, !agentPresets.isSaving else { return }
        if preset.isDefault { return }

        if demo.isDemoMode {
            agentPresets.presets = AgentPresetSetting.applyingDefault(preset.id, to: agentPresets.presets)
            agentPresets.errorMessage = nil
            return
        }
        guard canConfigureAgentPresets else { return }

        let previous = agentPresets.presets
        agentPresets.presets = AgentPresetSetting.applyingDefault(preset.id, to: previous)
        agentPresets.isSaving = true
        agentPresets.savingPresetId = preset.id
        agentPresets.errorMessage = nil
        defer {
            agentPresets.isSaving = false
            agentPresets.savingPresetId = nil
        }

        do {
            _ = try await rpcClient.rpcAdapted(
                AgentPresetSetting.settingsUpdateMethod,
                args: AgentPresetSetting.updateDefaultArgs(presetId: preset.id)
            )
            // 写完立刻回读一次名单，以 Host 实际生效的 isDefault 为准。
            if let refreshed = try? await rpcClient.rpcAdapted(AgentPresetSetting.listMethod, args: [:]) {
                let parsed = AgentPresetSetting.parseRoster(from: refreshed)
                if !parsed.isEmpty {
                    agentPresets.presets = parsed
                }
            }
            // 对齐桌面端：若当前停在一条未开始的空白会话上，顺带把该会话切到新模式。
            if let selected = sessionStore.selected, selected.blank {
                do {
                    try await rpcClient.rpcVoidAdapted(
                        AgentPresetSetting.selectMethod,
                        args: AgentPresetSetting.selectSessionArgs(sessionId: selected.sessionId,
                                                                   presetId: preset.id)
                    )
                } catch {
                    recordDiagnostic("空白会话同步对话模式跳过：\(error.localizedDescription)")
                }
            }
            recordDiagnostic("对话模式已切换为：\(preset.id)")
        } catch {
            agentPresets.presets = previous
            DiagFileLog.log("agentPreset-write-FAILED id=\(preset.id) error=\(error)")
            agentPresets.errorMessage = Self.isTransientNetworkError(error)
                ? L10n.t("现在没网，连上之后再试")
                : "\(L10n.t("切换对话模式失败"))：\(error.localizedDescription)"
        }
    }

    private func isAgentPresetUnavailableError(_ error: Error) -> Bool {
        if case let ConnectionError.server(code) = error, code == 404 {
            return true
        }
        return AgentPresetSetting.isUnavailableError(message: error.localizedDescription)
    }
}
