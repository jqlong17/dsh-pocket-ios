import XCTest
@testable import DSHKit

final class SessionHistoryTests: XCTestCase {
    /// 按 beforeSeq 返回两页消息；第三页为空。
    private final class PagingTransport: DSHHTTPTransport, @unchecked Sendable {
        var befores: [Int?] = []

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            let payload = body?["payload"] as? [String: Any]
            let args = payload?["args"] as? [String: Any]
            let pageRequest = args?["request"] as? [String: Any]
            let before = pageRequest?["beforeSeq"] as? Int
            befores.append(before)

            let seqs: [Int]
            switch before {
            case .none: seqs = [3, 4]
            case 3: seqs = [1, 2]
            default: seqs = []
            }
            let records = seqs.map { seq -> [String: Any] in
                ["event": [
                    "type": "user/message",
                    "seq": seq,
                    "data": [
                        "content": [["type": "text", "text": "m\(seq)"]],
                        "source": ["kind": "user"],
                        "role": "user",
                        "id": "msg-\(seq)",
                    ],
                ]]
            }
            let response: [String: Any] = ["result": ["value": ["records": records]]]
            let data = try JSONSerialization.data(withJSONObject: response)
            let http = HTTPURLResponse(url: request.url!, statusCode: 200,
                                       httpVersion: nil, headerFields: nil)!
            return (data, http)
        }
    }

    func testAllMessagesPaginatesBackwardsUntilEmpty() async throws {
        let transport = PagingTransport()
        let client = DSHClient(baseURL: URL(string: "http://127.0.0.1:3081")!,
                               http: transport,
                               webSocket: MockWebSocketTransport(),
                               retrySleep: { _ in })
        let messages = try await client.allMessages(sessionId: "s1", pageSize: 2)
        XCTAssertEqual(messages.map(\.text), ["m1", "m2", "m3", "m4"])
        XCTAssertEqual(transport.befores.count, 3)
        XCTAssertNil(transport.befores[0])
        XCTAssertEqual(transport.befores[1], 3)
        XCTAssertEqual(transport.befores[2], 1)
    }
}
