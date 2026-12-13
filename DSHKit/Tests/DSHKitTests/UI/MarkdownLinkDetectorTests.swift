import XCTest
@testable import DSHKit

final class MarkdownLinkDetectorTests: XCTestCase {
    func testDetectsBareURLWithChinesePunctuationBoundary() {
        let text = "打开 Cloudflare R2 页面：https://dash.cloudflare.com/8a342881/r2/api-tokens，然后点击创建。"
        let matches = MarkdownLinkDetector.matches(in: text)
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches[0].urlString, "https://dash.cloudflare.com/8a342881/r2/api-tokens")
        XCTAssertEqual(String(text[matches[0].range]), matches[0].urlString)
    }

    func testPreservesBalancedParenthesesAndTrimsUnmatchedClosingParen() {
        let text = "参考 (https://en.wikipedia.org/wiki/Swift_(programming_language)) 和 https://example.com/a)."
        let matches = MarkdownLinkDetector.matches(in: text)
        XCTAssertEqual(matches.map(\.urlString), [
            "https://en.wikipedia.org/wiki/Swift_(programming_language)",
            "https://example.com/a"
        ])
    }

    func testExactWebURLMatchesCodeWrappedURLAndRejectsFilenames() {
        XCTAssertEqual(
            MarkdownLinkDetector.exactWebURL(from: "https://dash.cloudflare.com/8a34/r2/api-tokens")?.absoluteString,
            "https://dash.cloudflare.com/8a34/r2/api-tokens"
        )
        XCTAssertEqual(
            MarkdownLinkDetector.exactWebURL(from: "<https://example.com/docs>")?.absoluteString,
            "https://example.com/docs"
        )
        XCTAssertNil(MarkdownLinkDetector.exactWebURL(from: "data.json"))
        XCTAssertNil(MarkdownLinkDetector.exactWebURL(from: "r2.dev"))
        XCTAssertNil(MarkdownLinkDetector.exactWebURL(from: "curl https://example.com"))
    }

    func testActionDescriptorHandlesWebAndFileURLs() {
        let web = MarkdownLinkDetector.actionDescriptor(for: URL(string: "https://example.com/a")!)
        XCTAssertTrue(web.canOpenExternally)
        XCTAssertFalse(web.isFileURL)
        XCTAssertEqual(web.shortTitle, "example.com")
        XCTAssertEqual(web.primaryCopyText, "https://example.com/a")
        XCTAssertNil(web.secondaryCopyText)

        let file = MarkdownLinkDetector.actionDescriptor(for: URL(string: "file:///Users/ruska/notes.md")!)
        XCTAssertFalse(file.canOpenExternally)
        XCTAssertTrue(file.isFileURL)
        XCTAssertEqual(file.shortTitle, "notes.md")
        XCTAssertEqual(file.primaryCopyText, "/Users/ruska/notes.md")
        XCTAssertEqual(file.secondaryCopyText, "file:///Users/ruska/notes.md")
    }
}
