// ConnectedView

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


struct ConnectedView: View {
    @Bindable var model: ConnectionModel
    @AppStorage("dsh-pocket.session-list-mode") private var sessionListModeRaw = SessionListMode.grouped.rawValue
    /// 连接报错是否展开：默认收起，只占一行。
    @State private var showsErrorDetail = false
    @AppStorage("dsh-pocket.collapsed-groups") private var collapsedGroupsRaw = ""
    @State private var renamingSession: PocketSession?
    @State private var didAutoOpen = false
    @State private var searchText = ""
    @State private var isSearching = false
    @State private var showsWorkspacePicker = false
    /// 记忆是否开启：决定长按菜单里是否出现「生成记忆」。
    @State private var memoryEnabled = false
    /// 记忆 tab 是否显示；关闭时不显示长按菜单里的记忆入口。
    @AppStorage("dsh-pocket.show-memory-tab") private var showMemoryTab = false
    /// 正在为哪个会话生成记忆（nil 表示没有弹窗）。
    @State private var generatingSession: PocketSession?
    /// 正在拖动的工作区分组 id（cwd 路径）；nil 表示没在拖。
    @State private var showsWorkspaceReorder = false
    @State private var reorderOptions: [PocketWorkspace] = []
    @State private var workspaceOptions: [PocketWorkspace] = []
    @State private var isLoadingWorkspaces = false
    @State private var defaultWorkspaceId = ""
    /// 上次用过的工区：跨启动记住，选择器默认停在这里。
    @AppStorage("dsh-pocket.lastWorkspaceId") private var lastWorkspaceId = ""
    @FocusState private var searchFocused: Bool
#if DEBUG
    private var hideDemoBanner: Bool { DebugLaunch.hideDemoBanner }
#else
    private var hideDemoBanner: Bool { false }
#endif

    private var collapsedGroupIDs: Set<String> {
        Set(collapsedGroupsRaw.split(separator: ",").map(String.init))
    }

    private func isCollapsed(_ id: String) -> Bool {
        collapsedGroupIDs.contains(id)
    }

    /// 记忆总开关是 host 状态：长按菜单只在开启时出现「生成记忆」。
    private func refreshMemoryEnabled() async {
        guard FeatureFlags.memory, let client = try? model.rpcClient else {
            memoryEnabled = false
            return
        }
        memoryEnabled = (try? await client.memory())?.enabled ?? false
    }

    private func toggleGroup(_ id: String) {
        var ids = collapsedGroupIDs
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        collapsedGroupsRaw = ids.sorted().joined(separator: ",")
    }

    /// 归档撤销条：系统材质 + 3 秒自动消失（Apple 临时提示的常见做法）。
    private var archiveUndoBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "archivebox.fill")
                .font(.subheadline)
                .foregroundStyle(PocketChrome.brandText)
            Text(L10n.t("会话已归档"))
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer(minLength: 16)
            Button(L10n.t("撤销")) {
                Task { await model.undoArchive() }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(PocketChrome.brandText)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.06), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.10), radius: 14, y: 6)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .task(id: model.lastArchivedSession?.sessionId) {
            guard let id = model.lastArchivedSession?.sessionId else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled,
                  model.lastArchivedSession?.sessionId == id else { return }
            withAnimation(PocketMotion.animation(.easeOut(duration: 0.2))) { model.dismissArchiveUndo() }
        }
    }

    /// 按设置切换：工作区分组 / 单一时间线。
    private var displayGroups: [ConnectionModel.SessionGroup] {
        if sessionListModeRaw == SessionListMode.timeline.rawValue {
            return [ConnectionModel.SessionGroup(id: "__timeline__", title: "",
                                                 sessions: model.displaySessions, isPinned: false)]
        }
        return model.sessionGroups
    }

    /// 搜索词只筛标题，不跳过分组；整组没命中就整组不显示。
    private var filteredGroups: [ConnectionModel.SessionGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return displayGroups }
        return displayGroups.compactMap { group in
            let hits = group.sessions.filter { $0.displayTitle.localizedCaseInsensitiveContains(query) }
            guard !hits.isEmpty else { return nil }
            return ConnectionModel.SessionGroup(id: group.id, title: group.title,
                                                sessions: hits, isPinned: group.isPinned)
        }
    }

    /// 顶部折叠搜索条：点右上角放大镜展开，输入即筛，点「取消」清空并收起。
    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.subheadline).foregroundStyle(.secondary)
                TextField(L10n.t("搜索会话"), text: $searchText)
                    .layoutDebug("S9", text: LayoutDebug.font(.body))
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("session-search-field")
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.subheadline).foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("清除"))
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(minHeight: 36)
            .pocketSystemGlassField(cornerRadius: 18)
            Button(L10n.t("取消")) { closeSearch() }
                .font(.subheadline)
                .foregroundStyle(PocketChrome.brandText)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.bar)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private func openSearch() {
        withAnimation(PocketMotion.animation(.snappy(duration: 0.22))) { isSearching = true }
        Task { @MainActor in searchFocused = true }
    }

    private func closeSearch() {
        searchFocused = false
        withAnimation(PocketMotion.animation(.snappy(duration: 0.2))) { searchText = ""; isSearching = false }
    }

    /// 会话行副标题：状态优先，空闲时显示「最后一次对话的时间」。
    ///
    /// 原来空闲会话统一显示「对话记录」——每一行都是这四个字，等于没有信息。
    /// 用最后活动时间，扫一眼就能区分「今天聊的」和「上个月聊的」。
    /// 时间戳是毫秒（DSH 的 updatedAt），老会话缺失时退回原表。
    private func sessionSubtitle(_ session: PocketSession, finishedAwaiting: Bool, needsApproval: Bool = false) -> String {
        if needsApproval { return L10n.t("等待授权") }
        if finishedAwaiting { return L10n.t("已完成，等待你的回复") }
        if session.running { return L10n.t("正在运行") }
        let label = SessionTimestampLabel.make(
            lastActivityMilliseconds: session.updatedAt,
            todayLabel: L10n.t("今天"),
            yesterdayLabel: L10n.t("昨天"))
        return label.isEmpty ? L10n.t("对话记录") : label
    }

    var body: some View {
        VStack(spacing: 0) {
        List {
            if model.isDemoMode && !hideDemoBanner {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "play.circle").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.t("演示模式")).font(.footnote.weight(.semibold))
                            Text(L10n.t("示例数据，未连接电脑")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L10n.t("退出")) { model.exitDemoMode() }.font(.footnote)
                    }
                }
            }
            if let error = model.connection.errorMessage {
                Section {
                    // 报错默认只占一行：完整文案常有 40–70 字，铺开会在首屏吃掉三四行，
                    // 把会话列表挤到看不见。点一下就地展开，动作（重试/重新选地址）也放展开区——
                    // 折叠态只回答「出了什么事」，不塞两个小按钮进同一行。
                    Button {
                        withAnimation(.snappy(duration: 0.18)) { showsErrorDetail.toggle() }
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(.red)
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .lineLimit(showsErrorDetail ? nil : 1)
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                            Image(systemName: showsErrorDetail ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("connection-error-row")
                    if showsErrorDetail {
                        HStack(spacing: 16) {
                            Button(L10n.t("重试")) {
                                Task { await model.loadSessions() }
                            }
                            if model.connection.addressNeedsRescan {
                                Button(L10n.t("重新选择连接地址")) { model.disconnect() }
                            }
                        }
                        .font(.footnote.weight(.semibold))
                    }
                }
            }
            if model.sessionStore.sessions.isEmpty && !model.sessionStore.isLoadingSessions {
                ContentUnavailableView(L10n.t("还没有会话"), systemImage: "bubble.left.and.bubble.right", description: Text(L10n.t("创建会话后即可开始对话。")))
                    .layoutDebug("S10")
                    .listRowSeparator(.hidden)
            } else if filteredGroups.isEmpty && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView(L10n.t("没有匹配的会话"), systemImage: "magnifyingglass", description: Text(L10n.t("换个词再搜。")))
                    .layoutDebug("S10")
                    .listRowSeparator(.hidden)
            }
            ForEach(filteredGroups) { group in
                if !group.title.isEmpty {
                    // 必须用 Button：onTapGesture 会吃掉 contextMenu 的长按（实测菜单不弹）。
                    // 拖动已改为面板方案，不需要再为 drag 让路。
                    Button {
                        toggleGroup(group.id)
                    } label: {
                        HStack(spacing: 6) {
                            Text(group.title)
                                // 使用 .footnote（默认 .small 档位下 12pt），低于会话标题（.body 15pt），避免主次倒挂。
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .textCase(nil)
                                .layoutDebug("S3", text: LayoutDebug.font(.footnote))
                            if isCollapsed(group.id) {
                                Text("\(group.sessions.count)")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .layoutDebug("S5", text: LayoutDebug.font(.caption2))
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(isCollapsed(group.id) ? -90 : 0))
                                .layoutDebug("S4", text: LayoutDebug.font(.caption2))
                        }
                        .contentShape(Rectangle())
                        .layoutDebug("S1", text: LayoutDebug.font(.caption))
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 2, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    // 长按分组标题拖动调整工作区顺序。置顶组与「其他会话」不是工作区，不参与。
                    // 长按分组头 → 调整顺序（不用直接拖：List 行内的 drag/drop 与 tap/滚动冲突，实测不可用）。
                    .contextMenu {
                        if isWorkspaceGroup(group) {
                            Button {
                                openWorkspaceReorder()
                            } label: {
                                Label(L10n.t("调整工作区顺序"), systemImage: "arrow.up.arrow.down")
                            }
                        }
                    }
                }
                if !isCollapsed(group.id) {
                ForEach(group.sessions) { session in
                let finishedAwaiting = model.finishedAwaitingSessionIds.contains(session.sessionId)
                let needsApproval = model.approvalInbox.hasPending(forSessionId: session.sessionId)
                let isPinned = model.sessionStore.pinnedSessionIds.contains(session.sessionId)
                Button {
                    // 同步预激活会话状态再推页，确保首帧即有缓存内容、彻底消灭首帧白屏。
                    model.open(session)
                    model.sessionStore.navigationPath.append(session)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: needsApproval ? "exclamationmark.shield.fill" : (session.running ? "ellipsis.bubble.fill" : (finishedAwaiting ? "bell.badge.fill" : "bubble.left")))
                            .font(.body)
                            .foregroundStyle(needsApproval ? .orange : (session.running ? .green : (finishedAwaiting ? .red : .secondary)))
                            .frame(width: PocketChrome.listIconSize, height: PocketChrome.listIconSize)
                            .background((needsApproval ? Color.orange.opacity(0.14) : Color.secondary.opacity(0.10)),
                                        in: RoundedRectangle(cornerRadius: PocketChrome.listIconRadius, style: .continuous))
                            .layoutDebug("S2")
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Text(session.displayTitle).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                                    .layoutDebug("S7", text: LayoutDebug.font(.body))
                                if isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.caption2)
                                        .foregroundStyle(PocketChrome.brandText)
                                        .accessibilityLabel(L10n.t("已置顶"))
                                }
                            }
                            Text(sessionSubtitle(session, finishedAwaiting: finishedAwaiting, needsApproval: needsApproval))
                                .font(.footnote)
                                .layoutDebug("S8", text: LayoutDebug.font(.footnote))
                                .foregroundStyle(needsApproval ? Color.orange : (finishedAwaiting ? Color.red : .secondary))
                                .lineLimit(1)
                        }
                        Spacer()
                        if needsApproval {
                            Circle().fill(.orange).frame(width: 7, height: 7)
                        } else if session.running {
                            Circle().fill(.green).frame(width: 7, height: 7)
                        } else if finishedAwaiting {
                            Circle().fill(.red).frame(width: 7, height: 7)
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                    // S6 = 会话行整体。
                    .layoutDebug("S6", gap: "上下 8pt", text: LayoutDebug.font(.body))
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                .listRowBackground(isPinned ? PocketTheme.pinnedRowBackground : Color.clear)
                // 整行读成一句：标题 + 状态（+ 置顶）。红绿点只是视觉，状态必须有文字。
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(AccessibilityLabels.sessionRow(
                    title: session.displayTitle,
                    status: sessionSubtitle(session, finishedAwaiting: finishedAwaiting, needsApproval: needsApproval),
                    isPinned: isPinned
                ))
                .contextMenu {
                    if FeatureFlags.memory && memoryEnabled && showMemoryTab {
                        Button {
                            generatingSession = session
                        } label: {
                            Label(L10n.t("生成记忆"), systemImage: "brain")
                        }
                        Divider()
                    }
                    Button {
                        Task { await model.togglePin(session) }
                    } label: {
                        Label(model.sessionStore.pinnedSessionIds.contains(session.sessionId) ? L10n.t("取消置顶") : L10n.t("置顶"),
                              systemImage: model.sessionStore.pinnedSessionIds.contains(session.sessionId) ? "pin.slash" : "pin")
                    }
                    Button {
                        // 等 contextMenu 收起再弹 sheet，避免转场叠加。
                        let target = session
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(300))
                            renamingSession = target
                        }
                    } label: {
                        Label(L10n.t("重命名"), systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        Task { await model.archive(session) }
                    } label: {
                        Label(L10n.t("归档"), systemImage: "archivebox")
                    }
                }
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button {
                        Task { await model.togglePin(session) }
                    } label: {
                        Label(model.sessionStore.pinnedSessionIds.contains(session.sessionId) ? L10n.t("取消置顶") : L10n.t("置顶"),
                              systemImage: "pin")
                    }
                    .tint(PocketTheme.brand)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        Task { await model.archive(session) }
                    } label: {
                        Label(L10n.t("归档"), systemImage: "archivebox")
                    }
                }
                }
                }
            }
        }
        .listStyle(.plain)
        .contentMargins(.bottom, PocketTabChromeMetrics.listBottomPadding, for: .scrollContent)
        .clipped()
        .overlay { if model.sessionStore.isLoadingSessions { ProgressView() } }
        .overlay(alignment: .bottom) {
            if model.lastArchivedSession != nil {
                archiveUndoBanner
            }
        }
        .refreshable { await model.loadSessions() }
        // 与设置 Tab 保持一致：让 List 严格终止在底栏上方，分割线与悬浮玻璃 TabBar 之间留出呼吸缓冲。
        VStack(spacing: 0) {
            Divider().opacity(0.55)
            Color.clear.frame(height: PocketTabChromeMetrics.tabBarTopCushion)
        }
        .frame(maxWidth: .infinity)
        .background(.bar, ignoresSafeAreaEdges: .bottom)
        }
        // 报错被下一条覆盖时回到收起态：旧文案的展开状态会让人误读成「新错误已展开」。
        .onChange(of: model.connection.errorMessage) { _, _ in showsErrorDetail = false }
        .safeAreaInset(edge: .top, spacing: 0) {
            if isSearching {
                searchBar
            }
        }
        // 搜索框不在 List 内部，scrollDismissesKeyboard 管不到；
        // 改听 List 自己的滚动阶段：一开滚就收键盘。
        .pocketScrollPhaseChange { phase in
            guard searchFocused, phase != .idle else { return }
            searchFocused = false
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                // 截图模式不显示「退出演示」——那是调试入口，不该进宣传图。
                if model.isDemoMode, !DebugLaunch.storeShots {
                    Button { model.exitDemoMode() } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(L10n.t("退出演示模式"))
                }
            }
            // 显式指定 SF Pro（无衬线）而不是靠继承：换语言/换系统字号后
            // 导航标题的默认样式会变，品牌标题要保持一致。
            ToolbarItem(placement: .principal) {
                Text("DSH Pocket")
                    .font(.system(size: PocketTabChromeMetrics.navTitleSize, weight: .semibold, design: .default))
                    .tracking(PocketTabChromeMetrics.navTitleTracking)
                    .accessibilityAddTraits(.isHeader)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                // 插件入口已移至「设置」；右上角留「搜索会话」+「新建会话」。
                Button {
                    if isSearching {
                        closeSearch()
                    } else {
                        openSearch()
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel(L10n.t("搜索会话"))
                .accessibilityIdentifier("session-search-button")
                Button { openWorkspacePicker() } label: {
                    Image(systemName: "plus")
                        .font(.headline.weight(.semibold))
                }
                .pocketSystemGlassButton()
                .accessibilityLabel(L10n.t("新建会话"))
            }
        }
        .sheet(isPresented: $showsWorkspacePicker) {
            WorkspacePickerSheet(
                model: model,
                workspaces: WorkspaceParsing.orderedForPicker(workspaceOptions, defaultId: defaultWorkspaceId),
                preselectedId: selectedWorkspaceIdForPicker,
                isLoading: isLoadingWorkspaces,
                onCancel: { showsWorkspacePicker = false },
                onCreate: { chosen in
                    showsWorkspacePicker = false
                    if let chosen { lastWorkspaceId = chosen }
                    Task { await model.createSession(in: chosen) }
                }
            )
        }
        .sheet(isPresented: $showsWorkspaceReorder) {
            WorkspaceReorderSheet(
                workspaces: reorderOptions,
                onMove: { fromId, beforeId in
                    Task { await model.moveWorkspace(fromId, before: beforeId) }
                },
                onClose: { showsWorkspaceReorder = false }
            )
        }
        // 品牌名，不翻译：进本地化表反而会让各语言显示不同名字。
        .navigationTitle("DSH Pocket")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $renamingSession) { session in
            RenameSessionSheet(
                originalTitle: session.displayTitle,
                onSave: { newTitle in
                    renamingSession = nil
                    Task { await model.rename(session, to: newTitle) }
                },
                onCancel: { renamingSession = nil }
            )
        }
        .sheet(item: $generatingSession) { session in
            MemoryGenerateSheet(session: session, model: model)
        }
        .task { await refreshMemoryEnabled() }
        .onAppear { Task { await refreshMemoryEnabled() } }

        .navigationDestination(for: PocketSession.self) { session in
            ConversationView(model: model, session: session)
                // onAppear 在部分 iOS 版本上不会对同一目的地类型重复触发，
                // 用 task(id:) 确保进入/切换会话时一定重新打开对应会话。
                .task(id: session.sessionId) {
                    // 可见会话由模型的 open() 维护，视图不再直接写。
                    model.open(session)
                }
                .onAppear { ConversationViewLifetime.liveCount += 1 }
                .onDisappear {
                    ConversationViewLifetime.liveCount = max(0, ConversationViewLifetime.liveCount - 1)
                    TextSelectionDismisser.clear()
                    model.leave(session)
                }
        }
        .task {
            await model.loadSessions(silently: !model.sessionStore.sessions.isEmpty)
            // 预加载工作区：等列表出来后再拉，不挡首屏。
            // 连接刚就绪时首次握手容易失败，这里赶在用户点开设置/新建之前先试一次，
            // 失败也无所谓——打开面板时还会再试。
            if model.workspaces.isEmpty {
                _ = await model.loadWorkspaces()
            }
#if DEBUG
            if !didAutoOpen, let id = DebugLaunch.sessionId,
               let session = model.sessionStore.sessions.first(where: { $0.sessionId == id }) {
                didAutoOpen = true
                model.open(session)
                model.sessionStore.navigationPath = [session]
            }
#endif
        }
    }

    /// 打开排序面板：按会话列表当前的分组顺序传入，用户看到的就是现在的样子。
    private func openWorkspaceReorder() {
        let orderedPaths = filteredGroups.filter { !$0.isPinned }.map(\.id)
        let byPath = Dictionary(model.workspaces.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        reorderOptions = orderedPaths.compactMap { byPath[$0] } + model.workspaces.filter { !orderedPaths.contains($0.path) }
        showsWorkspaceReorder = true
    }

    /// 点 + ：先读工作区再弹选择器；读列表失败不阻断，允许直接创建到默认工作区。
    private func openWorkspacePicker() {
        showsWorkspacePicker = true
        isLoadingWorkspaces = true
        workspaceOptions = []
        Task {
            let list = await model.loadWorkspaces()
            let fallbackDefault = await model.defaultWorkspaceId()
            await MainActor.run {
                workspaceOptions = list
                defaultWorkspaceId = fallbackDefault ?? ""
                isLoadingWorkspaces = false
            }
        }
    }

    /// 选择器默认勾选排序后第一项（`orderedForPicker` 保证默认工作区在首位，避免依赖独立 RPC）。
    private var selectedWorkspaceIdForPicker: String? {
        WorkspaceParsing.orderedForPicker(workspaceOptions, defaultId: defaultWorkspaceId).first?.workspaceId
    }

    /// 该分组是不是一个真实工作区（置顶组和「其他会话」不是）。
    private func isWorkspaceGroup(_ group: ConnectionModel.SessionGroup) -> Bool {
        !group.isPinned && group.id != SessionGrouping.otherGroupId && model.workspaces.contains { $0.path == group.id }
    }

    /// 把一个工作区拖到另一个工作区之前（将分组 cwd 路径映射为 workspaceId）。
    private func handleWorkspaceDrop(from: String, to: String) {
        guard from != to,
              let fromWorkspace = model.workspaces.first(where: { $0.path == from }),
              let toWorkspace = model.workspaces.first(where: { $0.path == to }) else { return }
        Task { await model.moveWorkspace(fromWorkspace.workspaceId, before: toWorkspace.workspaceId) }
    }
}
