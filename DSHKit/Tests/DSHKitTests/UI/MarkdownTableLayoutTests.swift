import XCTest
@testable import DSHKit

final class MarkdownTableLayoutTests: XCTestCase {
    func testEmptyHeaderReturnsEmptyWidths() {
        XCTAssertEqual(MarkdownTableLayout.columnWidths(header: [], rows: []), [])
    }

    func testWidthsAreClampedWithinReadableBounds() {
        let widths = MarkdownTableLayout.columnWidths(
            header: ["ID", "说明"],
            rows: [["1", String(repeating: "很长的一段中文描述内容", count: 8)]]
        )
        XCTAssertEqual(widths.count, 2)
        XCTAssertEqual(widths[0], MarkdownTableLayout.minColumnWidth)
        XCTAssertEqual(widths[1], MarkdownTableLayout.maxColumnWidth)
    }

    func testWideMultiColumnTableExceedsPhoneWidthForHorizontalScroll() {
        let header = ["维度", "ChatGPT iOS", "Claude iOS", "DSH Pocket", "建议演进方向"]
        let rows = [
            ["列表容器", "UICollectionView 块级复用", "UICollectionView 块级复用", "ScrollView + VStack", "优先加缓存，长期块级复用"]
        ]
        let widths = MarkdownTableLayout.columnWidths(header: header, rows: rows)
        XCTAssertEqual(widths.count, 5)
        XCTAssertGreaterThan(widths.reduce(0, +), 341, "5 列中文宽表总宽应大于气泡宽度以触发横向滚动")
    }

    func testInlineMarkdownDelimitersDoNotInflateColumnWidth() {
        let plain = MarkdownTableLayout.columnWidths(header: ["A"], rows: [["ok"]])
        let marked = MarkdownTableLayout.columnWidths(header: ["**A**"], rows: [["`ok`"]])
        XCTAssertEqual(plain, marked)
    }
}
