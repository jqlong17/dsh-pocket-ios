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
    /// 已手动展开地址列表的主机（空 = 只有当前主机默认展开）。
    @State var expandedHostIds: Set<String> = []
    /// 正在切换的目标地址（nil 表示没在切）。
    @State var switchingTo: String?
    /// 切换失败的说明。失败时**不关闭设置、不动当前连接**，只把原因摆出来。
    @State var switchError: String?
    /// 删除整台主机前必须确认：它会连带删掉这台机器的**所有地址**（2026-11-25 用户反馈：
    /// 以为删的是一条连接，结果整台没了）。
    @State var pendingHostDelete: DSHHost?
    /// 删除单条地址前也要确认（不确认的话，手滑就丢一条可用连接）。
    @State var pendingEndpointDelete: SavedEndpoint?
    /// 扫码切换用。
    @State var showingScanner = false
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
        NavigationStack {
            Form {
                // ===== 分组顺序（2026-12-02 重排）=====
                // 依据：用户「现在感觉都是随便放的，缺少逻辑」，加上 iOS 系统设置的惯例。
                // 原则一：连接是这个 App 的唯一前提——连不上就什么都看不到，所以置顶独占一组。
                // 原则二：越少改的越靠前，越像「调试」的越靠后；语言按 iOS 惯例放在偏尾部。
                // 原则三：同一件事只出现一次（旧版「主机」和「当前连接」把同一件事说了两遍）。
                // 原则四：破坏性操作跟随它所属的那一组——「断开」进「当前连接」，
                //         防误触交给按下后的确认弹窗。2026-12-02 用户反馈：断开是「连接」的反操作，
                //         为了防误触把它藏到页面底部，结果是找不到；真正的闸是 alert，不是位置。
                //
                // 各段实现在 AppSettingsSheet+Sections.swift。**每段必须单独成一个
                // @ViewBuilder 属性**：全塞进这个闭包会让类型检查超时（见该文件注释）。
                connectionSection      // 连接：主机列表
                addSection             // 添加：扫码加机器或加地址
                currentConnectionSection // 当前连接：方式/状态/地址/稳定性/自动选路/断开
                appearanceSection      // 外观与阅读：字号/显示方式/工具过程
                alertsAndSendSection   // 提醒与发送
                if FeatureFlags.memory {
                    memorySection      // 记忆（实验）：总开关 + 说明
                }
                workspaceSection       // 工作区：排序


                // 尾部四段（数据与隐私 / 语言 / 关于 / 调试）在 SettingsTailSections。
                // 拆出去的直接原因：这些段并进主文件就超过 app 层 600 行阈值。
                SettingsTailSections(model: model,
                                     showingPrivacy: $showingPrivacy,
                                     languageRevision: $languageRevision,
                                     versionText: versionText)
            }
            .sheet(isPresented: $showingPrivacy) {
                PrivacyConsentSheet(onAccept: { PrivacyConsent.hasAccepted = true },
                                    onDecline: { PrivacyConsent.hasAccepted = false })
            }
            .alert(L10n.t("断开与电脑的连接？"), isPresented: $showingDisconnectConfirm) {
                Button(L10n.t("断开连接"), role: .destructive) {
                    model.disconnect()
                    dismiss()
                }
                Button(L10n.t("取消"), role: .cancel) {}
            }
            .onAppear {
                // 探测已由 RootView 按前后台常驻，这里只补一次立即探测，
                // 让用户打开设置页就能看到最新结果，而不是等下一个周期。
                Task {
                    await model.probeRunner.probeRound(addresses: model.savedEndpoints.map(\.address))
                    syncProbeSnapshot()
                }
            }

            .navigationTitle(L10n.t("设置"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsDoneButton {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(L10n.t("完成")) { dismiss() }
                    }
                }
            }
            .sheet(item: $reorderContext) { context in
                WorkspaceReorderSheet(
                    workspaces: context.workspaces,
                    isDemo: model.isDemoMode,
                    failureReason: context.failure,
                    onRetry: { openReorder() },
                    onMove: { fromId, beforeId in
                        Task { await model.moveWorkspace(fromId, before: beforeId) }
                    },
                    onClose: { reorderContext = nil }
                )
            }
        // 用「在自身导航栈里 push」而不是再弹一层 sheet。
        // 设置页本身就是一个 sheet，在它里面再 present sheet 会被系统合并/顶掉——
        // 表现就是相机闪一下就消失、整个设置被关掉回到会话列表（实测）。
        // 打开设置时补一次机器名：学到 hostname 后能把「同一台机器的两条地址」自动并成一台。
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
        .task { await model.backfillMachineNames() }
        .navigationDestination(isPresented: $showingScanner) {
            QRScannerView { value in
                model.recordDiagnostic("settings: 扫码器回调 len=\(value.count) host=\(URL(string: value)?.host ?? "-")")
                showingScanner = false
                Task {
                    let ok = await model.switchConnection(scannedValue: value)
                    if ok {
                        dismiss()
                    } else {
                        switchError = L10n.t("扫码切换失败，已保持原连接不变。确认那台机器的 DSH 在运行、二维码没过期。")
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
        .id(languageRevision)
        .onReceive(NotificationCenter.default.publisher(for: .appLanguageChanged)) { _ in
            languageRevision &+= 1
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
        let s = model.probeRunner.stability.stability(for: address)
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
        model.probeResults = model.probeRunner.results
    }

    /// 切换列表右侧的健康标记：可达显示 RTT，不可达明确写出原因。
    @ViewBuilder
    func healthBadge(for address: String) -> some View {
        switch model.probeResults[address] {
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
                if let err = model.probeRunner.lastErrors[address] {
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
