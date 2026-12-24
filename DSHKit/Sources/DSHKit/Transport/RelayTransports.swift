import Foundation

/// Live state snapshot of a `DSHRelaySession`.
public struct DSHRelaySessionState: Equatable, Sendable {
    public var connected: Bool
    public var hostOnline: Bool
    public var hostCount: Int
    public var lastError: String?

    public init(connected: Bool = false, hostOnline: Bool = false, hostCount: Int = 0, lastError: String? = nil) {
        self.connected = connected
        self.hostOnline = hostOnline
        self.hostCount = hostCount
        self.lastError = lastError
    }
}

final class RelayedWebSocketConnection: DSHWebSocketConnection, @unchecked Sendable {
    private let session: DSHRelaySession
    private let streamId: String
    private var iterator: AsyncThrowingStream<Data, Error>.Iterator
    private let lock = NSLock()
    private var cancelled = false

    init(session: DSHRelaySession, streamId: String, stream: AsyncThrowingStream<Data, Error>) {
        self.session = session
        self.streamId = streamId
        self.iterator = stream.makeAsyncIterator()
    }

    func send(text: String) async throws {
        try await session.sendWSText(streamId: streamId, text: text)
    }

    func receive() async throws -> Data {
        guard let next = try await iterator.next() else {
            throw DSHRelayError.notConnected
        }
        return next
    }

    func cancel() {
        lock.lock()
        let shouldClose = !cancelled
        cancelled = true
        lock.unlock()
        if shouldClose {
            Task { await session.closeWS(streamId: streamId) }
        }
    }
}

/// `DSHHTTPTransport` backed by a `DSHRelaySession`.
public struct DSHRelayHTTPTransport: DSHHTTPTransport {
    public let session: DSHRelaySession

    public init(session: DSHRelaySession) {
        self.session = session
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let method = request.httpMethod ?? "GET"
        var path = "/"
        if let url = request.url, let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            let p = comps.percentEncodedPath
            let basePath = comps.scheme?.lowercased() == DSHRelayConfig.canonicalScheme ? stripRoomPrefix(p) : p
            path = basePath.isEmpty ? "/" : basePath
            if let query = comps.percentEncodedQuery, !query.isEmpty {
                path += "?\(query)"
            }
        }
        let headers = request.allHTTPHeaderFields ?? [:]
        return try await session.sendHTTP(
            method: method,
            path: path,
            headers: headers,
            body: request.httpBody,
            timeout: max(20, request.timeoutInterval)
        )
    }

    private func stripRoomPrefix(_ path: String) -> String {
        // Canonical base is dsh-relay://host/<roomId>, so path starts with /<roomId>/api/...
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return "/" }
        return "/" + parts.dropFirst().joined(separator: "/")
    }
}

/// `DSHWebSocketTransport` backed by a `DSHRelaySession`.
public struct DSHRelayWebSocketTransport: DSHWebSocketTransport {
    public let session: DSHRelaySession

    public init(session: DSHRelaySession) {
        self.session = session
    }

    public func connect(url: URL) async throws -> DSHWebSocketConnection {
        var path = StreamFrames.remoteMuxPath
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            let p = comps.percentEncodedPath
            if !p.isEmpty { path = p }
            if let q = comps.percentEncodedQuery, !q.isEmpty { path += "?\(q)" }
        }
        return try await session.openWebSocket(path: path)
    }
}

public extension DSHRelaySession {
    /// Follows up to 3 relative/same-host 3xx redirects over the E2EE tunnel until `dsh-auth` cookie is received.
    func followAuthRedirectsIfNeeded(from initialResponse: HTTPURLResponse) async throws {
        var current = initialResponse
        for _ in 0..<3 {
            if hasAuthCookie() { return }
            guard (300..<400).contains(current.statusCode),
                  let location = current.value(forHTTPHeaderField: "Location"), !location.isEmpty else { return }
            let nextPath: String
            if let comps = URLComponents(string: location) {
                let p = comps.percentEncodedPath.isEmpty ? "/" : comps.percentEncodedPath
                nextPath = (comps.percentEncodedQuery?.isEmpty == false) ? "\(p)?\(comps.percentEncodedQuery!)" : p
            } else {
                nextPath = location.hasPrefix("/") ? location : "/\(location)"
            }
            let (_, next) = try await sendHTTP(method: "GET", path: nextPath, headers: [:], body: nil, timeout: 20)
            current = next
        }
    }
}

/// 底层网络错误要带 code：VPN / 代理下失败的分型（-1001 超时 / -1003 DNS /
/// -1004 连不上 / -1202 TLS）只靠 localizedDescription 分不出来。
func dshRelaySocketErrorDescription(_ error: Error) -> String {
    let ns = error as NSError
    return "\(ns.domain) \(ns.code): \(ns.localizedDescription)"
}

extension DSHRelayURL {
    /// 从内容 URL（`dsh-relay://<host>/<room>/api/file?...`）取 canonical address
    /// （`dsh-relay://<host>/<room>`）。
    ///
    /// 用途：图片/文件读取要按 URL 选对 transport——中继的自定义 scheme，URLSession 认不出。
    public static func canonicalAddress(fromContentURL url: URL) -> String? {
        guard url.scheme?.lowercased() == DSHRelayConfig.canonicalScheme,
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let room = url.path.split(separator: "/").first.map(String.init) ?? ""
        guard isValidRoomId(room) else { return nil }
        return "\(DSHRelayConfig.canonicalScheme)://\(host)/\(room)"
    }
}
