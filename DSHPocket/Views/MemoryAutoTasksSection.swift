import SwiftUI
import DSHKit

/// 记忆页里的自动任务区：统计、暂停/恢复、删除、新增。
struct MemoryAutoTasksSection: View {
    let memory: MemoryModel
    let onAdd: () -> Void

    @State private var pendingDelete: AutoMemoryTask?

    var body: some View {
        Section {
            ForEach(memory.autoTasks) { task in
                row(task)
            }
            Button { onAdd() } label: {
                Label(L10n.t("新增自动任务"), systemImage: "plus")
            }
        } header: {
            Text(L10n.t("自动任务"))
        } footer: {
            Text(L10n.t("自动任务在电脑上后台运行；生成后直接保存，不需要手动确认。"))
        }
        .alert(L10n.t("删除自动任务？"),
               isPresented: Binding(
                   get: { pendingDelete != nil },
                   set: { if !$0 { pendingDelete = nil } }
               ),
               presenting: pendingDelete) { task in
            Button(L10n.t("删除"), role: .destructive) {
                Task { _ = await memory.deleteAutoTask(task.id) }
            }
            Button(L10n.t("取消"), role: .cancel) {}
        } message: { task in
            Text(task.title)
        }
    }

    private func row(_ task: AutoMemoryTask) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text("\(triggerText(task)) · \(scopeText(task))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(L10n.tf("已运行 %d 次 · 保存 %d 条", task.runs, task.saved))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                if let error = task.lastError, !error.isEmpty {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Button {
                Task { _ = await memory.setAutoTask(task.id, enabled: !task.enabled) }
            } label: {
                Image(systemName: task.enabled ? "pause.circle" : "play.circle")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(task.enabled ? L10n.t("暂停") : L10n.t("继续"))
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                pendingDelete = task
            } label: {
                Label(L10n.t("删除"), systemImage: "trash")
            }
        }
    }

    private func triggerText(_ task: AutoMemoryTask) -> String {
        switch task.trigger.kind {
        case "daily":
            return L10n.tf("每天 %@", String(format: "%02d:%02d", task.trigger.hour ?? 22, task.trigger.minute ?? 0))
        default:
            return L10n.tf("每 %d 轮", task.trigger.every ?? 10)
        }
    }

    private func scopeText(_ task: AutoMemoryTask) -> String {
        switch task.scope {
        case "global": return L10n.t("全局")
        case "session": return L10n.t("本会话")
        default:
            let name = URL(fileURLWithPath: task.path ?? "").lastPathComponent
            return name.isEmpty ? L10n.t("工作区") : name
        }
    }
}
