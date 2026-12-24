// 连接恢复、路由切换、探针测速与 Markdown 图片地址解析（主机注册表已迁至 HostConnectionStore）

import Foundation
import DSHKit

extension ConnectionModel {
    static func endpointKind(of address: String) -> SavedEndpoint.Kind {
        HostConnectionStore.endpointKind(of: address)
    }

    @MainActor
    func refreshMachineName() async {
        guard let base = try? Self.serverURL(from: connection.serverAddress) else { return }
        var request = URLRequest(url: base.appending(path: "dsh-pocket-ios/tailscale.status"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpShouldHandleCookies = true
        request.timeoutInterval = 8
        let envelope: [String: Any] = [
            "type": "client-request",
            "rpcId": UUID().uuidString,
            "method": "tailscale.status",
            "payload": ["args": [:] as [String: Any]]
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: envelope) else { return }
        request.httpBody = body
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = object["result"] as? [String: Any],
              let value = result["value"] as? [String: Any],
              let name = value["machineName"] as? String,
              !name.isEmpty else { return }
        hostStore.currentMachineName = name
        hostStore.recordEndpoint(connection.serverAddress, connection: connection, recordDiagnostic: { [weak self] in self?.recordDiagnostic($0) })
    }

    @MainActor
    func refreshRunningState(for sessionId: String) async {
        guard activeConversation?.sessionId == sessionId,
              activeConversation?.liveTurnEventsSeen == false,
              let fresh = try? await fetchSessions(),
              let latest = fresh.first(where: { $0.sessionId == sessionId }) else { return }
        if !latest.running {
            isTurnRunning = false
            turnStartedAt = nil
            recordDiagnostic("运行状态校验：会话已结束")
        } else {
            recordDiagnostic("运行状态校验：仍在运行")
        }
    }

    func markdownSegments(_ markdown: String) -> [MarkdownSegment] {
        MarkdownSegments.split(markdown) { [weak self] destination in
            self?.markdownImageURL(for: destination)
        }.map { segment in
            switch segment {
            case .text(let text): return MarkdownSegment.text(text)
            case .image(let url, let caption): return MarkdownSegment.image(url, caption: caption)
            }
        }
    }

    func markdownImageURL(for destination: String) -> URL? {
        let base = try? Self.serverURL(from: connection.serverAddress)
        return MarkdownImageDestination.resolveURL(
            destination: destination,
            serverURL: base,
            cwd: sessionStore.selected?.cwd,
            isDemoMode: demo.isDemoMode,
            localFileExists: { FileManager.default.fileExists(atPath: $0) }
        )
    }

    static func dateFromSessionUpdatedAt(_ value: TimeInterval) -> Date {
        let seconds = value > 10_000_000_000 ? value / 1000 : value
        return Date(timeIntervalSince1970: seconds)
    }

    var connectedHost: DSHHost? {
        hostStore.connectedHost(for: connection.serverAddress)
    }

    func removeEndpointWithUndo(_ address: String) {
        hostStore.removeEndpointWithUndo(address, connection: connection)
    }

    func undoRemoveEndpoint() {
        hostStore.undoRemoveEndpoint()
    }

    func removeEndpoint(_ address: String) {
        hostStore.removeEndpoint(address, connection: connection)
    }

    func renameEndpoint(_ address: String, label: String?) {
        hostStore.renameEndpoint(address, label: label)
    }

    // MARK: - 连接恢复与路由探测

    @MainActor
    func restoreConnection() async {
        defer { connection.hasFinishedRestore = true }
        let epoch = connection.connectionEpoch
        if demo.isDemoMode { return }
#if DEBUG
        if DebugLaunch.showConnect { return }
        if DebugLaunch.demoMode { demo.start(in: self); return }
        if let server = DebugLaunch.server {
            connection.serverAddress = server
            if let pin = DebugLaunch.pin { connection.pin = pin }
            recordDiagnostic("Debug 自动连接：\(DSHURL.redactedAddress(server))")
            await connect()
            return
        }
#endif
        let saved = DSHURL.normalizedStoredAddress(UserDefaults.standard.string(forKey: Self.savedServerAddressKey))
            ?? DSHURL.normalizedStoredAddress(ConnectionVault.loadAddress())
        if DSHURL.normalizedStoredAddress(connection.serverAddress) == nil, let saved {
            connection.serverAddress = saved
        }
        guard let base = try? Self.serverURL(from: connection.serverAddress) else { return }
        connection.serverAddress = DSHURL.baseAddress(base)
        ConnectionVault.restoreAuthCookies(to: base, address: connection.serverAddress)
        do {
            let sessions = try await fetchSessions()
            guard isCurrentIntent(epoch) else { return }
            sessionStore.sessions = sessions
            connection.isConnected = true
            connection.errorMessage = nil
            scheduleIdentityBackfillIfNeeded(at: base, address: connection.serverAddress)
        } catch {
            guard isCurrentIntent(epoch) else { return }
            if await ensureDeviceTokenMapped(at: base, address: connection.serverAddress),
               isCurrentIntent(epoch),
               await tryRefreshAuth(for: connection.serverAddress, timeout: 4),
               isCurrentIntent(epoch) {
                do {
                    let sessions = try await fetchSessions()
                    guard isCurrentIntent(epoch) else { return }
                    sessionStore.sessions = sessions
                    connection.isConnected = true
                    connection.errorMessage = nil
                    recordDiagnostic("恢复连接：设备凭证换票成功，免扫码")
                    hostStore.recordEndpoint(connection.serverAddress, connection: connection, recordDiagnostic: { [weak self] in self?.recordDiagnostic($0) })
                    hostStore.syncCurrentHostId(for: connection.serverAddress)
                    scheduleIdentityBackfillIfNeeded(at: base, address: connection.serverAddress)
                    return
                } catch {
                    guard isCurrentIntent(epoch) else { return }
                }
            }
            guard isCurrentIntent(epoch) else { return }
            if await restoreFallbackRoute(epoch: epoch) {
                DiagFileLog.log("restore fallback ok")
                return
            }
            guard isCurrentIntent(epoch) else { return }
            connection.isConnected = false
            applyConnectError(error)
        }
    }

    @MainActor
    func switchConnection(to address: String, verified: Bool = false, epoch: UInt64? = nil) async -> Bool {
        guard let url = try? Self.serverURL(from: address) else {
            recordDiagnostic("切换失败：地址无法解析 \(DSHURL.redactedInvalidAddress(address))")
            return false
        }
        let target = DSHURL.baseAddress(url)
        if target == connection.serverAddress, connection.isConnected { return true }
        if let epoch, !isCurrentIntent(epoch) { return false }

        ConnectionVault.restoreAuthCookies(to: url, address: target)
        if !verified {
            let probeStarted = Date()
            if !(await probeSessions(at: url, timeout: 3)) {
                if let epoch, !isCurrentIntent(epoch) { return false }
                guard await tryRefreshAuth(for: target, timeout: 3),
                      (epoch == nil || isCurrentIntent(epoch!)),
                      await probeSessions(at: url, timeout: 3) else {
                    recordDiagnostic("切换目标不可用，保持当前连接：\(DSHURL.redactedAddress(target))")
                    return false
                }
            }
            DiagFileLog.log("switch probe(serial) \(Int(Date().timeIntervalSince(probeStarted) * 1000))ms")
        }
        if let epoch, !isCurrentIntent(epoch) { return false }

        recordDiagnostic("切换连接：\(DSHURL.redactedAddress(connection.serverAddress)) → \(DSHURL.redactedAddress(target))")
        disconnect()
        connection.serverAddress = target
        connection.errorMessage = nil
        await connect()
        if let epoch, !isCurrentIntent(epoch) { return false }
        if connection.isConnected { return true }
        if ConnectionVault.loadDeviceToken(for: target) != nil,
           await tryRefreshAuth(for: target, timeout: 3),
           (epoch == nil || isCurrentIntent(epoch!)) {
            ConnectionVault.restoreAuthCookies(to: url, address: target)
            recordDiagnostic("切换后首次连接失败，已用设备凭证换票重试：\(DSHURL.redactedAddress(target))")
            await connect()
        }
        if let epoch, !isCurrentIntent(epoch) { return false }
        return connection.isConnected
    }

    @MainActor
    func probeSessions(at url: URL, timeout: TimeInterval = 5) async -> Bool {
        if Task.isCancelled { return false }
        if DSHRelayURL.isRelayAddress(url.absoluteString) {
            guard let relaySession = RelayConnectionManager.shared.session(for: url.absoluteString) else {
                return false
            }
            do {
                let (_, http) = try await relaySession.sendHTTP(
                    method: "GET",
                    path: "/dsh-pocket-ios/whoami",
                    headers: [:],
                    body: nil,
                    timeout: timeout
                )
                return http.statusCode < 500
            } catch {
                return false
            }
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        if let (_, response) = try? await URLSession.shared.data(for: request),
           let http = response as? HTTPURLResponse, http.statusCode < 500 {
            return true
        }
        if Task.isCancelled { return false }
        do {
            _ = try await DSHClient(baseURL: url).sessions()
            return true
        } catch {
            if !Task.isCancelled {
                recordDiagnostic("探针失败 \(DSHURL.redactedAddress(url.absoluteString))：\(ConnectFailureMessage.diagnosticText(error))")
            }
            return false
        }
    }

    func firstReachableEndpoint(among endpoints: [SavedEndpoint], timeout: TimeInterval = 3) async -> SavedEndpoint? {
        guard !Task.isCancelled else { return nil }
        let lan = endpoints.filter { $0.kind == .lan }
        let others = endpoints.filter { $0.kind != .lan }
        if let best = await fastestReachable(among: lan, timeout: min(timeout, 1.2)) {
            return best
        }
        guard !Task.isCancelled else { return nil }
        return await fastestReachable(among: others, timeout: timeout)
    }

    private func fastestReachable(among endpoints: [SavedEndpoint], timeout: TimeInterval) async -> SavedEndpoint? {
        guard !endpoints.isEmpty, !Task.isCancelled else { return nil }
        var candidates: [RouteCandidate] = []
        await withTaskGroup(of: (SavedEndpoint, Bool, Int).self) { group in
            for endpoint in endpoints {
                group.addTask { @MainActor in
                    guard !Task.isCancelled,
                          let url = try? Self.serverURL(from: endpoint.address) else { return (endpoint, false, 0) }
                    let started = Date()
                    let ok = await self.probeSessionsFast(at: url, timeout: timeout)
                    let ms = Int(Date().timeIntervalSince(started) * 1000)
                    if !Task.isCancelled {
                        DiagFileLog.log("probe \(endpoint.kind.label) ok=\(ok) \(ms)ms")
                    }
                    return (endpoint, ok, ms)
                }
            }
            for await (endpoint, ok, ms) in group {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                candidates.append(RouteCandidate(
                    address: endpoint.address,
                    kind: DSHEndpointKind(rawValue: endpoint.kind.rawValue) ?? .custom,
                    reachable: ok,
                    rttMs: ok ? ms : nil
                ))
            }
        }
        guard !Task.isCancelled else { return nil }
        guard let address = RoutePolicy.choose(from: candidates, preference: .lanFirst) else { return nil }
        return endpoints.first { $0.address == address }
    }

    func probeSessionsFast(at url: URL, timeout: TimeInterval) async -> Bool {
        guard !Task.isCancelled else { return false }
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask { await self.probeSessions(at: url, timeout: timeout) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return Task.isCancelled ? false : first
        }
    }

    @MainActor
    func restoreFallbackRoute(epoch: UInt64? = nil) async -> Bool {
        if let epoch, !isCurrentIntent(epoch) { return false }
        let addresses = hostStore.currentHostEndpoints.map(\.address)
        guard addresses.count > 1 else { return false }
        await hostStore.probeRunner.probeRound(addresses: addresses)
        if let epoch, !isCurrentIntent(epoch) { return false }

        let candidates = hostStore.currentHostEndpoints.compactMap { endpoint -> RouteCandidate? in
            guard endpoint.address != connection.serverAddress else { return nil }
            let kind = DSHEndpointKind(rawValue: Self.endpointKind(of: endpoint.address).rawValue) ?? .custom
            switch hostStore.probeRunner.results[endpoint.address] {
            case .reachable(let value):
                return RouteCandidate(address: endpoint.address, kind: kind, reachable: true, rttMs: value)
            case .unreachable:
                return RouteCandidate(address: endpoint.address, kind: kind, reachable: false, rttMs: nil)
            case .none:
                return nil
            }
        }
        guard let target = RoutePolicy.choose(from: candidates, preference: .lanFirst) else { return false }
        if let epoch, !isCurrentIntent(epoch) { return false }

        recordDiagnostic("恢复失败，换路重试：\(DSHURL.redactedAddress(target))")
        connection.serverAddress = target
        connection.errorMessage = nil
        await connect()
        if let epoch, !isCurrentIntent(epoch) { return false }
        return connection.isConnected
    }

    @MainActor
    func disconnect() {
        if demo.isDemoMode { demo.exit(in: self); return }
        conversationToken = UUID()
        turnStarts.removeAll()
        turnEnds.removeAll()
        liveTask?.cancel()
        fallbackTask?.cancel()
        liveTask = nil
        for conversation in sessionStore.conversations.values {
            conversation.liveTask?.cancel()
            conversation.fallbackTask?.cancel()
            conversation.coordinatorTask?.cancel()
            if let coordinator = conversation.coordinator { Task { await coordinator.stop() } }
        }
        sessionStore.conversations.removeAll()
        activeConversation = nil
        outbox.pendingQuote = nil
        sessionStore.selected = nil
        sessionStore.sessions = []
        sessionStore.archivedSessionIds = []
        liveConnection = .idle
        connection.isConnected = false
        invalidateAgentPresets()
    }
}
