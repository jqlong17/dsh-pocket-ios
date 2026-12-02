import XCTest
@testable import DSHKit

final class SelectableTextPlannerTests: XCTestCase {
    // 文字 → 表格 → 文字：必须全部出现在同一份纯文本里（这是「跨表格选中」的前提）
    func testFlattensAllBlocksIntoOneText() {
        let raw = """
        前面的说明

        | 列 A | 列 B |
        | --- | --- |
        | 1 | 2 |

        后面的说明
        """
        let text = SelectableTextPlanner.plainText(from: MarkdownBlockParser.blocks(from: raw))
        XCTAssertTrue(text.contains("前面的说明"))
        XCTAssertTrue(text.contains("列 A | 列 B"))
        XCTAssertTrue(text.contains("1 | 2"))
        XCTAssertTrue(text.contains("后面的说明"))
        // 顺序不能乱：表格夹在两段文字中间
        let first = text.range(of: "前面的说明")!.lowerBound
        let table = text.range(of: "列 A")!.lowerBound
        let last = text.range(of: "后面的说明")!.lowerBound
        XCTAssertTrue(first < table && table < last)
    }

    // 代码块保留缩进与内容，且被标记成 code 样式
    func testCodeLinesKeepIndentation() {
        let raw = """
        ```swift
        let a = 1
            let b = 2
        ```
        """
        let lines = SelectableTextPlanner.lines(from: MarkdownBlockParser.blocks(from: raw))
        let code = lines.filter { $0.style == .code }.map(\.text)
        XCTAssertEqual(code, ["let a = 1", "    let b = 2"])
    }

    // 列表项：渲染成 • 前缀；缩进的续行被块解析器当成独立段落（当前语义，记录下来）
    func testListItemMarkerAndContinuation() {
        let raw = """
        - 第一行
          第二行
        """
        let lines = SelectableTextPlanner.lines(from: MarkdownBlockParser.blocks(from: raw))
        let body = lines.filter { $0.style == .body }.map(\.text)
        XCTAssertTrue(body.contains("• 第一行"), "\(body)")
        XCTAssertTrue(body.contains("第二行"), "\(body)")
    }

    // 图片变成可复制的占位
    func testImageBecomesPlaceholder() {
        let lines = SelectableTextPlanner.lines(from: MarkdownBlockParser.blocks(from: "![示意图](/tmp/a.png)"))
        XCTAssertEqual(lines.first?.text, "[图片：示意图]")
        XCTAssertEqual(lines.first?.style, .image)
    }

    // 标题单独成行、带 title 样式
    func testHeadingStyle() {
        let lines = SelectableTextPlanner.lines(from: MarkdownBlockParser.blocks(from: "## 小标题\n正文"))
        XCTAssertEqual(lines.first, SelectableLine(text: "小标题", style: .heading(level: 2)))
    }
}
