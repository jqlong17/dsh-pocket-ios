import XCTest
@testable import DSHKit

final class InlineMarkdownParserTests: XCTestCase {
    private func plain(_ runs: [InlineMarkdownRun]) -> String {
        runs.map(\.text).joined()
    }

    // 中文夹着 ** 时，Foundation 会整段失效；这里必须正常加粗且不留星号
    func testBoldAdjacentToChinese() {
        let runs = InlineMarkdownParser.runs(from: "前**表格（含 H1/H2）**后")
        XCTAssertEqual(plain(runs), "前表格（含 H1/H2）后")
        XCTAssertEqual(runs.count, 3)
        XCTAssertEqual(runs[1].style, .bold)
        XCTAssertFalse(plain(runs).contains("**"))
    }

    func testInlineCode() {
        let runs = InlineMarkdownParser.runs(from: "用 `NSTextAttachment` 内联")
        XCTAssertEqual(plain(runs), "用 NSTextAttachment 内联")
        XCTAssertEqual(runs.first { $0.style == .code }?.text, "NSTextAttachment")
    }

    func testBoldAndItalic() {
        let runs = InlineMarkdownParser.runs(from: "**粗体**和*斜体*")
        XCTAssertEqual(plain(runs), "粗体和斜体")
        XCTAssertTrue(runs.contains { $0.text == "粗体" && $0.style == .bold })
        XCTAssertTrue(runs.contains { $0.text == "斜体" && $0.style == .italic })
    }

    func testItalicInsideBold() {
        let runs = InlineMarkdownParser.runs(from: "**粗 *斜* 体**")
        XCTAssertEqual(plain(runs), "粗 斜 体")
        XCTAssertTrue(runs.contains { $0.text == "斜" && $0.style.contains(.bold) && $0.style.contains(.italic) })
    }

    func testLink() {
        let runs = InlineMarkdownParser.runs(from: "见[文档](https://example.com)")
        XCTAssertEqual(plain(runs), "见文档")
        XCTAssertEqual(runs.first { $0.link != nil }?.link, "https://example.com")
    }

    // 未闭合的标记原样保留（不能把用户的 `**` 吃掉）
    func testUnclosedMarkerStaysLiteral() {
        let runs = InlineMarkdownParser.runs(from: "这个 **没闭合")
        XCTAssertEqual(plain(runs), "这个 **没闭合")
        XCTAssertFalse(runs.contains { $0.style.contains(.bold) })
    }

    // 强调里套行内代码（代码内容本身是 **）：两种嵌套都要正确
    func testCodeInsideBold() {
        let runs = InlineMarkdownParser.runs(from: "对**中文夹着 `**`** 的情况")
        XCTAssertEqual(plain(runs), "对中文夹着 ** 的情况")
        XCTAssertTrue(runs.contains { $0.text == "**" && $0.style.contains(.code) })
        // 除了代码段里的两个星号，不应再有裸露的 **
        let codeText = runs.filter { $0.style.contains(.code) }.map(\.text).joined()
        let visible = plain(runs).replacingOccurrences(of: codeText, with: "")
        XCTAssertFalse(visible.contains("**"), "仍是裸露的强调标记：\(plain(runs))")
    }

    func testPlainTextUnaffected() {
        let runs = InlineMarkdownParser.runs(from: "普通一句话，没有标记。")
        XCTAssertEqual(runs, [InlineMarkdownRun(text: "普通一句话，没有标记。")])
    }

    func testLinkWithBalancedParenthesesAndAngleBrackets() {
        let runs = InlineMarkdownParser.runs(from: "查看 [截图](file:///tmp/Screenshot (1).png) 与 [封面](</tmp/a b (2).jpg>)")
        let links = runs.compactMap(\.link)
        XCTAssertEqual(links, ["file:///tmp/Screenshot (1).png", "/tmp/a b (2).jpg"])
    }
}
