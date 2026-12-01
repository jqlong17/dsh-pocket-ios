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
    @State private var selectedTab: AppTab = .sessions
    @State private var showingOnboarding = false
    var body: some View {
        TabView(selection: $selectedTab) {
            sessionsTab
                .tabItem { Label(AppTab.sessions.title, systemImage: AppTab.sessions.symbol) }
                .tag(AppTab.sessions)
            HostsTabView(model: model)
                .tabItem { Label(AppTab.hosts.title, systemImage: AppTab.hosts.symbol) }
                .tag(AppTab.hosts)
            SettingsTabView(model: model)
                .tabItem { Label(AppTab.settings.title, systemImage: AppTab.settings.symbol) }
                .tag(AppTab.settings)
        }
        .tint(Color(red: 0.08, green: 0.48, blue: 0.37))
        .tint(Color(red: 0.08, green: 0.48, blue: 0.37))
        .onReceive(NotificationCenter.default.publisher(for: .appLanguageChanged)) { _ in
            languageRevision &+= 1
        }

        .task {
            await model.restoreConnection()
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
        .onChange(of: scenePhase) { _, phase in
            model.isAppActive = (phase == .active)
            // 探测随前后台起停：后台跑定时器和网络请求既费电又没意义。
            if phase == .active {
                model.probeRunner.start(addresses: model.savedEndpoints.map(\.address))
                // 回到前台时网络可能已经变了（从公司回到家/离家），重新选一次路。
                Task { await model.autoRouteIfEnabled() }
            } else {
                model.probeRunner.stop()
            }
            // 回到前台只静默刷新列表，不自动切换网络，避免打断当前会话。
            guard phase == .active, model.connection.isConnected else { return }
            Task { await model.loadSessions(silently: true) }
        }
        .task(id: model.connection.isConnected) {
            // 周期刷新会话列表，识别"其他会话跑完了"（完成提醒的红点/通知）。
            guard model.connection.isConnected, !model.isDemoMode else { return }
            // 已连接即启动健康探测。
            // 不能只靠 onChange(of: scenePhase)：App 冷启动时 phase 本来就是 active，
            // onChange 不触发，探测会一直 pending（实测踩过）。
            model.probeRunner.start(addresses: model.savedEndpoints.map(\.address))
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                if Task.isCancelled { break }
                await model.loadSessions(silently: true)
            }
        }
    }

    /// 会话 tab：保留原有三态与导航栈（1.2.0 只换外壳，不动内部逻辑）。
    @ViewBuilder
    private var sessionsTab: some View {
        NavigationStack(path: $sessionStore.navigationPath) {
            Group {
                if !model.connection.hasFinishedRestore {
                    LaunchPlaceholder()
                } else if model.connection.isConnected {
                    ConnectedView(model: model)
                } else {
                    ConnectView(model: model, connection: model.connection)
                }
            }
            .navigationTitle("DSH Pocket")
            .navigationBarTitleDisplayMode(.inline)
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
