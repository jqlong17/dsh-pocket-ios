import XCTest
@testable import DSHKit

final class RelayRetryPolicyTests: XCTestCase {
    func testDefaultKeepaliveIsRelaxedAndPongIsIgnored() {
        XCTAssertGreaterThanOrEqual(DSHRelayRetryPolicy.defaultKeepaliveInterval, .seconds(45))
        XCTAssertLessThanOrEqual(DSHRelayRetryPolicy.defaultKeepaliveInterval, .seconds(60))
        XCTAssertEqual(DSHRelayRetryPolicy.defaultKeepaliveInterval, .seconds(60))
        XCTAssertTrue(DSHRelayRetryPolicy.shouldIgnoreControlText("pong"))
        XCTAssertFalse(DSHRelayRetryPolicy.shouldIgnoreControlText("{\"t\":\"peer_state\"}"))
        XCTAssertFalse(DSHRelayRetryPolicy.shouldIgnoreControlText("ping"))
    }

    func testParseRetryAfterSupportsDelaySecondsHTTPDateAndClamping() {
        let now = Date(timeIntervalSince1970: 1_798_502_400) // 2026-12-29T00:00:00Z
        XCTAssertEqual(DSHRelayRetryPolicy.parseRetryAfter("5", now: now), 30)
        XCTAssertEqual(DSHRelayRetryPolicy.parseRetryAfter("120", now: now), 120)
        XCTAssertEqual(DSHRelayRetryPolicy.parseRetryAfter("1800", now: now), 900)
        XCTAssertEqual(DSHRelayRetryPolicy.parseRetryAfter("Tue, 29 Dec 2026 00:01:30 GMT", now: now), 90)
        XCTAssertNil(DSHRelayRetryPolicy.parseRetryAfter("Mon, 28 Dec 2026 23:59:00 GMT", now: now))
        XCTAssertNil(DSHRelayRetryPolicy.parseRetryAfter("invalid", now: now))
        XCTAssertNil(DSHRelayRetryPolicy.parseRetryAfter("  ", now: now))
        XCTAssertNil(DSHRelayRetryPolicy.parseRetryAfter(nil, now: now))
    }

    func testJitteredExponentialBackoffCurveAndRetryAfterOverride() {
        XCTAssertEqual(DSHRelayRetryPolicy.reconnectStepsSeconds, [5, 15, 45, 120, 300, 600])
        let neutral = [0, 1, 2, 3, 4, 5, 9].map {
            DSHRelayRetryPolicy.nextReconnectDelay(attempt: $0, randomUnit: 0.5)
        }
        XCTAssertEqual(neutral, [5, 15, 45, 120, 300, 600, 600])

        XCTAssertEqual(DSHRelayRetryPolicy.nextReconnectDelay(attempt: 0, randomUnit: 0.0), 4)
        XCTAssertEqual(DSHRelayRetryPolicy.nextReconnectDelay(attempt: 0, randomUnit: 1.0), 6)
        XCTAssertEqual(DSHRelayRetryPolicy.nextReconnectDelay(attempt: 5, randomUnit: 0.0), 480)
        XCTAssertEqual(DSHRelayRetryPolicy.nextReconnectDelay(attempt: 5, randomUnit: 1.0), 600)

        XCTAssertEqual(DSHRelayRetryPolicy.nextReconnectDelay(attempt: 0, retryAfter: 5, randomUnit: 0.5), 30)
        XCTAssertEqual(DSHRelayRetryPolicy.nextReconnectDelay(attempt: 0, retryAfter: 240, randomUnit: 0.5), 240)
        XCTAssertEqual(DSHRelayRetryPolicy.nextReconnectDelay(attempt: 0, retryAfter: 2400, randomUnit: 0.5), 900)
        XCTAssertEqual(DSHRelayRetryPolicy.nextReconnectDelay(attempt: 4, retryAfter: 45, randomUnit: 0.5), 300)

        XCTAssertEqual(DSHRelayRetryPolicy.nextReconnectDelay(attempt: 0, closeCode: 4429, randomUnit: 0.5), 30)
        XCTAssertEqual(DSHRelayRetryPolicy.nextReconnectDelay(attempt: 0, closeCode: 4001, randomUnit: 0.5), 60)
    }

    func testExtractRetryAfterFromHTTPAndHealthQuotaResponses() throws {
        let url = try XCTUnwrap(URL(string: "https://relay.pobbot.com/health"))
        XCTAssertEqual(DSHRelayRetryPolicy.healthCheckURL(forRelayURL: "wss://relay.pobbot.com"), url)
        XCTAssertEqual(DSHRelayRetryPolicy.healthCheckURL(forRelayURL: "ws://127.0.0.1:8787/"), URL(string: "http://127.0.0.1:8787/health"))

        let res503Header = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 503, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "180"]))
        XCTAssertEqual(DSHRelayRetryPolicy.extractRetryAfter(from: res503Header), 180)

        let res429NoHeader = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: [:]))
        XCTAssertEqual(DSHRelayRetryPolicy.extractRetryAfter(from: res429NoHeader), 30)

        let res500NoHeader = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: [:]))
        XCTAssertEqual(DSHRelayRetryPolicy.extractRetryAfter(from: res500NoHeader), 30)

        let res200 = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:]))
        let quotaJSON = Data(#"{"ok":true,"degraded":true,"error":"relay_quota_exceeded","retry_after":210}"#.utf8)
        XCTAssertEqual(DSHRelayRetryPolicy.parseHealthQuotaRetryAfter(data: quotaJSON, response: res200), 210)
        XCTAssertNil(DSHRelayRetryPolicy.parseHealthQuotaRetryAfter(data: Data(#"{"ok":true}"#.utf8), response: res200))

        XCTAssertTrue(DSHRelayRetryPolicy.errorIndicatesBackoffFloor("relay_quota_exceeded"))
        XCTAssertTrue(DSHRelayRetryPolicy.errorIndicatesBackoffFloor("HTTP 1101 error"))
        XCTAssertFalse(DSHRelayRetryPolicy.errorIndicatesBackoffFloor("network timeout"))
    }

    func testRelaySessionPauseStopsConnectionWithoutResettingState() async throws {
        let config = DSHRelayConfig(
            relayURL: "wss://relay.pobbot.com",
            roomId: "AbCdEfGhIjKlMnOpQrStUvWx",
            token: "0123456789abcdef0123456789abcdef",
            keyBase64: Data(repeating: 0x42, count: 32).base64EncodedString()
        )
        let session = try DSHRelaySession(config: config)
        await session.pause()
        let pausedState = await session.paused
        let connectedAfterPause = await session.state.connected
        let scheduledAfterPause = await session.hasScheduledReconnect
        XCTAssertTrue(pausedState)
        XCTAssertFalse(connectedAfterPause)
        XCTAssertFalse(scheduledAfterPause)

        // Calling start() while background-paused must NOT open a socket or hang waitUntilConnected()
        await session.start()
        do {
            try await session.waitUntilConnected(timeout: .seconds(1))
            XCTFail("Expected DSHRelayError.notConnected while paused")
        } catch let error as DSHRelayError {
            XCTAssertEqual(error, .notConnected)
        }
        await session.stop()
    }
}
