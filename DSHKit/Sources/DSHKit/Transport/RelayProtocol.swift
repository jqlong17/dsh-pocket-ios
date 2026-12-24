import CryptoKit
import Foundation

/// Persisted configuration for a PobBot E2EE WebSocket Relay room (`pob-relay` v1).
public struct DSHRelayConfig: Codable, Equatable, Sendable {
    public static let defaultRelayURL = "wss://relay.pobbot.com"
    public static let appNamespace = "dsh"
    public static let canonicalScheme = "dsh-relay"

    public var relayURL: String
    public var roomId: String
    public var token: String
    public var keyBase64: String
    public var name: String?

    public init(
        relayURL: String = Self.defaultRelayURL,
        roomId: String,
        token: String,
        keyBase64: String,
        name: String? = nil
    ) {
        self.relayURL = DSHRelayURL.normalizedBase(relayURL) ?? Self.defaultRelayURL
        self.roomId = roomId
        self.token = token
        self.keyBase64 = keyBase64
        self.name = name
    }

    /// Canonical, URL-safe, secret-free host address stored in `connection.serverAddress` and `HostStore`.
    /// Example: `dsh-relay://relay.pobbot.com/AbCdEf1234567890_xyz`
    public var canonicalAddress: String {
        let host = URL(string: relayURL)?.host?.lowercased() ?? "relay.pobbot.com"
        return "\(Self.canonicalScheme)://\(host)/\(roomId)"
    }

    /// Full WebSocket endpoint URL matching `pob-relay/src/worker.js`.
    public var clientWebSocketURL: URL? {
        DSHRelayURL.webSocketURL(relayURL: relayURL, roomId: roomId, token: token, role: "client")
    }

    /// Decoded 32-byte symmetric AES-256-GCM key, or `nil` if malformed.
    public var symmetricKey: SymmetricKey? {
        guard let data = DSHRelayCrypto.decodeKey(keyBase64) else { return nil }
        return SymmetricKey(data: data)
    }

    /// True if all fields satisfy the `pob-relay` validation rules.
    public var isValid: Bool {
        DSHRelayURL.isValidRelayURL(relayURL)
            && DSHRelayURL.isValidRoomId(roomId)
            && DSHRelayURL.isValidToken(token)
            && DSHRelayCrypto.decodeKey(keyBase64) != nil
    }
}

/// Validation & URL construction helpers for `pob-relay`.
public enum DSHRelayURL {
    public static func isValidRoomId(_ roomId: String) -> Bool {
        roomId.range(of: #"^[a-zA-Z0-9_-]{16,64}$"#, options: .regularExpression) != nil
    }

    public static func isValidToken(_ token: String) -> Bool {
        token.range(of: #"^[a-zA-Z0-9_-]{24,128}$"#, options: .regularExpression) != nil
    }

    public static func isRelayAddress(_ address: String?) -> Bool {
        guard let raw = address?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return false
        }
        return raw.hasPrefix("\(DSHRelayConfig.canonicalScheme)://")
    }

    public static func isRelayPairingURI(_ raw: String?) -> Bool {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              let components = URLComponents(string: raw) else { return false }
        return components.scheme?.lowercased() == "dsh-pocket"
            && components.host?.lowercased() == "relay"
    }

    public static func normalizedBase(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var components = URLComponents(string: trimmed) else { return nil }
        switch components.scheme?.lowercased() {
        case "https": components.scheme = "wss"
        case "http": components.scheme = "ws"
        case "wss", "ws": break
        default: return nil
        }
        guard let host = components.host, !host.isEmpty else { return nil }
        components.query = nil
        components.fragment = nil
        guard var result = components.string else { return nil }
        while result.hasSuffix("/") { result.removeLast() }
        return result
    }

    public static func isValidRelayURL(_ raw: String) -> Bool {
        normalizedBase(raw) != nil
    }

    public static func webSocketURL(
        relayURL: String = DSHRelayConfig.defaultRelayURL,
        roomId: String,
        token: String,
        role: String = "client"
    ) -> URL? {
        guard let base = normalizedBase(relayURL),
              isValidRoomId(roomId),
              isValidToken(token),
              role == "host" || role == "client",
              var components = URLComponents(string: "\(base)/r/\(DSHRelayConfig.appNamespace)/\(roomId)") else {
            return nil
        }
        components.queryItems = [
            URLQueryItem(name: "role", value: role),
            URLQueryItem(name: "token", value: token),
        ]
        return components.url
    }
}

/// Parsed result of a `dsh-pocket://relay?...` pairing URI.
public struct DSHRelayPairingPayload: Equatable, Sendable {
    public let config: DSHRelayConfig
    public let pairToken: String?

    public init(config: DSHRelayConfig, pairToken: String? = nil) {
        self.config = config
        self.pairToken = pairToken
    }
}

/// Parser/builder for `dsh-pocket://relay?...` pairing URIs.
public enum DSHRelayPairingURI {
    public static func parse(_ raw: String) -> DSHRelayPairingPayload? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "dsh-pocket",
              components.host?.lowercased() == "relay",
              let items = components.queryItems else {
            return nil
        }
        func item(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value
        }
        let relayURL = DSHRelayURL.normalizedBase(item("relay") ?? DSHRelayConfig.defaultRelayURL)
        let roomId = item("room") ?? ""
        let token = item("token") ?? ""
        let key = item("key") ?? ""
        guard let relayURL else { return nil }
        let config = DSHRelayConfig(
            relayURL: relayURL,
            roomId: roomId,
            token: token,
            keyBase64: key,
            name: item("name")
        )
        guard config.isValid else { return nil }
        let pair = item("pair")?.trimmingCharacters(in: .whitespacesAndNewlines)
        return DSHRelayPairingPayload(config: config, pairToken: (pair?.isEmpty == false) ? pair : nil)
    }

    public static func build(config: DSHRelayConfig, pairToken: String? = nil) -> String? {
        guard config.isValid else { return nil }
        var components = URLComponents()
        components.scheme = "dsh-pocket"
        components.host = "relay"
        var items = [
            URLQueryItem(name: "relay", value: config.relayURL),
            URLQueryItem(name: "room", value: config.roomId),
            URLQueryItem(name: "token", value: config.token),
            URLQueryItem(name: "key", value: config.keyBase64),
        ]
        if let pairToken, !pairToken.isEmpty {
            items.append(URLQueryItem(name: "pair", value: pairToken))
        }
        if let name = config.name, !name.isEmpty {
            items.append(URLQueryItem(name: "name", value: name))
        }
        components.queryItems = items
        return components.string
    }
}

/// Errors thrown by relay framing/crypto/session layers.
public enum DSHRelayError: Error, LocalizedError, Equatable, Sendable {
    case invalidKey
    case invalidConfig
    case frameTooShort
    case unsupportedVersion(UInt8)
    case invalidChunkHeader
    case chunkCountMismatch
    case decryptionFailed
    case messageTooLarge
    case notConnected
    case timeout
    case upstreamError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidKey: return "Invalid E2EE relay key (expected 32 bytes base64url)"
        case .invalidConfig: return "Invalid relay configuration"
        case .frameTooShort: return "Encrypted relay frame is too short"
        case .unsupportedVersion(let v): return "Unsupported relay protocol version \(v)"
        case .invalidChunkHeader: return "Invalid relay chunk header"
        case .chunkCountMismatch: return "Relay chunk count mismatch"
        case .decryptionFailed: return "Failed to decrypt relay frame (wrong key or tampered data)"
        case .messageTooLarge: return "Relay message exceeds maximum chunkable size"
        case .notConnected: return "Relay connection is not active"
        case .timeout: return "Relay request timed out"
        case .upstreamError(let msg): return msg
        }
    }
}

/// Wire-compatible AES-256-GCM frame encoder/decoder matching `plugin/lib/relay.js`.
///
/// Frame layout:
///   `[version:1B=0x01][flags:1B=0x00][msgId:4B BE][chunkIdx:2B BE][chunkCount:2B BE][iv:12B][ciphertext+tag]`
///   AAD = 10-byte header (`bytes 0..9`).
public enum DSHRelayCrypto {
    public static let protocolVersion: UInt8 = 0x01
    public static let headerBytes = 10
    public static let ivBytes = 12
    public static let tagBytes = 16
    public static let keyBytes = 32
    public static let maxFrameBytes = 256 * 1024
    public static let maxPlaintextChunkBytes = 200 * 1024

    public static func decodeKey(_ raw: String) -> Data? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var b64 = trimmed
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = b64.count % 4
        if remainder > 0 {
            b64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: b64), data.count == keyBytes else { return nil }
        return data
    }

    public static func encodeFrames(
        plaintext: Data,
        key: SymmetricKey,
        msgId: UInt32,
        chunkSize: Int = maxPlaintextChunkBytes
    ) throws -> [Data] {
        let safeChunkSize = max(1, min(chunkSize, maxPlaintextChunkBytes))
        let chunkCount = max(1, (plaintext.count + safeChunkSize - 1) / safeChunkSize)
        guard chunkCount <= Int(UInt16.max) else { throw DSHRelayError.messageTooLarge }

        var frames: [Data] = []
        frames.reserveCapacity(chunkCount)

        for i in 0..<chunkCount {
            let start = i * safeChunkSize
            let end = min(start + safeChunkSize, plaintext.count)
            let slice = plaintext.subdata(in: start..<end)

            var header = Data(count: headerBytes)
            header[0] = protocolVersion
            header[1] = 0x00
            header[2] = UInt8((msgId >> 24) & 0xFF)
            header[3] = UInt8((msgId >> 16) & 0xFF)
            header[4] = UInt8((msgId >> 8) & 0xFF)
            header[5] = UInt8(msgId & 0xFF)
            let idx = UInt16(i)
            let total = UInt16(chunkCount)
            header[6] = UInt8((idx >> 8) & 0xFF)
            header[7] = UInt8(idx & 0xFF)
            header[8] = UInt8((total >> 8) & 0xFF)
            header[9] = UInt8(total & 0xFF)

            let nonce = AES.GCM.Nonce()
            let sealed = try AES.GCM.seal(slice, using: key, nonce: nonce, authenticating: header)
            var frame = Data(capacity: headerBytes + ivBytes + sealed.ciphertext.count + tagBytes)
            frame.append(header)
            frame.append(contentsOf: nonce)
            frame.append(sealed.ciphertext)
            frame.append(sealed.tag)
            frames.append(frame)
        }
        return frames
    }

    public struct DecodedFrame: Sendable {
        public let msgId: UInt32
        public let chunkIdx: Int
        public let chunkCount: Int
        public let chunk: Data
    }

    public static func decodeFrame(_ frameData: Data, key: SymmetricKey) throws -> DecodedFrame {
        let minLen = headerBytes + ivBytes + tagBytes
        guard frameData.count >= minLen else { throw DSHRelayError.frameTooShort }

        let bytes = [UInt8](frameData)
        let version = bytes[0]
        guard version == protocolVersion else { throw DSHRelayError.unsupportedVersion(version) }

        let msgId = (UInt32(bytes[2]) << 24)
            | (UInt32(bytes[3]) << 16)
            | (UInt32(bytes[4]) << 8)
            | UInt32(bytes[5])
        let chunkIdx = (Int(bytes[6]) << 8) | Int(bytes[7])
        let chunkCount = (Int(bytes[8]) << 8) | Int(bytes[9])
        guard chunkCount > 0 && chunkIdx < chunkCount else { throw DSHRelayError.invalidChunkHeader }

        let header = Data(bytes[0..<headerBytes])
        let iv = Data(bytes[headerBytes..<(headerBytes + ivBytes)])
        let tagStart = bytes.count - tagBytes
        let ciphertext = Data(bytes[(headerBytes + ivBytes)..<tagStart])
        let tag = Data(bytes[tagStart..<bytes.count])

        do {
            let nonce = try AES.GCM.Nonce(data: iv)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            let plaintext = try AES.GCM.open(box, using: key, authenticating: header)
            return DecodedFrame(msgId: msgId, chunkIdx: chunkIdx, chunkCount: chunkCount, chunk: plaintext)
        } catch {
            throw DSHRelayError.decryptionFailed
        }
    }
}

/// Reassembles out-of-order multi-chunk encrypted messages with TTL eviction.
public final class DSHRelayFrameReassembler: @unchecked Sendable {
    private struct Entry {
        let chunkCount: Int
        var chunks: [Data?]
        var received: Int
        var updatedAt: Date
    }

    private let key: SymmetricKey
    private let ttl: TimeInterval
    private let maxPending: Int
    private var pending: [UInt32: Entry] = [:]

    public init(key: SymmetricKey, ttl: TimeInterval = 30, maxPending: Int = 64) {
        self.key = key
        self.ttl = ttl
        self.maxPending = maxPending
    }

    public func push(_ frameData: Data, now: Date = Date()) throws -> Data? {
        prune(now: now)
        let decoded = try DSHRelayCrypto.decodeFrame(frameData, key: key)
        if decoded.chunkCount == 1 { return decoded.chunk }

        var entry = pending[decoded.msgId]
        if entry == nil {
            if pending.count >= maxPending, let oldest = pending.min(by: { $0.value.updatedAt < $1.value.updatedAt })?.key {
                pending.removeValue(forKey: oldest)
            }
            entry = Entry(
                chunkCount: decoded.chunkCount,
                chunks: Array(repeating: nil, count: decoded.chunkCount),
                received: 0,
                updatedAt: now
            )
        }
        guard var current = entry else { return nil }
        guard current.chunkCount == decoded.chunkCount else {
            pending.removeValue(forKey: decoded.msgId)
            throw DSHRelayError.chunkCountMismatch
        }
        if current.chunks[decoded.chunkIdx] == nil {
            current.chunks[decoded.chunkIdx] = decoded.chunk
            current.received += 1
        }
        current.updatedAt = now
        if current.received == current.chunkCount {
            pending.removeValue(forKey: decoded.msgId)
            var out = Data()
            for part in current.chunks {
                if let part { out.append(part) }
            }
            return out
        }
        pending[decoded.msgId] = current
        return nil
    }

    public func prune(now: Date = Date()) {
        pending = pending.filter { now.timeIntervalSince($0.value.updatedAt) <= ttl }
    }

    public func clear() {
        pending.removeAll()
    }
}
