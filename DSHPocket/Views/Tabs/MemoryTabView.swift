import SwiftUI
import UIKit
import DSHKit

/// 第三个 tab：它记得你什么。
///
/// 只有一根轴：作用域（全局 / 工作区 / 会话）。早先的 about/preference/... 分类
/// 不改变任何行为，已删除。记忆会改写每一轮请求，所以默认关闭。
struct MemoryTabView: View {
    @Bindable var model: ConnectionModel
    /// 关闭态下「去设置开启」：交给 RootView 切到设置 tab。
    var onOpenSettings: () -> Void = {}

    @State private var memory = MemoryModel()
    @State private var showingEditor = false
    @State private var editingEntry: MemoryEntry?
    @State private var initialText = ""
    @State private var pendingDelete: MemoryEntry?
    @State private var copiedPath = false
    @State private var exportFile: ExportFile?
    @State private var isExporting = false
    @State private var exportError: String?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(L10n.t("记忆"))
                // 和设置页保持一致：inline 小标题，不用 large title。
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if memory.enabled {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            Button { exportMemory() } label: {
                                if isExporting {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "square.and.arrow.up")
                                }
                            }
                            .disabled(isExporting || memory.isOffline || memory.isEmpty)
                            .accessibilityLabel(L10n.t("导出记忆"))

                            Button { beginAdd() } label: {
                                Image(systemName: "plus")
                            }
                            .disabled(memory.isOffline)
                            .accessibilityLabel(L10n.t("新增记忆"))
                        }
                    }
                }
                .refreshable { await reload() }
                .task { await reload() }
                // 设置里打开/关闭记忆后切回来，要重新读状态（tab 不会重建）。
                .onAppear { Task { await reload() } }
                .onChange(of: model.connection.isConnected) { _, connected in
                    guard connected else { return }
                    Task { await reload() }
                }
                .sheet(isPresented: $showingEditor) {
                    editorSheet
                }
                .sheet(item: $exportFile) { file in
                    ShareSheet(items: [file.url])
                        .onDisappear { try? FileManager.default.removeItem(at: file.url) }
                }
                .alert(L10n.t("导出失败"), isPresented: Binding(
                    get: { exportError != nil },
                    set: { if !$0 { exportError = nil } }
                )) {
                    Button(L10n.t("好")) { exportError = nil }
                } message: {
                    Text(exportError ?? "")
                }
                .confirmationDialog(
                    L10n.t("删除这条记忆？"),
                    isPresented: Binding(
                        get: { pendingDelete != nil },
                        set: { if !$0 { pendingDelete = nil } }
                    ),
                    presenting: pendingDelete
                ) { entry in
                    Button(L10n.t("删除"), role: .destructive) {
                        Task { _ = await memory.delete(id: entry.id) }
                    }
                    Button(L10n.t("取消"), role: .cancel) {}
                } message: { entry in
                    Text(entry.text)
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if memory.isLoading && !memory.didLoad {
            ProgressView(L10n.t("正在读取记忆…"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !memory.enabled {
            disabledState
        } else if memory.isEmpty {
            emptyState
        } else {
            memoryList
        }
    }

    // MARK: - 未开启

    private var disabledState: some View {
        ScrollView {
            VStack(spacing: 22) {
                ContentUnavailableView {
                    Label(L10n.t("记忆是实验功能"), systemImage: "brain")
                } description: {
                    Text(L10n.t("开启后，它会跨会话记住你的偏好和项目约定。记忆只存在你的电脑上。"))
                }

                VStack(alignment: .leading, spacing: 10) {
                    bullet("brain", L10n.t("它记得什么：你主动让它记下的事，可以在这里看到和修改。"))
                    bullet("arrow.triangle.branch", L10n.t("怎么运作：每次对话前，这些会一起告诉它；关掉之后完全不注入。"))
                    bullet("lock", L10n.t("隐私：记忆存在你自己的电脑上，随请求发给你配置的模型。"))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                Button {
                    onOpenSettings()
                } label: {
                    Text(L10n.t("去设置开启"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Text(L10n.t("开启前不会读取、也不会注入任何记忆。"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
        }
    }

    private func bullet(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.tint)
                .frame(width: 20)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 列表

    private var memoryList: some View {
        List {
            Section {
                headerCard
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))

            if memory.isOffline {
                Section {
                    Label(L10n.t("离线，显示上次同步的记忆"), systemImage: "wifi.slash")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if !memory.globalEntries.isEmpty {
                Section {
                    ForEach(memory.globalEntries) { entry in
                        row(entry)
                    }
                } header: {
                    Label(L10n.t("全局"), systemImage: "globe")
                }
            }

            ForEach(memory.projectGroups, id: \.path) { group in
                Section {
                    ForEach(group.entries) { entry in
                        row(entry)
                    }
                } header: {
                    Label("\(L10n.t("工作区")) · \(projectTitle(group.path))", systemImage: "folder")
                }
            }

            ForEach(memory.sessionGroups, id: \.id) { group in
                Section {
                    ForEach(group.entries) { entry in
                        row(entry)
                    }
                } header: {
                    Label("\(L10n.t("会话")) · \(sessionTitle(group.id))", systemImage: "bubble.left")
                }
            }

            Section {
                Text(L10n.t("全局记忆适用于所有会话；工作区记忆只在该项目；会话记忆只在当前会话。"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(L10n.t("这些只存在你自己的电脑上；每次对话前会随请求发给你配置的模型。"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let file = memory.file, !file.isEmpty {
                    pathRow(file)
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "brain")
                    .font(.title3)
                    .foregroundStyle(.tint)
                Text(L10n.tf("它记得 %d 件事", memory.entries.count))
                    .font(.headline)
            }
            Text(L10n.t("每次对话前，这些会一起告诉它。"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if !memory.injected {
                Label(L10n.t("这台电脑还没启用记忆注入，现在只保存、不生效。"),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// 记忆文件的绝对路径。只有 host 报过来时才显示；复制走系统剪贴板。
    private func pathRow(_ file: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("存在电脑上"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(file)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            Button {
                UIPasteboard.general.string = file
                copiedPath = true
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    copiedPath = false
                }
            } label: {
                Image(systemName: copiedPath ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L10n.t("复制路径"))
        }
    }

    private func row(_ entry: MemoryEntry) -> some View {
        Button {
            beginEdit(entry)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.text)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)
                Text(entry.isFromAgent ? L10n.t("它记的") : L10n.t("你说的"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                pendingDelete = entry
            } label: {
                Label(L10n.t("删除"), systemImage: "trash")
            }
        }
        .contextMenu {
            Button {
                beginEdit(entry)
            } label: {
                Label(L10n.t("编辑"), systemImage: "pencil")
            }
            Button(role: .destructive) {
                pendingDelete = entry
            } label: {
                Label(L10n.t("删除"), systemImage: "trash")
            }
        }
    }

    // MARK: - 空态

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 24) {
                ContentUnavailableView {
                    Label(L10n.t("还没有记忆"), systemImage: "brain")
                } description: {
                    Text(L10n.t("告诉它一件值得长期记住的事，比如你的偏好、正在做的项目。"))
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.t("试试这几个"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(suggestions, id: \.0) { suggestion in
                        Button {
                            beginAdd(prefill: suggestion.0)
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "brain")
                                    .foregroundStyle(.tint)
                                    .frame(width: 20)
                                Text(suggestion.0)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                                Image(systemName: "plus.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .padding(12)
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
            }
            .padding(.vertical, 24)
        }
    }

    private var suggestions: [(String, MemoryScopeChoice)] {
        [
            (L10n.t("先给结论，再给理由"), .global),
            (L10n.t("我在做 DSH Pocket，一个 iOS 客户端"), .global),
            (L10n.t("不要自动格式化代码"), .global),
        ]
    }

    private func projectTitle(_ path: String) -> String {
        if let title = model.workspaces.first(where: { $0.path == path })?.title, !title.isEmpty {
            return title
        }
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name.isEmpty ? path : name
    }

    private func sessionTitle(_ id: String) -> String {
        if let title = model.sessionStore.sessions.first(where: { $0.sessionId == id })?.displayTitle,
           !title.isEmpty {
            return title
        }
        return String(id.prefix(8))
    }

    // MARK: - 编辑

    private func beginAdd(prefill: String = "") {
        editingEntry = nil
        initialText = prefill
        showingEditor = true
    }

    private func beginEdit(_ entry: MemoryEntry) {
        editingEntry = entry
        initialText = ""
        showingEditor = true
    }

    private var editorSheet: some View {
        MemoryEditorSheet(
            entry: editingEntry,
            initialText: initialText,
            projects: model.workspaces,
            sessions: recentSessions
        ) { text, choice in
            if let entry = editingEntry {
                return await memory.update(id: entry.id, text: text, choice: choice)
            }
            return await memory.add(text: text, choice: choice)
        }
    }

    /// 导出 zip，交给系统分享面板（AirDrop / 存到文件）。
    private func exportMemory() {
        guard !isExporting else { return }
        isExporting = true
        Task {
            defer { isExporting = false }
            do {
                guard let client = try? model.rpcClient else {
                    throw MemoryAPIFailure.server(code: "offline", message: L10n.t("没有连接到电脑"))
                }
                let data = try await client.exportMemory()
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyyMMdd-HHmmss"
                let name = "dsh-memory-\(formatter.string(from: Date())).zip"
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                try data.write(to: url, options: .atomic)
                exportFile = ExportFile(url: url)
            } catch {
                exportError = error.localizedDescription
            }
        }
    }

    /// 最近会话：作用域选择器里让用户直接挑一个会话，不依赖「当前选中的会话」。
    private var recentSessions: [PocketSession] {
        model.sessionStore.sessions
            .filter { !$0.isSubagent && !$0.isHiddenFromList }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(12)
            .map { $0 }
    }

    private func reload() async {
        memory.attach(try? model.rpcClient)
        await memory.load()
    }
}

/// 新增 / 编辑一条记忆。只有作用域一个选择。
private struct MemoryEditorSheet: View {
    let entry: MemoryEntry?
    let projects: [WorkspaceSummary]
    let sessions: [PocketSession]
    let onSave: (String, MemoryScopeChoice) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var choice: MemoryScopeChoice
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(entry: MemoryEntry?, initialText: String,
         projects: [WorkspaceSummary], sessions: [PocketSession],
         onSave: @escaping (String, MemoryScopeChoice) async -> Bool) {
        self.entry = entry
        self.projects = projects
        self.sessions = sessions
        self.onSave = onSave
        _text = State(initialValue: entry?.text ?? initialText)
        _choice = State(initialValue: entry.map { MemoryScopeChoice.from(scope: $0.scope) } ?? .global)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 110)
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text(L10n.t("例如：先给结论，再给理由"))
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 4)
                                    .allowsHitTesting(false)
                            }
                        }
                    HStack {
                        Spacer()
                        Text("\(trimmed.count)/200")
                            .font(.caption)
                            .foregroundStyle(trimmed.count > 200 ? .red : .secondary)
                    }
                } header: {
                    Text(L10n.t("它该记住什么"))
                } footer: {
                    Text(L10n.t("一条一件事，最多 200 字。"))
                }

                Section {
                    Picker(L10n.t("作用域"), selection: kindBinding) {
                        Text(L10n.t("全局记忆")).tag(ScopeKind.global)
                        Text(L10n.t("工作区")).tag(ScopeKind.workspace)
                        Text(L10n.t("指定会话")).tag(ScopeKind.session)
                    }
                    if kind == .workspace {
                        if sortedProjects.isEmpty {
                            Text(L10n.t("还没有工作区")).foregroundStyle(.secondary)
                        } else {
                            Picker(L10n.t("选择工作区"), selection: projectBinding) {
                                ForEach(sortedProjects, id: \.path) { project in
                                    Text(project.title).tag(project.path)
                                }
                            }
                        }
                    }
                    if kind == .session {
                        if sortedSessions.isEmpty {
                            Text(L10n.t("还没有会话")).foregroundStyle(.secondary)
                        } else {
                            Picker(L10n.t("选择会话"), selection: sessionBinding) {
                                ForEach(sortedSessions, id: \.sessionId) { session in
                                    Text(session.displayTitle).tag(session.sessionId)
                                }
                            }
                        }
                    }
                } footer: {
                    Text(L10n.t("「全局记忆」适用于所有会话；「工作区」只在所选项目；「指定会话」只在所选会话。"))
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(entry == nil ? L10n.t("新增记忆") : L10n.t("编辑记忆"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("取消")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? L10n.t("保存中…") : L10n.t("保存")) {
                        save()
                    }
                    .disabled(isSaving || trimmed.isEmpty || trimmed.count > 200 || !isScopeValid)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private enum ScopeKind: Hashable {
        case global
        case workspace
        case session
    }

    private var kind: ScopeKind {
        switch choice {
        case .global: return .global
        case .project: return .workspace
        case .session: return .session
        }
    }

    /// 一级选择：全局 / 工作区 / 指定会话。切到后两者时默认选最近活跃的一个。
    private var kindBinding: Binding<ScopeKind> {
        Binding(get: { kind }, set: { newKind in
            switch newKind {
            case .global:
                choice = .global
            case .workspace:
                choice = sortedProjects.first.map { .project($0.path) } ?? .project("")
            case .session:
                choice = sortedSessions.first.map { .session($0.sessionId) } ?? .session("")
            }
        })
    }

    /// 工作区按最近活跃降序；编辑旧条目时把它自己补进来。
    private var sortedProjects: [WorkspaceSummary] {
        var list = projects.sorted { ($0.lastActiveAt ?? 0) > ($1.lastActiveAt ?? 0) }
        if case .project(let path) = choice, !path.isEmpty,
           !list.contains(where: { $0.path == path }) {
            list.append(WorkspaceSummary(
                workspaceId: path, path: path,
                title: URL(fileURLWithPath: path).lastPathComponent,
                sessionCount: 0
            ))
        }
        return list
    }

    /// 会话按最近活跃降序；编辑旧条目时把它自己补进来。
    private var sortedSessions: [PocketSession] {
        var list = sessions.sorted { $0.updatedAt > $1.updatedAt }
        if case .session(let id) = choice, !id.isEmpty,
           !list.contains(where: { $0.sessionId == id }) {
            list.append(PocketSession(
                sessionId: id, updatedAt: 0, running: false, blank: false,
                title: "\(L10n.t("会话")) \(id.prefix(8))"
            ))
        }
        return list
    }

    private var projectBinding: Binding<String> {
        Binding(
            get: { choice.projectPath ?? sortedProjects.first?.path ?? "" },
            set: { choice = .project($0) }
        )
    }

    private var sessionBinding: Binding<String> {
        Binding(
            get: { choice.sessionId ?? sortedSessions.first?.sessionId ?? "" },
            set: { choice = .session($0) }
        )
    }

    private var isScopeValid: Bool {
        switch choice {
        case .global: return true
        case .project(let path): return !path.isEmpty
        case .session(let id): return !id.isEmpty
        }
    }

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        errorMessage = nil
        Task {
            let ok = await onSave(trimmed, choice)
            isSaving = false
            if ok {
                dismiss()
            } else {
                errorMessage = L10n.t("保存失败，请重试")
            }
        }
    }
}


private struct ExportFile: Identifiable {
    let id = UUID()
    let url: URL
}

/// 系统分享面板：AirDrop、存到「文件」、发给别人都走这里。
private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
