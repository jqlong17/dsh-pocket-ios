import SwiftUI
import DSHKit

/// 生成完成后的候选复核：默认全选，逐条关掉，保存到任务开始时选的作用域。
struct MemoryCandidatesSheet: View {
    let job: MemoryGenerationCenter.Job
    @Bindable var model: ConnectionModel
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<Int>
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(job: MemoryGenerationCenter.Job, model: ConnectionModel,
         onSaved: @escaping () -> Void = {}) {
        self.job = job
        self.model = model
        self.onSaved = onSaved
        _selected = State(initialValue: Set(job.candidates.indices))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(L10n.tf("选中要保存的 %d 条", selected.count))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    ForEach(job.candidates.indices, id: \.self) { index in
                        Toggle(isOn: binding(for: index)) {
                            Text(job.candidates[index])
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .navigationTitle(L10n.t("保存记忆"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("取消")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? L10n.t("保存中…") : L10n.tf("保存 %d 条", selected.count)) {
                        save()
                    }
                    .disabled(isSaving || selected.isEmpty)
                }
            }
            .alert(L10n.t("出错了"), isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button(L10n.t("好")) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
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

    private func save() {
        guard !isSaving, let client = try? model.rpcClient else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                for index in selected.sorted() where index < job.candidates.count {
                    _ = try await client.addMemory(
                        text: job.candidates[index],
                        scope: job.scope.apiScope,
                        projectPath: job.scope.projectPath,
                        sessionId: job.scope.sessionId
                    )
                }
                onSaved()
                MemoryGenerationCenter.shared.dismiss(job.id)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
