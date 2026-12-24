// 发送、实时帧和 RPC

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

extension ConnectionModel {

    /// 登录失效（DSH 重启导致 cookie 失效 / 密码被改）：先尝试用长期设备凭证静默换票，失败才回到连接页。
    @MainActor
    func handleAuthExpired() {
        guard !demo.isDemoMode else { return }
        if !hostStore.authRefreshAttempted, ConnectionVault.loadDeviceToken(for: connection.serverAddress) != nil {
            hostStore.authRefreshAttempted = true
            Task { @MainActor in
                if await self.tryRefreshAuth() {
                    self.recordDiagnostic("设备凭证换票成功，自动重连")
                    await self.connect()
                    return
                }
                self.finishAuthExpired()
            }
            return
        }
        finishAuthExpired()
    }

    @MainActor
    func tryRefreshAuth() async -> Bool {
        await tryRefreshAuth(for: connection.serverAddress)
    }

    @MainActor
    func tryRefreshAuth(for address: String, timeout: TimeInterval = 10) async -> Bool {
        await hostStore.tryRefreshAuth(
            for: address,
            timeout: timeout,
            currentAddress: connection.serverAddress,
            recordDiagnostic: { [weak self] in self?.recordDiagnostic($0) }
        )
    }

    /// 真正失效：清理并提示用户重新配对。
    @MainActor
    func finishAuthExpired() {
        recordDiagnostic("登录已过期且设备凭证不可用：返回连接页")
        connection.isConnected = false
        connection.pin = ""
        PinKeychain.clear()
        ConnectionVault.clearAuthCookies(for: connection.serverAddress)
        if let base = try? Self.serverURL(from: connection.serverAddress) { hostStore.purgeAuthCookies(for: base) }
        sessionStore.selected = nil
        sessionStore.navigationPath = []
        activeConversation?.liveTask?.cancel()
        liveConnection = .disconnected(reason: "auth")
        connection.errorMessage = L10n.t("登录已过期（DSH 可能重启过），请重新扫码配对或输入访问密码。")
    }

    /// 发送按钮入口：先确认当前打开的就是这个会话，避免消息发到别的 session。
    @MainActor
     /// 同步清空当前输入框 + 该会话的持久化草稿；下一轮 runloop 再清一次，兜住输入法回填。
     /// 取消"发送中"的消息：撤回本地待确认气泡，恢复输入内容。
    func startCoordinator(for conversation: ConversationState, session: PocketSession,
                          client: DSHClient, showsLoading: Bool) {
        conversation.coordinatorTask?.cancel()
        if let old = conversation.coordinator { Task { await old.stop() } }
        let config = SyncConfig(maxMessages: Self.conversationMessageLimit,
                                historyPageSize: Self.historyPageLimit,
                                // 精简模式（不显示过程）不保留历史里的工具调用：不上屏、只占内存。
                                historyIncludesSteps: showToolProcess,
                                watchdog: .seconds(25),
                                baseBackoff: .seconds(1),
                                maxBackoff: .seconds(15),
                                // 会话内容已经在内存里（再次进入）就不必再拉一次整页，只靠 WS 快照补齐。
                                fetchHTTPBaseline: SessionOpenPolicy.shouldFetchHTTPBaseline(
                                    cachedMessageCount: conversation.messages.count))
        let coordinator = SessionSyncCoordinator(sessionId: session.sessionId, transport: client, config: config)
        conversation.coordinator = coordinator
        conversation.coordinatorStarted = true
        // 有缓存时不要再把「加载中」打开，也不要重置计时（那会把 cache 来源覆盖成 snapshot）。
        if showsLoading {
            conversation.isLoadingConversation = true
            conversation.loadStartedAt = Date()
            conversation.loadTimingPending = true
        }
        let updates = coordinator.updates
        conversation.coordinatorTask = Task { [weak self] in
            for await update in updates {
                if Task.isCancelled { break }
                await self?.applyCoordinatorUpdate(update, conversation: conversation)
            }
        }
        Task { await coordinator.start() }
    }

    /// 请求更早一页历史（滚动到顶部附近时调用）。
    @MainActor
    func loadOlderMessages() {
        // hasMoreOlder 恒为 false（产品只保留最近 30 条），这里保留 guard 作为双保险。
        guard !demo.isDemoMode, !isLoadingOlder, hasMoreOlder,
              let coordinator = activeConversation?.coordinator,
              let oldest = messages.min(by: { $0.sequence < $1.sequence }) else { return }
        isLoadingOlder = true
        olderAnchorID = oldest.id
        if let conversation = activeConversation {
            conversation.olderLoadAttempts += 1
            conversation.olderLoadLastAt = Date()
            conversation.olderLoadLastResult = "requesting"
        }
        recordDiagnostic("请求更早历史：beforeSeq=\(oldest.sequence) hasMore=\(hasMoreOlder) total=\(messages.count)")
        Task { await coordinator.loadOlder() }
    }

    @MainActor
    func applyCoordinatorUpdate(_ update: SessionUpdate, conversation: ConversationState) async {
        guard activeConversation === conversation else { return }
        switch update {
        case .connection(let state):
            liveConnection = Self.appConnectionState(from: state)
            if case .connected = state { conversationError = nil }
        case .snapshot(let dshMessages, let dshSteps, let hasMore):
            recordLiveFrameArrival()
            conversation.clearStreaming()
            mergeMessages(settleQuestionReplies(in: dshMessages).map(Self.pocketMessage(from:)))
            for step in dshSteps { applyDSHStep(step, historical: true) }
            // 整份历史快照回放完毕后，再按入队基准序号决定是否自动出队（避免回放历史旧 turn/end 误发）。
            drainNextQueuedMessageIfNeeded(forSessionId: conversation.sessionId,
                                           triggerTurnEndSequence: conversation.turnEnds.max())
            _ = hasMore
            hasMoreOlder = true
            isLoadingConversation = false
            activeConversation?.trimMessages(to: Self.inSessionMessageLimit)
            diagnostics.noteLoadFinished(source: "snapshot", conversation: conversation, model: self)
            requestScrollToBottom()
        case .messages(let dshMessages):
            let beforeCount = messages.count
            if dshMessages.contains(where: { !$0.isUser }) {
                conversation.clearStreaming()
            }
            mergeMessages(settleQuestionReplies(in: dshMessages).map(Self.pocketMessage(from:)))
            isLoadingConversation = false
            if isLoadingOlder {
                isLoadingOlder = false
                let added = max(0, messages.count - beforeCount)
                if let conversation = activeConversation {
                    conversation.olderLoadSuccesses += 1
                    conversation.olderLoadLastAdded = added
                    conversation.olderLoadLastAt = Date()
                    conversation.olderLoadLastResult = "ok +\(added)"
                }
                if added > 0 {
                    olderLoadTick += 1
                }
            }
            // 只保留最近 N 条（保最新、裁最旧）。
            // 不再区分方向：已经关闭分页，不存在「上滑加载更早的」这条路径了。
            if let conversation = activeConversation {
                conversation.trimMessages(to: Self.inSessionMessageLimit)
            }
        case .hasMore(let more):
            hasMoreOlder = more
            if isLoadingOlder {
                isLoadingOlder = false
                if let conversation = activeConversation {
                    conversation.olderLoadLastAdded = 0
                    conversation.olderLoadLastAt = Date()
                    conversation.olderLoadLastResult = more ? "has_more" : "reached_oldest"
                }
            }
            recordDiagnostic("历史分页：\(more ? "还有更早消息" : "已到最早")")
        case .step(let step):
            applyDSHStep(step)
        case .title(_, let title):
            updateSessionTitle(title)
        case .assistantStreamStart(let attemptId, let turn):
            recordLiveFrameArrival()
            conversation.applyStreamStart(attemptId: attemptId, turn: turn)
            isTurnRunning = true
            if turnStartedAt == nil { turnStartedAt = Date() }
        case .assistantDelta(let attemptId, let text):
            recordLiveFrameArrival()
            conversation.applyStreamDelta(attemptId: attemptId, delta: text)
        case .assistantStreamEnd(let attemptId):
            conversation.applyStreamEnd(attemptId: attemptId)
        case .baselineLoaded:
            conversation.historyLoadFailed = false
            recordDiagnostic("历史基线已加载（\(messages.count) 条）")
        case .baselineFailed(let reason):
            // 不再静默：界面给「重试」入口，诊断里留原因。
            conversation.historyLoadFailed = true
            recordDiagnostic("历史基线失败：\(reason)")
        }
    }

    /// 用户点「更早的历史没加载出来 · 重试」：只补历史，不重连。
    @MainActor
    func retryHistoryLoad() {
        guard let conversation = activeConversation else { return }
        conversation.historyLoadFailed = false
        conversation.isLoadingConversation = messages.isEmpty
        if let coordinator = conversation.coordinator {
            Task { await coordinator.retryBaseline() }
        } else if let session = sessionStore.selected {
            // 没有协调器（地址异常时的 HTTP 兜底路径）只能整页重来一次。
            Task { await loadConversation(session) }
        }
    }

    @MainActor
    func applyDSHStep(_ step: DSHStepEvent, historical: Bool = false, storeBodies: Bool = false) {
        guard let conversation = activeConversation else { return }
        switch step {
        case .toolCall(let sequence, let turn, let callId, let name, let detail, let arguments):
            conversation.applyToolCall(
                sequence: sequence, turn: turn, callId: callId, name: name, detail: detail,
                recordDiagnostic: { [weak self] in self?.recordDiagnostic($0) }
            )
            if name == "ask_user_question" {
                noteQuestionAsked(callId: callId, turn: turn, arguments: arguments)
            }
        case .toolResult(_, _, let callId, let text, let isError, let images):
            conversation.applyToolResult(
                callId: callId, text: text, isError: isError, images: images, storeBodies: storeBodies,
                recordDiagnostic: { [weak self] in self?.recordDiagnostic($0) }
            )
            if !QuestionAnswerReplay.isPendingResult(text) {
                noteQuestionSettled(callId: callId)
            }
        case .turnStart(let sequence, let turn):
            let activated = conversation.applyTurnStart(sequence: sequence, turn: turn)
            if let pendingTurn = conversation.pendingQuestionTurn, turn > pendingTurn {
                clearPendingQuestion()
            }
            if activated {
                Task { await conversation.coordinator?.setExpectingActivity(true) }
            }
        case .turnEnd(let sequence, let turn, let failure):
            conversation.clearStreaming()
            if conversation.markUnfinishedStepsEnded(turn: turn) {
                recordDiagnostic("过程收尾：第 \(turn) 轮未完成的步骤已标记结束")
            }
            conversation.recordTurnFailure(sequence: sequence, failure: failure)
            conversation.endedTurnNumbers.insert(turn)
            if conversation.pendingQuestionTurn == turn {
                clearPendingQuestion()
            }
            Task { await conversation.coordinator?.setExpectingActivity(false) }
            if !historical {
                ReviewPromptStore.shared.recordCompletedTurn(
                    isDemoMode: demo.isDemoMode,
                    hadFailure: failure != nil
                )
                if !demo.isDemoMode, failure == nil {
                    reviewPromptCandidateTick &+= 1
                }
                drainNextQueuedMessageIfNeeded(forSessionId: conversation.sessionId,
                                               triggerTurnEndSequence: sequence)
            }
        }
    }

    @MainActor
    func recordTurnFailure(sequence: Int, failure: DSHTurnFailure?) {
        activeConversation?.recordTurnFailure(sequence: sequence, failure: failure)
    }

    /// 只有「还没结果，且这一轮还没结束」才占输入区。历史重放不能把答过的问题再抬出来。
    /// 解析交由 DSHKit（纯逻辑、可单测），这里只做类型转换。
    static func parsePendingQuestion(callId: String, arguments: String) -> PendingUserQuestion? {
        guard let payload = PendingQuestionPayload.decode(callId: callId, arguments: arguments) else {
            return nil
        }
        return PendingUserQuestion(payload: payload)
    }

    @MainActor
     static func pocketMessage(from message: DSHMessage) -> PocketMessage {
        return PocketMessage(sequence: message.sequence,
                      kind: message.kind,
                      text: message.text,
                      isUser: message.isUser,
                      rpcId: message.rpcId,
                      images: message.images.map {
                          PocketImageRef(attachmentId: $0.attachmentId,
                                         mediaType: $0.mediaType,
                                         bytes: $0.bytes ?? 0,
                                         width: $0.width,
                                         height: $0.height,
                                         name: $0.name)
                      },
                      turn: message.turn)
    }

    static func appConnectionState(from state: SyncConnectionState) -> LiveConnectionState {
        switch state {
        case .idle: return .idle
        case .connecting: return .connecting
        case .connected: return .connected
        case .reconnecting(let attempt): return .reconnecting(attempt: attempt)
        case .disconnected(let reason): return .disconnected(reason: reason)
        }
    }

    /// 手动重连实时流（状态机断开时 UI 上的"重连"按钮）。
    // MARK: 问答卡（实现在 QuestionInbox）

    /// 问答卡的回复不是对话消息（正文是一段 JSON 答案）：用它结算卡片，并从渲染列表里剔除。
    ///
    /// 这是「已回答」在日志里的持久证据——App 重启、电脑端已回答、步骤窗口截断都靠它兜住。
    /// 判定依据与 DSH 的 `userQuestions` 投影一致（`source.kind == "user-question-reply"`）。
    @MainActor
    func settleQuestionReplies(in dshMessages: [DSHMessage]) -> [DSHMessage] {
        dshMessages.filter { message in
            guard message.sourceKind == "user-question-reply" else { return true }
            if let callId = message.sourceCallId, !callId.isEmpty {
                noteQuestionSettled(callId: callId)
            }
            return false
        }
    }

    /// 问答卡的回复不是对话消息（正文是 JSON 答案）：用它结算卡片。
    @MainActor
    func noteQuestionAsked(callId: String, turn: Int, arguments: String) {
        questionInbox.noteAsked(callId: callId, turn: turn, arguments: arguments)
    }


    /// 用户点卡片右上角「关闭」：只在本机收起，不当作回答，也不再自动弹回。
    @MainActor
    func dismissPendingQuestion() {
        guard let question = pendingQuestion else { return }
        activeConversation?.dismissedQuestionCallIds.insert(question.callId)
        clearPendingQuestion()
        recordDiagnostic("问答卡被手动关闭：callId=\(question.callId.prefix(12))")
    }

    @MainActor
    func noteQuestionSettled(callId: String) {
        questionInbox.noteSettled(callId: callId)
    }

    @MainActor
    func clearPendingQuestion() {
        questionInbox.clear()
    }

    @MainActor
    func answerQuestion(_ request: PendingUserQuestion,
                        selected: [String: Set<String>],
                        custom: [String: String]) {
        questionInbox.answer(request, selected: selected, custom: custom)
    }

    /// 装配问答卡的依赖（幂等，RootView onAppear 调用）。
    @MainActor
    func installQuestionProviders() {
        guard questionInbox.providers == nil else { return }
        questionInbox.providers = QuestionInbox.Providers(
            sessionId: { [weak self] in self?.sessionStore.selected?.sessionId },
            conversation: { [weak self] in self?.activeConversation },
            client: { [weak self] in
                guard let self else { throw ConnectionError.invalidURL("") }
                return try self.rpcClient
            },
            record: { @MainActor [weak self] message in self?.recordDiagnostic(message) },
            reportError: { @MainActor [weak self] message in self?.conversationError = message },
            sendRemoteResult: { @MainActor [weak self] clientId, eventId, value in
                await self?.sendRemoteEventResult(clientId: clientId, eventId: eventId, value: value)
            }
        )
        // 顺带启动 `$events` 通道（幂等）：手机端要能直接回答问答卡，就必须走这条通道。
        startRemoteEvents()
    }

    /// 启动 `$events` 通道（幂等）。
    @MainActor
    func startRemoteEvents() {
        guard remoteEventsTask == nil else { return }
        remoteEventsTask = Task { [weak self] in
            guard let self else { return }
            await self.runRemoteEvents()
        }
    }

    @MainActor
    func manualReconnect() {
        guard let session = sessionStore.selected, !demo.isDemoMode else { return }
        liveConnection = .connecting
        recordDiagnostic("手动重连实时流")
        if let coordinator = activeConversation?.coordinator {
            Task { await coordinator.reconnect() }
            return
        }
        liveTask?.cancel()
        fallbackTask?.cancel()
        liveTask = Task { await loadConversation(session) }
    }

    /// 停止当前这一轮生成（消息已发出、正在等回复时使用）。
    @MainActor
    func cancelTurn() async {
        guard let session = sessionStore.selected, !demo.isDemoMode else { return }
        do {
            _ = try await rpcClient.rpcAdapted("session/cancel", args: ["request": ["sessionId": session.sessionId]])
            isTurnRunning = false
            recordDiagnostic("已请求停止当前生成")
        } catch {
            conversationError = "停止失败：\(error.localizedDescription)"
        }
    }

     /// 对网络抖动做有限重试（仅用于幂等请求：session/prompt 按 requestId 去重、session/page 只读）。
     func isTransientNetworkError(_ error: Error) -> Bool {
        DSHNetworkErrorPolicy.isTransient(error)
    }

    /// 主动核验消息是否真的落库：在最近会话历史里按 rpcId 精确查找。
     /// RPC 唯一入口。协议实现（envelope / 超时 / 状态码）在 DSHKit，这里只做错误适配。
    ///
    /// 分界线：传输层错误（`URLError`）原样向上抛，交给 `isTransientNetworkError` 判断可否重试；
    /// 协议错误（`DSHError`）适配成 `ConnectionError`，保持 UI 文案与分类不变。
 }
