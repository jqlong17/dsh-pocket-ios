import XCTest
@testable import DSHKit

/// 按顺序返回预设响应的 transport；记录请求过的 URL。
private final class ScriptedTransport: DSHHTTPTransport, @unchecked Sendable {
    struct Reply {
        let status: Int
        let headers: [String: String]
        let body: Data
    }
    private let lock = NSLock()
    private var replies: [Reply]
    private(set) var requested: [URL] = []

    init(_ replies: [Reply]) { self.replies = replies }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        requested.append(request.url!)
        let reply = replies.isEmpty ? Reply(status: 500, headers: [:], body: Data()) : replies.removeFirst()
        lock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status,
                                       httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        return (reply.body, response)
    }
}

final class HTTPRedirectFollowingTests: XCTestCase {
    // DSH /api/file 的真实行为：第一次 302 到相对地址 ?path=...&v=<version>
    func testFollowsRelativeLocationAndKeepsPath() async throws {
        let first = URL(string: "http://host:3091/api/file?path=/tmp/a.md")!
        let transport = ScriptedTransport([
            .init(status: 302, headers: ["Location": "?path=%2Ftmp%2Fa.md&v=abc123"], body: Data()),
            .init(status: 200, headers: [:], body: Data("hello".utf8)),
        ])
        let (data, response) = try await dshFetchFollowingRedirects(url: first, transport: transport)
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(String(data: data, encoding: .utf8), "hello")
        XCTAssertEqual(transport.requested.count, 2)
        XCTAssertEqual(transport.requested[1].path, "/api/file")
        XCTAssertTrue(transport.requested[1].query?.contains("v=abc123") == true)
        XCTAssertTrue(transport.requested[1].query?.contains("path=%2Ftmp%2Fa.md") == true)
    }

    func testFollowsAbsoluteLocation() async throws {
        let first = URL(string: "http://host:3091/api/file?path=/tmp/a.md")!
        let transport = ScriptedTransport([
            .init(status: 302, headers: ["Location": "http://host:3091/other?v=1"], body: Data()),
            .init(status: 200, headers: [:], body: Data("x".utf8)),
        ])
        let (_, response) = try await dshFetchFollowingRedirects(url: first, transport: transport)
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(transport.requested[1].absoluteString, "http://host:3091/other?v=1")
    }

    func testNonRedirectIsReturnedAsIs() async throws {
        let first = URL(string: "http://host:3091/api/file?path=/tmp/a.md")!
        let transport = ScriptedTransport([.init(status: 404, headers: [:], body: Data())])
        let (_, response) = try await dshFetchFollowingRedirects(url: first, transport: transport)
        XCTAssertEqual(response.statusCode, 404)
        XCTAssertEqual(transport.requested.count, 1)
    }

    func testRedirectWithoutLocationIsReturned() async throws {
        let first = URL(string: "http://host:3091/api/file?path=/tmp/a.md")!
        let transport = ScriptedTransport([.init(status: 302, headers: [:], body: Data())])
        let (_, response) = try await dshFetchFollowingRedirects(url: first, transport: transport)
        XCTAssertEqual(response.statusCode, 302)
        XCTAssertEqual(transport.requested.count, 1)
    }

    func testTooManyRedirectsThrows() async {
        let first = URL(string: "http://host:3091/api/file")!
        let transport = ScriptedTransport(Array(repeating: .init(status: 302, headers: ["Location": "/x"], body: Data()), count: 20))
        do {
            _ = try await dshFetchFollowingRedirects(url: first, transport: transport, maxRedirects: 3)
            XCTFail("应该抛 redirect 太多")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .httpTooManyRedirects)
        } catch {
            XCTFail("错误类型不符：\(error)")
        }
    }
}
