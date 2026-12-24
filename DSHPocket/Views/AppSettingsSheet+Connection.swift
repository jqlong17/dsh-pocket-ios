// AppSettingsSheet+Connection

import SwiftUI
import DSHKit

/// 设置页里「主机 / 地址」相关的行视图。
///
/// 拆出来的原因：AppSettingsSheet 本身已经 690 行（app 阈值 600），
/// 而连接这块的视图与其它设置项（语言、工作区、调试）没有耦合，
/// 放在一起只会让「这一页有哪些设置」变得难读。
extension AppSettingsSheet {
    /// 当前主机（顶部那块用）。
    /// 当前连接的主机：**由实际地址反推**，不是「上次选中的主机」。
    /// 两者在回滚/兜底时会分叉，用它才能保证「界面显示的那台 == 会话列表那台」。
    var currentHost: DSHHost? {
        model.connectedHost
    }


    /// 设置页极简电脑行（Wi-Fi / 蓝牙风格）：一机一行，点整行切换（当前主机进详情），点 ⓘ 进连接与地址详情页，左滑快捷重命名/删除。
    @ViewBuilder
    func hostRow(_ host: DSHHost) -> some View {
        let isRealConnected = !model.demo.isDemoMode && model.connection.isConnected
        let isCurrent = !model.demo.isDemoMode && host.id == model.connectedHost?.id
        SettingsHostRow(
            name: hostDisplayName(host),
            subtitle: hostSubtitle(host, isCurrent: isCurrent),
            icon: host.isAcp ? "terminal.fill" : "desktopcomputer",
            isCurrent: isCurrent,
            isConnected: isRealConnected,
            isSwitching: model.connection.switchingHostId == host.id,
            statusDotColor: isCurrent ? connectionStatusColor : nil,
            onSelect: {
                if isCurrent && isRealConnected {
                    inspectedHostId = host.id
                } else {
                    switchTo(host)
                }
            },
            onInspect: { inspectedHostId = host.id }
        )
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                pendingHostDelete = host
            } label: {
                Label(L10n.t("删除整台"), systemImage: "trash")
            }
            Button {
                renamingHostId = host.id
                renameHostText = host.name
            } label: {
                Label(L10n.t("重命名"), systemImage: "pencil")
            }
            .tint(.blue)
        }
    }

    /// 同机多实例时追加端口区分，其它情况直接显示主机名。
    private func hostDisplayName(_ host: DSHHost) -> String {
        guard let port = host.port else { return host.name }
        let hasSibling = model.hostStore.hosts.contains {
            $0.id != host.id && $0.machine == host.machine && $0.instanceId != host.instanceId
        }
        return hasSibling ? "\(host.name) · \(L10n.t("端口")) \(port)" : host.name
    }

    /// 首页极简副标题：不展示原始 URL，只用人类可读的方式说明连接状态或地址概要。
    private func hostSubtitle(_ host: DSHHost, isCurrent: Bool) -> String {
        if isCurrent {
            if model.connection.isConnected {
                return "\(connectionKindLabel) · \(L10n.t("已连接"))"
            }
            return model.liveConnectionState
        }
        let kind = host.preferredEndpoint?.transportLabel ?? L10n.t("未连接")
        if host.endpoints.count > 1 {
            return "\(kind) · \(L10n.tf("%d 条地址", host.endpoints.count))"
        }
        return kind
    }

    /// 点主机即切换；正在切其它连不上的主机时立刻抢占取消，失败才明示。
    func switchTo(_ host: DSHHost) {
        if !model.demo.isDemoMode, host.id == model.connectedHost?.id, model.connection.isConnected { return }
        if model.connection.switchingHostId == host.id { return }
        switchError = nil
        Task {
            let outcome = await model.switchHostPreemptible(to: host.id)
            if outcome == .failed {
                switchError = L10n.t("连不上 ") + host.name
                    + L10n.t("，已保持原连接不变。检查那台机器的 DSH 是否在运行。")
            }
        }
    }
}

private enum ManualAddMode: String, CaseIterable, Identifiable {
    case direct, relay
    var id: String { rawValue }
    var label: String {
        self == .direct ? L10n.t("直连 / 隧道") : L10n.t("Pocket 中继 (E2EE)")
    }
}

/// 设置页「手动添加」弹窗（纯 DSH 手动连接）：支持「地址 + 访问密码」、直接粘贴带 `?pair=` 的配对链接，或配置 Pocket 中继 (E2EE)。
struct ManualAddHostSheet: View {
    @Bindable var model: ConnectionModel
    var onConnected: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var mode: ManualAddMode = .direct
    @State private var addressText = ""
    @State private var pinText = ""
    @State private var showingPin = false
    @State private var relayURLText = DSHRelayConfig.defaultRelayURL
    @State private var relayRoomId = ""
    @State private var relayToken = ""
    @State private var relayKey = ""
    @State private var relayPairToken = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    private var canSubmit: Bool {
        guard !isSubmitting else { return false }
        if mode == .relay {
            let cfg = DSHRelayConfig(
                relayURL: relayURLText,
                roomId: relayRoomId.trimmingCharacters(in: .whitespacesAndNewlines),
                token: relayToken.trimmingCharacters(in: .whitespacesAndNewlines),
                keyBase64: relayKey.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            return cfg.isValid
        }
        return !addressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L10n.t("连接方式"), selection: $mode) {
                        ForEach(ManualAddMode.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if mode == .relay {
                    Section {
                        Button {
                            if let pasted = UIPasteboard.general.string,
                               let parsed = DSHRelayPairingURI.parse(pasted) {
                                relayURLText = parsed.config.relayURL
                                relayRoomId = parsed.config.roomId
                                relayToken = parsed.config.token
                                relayKey = parsed.config.keyBase64
                                relayPairToken = parsed.pairToken ?? ""
                                errorMessage = nil
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                            } else {
                                errorMessage = L10n.t("剪贴板不是有效的 dsh-pocket://relay 配对链接")
                            }
                        } label: {
                            Label(L10n.t("粘贴中继配对链接"), systemImage: "doc.on.clipboard")
                        }
                        TextField(L10n.t("中继服务器（默认 wss://relay.pobbot.com）"), text: $relayURLText)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("Room ID", text: $relayRoomId)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Pairing Token", text: $relayToken)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("E2EE Key (base64url)", text: $relayKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } footer: {
                        Text(L10n.t("无需 Tailscale 或 VPN，不占用 iOS VPN 槽位。所有流量在手机与电脑之间进行端到端加密（AES-256-GCM），中继服务器仅转发密文。"))
                    }
                } else {
                    Section {
                    HStack(spacing: 8) {
                        TextField(L10n.t("https://... 或 http://192.168.1.10:3091"), text: $addressText)
                            .accessibilityIdentifier("manual-add-address")
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .textContentType(.URL)
                        Button {
                            if let pasted = UIPasteboard.general.string {
                                addressText = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                            }
                        } label: {
                            Image(systemName: "doc.on.clipboard")
                                .foregroundStyle(PocketTheme.brand)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.t("粘贴"))
                    }

                    HStack(spacing: 8) {
                        Group {
                            if showingPin {
                                TextField(L10n.t("访问密码（配对链接可留空）"), text: $pinText)
                                    .accessibilityIdentifier("manual-add-pin")
                            } else {
                                SecureField(L10n.t("访问密码（配对链接可留空）"), text: $pinText)
                                    .accessibilityIdentifier("manual-add-pin")
                            }
                        }
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                        Button {
                            if let pasted = UIPasteboard.general.string {
                                pinText = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                            }
                        } label: {
                            Image(systemName: "doc.on.clipboard")
                                .foregroundStyle(PocketTheme.brand)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.t("粘贴"))

                        Button { showingPin.toggle() } label: {
                            Image(systemName: showingPin ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showingPin ? L10n.t("隐藏") : L10n.t("显示"))
                    }
                } footer: {
                    Text(L10n.t("支持输入电脑地址与访问密码，或直接粘贴带 ?pair= 的配对链接；失败时保持原连接不变。"))
                }
                }

                if let errorMessage {
                    Section {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(.red)
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                }

                Section {
                    Button {
                        submit()
                    } label: {
                        HStack(spacing: 8) {
                            Spacer()
                            if isSubmitting {
                                ProgressView()
                            }
                            Text(isSubmitting ? L10n.t("正在连接") : L10n.t("连接"))
                                .fontWeight(.semibold)
                            Spacer()
                        }
                    }
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("manual-add-submit")
                }
            }
            .navigationTitle(L10n.t("手动添加"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.t("取消")) { dismiss() }
                        .disabled(isSubmitting)
                        .accessibilityIdentifier("manual-add-cancel")
                }
            }
        }
    }

    private func submit() {
        errorMessage = nil
        isSubmitting = true
        Task {
            if mode == .relay {
                let config = DSHRelayConfig(
                    relayURL: relayURLText,
                    roomId: relayRoomId.trimmingCharacters(in: .whitespacesAndNewlines),
                    token: relayToken.trimmingCharacters(in: .whitespacesAndNewlines),
                    keyBase64: relayKey.trimmingCharacters(in: .whitespacesAndNewlines)
                )
                guard let uri = DSHRelayPairingURI.build(
                    config: config,
                    pairToken: relayPairToken.isEmpty ? nil : relayPairToken
                ) else {
                    isSubmitting = false
                    errorMessage = L10n.t("中继配置格式无效，请检查服务器地址、Room ID、Token 与 Key。")
                    return
                }
                let ok = await model.switchConnection(scannedValue: uri)
                isSubmitting = false
                if ok {
                    onConnected()
                } else if model.connection.activeProPaywall != nil {
                    dismiss()
                } else {
                    errorMessage = model.connection.errorMessage ?? L10n.t("中继连接失败，请确认电脑端已开启 Pocket 中继模式。")
                    model.connection.errorMessage = nil
                }
                return
            }
            let result = await model.switchConnection(manualAddress: addressText, pin: pinText)
            isSubmitting = false
            if result.ok {
                onConnected()
            } else if model.connection.activeProPaywall != nil {
                dismiss()
            } else {
                errorMessage = result.error ?? L10n.t("连接失败，请检查地址与访问密码。")
            }
        }
    }
}
