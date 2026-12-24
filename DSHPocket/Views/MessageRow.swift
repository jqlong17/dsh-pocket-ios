// MessageRow

import SwiftUI
import DSHKit
import Observation
import UIKit


struct MessageRow: View {
    let message: PocketMessage
    @Bindable var model: ConnectionModel
    /// 精简模式：只渲染纯文本摘要，不跑 Markdown。
    ///
    var isCompact: Bool = false
    /// 列表容器宽度：用户气泡与助手无框通栏阅读宽度均由 `DSHKit.BubbleWidthPolicy` 计算。
    var containerWidth: CGFloat = 393
    /// 点击正文内链接的回调（由外层弹出打开/复制菜单）。
    var onLinkTap: ((URL) -> Void)? = nil
    private var maxBubbleWidth: CGFloat { BubbleWidthPolicy.maxBubbleWidth(containerWidth: containerWidth) }
    private var assistantContentWidth: CGFloat { BubbleWidthPolicy.assistantContentWidth(containerWidth: containerWidth) }
    @State private var previewItem: PreviewImageItem?
    @State private var copied = false
    /// 只在"复制成功"时递增，触发原生触感反馈。
    @State private var copyHapticTick = 0
    private var isSelecting: Bool { model.selectingMessageId == message.id }

    private var hasUserImages: Bool {
        message.isUser && (!message.localImages.isEmpty || !message.images.isEmpty)
    }

    /// 用户消息开头的 Markdown 引用块（`> ` 行）：单独渲染成白色半透明引用卡片，
    /// 否则会套用 Markdown 的深色 blockquote 样式，在绿色气泡上几乎看不见。
    private var leadingQuote: (quote: String, rest: String)? {
        guard message.isUser else { return nil }
        let lines = message.text.components(separatedBy: "\n")
        var quoteLines: [String] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if line.hasPrefix("> ") {
                quoteLines.append(String(line.dropFirst(2)))
                index += 1
            } else if line == ">" {
                quoteLines.append("")
                index += 1
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty,
                      !quoteLines.isEmpty,
                      index + 1 < lines.count,
                      lines[index + 1].hasPrefix("> ") || lines[index + 1] == ">" {
                index += 1
            } else {
                break
            }
        }
        guard !quoteLines.isEmpty else { return nil }
        let rest = lines[index...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (quoteLines.joined(separator: "\n"), rest)
    }

    /// 气泡内的 Markdown（含原位置插图）。
    ///
    /// 选择模式（B 方案）：长按直接进选择态，整条换成**富文本** UITextView
    /// （样式由 SelectableMessageText 渲染，不再是原始 Markdown 源码），
    /// 并按长按触点自动选中那里的词——用户松手就能拖。
    @ViewBuilder
    private var markdownContent: some View {
        if isSelecting {
            SelectableMessageText(markdown: message.text,
                                  isUser: message.isUser,
                                  initialSelectionPoint: model.messagePressPoint,
                                  renderedHeight: model.messageRenderedHeight,
                                  initialSelectionOffset: model.messageSelectionRawOffset,
                                  onLinkTap: onLinkTap)
        } else if isCompact {
            compactContent
        } else if message.isUser, let quoted = leadingQuote {
            userQuotedContent(quoted)
        } else {
            plainMarkdownContent
        }
    }
    @ViewBuilder
    private func userQuotedContent(_ quoted: (quote: String, rest: String)) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Capsule().fill(Color.white.opacity(0.7)).frame(width: 3)
                Text(quoted.quote)
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(6)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            if !quoted.rest.isEmpty {
                let segments = model.markdownSegments(quoted.rest)
                let renderedURLs = Set(segments.compactMap { segment -> String? in
                    if case .image(let url, _) = segment { return url.absoluteString }
                    return nil
                })
                let galleryItems = model.inlineImageGalleryItems(for: quoted.rest, excluding: renderedURLs)
                let allURLs = model.conversationMarkdownImageURLs
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    switch segment {
                    case .text(let markdown):
                        MarkdownBody(text: markdown, foreground: .white).equatable()
                            .tint(PocketTheme.linkOnUserBubble)
                            .environment(\.markdownImageContext, MarkdownImageResolverContext(
                                resolveURL: { model.markdownImageURL(for: $0) },
                                allImageURLs: allURLs
                            ))
                    case .image(let url, let caption):
                        RemoteMarkdownImage(url: url, caption: caption, allImageURLs: allURLs)
                    }
                }
                if !galleryItems.isEmpty {
                    InlineImageGalleryStrip(items: galleryItems, allImageURLs: allURLs, isOnUserBubble: true)
                }
            }
        }
        
    }

    /// 精简模式的内容块。
    ///
    enum CompactBlock: Equatable {
        case text(String)
        case table(header: [String], rows: [[String]])
        /// 代码块：保留原文（等宽显示），不再像以前那样整段丢弃。
        case code(String)
        /// 独占一行的图片：保留位置，渲染成缩略图而不是 `![x](url)` 原文。
        case image(destination: String, alt: String)
    }

    /// 精简模式：按块渲染（文本 + 极简表格），不解析完整 Markdown、不渲染图片。
    @ViewBuilder
    private var compactContent: some View {
        let blocks = Self.compactBlocks(message.text)
        let renderedURLs = Set(blocks.compactMap { block -> String? in
            if case .image(let destination, _) = block {
                return model.markdownImageURL(for: destination)?.absoluteString
            }
            return nil
        })
        let galleryItems = model.inlineImageGalleryItems(for: message.text, excluding: renderedURLs)
        let allURLs = model.conversationMarkdownImageURLs
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let text):
                    Text(MarkdownRenderCache.autoLinkedPlainText(text, foreground: message.isUser ? .white : .primary))
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .table(let header, let rows):
                    CompactTable(header: header, rows: rows,
                                 tint: message.isUser ? .white : .primary)
                case .code(let code):
                    CompactCode(code: code, tint: message.isUser ? .white : .primary)
                case .image(let destination, let alt):
                    if let url = model.markdownImageURL(for: destination) {
                        RemoteMarkdownImage(url: url,
                                            caption: alt.isEmpty ? nil : alt,
                                            allImageURLs: allURLs)
                            .frame(maxWidth: 300, alignment: .leading)
                    } else {
                        Text(alt.isEmpty ? L10n.t("[图片]") : "\(L10n.t("[图片]")) \(alt)")
                            .font(.footnote)
                            .foregroundStyle(message.isUser ? .white.opacity(0.8) : .secondary)
                    }
                }
            }
            if !galleryItems.isEmpty {
                InlineImageGalleryStrip(items: galleryItems, allImageURLs: allURLs, isOnUserBubble: message.isUser)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 解析成块：连续的表格行合成一个表格块，其余按段落合并成文本块。
    ///
    static func compactBlocks(_ raw: String) -> [CompactBlock] {
        var blocks: [CompactBlock] = []
        var textLines: [String] = []
        var tableLines: [[String]] = []
        var codeLines: [String] = []
        var inCode = false

        func flushText() {
            guard !textLines.isEmpty else { return }
            let text = flatten(textLines)
            if !text.isEmpty { blocks.append(.text(text)) }
            textLines.removeAll()
        }
        func flushTable() {
            guard !tableLines.isEmpty else { return }
            let header = tableLines.first ?? []
            let rows = Array(tableLines.dropFirst())
            if !header.isEmpty { blocks.append(.table(header: header, rows: rows)) }
            tableLines.removeAll()
        }

        for line in raw.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    // 代码块结束：保留原文（等宽纯文本），不再整段丢弃
                    if !codeLines.isEmpty {
                        flushTable()
                        flushText()
                        blocks.append(.code(codeLines.joined(separator: "\n")))
                        codeLines.removeAll()
                    }
                }
                inCode.toggle()
                continue
            }
            if inCode { codeLines.append(line); continue }

            // 独占一行的图片：保留位置，交给渲染层取图
            if let image = Self.imageLine(trimmed) {
                flushTable()
                flushText()
                blocks.append(.image(destination: image.destination, alt: image.alt))
                continue
            }

            // 表格行：以 | 开头（或首尾都有 |）
            if trimmed.hasPrefix("|") || (trimmed.hasSuffix("|") && trimmed.contains("|")) {
                let cells = trimmed
                    .trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                    .components(separatedBy: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                // 分隔行（--- / :--:）不是数据
                if cells.allSatisfy({ $0.allSatisfy { ch in ch == "-" || ch == ":" } && !$0.isEmpty }) {
                    continue
                }
                flushText()
                tableLines.append(cells)
                continue
            }

            // 非表格行：结束当前表格
            flushTable()
            if trimmed.isEmpty {
                // 空行 = 段落分隔。
                // 之前这里直接 continue，把所有行用空格拼成一整段，
                flushText()
                continue
            }
            var body = trimmed
            while body.hasPrefix("#") { body.removeFirst() }
            while body.hasPrefix(">") { body.removeFirst() }
            body = body.trimmingCharacters(in: .whitespaces)
            if body.hasPrefix("- ") || body.hasPrefix("* ") || body.hasPrefix("+ ") {
                body = "· " + String(body.dropFirst(2))
            }
            textLines.append(body)
        }
        // 代码块没闭合（消息被截断或流式中）：已收集的内容也要保留
        if !codeLines.isEmpty {
            blocks.append(.code(codeLines.joined(separator: "\n")))
        }
        flushTable()
        flushText()
        return blocks
    }

    /// 整行只有一张图片（或指向图片的独立链接）时返回 (destination, alt)，否则 nil。
    static func imageLine(_ line: String) -> (destination: String, alt: String)? {
        if let image = MarkdownImageLinks.standaloneStandardImage(in: line)
            ?? MarkdownImageLinks.standaloneImageLink(in: line) {
            return (image.destination, image.label)
        }
        return nil
    }

    /// 把多行合并成一段，去掉最常见的行内记号。
    private static func flatten(_ lines: [String]) -> String {
        var text = lines.joined(separator: " ")
        for token in ["**", "__", "`", "~~"] {
            text = text.replacingOccurrences(of: token, with: "")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ViewBuilder
    private var plainMarkdownContent: some View {
        let segments = model.markdownSegments(message.text)
        let renderedURLs = Set(segments.compactMap { segment -> String? in
            if case .image(let url, _) = segment { return url.absoluteString }
            return nil
        })
        let galleryItems = model.inlineImageGalleryItems(for: message.text, excluding: renderedURLs)
        let allURLs = model.conversationMarkdownImageURLs
        let imageContext = MarkdownImageResolverContext(
            resolveURL: { model.markdownImageURL(for: $0) },
            allImageURLs: allURLs
        )
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .text(let markdown):
                    MarkdownBody(text: markdown, foreground: message.isUser ? .white : .primary)
                        .equatable()
                        .layoutDebug("C4", text: LayoutDebug.font(.body))
                        .tint(message.isUser ? PocketTheme.linkOnUserBubble : PocketTheme.brandText)
                        .environment(\.markdownImageContext, imageContext)
                case .image(let url, let caption):
                    RemoteMarkdownImage(url: url, caption: caption, allImageURLs: allURLs)
                }
            }
            if !galleryItems.isEmpty {
                InlineImageGalleryStrip(items: galleryItems, allImageURLs: allURLs, isOnUserBubble: message.isUser)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 用户消息缩略图的尺寸与间距（换行计算与渲染必须用同一组数字）。
    private static let thumbnailSize: CGFloat = 88
    private static let thumbnailSpacing: CGFloat = 6
    /// 气泡内边距：水平 13（带图气泡）。缩略图可用宽度要扣掉它。
    private static let imageBubbleHorizontalPadding: CGFloat = 13

    private var thumbnailAvailableWidth: CGFloat {
        max(Self.thumbnailSize,
            maxBubbleWidth - Self.imageBubbleHorizontalPadding * 2)
    }

    /// 用户消息的图片缩略图（气泡内左下角，小尺寸）。
    ///
    @ViewBuilder
    private func userImageThumbnails(large: Bool) -> some View {
        // 单图大图：上限 240pt（720 宽内既能看清又不占满屏）；多图仍走网格。
        let side: CGFloat = large ? min(240, thumbnailAvailableWidth) : Self.thumbnailSize
        let single = message.localImages.count + message.images.count == 1
        return Group {
            if !message.localImages.isEmpty {
                if large && single, let image = message.localImages.first {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(maxWidth: side, maxHeight: side)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .contentShape(Rectangle())
                        .onTapGesture { previewItem = PreviewImageItem(image: image) }
                } else {
                    wrappedThumbnailRows(count: message.localImages.count, itemSize: side) { index in
                        let image = message.localImages[index]
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: side, height: side)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .contentShape(Rectangle())
                            .onTapGesture { previewItem = PreviewImageItem(image: image) }
                    }
                }
            } else if !message.images.isEmpty {
                wrappedThumbnailRows(count: message.images.count, itemSize: side) { index in
                    AttachmentThumbnail(ref: message.images[index], model: model, size: side)
                }
            }
        }
    }

    /// 把 N 个缩略图按行排开（每行几个由 `ThumbnailWrapLayout` 按可用宽度算）。
    @ViewBuilder
    private func wrappedThumbnailRows<Content: View>(
        count: Int,
        itemSize: CGFloat = MessageRow.thumbnailSize,
        @ViewBuilder content: @escaping (Int) -> Content
    ) -> some View {
        // 行数在渲染前一次算清；用 `Array(0..<count)` 而不是下标切片，
        // 是为了让 `ForEach` 的 id 稳定（下标即图片顺序）。
        let rows = ThumbnailWrapLayout.rows(
            Array(0..<count),
            availableWidth: thumbnailAvailableWidth,
            itemSize: itemSize,
            spacing: Self.thumbnailSpacing
        )
        VStack(alignment: .leading, spacing: Self.thumbnailSpacing) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: Self.thumbnailSpacing) {
                    ForEach(row, id: \.self) { index in
                        content(index)
                    }
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: message.isUser ? .trailing : .leading, spacing: PocketChrome.messageSpacing) {
            HStack(spacing: 0) {
                if message.isUser { Spacer(minLength: BubbleWidthPolicy.bubbleLeadingGap) }
                VStack(alignment: .leading, spacing: 8) {
                    if message.isUser, hasUserImages {
                        // 纯图片消息（无文字）：大图、右对齐、不套气泡底 ——
                        // 小缩略图塞在气泡里会像一张卡片贴在会话中段（2026-11-29 用户反馈）。
                        VStack(alignment: message.text.isEmpty ? .trailing : .leading, spacing: 8) {
                            if !message.text.isEmpty { markdownContent }
                            userImageThumbnails(large: false)
                                .layoutDebug("C5")
                        }
                        // 尺寸沿用 88pt 缩略图（用户确认没问题）；这里只解决「位置」：
                        // 显式撑满并靠右，避免只靠外层 Spacer 时被布局挤到左侧。
                        .frame(maxWidth: .infinity, alignment: message.text.isEmpty ? .trailing : .leading)
                        .padding(.horizontal, message.text.isEmpty ? 0 : PocketChrome.bubblePaddingH)
                        .padding(.vertical, message.text.isEmpty ? 0 : PocketChrome.bubblePaddingV)
                        .background(message.text.isEmpty ? Color.clear : PocketTheme.brand,
                                    in: RoundedRectangle(cornerRadius: PocketTheme.Radius.userBubble, style: .continuous))
                        .layoutDebug("C3", text: LayoutDebug.font(.body))
                        .foregroundStyle(.white)
                    } else {
                        // 助手消息里的 attachment 图片显示在正文上方。
                        if !message.isUser, !message.localImages.isEmpty {
                            ForEach(Array(message.localImages.enumerated()), id: \.offset) { _, image in
                                Image(uiImage: image).resizable().scaledToFill()
                                    .frame(width: 150, height: 150)
                                    .clipShape(RoundedRectangle(cornerRadius: PocketTheme.Radius.card, style: .continuous))
                                    .contentShape(Rectangle())
                                    .onTapGesture { previewItem = PreviewImageItem(image: image) }
                            }
                        } else if !message.isUser, !message.images.isEmpty {
                            ForEach(message.images) { ref in
                                AttachmentThumbnail(ref: ref, model: model, size: 150)
                                    .layoutDebug("C5")
                            }
                        }
                        if !message.text.isEmpty {
                            if message.isUser {
                                // 用户消息：右侧品牌色圆角气泡，短消息紧贴文字宽度。
                                markdownContent
                                    .padding(.horizontal, PocketChrome.bubblePaddingH)
                                    .padding(.vertical, PocketChrome.bubblePaddingV)
                                    .background(PocketTheme.brand,
                                                in: RoundedRectangle(cornerRadius: PocketTheme.Radius.userBubble, style: .continuous))
                                    .foregroundStyle(.white)
                                    .accessibilityElement(children: .contain)
                                    .accessibilityIdentifier("message-bubble-\(message.sequence)")
                            } else {
                                // 助手消息：回归 v1.2.1 浅灰圆角气泡（动态适配 Dark Mode），边界清晰紧致。
                                markdownContent
                                    .padding(.horizontal, PocketChrome.bubblePaddingH)
                                    .padding(.vertical, PocketChrome.bubblePaddingV)
                                    .background(PocketTheme.assistantBubble,
                                                in: RoundedRectangle(cornerRadius: PocketTheme.Radius.userBubble, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: PocketTheme.Radius.userBubble, style: .continuous)
                                            .stroke(PocketTheme.assistantBubbleStroke, lineWidth: 0.5)
                                    )
                                    .foregroundStyle(.primary)
                                    .accessibilityElement(children: .contain)
                                    .accessibilityIdentifier("message-bubble-\(message.sequence)")
                            }
                        }
                    }
                }
                // 用户气泡靠右紧贴文字并封顶 maxBubbleWidth；助手气泡靠左并封顶 assistantContentWidth。
                .frame(maxWidth: message.isUser ? maxBubbleWidth : assistantContentWidth,
                       alignment: message.isUser ? .trailing : .leading)
                // 长按由 ConversationView 在滚动视图上统一识别（要拿窗口坐标做定位）。
                // 这里只登记自己的窗口 frame，供命中测试用。
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .global)
                } action: { frame in
                    guard !message.isStreaming else { return }
                    model.messageFrames[message.id] = frame
                }
                .onPreferenceChange(MarkdownRunFramesKey.self) { frames in
                    guard !message.isStreaming else { return }
                    model.messageRunFrames[message.id] = frames
                }
                if !message.isUser { Spacer(minLength: BubbleWidthPolicy.assistantBubbleTrailingGap) }
            }
            if isSelecting {
                // 选择态底部操作条：复制整条 / 完成 / 引用（整条消息）。
                HStack(spacing: 16) {
                    selectionAction(copied ? L10n.t("已复制") : L10n.t("复制整条"),
                                    systemImage: copied ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.string = message.text
                        copyHapticTick &+= 1
                        copied = true
                        AccessibilityAnnouncer.announce(L10n.t("已复制整条消息"))
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    }
                    selectionAction(L10n.t("完成"), systemImage: "checkmark") {
                        model.selectingMessageId = nil
                    }
                    if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        selectionAction(L10n.t("引用"), systemImage: "quote.bubble") {
                            model.beginQuote(message)
                            model.selectingMessageId = nil
                        }
                        .accessibilityIdentifier("message-selection-quote")
                    }
                }
                .padding(.top, 2)
                .accessibilityIdentifier("message-selection-actions")
            }
            if message.isPending, let state = model.pendingSendState(for: message) {
                PendingSendStatusView(message: message, model: model, state: state)
            }
        }
        .frame(maxWidth: .infinity, alignment: message.isUser ? .trailing : .leading)
        // 长按不再弹菜单：ConversationView 识别到长按后直接进入选择态（A 方案）。
        // 「复制整条 / 完成 / 引用」位于选择态底部的操作条。
        .sensoryFeedback(.success, trigger: copyHapticTick)
        .fullScreenCover(item: $previewItem) { item in
            FullscreenImageViewer(image: item.image)
        }
    }

    /// 选择态底部的一个小动作按钮（复制整条 / 完成 / 引用）。
    @ViewBuilder
    private func selectionAction(_ title: String, systemImage: String,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }
}


/// 精简模式下的极简表格：等宽字体 + 细边框，纯 Text 拼装。
///
private struct CompactTable: View {
    let header: [String]
    let rows: [[String]]
    var tint: Color

    /// 列数取所有行里最宽的那行，避免缺格导致错位。
    private var columnCount: Int {
        max(header.count, rows.map(\.count).max() ?? 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !header.isEmpty {
                row(cells: header, isHeader: true)
                Divider().opacity(0.35)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { index, cells in
                row(cells: cells, isHeader: false)
                if index < rows.count - 1 {
                    Divider().opacity(0.15)
                }
            }
        }
        .padding(.vertical, 6)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func row(cells: [String], isHeader: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<columnCount, id: \.self) { index in
                Text(index < cells.count ? cells[index] : "")
                    .font(.footnote)
                    .fontWeight(isHeader ? .semibold : .regular)
                    .foregroundStyle(isHeader ? tint : tint.opacity(0.85))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            }
        }
    }
}

/// 精简模式下的代码块：等宽 + 淡背景 + 可横向滚动，不做语法高亮。
///
private struct CompactCode: View {
    let code: String
    var tint: Color

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(code)
                .font(.footnote.monospaced())
                .foregroundStyle(tint.opacity(0.92))
                .padding(10)
        }
        .background(Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
