import Foundation

/// 对话消息中的链接识别与操作描述（纯 Foundation，跨普通阅读态与选择态共用）。
///
/// 解决两类高频痛点：
/// 1. 模型常直接输出裸链接（`https://...`）或反引号包裹的链接（`` `https://...` ``），
///    CommonMark 默认不会把它们转成可点链接；
/// 2. 中文语境下裸链接常紧跟中文标点或括号（`打开 https://a.com/x，然后`），
///    必须精准剥离尾部非 URL 标点，同时保留成对括号（如 Wikipedia 链接）。
public enum MarkdownLinkDetector {
    public struct LinkMatch: Equatable, Sendable {
        public let range: Range<String.Index>
        public let urlString: String
        public let url: URL

        public init(range: Range<String.Index>, urlString: String, url: URL) {
            self.range = range
            self.urlString = urlString
            self.url = url
        }
    }

    public struct ActionDescriptor: Equatable, Sendable {
        public let url: URL
        public let shortTitle: String
        public let displayTitle: String
        public let canOpenExternally: Bool
        public let isFileURL: Bool
        public let primaryCopyText: String
        public let secondaryCopyText: String?

        public init(
            url: URL,
            shortTitle: String,
            displayTitle: String,
            canOpenExternally: Bool,
            isFileURL: Bool,
            primaryCopyText: String,
            secondaryCopyText: String?
        ) {
            self.url = url
            self.shortTitle = shortTitle
            self.displayTitle = displayTitle
            self.canOpenExternally = canOpenExternally
            self.isFileURL = isFileURL
            self.primaryCopyText = primaryCopyText
            self.secondaryCopyText = secondaryCopyText
        }
    }

    private static let stopCharacters: Set<Character> = [
        " ", "\t", "\n", "\r",
        "<", ">", "\"", "'", "`",
        "「", "」", "『", "』", "【", "】", "《", "》", "（", "）",
        "　"
    ]

    private static let trailingTrimCharacters: Set<Character> = [
        ".", ",", ";", ":", "!", "?",
        "。", "，", "、", "；", "：", "！", "？",
        "\"", "'", "`", "~"
    ]

    /// 扫描纯文本里的裸 `http://` / `https://` 链接。
    public static func matches(in text: String) -> [LinkMatch] {
        guard text.contains("://") else { return [] }
        var results: [LinkMatch] = []
        var searchStart = text.startIndex

        while searchStart < text.endIndex {
            guard let schemeStart = nextWebSchemeRange(in: text, from: searchStart) else { break }
            let start = schemeStart.lowerBound
            var end = schemeStart.upperBound

            while end < text.endIndex {
                let ch = text[end]
                if ch.isWhitespace || stopCharacters.contains(ch) || isCJKBoundary(ch) {
                    break
                }
                end = text.index(after: end)
            }

            let trimmedEnd = trimTrailingBoundary(in: text, start: start, end: end)
            if trimmedEnd > schemeStart.upperBound {
                let raw = String(text[start..<trimmedEnd])
                if let url = validatedWebURL(from: raw) {
                    results.append(LinkMatch(range: start..<trimmedEnd, urlString: raw, url: url))
                }
            }
            searchStart = max(trimmedEnd, schemeStart.upperBound)
        }
        return results
    }

    /// 判断整段行内代码是否本身就是一个独立的 `http://` 或 `https://` 链接。
    /// 普通文件名（`data.json`）、域名片段（`r2.dev`）与命令均返回 `nil`。
    public static func exactWebURL(from codeSpan: String) -> URL? {
        var trimmed = codeSpan.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<"), trimmed.hasSuffix(">"), trimmed.count > 2 {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        return validatedWebURL(from: trimmed)
    }

    /// 为点按链接后的操作面板生成展示文案与动作语义。
    public static func actionDescriptor(for url: URL) -> ActionDescriptor {
        let scheme = url.scheme?.lowercased() ?? ""
        if url.isFileURL {
            let path = url.path
            let name = url.lastPathComponent
            return ActionDescriptor(
                url: url,
                shortTitle: name.isEmpty ? (path.isEmpty ? url.absoluteString : path) : name,
                displayTitle: path.isEmpty ? url.absoluteString : path,
                canOpenExternally: false,
                isFileURL: true,
                primaryCopyText: path.isEmpty ? url.absoluteString : path,
                secondaryCopyText: url.absoluteString
            )
        }
        let openable = scheme == "http" || scheme == "https" || scheme == "mailto" || scheme == "tel"
        let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ActionDescriptor(
            url: url,
            shortTitle: host.isEmpty ? url.absoluteString : host,
            displayTitle: url.absoluteString,
            canOpenExternally: openable,
            isFileURL: false,
            primaryCopyText: url.absoluteString,
            secondaryCopyText: nil
        )
    }

    // MARK: - Helpers

    private static func nextWebSchemeRange(in text: String, from start: String.Index) -> Range<String.Index>? {
        let http = text.range(of: "http://", options: [.caseInsensitive], range: start..<text.endIndex)
        let https = text.range(of: "https://", options: [.caseInsensitive], range: start..<text.endIndex)
        switch (http, https) {
        case (let a?, let b?): return a.lowerBound <= b.lowerBound ? a : b
        case (let a?, nil): return a
        case (nil, let b?): return b
        case (nil, nil): return nil
        }
    }

    private static func trimTrailingBoundary(in text: String, start: String.Index, end: String.Index) -> String.Index {
        var curEnd = end
        while curEnd > start {
            let prev = text.index(before: curEnd)
            let ch = text[prev]
            if trailingTrimCharacters.contains(ch) {
                curEnd = prev
                continue
            }
            if ch == ")" {
                let slice = text[start..<curEnd]
                let openCount = slice.filter { $0 == "(" }.count
                let closeCount = slice.filter { $0 == ")" }.count
                if closeCount > openCount {
                    curEnd = prev
                    continue
                }
            }
            if ch == "]" {
                let slice = text[start..<curEnd]
                let openCount = slice.filter { $0 == "[" }.count
                let closeCount = slice.filter { $0 == "]" }.count
                if closeCount > openCount {
                    curEnd = prev
                    continue
                }
            }
            break
        }
        return curEnd
    }

    private static func isCJKBoundary(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0x3000...0x303F).contains(v)
            || (0xFF00...0xFFEF).contains(v)
    }

    private static func validatedWebURL(from raw: String) -> URL? {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }
}
