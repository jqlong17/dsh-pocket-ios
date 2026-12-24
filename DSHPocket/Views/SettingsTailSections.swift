// SettingsTailSections
//
// 设置根页第三组：使用说明 / 数据与隐私 / 关于 / 开发者与诊断，
// 以及 DSH Pocket Pro 一次性买断权益与升级页。

import StoreKit
import SwiftUI

struct SettingsTailSections: View {
    @Bindable var model: ConnectionModel
    @Binding var showingPrivacy: Bool
    /// 版本号由调用方传入，避免多处重复读取 Bundle。
    let versionText: String
    @Environment(\.openURL) private var openURL

    var body: some View {
        SettingsPlainSectionHeader(title: L10n.t("其他"))

        SettingsActionRow(
            title: L10n.t("使用说明"),
            icon: "book.fill",
            iconColor: .blue
        ) {
            openURL(ConnectHeaderCard.usageDocURL)
        }
        .settingsRowSeparatorInset()
        .settingsPlainRowInsets()
        .accessibilityIdentifier("settings-usage-doc-row")

        NavigationLink {
            PrivacySettingsView(model: model, showingPrivacy: $showingPrivacy)
        } label: {
            SettingsNavRow(
                title: L10n.t("数据与隐私"),
                icon: "hand.raised.fill",
                iconColor: .green,
                value: PrivacyConsent.hasAccepted ? L10n.t("已同意") : L10n.t("未同意")
            )
        }
        .settingsRowSeparatorInset()
        .settingsPlainRowInsets()

        NavigationLink {
            AboutSettingsView(model: model, versionText: versionText)
        } label: {
            SettingsNavRow(
                title: L10n.t("关于"),
                icon: "info.circle.fill",
                iconColor: Color(uiColor: .systemGray),
                value: versionText
            )
        }
        .settingsRowSeparatorInset()
        .settingsPlainRowInsets()

        NavigationLink {
            DebugSettingsView(model: model)
        } label: {
            SettingsNavRow(
                title: L10n.t("开发者与诊断"),
                icon: "wrench.and.screwdriver.fill",
                iconColor: Color(uiColor: .systemGray2)
            )
        }
        .settingsRowSeparatorInset()
        .settingsPlainRowInsets()
        .listRowSeparator(.hidden, edges: .bottom)
    }
}

// MARK: - DSH Pocket Pro 一次性买断权益（多主机管理 + ACP 多 Agent 桥接）

@MainActor
@Observable
final class ProEntitlementStore {
    static let shared = ProEntitlementStore()
    static let proProductId = "com.ruska.dsh_pocket.pro"
    private static let cachedProKey = "dsh-pocket.pro.unlocked"
    private static let debugOverrideKey = "dsh-pocket.pro.debug-override"

    private(set) var storeKitUnlocked: Bool = UserDefaults.standard.bool(forKey: ProEntitlementStore.cachedProKey)
    var proProduct: Product?
    var isLoadingProduct = false
    var isPurchasing = false
    var isRestoring = false
    var statusMessage: String?
    var errorMessage: String?
    @ObservationIgnored private var updatesTask: Task<Void, Never>?

#if DEBUG
    var debugForcePro: Bool = UserDefaults.standard.bool(forKey: ProEntitlementStore.debugOverrideKey) {
        didSet { UserDefaults.standard.set(debugForcePro, forKey: Self.debugOverrideKey) }
    }
    var isPro: Bool { storeKitUnlocked || debugForcePro }
#else
    var isPro: Bool { storeKitUnlocked }
#endif

    private init() {
        updatesTask = Task { [weak self] in
            for await verification in Transaction.updates {
                guard let self else { break }
                if case .verified(let tx) = verification, tx.productID == Self.proProductId {
                    await tx.finish()
                    await self.refreshEntitlements()
                }
            }
        }
    }

    func resetMessages() {
        statusMessage = nil
        errorMessage = nil
    }

    func loadProduct(force: Bool = false) async {
        guard (force || proProduct == nil), !isLoadingProduct else { return }
        isLoadingProduct = true
        defer { isLoadingProduct = false }
        if let fetched = try? await Product.products(for: [Self.proProductId]).first {
            proProduct = fetched
        }
    }

    func refreshEntitlements() async {
        var unlocked = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let tx) = result,
               tx.productID == Self.proProductId,
               tx.revocationDate == nil {
                unlocked = true
                break
            }
        }
        storeKitUnlocked = unlocked
        UserDefaults.standard.set(unlocked, forKey: Self.cachedProKey)
    }

    @discardableResult
    func purchase() async -> Bool {
        guard !isPurchasing, !isRestoring else { return false }
        errorMessage = nil
        statusMessage = nil
        if proProduct == nil { await loadProduct(force: true) }
        guard let product = proProduct else {
            errorMessage = L10n.t("Pro 商品正在 App Store 同步中，请稍后再试。")
            return false
        }
        isPurchasing = true
        defer { isPurchasing = false }
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                switch verification {
                case .verified(let tx):
                    await tx.finish()
                    storeKitUnlocked = true
                    UserDefaults.standard.set(true, forKey: Self.cachedProKey)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    return true
                case .unverified:
                    errorMessage = L10n.t("购买验证未通过，未扣款或请稍后检查账单。")
                    return false
                }
            case .pending:
                statusMessage = L10n.t("订单等待系统确认，完成后会自动解锁 Pro。")
                return false
            case .userCancelled:
                return false
            @unknown default:
                return false
            }
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func restorePurchases() async -> Bool {
        guard !isRestoring, !isPurchasing else { return false }
        errorMessage = nil
        statusMessage = nil
        isRestoring = true
        defer { isRestoring = false }
        do {
            try await AppStore.sync()
            await refreshEntitlements()
            if storeKitUnlocked {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                statusMessage = L10n.t("已恢复 DSH Pocket Pro 权益。")
                return true
            }
            statusMessage = L10n.t("未查到过往的 Pro 购买记录。")
            return false
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}

struct ProPaywallSheet: View {
    let reason: ProGateReason
    @Bindable var model: ConnectionModel
    @Environment(\.dismiss) private var dismiss
    @State private var pro = ProEntitlementStore.shared

    private var headline: String {
        switch reason {
        case .multiHost: return L10n.t("解锁多主机与多 Agent")
        case .acpBridge: return L10n.t("解锁通用 ACP 多 Agent 遥控")
        case .upgrade: return L10n.t("升级到 DSH Pocket Pro")
        }
    }

    private var leadCopy: String {
        switch reason {
        case .multiHost:
            return L10n.t("免费版永久支持 1 台电脑；管理第 2 台及以上 Mac / 家庭服务器并秒切需要 Pro。")
        case .acpBridge:
            return L10n.t("通过标准 ACP 协议在手机上遥控 Claude Code、Codex、Gemini CLI、Antigravity 等本地编程 Agent 需要 Pro。")
        case .upgrade:
            return L10n.t("一台手机，随时随地遥控电脑上的主流 AI 编程 Agent，一次买断永久使用。")
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("DSH POCKET PRO")
                                .font(.caption.weight(.semibold))
                                .tracking(0.8)
                                .foregroundStyle(PocketTheme.brandText)
                            Text(headline)
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(leadCopy)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.top, 8)

                        VStack(spacing: 0) {
                            Divider()
                            featureRow(icon: "terminal",
                                       title: L10n.t("遥控主流 ACP 编程 Agent"),
                                       subtitle: L10n.t("一台手机，随时随地遥控电脑上的 Claude Code / Codex / Gemini CLI / Antigravity / DSH"))
                            Divider().padding(.leading, 36)
                            featureRow(icon: "desktopcomputer",
                                       title: L10n.t("多台电脑与服务器秒切"),
                                       subtitle: L10n.t("家里 Mac、公司电脑与云服务器随时一键切换，会话与工作区各自隔离"))
                            Divider().padding(.leading, 36)
                            featureRow(icon: "square.grid.2x2",
                                       title: L10n.t("多引擎与多环境完全隔离"),
                                       subtitle: L10n.t("同时接入 DSH 与多个 ACP 编程 Agent，各主机的会话、目录与连接通道互不干扰"))
                            Divider().padding(.leading, 36)
                            featureRow(icon: "checkmark.circle",
                                       title: L10n.t("一次买断，无订阅月费"),
                                       subtitle: L10n.t("一次付费永久有效，支持同 Apple ID 跨 iPhone / iPad 随时恢复购买"))
                            Divider()
                        }

                        if let status = pro.statusMessage {
                            Text(status)
                                .font(.footnote)
                                .foregroundStyle(PocketTheme.brandText)
                        }
                        if let error = pro.errorMessage {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 24)
                }

                VStack(spacing: 10) {
                    Divider().opacity(0.6)
                    Button {
                        Task {
                            if await pro.purchase() {
                                completeUnlockAndDismiss()
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if pro.isPurchasing || pro.isLoadingProduct {
                                ProgressView().tint(.white)
                            }
                            Text(purchaseButtonTitle)
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(PocketTheme.brand)
                    .disabled(pro.isPurchasing || pro.isRestoring || pro.isLoadingProduct)
                    .accessibilityIdentifier("pro-paywall-purchase-button")
                    .padding(.top, 6)

                    Button {
                        Task {
                            if await pro.restorePurchases() {
                                completeUnlockAndDismiss()
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if pro.isRestoring { ProgressView().controlSize(.mini) }
                            Text(L10n.t("恢复购买"))
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        .frame(height: 28)
                    }
                    .buttonStyle(.plain)
                    .disabled(pro.isPurchasing || pro.isRestoring)
                    .accessibilityIdentifier("pro-paywall-restore-button")

                    Text(L10n.t("单台 DSH 电脑的核心连接与聊天功能永久免费。购买通过 Apple App Store 一次性结算，无自动续费。"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 14)
                .background(Color(uiColor: .systemBackground))
            }
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("关闭")) {
                        model.connection.pendingProAction = nil
                        model.connection.activeProPaywall = nil
                        dismiss()
                    }
                }
            }
            .onAppear {
                pro.resetMessages()
            }
            .onDisappear {
                pro.resetMessages()
            }
            .onChange(of: pro.isPro) { _, unlocked in
                if unlocked { completeUnlockAndDismiss() }
            }
            .task {
                await pro.loadProduct()
                await pro.refreshEntitlements()
                if pro.isPro { completeUnlockAndDismiss() }
            }
        }
    }

    private var purchaseButtonTitle: String {
        if pro.isLoadingProduct && pro.proProduct == nil {
            return L10n.t("正在加载价格…")
        }
        if let price = pro.proProduct?.displayPrice {
            return L10n.tf("解锁 Pro · %@（一次买断）", price)
        }
        return L10n.t("解锁 Pro（一次买断）")
    }

    private func completeUnlockAndDismiss() {
        let action = model.connection.pendingProAction
        model.connection.pendingProAction = nil
        model.connection.activeProPaywall = nil
        dismiss()
        action?()
    }

    private func featureRow(icon: String, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(PocketTheme.brandText)
                .frame(width: 22, alignment: .center)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 14)
    }
}
