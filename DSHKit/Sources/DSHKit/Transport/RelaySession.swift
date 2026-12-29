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
    private var socketDelegate: DSHRelaySocketDelegate?
    private var receiveTask: Task<Void, Never>?
    private var keepaliveTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var healthProbeTask: Task<Void, Never>?
    private var stopped = true
    private var isPaused = false
    private var handshakeOpened = false
    private var connectSeq: UInt64 = 0
    private var lastCloseCode: Int?
    private var cooldownUntil: ContinuousClock.Instant?
    public private(set) var reconnectAttempt = 0
    private var nextMsgId: UInt32 = 1
    private var reassembler: DSHRelayFrameReassembler

    private var pendingHTTP: [String: CheckedContinuation<(Data, HTTPURLResponse), Error>] = [:]
    private var wsWaiters: [String: CheckedContinuation<Void, Error>] = [:]
    private var wsStreams: [String: AsyncThrowingStream<Data, Error>.Continuation] = [:]
    private var cookieJar = DSHRelayCookieJar()

    public private(set) var state = DSHRelaySessionState()
    private var stateHandler: (@Sendable (DSHRelaySessionState) -> Void)?

    public init(
        config: DSHRelayConfig,
        urlSession: URLSession = .shared,
        keepaliveInterval: Duration = DSHRelayRetryPolicy.defaultKeepaliveInterval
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
        guard !isPaused else { return }
        connectOrWaitCooldown()
    }

    public func stop() {
        stopped = true
        isPaused = false
        cooldownUntil = nil
        teardownSocket()
    }

    /// Pauses keepalives and reconnects while the app is backgrounded, preserving backoff cooldowns.
    public func pause() {
        guard !isPaused else { return }
        isPaused = true
        teardownSocket()
    }

    private func teardownSocket() {
        handshakeOpened = false
        connectSeq &+= 1
        cancelTasks()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil; socketDelegate = nil
        failAllPending(DSHRelayError.notConnected)
        reassembler.clear()
        updateState(DSHRelaySessionState(connected: false, hostOnline: false, hostCount: 0, lastError: nil))
    }

    /// Resumes after returning to foreground without bypassing any active `Retry-After` cooldown.
    public func resume() {
        guard isPaused else { return }
        isPaused = false
        guard !stopped, socket == nil, reconnectTask == nil else { return }
        connectOrWaitCooldown()
    }

    public var paused: Bool { isPaused }
    public var hasScheduledReconnect: Bool { reconnectTask != nil }

    public func setCookie(name: String, value: String) { cookieJar.set(name: name, value: value) }
    public func cookieHeader() -> String? { cookieJar.header() }
    public func hasAuthCookie() -> Bool { cookieJar.hasAuthCookie() }
    public func deviceToken() -> String? { cookieJar.deviceToken() }
    public func clearAuthCookies() { cookieJar.clearAuthCookies() }
    public func clearCookies() { cookieJar.clearAll() }

    /// Wait until the relay WebSocket is connected (or timeout).
    public func waitUntilConnected(timeout: Duration = .seconds(20)) async throws {
        if stopped { start() }
        if isPaused { throw DSHRelayError.notConnected }
        if state.connected { return }
        let deadline = ContinuousClock.now + timeout
        while !state.connected && !stopped && !isPaused && ContinuousClock.now < deadline {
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
        receiveTask?.cancel(); receiveTask = nil
        keepaliveTask?.cancel(); keepaliveTask = nil
        reconnectTask?.cancel(); reconnectTask = nil
        healthProbeTask?.cancel(); healthProbeTask = nil
    }

    private func failAllPending(_ error: Error) {
        let httpMap = pendingHTTP; pendingHTTP.removeAll()
        for (_, cont) in httpMap { cont.resume(throwing: error) }
        let openMap = wsWaiters; wsWaiters.removeAll()
        for (_, cont) in openMap { cont.resume(throwing: error) }
        let streamMap = wsStreams; wsStreams.removeAll()
        for (_, cont) in streamMap { cont.finish(throwing: error) }
    }

    private func connectOrWaitCooldown() {
        guard !stopped, !isPaused else { return }
        if let until = cooldownUntil, until > .now {
            armReconnectTask(until: until)
            return
        }
        cooldownUntil = nil
        connect()
    }

    private func connect() {
        guard !stopped, !isPaused, let wsURL = config.clientWebSocketURL else { return }
        cancelTasks()
        connectSeq &+= 1
        let seq = connectSeq
        handshakeOpened = false
        lastCloseCode = nil
        let task = urlSession.webSocketTask(with: wsURL)
        task.maximumMessageSize = DSHRelayCrypto.maxFrameBytes
        let delegate = DSHRelaySocketDelegate(
            onOpen: { [weak self] t in Task { await self?.markHandshakeOpen(task: t, seq: seq) } },
            onClose: { [weak self] _, c in Task { await self?.recordCloseCode(c, seq: seq) } }
        )
        task.delegate = delegate; socketDelegate = delegate; socket = task
        task.resume()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, await self.receiveOnce(task: task, seq: seq) else { return }
            }
        }
    }

    private func recordCloseCode(_ code: Int, seq: UInt64) { if seq == connectSeq { lastCloseCode = code } }

    private func markHandshakeOpen(task: URLSessionWebSocketTask, seq: UInt64) {
        guard !stopped, !isPaused, seq == connectSeq, socket === task, !handshakeOpened else { return }
        handshakeOpened = true
        reconnectAttempt = 0
        cooldownUntil = nil
        reconnectTask?.cancel(); reconnectTask = nil
        healthProbeTask?.cancel(); healthProbeTask = nil
        updateState(DSHRelaySessionState(connected: true, hostOnline: state.hostOnline, hostCount: state.hostCount, lastError: nil))
        keepaliveTask?.cancel()
        keepaliveTask = Task { [weak self, keepaliveInterval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: keepaliveInterval)
                guard !Task.isCancelled, let self else { return }
                await self.sendPing()
            }
        }
    }

    private func sendPing() async {
        guard !isPaused, handshakeOpened, let socket else { return }
        try? await socket.send(.string("ping"))
    }

    private func receiveOnce(task: URLSessionWebSocketTask, seq: UInt64) async -> Bool {
        do {
            let message = try await task.receive()
            guard !stopped, !isPaused, seq == connectSeq, socket === task else { return false }
            if !handshakeOpened { markHandshakeOpen(task: task, seq: seq) }
            switch message {
            case .string(let text): handleControlText(text)
            case .data(let data):
                if let plaintext = try reassembler.push(data) { handlePlaintextEnvelope(plaintext) }
            @unknown default: break
            }
            return true
        } catch {
            guard seq == connectSeq, socket === task else { return false }
            let httpResponse = task.response as? HTTPURLResponse
            let desc = dshRelaySocketErrorDescription(error)
            let wasOpened = handshakeOpened
            let closeCode = lastCloseCode ?? (task.closeCode != .invalid ? task.closeCode.rawValue : nil)
            socket?.cancel(with: .goingAway, reason: nil)
            socket = nil; socketDelegate = nil
            keepaliveTask?.cancel(); keepaliveTask = nil
            handshakeOpened = false
            reassembler.clear()
            failAllPending(DSHRelayError.notConnected)
            updateState(DSHRelaySessionState(connected: false, hostOnline: false, hostCount: 0, lastError: desc))
            var retryAfter = DSHRelayRetryPolicy.extractRetryAfter(from: httpResponse)
            if retryAfter == nil && DSHRelayRetryPolicy.errorIndicatesBackoffFloor(desc) {
                retryAfter = DSHRelayRetryPolicy.minRetryAfterSeconds
            }
            scheduleReconnect(retryAfter: retryAfter, closeCode: closeCode, probeHealth: !wasOpened)
            return false
        }
    }

    private func armReconnectTask(until deadline: ContinuousClock.Instant) {
        if let existing = cooldownUntil, existing >= deadline, reconnectTask != nil { return }
        cooldownUntil = deadline
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            let remaining = deadline - ContinuousClock.now
            if remaining > .zero { try? await Task.sleep(for: remaining) }
            guard !Task.isCancelled, let self else { return }
            await self.onReconnectTimerFired()
        }
    }

    private func onReconnectTimerFired() {
        reconnectTask = nil
        cooldownUntil = nil
        connect()
    }

    private func scheduleReconnect(retryAfter: TimeInterval?, closeCode: Int?, probeHealth: Bool) {
        guard !stopped, !isPaused else { return }
        let attempt = reconnectAttempt
        let startedAt = ContinuousClock.now
        let delay = DSHRelayRetryPolicy.nextReconnectDelay(attempt: attempt, retryAfter: retryAfter, closeCode: closeCode)
        reconnectAttempt += 1
        armReconnectTask(until: startedAt + .milliseconds(Int(delay * 1000)))
        if probeHealth && retryAfter == nil, let healthURL = DSHRelayRetryPolicy.healthCheckURL(forRelayURL: config.relayURL) {
            let probeSeq = connectSeq
            healthProbeTask?.cancel()
            healthProbeTask = Task { [weak self, urlSession] in
                guard let self else { return }
                var req = URLRequest(url: healthURL)
                req.timeoutInterval = 4
                req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
                guard let (data, resp) = try? await urlSession.data(for: req),
                      let quota = DSHRelayRetryPolicy.parseHealthQuotaRetryAfter(data: data, response: resp as? HTTPURLResponse) else { return }
                await self.extendReconnectIfNeeded(probeSeq: probeSeq, attempt: attempt, startedAt: startedAt, retryAfter: quota, closeCode: closeCode)
            }
        }
    }

    private func extendReconnectIfNeeded(probeSeq: UInt64, attempt: Int, startedAt: ContinuousClock.Instant, retryAfter: TimeInterval, closeCode: Int?) {
        guard !stopped, !isPaused, probeSeq == connectSeq, !handshakeOpened else { return }
        let extended = DSHRelayRetryPolicy.nextReconnectDelay(attempt: attempt, retryAfter: retryAfter, closeCode: closeCode)
        armReconnectTask(until: startedAt + .milliseconds(Int(extended * 1000)))
    }

    private func handleControlText(_ text: String) {
        if DSHRelayRetryPolicy.shouldIgnoreControlText(text) { return }
        guard let peer = DSHRelayEnvelopeSupport.parseHostPeerState(from: text) else { return }
        updateState(DSHRelaySessionState(connected: state.connected, hostOnline: peer.online, hostCount: peer.count, lastError: nil))
    }

    private func handlePlaintextEnvelope(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["t"] as? String,
              let id = json["id"] as? String else { return }
        switch type {
        case "http_res":
            guard let cont = pendingHTTP.removeValue(forKey: id) else { return }
            cont.resume(with: DSHRelayEnvelopeSupport.decodeHTTPResponse(json: json, canonicalAddress: config.canonicalAddress, cookies: &cookieJar))
        case "ws_opened":
            wsWaiters.removeValue(forKey: id)?.resume()
        case "ws_err":
            let err = DSHRelayError.upstreamError((json["message"] as? String) ?? "relay websocket error")
            wsWaiters.removeValue(forKey: id)?.resume(throwing: err)
            wsStreams.removeValue(forKey: id)?.finish(throwing: err)
        case "ws_msg":
            guard let cont = wsStreams[id] else { return }
            cont.yield(DSHRelayEnvelopeSupport.decodeWSItem(json))
        case "ws_batch":
            guard let cont = wsStreams[id], let items = json["items"] as? [[String: Any]] else { return }
            for item in items { cont.yield(DSHRelayEnvelopeSupport.decodeWSItem(item)) }
        case "ws_close":
            wsWaiters.removeValue(forKey: id)?.resume(throwing: DSHRelayError.notConnected)
            wsStreams.removeValue(forKey: id)?.finish()
        default: break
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
        let envelope = DSHRelayEnvelopeSupport.makeHTTPEnvelope(
            id: id, method: method, path: path, headers: headers, cookie: cookieHeader(), body: body
        )
        return try await withCheckedThrowingContinuation { continuation in
            pendingHTTP[id] = continuation
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled, let self else { return }
                await self.timeoutHTTP(id: id)
            }
            Task { [weak self] in
                guard let self else { return }
                do { try await self.sendEncrypted(envelope) } catch {
                    timeoutTask.cancel()
                    await self.failHTTP(id: id, error: error)
                }
            }
        }
    }

    private func timeoutHTTP(id: String) { pendingHTTP.removeValue(forKey: id)?.resume(throwing: DSHRelayError.timeout) }
    private func failHTTP(id: String, error: Error) { pendingHTTP.removeValue(forKey: id)?.resume(throwing: error) }

    // MARK: - WebSocket Tunnel

    public func openWebSocket(path: String, headers: [String: String] = [:]) async throws -> DSHWebSocketConnection {
        try await waitUntilConnected()
        let id = UUID().uuidString
        let envelope = DSHRelayEnvelopeSupport.makeWSOpenEnvelope(id: id, path: path, headers: headers, cookie: cookieHeader())
        let stream = AsyncThrowingStream<Data, Error> { self.wsStreams[id] = $0 }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            wsWaiters[id] = cont
            Task { [weak self] in
                guard let self else { return }
                do { try await self.sendEncrypted(envelope) } catch { await self.failWSOpen(id: id, error: error) }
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
