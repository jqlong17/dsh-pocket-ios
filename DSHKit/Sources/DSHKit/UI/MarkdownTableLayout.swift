// MarkdownTableLayout
//
// 纯逻辑宽表格列宽估算器：
// 按 CJK 双宽 / ASCII 单宽估算每列阅读宽度，并夹紧在 [64, 220]pt 之间。
// 少列表格撑满卡片宽度，多列宽表格超出容器宽度后平滑横向滚动，彻底避免中文被挤成一字一行。

import CoreGraphics
import Foundation

public enum MarkdownTableLayout {
    public static let minColumnWidth: CGFloat = 64
    public static let maxColumnWidth: CGFloat = 220
    private static let unitCharWidth: CGFloat = 7.4
    private static let horizontalCellPadding: CGFloat = 20

    public static func columnWidths(header: [String], rows: [[String]]) -> [CGFloat] {
        let columnCount = max(header.count, rows.map(\.count).max() ?? 0)
        guard columnCount > 0 else { return [] }

        var widths = [CGFloat](repeating: minColumnWidth, count: columnCount)

        func measure(_ cells: [String], weightBoost: CGFloat) {
            for (index, cell) in cells.enumerated() where index < columnCount {
                let visualUnits = visualCharacterUnits(cell)
                let estimated = visualUnits * unitCharWidth * weightBoost + horizontalCellPadding
                let clamped = min(max(estimated, minColumnWidth), maxColumnWidth)
                widths[index] = max(widths[index], ceil(clamped))
            }
        }

        measure(header, weightBoost: 1.08)
        for row in rows {
            measure(row, weightBoost: 1.0)
        }
        return widths
    }

    private static func visualCharacterUnits(_ text: String) -> CGFloat {
        var units: CGFloat = 0
        for scalar in text.unicodeScalars {
            // 中日韩宽字符与全角标点按 2 个半角单位估算
            if scalar.value >= 0x1100 {
                units += 2.0
            } else {
                units += 1.0
            }
        }
        return units
    }
}
