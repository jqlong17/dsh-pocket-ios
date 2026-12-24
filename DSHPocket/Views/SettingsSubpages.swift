// SettingsSubpages
//
// 设置页的二级详情子页：让根设置页保持 Apple 原生「3 组卡片 + 摘要」的清爽一屏结构，
// 把分段选择器、多行说明、破坏性操作与开发者诊断下沉到各自的聚焦页面。

import SwiftUI
import UIKit
import DSHKit

// MARK: - 主机与连接详情（Wi-Fi 式 ⓘ 下沉页）

struct HostDetailSettingsView: View {
    @Bindable var model: ConnectionModel
    let hostId: String
    let connectionKindLabel: String
    let connectionStatusColor: Color
    let stability: (label: String, color: Color)
    let onSwitchToHost: (DSHHost) -> Void
    let onDisconnected: () -> Void

    @State private var showingDisconnectConfirm = false
    @State private var showingDeleteHostConfirm = false
    @State private var pendingEndpointDelete: SavedEndpoint?
    @State private var showingRenameAlert = false
    @State private var renameText = ""
    @Environment(\.dismiss) private var dismiss

    private var host: DSHHost? {
        model.hostStore.hosts.first { $0.id == hostId }
    }

    private var isCurrent: Bool {
        host?.id == model.connectedHost?.id
    }

    var body: some View {
        Form {
            if let host {
                statusSection(host)
                endpointsSection(host)
                if isCurrent {
                    smartRoutingSection
                }
                manageSection(host)
            }
        }
        .navigationTitle(host?.name ?? L10n.t("连接详情"))
        .navigationBarTitleDisplayMode(.inline)
        .alert(L10n.t("断开与电脑的连接？"), isPresented: $showingDisconnectConfirm) {
            Button(L10n.t("断开连接"), role: .destructive) {
                model.disconnect()
                dismiss()
                onDisconnected()
            }
            Button(L10n.t("取消"), role: .cancel) {}
        }
        .alert(L10n.t("删除这台主机？"), isPresented: $showingDeleteHostConfirm) {
            Button(L10n.t("删除"), role: .destructive) {
                if let host {
                    model.removeHost(id: host.id)
                }
                dismiss()
            }
            Button(L10n.t("取消"), role: .cancel) {}
        } message: {
            if let host {
                Text(L10n.tf("%@ 下的 %d 条地址会一起删除。只想删一条，请在地址行上单独删除。", host.name, host.endpoints.count))
            }
        }
        .alert(L10n.t("删除这条地址？"), isPresented: Binding(
            get: { pendingEndpointDelete != nil },
            set: { if !$0 { pendingEndpointDelete = nil } }
        ), presenting: pendingEndpointDelete) { endpoint in
            Button(L10n.t("删除"), role: .destructive) {
                model.removeEndpoint(endpoint.address)
                pendingEndpointDelete = nil
            }
            Button(L10n.t("取消"), role: .cancel) { pendingEndpointDelete = nil }
        } message: { endpoint in
            Text(endpoint.address)
        }
        .alert(L10n.t("重命名主机"), isPresented: $showingRenameAlert) {
            TextField(L10n.t("例如「Mac」「阿里云」"), text: $renameText)
            Button(L10n.t("保存")) {
                if let host {
                    model.renameHost(id: host.id, name: renameText)
                }
            }
            Button(L10n.t("取消"), role: .cancel) {}
        }
    }

    @ViewBuilder
    private func statusSection(_ host: DSHHost) -> some View {
        Section(L10n.t("连接状态")) {
            if isCurrent {
                LabeledContent(L10n.t("连接方式")) {
                    Text(connectionKindLabel)
                        .foregroundStyle(.secondary)
                }
                if DSHRelayURL.isRelayAddress(model.connection.serverAddress),
                   let relayConfig = RelayConnectionManager.shared.loadConfig(for: model.connection.serverAddress) {
                    LabeledContent(L10n.t("中继服务器")) {
                        Text(relayConfig.relayURL)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    LabeledContent(L10n.t("加密方式")) {
                        Text(L10n.t("AES-256-GCM 端到端加密"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent(L10n.t("状态")) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(connectionStatusColor)
                            .frame(width: 8, height: 8)
                        Text(model.connection.isConnected ? L10n.t("已连接") : model.liveConnectionState)
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent(L10n.t("地址")) {
                    Text(model.connection.serverAddress)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .contextMenu {
                    Button {
                        UIPasteboard.general.string = model.connection.serverAddress
                    } label: {
                        Label(L10n.t("复制地址"), systemImage: "doc.on.doc")
                    }
                }
                LabeledContent(L10n.t("稳定性")) {
                    HStack(spacing: 6) {
                        Sparkline(series: model.hostStore.probeLatency[model.connection.serverAddress])
                            .frame(width: 46, height: 14)
                        Circle()
                            .fill(stability.color)
                            .frame(width: 8, height: 8)
                        Text(stability.label)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                LabeledContent(L10n.t("状态")) {
                    Text(L10n.t("未连接"))
                        .foregroundStyle(.secondary)
                }
                Button(L10n.t("切换到这台电脑")) {
                    onSwitchToHost(host)
                }
                .foregroundStyle(PocketTheme.brandText)
            }
        }
    }

    @ViewBuilder
    private func endpointsSection(_ host: DSHHost) -> some View {
        Section(L10n.t("已保存地址")) {
            ForEach(host.endpoints) { endpoint in
                let isActive = endpoint.address == model.connection.serverAddress
                HStack(spacing: 10) {
                    Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                        .font(.body)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(isActive ? PocketTheme.brandText : Color.secondary.opacity(0.45))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(endpoint.transportLabel)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Text(endpoint.address)
                            .font(.caption.monospaced())
                            .foregroundStyle(isActive ? .primary : .secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 6)
                    if !isActive {
                        Button {
                            pendingEndpointDelete = endpoint
                        } label: {
                            Image(systemName: "trash")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L10n.t("删除这条地址"))
                        .accessibilityIdentifier("endpoint-delete-\(endpoint.address)")
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    guard !isActive || !model.connection.isConnected else { return }
                    Task { await model.switchToEndpoint(endpoint) }
                }
                .contextMenu {
                    Button {
                        UIPasteboard.general.string = endpoint.address
                    } label: {
                        Label(L10n.t("复制地址"), systemImage: "doc.on.doc")
                    }
                    if !isActive {
                        Button(role: .destructive) {
                            pendingEndpointDelete = endpoint
                        } label: {
                            Label(L10n.t("删除这条地址"), systemImage: "trash")
                        }
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if !isActive {
                        Button(role: .destructive) {
                            pendingEndpointDelete = endpoint
                        } label: {
                            Label(L10n.t("删除"), systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    private var smartRoutingSection: some View {
        Section {
            Toggle(L10n.t("自动切换连接"), isOn: Binding(
                get: { model.autoRouteEnabled },
                set: { enabled in
                    model.autoRouteEnabled = enabled
                    if enabled { Task { await model.autoRouteIfEnabled() } }
                }
            ))
        } header: {
            Text(L10n.t("智能选路"))
        } footer: {
            Text(L10n.t("局域网可用时优先用它（更快），不可用时切到最快的一条"))
        }
    }

    @ViewBuilder
    private func manageSection(_ host: DSHHost) -> some View {
        Section(L10n.t("管理")) {
            Button(L10n.t("重命名主机")) {
                renameText = host.name
                showingRenameAlert = true
            }
            if isCurrent {
                Button(L10n.t("断开连接"), role: .destructive) {
                    showingDisconnectConfirm = true
                }
            }
            Button(L10n.t("删除整台"), role: .destructive) {
                showingDeleteHostConfirm = true
            }
        }
    }
}

// MARK: - 外观与阅读

struct AppearanceSettingsView: View {
    @Bindable var model: ConnectionModel
    @AppStorage(AppearancePreference.storageKey) private var appearanceRaw = AppearancePreference.system.rawValue
    @AppStorage(TextSizePreference.storageKey) private var textSizeRaw = TextSizePreference.small.rawValue
    @AppStorage("dsh-pocket.session-list-mode") private var sessionListModeRaw = SessionListMode.grouped.rawValue

    private var selectedTextSize: TextSizePreference {
        TextSizePreference(rawValue: textSizeRaw) ?? .small
    }

    var body: some View {
        Form {
            Section(L10n.t("外观")) {
                Picker(L10n.t("外观"), selection: $appearanceRaw) {
                    ForEach(AppearancePreference.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section {
                Picker(L10n.t("字号"), selection: $textSizeRaw) {
                    ForEach(TextSizePreference.allCases) { size in
                        Text(size.title).tag(size.rawValue)
                    }
                }
                .pickerStyle(.segmented)

                Text(L10n.t("这段预览文字会随所选字号实时变化。"))
                    .font(.body)
                    .lineSpacing(4)
                    .foregroundStyle(.secondary)
                    .dynamicTypeSize(selectedTextSize.dynamicTypeSize)
                    .padding(.vertical, 4)
            } header: {
                Text(L10n.t("阅读字号"))
            } footer: {
                Text(L10n.t("字号只影响对话正文，不影响列表与按钮。"))
            }

            Section {
                Picker(L10n.t("显示方式"), selection: $sessionListModeRaw) {
                    ForEach(SessionListMode.allCases) { mode in
                        Text(mode.title()).tag(mode.rawValue)
                    }
                }
                Toggle(L10n.t("显示工具过程"), isOn: Binding(
                    get: { model.showToolProcess },
                    set: { model.showToolProcess = $0 }
                ))
            } header: {
                Text(L10n.t("会话与工具"))
            } footer: {
                Text(L10n.t("关闭时为精简模式：不显示过程、最近的回复完整排版、更早的纯文本；开启后显示每轮的工具调用并全部完整排版"))
            }
        }
        .navigationTitle(L10n.t("外观与阅读"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 提醒与发送

struct AlertsAndSendSettingsView: View {
    @Bindable var model: ConnectionModel

    var body: some View {
        Form {
            Section(L10n.t("通知")) {
                Toggle(L10n.t("完成提醒"), isOn: Binding(
                    get: { model.completionAlertsEnabled },
                    set: { _ in model.toggleCompletionAlerts() }
                ))
            }

            Section {
                sendModeRow(mode: .steer, title: L10n.t("插话发送"))
                sendModeRow(mode: .queue, title: L10n.t("排队发送"))
            } header: {
                Text(L10n.t("繁忙时的发送行为"))
            } footer: {
                Text(L10n.t("发送方式与电脑端共用同一份设置。空闲时总是新开一轮，此设置只在生成中生效。"))
            }
        }
        .navigationTitle(L10n.t("提醒与发送"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func sendModeRow(mode: PromptMode, title: String) -> some View {
        Button {
            Task { await model.setBusyEnterPreference(mode) }
        } label: {
            HStack {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                if model.busyEnterPreference == mode {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(PocketTheme.brandText)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 语言

struct LanguageSettingsView: View {
    var body: some View {
        Form {
            Section {
                ForEach(AppLanguage.allCases) { language in
                    Button {
                        LanguageStore.shared.code = language
                    } label: {
                        HStack {
                            Text(language.title())
                                .foregroundStyle(.primary)
                            Spacer()
                            if LanguageStore.shared.code == language {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(PocketTheme.brandText)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text(L10n.t("切换后界面立即生效。"))
            }
        }
        .navigationTitle(L10n.t("语言"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 数据与隐私

struct PrivacySettingsView: View {
    @Bindable var model: ConnectionModel
    @Binding var showingPrivacy: Bool

    var body: some View {
        Form {
            Section {
                HStack {
                    Text(L10n.t("已同意数据说明"))
                    Spacer()
                    if PrivacyConsent.hasAccepted {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(PocketTheme.brandText)
                    }
                }
                Button(L10n.t("查看数据如何流动")) {
                    showingPrivacy = true
                }
            } footer: {
                Text(L10n.t("所有对话内容只在你的手机和电脑之间传输，不经过第三方服务器。"))
            }

            Section {
                Button(L10n.t("撤回同意"), role: .destructive) {
                    PrivacyConsent.revoke()
                    model.disconnect()
                    showingPrivacy = true
                }
                .accessibilityIdentifier("privacy-revoke")
            }
        }
        .navigationTitle(L10n.t("数据与隐私"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 关于

struct AboutSettingsView: View {
    @Bindable var model: ConnectionModel
    let versionText: String

    var body: some View {
        Form {
            Section {
                LabeledContent(L10n.t("版本")) {
                    Text(versionText)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Link(destination: ConnectHeaderCard.usageDocURL) {
                    HStack {
                        Text(L10n.t("使用说明"))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("dsh-pocket.pobbot.com/docs")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .accessibilityIdentifier("about-usage-doc-link")

                Button {
                    model.replayOnboardingRequested = true
                } label: {
                    HStack {
                        Text(L10n.t("重新查看功能介绍"))
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .accessibilityIdentifier("settings-replay-onboarding")
            }
        }
        .navigationTitle(L10n.t("关于"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 开发者与诊断

struct DebugSettingsView: View {
    @Bindable var model: ConnectionModel
    @State private var copiedDiagnostics = false

    var body: some View {
        Form {
#if DEBUG
            Section(L10n.t("Pro 调试")) {
                Toggle(L10n.t("模拟 Pro 已解锁"), isOn: Binding(
                    get: { ProEntitlementStore.shared.debugForcePro },
                    set: { ProEntitlementStore.shared.debugForcePro = $0 }
                ))
            }
#endif
            Section {
                Button {
                    UIPasteboard.general.string = model.diagnostics.buildReport(for: model)
                    copiedDiagnostics = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.8))
                        copiedDiagnostics = false
                    }
                } label: {
                    HStack {
                        Label(
                            copiedDiagnostics ? L10n.t("已复制诊断信息") : L10n.t("复制诊断信息"),
                            systemImage: copiedDiagnostics ? "checkmark" : "stethoscope"
                        )
                        .foregroundStyle(copiedDiagnostics ? PocketTheme.brandText : .primary)
                        Spacer()
                    }
                }
                Button {
                    Task { await model.diagnoseBusyEnterWrite() }
                } label: {
                    Label(L10n.t("诊断发送方式写入"), systemImage: "stethoscope")
                }
            } header: {
                Text(L10n.t("诊断"))
            } footer: {
                Text(L10n.t("连不上时把诊断信息复制发给开发者，能省掉一轮来回。"))
            }

            Section(L10n.t("调试开关")) {
                Toggle(isOn: Binding(
                    get: { LayoutDebug.enabled },
                    set: { LayoutDebug.enabled = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("布局调试模式"))
                        Text(L10n.t("给关键组件画红框并标编号，方便沟通间距"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: Binding(
                    get: { model.hostStore.probeRunner.testMode },
                    set: { model.hostStore.probeRunner.testMode = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("连接探测测试模式"))
                        Text(L10n.t("每 10 秒探测一次（默认 60 秒），用于排查连接问题"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(L10n.t("开发者与诊断"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
