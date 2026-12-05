// MarkdownBlockViews
//
// Markdown 块级渲染组件（从 MarkdownRenderer 拆出，保持单文件轻量）：
// - MarkdownCodeBlock：语言顶栏 + 轻量纯 Swift 语法高亮 + 一键复制反馈
// - MarkdownTable：横向可滚动 + CJK 智能列宽 + 表头浅底 + TSV/Markdown 复制菜单
// - MarkdownQuoteBlock：真正的左侧 3pt 竖条 + 柔和底色容器
// - MarkdownListBlock：真正的悬挂缩进（多行折行与正文左缘对齐）

import SwiftUI
import UIKit
import DSHKit

// MARK: - 代码块（语言头栏 + 语法高亮 + 复制）

struct MarkdownCodeBlock: View {
    let code: String
    let language: String?
    let foreground: Color
    @State private var copied = false

    private var isOnUserBubble: Bool { foreground == .white }

    private var headerTitle: String {
        if let language, !language.isEmpty { return language.lowercased() }
        return L10n.t("代码")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 顶部极简语言栏 + 一键复制按钮（对标 Claude / ChatGPT iOS）
            HStack(spacing: 8) {
                Text(headerTitle)
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .foregroundStyle(isOnUserBubble ? Color.white.opacity(0.78) : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    UIPasteboard.general.string = code
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.2))
                        copied = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.caption2.weight(.medium))
                        Text(copied ? L10n.t("已复制") : L10n.t("复制"))
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(copied
                                     ? (isOnUserBubble ? .white : PocketTheme.brandText)
                                     : (isOnUserBubble ? Color.white.opacity(0.82) : .secondary))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        isOnUserBubble ? Color.white.opacity(0.12) : Color(uiColor: .tertiarySystemFill),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("复制代码"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)

            Rectangle()
                .fill(isOnUserBubble ? Color.white.opacity(0.16) : PocketTheme.hairline)
                .frame(height: 0.5)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(MarkdownRenderCache.highlightedCode(code, language: language, isOnUserBubble: isOnUserBubble))
                    .font(.system(.footnote, design: .monospaced))
                    .lineSpacing(3.5)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(
            isOnUserBubble ? Color.white.opacity(0.14) : PocketTheme.surfaceCard,
            in: RoundedRectangle(cornerRadius: PocketTheme.Radius.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PocketTheme.Radius.control, style: .continuous)
                .stroke(isOnUserBubble ? Color.white.opacity(0.20) : PocketTheme.hairline, lineWidth: 0.5)
        )
    }
}

// MARK: - 宽表格（横向滚动 + 智能列宽 + 表头浅底 + 复制菜单）

struct MarkdownTable: View {
    let header: [String]
    let rows: [[String]]
    let tint: Color

    @State private var copied = false

    private var isOnUserBubble: Bool { tint == .white }

    var body: some View {
        let widths = MarkdownTableLayout.columnWidths(header: header, rows: rows)

        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    if !header.isEmpty {
                        tableRow(header, widths: widths, isHeader: true)
                            .background(
                                isOnUserBubble
                                    ? Color.white.opacity(0.14)
                                    : Color(uiColor: .secondarySystemFill).opacity(0.55)
                            )
                        Rectangle()
                            .fill(isOnUserBubble ? Color.white.opacity(0.22) : PocketTheme.hairline)
                            .frame(height: 0.5)
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, cells in
                        tableRow(cells, widths: widths, isHeader: false)
                        if rowIndex + 1 < rows.count {
                            Rectangle()
                                .fill(isOnUserBubble ? Color.white.opacity(0.12) : PocketTheme.hairline.opacity(0.7))
                                .frame(height: 0.5)
                        }
                    }
                }
            }
        }
        .background(
            isOnUserBubble ? Color.white.opacity(0.08) : PocketTheme.surfaceCard,
            in: RoundedRectangle(cornerRadius: PocketTheme.Radius.control, style: .continuous)
        )
        .clipShape(RoundedRectangle(cornerRadius: PocketTheme.Radius.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: PocketTheme.Radius.control, style: .continuous)
                .stroke(isOnUserBubble ? Color.white.opacity(0.20) : PocketTheme.hairline, lineWidth: 0.5)
        )
        .overlay(alignment: .topTrailing) {
            Menu {
                Button {
                    UIPasteboard.general.string = MarkdownTableCopy.tsv(header: header, rows: rows)
                    flashCopied()
                } label: {
                    Label(L10n.t("复制表格（可粘到表格软件）"), systemImage: "tablecells")
                }
                Button {
                    UIPasteboard.general.string = MarkdownTableCopy.markdown(header: header, rows: rows)
                    flashCopied()
                } label: {
                    Label(L10n.t("复制为 Markdown"), systemImage: "text.alignleft")
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(copied
                                     ? (isOnUserBubble ? .white : PocketTheme.brandText)
                                     : (isOnUserBubble ? Color.white.opacity(0.8) : .secondary))
                    .padding(6)
                    .background(
                        isOnUserBubble ? Color.white.opacity(0.16) : PocketTheme.surfaceCard.opacity(0.92),
                        in: Circle()
                    )
            }
            .padding(5)
            .accessibilityLabel(L10n.t("复制表格"))
        }
    }

    private func tableRow(_ cells: [String], widths: [CGFloat], isHeader: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(Array(widths.enumerated()), id: \.offset) { colIndex, colWidth in
                let text = colIndex < cells.count ? cells[colIndex] : ""
                Text(MarkdownRenderCache.inlineAttributed(text, foreground: tint))
                    .font(isHeader ? .footnote.weight(.semibold) : .footnote)
                    .lineSpacing(2)
                    .frame(width: colWidth, alignment: .leading)
            }
        }
        .padding(.leading, 10)
        // 为右上角复制按钮预留呼吸空间，避免遮挡最后一列表头文字
        .padding(.trailing, isHeader ? 34 : 10)
        .padding(.vertical, 8)
    }

    private func flashCopied() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            copied = false
        }
    }
}

// MARK: - 引用卡片（左 3pt 语义圆角竖条 + 柔和底色）

struct MarkdownQuoteBlock: View {
    let lines: [String]
    let foreground: Color

    private var isOnUserBubble: Bool { foreground == .white }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Capsule()
                .fill(isOnUserBubble ? Color.white.opacity(0.65) : PocketTheme.brandText.opacity(0.55))
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(MarkdownRenderCache.inlineAttributed(line, foreground: foreground.opacity(isOnUserBubble ? 0.92 : 0.82)))
                        .lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            isOnUserBubble ? Color.white.opacity(0.12) : PocketTheme.surfaceCard.opacity(0.75),
            in: RoundedRectangle(cornerRadius: PocketTheme.Radius.chip, style: .continuous)
        )
    }
}

// MARK: - 列表组（真正的悬挂缩进）

struct MarkdownListItemData: Equatable {
    let marker: String
    let text: String
    let depth: Int
}

struct MarkdownListBlock: View {
    let items: [MarkdownListItemData]
    let foreground: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(item.marker)
                        .font(.body.weight(item.marker == "•" ? .semibold : .regular))
                        .foregroundStyle(foreground.opacity(0.55))
                        .frame(minWidth: item.marker == "•" ? 10 : 18, alignment: .leading)
                    Text(MarkdownRenderCache.inlineAttributed(item.text, foreground: foreground))
                        .lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, CGFloat(item.depth) * 16)
            }
        }
    }
}
