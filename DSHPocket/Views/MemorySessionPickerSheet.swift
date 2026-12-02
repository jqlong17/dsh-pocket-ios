import SwiftUI

/// 「从会话生成」的第一步：选一个来源会话。
struct MemorySessionPickerSheet: View {
    let sessions: [PocketSession]
    let onSelect: (PocketSession) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if sessions.isEmpty {
                    ContentUnavailableView {
                        Label(L10n.t("还没有会话"), systemImage: "bubble.left")
                    } description: {
                        Text(L10n.t("先聊几轮，再来从会话生成记忆。"))
                    }
                } else {
                    List(sessions) { session in
                        Button {
                            onSelect(session)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(session.displayTitle)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Text(updatedText(session))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle(L10n.t("选择会话"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("取消")) { dismiss() }
                }
            }
        }
    }

    private func updatedText(_ session: PocketSession) -> String {
        let date = Date(timeIntervalSince1970: session.updatedAt)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
