import SwiftUI
import UIKit
import DSHKit

/// 选择态底部的操作条：复制整条 / 完成 / 引用（有选区时只引用选中部分）。
struct MessageSelectionBar: View {
    let message: PocketMessage
    @Bindable var model: ConnectionModel
    @Binding var selectedText: String
    @Binding var copied: Bool
    @Binding var copyHapticTick: Int

    var body: some View {
        HStack(spacing: 16) {
            selectionAction(copied ? L10n.t("已复制") : L10n.t("复制整条"),
                            systemImage: copied ? "checkmark" : "doc.on.doc") {
                UIPasteboard.general.string = message.text
                copyHapticTick &+= 1
                copied = true
                AccessibilityAnnouncer.announce(L10n.t("已复制整条消息"))
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
            selectionAction(L10n.t("完成"), systemImage: "checkmark") {
                model.selectingMessageId = nil
            }
            if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let hasSelection = !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                selectionAction(hasSelection ? L10n.t("引用选中") : L10n.t("引用"),
                                systemImage: "quote.bubble") {
                    let trimmed = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
                    model.beginQuote(message, text: trimmed.isEmpty ? message.text : trimmed)
                    model.selectingMessageId = nil
                }
                .accessibilityIdentifier("message-selection-quote")
            }
        }
        .padding(.top, 2)
        .accessibilityIdentifier("message-selection-actions")
    }

    @ViewBuilder
    private func selectionAction(_ title: String, systemImage: String,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }
}
