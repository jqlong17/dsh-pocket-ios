// 应用入口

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


@main
struct DSHPocketApp: App {
    @State private var showingConsent = false
    @State private var showingOnboarding = false
    @State private var model = ConnectionModel()

    init() {
        // 必须在 didFinishLaunching 之前注册，否则首次唤醒会失败。
        BackgroundRefresh.register()
        // 记录启动瞬间的内存，用来判断「空载高」是框架开销还是我们自己的问题。
        // 写到文件而不是 os.Logger：真机上只有文件能用 devicectl 直接拷出来。
        DiagFileLog.reset()
        // 系统自带的崩溃/指标摘要（本机 diag.log，不上传、无第三方 SDK）
        MetricKitReporter.start()
        DiagFileLog.log("boot-t0 footprint=\(Int(Diagnostics.memoryFootprintMB()))MB")
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model, sessionStore: model.sessionStore)
                .sheet(isPresented: $showingConsent) {
                    PrivacyConsentSheet(
                        onAccept: { PrivacyConsent.hasAccepted = true },
                        onDecline: { PrivacyConsent.hasAccepted = false }
                    )
                }
                .onAppear {
                    showingConsent = !PrivacyConsent.hasAccepted
                    showingOnboarding = PrivacyConsent.hasAccepted && !OnboardingStore.hasSeen
                }
                .onChange(of: showingConsent) { _, isShowing in
                    // 授权页关掉之后再弹引导（顺序：说明 → 能力介绍 → 连接）
                    if !isShowing {
                        showingOnboarding = !OnboardingStore.hasSeen
                    }
                }
                .fullScreenCover(isPresented: $showingOnboarding) {
                    OnboardingView { demo in
                        OnboardingStore.hasSeen = true
                        showingOnboarding = false
                        if demo { model.startDemoMode() }
                    }
                }
                .preferredColorScheme(.light)
                .task {
                    // DEBUG 自动化：地址和密码都从环境变量来，启动即连，
                    // 供手机端插件面板的截图/端到端验证使用（正式包恒为 false）。
                    guard ConnectionModel.debugAutoConnect else { return }
                    await model.connect()
                }
        }
    }
}
