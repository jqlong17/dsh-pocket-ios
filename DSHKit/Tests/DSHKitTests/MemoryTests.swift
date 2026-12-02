import XCTest
@testable import DSHKit

final class MemoryTests: XCTestCase {
    private func client(_ transport: DSHHTTPTransport) -> DSHClient {
        DSHClient(baseURL: URL(string: "http://127.0.0.1:3081")!,
                  http: transport,
                  webSocket: MockWebSocketTransport(),
                  retrySleep: { _ in })
    }

    private func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    // MARK: 解码

    func testSnapshotParsesEntriesAndInjectionFlag() throws {
        let data = json([
            "ok": true,
            "enabled": true,
            "injected": true,
            "file": "/Users/me/.dsh/dsh-pocket-ios/memory.json",
            "entries": [
                ["id": "m_1", "text": "先给结论", "scope": "global",
                 "source": "user", "createdAt": 10, "updatedAt": 20],
                ["id": "m_2", "text": "我在做 DSH Pocket", "category": "project",
                 "source": "agent", "createdAt": 11, "updatedAt": 12],
            ],
        ])
        let snapshot = try MemoryDecoding.snapshot(from: data)
        XCTAssertEqual(snapshot.entries.count, 2)
        XCTAssertTrue(snapshot.enabled)
        XCTAssertTrue(snapshot.injected)
        XCTAssertEqual(snapshot.file, "/Users/me/.dsh/dsh-pocket-ios/memory.json")
        XCTAssertEqual(snapshot.entries[0].scope, "global")
        XCTAssertEqual(snapshot.entries[0].text, "先给结论")
        XCTAssertFalse(snapshot.entries[0].isFromAgent)
        XCTAssertTrue(snapshot.entries[1].isFromAgent)
        XCTAssertEqual(snapshot.entries[1].updatedAt, 12)
    }

    func testSnapshotDropsDirtyEntries() throws {
        let data = json([
            "entries": [
                ["id": "m_1", "text": "ok"],
                ["id": "", "text": "no id"],
                ["id": "m_2"],
                ["text": "no id"],
            ],
        ])
        let snapshot = try MemoryDecoding.snapshot(from: data)
        XCTAssertEqual(snapshot.entries.count, 1)
        XCTAssertEqual(snapshot.entries[0].id, "m_1")
        // 老服务端不返回 injected 时按「已注入」显示，避免误报功能失效。
        XCTAssertTrue(snapshot.injected)
    }

    func testSnapshotRejectsNonObjectBody() {
        XCTAssertThrowsError(try MemoryDecoding.snapshot(from: Data("[]".utf8)))
    }

    // MARK: 客户端

    func testMemoryRequestParsesSnapshot() async throws {
        let body = json([
            "ok": true,
            "injected": false,
            "entries": [["id": "m_1", "text": "先给结论",
                         "scope": "global", "source": "user", "createdAt": 1, "updatedAt": 2]],
        ])
        let transport = FlakyHTTPTransport { _ in .success((200, body)) }
        let snapshot = try await client(transport).memory()
        XCTAssertEqual(snapshot.entries.count, 1)
        XCTAssertFalse(snapshot.injected)
        XCTAssertEqual(transport.requests.last?.httpMethod, "GET")
        XCTAssertEqual(transport.requests.last?.url?.path, "/dsh-pocket-ios/memory")
    }

    func testServerErrorCarriesCodeAndMessage() async {
        let body = json(["ok": false, "error": ["code": "duplicate", "message": "已经有一条一样的记忆了"]])
        let transport = FlakyHTTPTransport { _ in .success((409, body)) }
        do {
            _ = try await client(transport).addMemory(text: "先给结论", scope: "global")
            XCTFail("409 应当抛错")
        } catch let error as MemoryAPIFailure {
            XCTAssertEqual(error, .server(code: "duplicate", message: "已经有一条一样的记忆了"))
        } catch {
            XCTFail("期望 MemoryAPIFailure，实际 \(error)")
        }
    }

    func testAddSendsJSONBody() async throws {
        let body = json([
            "ok": true,
            "entry": ["id": "m_9", "text": "先给结论", "scope": "global",
                      "source": "user", "createdAt": 1, "updatedAt": 1],
        ])
        let transport = FlakyHTTPTransport { _ in .success((200, body)) }
        let entry = try await client(transport).addMemory(text: "先给结论", scope: "global")
        XCTAssertEqual(entry.id, "m_9")
        XCTAssertEqual(transport.requests.last?.httpMethod, "POST")
        let sent = try JSONSerialization.jsonObject(with: transport.requests.last?.httpBody ?? Data()) as? [String: Any]
        XCTAssertEqual(sent?["text"] as? String, "先给结论")
    }
}

extension MemoryTests {
    func testSetMemoryEnabledSendsPatch() async throws {
        let body = (try? JSONSerialization.data(withJSONObject: ["ok": true, "enabled": true])) ?? Data()
        let transport = FlakyHTTPTransport { _ in .success((200, body)) }
        let enabled = try await client(transport).setMemoryEnabled(true)
        XCTAssertTrue(enabled)
        XCTAssertEqual(transport.requests.last?.httpMethod, "PATCH")
        XCTAssertEqual(transport.requests.last?.url?.path, "/dsh-pocket-ios/memory/settings")
        let sent = try JSONSerialization.jsonObject(with: transport.requests.last?.httpBody ?? Data()) as? [String: Any]
        XCTAssertEqual(sent?["enabled"] as? Bool, true)
    }

    func testProjectScopeSendsPath() async throws {
        let body = (try? JSONSerialization.data(withJSONObject: [
            "ok": true,
            "entry": ["id": "m_3", "text": "用 pnpm",
                      "scope": "project:/Users/me/proj", "source": "user",
                      "createdAt": 1, "updatedAt": 1],
        ])) ?? Data()
        let transport = FlakyHTTPTransport { _ in .success((200, body)) }
        let entry = try await client(transport).addMemory(
            text: "用 pnpm",
            scope: "project", projectPath: "/Users/me/proj"
        )
        XCTAssertEqual(entry.scope, "project:/Users/me/proj")
        let sent = try JSONSerialization.jsonObject(with: transport.requests.last?.httpBody ?? Data()) as? [String: Any]
        XCTAssertEqual(sent?["scope"] as? String, "project")
        XCTAssertEqual(sent?["path"] as? String, "/Users/me/proj")
    }
}

extension MemoryTests {
    func testExportReturnsZipBytes() async throws {
        let bytes = Data([0x50, 0x4b, 0x03, 0x04, 0x00])
        let transport = FlakyHTTPTransport { _ in .success((200, bytes)) }
        let data = try await client(transport).exportMemory()
        XCTAssertEqual(data, bytes)
        XCTAssertEqual(transport.requests.last?.url?.path, "/dsh-pocket-ios/memory/export")
        XCTAssertEqual(transport.requests.last?.httpMethod, "GET")
    }

    func testMemoryRequestCarriesDeviceToken() async throws {
        let body = (try? JSONSerialization.data(withJSONObject: ["ok": true, "entries": []])) ?? Data()
        let transport = FlakyHTTPTransport { _ in .success((200, body)) }
        let client = DSHClient(baseURL: URL(string: "http://127.0.0.1:3081")!,
                               deviceToken: "tok-123",
                               http: transport,
                               webSocket: MockWebSocketTransport(),
                               retrySleep: { _ in })
        _ = try await client.memory()
        XCTAssertEqual(transport.requests.last?.value(forHTTPHeaderField: "x-dsh-pocket-device"), "tok-123")
    }
}

extension MemoryTests {
    func testGenerateMemoriesPostsTranscriptAndParsesCandidates() async throws {
        let body = (try? JSONSerialization.data(withJSONObject: [
            "ok": true, "candidates": ["先给结论", "用 pnpm"],
        ])) ?? Data()
        let transport = FlakyHTTPTransport { _ in .success((200, body)) }
        let candidates = try await client(transport).generateMemories(
            sessionId: "s1",
            messages: [["role": "user", "text": "先给结论"], ["role": "assistant", "text": "好"]],
            scope: "project", path: "/Users/me/proj", scopeSessionId: "s2"
        )
        XCTAssertEqual(candidates, ["先给结论", "用 pnpm"])
        XCTAssertEqual(transport.requests.last?.url?.path, "/dsh-pocket-ios/memory/generate")
        let sent = try JSONSerialization.jsonObject(with: transport.requests.last?.httpBody ?? Data()) as? [String: Any]
        XCTAssertEqual(sent?["sessionId"] as? String, "s1")
        XCTAssertEqual(sent?["scope"] as? String, "project")
        XCTAssertEqual(sent?["path"] as? String, "/Users/me/proj")
        XCTAssertEqual(sent?["scopeSessionId"] as? String, "s2")
        XCTAssertEqual((sent?["messages"] as? [[String: String]])?.count, 2)
    }
func testGenerationRetryOnlyCoversTransientCodes() {
    XCTAssertTrue(MemoryGenerationRetry.shouldRetry(code: "bad-body"))
    XCTAssertTrue(MemoryGenerationRetry.shouldRetry(code: "http-503"))
    XCTAssertFalse(MemoryGenerationRetry.shouldRetry(code: "unauthorized"))
    XCTAssertFalse(MemoryGenerationRetry.shouldRetry(code: "disabled"))
    XCTAssertFalse(MemoryGenerationRetry.shouldRetry(code: "invalid-scope"))
}
func testTranscriptTrimStopsAtTheHostLimit() {
    let messages = [
        ["role": "user", "text": String(repeating: "x", count: 7000)],
        ["role": "assistant", "text": String(repeating: "y", count: 7000)],
    ]
    let trimmed = MemoryTranscript.trimmed(messages)
    XCTAssertEqual(trimmed.count, 1)
    XCTAssertEqual(trimmed.first?["role"], "user")
    XCTAssertEqual(trimmed.first?["text"]?.count, 7000)
}

func testTranscriptTrimDropsEmptyAndKeepsShortOnes() {
    let messages = [
        ["role": "user", "text": "  "],
        ["role": "user", "text": "先给结论"],
        ["role": "assistant", "text": "好"],
    ]
    XCTAssertEqual(MemoryTranscript.trimmed(messages).map { $0["role"] }, ["user", "assistant"])
}

func testResetMemoryPostsKeepEntries() async throws {
    let transport = FlakyHTTPTransport { _ in
        .success((200, Data("{\"ok\":true,\"entries\":0,\"journey\":1}".utf8)))
    }
    let count = try await client(transport).resetMemory(keepEntries: false)
    XCTAssertEqual(count, 0)
    XCTAssertEqual(transport.requests.last?.url?.path, "/dsh-pocket-ios/memory/reset")
    let sent = try JSONSerialization.jsonObject(with: transport.requests.last?.httpBody ?? Data()) as? [String: Any]
    XCTAssertEqual(sent?["keepEntries"] as? Bool, false)
}

func testSnapshotDecodesFileSizes() throws {
    let json = """
    {"entries":[],"enabled":true,"injected":true,"file":"/f","fileSize":123,"journeyFile":"/j","journeySize":456}
    """
    let snapshot = try MemoryDecoding.snapshot(from: Data(json.utf8))
    XCTAssertEqual(snapshot.fileSize, 123)
    XCTAssertEqual(snapshot.journeyFile, "/j")
    XCTAssertEqual(snapshot.journeySize, 456)
}

func testAutoTasksDecodeAndCreateCarriesLastTurn() async throws {
    let taskJSON = """
    {"id":"t1","sessionId":"s1","title":"项目会话","trigger":{"kind":"turns","every":10},
     "scope":"project","path":"/p","enabled":true,"runs":2,"saved":5,"lastTurn":8,
     "createdAt":1,"lastRunAt":2,"lastError":null}
    """
    let transport = FlakyHTTPTransport { attempt in
        if attempt == 1 {
            return .success((200, Data("{\"ok\":true,\"tasks\":[\(taskJSON)]}".utf8)))
        }
        return .success((200, Data("{\"ok\":true,\"task\":\(taskJSON)}".utf8)))
    }
    let tasks = try await client(transport).autoTasks()
    XCTAssertEqual(tasks.count, 1)
    XCTAssertEqual(tasks.first?.saved, 5)

    let created = try await client(transport).createAutoTask(
        sessionId: "s1", title: "项目会话", trigger: .turns(every: 10),
        scope: "project", path: "/p", lastTurn: 8
    )
    XCTAssertEqual(created.id, "t1")
    let sent = try JSONSerialization.jsonObject(with: transport.requests.last?.httpBody ?? Data()) as? [String: Any]
    XCTAssertEqual(sent?["lastTurn"] as? Int, 8)
    let trigger = sent?["trigger"] as? [String: Any]
    XCTAssertEqual(trigger?["every"] as? Int, 10)
    XCTAssertEqual(transport.requests.last?.url?.path, "/dsh-pocket-ios/memory/auto-tasks")
}

}
