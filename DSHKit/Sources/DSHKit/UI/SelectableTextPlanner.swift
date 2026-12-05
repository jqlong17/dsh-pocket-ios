import Foundation

/// 「选择文本」面板里的一行：纯文本 + 样式标记。
///
/// 为什么需要这一层：SwiftUI 的 `.textSelection` 只能在一个 `Text` 内部选，
/// 而消息里的表格/代码块是独立视图，拖选到那里就断。要「选中整条」只能把整条内容
/// 交给一个 `UITextView`——本类型负责把块级 Markdown 拍平成**一段可读文本**，
/// 样式只带标记，真正的字体/底色由 App 层映射（DSHKit 不能 import UIKit）。
public struct SelectableLine: Equatable, Sendable {
    public enum Style: Equatable, Sendable {
        /// 标题：1/2/3+ 分别映射到不同字号（App 层决定具体字体）。
        case heading(level: Int)
        case body
        case quote
        case code
        case table
        case divider
        case image
    }

    public let text: String
    public let style: Style

    public init(text: String, style: Style) {
        self.text = text
        self.style = style
    }
}

public enum SelectableTextPlanner {
    /// 块 → 行。块之间空一行；文本类块内部按行拆开，保证「一段一个换行」的可选性。
    public static func lines(from blocks: [MarkdownBlock]) -> [SelectableLine] {
        var lines: [SelectableLine] = []

        func appendBlock(_ new: [SelectableLine]) {
            guard !new.isEmpty else { return }
            if !lines.isEmpty { lines.append(SelectableLine(text: "", style: .body)) }
            lines.append(contentsOf: new)
        }

        for block in blocks {
            switch block {
            case .heading(let level, let text):
                appendBlock([SelectableLine(text: text, style: .heading(level: level))])

            case .paragraph(let text):
                appendBlock(text.components(separatedBy: "\n").map {
                    SelectableLine(text: $0, style: .body)
                })

            case .listItem(let marker, let text, let depth):
                let indent = String(repeating: "  ", count: max(0, depth))
                let parts = text.components(separatedBy: "\n")
                var block: [SelectableLine] = []
                for (index, part) in parts.enumerated() {
                    // 首行带项目符号，续行对齐到文字起点（文本流里做不了真正的悬挂缩进）。
                    let prefix = index == 0 ? "\(marker) " : "  "
                    block.append(SelectableLine(text: indent + prefix + part, style: .body))
                }
                appendBlock(block)

            case .quote(let text):
                appendBlock(text.components(separatedBy: "\n").map {
                    SelectableLine(text: "▍\($0)", style: .quote)
                })

            case .code(let code, _):
                // 代码块保留原样（含缩进），每行一个段落，选中时不会变成一整坨。
                appendBlock(code.components(separatedBy: "\n").map {
                    SelectableLine(text: $0, style: .code)
                })

            case .table(let header, let rows):
                var block: [SelectableLine] = []
                if !header.isEmpty {
                    block.append(SelectableLine(text: header.joined(separator: " | "), style: .table))
                }
                for row in rows {
                    block.append(SelectableLine(text: row.joined(separator: " | "), style: .table))
                }
                appendBlock(block)

            case .image(_, let alt):
                appendBlock([SelectableLine(text: alt.isEmpty ? "[图片]" : "[图片：\(alt)]", style: .image)])

            case .divider:
                appendBlock([SelectableLine(text: "———", style: .divider)])
            }
        }
        return lines
    }

    /// 直接给 `UITextView` 用的纯文本（复制时也用同一份）。
    public static func plainText(from blocks: [MarkdownBlock]) -> String {
        lines(from: blocks).map(\.text).joined(separator: "\n")
    }
}
