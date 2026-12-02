// SelectableMarkdown
//
// 把 Markdown 源文本转成 NSAttributedString，供「点一下就能选」的文本框使用。
// 目标不是排版还原，而是**可选中**：标题加粗、代码块/表格等宽、行内代码等宽。
// 这样用户能跨行、跨段落、跨表格地拖选复制（系统选择器原生能力）。

import Foundation
import UIKit

enum SelectableMarkdown {
    struct Style {
        var fontSize: CGFloat
        var monoFontSize: CGFloat
        var textColor: UIColor
        var secondaryColor: UIColor
        init(fontSize: CGFloat = 16, monoFontSize: CGFloat = 14,
                    textColor: UIColor = .label, secondaryColor: UIColor = .secondaryLabel) {
            self.fontSize = fontSize
            self.monoFontSize = monoFontSize
            self.textColor = textColor
            self.secondaryColor = secondaryColor
        }
    }

    static func attributed(_ markdown: String, style: Style = Style()) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body = UIFont.systemFont(ofSize: style.fontSize)
        let mono = UIFont.monospacedSystemFont(ofSize: style.monoFontSize, weight: .regular)

        var inCode = false
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw
            if line.hasPrefix("```") { inCode.toggle(); continue }

            let isTable = line.hasPrefix("|") || line.hasPrefix("├") || line.contains(" | ")
            let isHeading = line.hasPrefix("#")
            let isQuote = line.hasPrefix("> ")
            let text = line
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")

            var attrs: [NSAttributedString.Key: Any] = [
                .font: (inCode || isTable) ? mono : body,
                .foregroundColor: isQuote ? style.secondaryColor : style.textColor,
            ]
            if isHeading {
                attrs[.font] = UIFont.systemFont(ofSize: style.fontSize + 2, weight: .semibold)
            }
            out.append(NSAttributedString(string: text + "\n", attributes: attrs))
        }
        return out
    }
}
