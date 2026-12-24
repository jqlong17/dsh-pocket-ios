// 连接、会话和发送的状态机。判断尽量留在 DSHKit，这里只编排。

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


@Observable
final class ConnectionModel {
    static let savedServerAddressKey = HostConnectionStore.savedServerAddressKey
    static let finishedAwaitingKey = "dsh-pocket.finished-awaiting"
    static let completionAlertKey = "dsh-pocket.completion-alert"
    static let runningSnapshotKey = "dsh-pocket.session-running"
    /// 主机注册表、端点路由、探针与设备凭证换票状态（独立有状态 Store）。
    let hostStore = HostConnectionStore()
    var finishedAwaitingSessionIds: Set<String> = Set(
        UserDefaults.standard.stringArray(forKey: ConnectionModel.finishedAwaitingKey) ?? []
    )
    /// 完成提醒总开关（声音 + 通知）。
    var completionAlertsEnabled: Bool = (UserDefaults.standard.object(forKey: ConnectionModel.completionAlertKey) as? Bool) ?? true
    /// App 是否在前台；后台期间的完成只在回前台时提醒。
    var isAppActive = true
    /// 遥测里的渲染模式标识。
    var renderModeLabel: String { DiagnosticsMetricsPolicy.renderModeLabel(showToolProcess: showToolProcess) }

    /// 设置里点了「重新查看功能介绍」：由根视图关掉设置后统一弹引导。
    /// 不在设置页里直接弹 fullScreenCover —— 那个 sheet 一收起，cover 会被立刻带走
    /// （2026-11-27 真机实测：弹起来马上就关）。
    var replayOnboardingRequested = false
    /// 真实远程回复成功完成时递增，触发 ConversationView 按 ReviewPromptPolicy 温和评估原生评分请求。
    var reviewPromptCandidateTick = 0
    /// 是否显示工具过程（「过程 · N 步」）。
    ///
    /// 关（默认）= 精简模式：不显示过程、最近 10 条完整 Markdown、更早的纯文本、
    /// 同一个 turn 的助手消息合并成一个回复块。
    /// 开 = 完整模式：显示过程、全部完整 Markdown、不合并。
    var showToolProcess: Bool = UserDefaults.standard.bool(forKey: "dsh-pocket.show-tool-process") {
        didSet { UserDefaults.standard.set(showToolProcess, forKey: "dsh-pocket.show-tool-process") }
    }

    /// 自动切换连接（局域网优先）。
    ///
    /// **默认开启**（2026-11-21 用户定）：局域网省掉的是 TLS 握手 + 隧道封装这类固定开销，
    /// 比几毫秒的 RTT 差异值钱得多；用户不该为此手动点开关。
    /// 用 `object(forKey:) == nil` 判断「从未设置过」，否则 `bool(forKey:)` 会把未设置读成 false，
    /// 老用户升级后反而拿不到新默认值。
    var autoRouteEnabled: Bool = {
        let key = "dsh-pocket.auto-route"
        if UserDefaults.standard.object(forKey: key) == nil { return true }
        return UserDefaults.standard.bool(forKey: key)
    }() {
        didSet { UserDefaults.standard.set(autoRouteEnabled, forKey: "dsh-pocket.auto-route") }
    }
    /// 当前屏幕上真正可见的会话（返回列表后会清空；不能用 sessionStore.selected 判断，它不会清）。
    var visibleSessionId: String?
    /// session/list 的 running 状态机，用于识别"运行中 → 已结束"。
    var completionTracker = SessionCompletionTracker(
        previous: (UserDefaults.standard.dictionary(forKey: ConnectionModel.runningSnapshotKey) as? [String: Bool]) ?? [:]
    )

    /// 工作区列表（`workspace/follow` 的基线帧）。新建会话时选择、列表分组顺序都用它。
    var workspaces: [PocketWorkspace] = []
    /// 工作区目录的手动顺序（cwd 路径）。拖动排序后立即影响会话列表的分组顺序。
    var workspaceOrder: [String] = []
    /// 上一次调整工作区顺序的失败提示（成功后清空）。
    var lastWorkspaceMoveError: String?
    /// 上一次加载工作区失败的原因（成功时清空）。用于把「为什么空」显示给用户/日志。
    var lastWorkspaceLoadError: String?

    /// 只同步最近的消息：公网隧道对 WebSocket 单帧大小有限制，长会话全量同步会被拒。
    static let conversationMessageLimit = 24
    /// HTTP 历史页的消息上限。24 太小：一个工具密集的轮次就能占满，
    /// 而其中多数助手消息没有正文（只有工具调用），解码后会被丢弃 —— 历史看起来就是空的。
    /// 配合 DSHKit 的 `SessionPageQuery.turnWindow`，一页至少跨两轮（2026-12-02 真机）。
    static let historyPageLimit = 100
    /// 内存里保留的消息总数硬上限（约 12 轮：用户一句 + 助手一段）。
    ///
    /// 为什么必须硬裁：SwiftUI 的 `LazyVStack` 只延迟**创建**、不回收**已创建**的视图。
    /// 压测实测 400 条消息滚动一遍，内存从 399 MB 涨到 1.4 GB（会被系统 OOM 杀掉）。
    /// 用户明确「历史基本不看」，所以数据层直接裁掉最旧的，不让它进视图树。
    static let retainedMessageLimit = 24
    /// 会话内保留上限（约 15 轮）。
    ///
    /// 为什么需要它：视图层用 VStack（不回收），消息越多内存越高——压测 400 轮
    /// 实测吃到 1682 MB 会被 OOM。List 能回收但**滚不动**（已实测放弃），
    /// 所以只能用「限制条数」来控内存。
    ///
    /// 从 100 → 50 → 30：真机实测约 6.9 MB/条，30 条（约 15 轮）把峰值压到 200 MB 左右，
    /// 同时保留「临时往上翻一两轮」的体验。用户确认这个取舍可接受。
    /// 会话内允许保留的消息上限（切走时仍回到 24 条，省内存）。
    ///
    /// 原值 30：上滑能加载，但加载到 30 就裁回 30，用户最多只能翻 30 条（2026-11-22 反馈）。
    /// 提到 200：约「一个下午的对话」量级。纯文本的布局成本低，200 条不会明显拖慢滚动；
    /// 而一旦切走/退出，仍然只留 24 条，空闲内存不受影响。
    static let inSessionMessageLimit = 200
    /// 连接配置与状态机（spec/12 第三个对象）。
    /// 字段用计算属性转发，约 140 处调用点暂不改；视图收敛留到批次 3。
    let connection = ConnectionState(
        // 地址优先从 UserDefaults 读；若为空/脏值/历史未规范化值则规范化并回退到 Keychain，避免每次重装或脏存储导致反复报错。
        serverAddress: DSHURL.normalizedStoredAddress(ConnectionModel.debugServerOverride)
            ?? DSHURL.normalizedStoredAddress(UserDefaults.standard.string(forKey: savedServerAddressKey))
            ?? DSHURL.normalizedStoredAddress(ConnectionVault.loadAddress())
            ?? "http://"
    )

    /// DEBUG 自动化：`DSH_DEV_SERVER` 直接顶掉已存地址，`DSH_DEV_AUTOCONNECT=1` 时启动即连。
    ///
    /// 为什么需要：手机端插件面板的端到端验证要先连上电脑，而连接要手输地址和访问密码。
    /// 有了这两个入口，截图和 UI 测试就能全自动，不必人工点一遍。
    /// **只读 DEBUG 环境变量**，正式包这段恒为 nil / false。
    static var debugServerOverride: String? {
#if DEBUG
        let raw = (ProcessInfo.processInfo.environment["DSH_DEV_SERVER"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
#else
        return nil
#endif
    }

    /// DEBUG 下是否要启动即自动连接。
    static var debugAutoConnect: Bool {
#if DEBUG
        ProcessInfo.processInfo.environment["DSH_DEV_AUTOCONNECT"] == "1"
#else
        false
#endif
    }

    /// DEBUG 下是否一启动就弹出插件面板（截图/UI 验证用）。
    static var debugOpenPlugins: Bool {
#if DEBUG
        ProcessInfo.processInfo.environment["DSH_DEV_OPEN"] == "plugins"
#else
        false
#endif
    }

    /// DEBUG 下自动填的访问密码。
    static var debugPin: String? {
#if DEBUG
        let raw = (ProcessInfo.processInfo.environment["DSH_DEV_PIN"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
#else
        return nil
#endif
    }
    /// 演示模式独立控制器（拥有 isDemoMode 状态与本地模拟会话流程）。
    let demo = DemoSessionController()
    /// 会话列表与缓存的唯一真相（spec/12 第五个对象）。调用点走转发。
    let sessionStore = SessionStore()

    /// 输入框草稿按会话隔离（转发到 activeConversation，并持久化到本地）。
    var draft: String {
        get { activeConversation?.draft ?? "" }
        set {
            activeConversation?.draft = newValue
            if let sessionId = activeConversation?.sessionId {
                DraftStore.save(newValue, for: sessionId)
            }
        }
    }
    var draftImages: [PocketDraftImage] {
        get { activeConversation?.draftImages ?? [] }
        set { activeConversation?.draftImages = newValue }
    }

    // MARK: 会话级状态（按 sessionId 独立存放，切换会话即切换实例）

    /// 当前打开的会话。**保留在模型上**（不属于待删的纯转发）：
    /// 它是「正在编辑哪个会话」这一场景的核心句柄，被 messages/steps/draft 等访问器依赖。
    /// 删掉它等于模型不再持有当前会话，属于改行为，超出 spec/17 范围。
    var activeConversation: ConversationState? {
        get { sessionStore.active }
        set { sessionStore.active = newValue }
    }
    /// 当前活动会话的 id。视图用它判断「这份数据是不是我要的那条」，避免进入瞬间渲染上一条。
    /// 实时连接状态机（替代原来的字符串状态）。
    var liveConnection: LiveConnectionState = .idle {
        didSet {
            if liveConnection != oldValue {
                liveConnectionEnteredAt = Date()
            }
            diagnostics.noteNetworkEdge(for: liveConnection)
        }
    }
    /// 当前 liveConnection 状态进入时刻，供 BannerPresentationPolicy 计算静默重连期。
    @ObservationIgnored var liveConnectionEnteredAt = Date()
    @ObservationIgnored private var memoryWarningObserver: NSObjectProtocol?
    /// 诊断记录器与报告生成器（DiagnosticsRecorder）。
    let diagnostics = Diagnostics()
    /// 任务名单订阅器（服务，不持有业务数据；名单在 ConversationState.jobs）。
    let jobRoster = JobRoster()
    /// 问答卡状态机（spec/12 第六个抽取对象）。
    let questionInbox = QuestionInbox()
    /// 跨端审批状态机（spec/2026-12-05-2305）。
    let approvalInbox = ApprovalInbox()
    /// 对话模式（Agent Preset）名单与默认切换状态。
    let agentPresets = AgentPresetStore()
    /// `$events` 通道的常驻任务（provider 路径）。连上后一直跑，断开自动重连。
    @ObservationIgnored var remoteEventsTask: Task<Void, Never>?
    /// 会话列表的只读网络访问（spec/12）。
    let sessionAPI = SessionAPI()
    /// 单条会话操作（spec/12）。
    /// 网络恢复监听：从断网恢复时立刻补发，不等列表轮询或 WS 重连。
    let networkWatcher = NetworkWatcher()
    /// 监听只启动一次。
    var networkWatcherStarted = false
    /// 发件箱与发送态唯一真相（含发送任务、待发跟踪、引用与离线队列）。
    let outbox = OutboxCoordinator()
    static let outboxDefaultsKey = OutboxCoordinator.defaultsKey
    /// 每次切换会话递增；异步请求返回后用它校验，避免旧会话数据写进新会话。
    var conversationToken: UUID {
        get { activeConversation?.conversationToken ?? UUID() }
        set { activeConversation?.conversationToken = newValue }
    }
    /// turn 起止 seq：用于把"生成中排队发送"的用户消息排到该轮回复之后。
    var turnStarts: [Int] {
        get { activeConversation?.turnStarts ?? [] }
        set { activeConversation?.turnStarts = newValue }
    }
    var turnEnds: [Int] {
        get { activeConversation?.turnEnds ?? [] }
        set { activeConversation?.turnEnds = newValue }
    }

    init() {
#if DEBUG
        if ProcessInfo.processInfo.environment["DSH_RESET"] == "1" {
            // UI 测试用：每次启动清空持久化状态，保证用例可重复。
            for key in ["dsh-pocket.drafts", "dsh-pocket.finished-awaiting", "dsh-pocket.session-running", "dsh-pocket.send-outbox"] {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
#endif
        // 一次性迁移：会话列表默认显示方式从「按时间线」改为「按工作区分组」。
        // 光改 @AppStorage 的初始值没用——key 一旦写过（老用户都写过），
        // 初始值就被忽略。用一个独立标记保证只迁移一次，之后用户手动切换不再被覆盖。
        let groupedDefaultKey = "dsh-pocket.session-list-mode.default-grouped.v1"
        if !UserDefaults.standard.bool(forKey: groupedDefaultKey) {
            UserDefaults.standard.set(SessionListMode.grouped.rawValue, forKey: "dsh-pocket.session-list-mode")
            UserDefaults.standard.set(true, forKey: groupedDefaultKey)
        }
        hostStore.loadSavedEndpoints(connection: connection, recordDiagnostic: { [weak self] in self?.recordDiagnostic($0) })
#if DEBUG
        if ProcessInfo.processInfo.environment["DSH_STORE_SHOTS"] == "1" {
            UserDefaults.standard.set("timeline", forKey: "dsh-pocket.session-list-mode")
            if ProcessInfo.processInfo.environment["DSH_CONNECT"] == "1" {
                seedStoreShotHome()
            }
        }
#endif
        if connection.pin.isEmpty, let savedPin = PinKeychain.load() { connection.pin = savedPin }
        CompletionNotifier.shared.configure()
        CompletionNotifier.shared.onReply = { [weak self] sessionId, text in
            await self?.sendNotificationReply(sessionId: sessionId, text: text)
        }
        CompletionNotifier.shared.onOpenSession = { [weak self] sessionId in
            Task { @MainActor in await self?.openSessionFromNotification(sessionId: sessionId) }
        }
        // 不在这里请求通知授权：启动时弹系统框会打断用户，且会提前加载 UserNotifications。
        // 授权请求改到「首次真要发通知」（CompletionNotifier.notify）或用户主动开关时。
        DiagFileLog.log("model-init footprint=\(Int(Diagnostics.memoryFootprintMB()))MB")
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.shedOffscreenConversationsOnMemoryWarning()
            }
        }
    }

#if DEBUG
#endif

    // MARK: - 地址记忆与自动切换（局域网优先）

    enum MarkdownSegment: Equatable {
        case text(String)
        case image(URL, caption: String?)
    }

    func recordDiagnostic(_ message: String) {
        diagnostics.record(message)
    }

    // MARK: - 完成提醒（红点 / 声音 / 通知）

    struct SessionGroup: Identifiable {
        let id: String
        let title: String
        let sessions: [PocketSession]
        let isPinned: Bool
    }

    /// 分组规则：置顶单独成组（最上方），其余按工作区（cwd 目录名）分组；
    /// 组顺序按最近活跃出现顺序。
    var sessionGroups: [SessionGroup] {
        // 分组规则在 DSHKit（可测）；这里只做类型映射与文案。
        let items = sessionStore.sessions.map { SessionGrouping.Item(sessionId: $0.sessionId, cwd: $0.cwd, updatedAt: $0.updatedAt) }
        let byId = Dictionary(sessionStore.sessions.map { ($0.sessionId, $0) }, uniquingKeysWith: { first, _ in first })
        return SessionGrouping.groups(items: items, pinnedIds: sessionStore.pinnedSessionIds,
                                      directoryOrder: workspaceOrder).compactMap { group in
            let members = group.sessionIds.compactMap { byId[$0] }
            guard !members.isEmpty else { return nil }
            let title: String
            if group.isPinned {
                title = L10n.t("置顶")
            } else if group.folder == nil {
                title = L10n.t("其他会话")
            } else if group.folder == SessionGrouping.defaultWorkspaceFolder {
                title = L10n.t("默认工作区")
            } else {
                title = group.folder ?? L10n.t("其他会话")
            }
            return SessionGroup(id: group.id, title: title, sessions: members, isPinned: group.isPinned)
        }
    }

    /// 列表展示顺序：置顶在前（最近置顶优先），其余严格按最后活跃时间降序排列。
    var displaySessions: [PocketSession] {
        let byId = Dictionary(sessionStore.sessions.map { ($0.sessionId, $0) }, uniquingKeysWith: { first, _ in first })
        return SessionGrouping.displayOrder(
            items: sessionStore.sessions.map { SessionGrouping.Item(sessionId: $0.sessionId, cwd: $0.cwd, updatedAt: $0.updatedAt) },
            pinnedIds: sessionStore.pinnedSessionIds
        ).compactMap { byId[$0] }
    }

    /// 最近一次被归档的会话（用于列表底部「撤销」）。
    var modelGroups: [ModelGroup] = []
    var selectedModelLabel: String?
    /// 当前推理强度的人话名（模型没公布强度时为 nil）。只用于展示。
    var selectedReasoningLabel: String?
    /// 智能体运行时按发送键的投递方式（全局偏好，来自 DSH 的 `ui-conversation.busyEnter`）。
    ///
    /// **默认 `.steer` 是刻意保留的**：手机上排队会让消息「看起来卡住」，
    /// 这个体感损失远大于误打断（见 `PromptPolicy.defaultLiveMode` 的注释）。
    /// 用户在电脑端设成排队后，`loadBusyEnterPreference()` 会把它同步过来。
    var busyEnterPreference: PromptMode = PromptPolicy.defaultLiveMode
    /// 是否已经成功读过偏好。避免每次进会话都多发一次 RPC。
    var busyEnterLoaded = false

    /// 会话地址（用于复制给其他 Agent / 自己记录）。
    var sessionAddress: String {
        guard let session = sessionStore.selected else { return "" }
        return "\(connection.serverAddress)/?session=\(session.sessionId)"
    }

    var lastArchivedSession: PocketSession?

    /// 电脑端该会话的日志文件绝对路径：优先使用服务端返回的真实 `logPath`（如 Antigravity `transcript.jsonl`），
    /// 否则回退到 DSH 磁盘布局 `~/.dsh/sessionStore.sessions/--<cwd转义>--/<sessionId>/session.v4.jsonl.zstd`。
    var sessionLogPath: String? {
        guard let session = sessionStore.selected else { return nil }
        if let latest = sessionStore.sessions.first(where: { $0.sessionId == session.sessionId }),
           let serverLogPath = latest.logPath, !serverLogPath.isEmpty {
            return serverLogPath
        }
        if let serverLogPath = session.logPath, !serverLogPath.isEmpty {
            return serverLogPath
        }
        if session.sessionId.hasPrefix("desktop:") {
            let convId = String(session.sessionId.dropFirst("desktop:".count))
            if !convId.isEmpty, let cwd = session.cwd, cwd.hasPrefix("/") {
                return "\(Self.homeDirectory(for: cwd))/.gemini/antigravity/brain/\(convId)/.system_generated/logs/transcript.jsonl"
            }
        }
        guard let cwd = session.cwd, cwd.hasPrefix("/") else { return nil }
        let trimmed = String(cwd.dropFirst())
        let encoded = "--" + trimmed.replacingOccurrences(of: "/", with: "-") + "--"
        return "\(Self.homeDirectory(for: cwd))/.dsh/sessionStore.sessions/\(encoded)/\(session.sessionId)/session.v4.jsonl.zstd"
    }

    /// 会话页标题：优先用列表中最新标题，避免打开后改标题不刷新。
    var currentConversationTitle: String {
        guard let id = sessionStore.selected?.sessionId else { return "对话" }
        return (sessionStore.sessions.first(where: { $0.sessionId == id }) ?? sessionStore.selected)?.displayTitle ?? "对话"
    }

    // MARK: - 本地发件箱（防止已发送但未落库的消息"消失"）

    /// 按 turn 分组的工具步骤，供会话页折叠成"过程"一行。
    var stepGroups: [PocketStepGroup] {
        activeConversation?.stepGroups ?? []
    }

    /// 用 DSHKit 构建的协议客户端（共享 URLSession cookie，或走 Pocket 中继 (E2EE)）。
    var syncClient: DSHClient? {
        guard let url = try? Self.serverURL(from: connection.serverAddress) else { return nil }
        let token = ConnectionVault.loadDeviceToken(for: connection.serverAddress)
        if DSHRelayURL.isRelayAddress(connection.serverAddress),
           let relaySession = RelayConnectionManager.shared.session(for: connection.serverAddress) {
            return DSHClient(baseURL: url,
                             deviceToken: token,
                             http: DSHRelayHTTPTransport(session: relaySession),
                             webSocket: DSHRelayWebSocketTransport(session: relaySession))
        }
        // 记忆等自有端点用长期设备凭证认证：App 在 refresh 之后不稳定带 dsh-auth cookie。
        return DSHClient(baseURL: url, deviceToken: token)
    }

    /// 唯一 RPC 取用口：协议实现在 DSHKit，这里只按当前地址构造客户端。
    /// 地址无效时抛 `ConnectionError.invalidURL`，与旧实现一致。
    var rpcClient: DSHClient {
        get throws {
            guard let client = syncClient else { throw ConnectionError.invalidURL(connection.serverAddress) }
            return client
        }
    }

}
