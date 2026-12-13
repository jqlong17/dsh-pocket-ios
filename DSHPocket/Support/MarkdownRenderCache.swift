// MarkdownRenderCache
//
// 富文本与代码语法高亮的二级 NSCache 缓存：
// 1. 收到系统内存警告自动驱逐，保持低内存占用；
// 2. 内部全部使用 SwiftUI / UIKit 动态语义色（Light / Dark 自动适配），同一份缓存明暗通用；
// 3. 行内代码不加灰底块（遵循 ChatHeadingStyle 实测结论，纯等宽 + 0.94× 即可清晰区分）；
// 4. 代码高亮采用「配色 A：极简翡翠绿 + 灰阶」，全站视觉严格收敛在黑白灰 + 品牌翡翠绿双色体系内。

import SwiftUI
import UIKit
import DSHKit

enum MarkdownRenderCache {
    private final class AttributedBox: NSObject {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    private static let inlineCache: NSCache<NSString, AttributedBox> = {
        let cache = NSCache<NSString, AttributedBox>()
        cache.countLimit = 300
        return cache
    }()

    private static let codeCache: NSCache<NSString, AttributedBox> = {
        let cache = NSCache<NSString, AttributedBox>()
        cache.countLimit = 128
        return cache
    }()

    /// 行内 Markdown 富文本（粗体/斜体/链接高亮与自动识别/纯等宽行内代码），带 NSCache 缓存。
    static func inlineAttributed(_ text: String, foreground: Color, toneKey: String? = nil) -> AttributedString {
        let bucket = toneKey ?? (foreground == .white ? "U" : "A")
        let key = "\(bucket)\u{001F}\(text)" as NSString
        if let hit = inlineCache.object(forKey: key) {
            return hit.value
        }

        let built = buildInlineAttributed(text, foreground: foreground)
        inlineCache.setObject(AttributedBox(built), forKey: key)
        return built
    }

    /// 精简模式纯文本段落的自动链接富文本。
    static func autoLinkedPlainText(_ text: String, foreground: Color) -> AttributedString {
        let bucket = foreground == .white ? "UP" : "AP"
        let key = "\(bucket)\u{001F}\(text)" as NSString
        if let hit = inlineCache.object(forKey: key) {
            return hit.value
        }
        var attributed = AttributedString(text)
        attributed.foregroundColor = foreground
        applyBareURLs(in: &attributed,
                      range: attributed.startIndex..<attributed.endIndex,
                      linkColor: linkColor(for: foreground))
        inlineCache.setObject(AttributedBox(attributed), forKey: key)
        return attributed
    }

    /// 配色 A（极简翡翠绿 + 灰阶）代码高亮富文本；用户绿气泡内保持高对比纯白。
    static func highlightedCode(_ code: String, language: String?, isOnUserBubble: Bool) -> AttributedString {
        let key = "\(isOnUserBubble ? "U" : "A")\u{001F}\(language ?? "")\u{001F}\(code)" as NSString
        if let hit = codeCache.object(forKey: key) {
            return hit.value
        }

        let built = buildHighlightedCode(code, language: language, isOnUserBubble: isOnUserBubble)
        codeCache.setObject(AttributedBox(built), forKey: key)
        return built
    }

    private static func linkColor(for foreground: Color) -> Color {
        foreground == .white ? PocketTheme.linkOnUserBubble : PocketTheme.brandText
    }

    private static func buildInlineAttributed(_ text: String, foreground: Color) -> AttributedString {
        let accent = linkColor(for: foreground)
        guard var attributed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else {
            var plain = AttributedString(text)
            plain.foregroundColor = foreground
            applyBareURLs(in: &plain, range: plain.startIndex..<plain.endIndex, linkColor: accent)
            return plain
        }

        // 先收集未标记链接的区间，避免遍历 runs 时修改属性导致迭代器失效。
        var bareScanRanges: [Range<AttributedString.Index>] = []
        var codeLinkTargets: [(Range<AttributedString.Index>, URL)] = []

        for run in attributed.runs {
            let isLink = run.link != nil || run.attachment != nil
            let isCode = run.inlinePresentationIntent?.contains(.code) == true
            if isLink {
                attributed[run.range].foregroundColor = accent
                attributed[run.range].underlineStyle = .single
            } else {
                attributed[run.range].foregroundColor = foreground
            }
            if isCode {
                // 不加灰底色块，保持正文清透无斑驳（对齐当年 Textual ChatStructuredStyle）。
                attributed[run.range].font = .system(.callout, design: .monospaced)
                if !isLink {
                    let spanText = String(attributed[run.range].characters)
                    if let url = MarkdownLinkDetector.exactWebURL(from: spanText) {
                        codeLinkTargets.append((run.range, url))
                    }
                }
            } else if !isLink {
                bareScanRanges.append(run.range)
            }
        }

        for (range, url) in codeLinkTargets {
            attributed[range].link = url
            attributed[range].foregroundColor = accent
            attributed[range].underlineStyle = .single
        }
        for range in bareScanRanges {
            applyBareURLs(in: &attributed, range: range, linkColor: accent)
        }
        return attributed
    }

    private static func applyBareURLs(in attributed: inout AttributedString,
                                      range: Range<AttributedString.Index>,
                                      linkColor: Color) {
        let sliceText = String(attributed[range].characters)
        let matches = MarkdownLinkDetector.matches(in: sliceText)
        guard !matches.isEmpty else { return }
        for match in matches {
            let startOffset = sliceText.distance(from: sliceText.startIndex, to: match.range.lowerBound)
            let endOffset = sliceText.distance(from: sliceText.startIndex, to: match.range.upperBound)
            let attrStart = attributed.characters.index(range.lowerBound, offsetBy: startOffset)
            let attrEnd = attributed.characters.index(range.lowerBound, offsetBy: endOffset)
            let attrRange = attrStart..<attrEnd
            attributed[attrRange].link = match.url
            attributed[attrRange].foregroundColor = linkColor
            attributed[attrRange].underlineStyle = .single
        }
    }

    private static func buildHighlightedCode(_ code: String,
                                             language: String?,
                                             isOnUserBubble: Bool) -> AttributedString {
        if isOnUserBubble {
            var plain = AttributedString(code)
            plain.foregroundColor = .white
            return plain
        }

        let spans = CodeSyntaxCache.spans(for: code, language: language)
        var result = AttributedString()
        for span in spans {
            var segment = AttributedString(span.text)
            switch span.kind {
            case .plain, .number:
                segment.foregroundColor = .primary
            case .keyword, .type:
                // 品牌墨绿（浅色）/ 柔薄荷绿（深色），与全站视觉体系完全统一。
                segment.foregroundColor = PocketTheme.brandText
            case .string:
                segment.foregroundColor = .primary.opacity(0.76)
            case .comment:
                segment.foregroundColor = .secondary
                segment.font = .system(.footnote, design: .monospaced).italic()
            }
            result.append(segment)
        }
        return result
    }
}
