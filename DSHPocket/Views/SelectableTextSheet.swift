// SelectableTextSheet

import SwiftUI
import UIKit
import DSHKit

/// 纯文本选择面板：长按选不中时的可靠出口。
///
/// 为什么需要（2026-11-26 iPad 实测 / 2026-12-02 真机）：气泡里的 Markdown 被拆成
/// 多个 `Text`（表格、代码块是独立视图），SwiftUI 的 `.textSelection` 只能在一个 `Text`
/// 内部选，拖选到表格/代码块就断；长按本身也常被系统菜单接管。
///
/// 所以这里把整条消息拍平进**一个** `UITextView`：
/// - **正文**：块级 Markdown → 可读文本（表格折成行、代码等宽），整条可以一次选中；
/// - **原文**：原始 Markdown，方便把表格/代码按源格式复制走。
struct SelectableTextSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .readable

    enum Mode: String, CaseIterable {
        case readable
        case source

        var title: String {
            switch self {
            case .readable: return L10n.t("正文")
            case .source: return L10n.t("原文")
            }
        }
    }

    private var blocks: [MarkdownBlock] { MarkdownBlockParser.blocks(from: text) }

    private var displayText: String {
        switch mode {
        case .readable: return SelectableTextPlanner.plainText(from: blocks)
        case .source: return text
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker(L10n.t("显示方式"), selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 12)
                .padding(.top, 8)

                SelectableTextView(
                    attributed: mode == .readable
                        ? SelectableTextStyle.attributed(from: blocks)
                        : SelectableTextStyle.raw(text)
                )
                .padding(.horizontal, 8)
            }
            .navigationTitle(L10n.t("选择文本"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("完成")) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = displayText
                    } label: {
                        Label(L10n.t("复制全部"), systemImage: "doc.on.doc")
                    }
                }
            }
        }
    }
}

/// 把「行 + 样式」映射成富文本。放在 App 层是因为它要 UIKit 字体/颜色，
/// 而 DSHKit 是纯逻辑层（架构约束）。
private enum SelectableTextStyle {
    static func raw(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: UIFont.preferredFont(forTextStyle: .body),
            .foregroundColor: UIColor.label
        ])
    }

    static func attributed(from blocks: [MarkdownBlock]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let lines = SelectableTextPlanner.lines(from: blocks)
        for (index, line) in lines.enumerated() {
            if index > 0 { result.append(NSAttributedString(string: "\n")) }
            result.append(NSAttributedString(string: line.text, attributes: attributes(for: line.style)))
        }
        return result
    }

    private static func attributes(for style: SelectableLine.Style) -> [NSAttributedString.Key: Any] {
        switch style {
        case .heading(let level):
            let textStyle: UIFont.TextStyle = level <= 1 ? .title2 : (level == 2 ? .title3 : .headline)
            let font = UIFont.preferredFont(forTextStyle: textStyle)
            return [.font: UIFont.systemFont(ofSize: font.pointSize, weight: .semibold),
                    .foregroundColor: UIColor.label]
        case .body:
            return [.font: UIFont.preferredFont(forTextStyle: .body),
                    .foregroundColor: UIColor.label]
        case .quote:
            return [.font: UIFont.preferredFont(forTextStyle: .body),
                    .foregroundColor: UIColor.secondaryLabel]
        case .code:
            let body = UIFont.preferredFont(forTextStyle: .body)
            return [.font: UIFont.monospacedSystemFont(ofSize: body.pointSize * 0.94, weight: .regular),
                    .foregroundColor: UIColor.label,
                    .backgroundColor: UIColor.secondarySystemFill]
        case .table:
            let footnote = UIFont.preferredFont(forTextStyle: .footnote)
            return [.font: UIFont.monospacedSystemFont(ofSize: footnote.pointSize, weight: .regular),
                    .foregroundColor: UIColor.label]
        case .divider, .image:
            return [.font: UIFont.preferredFont(forTextStyle: .footnote),
                    .foregroundColor: UIColor.secondaryLabel]
        }
    }
}

private struct SelectableTextView: UIViewRepresentable {
    let attributed: NSAttributedString

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.alwaysBounceVertical = true
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 10, left: 6, bottom: 24, right: 6)
        view.attributedText = attributed
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.attributedText.string != attributed.string
            || view.attributedText.length != attributed.length {
            view.attributedText = attributed
        }
    }
}
