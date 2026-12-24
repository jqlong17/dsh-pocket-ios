import CryptoKit
import Foundation

/// Manages a single E2EE WebSocket connection to `wss://relay.pobbot.com/r/dsh/<room_id>?role=client&token=<token>`.
/// Multiplexes HTTP requests and WebSocket streams over AES-256-GCM binary frames.
public actor DSHRelaySession {
    public let config: DSHRelayConfig
    private let key: SymmetricKey
    private let urlSession: URLSession
    private let keepaliveInterval: Duration

    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var keepaliveTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var stopped = true
    private var reconnectAttempt = 0
    private var nextMsgId: UInt32 = 1
    private var reassembler: DSHRelayFrameReassembler

    private var pendingHTTP: [String: CheckedContinuation<(Data, HTTPURLResponse), Error>] = [:]
    private var wsWaiters: [String: CheckedContinuation<Void, Error>] = [:]
    private var wsStreams: [String: AsyncThrowingStream<Data, Error>.Continuation] = [:]
    private var cookieJar: [String: String] = [:] // cookie name -> value

    public private(set) var state = DSHRelaySessionState()
    private var stateHandler: (@Sendable (DSHRelaySessionState) -> Void)?

    public init(
        config: DSHRelayConfig,
        urlSession: URLSession = .shared,
        keepaliveInterval: Duration = .seconds(25)
    ) throws {
        guard config.isValid, let key = config.symmetricKey else {
            throw DSHRelayError.invalidConfig
        }
        self.config = config
        self.key = key
        self.urlSession = urlSession
        self.keepaliveInterval = keepaliveInterval
        self.reassembler = DSHRelayFrameReassembler(key: key)
    }

    public func setStateHandler(_ handler: (@Sendable (DSHRelaySessionState) -> Void)?) {
        self.stateHandler = handler
    }

    public func start() {
        guard stopped else { return }
        stopped = false
        connect()
    }

    public func stop() {
        stopped = true
        cancelTasks()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        failAllPending(DSHRelayError.notConnected)
        reassembler.clear()
        updateState(DSHRelaySessionState(connected: false, hostOnline: false, hostCount: 0, lastError: nil))
    }

    public func setCookie(name: String, value: String) {
        cookieJar[name] = value
    }

    public func cookieHeader() -> String? {
        guard !cookieJar.isEmpty else { return nil }
        return cookieJar.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }

    public func hasAuthCookie() -> Bool {
        cookieJar.keys.contains { $0.hasPrefix("dsh-auth") }
    }

    public func deviceToken() -> String? {
        cookieJar["dsh-pocket-device"] ?? cookieJar["dsh-acp-device"]
    }

    public func clearCookies() {
        cookieJar.removeAll()
    }

    /// Wait until the relay WebSocket is connected (or timeout).
    public func waitUntilConnected(timeout: Duration = .seconds(20)) async throws {
        if stopped { start() }
        if state.connected { return }
        let deadline = ContinuousClock.now + timeout
        while !state.connected && !stopped && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        if !state.connected {
            throw DSHRelayError.timeout
        }
    }

    private func allocateMsgId() -> UInt32 {
        let id = nextMsgId
        nextMsgId &+= 1
        if nextMsgId == 0 { nextMsgId = 1 }
        return id
    }

    private func updateState(_ next: DSHRelaySessionState) {
        state = next
        stateHandler?(next)
    }

    private func cancelTasks() {
        receiveTask?.cancel()
        receiveTask = nil
        keepaliveTask?.cancel()
        keepaliveTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
    }

    private func failAllPending(_ error: Error) {
        let httpMap = pendingHTTP
        pendingHTTP.removeAll()
        for (_, cont) in httpMap { cont.resume(throwing: error) }

        let openMap = wsWaiters
        wsWaiters.removeAll()
        for (_, cont) in openMap { cont.resume(throwing: error) }

        let streamMap = wsStreams
        wsStreams.removeAll()
        for (_, cont) in streamMap { cont.finish(throwing: error) }
    }

    private func connect() {
        guard !stopped, let wsURL = config.clientWebSocketURL else { return }
        cancelTasks()
        let task = urlSession.webSocketTask(with: wsURL)
        task.maximumMessageSize = DSHRelayCrypto.maxFrameBytes
        socket = task
        task.resume()
        reconnectAttempt = 0
        updateState(DSHRelaySessionState(connected: true, hostOnline: state.hostOnline, hostCount: state.hostCount, lastError: nil))

        keepaliveTask = Task { [weak self, keepaliveInterval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: keepaliveInterval)
                guard !Task.isCancelled, let self else { return }
                await self.sendPing()
            }
        }

        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let keepGoing = await self.receiveOnce(task: task)
                if !keepGoing { break }
            }
        }
    }

    private func sendPing() async {
        guard let socket else { return }
        try? await socket.send(.string("ping"))
    }

    private func receiveOnce(task: URLSessionWebSocketTask) async -> Bool {
        do {
            let message = try await task.receive()
            switch message {
            case .string(let text):
                handleControlText(text)
            case .data(let data):
                if let plaintext = try reassembler.push(data) {
                    handlePlaintextEnvelope(plaintext)
                }
            @unknown default:
                break
            }
            return true
        } catch {
            if socket === task {
                socket?.cancel(with: .goingAway, reason: nil)
                socket = nil
                keepaliveTask?.cancel()
                keepaliveTask = nil
                reassembler.clear()
                failAllPending(DSHRelayError.notConnected)
                updateState(DSHRelaySessionState(connected: false, hostOnline: false, hostCount: 0, lastError: dshRelaySocketErrorDescription(error)))
                scheduleReconnect()
            }
            return false
        }
    }

    private func scheduleReconnect() {
        guard !stopped else { return }
        let exp = min(reconnectAttempt, 5)
        reconnectAttempt += 1
        let seconds = min(30.0, pow(2.0, Double(exp)))
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            await self.connect()
        }
    }

    private func handleControlText(_ text: String) {
        if text == "pong" { return }
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["t"] as? String == "peer_state" else {
            return
        }
        let role = (json["role"] as? String) ?? ""
        if role == "host" {
            let online = (json["online"] as? Bool) ?? false
            let count = (json["count"] as? Int) ?? (online ? 1 : 0)
            updateState(DSHRelaySessionState(connected: state.connected, hostOnline: online, hostCount: count, lastError: nil))
        }
    }

    private func handlePlaintextEnvelope(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["t"] as? String,
              let id = json["id"] as? String else {
            return
        }
        switch type {
        case "http_res":
            guard let cont = pendingHTTP.removeValue(forKey: id) else { return }
            let status = (json["status"] as? Int) ?? 502
            var headers = (json["headers"] as? [String: String]) ?? [:]
            if let setCookies = json["set_cookies"] as? [String], !setCookies.isEmpty {
                absorbSetCookies(setCookies)
                headers["Set-Cookie"] = setCookies.joined(separator: ", ")
            }
            var bodyData = (json["body_b64"] as? String).flatMap { Data(base64Encoded: $0) } ?? Data()
            if (json["body_enc"] as? String)?.lowercased() == "gzip" {
                do { bodyData = try DSHRelayGzip.decompress(bodyData) } catch { cont.resume(throwing: DSHError.invalidPayload); return }
            }
            let syntheticURL = URL(string: "\(config.canonicalAddress)/")!
            if let http = HTTPURLResponse(url: syntheticURL, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) {
                cont.resume(returning: (bodyData, http))
            } else {
                cont.resume(throwing: DSHError.invalidPayload)
            }

        case "ws_opened":
            wsWaiters.removeValue(forKey: id)?.resume()

        case "ws_err":
            let message = (json["message"] as? String) ?? "relay websocket error"
            let err = DSHRelayError.upstreamError(message)
            wsWaiters.removeValue(forKey: id)?.resume(throwing: err)
            wsStreams.removeValue(forKey: id)?.finish(throwing: err)

        case "ws_msg":
            guard let cont = wsStreams[id] else { return }
            yieldWSItem(json, to: cont)

        case "ws_batch":
            guard let cont = wsStreams[id], let items = json["items"] as? [[String: Any]] else { return }
            for item in items { yieldWSItem(item, to: cont) }

        case "ws_close":
            wsWaiters.removeValue(forKey: id)?.resume(throwing: DSHRelayError.notConnected)
            wsStreams.removeValue(forKey: id)?.finish()

        default:
            break
        }
    }

    private func yieldWSItem(_ item: [String: Any], to cont: AsyncThrowingStream<Data, Error>.Continuation) {
        let kind = (item["kind"] as? String) ?? "text"
        let payloadStr = (item["data"] as? String) ?? ""
        if kind == "bin", let bin = Data(base64Encoded: payloadStr) { cont.yield(bin) } else { cont.yield(Data(payloadStr.utf8)) }
    }

    private func absorbSetCookies(_ values: [String]) {
        for raw in values {
            guard let firstPart = raw.split(separator: ";", maxSplits: 1).first,
                  let eqIdx = firstPart.firstIndex(of: "=") else { continue }
            let name = firstPart[..<eqIdx].trimmingCharacters(in: .whitespaces)
            let value = firstPart[firstPart.index(after: eqIdx)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty {
                cookieJar[name] = value
            }
        }
    }

    private func sendEncrypted(_ envelope: [String: Any]) async throws {
        guard let socket else { throw DSHRelayError.notConnected }
        let plaintext = try JSONSerialization.data(withJSONObject: envelope)
        let frames = try DSHRelayCrypto.encodeFrames(plaintext: plaintext, key: key, msgId: allocateMsgId())
        for frame in frames {
            try await socket.send(.data(frame))
        }
    }

    // MARK: - HTTP Tunnel

    public func sendHTTP(
        method: String,
        path: String,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 25
    ) async throws -> (Data, HTTPURLResponse) {
        try await waitUntilConnected()
        let id = UUID().uuidString
        var mergedHeaders = headers
        if let cookie = cookieHeader(), mergedHeaders["Cookie"] == nil && mergedHeaders["cookie"] == nil {
            mergedHeaders["Cookie"] = cookie
        }
        var envelope: [String: Any] = [
            "t": "http_req", "id": id, "method": method.uppercased(),
            "path": path.hasPrefix("/") ? path : "/\(path)", "headers": mergedHeaders, "accept_enc": ["gzip"],
        ]
        if let body, !body.isEmpty {
            envelope["body_b64"] = body.base64EncodedString()
        }

        return try await withCheckedThrowingContinuation { continuation in
            pendingHTTP[id] = continuation
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled, let self else { return }
                await self.timeoutHTTP(id: id)
            }
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.sendEncrypted(envelope)
                } catch {
                    timeoutTask.cancel()
                    await self.failHTTP(id: id, error: error)
                }
            }
        }
    }

    private func timeoutHTTP(id: String) {
        pendingHTTP.removeValue(forKey: id)?.resume(throwing: DSHRelayError.timeout)
    }

    private func failHTTP(id: String, error: Error) {
        pendingHTTP.removeValue(forKey: id)?.resume(throwing: error)
    }

    // MARK: - WebSocket Tunnel

    public func openWebSocket(path: String, headers: [String: String] = [:]) async throws -> DSHWebSocketConnection {
        try await waitUntilConnected()
        let id = UUID().uuidString
        var mergedHeaders = headers
        if let cookie = cookieHeader(), mergedHeaders["Cookie"] == nil && mergedHeaders["cookie"] == nil {
            mergedHeaders["Cookie"] = cookie
        }
        let stream = AsyncThrowingStream<Data, Error> { cont in
            self.wsStreams[id] = cont
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            wsWaiters[id] = cont
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.sendEncrypted([
                        "t": "ws_open",
                        "id": id,
                        "path": path.hasPrefix("/") ? path : "/\(path)",
                        "headers": mergedHeaders,
                        "batch": true,
                    ])
                } catch {
                    await self.failWSOpen(id: id, error: error)
                }
            }
        }
        return RelayedWebSocketConnection(session: self, streamId: id, stream: stream)
    }

    private func failWSOpen(id: String, error: Error) {
        wsWaiters.removeValue(forKey: id)?.resume(throwing: error)
        wsStreams.removeValue(forKey: id)?.finish(throwing: error)
    }

    func sendWSText(streamId: String, text: String) async throws {
        try await sendEncrypted(["t": "ws_msg", "id": streamId, "kind": "text", "data": text])
    }

    func closeWS(streamId: String) async {
        wsStreams.removeValue(forKey: streamId)?.finish()
        try? await sendEncrypted(["t": "ws_close", "id": streamId, "code": 1000, "reason": "client_close"])
    }
}
