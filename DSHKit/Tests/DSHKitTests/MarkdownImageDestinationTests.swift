import XCTest
@testable import DSHKit

final class MarkdownImageDestinationTests: XCTestCase {
    private let server = URL(string: "https://ruskamacbook-pro.tail619842.ts.net")!

    func testUnwrapStripsAngleBracketsAndWhitespace() {
        XCTAssertEqual(MarkdownImageDestination.unwrap("</tmp/pano_final191.png>"), "/tmp/pano_final191.png")
        XCTAssertEqual(MarkdownImageDestination.unwrap("  <./my shots/a b.png>  "), "./my shots/a b.png")
        XCTAssertEqual(MarkdownImageDestination.unwrap("/tmp/plain.png"), "/tmp/plain.png")
    }

    func testResolveAngleBracketAbsolutePathDoesNotPrependCwdOrLeakBrackets() {
        let resolved = MarkdownImageDestination.resolveURL(
            destination: "</tmp/pano_software.png>",
            serverURL: server,
            cwd: "/Users/ruska/projects/10-products/ontology/onto"
        )
        XCTAssertNotNil(resolved)
        let components = resolved.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        XCTAssertEqual(components?.path, "/api/file")
        let pathParam = components?.queryItems?.first(where: { $0.name == "path" })?.value
        XCTAssertEqual(pathParam, "/tmp/pano_software.png",
                       "尖括号绝对路径绝不能被当成相对路径拼上 cwd 或残留 < >")
    }

    func testResolveAngleBracketRelativePathWithSpacesJoinsCwd() {
        let resolved = MarkdownImageDestination.resolveURL(
            destination: "<./shots/screen 1.png>",
            serverURL: server,
            cwd: "/Users/ruska/work"
        )
        let components = resolved.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        let pathParam = components?.queryItems?.first(where: { $0.name == "path" })?.value
        XCTAssertEqual(pathParam, "/Users/ruska/work/shots/screen 1.png")
    }

    func testResolveFileSchemeAndHTTPSScheme() {
        let fileURL = MarkdownImageDestination.resolveURL(
            destination: "<file:///tmp/demo.png>",
            serverURL: server,
            cwd: "/Users/ruska/work"
        )
        let filePath = fileURL
            .flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
            .queryItems?.first(where: { $0.name == "path" })?.value
        XCTAssertEqual(filePath, "/tmp/demo.png")

        let remoteURL = MarkdownImageDestination.resolveURL(
            destination: "<https://example.com/a.png>",
            serverURL: server,
            cwd: nil
        )
        XCTAssertEqual(remoteURL?.absoluteString, "https://example.com/a.png")
    }
}
