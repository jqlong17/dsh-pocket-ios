import XCTest
@testable import DSHKit

final class MarkdownFileLinkTests: XCTestCase {
    func testAbsolutePathMarkdown() {
        let url = URL(string: "/Users/me/proj/docs/x.md")!
        XCTAssertEqual(MarkdownFileLink.previewPath(for: url), "/Users/me/proj/docs/x.md")
    }

    func testPercentEncodedPathIsDecoded() {
        // 消息里是 `[x](/Users/me/.../%E9%9D%A2%E5%90%91CLI.md)` 这种百分号编码
        let url = URL(string: "/Users/me/docs/%E9%9D%A2%E5%90%91CLI%E8%AE%BE%E8%AE%A1.md")!
        XCTAssertEqual(MarkdownFileLink.previewPath(for: url), "/Users/me/docs/面向CLI设计.md")
    }

    func testFileURL() {
        let url = URL(fileURLWithPath: "/tmp/note.md")
        XCTAssertEqual(MarkdownFileLink.previewPath(for: url), "/tmp/note.md")
    }

    func testRelativePathUsesCwd() {
        let url = URL(string: "docs/future/x.md")!
        XCTAssertEqual(MarkdownFileLink.previewPath(for: url, cwd: "/Users/me/proj"),
                       "/Users/me/proj/docs/future/x.md")
    }

    func testRelativePathWithoutCwdIsNotPreviewable() {
        let url = URL(string: "docs/future/x.md")!
        XCTAssertNil(MarkdownFileLink.previewPath(for: url))
    }

    func testNonMarkdownIsNotPreviewable() {
        XCTAssertNil(MarkdownFileLink.previewPath(for: URL(string: "/tmp/a.png")!))
        XCTAssertNil(MarkdownFileLink.previewPath(for: URL(string: "/tmp/a.swift")!))
    }

    func testWebURLIsNotLocalFile() {
        XCTAssertNil(MarkdownFileLink.previewPath(for: URL(string: "https://example.com/a.md")!))
    }

    func testDotDotIsStandardized() {
        let url = URL(string: "/Users/me/proj/docs/../README.md")!
        XCTAssertEqual(MarkdownFileLink.previewPath(for: url), "/Users/me/proj/README.md")
    }

    func testDisplayName() {
        XCTAssertEqual(MarkdownFileLink.displayName(for: "/Users/me/x.md"), "x.md")
    }
}
