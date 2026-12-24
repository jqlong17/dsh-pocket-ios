// ConversationView

import SwiftUI
import StoreKit
import DSHKit
import Observation
import PhotosUI
import UIKit


struct ConversationView: View {
    @Bindable var model: ConnectionModel
    let session: PocketSession
    /// 是否停在底部（followsLatest）：在底部才自动跟随新消息，否则只累计未读。
    @State private var isAtBottom = true
    /// 离开底部时的最后一条已确认序号。之后到达的助手回复才算未读。
    @State private var unreadSinceSequence: Int?
    /// 上一次已经播报过的未读数，避免同一条回复反复念。
    @State private var announcedUnread = 0
    /// 「回到底部」按钮的显示状态：延迟出现，避免轻微滚动期间闪烁。
    @State private var scrollButtonVisible = false
    @State private var scrollButtonTask: Task<Void, Never>?
    /// 是否仍「跟随最新」：用户主动上滑后置 false；回到底部/点箭头后置 true。
    @State private var followsLatest = true
    /// 手指正在拖动列表。拖动期间一律不自动贴底。
    @State private var userDragging = false
    /// 用户这次会话里是否上滑过（用于加载更早历史与防自动贴底）。
    @State private var hasSwipedUp = false
    /// 分页加载冷却，避免滚动到顶部时连续翻页。
    @State private var olderCooldownUntil = Date.distantPast
    /// 倒置列表滚动指令计数（传给 InvertedTimelineView 精确触发）。
    @State private var localScrollToBottomTick = 0
    @State private var localScrollToTopTick = 0
    @State private var scrollTargetRowID: String?
    @State private var scrollTargetTick = 0

    @State private var didAutoSend = false
    @State var expandedGroupIDs: Set<String> = []
    @State var loadingGroupIDs: Set<String> = []
    @State private var showingJobs = false
    @State private var showingCamera = false
    @State private var showingPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @FocusState private var composerFocused: Bool
    @State private var copiedToast: String?
    @State var activeLinkURL: URL?
    /// 本地 Markdown 文件链接点开后要预览的文件（2026-12-24）。
    @State private var previewMarkdownFile: MarkdownFilePreviewRequest?
    @State var previewImageGallery: MessageImageGalleryPresentation?
    @State private var showingModelPicker = false
    @Environment(\.requestReview) private var requestReview

    private var unreadReplies: Int {
        guard let mark = unreadSinceSequence else { return 0 }
        let msgs = boundConversation?.messages ?? []
        return UnreadCounter.replies(after: mark, messages: msgs.map {
            (isUser: $0.isUser, isPending: $0.isPending, sequence: $0.sequence)
        })
    }

    private func showCopied(_ message: String = L10n.t("已复制")) {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation(PocketMotion.animation(.easeOut(duration: 0.2))) {
            copiedToast = message
        }
    }

    var body: some View {
        let rows = buildTimelineRows()
        let conversation = boundConversation
        let isLoading = conversation?.isLoadingConversation ?? false
        let hasMessages = !(conversation?.messages.isEmpty ?? true)
        let historyFailed = conversation?.historyLoadFailed ?? false
        let showsEmptyHint = rows.isEmpty && !isLoading && isSwitchedToSession && !historyFailed

        ZStack {
            InvertedTimelineView(
                contextId: session.sessionId,
                rows: rows,
                scrollToBottomTick: localScrollToBottomTick,
                scrollToTopTick: localScrollToTopTick,
                scrollTargetRowID: scrollTargetRowID,
                scrollTargetTick: scrollTargetTick,
                bottomThreshold: ScrollFollowPolicy.bottomThreshold,
                callbacks: timelineCallbacks
            ) { row, containerWidth in
                timelineRowView(item: row, containerWidth: containerWidth)
            }
            .ignoresSafeArea(.container, edges: [])

            // 独立加载/空态浮层：仅对浮层本身淡出，绝不对时间线做过渡动画（同 fish-pocket）。
            if isLoading && rows.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            } else if showsEmptyHint {
                VStack(spacing: 14) {
                    PobAvatarView(mood: .happy, style: .creamBrandBadge, size: 54, cornerRadius: 14)
                    Text(L10n.t("开始对话"))
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(L10n.t("发送第一条消息。"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            }
        }
        // 顶部状态与错误提示全部走悬浮层（参考 element-x-ios .topBanners），永不挤动消息列表高度。
        .overlay(alignment: .top) {
            ConversationStatusBanner(model: model)
        }
        .overlay(alignment: .bottomTrailing) {
            backToBottomOverlay(hasRows: !rows.isEmpty)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                ConversationActivityBar(model: model)
                inputBar
            }
        }
        .navigationTitle(model.currentConversationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ConversationMoreMenu(
                    model: model,
                    showingModelPicker: $showingModelPicker,
                    onCopied: { _ in showCopied() },
                    onShowJobs: { showingJobs = true }
                )
            }
        }
        .overlay(alignment: .top) {
            if let copiedToast {
                Text(copiedToast)
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(.quaternary, lineWidth: 0.5))
                    .padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .task(id: copiedToast) {
            guard copiedToast != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            withAnimation(PocketMotion.animation(.easeOut(duration: 0.2))) {
                copiedToast = nil
            }
        }
        .onChange(of: model.outbox.focusComposerTick) { _, _ in
#if DEBUG
            if DebugLaunch.noFocus { return }
#endif
            composerFocused = true
        }
        .onChange(of: model.scrollToBottomTick) { _, _ in
            guard !hasSwipedUp, !userDragging else { return }
            localScrollToBottomTick &+= 1
        }
        .onChange(of: boundConversation?.messages.count ?? 0) { oldCount, newCount in
            guard newCount != oldCount else { return }
            if userDragging || !followsLatest {
                if unreadReplies > announcedUnread {
                    AccessibilityAnnouncer.announce(
                        AccessibilityLabels.newReplyAnnouncement(unreadReplies: unreadReplies)
                    )
                    announcedUnread = unreadReplies
                }
                if !userDragging,
                   UnreadBadgePolicy.shouldShowBadge(assistantReplies: unreadReplies),
                   !scrollButtonVisible {
                    withAnimation(PocketMotion.animation(.easeOut(duration: 0.18))) {
                        scrollButtonVisible = true
                    }
                }
                return
            }
            // 倒置表天然锚定在底部（offset.y = 0），仅在发新消息未贴底时补一次瞬时回底。
            if !isAtBottom {
                localScrollToBottomTick &+= 1
            }
        }
        .onChange(of: model.olderLoadTick) { _, _ in
            olderCooldownUntil = Date().addingTimeInterval(1.5)
            let added = boundConversation?.olderLoadLastAdded ?? 0
            guard ScrollFollowPolicy.shouldAnchorAfterOlderLoad(
                addedCount: added,
                hasSwipedUp: hasSwipedUp,
                followsLatest: followsLatest
            ), let anchor = model.olderAnchorID else { return }
            scrollTargetRowID = anchor
            scrollTargetTick &+= 1
        }
#if DEBUG
        .onChange(of: model.stepGroups.count) { _, _ in
            if DebugLaunch.expandSteps {
                expandedGroupIDs = Set(model.stepGroups.map(\.id))
            }
        }
#endif
        .sheet(isPresented: $showingJobs) {
            JobsSheet(model: model)
        }
        .sheet(isPresented: $showingCamera) {
            CameraPicker { image in model.addDraftImage(image) }.ignoresSafeArea()
        }
        .photosPicker(
            isPresented: $showingPhotoPicker,
            selection: $photoItems,
            maxSelectionCount: 9,
            selectionBehavior: .ordered,
            matching: .images,
            photoLibrary: .shared()
        )
        .sheet(isPresented: $showingModelPicker) {
            ModelPickerSheet(model: model)
        }
        .messageLinkActions(activeURL: $activeLinkURL) { toast in
            showCopied(toast)
        }
        .sheet(item: $previewMarkdownFile) { file in
            MarkdownFilePreviewSheet(file: file, model: model)
        }
        .fullScreenCover(item: $previewImageGallery) { gallery in
            FullscreenImageViewer(entries: gallery.entries, startIndex: gallery.startIndex)
        }
        .onChange(of: model.reviewPromptCandidateTick) { _, _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.2))
                guard !Task.isCancelled else { return }
                let isComposing = composerFocused
                    || !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !model.draftImages.isEmpty
                let hasError = model.connection.errorMessage != nil
                    || model.conversationError != nil
                    || !(boundConversation?.turnFailures.isEmpty ?? true)
                if ReviewPromptStore.shared.consumeIfEligible(
                    isDemoMode: model.demo.isDemoMode,
                    hasActiveError: hasError,
                    isComposing: isComposing
                ) {
                    requestReview()
                }
            }
        }
        .task {
            if model.modelGroups.isEmpty { await model.loadModelCatalog() }
            await model.loadBusyEnterPreference()
        }
        .onAppear {
            olderCooldownUntil = Date().addingTimeInterval(1.2)
            model.diagnostics.frameMonitor.start()
            boundConversation?.openTrace?.markFirstAppear()
            if hasMessages {
                boundConversation?.openTrace?.markFirstContent()
            }
#if DEBUG
            runDebugAppearActions()
#endif
        }
        .onDisappear {
            model.diagnostics.frameMonitor.stop()
            scrollButtonTask?.cancel()
            composerFocused = false
            TextSelectionDismisser.clear()
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        model.addDraftImage(image)
                    }
                }
                photoItems = []
            }
        }
        .task {
#if DEBUG
            await runDebugDemoTasks()
#endif
        }
    }

    private var timelineCallbacks: InvertedTimelineCallbacks {
        InvertedTimelineCallbacks(
            onLongPress: { windowPoint, rowID, rowFrame in
                model.handleMessageLongPress(at: windowPoint, rowID: rowID, rowWindowFrame: rowFrame)
            },
            onTapBackground: {
                composerFocused = false
                TextSelectionDismisser.clear()
            },
            onScrollState: { atBottom, interacting in
                userDragging = interacting
                if interacting && !atBottom {
                    hasSwipedUp = true
                    followsLatest = false
                }
                if atBottom {
                    isAtBottom = true
                    unreadSinceSequence = nil
                    announcedUnread = 0
                    followsLatest = true
                    hasSwipedUp = false
                    scrollButtonTask?.cancel()
                    scrollButtonVisible = false
                } else {
                    isAtBottom = false
                    if unreadSinceSequence == nil {
                        unreadSinceSequence = (boundConversation?.messages ?? [])
                            .filter { !$0.isPending }
                            .map(\.sequence)
                            .max()
                    }
                    if !scrollButtonVisible {
                        scrollButtonTask?.cancel()
                        scrollButtonTask = Task { @MainActor in
                            try? await Task.sleep(for: .seconds(0.25))
                            guard !Task.isCancelled, !isAtBottom else { return }
                            withAnimation(PocketMotion.animation(.easeOut(duration: 0.18))) {
                                scrollButtonVisible = true
                            }
                        }
                    }
                }
            },
            onReachOldestEdge: {
                guard let conversation = boundConversation,
                      !conversation.isLoadingOlder,
                      conversation.hasMoreOlder,
                      !conversation.messages.isEmpty,
                      hasSwipedUp,
                      !followsLatest,
                      Date() >= olderCooldownUntil else { return }
                olderCooldownUntil = Date().addingTimeInterval(1.5)
                model.loadOlderMessages()
            },
            onFirstAppear: {
                boundConversation?.openTrace?.markFirstAppear()
            },
            onSnapshotApplied: { reconfigured, hasContent in
                boundConversation?.openTrace?.recordSnapshotApply(reconfigured: reconfigured)
                if hasContent {
                    boundConversation?.openTrace?.markFirstContent()
                }
                boundConversation?.openTrace?.observeMemory(mb: Int(Diagnostics.memoryFootprintMB().rounded()))
            },
            onProgrammaticScrollToBottom: {
                boundConversation?.openTrace?.recordScrollToBottom()
            }
        )
    }

    func handleMessageLinkTap(_ url: URL, in message: PocketMessage) {
        // 本地 Markdown 文件链接：直接预览，不再只给「复制链接」。
        if let path = MarkdownFileLink.previewPath(for: url, cwd: model.sessionStore.selected?.cwd) {
            previewMarkdownFile = MarkdownFilePreviewRequest(path: path)
            return
        }
        if MarkdownImageDestination.isImageDestination(url.absoluteString),
           let resolved = model.markdownImageURL(for: url.absoluteString) {
            var allURLs = model.messageImageURLs(for: message.text)
            if !allURLs.contains(resolved) {
                allURLs.append(resolved)
            }
            let startIndex = allURLs.firstIndex(of: resolved) ?? 0
            let entries = allURLs.map { target in
                FullscreenEntry(
                    id: ImageSourceKey.remote(target),
                    source: RemoteURLByteSource(url: target),
                    preview: nil
                )
            }
            previewImageGallery = MessageImageGalleryPresentation(entries: entries, startIndex: startIndex)
            return
        }
        activeLinkURL = url
    }

    func handleProcessToggle(_ group: PocketStepGroup) {
        let plan = ProcessTogglePlan.make(
            isExpanded: expandedGroupIDs.contains(group.id),
            needsDetails: group.steps.contains { !$0.detailsLoaded }
        )
        if !plan.followLatest { followsLatest = false }
        if plan.opening {
            expandedGroupIDs.insert(group.id)
            if plan.loadDetails {
                loadingGroupIDs.insert(group.id)
                let target = group
                Task {
                    await model.loadProcessDetails(for: target)
                    loadingGroupIDs.remove(target.id)
                }
            }
        } else if plan.dropDetails {
            expandedGroupIDs.remove(group.id)
            model.dropProcessDetails(for: group)
        }
        if plan.scrollToRowTop {
            scrollTargetRowID = group.id
            scrollTargetTick &+= 1
        }
    }

    @ViewBuilder
    private func backToBottomOverlay(hasRows: Bool) -> some View {
#if DEBUG
        let hideScrollButton = DebugLaunch.hideDemoBanner
#else
        let hideScrollButton = false
#endif
        if scrollButtonVisible,
           UnreadBadgePolicy.shouldShowBadge(assistantReplies: unreadReplies),
           hasRows, !hideScrollButton {
            Button {
                unreadSinceSequence = nil
                isAtBottom = true
                followsLatest = true
                hasSwipedUp = false
                scrollButtonTask?.cancel()
                scrollButtonVisible = false
                localScrollToBottomTick &+= 1
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down")
                        .font(.footnote.weight(.semibold))
                    if let badge = UnreadBadgePolicy.badgeText(for: unreadReplies) {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                    }
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
            .accessibilityLabel(AccessibilityLabels.backToBottom(unreadReplies: unreadReplies))
            .accessibilityIdentifier("back-to-bottom")
            .padding(.trailing, 16)
            .padding(.bottom, 12)
        }
    }

    private var inputBar: some View {
        ComposerBar(
            model: model,
            session: session,
            showingPhotoPicker: $showingPhotoPicker,
            showingCamera: $showingCamera,
            focused: $composerFocused
        )
    }

#if DEBUG
    private func runDebugAppearActions() {
        if DebugLaunch.expandSteps {
            expandedGroupIDs = Set(model.stepGroups.map(\.id))
        }
        if DebugLaunch.sendBurst > 0 {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                for index in 0..<DebugLaunch.sendBurst {
                    while self.model.outbox.isSending {
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    self.model.draft = "连发测试 #\(index + 1)"
                    self.model.sendMessage()
                    try? await Task.sleep(for: .milliseconds(30))
                }
            }
        }
        if DebugLaunch.scrollToTop {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                localScrollToTopTick &+= 1
            }
        }
    }

    private func runDebugDemoTasks() async {
        if DebugLaunch.quoteDemo {
            try? await Task.sleep(for: .seconds(1.5))
            if let target = model.messages.last(where: { !$0.isUser && !$0.isPending }) {
                model.beginQuote(target)
                if DebugLaunch.storeShots {
                    model.draft = LanguageStore.shared.isEnglish
                        ? "Change the button to Copy address, and shorten the pairing note."
                        : "按钮改成「复制地址」，配对说明再短一点。"
                }
            }
        }
        if !didAutoSend, let text = DebugLaunch.sendText {
            didAutoSend = true
            if let path = DebugLaunch.attachPath {
                let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : documents.appendingPathComponent(path)
                if let data = try? Data(contentsOf: url), let image = UIImage(data: data) { model.addDraftImage(image) }
            }
            try? await Task.sleep(for: .seconds(2))
            model.draft = text
            model.sendMessage()
        }
    }
#endif
}
