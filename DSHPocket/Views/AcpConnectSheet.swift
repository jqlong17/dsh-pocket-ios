// AcpConnectSheet

import SwiftUI
import DSHKit

private enum AcpConnectMode: String, CaseIterable, Identifiable {
    case relay, lan, tailscale, cloudflare, easytier
    var id: String { rawValue }
    var label: String {
        switch self {
        case .relay: return L10n.t("中继")
        case .lan: return L10n.t("局域网")
        case .tailscale: return "Tailscale"
        case .cloudflare: return "Cloudflare"
        case .easytier: return "EasyTier"
        }
    }
}

private enum AcpCloudflareVariant: String, CaseIterable, Identifiable {
    case quick, named
    var id: String { rawValue }
    var label: String { self == .quick ? L10n.t("临时地址") : L10n.t("固定域名") }
}

/// 独立的「连接 Antigravity（ACP）」弹窗：
/// 与 ConnectView / ConnectScanCard 保持同一卡片视觉语言：
/// 顶部命令卡（4 种连接方式切换 + 一键复制）→ 主按钮扫码 → 底部可折叠手动输入。
struct AcpConnectSheet: View {
    @Bindable var model: ConnectionModel
    var onScan: () -> Void
    var onConnected: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var acpMode: AcpConnectMode = .lan
    @State private var cloudflareVariant: AcpCloudflareVariant = .quick
    @State private var copiedCommand = false
    @State private var showManualInput = false
    @State private var addressText = ""
    @State private var pinText = ""
    @State private var showingPin = false
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    private var brand: Color { PocketTheme.brand }
    private var card: Color { Color(uiColor: .secondarySystemGroupedBackground) }
    private var pageBackground: Color { Color(uiColor: .systemGroupedBackground) }

    private var currentCommand: String {
        switch acpMode {
        case .relay: return "npx dsh-pocket-ios@latest acp --relay --daemon"
        case .lan: return "npx dsh-pocket-ios@latest acp --daemon"
        case .tailscale: return "npx dsh-pocket-ios@latest acp --tailscale --daemon"
        case .cloudflare:
            return cloudflareVariant == .quick
                ? "npx dsh-pocket-ios@latest acp --cloudflare --daemon"
                : "npx dsh-pocket-ios@latest acp --cloudflare-token <TOKEN> --url https://\(L10n.t("<域名>")) --daemon"
        case .easytier: return "npx dsh-pocket-ios@latest acp --url http://\(L10n.t("<虚拟IP>")):3098 --daemon"
        }
    }

    private var currentHint: String {
        switch acpMode {
        case .relay: return L10n.t("端到端加密（AES-256-GCM），免 VPN 跨网直连；后台默认常开保底，已有服务可运行 acp qr --relay 出码。")
        case .lan: return L10n.t("同一 Wi-Fi 直连，最快，无需额外安装任何组件。")
        case .tailscale: return L10n.t("电脑与手机登录同一 Tailscale 账号，外出自动通过 HTTPS 直连（推荐）。")
        case .cloudflare:
            return cloudflareVariant == .quick
                ? L10n.t("手机免装软件，首次会自动下载 cloudflared；每次重启地址会变化。")
                : L10n.t("在 Cloudflare Zero Trust 隧道将域名指向 http://127.0.0.1:3098，再替换 <TOKEN> 与 <域名>，重启地址不变。")
        case .easytier: return L10n.t("先让电脑与手机接入同一 EasyTier 网络，再把 <虚拟IP> 替换为电脑的 EasyTier 地址（默认端口 3098）。")
        }
    }

    private var canSubmit: Bool {
        !addressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSubmitting
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    commandCard
                    scanPrimaryButton
                    manualDisclosureCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 28)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(pageBackground.ignoresSafeArea())
            .navigationTitle(L10n.t("连接 ACP Agent"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.t("取消")) { dismiss() }
                        .disabled(isSubmitting)
                        .accessibilityIdentifier("acp-connect-cancel")
                }
            }
        }
    }

    private var commandCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "terminal")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(brand)
                Text(L10n.t("在电脑终端运行"))
                    .font(.headline)
                Spacer()
                Text(L10n.t("后台自启 · 3098"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(.tertiarySystemFill), in: Capsule())
            }

            Picker(L10n.t("连接方式"), selection: $acpMode) {
                ForEach(AcpConnectMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: acpMode) { _, _ in copiedCommand = false }
            .accessibilityIdentifier("acp-connect-mode-picker")

            if acpMode == .cloudflare {
                Picker(L10n.t("隧道类型"), selection: $cloudflareVariant) {
                    ForEach(AcpCloudflareVariant.allCases) { variant in
                        Text(variant.label).tag(variant)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: cloudflareVariant) { _, _ in copiedCommand = false }
                .accessibilityIdentifier("acp-connect-cf-variant-picker")
            }

            Text(currentHint)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .center, spacing: 10) {
                Text(currentCommand)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    UIPasteboard.general.string = currentCommand
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    copiedCommand = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedCommand = false
                    }
                } label: {
                    Image(systemName: copiedCommand ? "checkmark" : "doc.on.doc")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(copiedCommand ? .green : brand)
                        .frame(width: 34, height: 34)
                        .background((copiedCommand ? Color.green : brand).opacity(0.1),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copiedCommand ? L10n.t("已复制") : L10n.t("复制命令"))
                .accessibilityIdentifier("acp-connect-copy-cmd")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            Divider().opacity(0.5)

            Text(L10n.t("支持 Claude Code、Codex、Gemini CLI、Antigravity 等标准 ACP Agent。可用 --cmd 指定引擎，运行后后台常驻自启，扫码后可直接关闭终端。"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var scanPrimaryButton: some View {
        Button {
            onScan()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "qrcode.viewfinder")
                Text(L10n.t("扫描终端二维码"))
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .foregroundStyle(.white)
            .background(brand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("acp-connect-scan")
    }

    private var manualDisclosureCard: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showManualInput.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "keyboard")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(L10n.t("或手动输入地址与访问密码"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showManualInput ? 90 : 0))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("acp-connect-manual-toggle")

            if showManualInput {
                Divider().padding(.leading, 14)

                HStack(spacing: 8) {
                    TextField(L10n.t("https://... 或 http://192.168.1.10:3098"), text: $addressText)
                        .accessibilityIdentifier("acp-connect-address")
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.URL)
                        .font(.subheadline)
                    Button {
                        if let pasted = UIPasteboard.general.string {
                            addressText = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(brand)
                            .frame(width: 32, height: 32)
                            .background(brand.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("粘贴"))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Divider().padding(.leading, 14)

                HStack(spacing: 8) {
                    Group {
                        if showingPin {
                            TextField(L10n.t("访问密码（配对链接可留空）"), text: $pinText)
                                .accessibilityIdentifier("acp-connect-pin")
                        } else {
                            SecureField(L10n.t("访问密码（配对链接可留空）"), text: $pinText)
                                .accessibilityIdentifier("acp-connect-pin")
                        }
                    }
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.subheadline)

                    Button {
                        if let pasted = UIPasteboard.general.string {
                            pinText = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(brand)
                            .frame(width: 32, height: 32)
                            .background(brand.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("粘贴"))

                    Button { showingPin.toggle() } label: {
                        Image(systemName: showingPin ? "eye.slash" : "eye")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showingPin ? L10n.t("隐藏") : L10n.t("显示"))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                if let errorMessage {
                    Divider().padding(.leading, 14)
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(.red)
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }

                Divider().padding(.leading, 14)

                Button {
                    submit()
                } label: {
                    HStack(spacing: 8) {
                        Spacer()
                        if isSubmitting { ProgressView() }
                        Text(isSubmitting ? L10n.t("正在连接") : L10n.t("连接"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(canSubmit ? brand : .secondary)
                        Spacer()
                    }
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
                .accessibilityIdentifier("acp-connect-submit")
            }
        }
        .background(card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func submit() {
        errorMessage = nil
        isSubmitting = true
        Task {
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
