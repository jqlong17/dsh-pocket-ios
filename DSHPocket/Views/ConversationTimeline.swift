import DSHKit
import SwiftUI

/// `ConversationView` 的派生数据投影层：将单条 `ConversationState` 的消息、过程与失败记录
/// 预投影成带 `renderDigest` 的 `[TimelineRowItem]`，供倒置虚拟化列表做 O(1) 差异更新。
extension ConversationView {
    struct TimelineEntry: Identifiable {
        let id: String
        let sortKey: Int
        let sequence: Int
        let message: PocketMessage?
        let group: PocketStepGroup?
        let failure: TurnFailureNotice?
    }

    /// 优先直读本会话自己的 `ConversationState`（不依赖全局单焦点，消除首帧白屏）。
    var boundConversation: ConversationState? {
        model.sessionStore.conversations[session.sessionId] ?? (model.activeSessionId == session.sessionId ? model.activeConversation : nil)
    }

    var isSwitchedToSession: Bool {
        boundConversation != nil
    }

    /// 最近 10 条消息保持完整 Markdown 渲染，更早历史在精简模式下走纯文本摘要。
    static let fullRenderRecentCount = 10

    func buildTimelineRows() -> [TimelineRowItem] {
        guard let conversation = boundConversation else { return [] }
        let started = CFAbsoluteTimeGetCurrent()
        defer {
            let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
            model.lastRenderMs = ms
            model.lastRenderMessageCount = conversation.messages.count
            model.lastRenderStepGroupCount = conversation.stepGroups.count
            conversation.openTrace?.recordProjection(ms: ms)
        }

        let compact = !model.showToolProcess
        let rawMessages = conversation.messages
        let mergedMessages = compact ? ConnectionModel.mergeByTurn(rawMessages) : rawMessages
        model.lastRawMessageCount = rawMessages.count
        model.lastMergedMessageCount = mergedMessages.count
        model.lastTurnParsedCount = rawMessages.filter { $0.turn != nil }.count

        let recentFullIds: Set<String> = {
            guard compact else { return [] }
            let sorted = mergedMessages.sorted { lhs, rhs in
                let l = model.displaySortKey(for: lhs)
                let r = model.displaySortKey(for: rhs)
                if l != r { return l > r }
                return lhs.sequence > rhs.sequence
            }
            return Set(sorted.prefix(Self.fullRenderRecentCount).map(\.id))
        }()

        var byID: [String: TimelineEntry] = [:]
        var keys: [TimelineSortKey] = []

        for message in mergedMessages {
            let entry = TimelineEntry(
                id: message.id,
                sortKey: model.displaySortKey(for: message),
                sequence: message.sequence,
                message: message,
                group: nil,
                failure: nil
            )
            byID[entry.id] = entry
            keys.append(TimelineSortKey(
                id: entry.id,
                sortKey: entry.sortKey,
                sequence: entry.sequence,
                isMessage: true,
                isPending: message.isPending,
                localOrder: message.localOrder
            ))
        }

        if !compact {
            for group in conversation.stepGroups {
                let entry = TimelineEntry(
                    id: group.id,
                    sortKey: group.sequence,
                    sequence: group.sequence,
                    message: nil,
                    group: group,
                    failure: nil
                )
                byID[entry.id] = entry
                keys.append(TimelineSortKey(
                    id: entry.id,
                    sortKey: entry.sortKey,
                    sequence: entry.sequence,
                    isMessage: false
                ))
            }
        }

        for failure in conversation.turnFailures {
            let entry = TimelineEntry(
                id: failure.id,
                sortKey: failure.sequence,
                sequence: failure.sequence,
                message: nil,
                group: nil,
                failure: failure
            )
            byID[entry.id] = entry
            keys.append(TimelineSortKey(
                id: entry.id,
                sortKey: entry.sortKey,
                sequence: entry.sequence,
                isMessage: false
            ))
        }

        let ordered = TimelineAssembly.ordered(keys).compactMap { byID[$0.id] }
        var rows: [TimelineRowItem] = []
        rows.reserveCapacity(ordered.count + 1)

        if conversation.isLoadingOlder || conversation.historyLoadFailed {
            var hasher = Hasher()
            hasher.combine(conversation.isLoadingOlder)
            hasher.combine(conversation.historyLoadFailed)
            rows.append(TimelineRowItem(
                id: "timeline-top-status",
                kind: .headerStatus(
                    isLoadingOlder: conversation.isLoadingOlder,
                    historyLoadFailed: conversation.historyLoadFailed
                ),
                topGap: 0,
                renderDigest: hasher.finalize()
            ))
        }

        let selectingId = conversation.selectingMessageId
        for (index, entry) in ordered.enumerated() {
            let topGap: CGFloat = index == 0 ? 0 : Self.messageSpacing(previous: ordered[index - 1], current: entry)
            if let message = entry.message {
                let isCompactMsg = compact && !recentFullIds.contains(message.id)
                let digest = Self.messageDigest(
                    message,
                    isCompact: isCompactMsg,
                    isSelecting: selectingId == message.id,
                    conversation: conversation,
                    topGap: topGap
                )
                rows.append(TimelineRowItem(
                    id: entry.id,
                    kind: .message(message, isCompact: isCompactMsg),
                    topGap: topGap,
                    renderDigest: digest
                ))
            } else if let group = entry.group {
                let expanded = expandedGroupIDs.contains(group.id)
                let loading = loadingGroupIDs.contains(group.id)
                let digest = Self.groupDigest(group, expanded: expanded, loading: loading, topGap: topGap)
                rows.append(TimelineRowItem(
                    id: entry.id,
                    kind: .group(group, expanded: expanded, loading: loading),
                    topGap: topGap,
                    renderDigest: digest
                ))
            } else if let failure = entry.failure {
                var hasher = Hasher()
                hasher.combine(failure)
                hasher.combine(Int(topGap))
                rows.append(TimelineRowItem(
                    id: entry.id,
                    kind: .failure(failure),
                    topGap: topGap,
                    renderDigest: hasher.finalize()
                ))
            }
        }

        // 实时流式输出气泡：挂在时间线最末尾（倒置表索引 0），仅刷新这一行 Cell。
        if !conversation.streamingText.isEmpty {
            let streamMsg = PocketMessage(
                streamingAttemptId: conversation.streamingAttemptId ?? "live",
                text: conversation.streamingText,
                turn: conversation.streamingTurn
            )
            let streamEntry = TimelineEntry(
                id: streamMsg.id,
                sortKey: streamMsg.sequence,
                sequence: streamMsg.sequence,
                message: streamMsg,
                group: nil,
                failure: nil
            )
            let topGap: CGFloat = ordered.last.map { Self.messageSpacing(previous: $0, current: streamEntry) } ?? 0
            let digest = Self.messageDigest(
                streamMsg,
                isCompact: false,
                isSelecting: false,
                conversation: conversation,
                topGap: topGap
            )
            rows.append(TimelineRowItem(
                id: streamMsg.id,
                kind: .message(streamMsg, isCompact: false),
                topGap: topGap,
                renderDigest: digest
            ))
        }
        return rows
    }

    private static func messageDigest(
        _ message: PocketMessage,
        isCompact: Bool,
        isSelecting: Bool,
        conversation: ConversationState,
        topGap: CGFloat
    ) -> Int {
        var hasher = Hasher()
        hasher.combine(message.id)
        hasher.combine(message.text)
        hasher.combine(message.isUser)
        hasher.combine(message.isPending)
        hasher.combine(message.images.count)
        hasher.combine(message.localImages.count)
        hasher.combine(isCompact)
        hasher.combine(isSelecting)
        hasher.combine(Int(topGap))
        if let rpcId = message.rpcId {
            hasher.combine(conversation.ackedRpcIds.contains(rpcId))
            hasher.combine(conversation.failedRpcIds.contains(rpcId))
            hasher.combine(conversation.queuedRpcIds.contains(rpcId))
            hasher.combine(conversation.steeredRpcIds.contains(rpcId))
        }
        return hasher.finalize()
    }

    private static func groupDigest(
        _ group: PocketStepGroup,
        expanded: Bool,
        loading: Bool,
        topGap: CGFloat
    ) -> Int {
        var hasher = Hasher()
        hasher.combine(group.id)
        hasher.combine(expanded)
        hasher.combine(loading)
        hasher.combine(Int(topGap))
        hasher.combine(group.steps.count)
        for step in group.steps {
            hasher.combine(step.id)
            hasher.combine(step.finished)
            hasher.combine(step.isError)
            hasher.combine(step.detailsLoaded)
            hasher.combine(step.resultText.count)
        }
        return hasher.finalize()
    }

    static func messageSpacing(previous: TimelineEntry, current: TimelineEntry) -> CGFloat {
        CGFloat(TimelineSpacing.between(
            previousIsGroup: previous.group != nil || previous.failure != nil,
            currentIsGroup: current.group != nil || current.failure != nil,
            previousIsUser: previous.message?.isUser,
            currentIsUser: current.message?.isUser
        ))
    }

    var canSend: Bool {
        guard !model.isSending else { return false }
        return !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !model.draftImages.isEmpty
    }
}
