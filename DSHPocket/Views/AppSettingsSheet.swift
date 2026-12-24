// AppSettingsSheet

import SwiftUI
import Security
import DSHKit
import VisionKit
import AVFoundation
import Observation
import PhotosUI
import UIKit
import Photos
import os
import AudioToolbox
import ImageIO
import UserNotifications


struct AppSettingsSheet: View {
    @Bindable var model: ConnectionModel
    /// tab 模式下不需要「完成」（没有 sheet 可关）；默认 true 保持原行为。
    var showsDoneButton: Bool = true
    @AppStorage("dsh-pocket.session-list-mode") var sessionListModeRaw = SessionListMode.grouped.rawValue
    /// 复制诊断后的短暂反馈：按钮图标从听诊器变成对勾。
    /// 放在设置里而不是会话页，是因为连不上时根本没有会话可进——
    /// 而「连不上」恰恰是最需要诊断的时候（2026-11-15 用户反馈）。
    // 这三个状态被 AppSettingsSheet+Sections 读写，**不能是 private**（跨文件不可见）。
    @AppStorage(TextSizePreference.storageKey) var textSizeRaw = TextSizePreference.small.rawValue
    @AppStorage(AppearancePreference.storageKey) var appearanceRaw = AppearancePreference.system.rawValue
    @State private var diagnosticsCopied = false
    @State var showingDisconnectConfirm = false
    @State private var showingPrivacy = false
    @Environment(\.dismiss) private var dismiss
    @State private var languageRevision = 0
    /// 排序面板的上下文。用 item 而不是「bool + 数据」两个状态：
    /// 后者弹窗时读到的数据可能还是上一轮的空数组（SwiftUI 同一更新周期批量处理，
    /// 附件图黑屏那次也是这个原因）。
    @State private var reorderContext: ReorderContext?
    /// 连接健康探测：哪条地址现在能用、多快。
    @State private var probeRunner = EndpointProbeRunner()
    /// 正在重命名的主机（nil 表示没有弹窗）。
    @State var renamingHostId: String?
    @State var renameHostText = ""
    /// 点 ⓘ 查看详情的主机 id（推进 HostDetailSettingsView）。
    @State var inspectedHostId: String?
    /// 切换失败的说明。失败时**不关闭设置、不动当前连接**，只把原因摆出来。
    @State var switchError: String?
    /// 删除整台主机前必须确认：它会连带删掉这台机器的**所有地址**（2026-11-25 用户反馈：
    /// 以为删的是一条连接，结果整台没了）。
    @State var pendingHostDelete: DSHHost?
    /// 删除单条地址前也要确认（不确认的话，手滑就丢一条可用连接）。
    @State var pendingEndpointDelete: SavedEndpoint?
    /// 扫码切换用。
    @State var showingScanner = false
    /// 扫码返回后正在握手连接中。
    @State private var isScanConnecting = false
    /// 手动添加 DSH 机器或连接方式用。
    @State var showingManualConnect = false
    /// 独立的 Antigravity（ACP）连接页。
    @State var showingAcpConnect = false
    /// 插件面板（从会话列表顶栏移至设置页偏好分组）。
    @State var showingPlugins = false
    /// 记忆总开关（host 端状态，进设置时读一次）。
    @State var memoryEnabled = false
    /// 记忆 tab 是否显示：纯本地展示开关，和 host 的「是否开启」独立。
    @AppStorage("dsh-pocket.show-memory-tab") var showMemoryTab = false
    @State var memoryToggleError: String?

    struct ReorderContext: Identifiable {
        let id = UUID()
        let workspaces: [PocketWorkspace]
        let failure: String?
    }
    private var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(version) (\(build))"
    }
    var body: some View {
        Group {
            if showsDoneButton {
                NavigationStack {
                    settingsContent
                }
            } else {
                settingsContent
            }
        }
        .id(languageRevision)
        .onReceive(NotificationCenter.default.publisher(for: .appLanguageChanged)) { _ in
            languageRevision &+= 1
        }
    }

    private var settingsContent: some View {
        VStack(spacing: 0) {
            if isScanConnecting {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(PocketTheme.brand)
                    Text(DSHRelayURL.isRelayAddress(model.connection.serverAddress)
                         ? L10n.t("正在通过 Pocket 中继建立加密连接…")
                         : L10n.t("正在连接电脑…"))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(PocketTheme.brand.opacity(0.10))
                .accessibilityIdentifier("settings-scan-connecting-banner")
            }
            List {
                // ===== 与会话 Tab 统一的纯平分组列表 + 二级详情结构（2026-12-06）=====
                // 组 1：电脑与连接（主机列表置顶一键切换 + 扫码添加 + 当前连接详情入口）
                // 组 2：偏好（外观与阅读 / 提醒与发送 / 调整工作区顺序 / 语言 / [实验]记忆）
                // 组 3：其他（数据与隐私 / 关于 / 开发者与诊断）
                connectionSection
                preferencesSection
                SettingsTailSections(model: model,
                                     showingPrivacy: $showingPrivacy,
                                     versionText: versionText)
            }
            .listStyle(.plain)
            .contentMargins(.bottom, PocketTabChromeMetrics.listBottomPadding, for: .scrollContent)
            .clipped()
            .accessibilityIdentifier("settings-root-list")

            // Tab 模式下让 List 严格终止在底栏上方，并在分割线与悬浮玻璃 TabBar 之间留出 12pt 呼吸缓冲，
            // 彻底消除擦边局促与内容渗入。
            if !showsDoneButton {
                VStack(spacing: 0) {
                    Divider()
                        .opacity(0.55)
                    Color.clear
                        .frame(height: PocketTabChromeMetrics.tabBarTopCushion)
                }
                .frame(maxWidth: .infinity)
                .background(.bar, ignoresSafeAreaEdges: .bottom)
            }
        }
        .sheet(isPresented: $showingPrivacy) {
            PrivacyConsentSheet(onAccept: { PrivacyConsent.hasAccepted = true },
                                onDecline: { PrivacyConsent.hasAccepted = false })
        }
        .sheet(isPresented: $showingManualConnect) {
            ManualAddHostSheet(model: model) {
                showingManualConnect = false
                if showsDoneButton { dismiss() }
            }
        }
        .sheet(isPresented: $showingAcpConnect) {
            AcpConnectSheet(
                model: model,
                onScan: {
                    showingAcpConnect = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        showingScanner = true
                    }
                }
            ) {
                showingAcpConnect = false
                if showsDoneButton { dismiss() }
            }
        }
        .sheet(isPresented: $showingPlugins) {
            if let baseURL = try? ConnectionModel.serverURL(from: model.connection.serverAddress) {
                PluginPanelSheet(baseURL: baseURL)
            }
        }
        .onAppear {
            // 探测已由 RootView 按前后台常驻，这里只补一次立即探测，
            // 让用户打开设置页就能看到最新结果，而不是等下一个周期。
            Task {
                await model.hostStore.probeRunner.probeRound(addresses: model.hostStore.savedEndpoints.map(\.address))
                syncProbeSnapshot()
            }
            Task {
                await model.loadAgentPresets()
            }
        }
        .navigationTitle(L10n.t("设置"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(L10n.t("设置"))
                    .font(.system(size: PocketTabChromeMetrics.navTitleSize, weight: .semibold, design: .default))
                    .tracking(PocketTabChromeMetrics.navTitleTracking)
                    .accessibilityAddTraits(.isHeader)
            }
            if showsDoneButton {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("完成")) { dismiss() }
                }
            }
        }
        .sheet(item: $reorderContext) { context in
            WorkspaceReorderSheet(
                workspaces: context.workspaces,
                isDemo: model.demo.isDemoMode,
                failureReason: context.failure,
                onRetry: { openReorder() },
                onMove: { fromId, beforeId in
                    Task { await model.moveWorkspace(fromId, before: beforeId) }
                },
                onClose: { reorderContext = nil }
            )
        }
        .alert(L10n.t("切换失败"), isPresented: Binding(
            get: { switchError != nil },
            set: { if !$0 { switchError = nil } }
        )) {
            Button(L10n.t("好"), role: .cancel) { switchError = nil }
        } message: {
            Text(switchError ?? "")
        }
        .alert(L10n.t("删除这台主机？"), isPresented: Binding(
            get: { pendingHostDelete != nil },
            set: { if !$0 { pendingHostDelete = nil } }
        ), presenting: pendingHostDelete) { host in
            Button(L10n.t("删除"), role: .destructive) {
                model.removeHost(id: host.id)
                pendingHostDelete = nil
            }
            Button(L10n.t("取消"), role: .cancel) { pendingHostDelete = nil }
        } message: { host in
            Text(L10n.tf("%@ 下的 %d 条地址会一起删除。只想删一条，请在地址行上单独删除。", host.name, host.endpoints.count))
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
        .alert(L10n.t("重命名主机"), isPresented: Binding(
            get: { renamingHostId != nil },
            set: { if !$0 { renamingHostId = nil } }
        )) {
            TextField(L10n.t("例如「Mac」「阿里云」"), text: $renameHostText)
            Button(L10n.t("保存")) {
                if let id = renamingHostId {
                    model.renameHost(id: id, name: renameHostText)
                }
                renamingHostId = nil
            }
            Button(L10n.t("取消"), role: .cancel) { renamingHostId = nil }
        }
        .task {
            await model.hostStore.backfillMachineNames(
                currentAddress: model.connection.serverAddress,
                recordDiagnostic: { model.recordDiagnostic($0) }
            )
        }
        .navigationDestination(item: $inspectedHostId) { hostId in
            HostDetailSettingsView(
                model: model,
                hostId: hostId,
                connectionKindLabel: connectionKindLabel,
                connectionStatusColor: connectionStatusColor,
                stability: stability,
                onSwitchToHost: { host in switchTo(host) },
                onDisconnected: { dismissAfterDisconnect() }
            )
        }
        .navigationDestination(isPresented: $showingScanner) {
            QRScannerView { value in
                model.recordDiagnostic("settings: 扫码器回调 len=\(value.count) host=\(URL(string: value)?.host ?? "-")")
                showingScanner = false
                isScanConnecting = true
                Task {
                    defer { isScanConnecting = false }
                    let ok = await model.switchConnection(scannedValue: value)
                    if ok {
                        dismiss()
                    } else if model.connection.activeProPaywall == nil {
                        switchError = model.connection.errorMessage
                            ?? L10n.t("扫码切换失败，已保持原连接不变。确认那台机器的 DSH 在运行、二维码没过期。")
                        model.connection.errorMessage = nil
                    }
                }
            }
            .navigationTitle(L10n.t("扫描二维码"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("取消")) { showingScanner = false }
                }
            }
        }
    }

    func dismissAfterDisconnect() {
        if showsDoneButton {
            dismiss()
        }
    }

    /// 设置页里的「一条已保存连接」。
    ///
    /// 这里刻意不用 Button 包整行：Form 底层是 List，行会先吃掉一次点击
    /// （新建会话的工作区列表踩过同一个坑）。用 onTapGesture，铅笔单独一层。

}

extension AppSettingsSheet {
    /// 打开排序面板。
    ///
    /// **优先用已有缓存**（新建会话/连接后预加载时拉到的），不重新拉：
    /// 这条 WebSocket 请求在设置页的上下文里不稳定，而缓存里的数据是可靠的。
    /// 只有缓存为空时才尝试加载，失败就给提示和重试按钮。
    func openReorder() {
        Task {
            if model.workspaces.isEmpty {
                _ = await model.loadWorkspaces()
            }
            let ordered = WorkspaceParsing.orderedForPicker(model.workspaces, defaultId: nil)
            await MainActor.run {
                reorderContext = ReorderContext(workspaces: ordered,
                                                failure: model.lastWorkspaceLoadError)
            }
        }
    }
}

extension AppSettingsSheet {
    /// 把连接地址翻译成人能一眼认出的方式。
    ///
    /// 判据来自 `DSHEndpointPolicy.kind(of:)` 的同一套 host 规则，但这里要更细：
    /// 用户看到「公网」不知道是 Tailscale 还是 Cloudflare，而这两者的排查方向完全不同。
    var connectionKindLabel: String {
        if DSHRelayURL.isRelayAddress(model.connection.serverAddress) {
            return L10n.t("Pocket 中继 (E2EE)")
        }
        guard let url = URL(string: model.connection.serverAddress),
              let host = url.host?.lowercased() else {
            return L10n.t("未知")
        }
        if host.hasSuffix(".ts.net") { return "Tailscale" }
        if host.hasSuffix(".trycloudflare.com") { return "Cloudflare" }
        if host == "localhost" || host.hasSuffix(".local") { return L10n.t("局域网") }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            let a = parts[0], b = parts[1]
            if a == 127 || a == 10 || (a == 192 && b == 168) || (a == 172 && (16...31).contains(b)) {
                return L10n.t("局域网")
            }
            return L10n.t("公网直连")
        }
        if url.scheme == "https" { return L10n.t("公网") }
        return L10n.t("自定义")
    }

    /// 状态圆点：绿=HTTP 已连，橙=过渡中，红=断开，灰=未连。
    ///
    /// 优先看 `isConnected`：点「切换」后 HTTP 立刻通，但实时流要等进入会话才起，
    /// 只盯 liveConnection 会让已连上的连接显示成灰点。
    var connectionStatusColor: Color {
        if model.connection.isConnected { return .green }
        switch model.liveConnection {
        case .connected: return .green
        case .connecting, .reconnecting: return .orange
        case .disconnected: return .red
        case .idle: return .secondary
        case .demo: return .blue
        }
    }

    /// 当前地址的稳定性：用探测历史，**按地址分开统计**。
    ///
    /// 样本不足时不写「采集中」这种没信息量的词，而是给出进度（2/3）——
    /// 用户能看出「快好了」，而不是「是不是卡住了」。
    var stability: (label: String, color: Color) {
        let address = model.connection.serverAddress
        let s = model.hostStore.probeRunner.stability.stability(for: address)
        switch s.grade {
        case .unknown:
            let need = 3
            if s.samples == 0 { return (L10n.t("等待首次探测"), Color.secondary) }
            return (L10n.tf("采样中 %d/%d", s.samples, need), Color.secondary)
        case .stable: return (L10n.t("稳定"), Color.green)
        case .occasional: return (L10n.t("偶尔抖动"), Color.yellow)
        case .unstable: return (L10n.t("较不稳定"), Color.orange)
        case .poor: return (L10n.t("频繁断连"), Color.red)
        }
    }

    /// 把探测器的结果同步到 model（供 UI 刷新）。
    func syncProbeSnapshot() {
        model.hostStore.syncProbeMirror()
    }

    /// 切换列表右侧的健康标记：可达显示 RTT，不可达明确写出原因。
    @ViewBuilder
    func healthBadge(for address: String) -> some View {
        switch model.hostStore.probeResults[address] {
        case .none:
            Text(L10n.t("检测中"))
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .unreachable:
            VStack(alignment: .trailing, spacing: 1) {
                HStack(spacing: 3) {
                    Image(systemName: "xmark.circle.fill")
                    Text(L10n.t("不可达"))
                }
                .font(.caption2)
                .foregroundStyle(.red)
                // 把错误码也显示出来：-1001 超时 / -1004 连不上 / -1022 ATS，
                // 三者修法完全不同，只显示「不可达」判断不了。
                if let err = model.hostStore.probeRunner.lastErrors[address] {
                    Text(err)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
            }
        case .reachable(let rtt):
            HStack(spacing: 3) {
                Image(systemName: "circle.fill").font(.system(size: 5))
                Text(rtt.map { "\($0) ms" } ?? L10n.t("可达"))
            }
            .font(.caption2)
            .foregroundStyle(.green)
        }
    }
}
