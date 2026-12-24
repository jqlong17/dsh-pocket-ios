// ConnectionModel+Identity
//
// 连接成功后核对「我连的是不是配对时那台实例」（Issue #1）。
//
// 为什么要单独核对：配对只说明「这个地址能登录」，并不保证它现在还是那个实例——
// 插件端口被占用后会换端口，二维码可能指向另一个 DSH。不核对就会静默连错。

import DSHKit
import Foundation

extension ConnectionModel {
    /// 核对当前连接的实例 id 与端口。不一致时给明确错误，**并断开这次连接**，
    /// 让用户回到连接页重新选（绝不静默留在错误的实例上）。
    @MainActor
    func verifyInstanceIdentity() async {
        guard !demo.isDemoMode, connection.isConnected else { return }
        let address = connection.serverAddress
        DiagFileLog.log("identity start address=\(address) demo=\(demo.isDemoMode)")
        guard let base = try? Self.serverURL(from: address) else {
            DiagFileLog.log("identity 跳过：地址无法解析 \(address)")
            return
        }
        if DSHRelayURL.isRelayAddress(address) {
            await verifyRelayInstanceIdentity(address: address)
            return
        }
        // 设备令牌可能只存在别的地址上（例如恢复连接时用的是 Tailscale 地址，
        // 而令牌是在扫码时按 LAN 地址存的）——以前这里直接 return，导致核对从未发生，
        // 局域网地址也就永远不会被纠正（2026-11-30 实测：diag 里连一行 identity 都没有）。
        let token = ConnectionVault.loadDeviceToken(for: address)
            ?? hostStore.hosts.first(where: { $0.id == hostStore.currentHostId })?.endpoints
                .compactMap { ConnectionVault.loadDeviceToken(for: $0.address) }.first
        guard let token else {
            DiagFileLog.log("identity 跳过：没有可用的设备令牌（地址 \(address)）")
            return
        }

        var request = URLRequest(url: base.appending(path: "dsh-pocket-ios/identity"))
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "x-dsh-pocket-device")
        request.timeoutInterval = 8

        // 网络失败视为「未知」：不阻断连接，只记诊断（宁可少一次保护，不能误伤）。
        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            DiagFileLog.log("identity 核对跳过（网络不可用）")
            return
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200,
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = payload["value"] as? [String: Any] else {
            DiagFileLog.log("identity 核对跳过（HTTP \(status)）")
            return
        }
        DiagFileLog.log("identity 返回 lan=\(value["lan"] != nil)")

        let actualId = InstanceIdentity.normalize(header: value["instanceId"] as? String)
        let actualPort = value["port"] as? Int
        let expectedId = hostStore.hosts.first { $0.id == hostStore.currentHostId }?.instanceId
            ?? hostStore.hosts.first { $0.endpoints.contains { $0.address == DSHURL.baseAddress(base) } }?.instanceId

        if let expectedId, let actualId, expectedId != actualId {
            let actualMachine = (value["machineName"] as? String) ?? ""
            let storedMachine = hostStore.hosts.first { $0.id == hostStore.currentHostId }?.machine ?? ""
            if !actualMachine.isEmpty, actualMachine == storedMachine {
                DiagFileLog.log("实例 id 已更新（端口变化）")
                if let index = hostStore.hosts.firstIndex(where: { $0.id == hostStore.currentHostId }) {
                    hostStore.hosts[index].instanceId = actualId
                    hostStore.persistHosts()
                }
            } else {
                DiagFileLog.log("实例不匹配，已断开")
                connection.isConnected = false
                connection.errorMessage = L10n.t("连到了另一个 DSH 实例（可能端口被占用）。已断开，请重新选择主机。")
                return
            }
        }

        // 局域网入口自纠正：DSH 重启后插件端口会变，旧的 LAN 地址（如 :3096）必然失效，
        // 用户点那个地址只会「切不过去」。这里用当前实例上报的 ip:port 把它更新掉。
        // 只在「同一实例」且「确实有 LAN 入口」时改，避免把别的机器写进来。
        if let lan = value["lan"] as? [String: Any],
           let ip = lan["ip"] as? String,
           let lanPort = lan["port"] as? Int,
           let index = hostStore.hosts.firstIndex(where: { $0.id == hostStore.currentHostId }) {
            let newAddress = "http://\(ip):\(lanPort)"
            if let ei = hostStore.hosts[index].endpoints.firstIndex(where: { $0.kind == .lan || $0.address.contains("://192.168.") || $0.address.contains("://10.") }) {
                let old = hostStore.hosts[index].endpoints[ei].address
                if old != newAddress {
                    let endpoint = hostStore.hosts[index].endpoints[ei]
                    hostStore.hosts[index].endpoints[ei] = SavedEndpoint(
                        address: newAddress,
                        kind: .lan,
                        lastUsedAt: endpoint.lastUsedAt,
                        label: endpoint.label,
                        machine: endpoint.machine,
                        instanceId: endpoint.instanceId
                    )
                    DiagFileLog.log("局域网地址已更新：\(old) → \(newAddress)")
                }
            }
        }

        // 回填实例 id 与端口：老数据（nil）在这里被补齐，不要求用户重扫。
        if let index = hostStore.hosts.firstIndex(where: { $0.id == hostStore.currentHostId }) {
            if hostStore.hosts[index].instanceId == nil, let actualId { hostStore.hosts[index].instanceId = actualId }
            if let actualPort { hostStore.hosts[index].port = actualPort }
            hostStore.hosts[index].degraded = (value["degraded"] as? Bool) ?? false
            hostStore.persistHosts()
        }
    }

    typealias ServiceIdentity = DSHServiceIdentity

    struct ServiceIdentityFetchResult {
        let probe: DSHServiceIdentityProbe
        let error: Error?
    }

    private static func headerMap(from http: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            let keyStr = String(describing: key)
            let valStr = String(describing: value)
            result[keyStr] = valStr
        }
        return result
    }

    /// 通过 E2EE 中继会话探测服务身份，严格保留传输层错误（绝不把断连/超时静默吞成空身份）。
    @MainActor
    func probeServiceIdentity(via relaySession: DSHRelaySession, timeout: TimeInterval = 8) async -> ServiceIdentityFetchResult {
        do {
            let (data, http) = try await relaySession.sendHTTP(
                method: "GET",
                path: "/dsh-pocket-ios/whoami",
                headers: [:],
                body: nil,
                timeout: timeout
            )
            let rawProbe = DSHServiceIdentityProbe.fromHTTPResponse(
                statusCode: http.statusCode,
                data: data,
                headers: Self.headerMap(from: http)
            )
            switch rawProbe {
            case .unreachable:
                return ServiceIdentityFetchResult(probe: rawProbe, error: ConnectionError.server(http.statusCode))
            case .reachable(let parsed, let statusCode):
                let configName = await relaySession.config.name
                let fallbackMachine = MachineNamePolicy.resolve(header: configName)
                let merged = ServiceIdentity(
                    instanceId: parsed.instanceId,
                    kind: parsed.kind,
                    machineName: parsed.machineName ?? fallbackMachine
                )
                return ServiceIdentityFetchResult(
                    probe: .reachable(identity: merged, statusCode: statusCode),
                    error: nil
                )
            }
        } catch {
            return ServiceIdentityFetchResult(
                probe: .unreachable(description: ConnectFailureMessage.diagnosticText(error)),
                error: error
            )
        }
    }

    /// 探测免认证服务身份（兼容 HTTP/Tailscale/LAN/Cloudflare 与 Relay），明确区分网络不可达与服务端响应。
    @MainActor
    func probeServiceIdentity(at url: URL) async -> ServiceIdentityFetchResult {
        if DSHRelayURL.isRelayAddress(url.absoluteString) {
            guard let relaySession = RelayConnectionManager.shared.session(for: url.absoluteString) else {
                return ServiceIdentityFetchResult(
                    probe: .unreachable(description: "relay session unavailable"),
                    error: DSHRelayError.notConnected
                )
            }
            return await probeServiceIdentity(via: relaySession)
        }
        var request = URLRequest(url: url.appending(path: "dsh-pocket-ios/whoami"))
        request.httpMethod = "GET"
        request.timeoutInterval = 5
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return ServiceIdentityFetchResult(
                    probe: .unreachable(description: "unexpected non-HTTP response"),
                    error: ConnectionError.unexpectedResponse
                )
            }
            let probe = DSHServiceIdentityProbe.fromHTTPResponse(
                statusCode: http.statusCode,
                data: data,
                headers: Self.headerMap(from: http)
            )
            if case .unreachable = probe {
                return ServiceIdentityFetchResult(probe: probe, error: ConnectionError.server(http.statusCode))
            }
            return ServiceIdentityFetchResult(probe: probe, error: nil)
        } catch {
            return ServiceIdentityFetchResult(
                probe: .unreachable(description: ConnectFailureMessage.diagnosticText(error)),
                error: error
            )
        }
    }

    /// 非阻断辅助读取（仅用于后台核对/已验证可达后的类型读取，不用于主连接 Pro 门禁判断）。
    @MainActor
    func fetchServiceIdentity(via relaySession: DSHRelaySession, timeout: TimeInterval = 8) async -> ServiceIdentity {
        let result = await probeServiceIdentity(via: relaySession, timeout: timeout)
        if let identity = result.probe.identity { return identity }
        let configName = await relaySession.config.name
        return ServiceIdentity(machineName: MachineNamePolicy.resolve(header: configName))
    }

    @MainActor
    func fetchServiceIdentity(at url: URL) async -> ServiceIdentity {
        await probeServiceIdentity(at: url).probe.identity ?? ServiceIdentity()
    }

    /// 把握手拿到的服务身份写入当前连接上下文与 Keychain 槽位映射。
    @MainActor
    func applyServiceIdentity(_ identity: ServiceIdentity, for address: String) {
        connection.currentServiceKind = identity.kind
        if let instanceId = identity.instanceId {
            hostStore.currentInstanceId = instanceId
            ConnectionVault.recordInstanceId(instanceId, for: address)
        }
        if let machineName = identity.machineName {
            hostStore.currentMachineName = machineName
        }
    }

    /// 统一执行「身份探测结果 → 网络不可达熔断 → Pro 门禁校验 → 写入身份上下文」：
    /// - 网络/传输层不可达或 5xx 网关断连：直接走真实网络报错并回滚，**绝不触发 Pro 付费墙**；
    /// - 服务端可达（200 或 4xx 老插件）：按 `HostRegistryPolicy.evaluateProGate` 校验 ACP / 多主机门禁；
    /// - 放行时返回 `true`，中止或弹付费墙时返回 `false`。
    @MainActor
    func handleServiceIdentityAndProGates(
        _ fetch: ServiceIdentityFetchResult,
        targetAddress: String,
        fallbackError: Error
    ) -> Bool {
        switch HostRegistryPolicy.evaluateProGate(
            probe: fetch.probe,
            hosts: hostStore.hostDescriptors(),
            primaryHostId: freePrimaryHostId,
            targetAddress: Self.normalizedAddress(targetAddress),
            isPro: ProEntitlementStore.shared.isPro,
            isDemoMode: demo.isDemoMode
        ) {
        case .abortNetworkError:
            let err = fetch.error ?? fallbackError
            hostStore.pendingPairToken = nil
            hostStore.pendingLoginToken = nil
            applyConnectError(err, context: .general)
            return false
        case .requireAcpBridge:
            rollbackFailedProAttempt()
            presentProPaywall(.acpBridge)
            return false
        case .requireMultiHost:
            rollbackFailedProAttempt()
            presentProPaywall(.multiHost)
            return false
        case .allow:
            if let identity = fetch.probe.identity {
                applyServiceIdentity(identity, for: targetAddress)
            }
            return true
        }
    }

    /// E2EE 中继连接的异步身份核对与存量回填：
    /// 旧版本保存的中继主机缺失 `instanceId`（甚至缺失 `machine`），下次打开/恢复连接时自动补齐并归并同机重复项。
    @MainActor
    private func verifyRelayInstanceIdentity(address: String) async {
        guard let relaySession = RelayConnectionManager.shared.session(for: address) else { return }
        let identity = await fetchServiceIdentity(via: relaySession, timeout: 8)
        let actualId = identity.instanceId
        let actualMachine = identity.machineName
        guard actualId != nil || actualMachine != nil else {
            DiagFileLog.log("relay identity 核对跳过（whoami 未返回身份）")
            return
        }
        if let actualId {
            ConnectionVault.recordInstanceId(actualId, for: address)
        }
        guard let index = hostStore.hosts.firstIndex(where: { $0.id == hostStore.currentHostId })
                ?? hostStore.hosts.firstIndex(where: { $0.endpoints.contains { $0.address == address } }) else {
            return
        }
        let expectedId = hostStore.hosts[index].instanceId
        if let expectedId, let actualId, expectedId != actualId {
            let storedMachine = hostStore.hosts[index].machine ?? ""
            if let actualMachine, !actualMachine.isEmpty,
               actualMachine.caseInsensitiveCompare(storedMachine) == .orderedSame {
                DiagFileLog.log("relay 实例 id 已更新（端口变化）")
                hostStore.hosts[index].instanceId = actualId
            } else {
                DiagFileLog.log("relay 实例不匹配，已断开")
                connection.isConnected = false
                connection.errorMessage = L10n.t("连到了另一个 DSH 实例（可能端口被占用）。已断开，请重新选择主机。")
                return
            }
        }
        var changed = false
        if hostStore.hosts[index].instanceId == nil, let actualId {
            hostStore.hosts[index].instanceId = actualId
            changed = true
        }
        if (hostStore.hosts[index].machine ?? "").isEmpty, let actualMachine, !actualMachine.isEmpty {
            hostStore.hosts[index].machine = actualMachine
            changed = true
        }
        if let kind = identity.kind, hostStore.hosts[index].kind == nil {
            hostStore.hosts[index].kind = kind
            changed = true
        }
        if changed {
            hostStore.mergeDuplicateMachines(recordDiagnostic: { [weak self] in self?.recordDiagnostic($0) })
            hostStore.syncCurrentHostId(for: address)
            hostStore.persistHosts()
            DiagFileLog.log("relay 存量主机身份已回填：instanceId=\(actualId ?? "nil") machine=\(actualMachine ?? "nil")")
        }
    }

    @MainActor
    func fetchServiceInstanceId(at url: URL) async -> String? {
        await fetchServiceIdentity(at: url).instanceId
    }

    /// 存量 1.2.x 老主机冷启动恢复连接后，非阻断异步回填 `instanceId` / `machine` / `kind` 并合并重复主机，
    /// 避免后续扫同机 Relay 二维码时因旧主机缺少身份而被误判成第 2 台主机。
    @MainActor
    func scheduleIdentityBackfillIfNeeded(at base: URL, address: String) {
        let host = hostStore.connectedHost(for: address)
        guard HostRegistryPolicy.needsIdentityBackfill(
            instanceId: host?.instanceId,
            machineName: host?.machine,
            serviceKind: host?.kind
        ) else { return }
        Task { @MainActor [weak self] in
            guard let self, self.connection.isConnected, self.connection.serverAddress == address else { return }
            let fetch = await self.probeServiceIdentity(at: base)
            guard self.connection.isConnected, self.connection.serverAddress == address else { return }
            guard let identity = fetch.probe.identity,
                  identity.instanceId != nil || identity.machineName != nil else { return }
            self.applyServiceIdentity(identity, for: address)
            guard let idx = self.hostStore.hosts.firstIndex(where: { $0.endpoints.contains { $0.address == address } }) else {
                return
            }
            var changed = false
            if self.hostStore.hosts[idx].instanceId == nil, let iid = identity.instanceId {
                self.hostStore.hosts[idx].instanceId = iid
                changed = true
            }
            if (self.hostStore.hosts[idx].machine ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let machine = identity.machineName {
                self.hostStore.hosts[idx].machine = machine
                changed = true
            }
            if self.hostStore.hosts[idx].kind == nil, let kind = identity.kind {
                self.hostStore.hosts[idx].kind = kind
                changed = true
            }
            if changed {
                self.hostStore.mergeDuplicateMachines(recordDiagnostic: { [weak self] in self?.recordDiagnostic($0) })
                self.hostStore.syncCurrentHostId(for: address)
                self.hostStore.persistHosts()
                self.recordDiagnostic("恢复连接后自动补齐老主机身份：id=\(identity.instanceId ?? "nil") machine=\(identity.machineName ?? "nil")")
            }
        }
    }

    /// 冷启动换票前确保 `address → instanceId` 的端口级映射已就绪（修复 1.2.7 ACP `:8444` 升级后首次换票未命中）。
    @MainActor
    func ensureDeviceTokenMapped(at base: URL, address: String) async -> Bool {
        if let iid = hostStore.connectedHost(for: address)?.instanceId, !iid.isEmpty {
            ConnectionVault.recordInstanceId(iid, for: address)
        }
        if ConnectionVault.loadDeviceToken(for: address) != nil {
            return true
        }
        let fetch = await probeServiceIdentity(at: base)
        guard connection.serverAddress == address else { return false }
        if let identity = fetch.probe.identity {
            applyServiceIdentity(identity, for: address)
        }
        return ConnectionVault.loadDeviceToken(for: address) != nil
    }

    /// E2EE 中继建连与配对/换票流程（由 `connect()` 分发，保持单文件职责清晰）。
    @MainActor
    func connectViaRelay() async {
        guard let relaySession = RelayConnectionManager.shared.session(for: connection.serverAddress) else {
            connection.errorMessage = L10n.t("未找到该中继连接的密钥配置，请重新扫码或手动填写。")
            return
        }
        do {
            try await relaySession.waitUntilConnected(timeout: .seconds(20))
            let relayFetch = await probeServiceIdentity(via: relaySession)
            guard handleServiceIdentityAndProGates(
                relayFetch,
                targetAddress: connection.serverAddress,
                fallbackError: DSHRelayError.timeout
            ) else { return }
            var authResponse: HTTPURLResponse?
            if let pairToken = hostStore.pendingPairToken {
                hostStore.pendingPairToken = nil
                var form = URLComponents()
                form.queryItems = [URLQueryItem(name: "token", value: pairToken)]
                let body = form.percentEncodedQuery?.data(using: .utf8)
                let (_, pairHTTP) = try await relaySession.sendHTTP(
                    method: "POST", path: "/dsh-pocket-ios/pair",
                    headers: ["Content-Type": "application/x-www-form-urlencoded"], body: body, timeout: 20
                )
                authResponse = pairHTTP
                try await relaySession.followAuthRedirectsIfNeeded(from: pairHTTP)
                guard await relaySession.hasAuthCookie() else { throw ConnectionError.invalidPin }
            } else if !connection.pin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                var form = URLComponents()
                form.queryItems = [URLQueryItem(name: "token", value: connection.pin)]
                let body = form.percentEncodedQuery?.data(using: .utf8)
                let (_, http) = try await relaySession.sendHTTP(
                    method: "POST", path: "/dsh-pocket-ios/login",
                    headers: ["Content-Type": "application/x-www-form-urlencoded"], body: body, timeout: 20
                )
                authResponse = http
                if http.statusCode == 401 { throw ConnectionError.invalidPin }
                try await relaySession.followAuthRedirectsIfNeeded(from: http)
                guard (200..<400).contains(http.statusCode), await relaySession.hasAuthCookie() else {
                    throw ConnectionError.invalidPin
                }
            } else if !(await relaySession.hasAuthCookie()) {
                _ = await tryRefreshAuth(for: connection.serverAddress, timeout: 8)
            }
            if let authResponse {
                hostStore.captureMachineName(from: authResponse, recordDiagnostic: { [weak self] in self?.recordDiagnostic($0) })
            }
            sessionStore.sessions = try await fetchSessions()
            connection.isConnected = true
            connection.errorMessage = nil
            connection.addressNeedsRescan = false
            hostStore.connectRollback = nil
            connection.pin = ""
            PinKeychain.clear()
            invalidateModelCatalog()
            persistConnectedState()
            recordDiagnostic("Pocket 中继 (E2EE) 连接成功：会话 \(sessionStore.sessions.count) 个")
        } catch {
            // 把底层 socket 错误（URLSession 的 domain/code）记下来并带到界面上：
            // 开着 VPN 失败时，只有「中继超时」这一个笼统文案，分不清是 DNS、TLS 还是路由。
            let socketError = await relaySession.state.lastError
            recordDiagnostic("中继连接失败：\(ConnectFailureMessage.diagnosticText(error))｜socket=\(socketError ?? "无")")
            applyConnectError(error, context: .pairing)
            if let socketError, !socketError.isEmpty {
                connection.errorMessage = (connection.errorMessage ?? "") + "\n（中继网络：\(socketError)）"
            }
        }
    }
}
