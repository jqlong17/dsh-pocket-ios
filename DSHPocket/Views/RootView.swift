// RootView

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


struct RootView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: ConnectionModel
    /// 导航路径属于会话列表场景：单独持有状态对象才能取可写绑定。
    @Bindable var sessionStore: SessionStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var languageRevision = 0
    @State private var showingOnboarding = false
    @State private var selectedTab: AppTab = .sessions
    @AppStorage(TextSizePreference.storageKey) private var textSizeRaw = TextSizePreference.small.rawValue
    /// 只控制记忆 tab 是否出现；和 host 上「是否开启记忆」互不影响。
    @AppStorage("dsh-pocket.show-memory-tab") private var showMemoryTab = false
    @State private var showingConnect = false
    @State private var inlineApproval: PendingApprovalRequest?
    var body: some View {
        TabView(selection: $selectedTab) {
            sessionsTab
                .tabItem { Label(AppTab.sessions.title, systemImage: AppTab.sessions.symbol) }
                .tag(AppTab.sessions)
            SubagentsTabView(model: model)
                .tabItem { Label(AppTab.subagents.title, systemImage: AppTab.subagents.symbol) }
                .tag(AppTab.subagents)
            if FeatureFlags.memory && showMemoryTab {
                MemoryTabView(model: model) { selectedTab = .settings }
                    .tabItem { Label(AppTab.memory.title, systemImage: AppTab.memory.symbol) }
                    .tag(AppTab.memory)
            }
            SettingsTabView(model: model)
                .tabItem { Label(AppTab.settings.title, systemImage: AppTab.settings.symbol) }
                .tag(AppTab.settings)
        }
        .tint(PocketTheme.brand)
        .dynamicTypeSize((TextSizePreference(rawValue: textSizeRaw) ?? .small).dynamicTypeSize)
        .onChange(of: showMemoryTab) { _, visible in
            if !visible, selectedTab == .memory { selectedTab = .sessions }
        }
        .sheet(item: Binding(
            get: { model.connection.activeProPaywall },
            set: { model.connection.activeProPaywall = $0 }
        )) { reason in
            ProPaywallSheet(reason: reason, model: model)
        }
        .task {
            await ProEntitlementStore.shared.refreshEntitlements()
        }
    }

    /// 会话 tab：**原封不动**搬过来（含 .task/.onAppear/.onChange 等所有修饰符），
    /// 这次只加外壳，绝不动连接层 —— 上一次就是在换壳时打乱了这些修饰符的时序。
    @ViewBuilder
    private var sessionsTab: some View {

        NavigationStack(path: $sessionStore.navigationPath) {
            Group {
                // 两态：还没确定（占位）→ 会话列表。
                // 断线**不再**整页换成连接页：列表留在原位，顶部提示条说明状态。
                // 只有「从没配过任何机器」才走连接页（首次使用）。
                if !model.connection.hasFinishedRestore {
                    LaunchPlaceholder()
                } else if model.connection.isConnected || !model.hostStore.hosts.isEmpty {
                    ConnectedView(model: model)
                        .safeAreaInset(edge: .top, spacing: 0) {
                            VStack(spacing: 0) {
                                if let approval = model.approvalInbox.otherSessionPending(excluding: nil) {
                                    PendingApprovalBanner(
                                        request: approval,
                                        sessionTitle: model.sessionTitle(forSessionId: approval.sessionId),
                                        onOpen: {
                                            if !model.openApprovalSession(approval) {
                                                inlineApproval = approval
                                            }
                                        }
                                    )
                                }
                                if !model.connection.isConnected {
                                    DisconnectedBanner(
                                        isReconnecting: model.connection.isConnecting,
                                        onRetry: { Task { await model.connect() } },
                                        onOpenConnect: { showingConnect = true }
                                    )
                                }
                            }
                        }
                } else {
                    ConnectView(model: model, connection: model.connection)
                }
            }
            .sheet(isPresented: $showingConnect) {
                NavigationStack {
                    ConnectView(model: model, connection: model.connection)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(L10n.t("关闭")) { showingConnect = false }
                            }
                        }
                }
            }
            .onChange(of: model.connection.isConnected) { _, connected in
                if connected { showingConnect = false }
            }
            .sheet(item: $inlineApproval) { approval in
                ApprovalFallbackSheet(request: approval, model: model) {
                    inlineApproval = nil
                }
            }
            .onChange(of: model.approvalInbox.queue.items) { _, items in
                if let active = inlineApproval, !items.contains(where: { $0.eventId == active.eventId }) {
                    inlineApproval = nil
                }
            }
            .navigationTitle("DSH Pocket")
            .navigationBarTitleDisplayMode(.inline)
            // 系统「减少动态效果」写入统一门闸，模型层的 withAnimation 也跟着关。
            .onAppear {
                PocketMotion.reduceMotion = reduceMotion
                // 诊断数据源装配一次（幂等）：诊断不反向依赖模型，只能由入口注入。
                model.diagnostics.installProviders(for: model)
                model.installQuestionProviders()
                model.installApprovalProviders()
                model.installSessionAPIProviders()
                model.installNetworkWatcher()
                startRestoreWatchdog()
                // 界面刚出现时的内存（此时还是 LaunchPlaceholder，没有真实页面）
                DiagFileLog.log("root-appear footprint=\(Int(Diagnostics.memoryFootprintMB()))MB")
            }
            .onChange(of: reduceMotion) { _, value in PocketMotion.reduceMotion = value }
            // 重看引导：先关设置，再全屏弹引导（否则 cover 会被设置 sheet 带走）
            .onChange(of: model.replayOnboardingRequested) { _, requested in
                guard requested else { return }
                model.replayOnboardingRequested = false
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    showingOnboarding = true
                }
            }
            .fullScreenCover(isPresented: $showingOnboarding) {
                OnboardingView { demo in
                    OnboardingStore.hasSeen = true
                    showingOnboarding = false
                    if demo { model.demo.start(in: model) }
                }
            }
            .id(languageRevision)
        }
        .tint(PocketTheme.brand)
        .onReceive(NotificationCenter.default.publisher(for: .appLanguageChanged)) { _ in
            languageRevision &+= 1
        }

        .task {
            let task = Task { @MainActor in
                await model.restoreConnection()
            }
            model.connection.activeRestoreTask = task
            await task.value
            if model.connection.activeRestoreTask == task {
                model.connection.activeRestoreTask = nil
            }
#if DEBUG
            if DebugLaunch.showSettings {
                selectedTab = .settings
            }
#endif
            // 恢复连接不走 persistConnectedState（那条路径只覆盖“扫码/切换”），
            // 于是 identity 核对从未发生、局域网地址永远停在旧端口（2026-11-30 实测）。
            // 这里补一次：连上之后核对实例、并用插件上报的 lan 更新局域网地址。
            // 用延迟 + 独立 Task：restore 之后连接状态可能在下一个 runloop 才稳定。
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                DiagFileLog.log("identity 触发（connected=\(model.connection.isConnected)）")
                await model.verifyInstanceIdentity()
            }
            // 恢复完成后再打一次：这是「停在连接页」或「停在会话列表」的稳定态
            DiagFileLog.log("restore-done footprint=\(Int(Diagnostics.memoryFootprintMB()))MB connected=\(model.connection.isConnected)")
        }
        .onAppear {
#if DEBUG
#endif
        }
        .onChange(of: scenePhase) { _, phase in
            model.isAppActive = (phase == .active)
            // 探测与中继保活随前后台起停：后台跑定时器和网络请求既费电又消耗中继配额。
            if phase == .active {
                RelayConnectionManager.shared.resumeAll()
                model.hostStore.probeRunner.start(addresses: model.hostStore.savedEndpoints.map(\.address))
                // 回到前台时网络可能已经变了（从公司回到家/离家），重新选一次路。
                Task { await model.autoRouteIfEnabled() }
            } else {
                model.hostStore.probeRunner.stop()
                if phase == .background {
                    RelayConnectionManager.shared.pauseAll()
                }
            }
            // 回到前台只静默刷新列表，不自动切换网络，避免打断当前会话。
            guard phase == .active, model.connection.isConnected else { return }
            PushRegistrationManager.shared.registerForRemoteNotificationsIfAuthorized()
            PushRegistrationManager.shared.syncToHost(
                address: model.connection.serverAddress,
                deviceToken: ConnectionVault.loadDeviceToken(for: model.connection.serverAddress)
            )
            Task { await model.loadSessions(silently: true) }
        }
        .task(id: "\(model.connection.isConnected)|\(model.connection.serverAddress)") {
            // 切换主机、切换局域网/Tailscale 或重新连上时，必须把 `$events` 切到当前目标服务器；
            // 否则 `$events` 会一直滞留在启动时的旧主机上（2026-12-05 真机实测踩坑）。
            guard model.connection.isConnected, !model.demo.isDemoMode else {
                model.stopRemoteEvents()
                model.registeredSubagents = []
                return
            }
            model.restartRemoteEvents()
            PushRegistrationManager.shared.registerForRemoteNotificationsIfAuthorized()
            PushRegistrationManager.shared.syncToHost(
                address: model.connection.serverAddress,
                deviceToken: ConnectionVault.loadDeviceToken(for: model.connection.serverAddress)
            )
            await model.refreshSubagents()
        }
        .task(id: model.connection.isConnected) {
            // 周期刷新会话列表，识别"其他会话跑完了"（完成提醒的红点/通知）。
            guard model.connection.isConnected, !model.demo.isDemoMode else { return }
            // 已连接即启动健康探测。
            // 不能只靠 onChange(of: scenePhase)：App 冷启动时 phase 本来就是 active，
            // onChange 不触发，探测会一直 pending（实测踩过）。
            model.hostStore.probeRunner.start(addresses: model.hostStore.savedEndpoints.map(\.address))
            while !Task.isCancelled {
                let pollSeconds = DSHRelayURL.isRelayAddress(model.connection.serverAddress) ? 30 : 10
                try? await Task.sleep(for: .seconds(pollSeconds))
                if Task.isCancelled { break }
                guard model.isAppActive else { continue }
                await model.loadSessions(silently: true)
            }
        }
    }


    /// 恢复超时兜底：`fetchSessions` 可能因网络问题长时间挂起，
    /// 没有兜底就会停在没有任何文字与转圈的占位页——用户只会觉得 App 死了。
    /// 超时不是放弃恢复，`restoreConnection` 仍在后台跑，完成时会自然切换页面。
    private func startRestoreWatchdog() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !model.connection.hasFinishedRestore else { return }
            model.connection.hasFinishedRestore = true
            model.recordDiagnostic("启动恢复超时 2 秒，先显示界面")
        }
    }
}

/// 三条横线的设置图标。
///
/// 为什么不用 `Image(systemName: "line.3.horizontal")`：系统符号的线段偏长、
/// 线间距偏小，放进导航栏显得横向拉宽。这里自绘成**正方形**（整体 16×16），
/// 线段用 `Capsule` 取圆头，间距是线高的 2.5 倍——和设计稿的疏密一致。
private struct HamburgerGlyph: View {
    /// 每条线的粗细。
    private let lineHeight: CGFloat = 2
    /// 线与线之间的空隙。
    private let spacing: CGFloat = 5
    /// 整体边长（高度 === 宽度，所以 3 × lineHeight + 2 × spacing 要等于它）。
    private let side: CGFloat = 16

    var body: some View {
        VStack(spacing: spacing) {
            ForEach(0..<3, id: \.self) { _ in
                Capsule()
                    .frame(width: side, height: lineHeight)
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}
