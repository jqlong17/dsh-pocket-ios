// SelectableMessageText
//
// 消息正文的**可选中**渲染：整条正文放进一个 UITextView。
//
// 为什么不用 SwiftUI 的 Text：`.textSelection` 只能在一个 Text 内部选，而表格/代码块
// 在自绘 Markdown 里是独立视图，拖选到那里就断。用户要「长按直接拖选，跨表格/代码块，
// 表格内容也要复制上」——只有单一 UITextView 能做到。
//
// 怎么同时保住表格的「像表格」：用 TextKit 1 的 `NSTextTable` 把表格画进正文
// （有边框、有列对齐、有内边距），而不是折成 `a | b` 的纯文本行。
// 代价：UITextView 必须走 TextKit 1（访问 `.layoutManager` 触发兼容模式），
// TextKit 2 不支持 NSTextTable。
//
// 图片仍由 MessageRow 用 RemoteMarkdownImage 渲染在正文上方——图片不可选中，
// 放进文本视图只能变成附件占位，没有收益。

import SwiftUI
import UIKit
import DSHKit

struct SelectableMessageText: UIViewRepresentable {
    let markdown: String
    let isUser: Bool
    /// 长按进入选择时的触点（本地坐标）：切换后选中手指下的词，少一次手势。
    var initialSelectionPoint: CGPoint?

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var didPreselect = false
    }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false                 // 高度交给 SwiftUI
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.setContentCompressionResistancePriority(.required, for: .vertical)
        // TextKit 1：NSTextTable 只在 TextKit 1 下渲染。访问 layoutManager 会强制回退。
        _ = view.layoutManager
        // 绿色气泡里默认选区是品牌绿，选中几乎看不见：换成浅薄荷。
        view.tintColor = isUser
            ? UIColor(red: 0.66, green: 0.95, blue: 0.84, alpha: 1)
            : UIColor(red: 0.05, green: 0.36, blue: 0.28, alpha: 1)
        view.accessibilityIdentifier = "message-selectable-text"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let attributed = Self.attributed(markdown, isUser: isUser)
        if view.attributedText.string != attributed.string
            || view.attributedText.length != attributed.length {
            view.attributedText = attributed
        }
        if !context.coordinator.didPreselect {
            context.coordinator.didPreselect = true
            // 切换那一刻的触点拿不到（SwiftUI 长按回调不带坐标），先整条选中：
            // 系统菜单立刻可用（复制），用户再拖把手缩小到想要的段落。
            DispatchQueue.main.async {
                view.layoutIfNeeded()
                view.selectedRange = NSRange(location: 0, length: (view.text as NSString).length)
                view.becomeFirstResponder()
            }
        }
    }

    /// 选中触点所在的词（没有词就全选）。用户接着可以拖把手扩展。
    private static func selectWord(nearest point: CGPoint, in view: UITextView) {
        view.layoutIfNeeded()
        guard view.bounds.width > 0 else { return }
        let clamped = CGPoint(x: min(max(point.x, 0), view.bounds.width - 1),
                              y: min(max(point.y, 0), max(view.bounds.height - 1, 0)))
        guard let position = view.closestPosition(to: clamped) else { return }
        let range = view.tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: .storage(.forward))
            ?? view.tokenizer.rangeEnclosingPosition(position, with: .paragraph, inDirection: .storage(.forward))
        if let range {
            let start = view.offset(from: view.beginningOfDocument, to: range.start)
            let length = view.offset(from: range.start, to: range.end)
            view.selectedRange = NSRange(location: start, length: length)
        } else {
            view.selectedRange = NSRange(location: 0, length: (view.text as NSString).length)
        }
        view.becomeFirstResponder()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0 else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }

    // MARK: - 富文本

    private struct Palette {
        let text: UIColor
        let secondary: UIColor
        let codeBackground: UIColor
        let border: UIColor
        let tableHeaderBackground: UIColor
        let link: UIColor
    }

    private static func palette(isUser: Bool) -> Palette {
        isUser
            ? Palette(text: .white,
                      secondary: UIColor.white.withAlphaComponent(0.82),
                      codeBackground: UIColor.white.withAlphaComponent(0.16),
                      border: UIColor.white.withAlphaComponent(0.28),
                      tableHeaderBackground: UIColor.white.withAlphaComponent(0.12),
                      link: UIColor.white)
            : Palette(text: .label,
                      secondary: .secondaryLabel,
                      codeBackground: UIColor.secondarySystemFill.withAlphaComponent(0.55),
                      border: UIColor.separator,
                      tableHeaderBackground: UIColor.secondarySystemFill.withAlphaComponent(0.45),
                      link: UIColor(red: 0.05, green: 0.36, blue: 0.28, alpha: 1))
    }

    private static func attributed(_ markdown: String, isUser: Bool) -> NSAttributedString {
        let palette = palette(isUser: isUser)
        let blocks = MarkdownBlockParser.blocks(from: markdown)
        let result = NSMutableAttributedString()

        func append(_ text: String, _ attrs: [NSAttributedString.Key: Any]) {
            result.append(NSAttributedString(string: text, attributes: attrs))
        }
        func appendBlankLine() {
            append("\n", [.font: UIFont.preferredFont(forTextStyle: .footnote)])
        }

        for block in blocks {
            switch block {
            case .table(let header, let rows):
                appendTable(header: header, rows: rows, palette: palette, into: result)
            default:
                // 非表格块沿用 DSHKit 的拍平规则（标题/列表/引用/代码/图片占位），
                // 保证「正文面板」和「就地选择」看到的内容一致。
                for line in SelectableTextPlanner.lines(from: [block]) {
                    let base = attributes(for: line.style, palette: palette)
                    if line.style == .code {
                        // 代码块不解析行内语法（`**` 在代码里是字面量）
                        append(line.text + "\n", base)
                    } else {
                        result.append(inlineAttributed(line.text, base: base, palette: palette))
                        result.append(NSAttributedString(string: "\n", attributes: base))
                    }
                }
            }
        }
        return result
    }

    /// 行内 Markdown：粗体/斜体/行内代码/链接。
    ///
    /// 解析在 DSHKit `InlineMarkdownParser`（确定性、可单测）——Foundation 的
    /// `AttributedString(markdown:)` 在中文夹 `**` 时会整段失效，不能用于正文。
    private static func inlineAttributed(_ text: String,
                                         base: [NSAttributedString.Key: Any],
                                         palette: Palette) -> NSAttributedString {
        let runs = InlineMarkdownParser.runs(from: text)
        guard !runs.isEmpty else { return NSAttributedString(string: text, attributes: base) }
        let baseFont = (base[.font] as? UIFont) ?? UIFont.preferredFont(forTextStyle: .body)
        let output = NSMutableAttributedString()
        for run in runs {
            var attrs = base
            var font = baseFont
            if run.style.contains(.code) {
                font = UIFont.monospacedSystemFont(ofSize: baseFont.pointSize * 0.94, weight: .regular)
                attrs[.backgroundColor] = palette.codeBackground
            } else {
                var traits: UIFontDescriptor.SymbolicTraits = []
                if run.style.contains(.bold) { traits.insert(.traitBold) }
                if run.style.contains(.italic) { traits.insert(.traitItalic) }
                if !traits.isEmpty,
                   let descriptor = baseFont.fontDescriptor.withSymbolicTraits(traits) {
                    font = UIFont(descriptor: descriptor, size: baseFont.pointSize)
                }
            }
            attrs[.font] = font
            if let link = run.link, let url = URL(string: link) {
                attrs[.link] = url
                attrs[.foregroundColor] = palette.link
            }
            output.append(NSAttributedString(string: run.text, attributes: attrs))
        }
        return output
    }

    private static func appendTable(header: [String],
                                    rows: [[String]],
                                    palette: Palette,
                                    into result: NSMutableAttributedString) {
        let columnCount = max(header.count, rows.map(\.count).max() ?? 0)
        guard columnCount > 0 else { return }

        let table = NSTextTable()
        table.numberOfColumns = columnCount
        table.layoutAlgorithm = .automatic
        table.collapsesBorders = true
        table.hidesEmptyCells = false

        let base = UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize,
                                               weight: .regular)
        let headerFont = UIFont.monospacedSystemFont(ofSize: base.pointSize, weight: .semibold)

        var allRows: [(cells: [String], isHeader: Bool)] = []
        if !header.isEmpty { allRows.append((header, true)) }
        allRows.append(contentsOf: rows.map { ($0, false) })

        // 列宽：按内容量出来，再按总宽（气泡内可用宽，保守取 320pt）等比缩放。
        // 为什么不用 `.automatic`：实测制表位不起作用，列会挤在一起（2026-12-02 截图）。
        let padding: CGFloat = 16
        var widths = [CGFloat](repeating: 40, count: columnCount)
        for row in allRows {
            for (index, cell) in row.cells.enumerated() where index < columnCount {
                let size = (cell as NSString).size(withAttributes: [.font: row.isHeader ? headerFont : base])
                widths[index] = max(widths[index], min(size.width + padding, 220))
            }
        }
        let available: CGFloat = 320
        let total = widths.reduce(0, +)
        if total > available {
            let scale = available / total
            widths = widths.map { max(44, $0 * scale) }
        }
        var stops: [NSTextTab] = []
        var offset: CGFloat = 0
        for width in widths {
            offset += width
            stops.append(NSTextTab(textAlignment: .left, location: offset))
        }

        for (rowIndex, row) in allRows.enumerated() {
            let block = NSTextTableBlock(table: table,
                                         startingRow: rowIndex,
                                         rowSpan: 1,
                                         startingColumn: 0,
                                         columnSpan: columnCount)
            block.backgroundColor = row.isHeader ? palette.tableHeaderBackground : .clear
            block.setBorderColor(palette.border)
            block.setWidth(1, type: .absolute, for: .border)
            block.setWidth(8, type: .absolute, for: .padding)

            let paragraph = NSMutableParagraphStyle()
            paragraph.textBlocks = [block]
            paragraph.lineSpacing = 2
            paragraph.tabStops = stops
            paragraph.defaultTabInterval = widths.max() ?? available

            // 单元格之间用制表符分隔，NSTextTable 会按列对齐。
            let cells = (0..<columnCount).map { index in
                index < row.cells.count ? row.cells[index] : ""
            }
            let text = cells.joined(separator: "\t") + "\n"
            result.append(NSAttributedString(string: text, attributes: [
                .font: row.isHeader ? headerFont : base,
                .foregroundColor: palette.text,
                .paragraphStyle: paragraph
            ]))
        }
        // 表格后补一个空行，避免和下段文字贴住
        result.append(NSAttributedString(string: "\n", attributes: [
            .font: UIFont.preferredFont(forTextStyle: .footnote)
        ]))
    }

    private static func attributes(for style: SelectableLine.Style,
                                   palette: Palette) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        switch style {
        case .heading(let level):
            // 与 SwiftUI 版对齐：H1/H2 用 title3 级别，H3 以下 headline。
            let textStyle: UIFont.TextStyle
            switch level {
            case 1: textStyle = .title2
            case 2: textStyle = .title3
            default: textStyle = .headline
            }
            let font = UIFont.preferredFont(forTextStyle: textStyle)
            let weighted = UIFont.systemFont(ofSize: font.pointSize, weight: .semibold)
            return [.font: weighted,
                    .foregroundColor: palette.text,
                    .paragraphStyle: paragraph]
        case .body:
            return [.font: UIFont.preferredFont(forTextStyle: .body),
                    .foregroundColor: palette.text,
                    .paragraphStyle: paragraph]
        case .quote:
            return [.font: UIFont.preferredFont(forTextStyle: .body),
                    .foregroundColor: palette.secondary,
                    .paragraphStyle: paragraph]
        case .code:
            let body = UIFont.preferredFont(forTextStyle: .body)
            return [.font: UIFont.monospacedSystemFont(ofSize: body.pointSize * 0.94, weight: .regular),
                    .foregroundColor: palette.text,
                    .backgroundColor: palette.codeBackground,
                    .paragraphStyle: paragraph]
        case .table:
            let footnote = UIFont.preferredFont(forTextStyle: .footnote)
            return [.font: UIFont.monospacedSystemFont(ofSize: footnote.pointSize, weight: .regular),
                    .foregroundColor: palette.text,
                    .paragraphStyle: paragraph]
        case .divider, .image:
            return [.font: UIFont.preferredFont(forTextStyle: .footnote),
                    .foregroundColor: palette.secondary,
                    .paragraphStyle: paragraph]
        }
    }
}
