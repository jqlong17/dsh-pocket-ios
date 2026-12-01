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
