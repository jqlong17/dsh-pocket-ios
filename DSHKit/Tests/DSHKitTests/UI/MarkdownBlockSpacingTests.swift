import XCTest
@testable import DSHKit

final class MarkdownBlockSpacingTests: XCTestCase {
    func testFirstBlockHasZeroTopPadding() {
        XCTAssertEqual(MarkdownBlockSpacing.topPadding(previous: nil, current: .heading), 0)
        XCTAssertEqual(MarkdownBlockSpacing.topPadding(previous: nil, current: .paragraph), 0)
    }

    func testHeadingUsesAsymmetricEditorialSpacing() {
        // 标题上方拉开（12pt），标题下方紧贴自己管辖的正文（4pt），复刻 ChatHeadingStyle
        XCTAssertEqual(MarkdownBlockSpacing.topPadding(previous: .paragraph, current: .heading), 12)
        XCTAssertEqual(MarkdownBlockSpacing.topPadding(previous: .heading, current: .paragraph), 4)
        XCTAssertEqual(MarkdownBlockSpacing.topPadding(previous: .heading, current: .list), 4)
    }

    func testParagraphAndStructuredBlocksUseCompactRhythm() {
        XCTAssertEqual(MarkdownBlockSpacing.topPadding(previous: .paragraph, current: .paragraph), 8)
        XCTAssertEqual(MarkdownBlockSpacing.topPadding(previous: .paragraph, current: .code), 9)
        XCTAssertEqual(MarkdownBlockSpacing.topPadding(previous: .table, current: .paragraph), 9)
        XCTAssertEqual(MarkdownBlockSpacing.topPadding(previous: .quote, current: .paragraph), 8)
    }
}
