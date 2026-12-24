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

    func testIsImageDestinationWhitelistAndQueryFragmentStripping() {
        for ext in ["png", "jpg", "jpeg", "webp", "gif", "heic", "bmp", "avif", "PNG", "JPG"] {
            XCTAssertTrue(MarkdownImageDestination.isImageDestination("/tmp/photo.\(ext)"), "应识别 .\(ext)")
            XCTAssertTrue(MarkdownImageDestination.isImageDestination("file:///Users/ruska/%E5%B0%81%E9%9D%A2.\(ext)#L12"))
            XCTAssertTrue(MarkdownImageDestination.isImageDestination("https://cdn.example.com/pic.\(ext)?w=800#preview"))
        }
        XCTAssertTrue(MarkdownImageDestination.isImageDestination("<~/Desktop/截图 01.png>"))
        XCTAssertTrue(MarkdownImageDestination.isImageDestination("https://host.ts.net/api/file?path=%2Ftmp%2Fcover.jpg"))

        XCTAssertFalse(MarkdownImageDestination.isImageDestination("/tmp/readme.md"))
        XCTAssertFalse(MarkdownImageDestination.isImageDestination("file:///Users/ruska/App.swift#L42"))
        XCTAssertFalse(MarkdownImageDestination.isImageDestination("https://example.com/page?next=a.png"))
        XCTAssertFalse(MarkdownImageDestination.isImageDestination(".png"))
        XCTAssertFalse(MarkdownImageDestination.isImageDestination(""))
    }

    func testResolveTildePathPassesThroughToApiFile() {
        let resolved = MarkdownImageDestination.resolveURL(
            destination: "~/Desktop/封面 01.png",
            serverURL: server,
            cwd: "/Users/ruska/work"
        )
        let components = resolved.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        XCTAssertEqual(components?.path, "/api/file")
        XCTAssertEqual(components?.queryItems?.first(where: { $0.name == "path" })?.value, "~/Desktop/封面 01.png")
    }

    func testResolveFileURLStripsLineAnchorAndDecodesChineseAndSpaces() {
        let resolved = MarkdownImageDestination.resolveURL(
            destination: "file:///Users/ruska/Documents/%E5%9B%BE%E6%96%87%2001.png#L10-L20",
            serverURL: server,
            cwd: nil
        )
        let components = resolved.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        XCTAssertEqual(components?.path, "/api/file")
        XCTAssertEqual(
            components?.queryItems?.first(where: { $0.name == "path" })?.value,
            "/Users/ruska/Documents/图文 01.png"
        )
    }

    func testResolveEncodesLiteralPlusSignInPathQuery() {
        let resolved = MarkdownImageDestination.resolveURL(
            destination: "/tmp/a+b.png",
            serverURL: server,
            cwd: nil
        )
        XCTAssertNotNil(resolved)
        XCTAssertTrue(resolved?.absoluteString.contains("a%2Bb.png") == true,
                      "路径中的 + 必须编码为 %2B，避免服务端按空格解码：\(resolved?.absoluteString ?? "")")
    }

    func testResolveHTTPSWithSpacesAndChineseStaysRemoteAndNeverFallsIntoApiFile() {
        let resolved = MarkdownImageDestination.resolveURL(
            destination: "https://cdn.example.com/图册/封面 01.png",
            serverURL: server,
            cwd: "/Users/ruska/work"
        )
        XCTAssertNotNil(resolved)
        XCTAssertEqual(resolved?.scheme, "https")
        XCTAssertEqual(resolved?.host, "cdn.example.com")
        XCTAssertFalse(resolved?.absoluteString.contains("/api/file") == true,
                       "含中文/空格的远程 https 图绝不能误落到本地 /api/file")
    }

    func testResolveFileLocalhostStripsLocalhostPrefix() {
        let resolved = MarkdownImageDestination.resolveURL(
            destination: "file://localhost/Users/ruska/Desktop/Screenshot%20(1).png",
            serverURL: server,
            cwd: "/Users/ruska/work"
        )
        let pathParam = resolved
            .flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
            .queryItems?.first(where: { $0.name == "path" })?.value
        XCTAssertEqual(pathParam, "/Users/ruska/Desktop/Screenshot (1).png")
    }

    // 回归：老用户带历史主机地址进演示模式时，绝不能把本地演示图拼成旧主机的 /api/file 发起真实请求
    func testDemoModeResolvesLocalFileFirstAndNeverHitsSavedServerURL() {
        let localFile = "/tmp/dsh-demo-images/插件架构预览.png"
        let resolved = MarkdownImageDestination.resolveURL(
            destination: "file:///tmp/dsh-demo-images/%E6%8F%92%E4%BB%B6%E6%9E%B6%E6%9E%84%E9%A2%84%E8%A7%88.png",
            serverURL: server,
            cwd: "~/projects/dsh",
            isDemoMode: true,
            localFileExists: { $0 == localFile }
        )
        XCTAssertEqual(resolved, URL(fileURLWithPath: localFile))
        XCTAssertTrue(resolved?.isFileURL == true, "演示模式必须直接返回本地 file:// URL")

        // 演示模式下远程 URL 或不存在的本地路径必须返回 nil，绝不向外联网
        XCTAssertNil(MarkdownImageDestination.resolveURL(
            destination: "https://example.com/remote.png",
            serverURL: server,
            cwd: nil,
            isDemoMode: true,
            localFileExists: { _ in true }
        ))
        XCTAssertNil(MarkdownImageDestination.resolveURL(
            destination: "file:///tmp/missing.png",
            serverURL: server,
            cwd: nil,
            isDemoMode: true,
            localFileExists: { _ in false }
        ))
    }
}
