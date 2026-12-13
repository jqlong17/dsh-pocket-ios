// AgentPresetSettingsView
//
// 对话模式设置子页：直接读写官方 DSH 的 Agent Preset（标准 / 聊天 / PTC / 极简 / 创造及自定义模式）。

import SwiftUI
import DSHKit

/// 官方内置对话模式的本地化展示文案与图标映射。
///
/// 规则对齐 `deepseek-harness` `packages/preset/agent-preset-registry/src/display.ts`：
/// 内置预设（协议未发布 `name`）走本地化字典；自定义或覆写 `name` 的预设原样展示作者文案。
enum AgentPresetCopy {
    static func title(for preset: DSHAgentPreset) -> String {
        guard let kind = preset.builtInKind else {
            return preset.name ?? preset.id
        }
        switch kind {
        case .standard: return L10n.t("标准模式")
        case .chat: return L10n.t("聊天模式")
        case .ptc: return L10n.t("PTC 模式")
        case .minimal: return L10n.t("极简模式")
        case .cordis: return L10n.t("创造模式")
        }
    }

    static func description(for preset: DSHAgentPreset) -> String? {
        guard let kind = preset.builtInKind else {
            return preset.description
        }
        switch kind {
        case .standard:
            return L10n.t("处理代码、文件和资料，适合大多数任务。Agent 会按需使用检索、编辑和终端等工具。")
        case .chat:
            return L10n.t("接近 DeepSeek 网页端的对话体验：按需联网搜索、阅读链接后作答。不读写文件，也不运行命令。")
        case .ptc:
            return L10n.t("包含标准模式的所有能力，更适合批量调用工具，并对结果进行筛选、整理、去重、统计或汇总的任务。")
        case .minimal:
            return L10n.t("Agent 使用终端和图片读取工具，并支持上下文压缩，适合测试和对比其基础表现。")
        case .cordis:
            return L10n.t("用对话定制 DSH：让 Agent 编写插件，添加新功能或界面；也能组合工具和提示词，创建自己的模式。")
        }
    }

    static func iconName(for preset: DSHAgentPreset) -> String {
        guard let kind = preset.builtInKind else {
            return "puzzlepiece.extension"
        }
        switch kind {
        case .standard: return "sparkles"
        case .chat: return "bubble.left.and.bubble.right"
        case .ptc: return "chevron.left.forwardslash.chevron.right"
        case .minimal: return "bolt"
        case .cordis: return "wand.and.stars"
        }
    }
}

struct AgentPresetSettingsView: View {
    @Bindable var model: ConnectionModel

    private var store: AgentPresetStore { model.agentPresets }

    var body: some View {
        Form {
            if let error = store.errorMessage, !store.presets.isEmpty {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            if store.isLoading && store.presets.isEmpty {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(L10n.t("正在加载对话模式…"))
                            .foregroundStyle(.secondary)
                    }
                }
            } else if store.isUnsupported {
                Section {
                    Text(L10n.t("当前连接的服务器不支持对话模式设置（需要官方 DSH 0.3 及以上版本）。"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if let error = store.errorMessage, store.presets.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button(L10n.t("重试")) {
                            Task { await model.loadAgentPresets(force: true) }
                        }
                        .foregroundStyle(PocketTheme.brandText)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                let builtIn = store.builtInPresets
                let custom = store.customPresets

                if !builtIn.isEmpty {
                    Section {
                        ForEach(builtIn) { preset in
                            presetRow(preset)
                        }
                    } header: {
                        Text(L10n.t("内置模式"))
                    } footer: {
                        if custom.isEmpty {
                            Text(L10n.t("新建对话时默认使用所选模式，与电脑端 DSH 同步生效。已有对话保持创建时的模式。"))
                        }
                    }
                }

                if !custom.isEmpty {
                    Section {
                        ForEach(custom) { preset in
                            presetRow(preset)
                        }
                    } header: {
                        Text(L10n.t("自定义模式"))
                    } footer: {
                        Text(L10n.t("新建对话时默认使用所选模式，与电脑端 DSH 同步生效。已有对话保持创建时的模式。"))
                    }
                }
            }
        }
        .navigationTitle(L10n.t("对话模式"))
        .navigationBarTitleDisplayMode(.inline)
        .contentMargins(.bottom, PocketTabChromeMetrics.listBottomPadding, for: .scrollContent)
        .task {
            await model.loadAgentPresets(force: true)
        }
        .refreshable {
            await model.loadAgentPresets(force: true)
        }
    }

    @ViewBuilder
    private func presetRow(_ preset: DSHAgentPreset) -> some View {
        let isSavingThis = store.savingPresetId == preset.id
        Button {
            Task { await model.selectDefaultAgentPreset(preset) }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: AgentPresetCopy.iconName(for: preset))
                    .font(.body)
                    .imageScale(.medium)
                    .foregroundStyle(preset.isDefault ? PocketTheme.brandText : .secondary)
                    .frame(width: 24, height: 22, alignment: .center)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(AgentPresetCopy.title(for: preset))
                            .font(.body.weight(preset.isDefault ? .semibold : .regular))
                            .foregroundStyle(preset.isBroken ? .secondary : .primary)

                        if preset.isBroken {
                            Text(L10n.t("加载失败"))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.14), in: Capsule())
                        }
                    }

                    if let description = AgentPresetCopy.description(for: preset) {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let broken = preset.broken {
                        Text(broken)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.orange)
                            .lineLimit(3)
                    }
                }

                Spacer(minLength: 8)

                // 固定右侧状态列宽，避免切换勾选时文字折行跳动。
                ZStack {
                    if isSavingThis {
                        ProgressView()
                    } else if preset.isDefault {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(PocketTheme.brandText)
                    }
                }
                .frame(width: 22, height: 22, alignment: .trailing)
                .padding(.top, 1)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(preset.isBroken || store.isSaving)
        .opacity(preset.isBroken ? 0.6 : 1)
        .accessibilityAddTraits(preset.isDefault ? .isSelected : [])
        .accessibilityIdentifier("agent-preset-row-\(preset.id)")
    }
}
