// MarkdownBlockSpacing
//
// 复刻 Textual ChatHeadingStyle 的出版级非对称块间距：
// 标题上方拉开（12pt）与前段区分，标题下方收紧（4pt）紧贴自己管辖的正文，
// 告别一刀切等距 VStack(spacing: 12) 导致的标题漂浮与页面松散。

import CoreGraphics

public enum MarkdownBlockKind: Equatable, Sendable {
    case heading
    case paragraph
    case quote
    case list
    case code
    case table
    case image
    case divider
}

public enum MarkdownBlockSpacing {
    public static func topPadding(previous: MarkdownBlockKind?, current: MarkdownBlockKind) -> CGFloat {
        guard let previous else { return 0 }
        // 标题下方紧贴自己管辖的正文/列表/代码块
        if previous == .heading { return 4 }
        // 新标题上方适当拉开，形成章节呼吸感
        if current == .heading { return 12 }
        // 结构化块（代码、表格、图片）前后略加 1pt 呼吸感
        if current == .code || current == .table || current == .image
            || previous == .code || previous == .table || previous == .image {
            return 9
        }
        return 8
    }
}
