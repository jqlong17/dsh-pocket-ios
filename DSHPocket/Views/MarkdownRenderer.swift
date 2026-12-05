// MarkdownRenderer
//
// 自包含 Markdown 渲染器（零重型第三方依赖，兼容 iOS 17+）：
// - 解析与富文本统一走 MarkdownBlockCache + MarkdownRenderCache（NSCache 内存压力自动驱逐）；
// - 独立渲染标题/段落、真左竖条引用卡、悬挂缩进列表、带语言顶栏与轻量高亮的代码块、横滑宽表格；
// - 保留 MarkdownRunFramesKey 几何上报，确保长按「选择文本」精准定位手指下的词。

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
    }

    var body: some View {
        let segments = Self.visualSegments(from: MarkdownBlockCache.blocks(for: text))
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                segmentView(segment, index: index)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func segmentView(_ segment: VisualSegment, index: Int) -> some View {
        switch segment {
        case .heading(let level, let content):
            Text(MarkdownRenderCache.inlineAttributed(content, foreground: foreground))
                .font(level <= 2 ? .title3.weight(.semibold) : .headline)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .reportRunFrame(index: index, plainText: Self.stripInline(content))

        case .paragraph(let content):
            Text(MarkdownRenderCache.inlineAttributed(content, foreground: foreground))
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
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
            Divider().opacity(0.4).padding(.vertical, 2)
        }
    }

    /// 把扁平的 `MarkdownBlock` 分组为适合原生排版的视觉块（连续引用合一张引用卡，连续列表项合一组悬挂缩进列表）。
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

/// 图片块：独立视图处理远程图片 URL 解析与缩略图展示。
private struct MarkdownImageBlock: View {
    let destination: String
    let alt: String
    let tint: Color

    var body: some View {
        if let url = URL(string: destination), let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            RemoteMarkdownImage(url: url, caption: alt.isEmpty ? nil : alt, allImageURLs: [])
                .frame(maxWidth: 320, alignment: .leading)
        } else {
            Text(alt.isEmpty ? "[图片]" : "[图片] \(alt)")
                .font(.footnote)
                .foregroundStyle(tint.opacity(0.6))
        }
    }
}
