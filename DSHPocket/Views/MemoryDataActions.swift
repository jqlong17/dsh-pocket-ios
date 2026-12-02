import SwiftUI
import DSHKit

/// 记忆页的数据清理入口。
///
/// 用居中 `alert` 而不是 `confirmationDialog`：后者在 iPhone 上是底部 sheet，
/// 删除/清空这种破坏性操作放在屏幕中间更像一次真正的确认。
struct MemoryDataActions: View {
    let memory: MemoryModel

    @State private var request: Request?
    @State private var isWorking = false
    @State private var message: String?

    private enum Request: String, Identifiable {
        case history, all
        var id: String { rawValue }
    }

    var body: some View {
        Group {
            Button {
                request = .history
            } label: {
                Label(L10n.t("清理历史记录"), systemImage: "clock.arrow.circlepath")
            }
            .disabled(isWorking || memory.isOffline)

            Button(role: .destructive) {
                request = .all
            } label: {
                Label(L10n.t("清空全部记忆"), systemImage: "trash")
            }
            .disabled(isWorking || memory.isOffline)

            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .alert(
            request == .history ? L10n.t("清理历史记录？") : L10n.t("清空全部记忆？"),
            isPresented: Binding(
                get: { request != nil },
                set: { if !$0 { request = nil } }
            ),
            presenting: request
        ) { mode in
            Button(mode == .history ? L10n.t("清理") : L10n.t("清空"), role: .destructive) {
                Task { await perform(mode) }
            }
            Button(L10n.t("取消"), role: .cancel) {}
        } message: { mode in
            Text(mode == .history
                 ? L10n.tf("只清空 journey.jsonl，保留当前 %d 条记忆。此操作不可撤销。", memory.entries.count)
                 : L10n.t("删除全部记忆和 journey.jsonl，不可恢复。"))
        }
    }

    private func perform(_ mode: Request) async {
        isWorking = true
        defer { isWorking = false }
        let ok = await memory.reset(keepEntries: mode == .history)
        message = ok
            ? (mode == .history ? L10n.t("历史记录已清理") : L10n.t("全部记忆已清空"))
            : (memory.errorMessage ?? L10n.t("重置失败"))
    }
}

extension View {
    /// 删除单条记忆的居中确认框（替代底部 confirmationDialog）。
    func memoryDeleteConfirmation(_ entry: Binding<MemoryEntry?>,
                                  onDelete: @escaping (MemoryEntry) -> Void) -> some View {
        alert(
            L10n.t("删除这条记忆？"),
            isPresented: Binding(
                get: { entry.wrappedValue != nil },
                set: { if !$0 { entry.wrappedValue = nil } }
            ),
            presenting: entry.wrappedValue
        ) { value in
            Button(L10n.t("删除"), role: .destructive) { onDelete(value) }
            Button(L10n.t("取消"), role: .cancel) {}
        } message: { value in
            Text(value.text)
        }
    }
}

/// 列表里的「记忆数据」分区（清理历史 / 清空全部）。
struct MemoryDataSection: View {
    let memory: MemoryModel

    var body: some View {
        Section {
            MemoryDataActions(memory: memory)
        } header: {
            Text(L10n.t("记忆数据"))
        }
    }
}

/// 记忆页顶部摘要（两行，紧凑；副标题与标题对齐）。
struct MemorySummaryRow: View {
    let count: Int
    let injected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Image(systemName: "brain")
                    .font(.headline)
                    .foregroundStyle(.tint)
                    .frame(width: 20)
                Text(L10n.tf("它记得 %d 件事", count))
                    .font(.headline)
            }
            Text(L10n.t("每次对话前，这些会一起告诉它。"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.leading, 28)
            if !injected {
                Label(L10n.t("这台电脑还没启用记忆注入，现在只保存、不生效。"),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.leading, 28)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
