// MarkdownBlockViews
//
// 极简出版级块组件（对齐 Textual PhoneTableStyle + GitHubBlockQuoteStyle + GitHubCodeBlockStyle）：
// - MarkdownCodeBlock：无厚重顶栏，极淡底色 + 配色 A（翡翠绿+灰阶）+ 右上角轻巧透明复制图标
// - MarkdownTable：原生 SwiftUI Grid 自动贴合真实列宽 + 极细 0.5pt 网格线 + 横向平滑滚动
// - MarkdownQuoteBlock：无灰底卡片框，纯左侧 2.5pt 细竖线 + 次级文字色
// - MarkdownListBlock：三级层级符号（• / ◦ / ▪）+ 3pt 紧凑条目 + 悬挂缩进

import SwiftUI
import UIKit
import DSHKit

// MARK: - 极简代码块（无厚重顶栏与分割线，配色 A 翡翠绿+灰阶，首行零遮挡）

struct MarkdownCodeBlock: View {
    let code: String
    let language: String?
    let foreground: Color
    @State private var copied = false

    private var isOnUserBubble: Bool { foreground == .white }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 静默轻巧的顶部角标行（无分割线、无厚重底栏），彻底避免浮层按钮遮挡首行长代码
            HStack(spacing: 6) {
                if let language, !language.isEmpty {
                    Text(language.lowercased())
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(isOnUserBubble ? Color.white.opacity(0.6) : Color.secondary.opacity(0.75))
                        .lineLimit(1)
                }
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
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(copied
                                         ? (isOnUserBubble ? .white : PocketTheme.brandText)
                                         : (isOnUserBubble ? Color.white.opacity(0.72) : Color.secondary.opacity(0.85)))
                        .frame(width: 22, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("复制代码"))
                .accessibilityIdentifier("code-copy-button")
            }
            .padding(.horizontal, 10)
            .padding(.top, 5)
            .padding(.bottom, 2)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(MarkdownRenderCache.highlightedCode(code, language: language, isOnUserBubble: isOnUserBubble))
                    .font(.system(.footnote, design: .monospaced))
                    .lineSpacing(3)
                    .accessibilityIdentifier("code-body-text")
                    .padding(.horizontal, 10)
                    .padding(.top, 2)
                    .padding(.bottom, 10)
            }
        }
        .background(
            isOnUserBubble ? Color.white.opacity(0.14) : Color.primary.opacity(0.045),
            in: RoundedRectangle(cornerRadius: PocketTheme.Radius.chip, style: .continuous)
        )
    }
}

// MARK: - 极简细网格横滑表格（对齐 Textual PhoneTableStyle：原生 Grid 自动列宽 + 零遮挡复制入口）

struct MarkdownTable: View {
    let header: [String]
    let rows: [[String]]
    let tint: Color

    @State private var copied = false

    private var isOnUserBubble: Bool { tint == .white }
    private var lineColor: Color { isOnUserBubble ? Color.white.opacity(0.24) : Color.primary.opacity(0.14) }
    private var columnCount: Int { max(header.count, rows.map(\.count).max() ?? 0) }

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            // 复制入口置于表格网格正上方右侧，无论 2 列还是 8 列横滑表头均 0 遮挡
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
                                     : (isOnUserBubble ? Color.white.opacity(0.75) : Color.secondary.opacity(0.8)))
                    .frame(width: 22, height: 18)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(L10n.t("复制表格"))
            .accessibilityIdentifier("table-copy-button")

            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                    if !header.isEmpty {
                        GridRow {
                            ForEach(0..<columnCount, id: \.self) { col in
                                let text = col < header.count ? header[col] : ""
                                cellView(text, isHeader: true, isLastColumn: col == columnCount - 1)
                            }
                        }
                        .background(isOnUserBubble ? Color.white.opacity(0.10) : Color.primary.opacity(0.035))

                        Rectangle()
                            .fill(lineColor)
                            .frame(height: 0.5)
                            .gridCellUnsizedAxes(.horizontal)
                    }

                    ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, cells in
                        GridRow {
                            ForEach(0..<columnCount, id: \.self) { col in
                                let text = col < cells.count ? cells[col] : ""
                                cellView(text, isHeader: false, isLastColumn: col == columnCount - 1)
                            }
                        }
                        if rowIndex + 1 < rows.count {
                            Rectangle()
                                .fill(lineColor.opacity(0.75))
                                .frame(height: 0.5)
                                .gridCellUnsizedAxes(.horizontal)
                        }
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(lineColor, lineWidth: 0.5)
                )
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
    }

    private func cellView(_ text: String, isHeader: Bool, isLastColumn: Bool) -> some View {
        Text(MarkdownRenderCache.inlineAttributed(text, foreground: tint))
            .font(isHeader ? .footnote.weight(.semibold) : .footnote)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 220, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .overlay(alignment: .trailing) {
                if !isLastColumn {
                    Rectangle()
                        .fill(lineColor.opacity(0.75))
                        .frame(width: 0.5)
                }
            }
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

// MARK: - 极简引用（无灰底盒子，纯左 2.5pt 细竖线 + 次级文字色）

struct MarkdownQuoteBlock: View {
    let lines: [String]
    let foreground: Color

    private var isOnUserBubble: Bool { foreground == .white }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Capsule()
                .fill(isOnUserBubble ? Color.white.opacity(0.55) : Color.primary.opacity(0.24))
                .frame(width: 2.5)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(MarkdownRenderCache.inlineAttributed(
                        line,
                        foreground: isOnUserBubble ? Color.white.opacity(0.88) : .secondary,
                        toneKey: isOnUserBubble ? "UQ" : "AQ"
                    ))
                    .lineSpacing(2.5)
                }
            }
        }
        .padding(.vertical, 1)
    }
}

// MARK: - 列表组（三级层级符号 • / ◦ / ▪ + 紧凑 3pt 条目 + 悬挂缩进）

struct MarkdownListItemData: Equatable {
    let marker: String
    let text: String
    let depth: Int

    var displayMarker: String {
        guard marker == "•" else { return marker }
        switch depth {
        case 0: return "•"
        case 1: return "◦"
        // 用短破折号 `–` 替代 Unicode `▪`：避免 iOS 回退成彩色 Emoji 黑色方块（2026-12-06 截图实测）。
        default: return "–"
        }
    }
}

struct MarkdownListBlock: View {
    let items: [MarkdownListItemData]
    let foreground: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let symbol = item.displayMarker
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(symbol)
                        .font(.body.weight(item.marker == "•" ? .medium : .regular))
                        .foregroundStyle(foreground.opacity(0.55))
                        .frame(minWidth: item.marker == "•" ? 9 : 16, alignment: .leading)
                    Text(MarkdownRenderCache.inlineAttributed(item.text, foreground: foreground))
                        .lineSpacing(2.5)
                }
                .padding(.leading, CGFloat(item.depth) * 14)
            }
        }
    }
}
