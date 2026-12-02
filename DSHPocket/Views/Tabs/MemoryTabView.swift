import SwiftUI
import DSHKit

/// 第三个 tab：它记得你什么。
///
/// 这一版是记忆实验的第一步：可见、可改、可删，删除后下一轮对话不再出现。
/// 设计取舍见 spec/2026-12-02-1530-memory-tab.md。
struct MemoryTabView: View {
    @Bindable var model: ConnectionModel

    @State private var memory = MemoryModel()
    @State private var showingEditor = false
    @State private var editingEntry: MemoryEntry?
    @State private var initialText = ""
    @State private var pendingDelete: MemoryEntry?

    var body: some View {
        NavigationStack {
            Group {
                if memory.isLoading && !memory.didLoad {
                    ProgressView(L10n.t("正在读取记忆…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if memory.isEmpty {
                    emptyState
                } else {
                    memoryList
                }
            }
            .navigationTitle(L10n.t("记忆"))
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { beginAdd() } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(memory.isOffline)
                    .accessibilityLabel(L10n.t("新增记忆"))
                }
            }
            .refreshable { await reload() }
            .task { await reload() }
            .onChange(of: model.connection.isConnected) { _, connected in
                guard connected else { return }
                Task { await reload() }
            }
            .sheet(isPresented: $showingEditor) {
                editorSheet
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

            ForEach(MemoryCategory.allCases) { category in
                let items = memory.entries(in: category)
                if !items.isEmpty {
                    Section {
                        ForEach(items) { entry in
                            row(entry)
                        }
                    } header: {
                        Label(category.title, systemImage: category.symbol)
                    }
                }
            }

            Section {
                Text(L10n.t("这些只存在你自己的电脑上；每次对话前会随请求发给你配置的模型。"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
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
                HStack(spacing: 6) {
                    Text(entry.isFromAgent ? L10n.t("它记的") : L10n.t("你说的"))
                    Text("·")
                    Text(MemoryCategory.from(entry.category).title)
                }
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
                                Image(systemName: suggestion.1.symbol)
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
        .disabled(memory.isOffline)
    }

    private var suggestions: [(String, MemoryCategory)] {
        [
            (L10n.t("先给结论，再给理由"), .preference),
            (L10n.t("我在做 DSH Pocket，一个 iOS 客户端"), .project),
            (L10n.t("不要自动格式化代码"), .preference),
        ]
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
        MemoryEditorSheet(entry: editingEntry, initialText: initialText) { text, category in
            if let entry = editingEntry {
                return await memory.update(id: entry.id, text: text, category: category)
            }
            return await memory.add(text: text, category: category)
        }
    }

    private func reload() async {
        memory.attach(try? model.rpcClient)
        await memory.load()
    }
}

/// 新增 / 编辑一条记忆。
private struct MemoryEditorSheet: View {
    let entry: MemoryEntry?
    let onSave: (String, MemoryCategory) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var category: MemoryCategory
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(entry: MemoryEntry?, initialText: String,
         onSave: @escaping (String, MemoryCategory) async -> Bool) {
        self.entry = entry
        self.onSave = onSave
        _text = State(initialValue: entry?.text ?? initialText)
        _category = State(initialValue: MemoryCategory.from(entry?.category ?? MemoryCategory.about.rawValue))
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
                    Picker(L10n.t("分类"), selection: $category) {
                        ForEach(MemoryCategory.allCases) { item in
                            Label(item.title, systemImage: item.symbol).tag(item)
                        }
                    }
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
                    .disabled(isSaving || trimmed.isEmpty || trimmed.count > 200)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        errorMessage = nil
        Task {
            let ok = await onSave(trimmed, category)
            isSaving = false
            if ok {
                dismiss()
            } else {
                errorMessage = L10n.t("保存失败，请重试")
            }
        }
    }
}
