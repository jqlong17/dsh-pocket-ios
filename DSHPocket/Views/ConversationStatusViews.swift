// ConversationStatusViews

import SwiftUI
import DSHKit

/// 对话页顶部的状态条：错误提示、跨会话待审批提醒、演示模式/连接状态。
///
/// 纯展示，只有「重连」与「去处理审批」动作回调；拆出来是为了让 ConversationView 只留消息区与滚动逻辑。
struct ConversationStatusBanner: View {
    @Bindable var model: ConnectionModel
    @State private var inlineApproval: PendingApprovalRequest?
    /// 静默重连期到期时钟：仅在连接持续未就绪超过静默窗口（4s）后才翻转显示。
    @State private var quietWindowElapsed = false
    @State private var lastShownBanner = false

    private var otherApproval: PendingApprovalRequest? {
        model.approvalInbox.otherSessionPending(excluding: model.sessionStore.selected?.sessionId)
    }

    private var connectionKind: BannerConnectionKind {
        if model.demo.isDemoMode { return .demo }
        switch model.liveConnection {
        case .idle: return .idle
        case .demo: return .demo
        case .connected: return .connected
        case .connecting: return .connecting
        case .reconnecting: return .reconnecting
        case .disconnected: return .disconnected
        }
    }

    private var bannerVisibility: BannerVisibility {
        #if DEBUG
        let hideDemo = DebugLaunch.hideDemoBanner
        #else
        let hideDemo = false
        #endif
        let now = quietWindowElapsed
            ? model.liveConnectionEnteredAt.addingTimeInterval(BannerPresentationPolicy.quietReconnectSeconds + 0.1)
            : Date()
        return BannerPresentationPolicy.visibility(
            kind: connectionKind,
            stateEnteredAt: model.liveConnectionEnteredAt,
            now: now,
            hideDemoBanner: hideDemo
        )
    }

    var body: some View {
        VStack(spacing: 6) {
            if let approval = otherApproval {
                PendingApprovalBanner(
                    request: approval,
                    sessionTitle: model.sessionTitle(forSessionId: approval.sessionId),
                    onOpen: {
                        if !model.openApprovalSession(approval) {
                            inlineApproval = approval
                        }
                    }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let error = model.conversationError {
                Text(error).font(.footnote).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.red.opacity(0.25), lineWidth: 0.5))
                    .padding(.horizontal, 12)
            }
            if bannerVisibility != .hidden {
                HStack(spacing: 6) {
                    if bannerVisibility == .demo {
                        Image(systemName: "play.circle").font(.caption2).foregroundStyle(.secondary)
                        Text(L10n.t("演示模式 · 示例数据，未连接电脑")).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Circle().fill(liveStateColor(model.liveConnection)).frame(width: 6, height: 6)
                        Text(model.liveConnection.label).font(.caption2).foregroundStyle(.secondary)
                        if bannerVisibility == .disconnected {
                            Button(L10n.t("重连")) { model.manualReconnect() }
                                .font(.caption2.weight(.semibold))
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.quaternary, lineWidth: 0.5))
                .transition(.opacity)
            }
        }
        .padding(.top, 6)
        .task(id: model.liveConnection) {
            quietWindowElapsed = false
            if let wait = BannerPresentationPolicy.remainingQuietDelay(
                kind: connectionKind,
                stateEnteredAt: model.liveConnectionEnteredAt,
                now: Date()
            ) {
                try? await Task.sleep(for: .seconds(wait))
                if !Task.isCancelled {
                    quietWindowElapsed = true
                }
            }
        }
        .onChange(of: bannerVisibility != .hidden) { _, shown in
            if shown != lastShownBanner {
                lastShownBanner = shown
                model.activeConversation?.openTrace?.recordBannerFlip()
            }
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
    }

    private func liveStateColor(_ state: LiveConnectionState) -> Color {
        switch state {
        case .connected: return .green
        case .connecting, .reconnecting: return .orange
        case .disconnected: return .red
        case .idle, .demo: return .gray
        }
    }
}

/// 输入栏上方的活动区：跨端审批卡、待回答问题卡、生成中状态（含停止）、补发进度。
struct ConversationActivityBar: View {
    @Bindable var model: ConnectionModel

    var body: some View {
        VStack(spacing: 0) {
            if let approval = model.approvalInbox.current(forSessionId: model.sessionStore.selected?.sessionId) {
                ApprovalCard(request: approval, model: model)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let question = model.pendingQuestion {
                UserQuestionCard(request: question, model: model)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if model.isTurnRunning {
                // 生成状态放在输入栏上方左侧：等待时视线就在这里。
                HStack(spacing: 8) {
                    PobAvatarView(mood: .thinking, size: 20, cornerRadius: 5)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("\(L10n.t("深度求索中")) · \(elapsed(since: model.turnStartedAt, now: context.date))")
                            .layoutDebug("C11", text: LayoutDebug.font(.footnote))
                            .font(.caption)
                            .foregroundStyle(PocketChrome.brandText)
                            .monospacedDigit()
                    }
                    Spacer()
                    Button {
                        let next: PromptMode = model.busyEnterPreference == .steer ? .queue : .steer
                        Task { await model.setBusyEnterPreference(next) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: model.busyEnterPreference == .steer ? "arrow.turn.down.right" : "clock")
                            Text(model.busyEnterPreference == .steer ? L10n.t("插话") : L10n.t("排队"))
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color(uiColor: .secondarySystemFill)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(model.busyEnterPreference == .steer ? L10n.t("切换为排队发送") : L10n.t("切换为插话发送"))
                    Button { Task { await model.cancelTurn() } } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "stop.circle.fill")
                            Text(L10n.t("停止"))
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("停止生成"))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .background(.background)
            }
            if let note = model.outbox.flushNote {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.6)
                    Text(note).font(.caption2).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private extension ConversationActivityBar {
    /// 「深度求索中 · 1 分 56 秒」里的时长。
    func elapsed(since start: Date?, now: Date) -> String {
        guard let start else { return L10n.t("计算中") }
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return seconds < 60 ? "\(seconds) \(L10n.t("秒"))" : "\(seconds / 60) \(L10n.t("分")) \(seconds % 60) \(L10n.t("秒"))"
    }
}

/// 会话列表顶部三态：加载中 / 历史基线失败 / 空会话。
///
/// 抽成组件而不是留在 `ConversationView`：
/// 一是那里 600 行阈值已经顶到边（2026-12-02 架构检查报 640）；
/// 二是这三块都是「这一页现在是什么状态」，与消息渲染无关，放在状态视图一起才对。
struct ConversationListHeader: View {
    let isLoading: Bool
    let isLoadingOlder: Bool
    /// 历史基线最终失败（且已切换完成）：给「重试」，不能装作历史本来就是空的。
    let historyLoadFailed: Bool
    let isSwitchedToSession: Bool
    let isEmpty: Bool
    let topPadding: CGFloat
    var onRetry: () -> Void

    /// 空态只在「真的没有消息」时显示；基线失败时不显示——那时「空」不代表「没有消息」。
    private var showsStartHint: Bool {
        isEmpty && !isLoading && isSwitchedToSession && !historyLoadFailed
    }

    var body: some View {
        Group {
            if isLoadingOlder {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.7)
                    Text(L10n.t("加载更早消息…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 2)
            }
            if isLoading {
                ProgressView().padding(.top, topPadding)
            }
            if historyLoadFailed {
                retryRow
            }
            if showsStartHint {
                VStack(spacing: 14) {
                    PobAvatarView(mood: .happy, style: .creamBrandBadge, size: 54, cornerRadius: 14)
                    Text(L10n.t("开始对话"))
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(L10n.t("发送第一条消息。"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, topPadding + 16)
            }
        }
    }

    /// 位置在列表顶部：缺失的内容就在上面，提示飘在别处等于没提示。
    private var retryRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(.secondary)
            Text(L10n.t("更早的历史没加载出来"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button(L10n.t("重试"), action: onRetry)
                .font(.caption.weight(.semibold))
                .accessibilityIdentifier("retry-history")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }
}
