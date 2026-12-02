import SwiftUI
import DSHKit

/// 从某个会话生成记忆：选范围、选作用域，点「生成」后立即关窗。
///
/// 生成是异步任务（几十秒），进度和停止在记忆页的「生成任务」里；
/// 只把「用户发送的消息 + 每轮最后一条 assistant 文本」发给宿主，工具过程不进 prompt。
struct MemoryGenerateSheet: View {
    let session: PocketSession
    @Bindable var model: ConnectionModel
    /// 从「新增自动任务」进入时默认打开自动开关。
    var autoDefaultOn = false
    /// 任务创建成功后通知记忆页刷新任务列表。
    var onAutoTaskCreated: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var rounds: [MemoryRound] = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var rangeMode: RangeMode = .all
    @State private var recentCount = 10
    @State private var choice: MemoryScopeChoice = .global
    @State private var errorMessage: String?
    @State private var autoEnabled = false
    @State private var triggerKind: TriggerKind = .turns
    @State private var every = 10
    @State private var autoTime = Calendar.current.date(bySettingHour: 22, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var autoScope: AutoScope = .project
    @State private var isSubmitting = false

    private enum RangeMode: Hashable {
        case all
        case recent
    }

    private enum TriggerKind: Hashable {
        case turns
        case daily
    }

    private enum AutoScope: Hashable {
        case project
        case global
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
                        Button(L10n.t("生成")) { generate() }
                            .disabled(rounds.isEmpty || !choice.isValid || isSubmitting)
                    }
                }
                .task { await load() }
                .onAppear { if autoDefaultOn { autoEnabled = true } }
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
        } else {
            configForm
        }
    }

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

            Section {
                Toggle(L10n.t("自动生成"), isOn: $autoEnabled)
                if autoEnabled {
                    Picker(L10n.t("触发"), selection: $triggerKind) {
                        Text(L10n.t("每 N 轮")).tag(TriggerKind.turns)
                        Text(L10n.t("每天")).tag(TriggerKind.daily)
                    }
                    if triggerKind == .turns {
                        Stepper(value: $every, in: 2...50) {
                            Text(L10n.tf("每 %d 轮", every))
                        }
                    } else {
                        DatePicker(L10n.t("时间"), selection: $autoTime, displayedComponents: .hourAndMinute)
                    }
                    Picker(L10n.t("保存到"), selection: $autoScope) {
                        Text(L10n.t("工作区")).tag(AutoScope.project)
                        Text(L10n.t("全局")).tag(AutoScope.global)
                    }
                }
            } header: {
                Text(L10n.t("自动任务"))
            } footer: {
                Text(L10n.t("开启后会在记忆页创建一个任务，可暂停/删除。"))
            }
        }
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
            let messages = try await client.allMessages(sessionId: session.sessionId)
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
        guard let client = try? model.rpcClient else {
            errorMessage = L10n.t("没有连接到电脑")
            return
        }
        let rawMessages: [[String: String]] = selectedRounds.flatMap { round -> [[String: String]] in
            var out: [[String: String]] = []
            if !round.user.isEmpty { out.append(["role": "user", "text": round.user]) }
            if !round.assistant.isEmpty { out.append(["role": "assistant", "text": round.assistant]) }
            return out
        }
        // 和宿主 buildTranscript 的 12,000 字上限对齐：整段会话可能上百 KB，没必要全传。
        let messages = MemoryTranscript.trimmed(rawMessages)
        guard !messages.isEmpty else {
            errorMessage = L10n.t("没有可用于生成的消息")
            return
        }
        let targetPath: String?
        switch choice {
        case .global:
            targetPath = nil
        case .project(let path):
            targetPath = path
        case .session(let id):
            targetPath = model.sessionStore.sessions.first(where: { $0.sessionId == id })?.cwd ?? session.cwd
        }
        isSubmitting = true
        Task {
            if autoEnabled {
                let components = Calendar.current.dateComponents([.hour, .minute], from: autoTime)
                let trigger: AutoMemoryTrigger = triggerKind == .turns
                    ? .turns(every: every)
                    : .daily(hour: components.hour ?? 22, minute: components.minute ?? 0)
                let path = autoScope == .project ? session.cwd : nil
                let scope = autoScope == .project && path != nil ? "project" : "global"
                do {
                    _ = try await client.createAutoTask(
                        sessionId: session.sessionId,
                        title: session.displayTitle,
                        trigger: trigger,
                        scope: scope,
                        path: path,
                        enabled: true,
                        lastTurn: rounds.count
                    )
                } catch {
                    isSubmitting = false
                    errorMessage = error.localizedDescription
                    return
                }
                onAutoTaskCreated?()
            }
            MemoryGenerationCenter.shared.start(
                session: session,
                scope: choice,
                messages: messages,
                apiScope: choice.apiScope,
                targetPath: targetPath,
                targetSessionId: choice.sessionId,
                client: client
            )
            dismiss()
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
