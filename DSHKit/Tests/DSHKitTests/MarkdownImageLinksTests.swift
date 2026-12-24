import XCTest
@testable import DSHKit

final class MarkdownImageLinksTests: XCTestCase {
    func testStandaloneImageLinkRecognizedAndNonImageIgnored() {
        let img = MarkdownImageLinks.standaloneImageLink(in: "  [封面.jpg](file:///Users/ruska/cover.jpg)  ")
        XCTAssertEqual(img, MarkdownImageLink(label: "封面.jpg", destination: "file:///Users/ruska/cover.jpg"))

        XCTAssertNil(MarkdownImageLinks.standaloneImageLink(in: "![封面.jpg](file:///Users/ruska/cover.jpg)"))
        XCTAssertNil(MarkdownImageLinks.standaloneImageLink(in: "[文档](https://example.com/guide)"))
        XCTAssertNil(MarkdownImageLinks.standaloneImageLink(in: "1. [封面.jpg](file:///Users/ruska/cover.jpg)"))
    }

    func testExtractsMixedListParagraphAndRemoteImageLinksInOrder() {
        let md = """
        [封面.jpg](file:///Users/ruska/out/封面.jpg)

        1. [图文-01.png](file:///Users/ruska/out/图文-01.png)（开篇对比）
        2. [图文-02.png](file:///Users/ruska/out/图文-02.png)（数据拆解）

        更多参考：[图3](file:///Users/ruska/out/3.jpeg) · [preview](https://cdn.example.com/demo.webp?w=600) · [源码](file:///Users/ruska/App.swift#L12)
        """
        let links = MarkdownImageLinks.extract(from: md)
        XCTAssertEqual(links, [
            MarkdownImageLink(label: "封面.jpg", destination: "file:///Users/ruska/out/封面.jpg"),
            MarkdownImageLink(label: "图文-01.png", destination: "file:///Users/ruska/out/图文-01.png"),
            MarkdownImageLink(label: "图文-02.png", destination: "file:///Users/ruska/out/图文-02.png"),
            MarkdownImageLink(label: "图3", destination: "file:///Users/ruska/out/3.jpeg"),
            MarkdownImageLink(label: "preview", destination: "https://cdn.example.com/demo.webp?w=600")
        ])
    }

    func testSkipsCodeFencesAndInlineBackticks() {
        let md = """
        先跳过行内代码 `[假图.png](file:///tmp/inline.png)` 和 ``[假图2.jpg](https://example.com/fake.jpg)``。

        ```markdown
        [围栏内.png](file:///tmp/fence.png)
        ```

        ~~~text
        [波浪围栏.webp](https://example.com/tilde.webp)
        ~~~

        真图片：[真图.png](~/Desktop/real.png)
        """
        let links = MarkdownImageLinks.extract(from: md)
        XCTAssertEqual(links, [
            MarkdownImageLink(label: "真图.png", destination: "~/Desktop/real.png")
        ])
    }

    func testDeduplicatesLinksAndExcludesStandardMarkdownImages() {
        let md = """
        ![封面](file:///Users/ruska/%E5%B0%81%E9%9D%A2.jpg)

        再次引用 [封面链接](file:///Users/ruska/封面.jpg#L1) 不应重复。
        [图1](file:///tmp/1.png) 和 [图1重复](</tmp/1.png>) 只保留一次。
        """
        let links = MarkdownImageLinks.extract(from: md)
        XCTAssertEqual(links, [
            MarkdownImageLink(label: "图1", destination: "file:///tmp/1.png")
        ])
    }

    func testHandlesAngleBracketsAndBalancedParenthesesInDestination() {
        let md = "查看 [截图 A](</tmp/my shots/shot 1.png>) 与 [截图 B](file:///tmp/shot_(2).png)。"
        let links = MarkdownImageLinks.extract(from: md)
        XCTAssertEqual(links, [
            MarkdownImageLink(label: "截图 A", destination: "/tmp/my shots/shot 1.png"),
            MarkdownImageLink(label: "截图 B", destination: "file:///tmp/shot_(2).png")
        ])
    }
}
