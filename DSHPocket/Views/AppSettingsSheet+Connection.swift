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
        let isCurrent = host.id == model.connectedHost?.id
        SettingsHostRow(
            name: hostDisplayName(host),
            subtitle: hostSubtitle(host, isCurrent: isCurrent),
            isCurrent: isCurrent,
            isConnected: model.connection.isConnected,
            isSwitching: switchingTo == host.id,
            statusDotColor: isCurrent ? connectionStatusColor : nil,
            onSelect: {
                if isCurrent {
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
        let hasSibling = model.hosts.contains {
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
        let kind = host.preferredEndpoint?.kind.label ?? L10n.t("未连接")
        if host.endpoints.count > 1 {
            return "\(kind) · \(L10n.tf("%d 条地址", host.endpoints.count))"
        }
        return kind
    }

    /// 点主机即切换；失败明示，不静默回退。
    func switchTo(_ host: DSHHost) {
        guard host.id != model.currentHostId, switchingTo == nil else { return }
        switchingTo = host.id
        Task {
            let ok = await model.switchHost(to: host.id)
            switchingTo = nil
            if !ok {
                switchError = L10n.t("连不上 ") + host.name
                    + L10n.t("，已保持原连接不变。检查那台机器的 DSH 是否在运行。")
            }
        }
    }
}

/// 设置页「手动添加」弹窗：支持「地址 + 访问密码」或直接粘贴带 `?pair=` 的配对链接，失败保持原连接不变。
struct ManualAddHostSheet: View {
    @Bindable var model: ConnectionModel
    var onConnected: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var addressText = ""
    @State private var pinText = ""
    @State private var showingPin = false
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var copiedAcpCommand = false

    private static let acpCommand = "npx dsh-pocket-ios acp"

    private var canSubmit: Bool {
        !addressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSubmitting
    }

    var body: some View {
        NavigationStack {
            Form {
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

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.t("在电脑终端运行下方命令，会自动打印二维码与 8 位访问密码；可直接扫码或填到上方连接。"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Text(Self.acpCommand)
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button {
                                UIPasteboard.general.string = Self.acpCommand
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                                copiedAcpCommand = true
                                Task {
                                    try? await Task.sleep(for: .seconds(1.5))
                                    copiedAcpCommand = false
                                }
                            } label: {
                                Label(
                                    copiedAcpCommand ? L10n.t("已复制") : L10n.t("复制"),
                                    systemImage: copiedAcpCommand ? "checkmark" : "doc.on.doc"
                                )
                                .font(.caption.weight(.medium))
                                .foregroundStyle(copiedAcpCommand ? .green : PocketTheme.brand)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityIdentifier("manual-add-copy-acp-cmd")
                        }
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text(L10n.t("连接 Antigravity（及其他 ACP 助手）"))
                } footer: {
                    Text(L10n.t("外出使用可运行 npx dsh-pocket-ios acp --tailscale 自动通过 Tailscale HTTPS 暴露。"))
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
            let result = await model.switchConnection(manualAddress: addressText, pin: pinText)
            isSubmitting = false
            if result.ok {
                onConnected()
            } else {
                errorMessage = result.error ?? L10n.t("连接失败，请检查地址与访问密码。")
            }
        }
    }
}
