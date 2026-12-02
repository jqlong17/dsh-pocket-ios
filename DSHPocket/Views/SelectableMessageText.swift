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
    /// 长按那一刻的触点（切换前内容的局部坐标）。
    var initialSelectionPoint: CGPoint?
    /// 切换前的内容高度：用来把「按在旧内容的位置」按比例映射到新内容。
    var renderedHeight: CGFloat = 0
    /// 触点对应的原文字符偏移（逐行映射得出，优先于比例映射）。
    var initialSelectionOffset: Int?

    @AppStorage(TextSizePreference.storageKey) private var textSizeRaw = TextSizePreference.small.rawValue

    /// 与 App 的字号偏好对齐：SwiftUI 用 `.dynamicTypeSize`，UITextView 不继承，
    /// 不显式换算的话选择视图会比正文大一档（用户 2026-12-02 实测）。
    private var contentSizeCategory: UIContentSizeCategory {
        switch TextSizePreference(rawValue: textSizeRaw) ?? .small {
        case .small: return .small
        case .medium: return .medium
        case .large: return .large
        }
    }

    private func font(_ textStyle: UIFont.TextStyle, weight: UIFont.Weight = .regular) -> UIFont {
        let base: CGFloat
        switch textStyle {
        case .title2: base = 22
        case .title3: base = 20
        case .headline: base = 17
        case .footnote: base = 13
        case .caption2: base = 11
        default: base = 17
        }
        let system = UIFont.systemFont(ofSize: base, weight: weight)
        let trait = UITraitCollection(preferredContentSizeCategory: contentSizeCategory)
        return UIFontMetrics(forTextStyle: textStyle).scaledFont(for: system, compatibleWith: trait)
    }

    private func monospaced(_ textStyle: UIFont.TextStyle) -> UIFont {
        let base = font(textStyle)
        let trait = UITraitCollection(preferredContentSizeCategory: contentSizeCategory)
        let mono = UIFont.monospacedSystemFont(ofSize: base.pointSize, weight: .regular)
        return UIFontMetrics(forTextStyle: textStyle).scaledFont(for: mono, compatibleWith: trait)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var didLocate = false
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
        view.traitOverrides.preferredContentSizeCategory = contentSizeCategory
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
        view.traitOverrides.preferredContentSizeCategory = contentSizeCategory
        let attributed = attributed(markdown, isUser: isUser)
        if view.attributedText.string != attributed.string
            || view.attributedText.length != attributed.length {
            view.attributedText = attributed
        }
        guard !context.coordinator.didLocate else { return }
        if let offset = initialSelectionOffset {
            context.coordinator.didLocate = true
            DispatchQueue.main.async { Self.selectWord(at: offset, in: view) }
        } else if let point = initialSelectionPoint {
            context.coordinator.didLocate = true
            DispatchQueue.main.async {
                Self.locate(point: point, in: view, renderedHeight: renderedHeight)
            }
        }
    }

    /// 按原文偏移选中该处的词（逐行映射的入口，优先于比例映射）。
    private static func selectWord(at offset: Int, in view: UITextView) {
        view.layoutIfNeeded()
        let length = (view.text as NSString).length
        guard length > 0 else { return }
        let clamped = min(max(offset, 0), length - 1)
        let range: UITextRange?
        if let position = view.position(from: view.beginningOfDocument, offset: clamped) {
            range = view.tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: .storage(.forward))
                ?? view.tokenizer.rangeEnclosingPosition(position, with: .paragraph, inDirection: .storage(.forward))
        } else {
            range = nil
        }
        guard let range else {
            view.selectedRange = NSRange(location: clamped, length: 0)
            return
        }
        let start = view.offset(from: view.beginningOfDocument, to: range.start)
        let count = view.offset(from: range.start, to: range.end)
        view.selectedRange = NSRange(location: start, length: count)
        view.becomeFirstResponder()
        reveal(range: range, in: view)
    }

    /// 把「在旧内容里按下的位置」按高度比例映射到新内容，选中那里的词并滚进可视区。
    private static func locate(point: CGPoint, in view: UITextView, renderedHeight: CGFloat) {
        view.layoutIfNeeded()
        let newHeight = max(view.bounds.height, 1)
        let ratio = renderedHeight > 0 ? newHeight / renderedHeight : 1
        let mapped = CGPoint(x: min(max(point.x, 0), max(view.bounds.width - 1, 0)),
                             y: min(max(point.y * ratio, 0), max(newHeight - 1, 0)))
        guard let position = view.closestPosition(to: mapped) else { return }
        guard let range = view.tokenizer.rangeEnclosingPosition(position, with: .word,
                                                                inDirection: .storage(.forward)) else { return }
        let start = view.offset(from: view.beginningOfDocument, to: range.start)
        let length = view.offset(from: range.start, to: range.end)
        view.selectedRange = NSRange(location: start, length: length)
        view.becomeFirstResponder()
        reveal(range: range, in: view)
    }

    /// 把选区滚进外层滚动视图的可视区（留一点上下文）。
    private static func reveal(range: UITextRange, in view: UITextView) {
        let caret = view.caretRect(for: range.start)
        guard !caret.isNull, let scrollView = view.enclosingScrollView() else { return }
        let rect = view.convert(caret, to: scrollView)
        let visible = scrollView.bounds.insetBy(dx: 0, dy: 120)
        guard !visible.contains(rect) else { return }
        var target = scrollView.contentOffset
        target.y += rect.minY - visible.minY - 20
        target.y = max(0, min(target.y, max(scrollView.contentSize.height - scrollView.bounds.height, 0)))
        scrollView.setContentOffset(target, animated: false)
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

    /// 选择模式的内容：**原始 Markdown 原样显示**（`**`、`#`、反引号都保留），
    /// 只有表格仍按表格渲染（边框 + 表头底色 + 列对齐），因为原始 `| --- |` 不可读。
    /// 不做任何行内高亮（用户明确不要）。
    private func attributed(_ markdown: String, isUser: Bool) -> NSAttributedString {
        let palette = Self.palette(isUser: isUser)
        var result = NSMutableAttributedString()

        let bodyFont = font(.body)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let base: [NSAttributedString.Key: Any] = [
            .font: bodyFont,
            .foregroundColor: palette.text,
            .paragraphStyle: paragraph
        ]

        func appendRaw(_ line: String) {
            result.append(NSAttributedString(string: line + "\n", attributes: base))
        }

        let lines = markdown.components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // 表格块：连续的 | 行。第一行表头，第二行分隔线（跳过），其余为数据行。
            if trimmed.hasPrefix("|"), trimmed.contains("|") {
                var tableLines: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    guard candidate.hasPrefix("|") else { break }
                    tableLines.append(candidate)
                    index += 1
                }
                let parsed = tableLines.map { Self.splitRow($0) }
                guard let header = parsed.first else { continue }
                let rows = Array(parsed.dropFirst()).filter { row in
                    // 跳过 | --- | --- | 这种分隔行
                    !row.allSatisfy { cell in
                        let c = cell.trimmingCharacters(in: .whitespaces)
                        return c.isEmpty || c.allSatisfy { $0 == "-" || $0 == ":" }
                    }
                }
                Self.appendTable(header: header, rows: rows, palette: palette, into: result)
                continue
            }
            appendRaw(line)
            index += 1
        }
        return result
    }

    /// 把 `| a | b |` 拆成 ["a", "b"]（去掉首尾空段）。
    private static func splitRow(_ line: String) -> [String] {
        var cells = line.components(separatedBy: "|")
        if cells.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeFirst() }
        if cells.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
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

}


private extension UIView {
    func enclosingScrollView() -> UIScrollView? {
        var current: UIView? = superview
        while let view = current {
            if let scroll = view as? UIScrollView { return scroll }
            current = view.superview
        }
        return nil
    }
}
