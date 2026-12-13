// 单个会话的界面状态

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


/// 输入框上方「待发送消息」卡片中的单条排队消息。
struct PocketQueuedMessage: Identifiable {
    let id: String
    let text: String
    let attachments: [PocketDraftImage]
    let createdAt: Date
    /// 入队时会话已知的最大事件序号：只有严格晚于它的新 `turn/end` 才能触发自动发送。
    let enqueuedAfterSequence: Int

    init(
        id: String = UUID().uuidString.lowercased(),
        text: String,
        attachments: [PocketDraftImage] = [],
        createdAt: Date = Date(),
        enqueuedAfterSequence: Int = 0
    ) {
        self.id = id
        self.text = text
        self.attachments = attachments
        self.createdAt = createdAt
        self.enqueuedAfterSequence = enqueuedAfterSequence
    }

    var previewText: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if !attachments.isEmpty { return "[\(attachments.count) \(L10n.t("图片"))]" }
        return ""
    }
}

/// 单个会话独立的展示/发送状态。
/// 切换会话时切换 activeConversation 实例，旧会话数据自然不会出现在新会话里（从结构上隔离）。
@Observable
final class ConversationState {
    let sessionId: String
    /// 该会话自己的输入框草稿（切换会话/退出后恢复）。
    var draft: String = ""
    var draftImages: [PocketDraftImage] = []
    /// 当前轮生成期间用户排队的待发送消息（轮次结束后自动 FIFO 出队发送）。
    var queuedMessages: [PocketQueuedMessage] = []
    var messages: [PocketMessage] = []
    var steps: [PocketStep] = []
    var isLoadingConversation = false
    /// 打开会话时 HTTP 历史基线最终失败：界面要给出「重试」，不能装作历史本来就是空的。
    var historyLoadFailed = false
    /// 当前处于「就地选择文本」状态的消息 id（菜单里选「选择文本」进入，点完成退出）。
    var selectingMessageId: String?
    /// 最近一次长按命中的消息（菜单的「选择文本」用它，带上触点偏移）。
    var pendingPressMessageId: String?
    /// 每条消息在窗口坐标里的 frame（长按命中测试用）。
    var messageFrames: [String: CGRect] = [:]
    /// 长按命中时的触点（消息局部坐标）与切换前高度。
    var messagePressPoint: CGPoint?
    var messagePressWindowPoint: CGPoint?
    var messageRenderedHeight: CGFloat = 0
    /// 触点对应的原文字符偏移（逐行映射算出来；nil 时退回按比例映射）。
    var messageSelectionRawOffset: Int?
    /// 每条消息旧渲染里文本 run 的 frame + 纯文本（逐行定位用）。
    var messageRunFrames: [String: [MarkdownRunFrame]] = [:]
    var conversationError: String?
    var isTurnRunning = false
    var turnStartedAt: Date?

    /// 当前会话已见到的最大事件序号（用于排队消息区分旧历史 `turn/end` 与新轮次结束）。
    var maxKnownSequence: Int {
        max(
            messages.map(\.sequence).max() ?? 0,
            steps.map(\.sequence).max() ?? 0,
            turnStarts.max() ?? 0,
            turnEnds.max() ?? 0
        )
    }
    var scrollToBottomTick = 0
    /// 最近一次收到实时帧的时间。**故意不参与观察**：
    /// 它每帧都会更新，若参与 @Observable 会让整个 ConversationView 每帧重绘
    /// （进而重算 entries、重解析每条消息的 Markdown），是长会话卡顿的主因。
    /// 唯一用途是「15 秒没帧判定卡住」，不需要触发 UI。
    @ObservationIgnored var lastLiveFrameAt = Date()
    /// 最近实时帧的到达时间（环形缓冲，最多 120 个）。
    /// 用来在诊断报告里给出「帧频率 / 帧间隔」——卡顿时能看出是「没收到帧」还是「收到帧但渲染慢」。
    /// 同样不参与观察：它每帧都变。
    @ObservationIgnored var recentFrameTimes: [Date] = []
    var liveTask: Task<Void, Never>?
    var fallbackTask: Task<Void, Never>?
    /// 后台任务名单（`job/list` 流）。整份替换，不是增量。
    var jobs: [PocketJob] = []
    /// 实时流是否在运行：避免"返回会话时 liveTask 已结束但仍非 nil"导致不再重连。
    var isFollowing = false
    var coordinator: SessionSyncCoordinator?
    var coordinatorTask: Task<Void, Never>?
    var coordinatorStarted = false
    /// 最近一次打开时间。用来决定淘汰哪些会话的内存副本。
    var lastOpenedAt = Date()
    /// 历史分页：是否还有更早消息、是否正在加载、加载前的滚动锚点。
    var hasMoreOlder = false
    /// 分页诊断：上滑触发了几次、成功了几次、最后一次拿到多少条。
    /// 用来区分「上滑没触发」「触发了但服务端没回」「回了但没合并」三种情况。
    var olderLoadAttempts = 0
    var olderLoadSuccesses = 0
    var olderLoadLastAdded = 0
    var olderLoadLastAt: Date?
    var olderLoadLastResult: String?
    var isLoadingOlder = false
    /// 打开会话后是否收到过实时 turn/start、turn/end（用于区分历史快照与实时状态）。
    var liveTurnEventsSeen = false
    /// 正在等待回答的问题（ask_user_question）。电脑上已答过、或那一轮已结束，必须是 nil。
    var pendingQuestion: PendingUserQuestion?
    /// 这张卡片属于哪一轮。那一轮结束就不能再显示。
    var pendingQuestionTurn: Int?
    /// 已经有工具结果的 callId。历史重放时不能把答过的问题再当成待答。
    var answeredQuestionCallIds: Set<String> = []
    /// 用户手动关掉（不是回答）的问答卡：同一 callId 不再抬出来。
    var dismissedQuestionCallIds: Set<String> = []
    /// 已经结束的轮次号。
    var endedTurnNumbers: Set<Int> = []
    var olderAnchorID: String?
    var olderLoadTick = 0
    var conversationToken = UUID()
    var turnStarts: [Int] = []
    var turnEnds: [Int] = []
    /// 这次打开会话的计时。快照到达后写入 lastLoadMs，供右上角诊断。
    var loadStartedAt: Date?
    var loadTimingPending = false
    var lastLoadMs: Int?
    var lastLoadSource: String?
    /// 最近一次进入该会话的毫秒级事务轨迹（故意不参与观察，绝不触发重绘）。
    @ObservationIgnored var openTrace: SessionOpenTrace?
    /// 原始高频流式缓冲与节流任务（故意不参与观察，避免每 token 触发全视图重算）。
    @ObservationIgnored var streamingAccumulator = StreamingTextAccumulator()
    @ObservationIgnored var streamingFlushTask: Task<Void, Never>?
    /// 节流合并后供 UI 渲染的实时流式文本（每 60ms 刷新一次，首字 0ms 直出）。
    var streamingText: String = ""
    var streamingAttemptId: String? = nil
    var streamingTurn: Int? = nil
    /// 已结束且失败的轮次，按 seq 展示在时间线里。
    var turnFailures: [TurnFailureNotice] = []
    var ackedRpcIds: Set<String> = []
    /// 已 ACK、但消息体尚未进入历史的 rpcId；保留本地 pending，避免消息"闪一下消失"。
    var acknowledgedRpcIds: Set<String> = []
    var failedRpcIds: Set<String> = []
    /// 断网时暂存的消息：不发失败，等网络回来自动发出。
    var queuedRpcIds: Set<String> = []
    var steeredRpcIds: Set<String> = []

    init(sessionId: String) {
        self.sessionId = sessionId
        self.draft = DraftStore.draft(for: sessionId)
    }

    /// 裁剪到最近 N 条消息（含步骤与失败记录）。
    ///
    /// 调用时机由外部策略决定：
    /// - 会话**仍在看时**用 `inSessionMessageLimit`（允许上滑翻历史，但不无限涨）
    /// - 会话**被切走/退出时**用 `retainedMessageLimit`（卸载旧历史，省内存）
    @MainActor
    func trimMessages(to limit: Int) {
        guard messages.count > limit else { return }
        var remaining = messages
        var removed = 0
        var index = 0
        let target = messages.count - limit
        while removed < target, index < remaining.count {
            if remaining[index].isPending {
                index += 1
            } else {
                remaining.remove(at: index)
                removed += 1
            }
        }
        guard removed > 0 else { return }
        messages = remaining
        let oldestKept = remaining.first?.sequence ?? Int.max
        steps = steps.filter { $0.sequence >= oldestKept }
        turnFailures = turnFailures.filter { $0.sequence >= oldestKept }
    }

    /// 按 turn 分组的工具步骤，供会话页折叠成"过程"一行（与具体会话强绑定，消除跨会话串读）。
    var stepGroups: [PocketStepGroup] {
        let source = steps.sorted { $0.sequence < $1.sequence }
        let boundaries = messages
            .filter { !$0.isUser && !$0.isPending && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map(\.sequence)
        let groups = StepGrouping.groups(
            steps: source.map { StepGrouping.Step(turn: $0.turn, sequence: $0.sequence) },
            textBoundaries: boundaries
        )
        return groups.compactMap { indices in
            guard let first = indices.first.map({ source[$0] }) else { return nil }
            return PocketStepGroup(turn: first.turn, sequence: first.sequence, steps: indices.map { source[$0] })
        }
    }

    // MARK: - 实时流式输出（首字 0ms 直出 + 60ms 节流合并）

    @MainActor
    func applyStreamStart(attemptId: String, turn: Int) {
        let switched = streamingAccumulator.attemptId != nil && streamingAccumulator.attemptId != attemptId
        streamingAccumulator.begin(attemptId: attemptId, turn: turn)
        if switched {
            streamingFlushTask?.cancel()
            streamingFlushTask = nil
            streamingText = ""
            streamingAttemptId = attemptId
            streamingTurn = turn > 0 ? turn : nil
        }
    }

    @MainActor
    func applyStreamDelta(attemptId: String, delta: String) {
        guard streamingAccumulator.append(attemptId: attemptId, delta: delta) else { return }
        // 首字立即上屏（0ms TTFT），后续 token 按 60ms 合并刷屏，丝滑且低功耗。
        if streamingText.isEmpty {
            flushStreamingTextNow()
            return
        }
        guard streamingFlushTask == nil else { return }
        streamingFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard let self, !Task.isCancelled else { return }
            self.flushStreamingTextNow()
        }
    }

    @MainActor
    func applyStreamEnd(attemptId: String) {
        if streamingAccumulator.end(attemptId: attemptId) || streamingAttemptId == attemptId {
            clearStreaming()
        }
    }

    @MainActor
    func clearStreaming() {
        streamingFlushTask?.cancel()
        streamingFlushTask = nil
        streamingAccumulator.reset()
        if !streamingText.isEmpty { streamingText = "" }
        if streamingAttemptId != nil { streamingAttemptId = nil }
        if streamingTurn != nil { streamingTurn = nil }
    }

    @MainActor
    private func flushStreamingTextNow() {
        streamingFlushTask?.cancel()
        streamingFlushTask = nil
        streamingAttemptId = streamingAccumulator.attemptId
        streamingTurn = streamingAccumulator.turn
        if streamingText != streamingAccumulator.text {
            streamingText = streamingAccumulator.text
        }
    }
}
