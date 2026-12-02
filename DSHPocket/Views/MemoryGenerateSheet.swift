import SwiftUI
import DSHKit

/// 从某个会话生成记忆：选范围、选作用域、看候选、勾选保存。
///
/// 只把「用户发送的消息 + 每轮最后一条 assistant 文本」发给宿主，工具过程不进 prompt，
/// 省 token；模型调用在宿主，App 不直接把对话发给模型服务商。
struct MemoryGenerateSheet: View {
    let session: PocketSession
    @Bindable var model: ConnectionModel

    @Environment(\.dismiss) private var dismiss
    @State private var rounds: [MemoryRound] = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var rangeMode: RangeMode = .all
    @State private var recentCount = 10
    @State private var choice: MemoryScopeChoice = .global
    @State private var isGenerating = false
    @State private var isSaving = false
    @State private var candidates: [String] = []
    @State private var selected: Set<Int> = []
    @State private var phase: Phase = .configure
    @State private var errorMessage: String?

    private enum Phase: Hashable {
        case configure
        case review
    }

    private enum RangeMode: Hashable {
        case all
        case recent
    }

    private struct MemoryRound: Identifiable {
        let id = UUID()
        let user: String
        let assistant: String

        var chars: Int { user.count + assistant.count }
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(L10n.t("生成记忆"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.t("取消")) { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if phase == .configure {
                            Button(isGenerating ? L10n.t("生成中…") : L10n.t("生成")) {
                                generate()
                            }
                            .disabled(isGenerating || rounds.isEmpty || !choice.isValid)
                        } else {
                            Button(isSaving ? L10n.t("保存中…") : L10n.tf("保存 %d 条", selected.count)) {
                                save()
                            }
                            .disabled(isSaving || selected.isEmpty)
                        }
                    }
                }
                .task { await load() }
                .alert(L10n.t("出错了"), isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )) {
                    Button(L10n.t("好")) { errorMessage = nil }
                } message: {
                    Text(errorMessage ?? "")
                }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(isGenerating || isSaving)
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            ProgressView(L10n.t("正在读取对话…"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let loadError {
            ContentUnavailableView {
                Label(L10n.t("读不到这段对话"), systemImage: "exclamationmark.bubble")
            } description: {
                Text(loadError)
            }
            .overlay(alignment: .bottom) {
                Button(L10n.t("重试")) { Task { await load() } }
                    .buttonStyle(.bordered)
                    .padding(.bottom, 24)
            }
        } else if rounds.isEmpty {
            ContentUnavailableView {
                Label(L10n.t("这段对话还没有可用的内容"), systemImage: "bubble.left")
            } description: {
                Text(L10n.t("至少要有一轮你的消息和它的回复。"))
            }
        } else if phase == .review {
            reviewList
        } else {
            configForm
        }
    }

    // MARK: - 配置

    private var configForm: some View {
        Form {
            Section {
                Label(session.displayTitle, systemImage: "bubble.left.and.bubble.right")
                    .lineLimit(2)
            } header: {
                Text(L10n.t("来源会话"))
            }

            Section {
                Picker(L10n.t("范围"), selection: $rangeMode) {
                    Text(L10n.t("全部会话")).tag(RangeMode.all)
                    Text(L10n.t("最近")).tag(RangeMode.recent)
                }
                if rangeMode == .recent {
                    Stepper(value: $recentCount, in: 1...max(1, rounds.count)) {
                        Text(L10n.tf("最近 %d 轮", recentCount))
                    }
                }
            } header: {
                Text(L10n.t("对话范围"))
            } footer: {
                Text(L10n.tf("共 %d 轮 · 约 %d tokens；只取你发的消息和它的最终回复。",
                             selectedRounds.count, estimatedTokens))
            }

            Section {
                MemoryScopePicker(choice: $choice, projects: model.workspaces, sessions: scopeSessions)
            } header: {
                Text(L10n.t("作用域"))
            } footer: {
                Text(L10n.t("生成的记忆会保存到这个范围。"))
            }
        }
    }

    // MARK: - 候选

    private var reviewList: some View {
        List {
            Section {
                Text(L10n.tf("选中要保存的 %d 条", selected.count))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section {
                ForEach(candidates.indices, id: \.self) { index in
                    Toggle(isOn: binding(for: index)) {
                        Text(candidates[index])
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func binding(for index: Int) -> Binding<Bool> {
        Binding(
            get: { selected.contains(index) },
            set: { isOn in
                if isOn { selected.insert(index) } else { selected.remove(index) }
            }
        )
    }

    private var selectedRounds: [MemoryRound] {
        switch rangeMode {
        case .all:
            return rounds
        case .recent:
            return Array(rounds.suffix(min(recentCount, rounds.count)))
        }
    }

    private var estimatedTokens: Int {
        let chars = selectedRounds.reduce(0) { $0 + $1.chars }
        return max(1, Int(ceil(Double(chars) / 2.5)))
    }

    private var scopeSessions: [PocketSession] {
        var list = model.sessionStore.sessions
            .filter { !$0.isSubagent && !$0.isHiddenFromList }
            .sorted { $0.updatedAt > $1.updatedAt }
        if !list.contains(where: { $0.sessionId == session.sessionId }) {
            list.insert(session, at: 0)
        }
        return Array(list.prefix(12))
    }

    // MARK: - 读写

    private func load() async {
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        guard let client = try? model.rpcClient else {
            loadError = L10n.t("没有连接到电脑")
            return
        }
        do {
            let page = try await client.page(sessionId: session.sessionId, maxMessages: 2000)
            let messages = page.records.compactMap { record -> DSHMessage? in
                if case .message(let message) = record { return message }
                return nil
            }
            rounds = Self.buildRounds(messages)
            recentCount = min(max(1, rounds.count), 10)
            if let cwd = session.cwd,
               let project = model.workspaces.first(where: { $0.path == cwd }) {
                choice = .project(project.path)
            }
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func generate() {
        guard !isGenerating, let client = try? model.rpcClient else { return }
        let messages: [[String: String]] = selectedRounds.flatMap { round -> [[String: String]] in
            var out: [[String: String]] = []
            if !round.user.isEmpty { out.append(["role": "user", "text": round.user]) }
            if !round.assistant.isEmpty { out.append(["role": "assistant", "text": round.assistant]) }
            return out
        }
        guard !messages.isEmpty else {
            errorMessage = L10n.t("没有可用于生成的消息")
            return
        }
        isGenerating = true
        Task {
            defer { isGenerating = false }
            do {
                let result = try await client.generateMemories(sessionId: session.sessionId, messages: messages)
                guard !result.isEmpty else {
                    errorMessage = L10n.t("没有提取到值得记住的内容")
                    return
                }
                candidates = result
                selected = Set(result.indices)
                phase = .review
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func save() {
        guard !isSaving, let client = try? model.rpcClient else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                for index in selected.sorted() where index < candidates.count {
                    _ = try await client.addMemory(
                        text: candidates[index],
                        scope: choice.apiScope,
                        projectPath: choice.projectPath,
                        sessionId: choice.sessionId
                    )
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// 只保留「用户消息 + 每轮最后一条 assistant 正文」。
    private static func buildRounds(_ messages: [DSHMessage]) -> [MemoryRound] {
        var result: [MemoryRound] = []
        var userParts: [String] = []
        var assistant = ""

        func flush() {
            let user = userParts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let reply = assistant.trimmingCharacters(in: .whitespacesAndNewlines)
            if !user.isEmpty || !reply.isEmpty {
                result.append(MemoryRound(user: user, assistant: reply))
            }
            userParts = []
            assistant = ""
        }

        for message in messages {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if message.isUser {
                if !userParts.isEmpty || !assistant.isEmpty { flush() }
                if !text.isEmpty { userParts.append(text) }
            } else if !text.isEmpty {
                // 同一轮里最后一条有正文的助手消息就是最终回复。
                assistant = text
            }
        }
        flush()
        return result
    }
}
