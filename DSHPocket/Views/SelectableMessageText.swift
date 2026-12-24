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
    /// 点击正文内链接的回调（弹出打开/复制菜单）。
    var onLinkTap: ((URL) -> Void)? = nil
    /// 当前选中的文本（用于「引用」按钮只引用选中的那一段）。
    var onSelectionChange: (String) -> Void = { _ in }
    /// 系统编辑菜单里的「引用」动作（与「拷贝」并列）。
    var onQuoteSelection: (String) -> Void = { _ in }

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

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(onLinkTap: onLinkTap)
        coordinator.onSelectionChange = onSelectionChange
        coordinator.onQuoteSelection = onQuoteSelection
        return coordinator
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var didLocate = false
        var onLinkTap: ((URL) -> Void)?
        var onSelectionChange: ((String) -> Void)?
        var onQuoteSelection: ((String) -> Void)?

        init(onLinkTap: ((URL) -> Void)?) {
            self.onLinkTap = onLinkTap
        }

        func textView(_ textView: UITextView,
                      primaryActionFor textItem: UITextItem,
                      defaultAction: UIAction) -> UIAction? {
            guard case .link(let url) = textItem.content, let onLinkTap else {
                return defaultAction
            }
            return UIAction { _ in onLinkTap(url) }
        }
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
        view.delegate = context.coordinator
        // TextKit 1：NSTextTable 只在 TextKit 1 下渲染。访问 layoutManager 会强制回退。
        _ = view.layoutManager
        // 绿色气泡里默认选区是品牌绿，选中几乎看不见：换成浅薄荷；助手正文则跟随动态品牌文字色（暗黑模式高对比）。
        let linkColor = Self.palette(isUser: isUser).link
        view.tintColor = isUser
            ? PocketTheme.uiLinkOnUserBubble
            : PocketTheme.uiBrandText
        view.linkTextAttributes = [
            .foregroundColor: linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
        view.accessibilityIdentifier = "message-selectable-text"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.onLinkTap = onLinkTap
        context.coordinator.onSelectionChange = onSelectionChange
        context.coordinator.onQuoteSelection = onQuoteSelection
        view.traitOverrides.preferredContentSizeCategory = contentSizeCategory
        let attributed = attributed(markdown, isUser: isUser)
        if view.attributedText.string != attributed.string
            || view.attributedText.length != attributed.length {
            view.attributedText = attributed
        }
        // 2026-12-09 用户反馈：进入选择态时**不要**自动选中一个词（那层高亮多余）。
        // 现在只切到可选中状态，用户想选哪里再长按/拖动，交给 UITextView 自己处理。
        // 之前的自动定位（按触点选词）保留在 selectWord/locate 里，仅作为未来需要时的入口。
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
                      link: PocketTheme.uiBrandText)
    }

    /// 选择模式的内容：按 Markdown 渲染成**富文本**（不是原始源码）。
    ///
    /// 2026-12-09 调整：以前这里刻意原样显示 `**`、`#`、反引号，理由是「选中什么就该看到什么」。
    /// 但用户反馈那样看着乱，要求在渲染结果上选。所以现在做真正的行内解析：
    /// 粗体/斜体/行内代码/删除线/链接都吃进去，代码块整块等宽，表格仍走 NSTextTable。
    private func attributed(_ markdown: String, isUser: Bool) -> NSAttributedString {
        let palette = Self.palette(isUser: isUser)
        let result = NSMutableAttributedString()
        let lines = markdown.components(separatedBy: "\n")
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 1) 表格块：连续的 | 行，走 NSTextTable。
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
                    !row.allSatisfy { cell in
                        let c = cell.trimmingCharacters(in: .whitespaces)
                        return c.isEmpty || c.allSatisfy { $0 == "-" || $0 == ":" }
                    }
                }
                Self.appendTable(header: header, rows: rows, palette: palette, into: result)
                continue
            }

            // 2) 围栏代码块：整块等宽 + 底色，去掉 ``` 标记。
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let fence = String(trimmed.prefix(3))
                index += 1
                var code: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(fence) { index += 1; break }
                    code.append(lines[index])
                    index += 1
                }
                Self.appendCodeBlock(code.joined(separator: "\n"), palette: palette, into: result)
                continue
            }

            // 3) 标题：# / ## / ...
            if let heading = Self.heading(trimmed) {
                let style: UIFont.TextStyle = heading.level <= 2 ? .title2 : (heading.level == 3 ? .title3 : .headline)
                let font = self.font(style, weight: .semibold)
                result.append(Self.inlineAttributed(heading.text,
                                                    font: font,
                                                    color: palette.text,
                                                    palette: palette,
                                                    bold: true))
                result.append(NSAttributedString(string: "\n\n"))
                index += 1
                continue
            }

            // 4) 引用行：去掉 `>`，次级色 + 首行缩进。
            if trimmed.hasPrefix(">") {
                let content = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 3
                paragraph.firstLineHeadIndent = 12
                paragraph.headIndent = 12
                let attr = Self.inlineAttributed(content,
                                                 font: font(.body),
                                                 color: palette.secondary,
                                                 palette: palette,
                                                 bold: false)
                let full = NSMutableAttributedString(attributedString: attr)
                full.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraph]))
                full.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: full.length))
                result.append(full)
                index += 1
                continue
            }

            // 5) 列表项：`- a` / `* a` / `1. a`
            if let item = Self.listItem(trimmed) {
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 3
                paragraph.firstLineHeadIndent = 4
                paragraph.headIndent = 20
                let marker = item.ordered ? "\(item.number). " : "• "
                let attr = NSMutableAttributedString(
                    string: marker,
                    attributes: [.font: font(.body), .foregroundColor: palette.secondary, .paragraphStyle: paragraph]
                )
                let body = Self.inlineAttributed(item.text, font: font(.body), color: palette.text,
                                                 palette: palette, bold: false)
                let bodyCopy = NSMutableAttributedString(attributedString: body)
                if bodyCopy.length > 0 {
                    bodyCopy.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: bodyCopy.length))
                }
                attr.append(bodyCopy)
                attr.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraph]))
                result.append(attr)
                index += 1
                continue
            }

            // 6) 普通段落
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3
            let attr = NSMutableAttributedString(
                attributedString: Self.inlineAttributed(line, font: font(.body), color: palette.text,
                                                        palette: palette, bold: false)
            )
            attr.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraph]))
            if attr.length > 0 {
                attr.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: attr.length))
            }
            result.append(attr)
            index += 1
        }

        return result
    }

    /// 行内解析：**粗体** / *斜体* / `代码` / ~~删除线~~ / [文字](链接)
    /// 不追求完整 CommonMark，只覆盖消息里真会出现的写法。标记本身不进正文。
    private static func inlineAttributed(_ text: String,
                                         font: UIFont,
                                         color: UIColor,
                                         palette: Palette,
                                         bold: Bool) -> NSAttributedString {
        let baseFont = bold ? UIFont.systemFont(ofSize: font.pointSize, weight: .semibold) : font
        let output = NSMutableAttributedString()
        let pattern = #"\*\*(.+?)\*\*|__(.+?)__|`([^`]+)`|\*([^*\n]+)\*|_([^_\n]+)_|~~(.+?)~~|\[([^\]]*)\]\(([^)]*)\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return NSAttributedString(string: text, attributes: [.font: baseFont, .foregroundColor: color])
        }

        let ns = text as NSString
        let plain = { (s: String) -> NSAttributedString in
            let chunk = NSMutableAttributedString(string: s, attributes: [.font: baseFont, .foregroundColor: color])
            let linkMatches = MarkdownLinkDetector.matches(in: s)
            for item in linkMatches {
                let nsRange = NSRange(item.range, in: s)
                chunk.addAttributes([
                    .link: item.url,
                    .foregroundColor: palette.link,
                    .underlineStyle: NSUnderlineStyle.single.rawValue
                ], range: nsRange)
            }
            return chunk
        }

        var cursor = 0
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches {
            if match.range.location > cursor {
                output.append(plain(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))))
            }
            let full = match.range
            func group(_ i: Int) -> String? {
                guard i < match.numberOfRanges, match.range(at: i).location != NSNotFound else { return nil }
                return ns.substring(with: match.range(at: i))
            }
            if let boldText = group(1) ?? group(2) {
                output.append(NSAttributedString(string: boldText, attributes: [
                    .font: UIFont.systemFont(ofSize: baseFont.pointSize, weight: .bold),
                    .foregroundColor: color
                ]))
            } else if let code = group(3) {
                let mono = UIFont.monospacedSystemFont(ofSize: baseFont.pointSize * 0.94, weight: .regular)
                // 用户反馈：选择态里代码不要底色，只保留等宽；整段是链接时设为可点链接。
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: mono,
                    .foregroundColor: color
                ]
                if let url = MarkdownLinkDetector.exactWebURL(from: code) {
                    attrs[.link] = url
                    attrs[.foregroundColor] = palette.link
                    attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                output.append(NSAttributedString(string: code, attributes: attrs))
            } else if let italic = group(4) ?? group(5) {
                let italicFont = baseFont.withTraits(.traitItalic) ?? baseFont
                output.append(NSAttributedString(string: italic, attributes: [
                    .font: italicFont,
                    .foregroundColor: color
                ]))
            } else if let strike = group(6) {
                output.append(NSAttributedString(string: strike, attributes: [
                    .font: baseFont,
                    .foregroundColor: color,
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue
                ]))
            } else if let label = group(7) {
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: baseFont,
                    .foregroundColor: palette.link,
                    .underlineStyle: NSUnderlineStyle.single.rawValue
                ]
                if let rawDest = group(8).map(MarkdownImageDestination.unwrap), !rawDest.isEmpty {
                    let parsedURL = URL(string: rawDest)
                        ?? rawDest.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:))
                    if let parsedURL {
                        attrs[.link] = parsedURL
                    }
                }
                output.append(NSAttributedString(string: label, attributes: attrs))
            }
            cursor = full.location + full.length
        }
        if cursor < ns.length {
            output.append(plain(ns.substring(from: cursor)))
        }
        return output
    }

    private static func appendCodeBlock(_ code: String, palette: Palette, into result: NSMutableAttributedString) {
        guard !code.isEmpty else { return }
        let mono = UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize * 0.94,
                                               weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        paragraph.firstLineHeadIndent = 8
        paragraph.headIndent = 8
        // 用户反馈：选择态里代码块不要整块灰底。
        result.append(NSAttributedString(string: code + "\n", attributes: [
            .font: mono,
            .foregroundColor: palette.text,
            .paragraphStyle: paragraph
        ]))
    }

    private static func heading(_ line: String) -> (level: Int, text: String)? {
        guard line.hasPrefix("#") else { return nil }
        var level = 0
        for ch in line { if ch == "#" { level += 1 } else { break } }
        guard level >= 1, level <= 6 else { return nil }
        let rest = line.dropFirst(level)
        guard rest.hasPrefix(" ") else { return nil }
        return (level, String(rest.dropFirst()).trimmingCharacters(in: .whitespaces))
    }

    private static func listItem(_ line: String) -> (ordered: Bool, number: Int, text: String)? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
            return (false, 0, String(line.dropFirst(2)))
        }
        let parts = line.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2, let n = Int(parts[0]), n > 0, parts[1].hasPrefix(" ") {
            return (true, n, String(parts[1].dropFirst()))
        }
        return nil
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

private extension UIFont {
    /// 生成斜体等变体；系统字体没有斜体字面时返回 nil，调用方回退原字体。
    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont? {
        guard let descriptor = fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(traits)) else {
            return nil
        }
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}
