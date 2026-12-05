import XCTest
@testable import DSHKit

final class CodeSyntaxTokenizerTests: XCTestCase {
    func testTokenizingPreservesOriginalCodeVerbatim() {
        let code = """
        // Calculate sum
        func add(_ a: Int, _ b: Int) -> Int {
            let message = "result: \\(a + b)"
            return a + b + 42
        }
        """
        let spans = CodeSyntaxTokenizer.tokenize(code, language: "swift")
        XCTAssertEqual(spans.map(\.text).joined(), code, "词法切分不得丢失或篡改任何字符")
    }

    func testSwiftKeywordsCommentsStringsNumbersAndTypesAreClassified() {
        let code = """
        // note
        let count: Int = 123
        let name = "hello"
        """
        let spans = CodeSyntaxTokenizer.tokenize(code, language: "swift")
        XCTAssertTrue(spans.contains { $0.kind == .comment && $0.text == "// note" })
        XCTAssertTrue(spans.contains { $0.kind == .keyword && $0.text == "let" })
        XCTAssertTrue(spans.contains { $0.kind == .type && $0.text == "Int" })
        XCTAssertTrue(spans.contains { $0.kind == .number && $0.text == "123" })
        XCTAssertTrue(spans.contains { $0.kind == .string && $0.text == "\"hello\"" })
    }

    func testPythonHashCommentAndKeywords() {
        let code = "# comment\ndef run():\n    return True"
        let spans = CodeSyntaxTokenizer.tokenize(code, language: "python")
        XCTAssertEqual(spans.map(\.text).joined(), code)
        XCTAssertTrue(spans.contains { $0.kind == .comment && $0.text == "# comment" })
        XCTAssertTrue(spans.contains { $0.kind == .keyword && $0.text == "def" })
        XCTAssertTrue(spans.contains { $0.kind == .keyword && $0.text == "return" })
        XCTAssertTrue(spans.contains { $0.kind == .keyword && $0.text == "True" })
    }

    func testEscapedQuotesInsideStringsDoNotBreakScanning() {
        let code = #"let s = "a \"quoted\" b" + "c""#
        let spans = CodeSyntaxTokenizer.tokenize(code, language: "swift")
        XCTAssertEqual(spans.map(\.text).joined(), code)
        let strings = spans.filter { $0.kind == .string }.map(\.text)
        XCTAssertEqual(strings, [#""a \"quoted\" b""#, #""c""#])
    }

    func testCacheReturnsConsistentSpans() {
        let code = "const x = 99"
        let first = CodeSyntaxCache.spans(for: code, language: "ts")
        let second = CodeSyntaxCache.spans(for: code, language: "ts")
        XCTAssertEqual(first, second)
        XCTAssertTrue(first.contains { $0.kind == .keyword && $0.text == "const" })
    }
}
