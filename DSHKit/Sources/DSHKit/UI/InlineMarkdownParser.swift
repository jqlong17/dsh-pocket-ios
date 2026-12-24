import Foundation

/// 行内 Markdown 的一段：文字 + 强调位 + 可选链接。
///
/// 为什么不用 Foundation 的 `AttributedString(markdown:)`：
/// 它按 CommonMark 的 Unicode 强调规则判断，**中文夹 `**` 时会整段失效**，例如
/// `前**表格（含 H1/H2）**后` 会被原样输出（2026-12-02 实测，见测试用例）。
/// 中文是本项目的主要语言，这种失败用户每天都会遇到，所以这里做一个确定性解析：
/// 只认最常用的四种写法，行为可预测、可单测。
public struct InlineMarkdownRun: Equatable, Sendable {
    public struct Style: OptionSet, Sendable, Equatable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let bold = Style(rawValue: 1 << 0)
        public static let italic = Style(rawValue: 1 << 1)
        public static let code = Style(rawValue: 1 << 2)
    }

    public let text: String
    public let style: Style
    public let link: String?

    public init(text: String, style: Style = [], link: String? = nil) {
        self.text = text
        self.style = style
        self.link = link
    }
}

public enum InlineMarkdownParser {
    /// 解析顺序：**代码段先抽成占位符** → 链接 → 粗体 → 斜体 → 还原代码段。
    ///
    /// 为什么代码段要先抽出来：`**说明 \`code\`**` 这种「强调里包代码」很常见；
    /// 若边扫边处理，代码前的 `**` 会落进普通文本段导致配对失败。先换成占位符，
    /// 强调就能跨越它配对，最后再把占位符换回代码 run。
    public static func runs(from text: String) -> [InlineMarkdownRun] {
        let (working, codes) = extractCodeSpans(text)
        let parsed = parseLinksAndEmphasis(working, base: [])
        return expandCodeSpans(parsed, codes: codes)
    }

    // MARK: - 代码段占位

    private static func extractCodeSpans(_ text: String) -> (String, [String]) {
        var working = ""
        var codes: [String] = []
        var index = text.startIndex
        while index < text.endIndex {
            let rest = text[index...]
            if rest.first == "`", let close = rest.dropFirst().firstIndex(of: "`") {
                codes.append(String(rest[rest.index(after: index)..<close]))
                working.append(contentsOf: "\(Self.markerOpen)\(codes.count - 1)\(Self.markerClose)")
                index = text.index(after: close)
            } else {
                working.append(text[index])
                index = text.index(after: index)
            }
        }
        return (working, codes)
    }

    private static let markerOpen: Character = "\u{E000}"
    private static let markerClose: Character = "\u{E001}"

    private static func expandCodeSpans(_ runs: [InlineMarkdownRun], codes: [String]) -> [InlineMarkdownRun] {
        guard !codes.isEmpty else { return merged(runs) }
        var output: [InlineMarkdownRun] = []
        for run in runs {
            var buffer = ""
            var index = run.text.startIndex
            while index < run.text.endIndex {
                if run.text[index] == markerOpen,
                   let close = run.text[index...].firstIndex(of: markerClose) {
                    if !buffer.isEmpty {
                        output.append(InlineMarkdownRun(text: buffer, style: run.style, link: run.link))
                        buffer.removeAll()
                    }
                    let digits = String(run.text[run.text.index(after: index)..<close])
                    if let codeIndex = Int(digits), codeIndex < codes.count {
                        output.append(InlineMarkdownRun(text: codes[codeIndex],
                                                        style: run.style.union(.code),
                                                        link: run.link))
                    }
                    index = run.text.index(after: close)
                } else {
                    buffer.append(run.text[index])
                    index = run.text.index(after: index)
                }
            }
            if !buffer.isEmpty {
                output.append(InlineMarkdownRun(text: buffer, style: run.style, link: run.link))
            }
        }
        return merged(output)
    }

    // MARK: - 链接与强调

    private static func parseLinksAndEmphasis(_ text: String,
                                              base: InlineMarkdownRun.Style) -> [InlineMarkdownRun] {
        var output: [InlineMarkdownRun] = []
        var buffer = ""
        var index = text.startIndex

        func flushBuffer() {
            guard !buffer.isEmpty else { return }
            output.append(contentsOf: emphasisRuns(buffer, base: base))
            buffer.removeAll()
        }

        while index < text.endIndex {
            let rest = text[index...]
            if rest.first == "[",
               let closeBracket = rest.firstIndex(of: "]"),
               text.index(after: closeBracket) < text.endIndex,
               text[text.index(after: closeBracket)] == "(",
               let parsedDest = Self.parseLinkDestination(in: text, from: text.index(after: text.index(after: closeBracket))) {
                flushBuffer()
                let label = String(text[text.index(after: index)..<closeBracket])
                output.append(contentsOf: parseLinksAndEmphasis(label, base: base).map {
                    InlineMarkdownRun(text: $0.text, style: $0.style, link: parsedDest.destination)
                })
                index = text.index(after: parsedDest.closeParen)
                continue
            }
            buffer.append(text[index])
            index = text.index(after: index)
        }
        flushBuffer()
        return output
    }

    /// 解析 `(...)` 内的链接目标，支持 `<...>` 尖括号与文件名中的成对括号（如 `Screenshot (1).png`）。
    private static func parseLinkDestination(
        in text: String,
        from destStart: String.Index
    ) -> (destination: String, closeParen: String.Index)? {
        guard destStart < text.endIndex else { return nil }
        if text[destStart] == "<",
           let closeAngle = text[text.index(after: destStart)...].firstIndex(of: ">") {
            let afterAngle = text.index(after: closeAngle)
            if afterAngle < text.endIndex, text[afterAngle] == ")" {
                let raw = String(text[text.index(after: destStart)..<closeAngle])
                return (raw, afterAngle)
            }
        }
        var cursor = destStart
        var parenDepth = 0
        while cursor < text.endIndex {
            let ch = text[cursor]
            if ch == "(" {
                parenDepth += 1
            } else if ch == ")" {
                if parenDepth == 0 {
                    return (String(text[destStart..<cursor]), cursor)
                }
                parenDepth -= 1
            }
            cursor = text.index(after: cursor)
        }
        return nil
    }

    // MARK: - 强调

    /// 先粗体（`**`/`__`），再在剩余片段里找斜体（`*`/`_`）。
    private static func emphasisRuns(_ text: String, base: InlineMarkdownRun.Style) -> [InlineMarkdownRun] {
        var result: [InlineMarkdownRun] = []
        var cursor = text.startIndex

        while cursor < text.endIndex {
            let rest = text[cursor...]
            guard let match = firstEmphasis(in: rest, bold: true) else { break }
            if match.range.lowerBound > cursor {
                result.append(contentsOf: italicRuns(String(text[cursor..<match.range.lowerBound]),
                                                     base: base))
            }
            result.append(contentsOf: emphasisRuns(match.content, base: base.union(.bold)))
            cursor = match.range.upperBound
        }
        if cursor < text.endIndex {
            result.append(contentsOf: italicRuns(String(text[cursor...]), base: base))
        }
        return result
    }

    private static func italicRuns(_ text: String, base: InlineMarkdownRun.Style) -> [InlineMarkdownRun] {
        var result: [InlineMarkdownRun] = []
        var cursor = text.startIndex

        while cursor < text.endIndex {
            let rest = text[cursor...]
            guard let match = firstEmphasis(in: rest, bold: false) else { break }
            if match.range.lowerBound > cursor {
                result.append(InlineMarkdownRun(text: String(text[cursor..<match.range.lowerBound]), style: base))
            }
            result.append(InlineMarkdownRun(text: match.content, style: base.union(.italic)))
            cursor = match.range.upperBound
        }
        if cursor < text.endIndex {
            result.append(InlineMarkdownRun(text: String(text[cursor...]), style: base))
        }
        return result
    }

    /// 在给定片段里找第一对强调标记。`*` 与 `_` 各支持单/双。
    private static func firstEmphasis(in text: Substring,
                                      bold: Bool) -> (range: Range<String.Index>, content: String)? {
        let markers = bold ? ["**", "__"] : ["*", "_"]
        var best: (range: Range<String.Index>, content: String)?
        for marker in markers {
            var searchStart = text.startIndex
            while let open = text.range(of: marker, range: searchStart..<text.endIndex) {
                let afterOpen = open.upperBound
                guard afterOpen < text.endIndex else { break }
                // 单字符标记不能匹配到下一个双字符标记的一半
                if !bold, text[afterOpen...].hasPrefix(marker) {
                    searchStart = text.index(after: afterOpen)
                    continue
                }
                let closingSearch = text.index(afterOpen, offsetBy: 0)
                guard let close = text.range(of: marker, range: closingSearch..<text.endIndex),
                      close.lowerBound > afterOpen else {
                    searchStart = text.index(after: open.lowerBound)
                    continue
                }
                let content = String(text[afterOpen..<close.lowerBound])
                if !content.isEmpty,
                   best == nil || open.lowerBound < best!.range.lowerBound {
                    best = (open.lowerBound..<close.upperBound, content)
                }
                searchStart = close.upperBound
            }
        }
        return best
    }

    // MARK: - 合并

    /// 相邻同样式片段合并，避免一个字一段。
    private static func merged(_ runs: [InlineMarkdownRun]) -> [InlineMarkdownRun] {
        var result: [InlineMarkdownRun] = []
        for run in runs where !run.text.isEmpty {
            if let last = result.last, last.style == run.style, last.link == run.link {
                result[result.count - 1] = InlineMarkdownRun(text: last.text + run.text,
                                                            style: run.style,
                                                            link: run.link)
            } else {
                result.append(run)
            }
        }
        return result
    }
}
