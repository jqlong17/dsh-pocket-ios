// MarkdownImageLinks
//
// 纯逻辑图片链接提取器：识别 AI 回复中指向图片文件的 Markdown 链接 `[label](dest)`。
// 支持独占行、列表项与段落混排；跳过围栏代码块、行内反引号代码与非图片链接；
// 按出现顺序去重，且不与标准 `![alt](dest)` 重复。

import Foundation

public struct MarkdownImageLink: Equatable, Sendable {
    public let label: String
    public let destination: String

    public init(label: String, destination: String) {
        self.label = label
        self.destination = destination
    }
}

public enum MarkdownImageLinks {
    /// 判断单行（去首尾空白后）是否恰好是一条指向图片的 Markdown 链接 `[label](dest)`（非 `![alt](dest)`）。
    public static func standaloneImageLink(in line: String) -> MarkdownImageLink? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["), !trimmed.hasPrefix("![") else { return nil }
        guard let parsed = parseLink(in: trimmed, startingAt: trimmed.startIndex),
              parsed.endIndex == trimmed.endIndex,
              MarkdownImageDestination.isImageDestination(parsed.destination) else {
            return nil
        }
        return MarkdownImageLink(label: parsed.label, destination: parsed.destination)
    }

    /// 判断单行（去首尾空白后）是否恰好是一条标准 Markdown 图片 `![alt](dest)`。
    public static func standaloneStandardImage(in line: String) -> MarkdownImageLink? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("![") else { return nil }
        let bracketIndex = trimmed.index(after: trimmed.startIndex)
        guard let parsed = parseLink(in: trimmed, startingAt: bracketIndex),
              parsed.endIndex == trimmed.endIndex,
              !parsed.destination.isEmpty else {
            return nil
        }
        return MarkdownImageLink(label: parsed.label, destination: parsed.destination)
    }

    /// 提取一条消息中所有指向图片的 Markdown 链接 `[label](dest)`：
    /// - 支持独占行、列表项、段落混排；
    /// - 跳过围栏代码块（` ``` ` / `~~~`）与行内反引号代码；
    /// - 按首次出现顺序去重；
    /// - 自动排除同消息中已通过标准 `![alt](dest)` 出现的图片地址。
    public static func extract(from markdown: String) -> [MarkdownImageLink] {
        guard markdown.contains("](") else { return [] }
        let (standardDestinations, linkCandidates) = scan(markdown: markdown)

        var seen = standardDestinations
        var results: [MarkdownImageLink] = []
        for candidate in linkCandidates {
            let key = canonicalKey(candidate.destination)
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            results.append(candidate)
        }
        return results
    }

    // MARK: - Line & Inline Scanner

    private static func scan(markdown: String) -> (standardDestinations: Set<String>, links: [MarkdownImageLink]) {
        var standardDestinations = Set<String>()
        var links: [MarkdownImageLink] = []
        var activeFence: String? = nil

        for line in markdown.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = fenceMarker(for: trimmed) {
                if activeFence == nil {
                    activeFence = fence
                } else if activeFence == fence {
                    activeFence = nil
                }
                continue
            }
            if activeFence != nil { continue }
            guard line.contains("](") else { continue }

            scanLine(line, standardDestinations: &standardDestinations, links: &links)
        }
        return (standardDestinations, links)
    }

    private static func scanLine(
        _ line: String,
        standardDestinations: inout Set<String>,
        links: inout [MarkdownImageLink]
    ) {
        var index = line.startIndex
        while index < line.endIndex {
            let ch = line[index]

            // 跳过反斜杠转义字符
            if ch == "\\" {
                let next = line.index(after: index)
                index = next < line.endIndex ? line.index(after: next) : line.endIndex
                continue
            }

            // 跳过行内反引号代码（支持单反引号与多反引号配对）
            if ch == "`" {
                let runEnd = advanceWhile(in: line, from: index, matching: "`")
                let tickCount = line.distance(from: index, to: runEnd)
                if let closing = findClosingBackticks(in: line, from: runEnd, count: tickCount) {
                    index = closing
                } else {
                    index = runEnd
                }
                continue
            }

            // 标准 Markdown 图片 `![alt](dest)`
            if ch == "!" {
                let next = line.index(after: index)
                if next < line.endIndex, line[next] == "[",
                   let parsed = parseLink(in: line, startingAt: next) {
                    if !parsed.destination.isEmpty {
                        standardDestinations.insert(canonicalKey(parsed.destination))
                    }
                    index = parsed.endIndex
                    continue
                }
            }

            // Markdown 链接 `[label](dest)`
            if ch == "[", let parsed = parseLink(in: line, startingAt: index) {
                if MarkdownImageDestination.isImageDestination(parsed.destination) {
                    links.append(MarkdownImageLink(label: parsed.label, destination: parsed.destination))
                }
                index = parsed.endIndex
                continue
            }

            index = line.index(after: index)
        }
    }

    private struct ParsedLink {
        let label: String
        let destination: String
        let endIndex: String.Index
    }

    /// 从 `[` 开始解析 `[label](dest)`，支持尖括号 `(<...>)` 与 URL 内平衡括号。
    private static func parseLink(in text: String, startingAt openBracket: String.Index) -> ParsedLink? {
        guard openBracket < text.endIndex, text[openBracket] == "[" else { return nil }
        var cursor = text.index(after: openBracket)
        var bracketDepth = 1
        var closeBracket: String.Index?

        while cursor < text.endIndex {
            let ch = text[cursor]
            if ch == "\\" {
                let next = text.index(after: cursor)
                cursor = next < text.endIndex ? text.index(after: next) : text.endIndex
                continue
            }
            if ch == "[" {
                bracketDepth += 1
            } else if ch == "]" {
                bracketDepth -= 1
                if bracketDepth == 0 {
                    closeBracket = cursor
                    break
                }
            }
            cursor = text.index(after: cursor)
        }

        guard let closeBracket else { return nil }
        let openParen = text.index(after: closeBracket)
        guard openParen < text.endIndex, text[openParen] == "(" else { return nil }

        let destStart = text.index(after: openParen)
        guard destStart < text.endIndex else { return nil }

        let rawDest: String
        let closeParen: String.Index

        if text[destStart] == "<" {
            // 尖括号形式：`(<path with spaces.png>)`
            guard let closeAngle = text[text.index(after: destStart)...].firstIndex(of: ">") else {
                return nil
            }
            let afterAngle = text.index(after: closeAngle)
            guard let paren = findClosingParenAllowingTitle(in: text, from: afterAngle) else {
                return nil
            }
            rawDest = String(text[destStart...closeAngle])
            closeParen = paren
        } else {
            var scan = destStart
            var parenDepth = 0
            var foundClose: String.Index?
            while scan < text.endIndex {
                let ch = text[scan]
                if ch == "\\" {
                    let next = text.index(after: scan)
                    scan = next < text.endIndex ? text.index(after: next) : text.endIndex
                    continue
                }
                if ch == "(" {
                    parenDepth += 1
                } else if ch == ")" {
                    if parenDepth == 0 {
                        foundClose = scan
                        break
                    }
                    parenDepth -= 1
                } else if ch.isWhitespace {
                    // 支持 `[label](url "title")` 写法：遇到空白后截断 destination 并继续找闭合 `)`
                    let destSlice = String(text[destStart..<scan])
                    guard let paren = findClosingParenAllowingTitle(in: text, from: scan) else {
                        return nil
                    }
                    let label = String(text[text.index(after: openBracket)..<closeBracket])
                    let destination = MarkdownImageDestination.unwrap(destSlice)
                    guard !destination.isEmpty else { return nil }
                    return ParsedLink(label: label, destination: destination, endIndex: text.index(after: paren))
                }
                scan = text.index(after: scan)
            }
            guard let foundClose else { return nil }
            rawDest = String(text[destStart..<foundClose])
            closeParen = foundClose
        }

        let label = String(text[text.index(after: openBracket)..<closeBracket])
        let destination = MarkdownImageDestination.unwrap(rawDest)
        guard !destination.isEmpty else { return nil }
        return ParsedLink(label: label, destination: destination, endIndex: text.index(after: closeParen))
    }

    private static func findClosingParenAllowingTitle(in text: String, from start: String.Index) -> String.Index? {
        var cursor = start
        while cursor < text.endIndex, text[cursor].isWhitespace {
            cursor = text.index(after: cursor)
        }
        guard cursor < text.endIndex else { return nil }
        if text[cursor] == ")" { return cursor }
        let quote = text[cursor]
        guard quote == "\"" || quote == "'" else { return nil }
        cursor = text.index(after: cursor)
        while cursor < text.endIndex {
            if text[cursor] == "\\" {
                let next = text.index(after: cursor)
                cursor = next < text.endIndex ? text.index(after: next) : text.endIndex
                continue
            }
            if text[cursor] == quote {
                cursor = text.index(after: cursor)
                while cursor < text.endIndex, text[cursor].isWhitespace {
                    cursor = text.index(after: cursor)
                }
                return (cursor < text.endIndex && text[cursor] == ")") ? cursor : nil
            }
            cursor = text.index(after: cursor)
        }
        return nil
    }

    private static func fenceMarker(for trimmedLine: String) -> String? {
        if trimmedLine.hasPrefix("```") { return "```" }
        if trimmedLine.hasPrefix("~~~") { return "~~~" }
        return nil
    }

    private static func advanceWhile(in text: String, from start: String.Index, matching target: Character) -> String.Index {
        var idx = start
        while idx < text.endIndex, text[idx] == target {
            idx = text.index(after: idx)
        }
        return idx
    }

    private static func findClosingBackticks(in text: String, from start: String.Index, count: Int) -> String.Index? {
        var cursor = start
        while cursor < text.endIndex {
            if text[cursor] == "`" {
                let runEnd = advanceWhile(in: text, from: cursor, matching: "`")
                if text.distance(from: cursor, to: runEnd) == count {
                    return runEnd
                }
                cursor = runEnd
            } else {
                cursor = text.index(after: cursor)
            }
        }
        return nil
    }

    private static func canonicalKey(_ destination: String) -> String {
        let unwrapped = MarkdownImageDestination.unwrap(destination)
        if let local = MarkdownImageDestination.localFilePath(from: unwrapped) {
            return local
        }
        return unwrapped
    }
}
