import CryptoKit
import Foundation
import XCTest
@testable import DSHKit

final class RelayTests: XCTestCase {
    private func sampleKeyBase64() -> String {
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func testRelayConfigAndWebSocketURL() {
        let key = sampleKeyBase64()
        let config = DSHRelayConfig(
            relayURL: "https://relay.pobbot.com/",
            roomId: "AbCdEfGhIjKlMnOpQrStUvWx",
            token: "0123456789abcdef0123456789abcdef",
            keyBase64: key,
            name: "MacBook"
        )
        XCTAssertTrue(config.isValid)
        XCTAssertEqual(config.relayURL, "wss://relay.pobbot.com")
        XCTAssertEqual(config.canonicalAddress, "dsh-relay://relay.pobbot.com/AbCdEfGhIjKlMnOpQrStUvWx")
        XCTAssertEqual(
            config.clientWebSocketURL?.absoluteString,
            "wss://relay.pobbot.com/r/dsh/AbCdEfGhIjKlMnOpQrStUvWx?role=client&token=0123456789abcdef0123456789abcdef"
        )
        XCTAssertEqual(DSHEndpointPolicy.kind(of: config.canonicalAddress), .publicNetwork)
        XCTAssertEqual(DSHConnectFailurePolicy.route(of: config.canonicalAddress), .relay)
    }

    func testPairingURIRoundTrip() {
        let key = sampleKeyBase64()
        let original = DSHRelayConfig(
            relayURL: "wss://self.example.com:8443",
            roomId: "Room_1234567890_abcdef",
            token: "Token_1234567890_abcdef_1234567890",
            keyBase64: key,
            name: "Studio"
        )
        guard let uri = DSHRelayPairingURI.build(config: original, pairToken: "pair_xyz") else {
            return XCTFail("Expected pairing URI")
        }
        XCTAssertTrue(DSHRelayURL.isRelayPairingURI(uri))
        guard let parsed = DSHRelayPairingURI.parse(uri) else {
            return XCTFail("Failed to parse pairing URI")
        }
        XCTAssertEqual(parsed.config, original)
        XCTAssertEqual(parsed.pairToken, "pair_xyz")
    }

    func testAESGCMRoundTripWrongKeyAndTamperedAAD() throws {
        let key = SymmetricKey(size: .bits256)
        let wrongKey = SymmetricKey(size: .bits256)
        let plaintext = Data("{\"t\":\"http_req\",\"id\":\"1\",\"text\":\"你好 DSH\"}".utf8)

        let frames = try DSHRelayCrypto.encodeFrames(plaintext: plaintext, key: key, msgId: 99)
        XCTAssertEqual(frames.count, 1)
        let frame = frames[0]

        // Plaintext must not appear in ciphertext frame
        XCTAssertNil(frame.range(of: Data("http_req".utf8)))

        let decoded = try DSHRelayCrypto.decodeFrame(frame, key: key)
        XCTAssertEqual(decoded.msgId, 99)
        XCTAssertEqual(decoded.chunkIdx, 0)
        XCTAssertEqual(decoded.chunkCount, 1)
        XCTAssertEqual(decoded.chunk, plaintext)

        // Wrong key must reject
        XCTAssertThrowsError(try DSHRelayCrypto.decodeFrame(frame, key: wrongKey))

        // Tampered header (AAD) must reject
        var badHeader = frame
        badHeader[1] ^= 0x01
        XCTAssertThrowsError(try DSHRelayCrypto.decodeFrame(badHeader, key: key))

        // Tampered tag/body must reject
        var badBody = frame
        badBody[badBody.count - 1] ^= 0x80
        XCTAssertThrowsError(try DSHRelayCrypto.decodeFrame(badBody, key: key))
    }

    func testChunkingAndOutOfOrderReassembly() throws {
        let key = SymmetricKey(size: .bits256)
        var bytes = [UInt8](repeating: 0, count: 512 * 1024)
        for i in bytes.indices { bytes[i] = UInt8(i & 0xFF) }
        let big = Data(bytes)

        let frames = try DSHRelayCrypto.encodeFrames(plaintext: big, key: key, msgId: 7)
        XCTAssertEqual(frames.count, 3) // 200K + 200K + 112K
        for frame in frames {
            XCTAssertLessThanOrEqual(frame.count, DSHRelayCrypto.maxFrameBytes)
        }

        let reassembler = DSHRelayFrameReassembler(key: key)
        XCTAssertNil(try reassembler.push(frames[2]))
        XCTAssertNil(try reassembler.push(frames[0]))
        let result = try reassembler.push(frames[1])
        XCTAssertEqual(result, big)
    }

    func testInvalidKeyRejected() {
        XCTAssertNil(DSHRelayCrypto.decodeKey("not-32-bytes"))
        let config = DSHRelayConfig(
            relayURL: DSHRelayConfig.defaultRelayURL,
            roomId: "short",
            token: "short",
            keyBase64: "abc"
        )
        XCTAssertFalse(config.isValid)
    }

    func testGzipDecompressRoundTripCorruptAndZipBombProtection() throws {
        // 1) Large JSON (~300 KB) round-trip
        let entries = (0..<160).map { i in
            "{\"sessionId\":\"sess-\(i)\",\"title\":\"Conversation session \(i) repeated text\",\"cwd\":\"/Users/ruska/projects/dsh\"}"
        }.joined(separator: ",")
        let original = Data("{\"sessions\":[\(entries)]}".utf8)
        let compressed = try DSHRelayGzip.compress(original)
        XCTAssertLessThan(compressed.count, original.count / 5)
        let restored = try DSHRelayGzip.decompress(compressed)
        XCTAssertEqual(restored, original)

        // 2) Corrupt & truncated gzip rejected with DSHError.invalidPayload
        XCTAssertThrowsError(try DSHRelayGzip.decompress(Data("not-gzip-bytes".utf8))) { err in
            XCTAssertEqual(err as? DSHError, .invalidPayload)
        }
        XCTAssertThrowsError(try DSHRelayGzip.decompress(compressed.prefix(compressed.count / 2))) { err in
            XCTAssertEqual(err as? DSHError, .invalidPayload)
        }
        XCTAssertThrowsError(try DSHRelayGzip.decompress(Data())) { err in
            XCTAssertEqual(err as? DSHError, .invalidPayload)
        }

        // 3) Zip-bomb protection: 1 MiB zeros compresses tiny (~1 KB) but must fail when cap is 64 KiB
        let bombPlain = Data(repeating: 0, count: 1024 * 1024)
        let bombCompressed = try DSHRelayGzip.compress(bombPlain)
        XCTAssertLessThan(bombCompressed.count, 4096)
        XCTAssertThrowsError(try DSHRelayGzip.decompress(bombCompressed, maxOutputBytes: 64 * 1024)) { err in
            XCTAssertEqual(err as? DSHError, .invalidPayload)
        }
    }

    func testLiveRelayPairingE2E() async throws {
        guard let uri = ProcessInfo.processInfo.environment["LIVE_RELAY_PAIR_URI"], !uri.isEmpty else {
            throw XCTSkip("Set LIVE_RELAY_PAIR_URI to run live Swift E2EE relay pairing E2E")
        }
        let pairing = try XCTUnwrap(DSHRelayPairingURI.parse(uri), "DSHRelayPairingURI.parse failed")
        let pairToken = try XCTUnwrap(pairing.pairToken, "Missing pair token in QR URI")
        let session = try DSHRelaySession(config: pairing.config)
        await session.start()
        defer { Task { await session.stop() } }
        try await session.waitUntilConnected(timeout: .seconds(15))

        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "token", value: pairToken)]
        let body = form.percentEncodedQuery?.data(using: .utf8)
        let (_, pairHTTP) = try await session.sendHTTP(
            method: "POST",
            path: "/dsh-pocket-ios/pair",
            headers: ["Content-Type": "application/x-www-form-urlencoded"],
            body: body,
            timeout: 20
        )
        try await session.followAuthRedirectsIfNeeded(from: pairHTTP)
        let hasCookie = await session.hasAuthCookie()
        XCTAssertTrue(hasCookie, "Expected dsh-auth cookie after E2EE pair + redirect")

        let baseURL = try XCTUnwrap(URL(string: pairing.config.canonicalAddress))
        let client = DSHClient(
            baseURL: baseURL,
            http: DSHRelayHTTPTransport(session: session),
            webSocket: DSHRelayWebSocketTransport(session: session)
        )
        let list = try await client.sessions()
        XCTAssertGreaterThanOrEqual(list.count, 0)
    }
}
