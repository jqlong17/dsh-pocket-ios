// MarkdownRenderCache
//
// 富文本与代码语法高亮的二级 NSCache 缓存：
// 1. 收到系统内存警告自动驱逐，保持低内存占用；
// 2. 内部全部使用 SwiftUI / UIKit 动态语义色（Light / Dark 自动适配），同一份缓存明暗通用；
// 3. 避免滚动、状态更新或重复进入会话时反复构造 AttributedString。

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

    /// 行内 Markdown 富文本（含粗体/斜体/链接下划线/行内代码柔和底色），带 NSCache 缓存。
    static func inlineAttributed(_ text: String, foreground: Color) -> AttributedString {
        let isOnUserBubble = (foreground == .white)
        let key = "\(isOnUserBubble ? "U" : "A")\u{001F}\(text)" as NSString
        if let hit = inlineCache.object(forKey: key) {
            return hit.value
        }

        let built = buildInlineAttributed(text, foreground: foreground, isOnUserBubble: isOnUserBubble)
        inlineCache.setObject(AttributedBox(built), forKey: key)
        return built
    }

    /// 轻量纯 Swift 语法高亮代码富文本（明暗双态动态语义色，用户绿气泡内保持纯白高对比）。
    static func highlightedCode(_ code: String, language: String?, isOnUserBubble: Bool) -> AttributedString {
        let key = "\(isOnUserBubble ? "U" : "A")\u{001F}\(language ?? "")\u{001F}\(code)" as NSString
        if let hit = codeCache.object(forKey: key) {
            return hit.value
        }

        let built = buildHighlightedCode(code, language: language, isOnUserBubble: isOnUserBubble)
        codeCache.setObject(AttributedBox(built), forKey: key)
        return built
    }

    private static func buildInlineAttributed(_ text: String,
                                              foreground: Color,
                                              isOnUserBubble: Bool) -> AttributedString {
        guard var attributed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else {
            var plain = AttributedString(text)
            plain.foregroundColor = foreground
            return plain
        }

        let inlineCodeBg: Color = isOnUserBubble
            ? Color.white.opacity(0.18)
            : Color(uiColor: .secondarySystemFill)

        for run in attributed.runs {
            let isLink = run.link != nil || run.attachment != nil
            let isCode = run.inlinePresentationIntent?.contains(.code) == true
            attributed[run.range].foregroundColor = foreground
            if isLink {
                attributed[run.range].underlineStyle = .single
            }
            if isCode {
                attributed[run.range].font = .system(.callout, design: .monospaced)
                attributed[run.range].backgroundColor = inlineCodeBg
            }
        }
        return attributed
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
            segment.foregroundColor = color(for: span.kind)
            result.append(segment)
        }
        return result
    }

    private static func color(for kind: CodeTokenKind) -> Color {
        switch kind {
        case .plain:
            return .primary
        case .keyword:
            return Color(uiColor: .systemPurple)
        case .string:
            return Color(uiColor: .systemRed)
        case .comment:
            return Color(uiColor: .secondaryLabel)
        case .number:
            return Color(uiColor: .systemBlue)
        case .type:
            return Color(uiColor: .systemTeal)
        }
    }
}
