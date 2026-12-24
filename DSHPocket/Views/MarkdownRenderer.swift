// MarkdownRenderer
//
// 自包含出版级 Markdown 渲染器（对齐 Textual ChatHeadingStyle 克制感，同时保持 ~56MB 低内存与 iOS 17 兼容）：
// - 解析与富文本统一走 MarkdownBlockCache + MarkdownRenderCache；
// - 取消一刀切 VStack(spacing: 12)，改用 MarkdownBlockSpacing 实现标题「上 12pt / 下 4pt」非对称紧凑排版；
// - 不强行加 .frame(maxWidth: .infinity)，彻底修复短消息气泡被撑成整行宽条的布局 Bug；
// - 保留 MarkdownRunFramesKey 几何上报，确保长按选词定位精准。

import SwiftUI
import DSHKit
import UIKit

/// 一个文本段在窗口里的位置 + 它的纯文本（行内标记已去掉）。
struct MarkdownRunFrame: Equatable {
    let index: Int
    let frame: CGRect
    let plainText: String
}

struct MarkdownRunFramesKey: PreferenceKey {
    static var defaultValue: [MarkdownRunFrame] = []
    static func reduce(value: inout [MarkdownRunFrame], nextValue: () -> [MarkdownRunFrame]) {
        value.append(contentsOf: nextValue())
    }
}

struct MarkdownRenderer: View, Equatable {
    let text: String
    var foreground: Color = .primary
    /// 是否已经展开（由外层控制「展开全部」按钮）。
    var isExpanded: Bool = false

    static func == (lhs: MarkdownRenderer, rhs: MarkdownRenderer) -> Bool {
        lhs.text == rhs.text && lhs.foreground == rhs.foreground && lhs.isExpanded == rhs.isExpanded
    }

    private enum VisualSegment: Equatable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case quote([String])
        case list([MarkdownListItemData])
        case code(code: String, language: String?)
        case table(header: [String], rows: [[String]])
        case image(destination: String, alt: String)
        case divider

        var blockKind: MarkdownBlockKind {
            switch self {
            case .heading: return .heading
            case .paragraph: return .paragraph
            case .quote: return .quote
            case .list: return .list
            case .code: return .code
            case .table: return .table
            case .image: return .image
            case .divider: return .divider
            }
        }
    }

    var body: some View {
        let segments = Self.visualSegments(from: MarkdownBlockCache.blocks(for: text))
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                let prevKind = index > 0 ? segments[index - 1].blockKind : nil
                let topGap = MarkdownBlockSpacing.topPadding(previous: prevKind, current: segment.blockKind)
                segmentView(segment, index: index)
                    .padding(.top, topGap)
            }
        }
    }

    @ViewBuilder
    private func segmentView(_ segment: VisualSegment, index: Int) -> some View {
        switch segment {
        case .heading(let level, let content):
            // 对齐 ChatHeadingStyle：标题贴近正文字号，靠字重区分层次，不抢眼。
            Text(MarkdownRenderCache.inlineAttributed(content, foreground: foreground))
                .font(level <= 2 ? .body.weight(.semibold) : .subheadline.weight(.semibold))
                .lineSpacing(2)
                .reportRunFrame(index: index, plainText: Self.stripInline(content))

        case .paragraph(let content):
            Text(MarkdownRenderCache.inlineAttributed(content, foreground: foreground))
                .lineSpacing(2.5)
                .reportRunFrame(index: index, plainText: Self.stripInline(content))

        case .quote(let lines):
            MarkdownQuoteBlock(lines: lines, foreground: foreground)
                .reportRunFrame(index: index, plainText: lines.map(Self.stripInline).joined(separator: "\n"))

        case .list(let items):
            MarkdownListBlock(items: items, foreground: foreground)
                .reportRunFrame(
                    index: index,
                    plainText: items.map { item in
                        let indent = String(repeating: "  ", count: max(0, item.depth))
                        return indent + item.marker + " " + Self.stripInline(item.text)
                    }.joined(separator: "\n")
                )

        case .code(let code, let language):
            MarkdownCodeBlock(code: code, language: language, foreground: foreground)

        case .table(let header, let rows):
            MarkdownTable(header: header, rows: rows, tint: foreground)

        case .image(let destination, let alt):
            MarkdownImageBlock(destination: destination, alt: alt, tint: foreground)

        case .divider:
            Divider().opacity(0.35).padding(.vertical, 2)
        }
    }

    /// 把扁平的 `MarkdownBlock` 分组为视觉块（连续引用合并，连续列表合并）。
    private static func visualSegments(from blocks: [MarkdownBlock]) -> [VisualSegment] {
        var result: [VisualSegment] = []
        var pendingQuotes: [String] = []
        var pendingList: [MarkdownListItemData] = []

        func flushQuotes() {
            guard !pendingQuotes.isEmpty else { return }
            result.append(.quote(pendingQuotes))
            pendingQuotes.removeAll()
        }

        func flushList() {
            guard !pendingList.isEmpty else { return }
            result.append(.list(pendingList))
            pendingList.removeAll()
        }

        for block in blocks {
            switch block {
            case .quote(let line):
                flushList()
                pendingQuotes.append(line)
            case .listItem(let marker, let itemText, let depth):
                flushQuotes()
                pendingList.append(MarkdownListItemData(marker: marker, text: itemText, depth: depth))
            case .heading(let level, let text):
                flushQuotes()
                flushList()
                result.append(.heading(level: level, text: text))
            case .paragraph(let text):
                flushQuotes()
                flushList()
                result.append(.paragraph(text))
            case .code(let code, let language):
                flushQuotes()
                flushList()
                result.append(.code(code: code, language: language))
            case .table(let header, let rows):
                flushQuotes()
                flushList()
                result.append(.table(header: header, rows: rows))
            case .image(let destination, let alt):
                flushQuotes()
                flushList()
                result.append(.image(destination: destination, alt: alt))
            case .divider:
                flushQuotes()
                flushList()
                result.append(.divider)
            }
        }
        flushQuotes()
        flushList()
        return result
    }

    private static func stripInline(_ text: String) -> String {
        InlineMarkdownParser.runs(from: text).map(\.text).joined()
    }
}

private extension View {
    func reportRunFrame(index: Int, plainText: String) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: MarkdownRunFramesKey.self,
                    value: [MarkdownRunFrame(index: index,
                                             frame: proxy.frame(in: .global),
                                             plainText: plainText)]
                )
            }
        )
    }
}

/// Markdown 图片解析上下文（通过 SwiftUI Environment 传入，保持 MarkdownRenderer/MarkdownBody Equatable）。
struct MarkdownImageResolverContext {
    let resolveURL: (String) -> URL?
    let allImageURLs: [URL]

    static let `default` = MarkdownImageResolverContext(
        resolveURL: { destination in
            MarkdownImageDestination.resolveURL(destination: destination, serverURL: nil, cwd: nil)
        },
        allImageURLs: []
    )
}

private struct MarkdownImageResolverKey: EnvironmentKey {
    static let defaultValue: MarkdownImageResolverContext = .default
}

extension EnvironmentValues {
    var markdownImageContext: MarkdownImageResolverContext {
        get { self[MarkdownImageResolverKey.self] }
        set { self[MarkdownImageResolverKey.self] = newValue }
    }
}

/// 图片块：统一接入 `markdownImageContext`，完整支持 `file://`、绝对路径、相对 `cwd`、`~/` 与 `http(s)://`。
private struct MarkdownImageBlock: View {
    let destination: String
    let alt: String
    let tint: Color
    @Environment(\.markdownImageContext) private var imageContext

    var body: some View {
        if let url = imageContext.resolveURL(destination) {
            RemoteMarkdownImage(
                url: url,
                caption: alt.isEmpty ? nil : alt,
                allImageURLs: imageContext.allImageURLs
            )
            .frame(maxWidth: 300, alignment: .leading)
        } else {
            Text(alt.isEmpty ? L10n.t("[图片]") : "\(L10n.t("[图片]")) \(alt)")
                .font(.footnote)
                .foregroundStyle(tint.opacity(0.6))
        }
    }
}
