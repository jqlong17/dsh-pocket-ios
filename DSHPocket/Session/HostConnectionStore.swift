// HostConnectionStore：主机注册表、端点路由、探针镜像、机器名合并与设备凭证换票

import Foundation
import Observation
import DSHKit

struct EndpointUndoSnapshot {
    let hostId: String
    let hostMachine: String?
    let hostInstanceId: String?
    let endpoint: SavedEndpoint
}

@Observable
final class HostConnectionStore {
    static let savedServerAddressKey = "dsh-pocket.server-address"
    static let savedEndpointsKey = "dsh-pocket.saved-endpoints"
    static let hostsKey = "dsh-pocket.hosts"
    static let currentHostIdKey = "dsh-pocket.current-host-id"

    var hosts: [DSHHost] = []
    var currentHostId: String?

    @ObservationIgnored var endpointUndo: EndpointUndoSnapshot?
    @ObservationIgnored var currentMachineName: String?
    @ObservationIgnored var currentInstanceId: String?
    @ObservationIgnored var connectRollback: (address: String, wasConnected: Bool)?

    @ObservationIgnored lazy var probeRunner = EndpointProbeRunner()
    var probeResults: [String: HealthState] = [:]
    var probeLatency: [String: LatencySeries] = [:]

    var authRefreshAttempted = false
    var refreshTasksByAddress: [String: Task<Bool, Never>] = [:]
    var pendingLoginToken: String?
    var pendingPairToken: String?

    var savedEndpoints: [SavedEndpoint] {
        hosts.flatMap(\.endpoints)
    }

    var currentHostEndpoints: [SavedEndpoint] {
        hosts.first { $0.id == currentHostId }?.endpoints ?? savedEndpoints
    }

    var freePrimaryHostId: String? {
        HostRegistryPolicy.freePrimaryHostId(in: hosts.map {
            HostRegistryPolicy.HostDescriptor(id: $0.id, isAcp: $0.isAcp, endpoints: $0.endpoints.map(\.address))
        })
    }

    func connectedHost(for serverAddress: String) -> DSHHost? {
        hosts.first { host in
            host.endpoints.contains { $0.address == serverAddress }
        }
    }

    static func endpointKind(of address: String) -> SavedEndpoint.Kind {
        SavedEndpoint.Kind(DSHEndpointPolicy.kind(of: address))
    }

    static func dedupEndpoints(_ list: [SavedEndpoint]) -> [SavedEndpoint] {
        let records = list.map {
            DSHSavedEndpointRecord(address: $0.address, kind: $0.kind.policyKind, lastUsedAt: $0.lastUsedAt, label: $0.label)
        }
        return DSHEndpointPolicy.dedup(records).map {
            SavedEndpoint(address: $0.address, kind: SavedEndpoint.Kind($0.kind), lastUsedAt: $0.lastUsedAt, label: $0.label)
        }
    }

    static func nextHostName(_ hosts: [DSHHost]) -> String {
        HostNaming.nextName(existing: hosts.map(\.name))
    }

    static func preferredEndpointIn(_ host: DSHHost) -> SavedEndpoint? {
        host.endpoints.sorted { a, b in
            if (a.kind == .lan) != (b.kind == .lan) { return a.kind == .lan }
            return a.lastUsedAt > b.lastUsedAt
        }.first
    }

    func persistHosts() {
        if let data = try? JSONEncoder().encode(hosts) {
            UserDefaults.standard.set(data, forKey: Self.hostsKey)
        }
    }

    func persistCurrentHostId() {
        if let id = currentHostId {
            UserDefaults.standard.set(id, forKey: Self.currentHostIdKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.currentHostIdKey)
        }
    }

    func syncCurrentHostId(for serverAddress: String) {
        guard let host = connectedHost(for: serverAddress), currentHostId != host.id else { return }
        currentHostId = host.id
        persistCurrentHostId()
    }

    func syncProbeMirror() {
        onMainSync {
            probeResults = probeRunner.results
            probeLatency = probeRunner.latencyHistory
        }
    }

    // MARK: - 加载与迁移

    func loadSavedEndpoints(connection: ConnectionState, recordDiagnostic: (String) -> Void) {
        if let data = UserDefaults.standard.data(forKey: Self.hostsKey),
           let list = try? JSONDecoder().decode([DSHHost].self, from: data),
           !list.isEmpty {
            hosts = list
            mergeDuplicateMachines(recordDiagnostic: recordDiagnostic)
            var migratedAcp = false
            for idx in hosts.indices where hosts[idx].isAcp {
                if hosts[idx].kind == nil {
                    hosts[idx].kind = "acp"
                    migratedAcp = true
                }
                if HostRegistryPolicy.isDefaultPlaceholderName(hosts[idx].name) {
                    hosts[idx].name = DSHHost.nextAcpName(existing: hosts)
                    migratedAcp = true
                }
            }
            if migratedAcp { persistHosts() }
        } else if let data = UserDefaults.standard.data(forKey: Self.savedEndpointsKey),
                  let list = try? JSONDecoder().decode([SavedEndpoint].self, from: data),
                  !list.isEmpty {
            hosts = DSHHost.migrate(from: Self.dedupEndpoints(list))
            mergeDuplicateMachines(recordDiagnostic: recordDiagnostic)
            persistHosts()
            recordDiagnostic("迁移为 \(hosts.count) 台主机（原 \(list.count) 条地址）")
        }

        var normalizedChanged = false
        for idx in hosts.indices {
            let sanitized = hosts[idx].endpoints.compactMap { ep -> SavedEndpoint? in
                guard let normalized = DSHURL.normalizedStoredAddress(ep.address) else {
                    normalizedChanged = true
                    return nil
                }
                if normalized != ep.address { normalizedChanged = true }
                return SavedEndpoint(address: normalized, kind: ep.kind, lastUsedAt: ep.lastUsedAt, label: ep.label)
            }
            let deduped = Self.dedupEndpoints(sanitized)
            if deduped.count != hosts[idx].endpoints.count { normalizedChanged = true }
            hosts[idx].endpoints = deduped
        }
        let beforeHostCount = hosts.count
        hosts.removeAll { $0.endpoints.isEmpty }
        if hosts.count != beforeHostCount { normalizedChanged = true }
        if normalizedChanged {
            persistHosts()
            recordDiagnostic("已规范化历史主机地址（保留 \(hosts.count) 台主机）")
        }

        if let normalizedCurrent = DSHURL.normalizedStoredAddress(connection.serverAddress),
           normalizedCurrent != connection.serverAddress {
            connection.serverAddress = normalizedCurrent
        }

        if currentHostId == nil {
            let persisted = UserDefaults.standard.string(forKey: Self.currentHostIdKey)
            let descriptors = hosts.map {
                HostRegistryPolicy.HostDescriptor(id: $0.id, isAcp: $0.isAcp, endpoints: $0.endpoints.map(\.address))
            }
            currentHostId = HostRegistryPolicy.resolveInitialHostId(
                hosts: descriptors,
                persistedId: persisted,
                currentAddress: connection.serverAddress
            )
        }

        if let id = currentHostId,
           let host = hosts.first(where: { $0.id == id }),
           !host.endpoints.contains(where: { $0.address == connection.serverAddress }),
           let preferred = Self.preferredEndpointIn(host) {
            connection.serverAddress = preferred.address
            recordDiagnostic("启动优先恢复上次选中的主机：\(host.name)")
        }
        seedServerEndpointIfNeeded(connection: connection, recordDiagnostic: recordDiagnostic)
    }

    func seedServerEndpointIfNeeded(connection: ConnectionState, recordDiagnostic: (String) -> Void) {
#if DEBUG
        let address = (ProcessInfo.processInfo.environment["DSH_DEV_SERVER"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return }
        let existing = savedEndpoints.map(\.address)
        guard DSHEndpointPolicy.shouldAutoSeedDevelopmentEndpoint(
            isDebugBuild: true,
            existingAddresses: existing,
            developmentAddress: address
        ) else { return }
        recordEndpoint(address, connection: connection, recordDiagnostic: recordDiagnostic)
#endif
    }

    // MARK: - 端点增删改与撤销

    func recordEndpoint(_ address: String, connection: ConnectionState, recordDiagnostic: (String) -> Void) {
        guard let url = try? ConnectionModel.serverURL(from: address) else { return }
        let normalized = DSHURL.baseAddress(url)
        let now = Date().timeIntervalSince1970
        let machine = currentMachineName
        let instanceId = currentInstanceId
        let isAcp = HostRegistryPolicy.isAcpService(
            serviceKind: connection.currentServiceKind,
            instanceId: instanceId,
            machine: machine
        )

        if let hi = hosts.firstIndex(where: { $0.endpoints.contains { $0.address == normalized } }) {
            if let ei = hosts[hi].endpoints.firstIndex(where: { $0.address == normalized }) {
                hosts[hi].endpoints[ei].lastUsedAt = now
            }
            hosts[hi].lastUsedAt = now
            if let machine, !machine.isEmpty { hosts[hi].machine = machine }
            if let instanceId, !instanceId.isEmpty { hosts[hi].instanceId = instanceId }
            if isAcp {
                hosts[hi].kind = "acp"
                if HostRegistryPolicy.isDefaultPlaceholderName(hosts[hi].name) {
                    hosts[hi].name = DSHHost.nextAcpName(existing: hosts)
                }
            }
            currentHostId = hosts[hi].id
            persistHosts()
            persistCurrentHostId()
            return
        }

        if let machine, !machine.isEmpty,
           let hi = hosts.firstIndex(where: { $0.machine == machine }) {
            hosts[hi].endpoints.append(SavedEndpoint(
                address: normalized,
                kind: Self.endpointKind(of: normalized),
                lastUsedAt: now
            ))
            hosts[hi].lastUsedAt = now
            if let instanceId, !instanceId.isEmpty { hosts[hi].instanceId = instanceId }
            if isAcp { hosts[hi].kind = "acp" }
            currentHostId = hosts[hi].id
            persistHosts()
            persistCurrentHostId()
            recordDiagnostic("地址归并到已有主机：\(machine)")
            return
        }

        let defaultName = isAcp ? DSHHost.nextAcpName(existing: hosts) : Self.nextHostName(hosts)
        let host = DSHHost(
            id: UUID().uuidString,
            name: defaultName,
            endpoints: [SavedEndpoint(address: normalized, kind: Self.endpointKind(of: normalized), lastUsedAt: now)],
            lastUsedAt: now,
            machine: machine,
            instanceId: instanceId,
            kind: isAcp ? "acp" : "dsh"
        )
        hosts.append(host)
        currentHostId = host.id
        mergeDuplicateMachines(recordDiagnostic: recordDiagnostic)
        persistHosts()
        persistCurrentHostId()
    }

    func removeEndpointWithUndo(_ address: String, connection: ConnectionState) {
        if let hi = hosts.firstIndex(where: { $0.endpoints.contains { $0.address == address } }),
           let endpoint = hosts[hi].endpoints.first(where: { $0.address == address }) {
            endpointUndo = EndpointUndoSnapshot(
                hostId: hosts[hi].id,
                hostMachine: hosts[hi].machine,
                hostInstanceId: hosts[hi].instanceId,
                endpoint: endpoint
            )
            let hostId = hosts[hi].id
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                if self?.endpointUndo?.hostId == hostId { self?.endpointUndo = nil }
            }
        }
        removeEndpoint(address, connection: connection)
    }

    func undoRemoveEndpoint() {
        guard let snapshot = endpointUndo else { return }
        endpointUndo = nil
        if let hi = hosts.firstIndex(where: { $0.id == snapshot.hostId }) {
            if !hosts[hi].endpoints.contains(where: { $0.address == snapshot.endpoint.address }) {
                hosts[hi].endpoints.append(snapshot.endpoint)
            }
        } else {
            hosts.append(DSHHost(
                id: snapshot.hostId,
                name: Self.nextHostName(hosts),
                endpoints: [snapshot.endpoint],
                lastUsedAt: snapshot.endpoint.lastUsedAt,
                machine: snapshot.hostMachine,
                instanceId: snapshot.hostInstanceId
            ))
        }
        persistHosts()
    }

    func removeEndpoint(_ address: String, connection: ConnectionState) {
        if let hi = hosts.firstIndex(where: { $0.endpoints.contains { $0.address == address } }) {
            hosts[hi].endpoints.removeAll { $0.address == address }
            if hosts[hi].endpoints.isEmpty {
                if currentHostId == hosts[hi].id { currentHostId = nil }
                hosts.remove(at: hi)
            }
            persistHosts()
        }
        if address == connection.serverAddress {
            ConnectionVault.clear(address: connection.serverAddress)
            UserDefaults.standard.removeObject(forKey: Self.savedServerAddressKey)
            connection.pin = ""
            PinKeychain.clear()
        }
    }

    func renameEndpoint(_ address: String, label: String?) {
        guard let hi = hosts.firstIndex(where: { $0.endpoints.contains { $0.address == address } }) else { return }
        let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            hosts[hi].name = trimmed
            persistHosts()
        }
    }

    // MARK: - 机器名识别与重复主机合并

    @MainActor
    func captureMachineName(from response: URLResponse?, recordDiagnostic: (String) -> Void) {
        guard let http = response as? HTTPURLResponse,
              let name = MachineNamePolicy.resolve(header: http.value(forHTTPHeaderField: "x-dsh-machine")),
              !name.isEmpty else {
            currentMachineName = nil
            currentInstanceId = nil
            recordDiagnostic("配对响应没有机器名头，本次不归属任何已知机器")
            return
        }
        currentMachineName = name
        if let headerInstance = InstanceIdentity.normalize(header: http.value(forHTTPHeaderField: "x-dsh-instance")) {
            currentInstanceId = headerInstance
        }
    }

    func mergeDuplicateMachines(recordDiagnostic: (String) -> Void) {
        let groups = HostMerge.duplicateGroups(keys: hosts.map {
            InstanceIdentity.groupingKey(instanceId: $0.instanceId, machineName: $0.machine)
        })
        guard !groups.isEmpty else { return }
        let currentIndex = hosts.firstIndex { $0.id == currentHostId }
        let lastUsed = hosts.map(\.lastUsedAt)
        for group in groups.reversed() {
            let keeper = HostMerge.keeper(in: group, currentIndex: currentIndex, lastUsedAt: lastUsed)
            var merged = hosts[keeper].endpoints
            for index in group where index != keeper {
                for endpoint in hosts[index].endpoints where !merged.contains(where: { $0.address == endpoint.address }) {
                    merged.append(endpoint)
                }
                hosts[keeper].lastUsedAt = max(hosts[keeper].lastUsedAt, hosts[index].lastUsedAt)
            }
            hosts[keeper].endpoints = merged
            if let currentIndex, group.contains(currentIndex) { currentHostId = hosts[keeper].id }
            for index in group.sorted(by: >) where index != keeper { hosts.remove(at: index) }
            recordDiagnostic("合并了同机器的主机：\(hosts.first(where: { $0.endpoints == merged })?.name ?? "?")")
        }
    }

    @MainActor
    func learnMachine(_ machine: String, for address: String, currentAddress: String, recordDiagnostic: (String) -> Void) {
        if let url = try? ConnectionModel.serverURL(from: address),
           let current = try? ConnectionModel.serverURL(from: currentAddress),
           DSHURL.baseAddress(url) == DSHURL.baseAddress(current) {
            currentMachineName = machine
        }
        guard let index = hosts.firstIndex(where: { $0.endpoints.contains { $0.address == address } }) else { return }
        if hosts[index].machine != machine {
            hosts[index].machine = machine
            persistHosts()
            recordDiagnostic("学到机器名：\(machine) → \(DSHURL.redactedAddress(address))")
        }
        mergeHosts(sharingMachine: machine, recordDiagnostic: recordDiagnostic)
    }

    @MainActor
    func mergeHosts(sharingMachine machine: String, recordDiagnostic: (String) -> Void) {
        let group = hosts.filter { $0.machine == machine }
        guard group.count > 1,
              var keep = group.max(by: { $0.lastUsedAt < $1.lastUsedAt }) else { return }
        var seen = Set<String>()
        keep.endpoints = group.flatMap(\.endpoints).filter { seen.insert($0.address).inserted }
        keep.lastUsedAt = group.map(\.lastUsedAt).max() ?? keep.lastUsedAt
        let removed = Set(group.map(\.id)).subtracting([keep.id])
        if let cid = currentHostId, removed.contains(cid) { currentHostId = keep.id }
        hosts = hosts.filter { !removed.contains($0.id) }
        if let i = hosts.firstIndex(where: { $0.id == keep.id }) { hosts[i] = keep }
        persistHosts()
        recordDiagnostic("合并主机：\(machine)，现有 \(hosts.count) 台")
    }

    // MARK: - 设备凭证换票与 Cookie 管理

    @MainActor
    func tryRefreshAuth(
        for address: String,
        timeout: TimeInterval = 10,
        currentAddress: String,
        recordDiagnostic: @escaping (String) -> Void
    ) async -> Bool {
        if let inFlight = refreshTasksByAddress[address] {
            return await withTaskCancellationHandler {
                await inFlight.value
            } onCancel: {
                inFlight.cancel()
            }
        }
        let task = Task { @MainActor in
            await self.performRefresh(
                for: address,
                timeout: timeout,
                currentAddress: currentAddress,
                recordDiagnostic: recordDiagnostic
            )
        }
        refreshTasksByAddress[address] = task
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if refreshTasksByAddress[address] == task {
            refreshTasksByAddress[address] = nil
        }
        return result
    }

    @MainActor
    private func performRefresh(
        for address: String,
        timeout: TimeInterval,
        currentAddress: String,
        recordDiagnostic: (String) -> Void
    ) async -> Bool {
        guard !Task.isCancelled,
              let token = ConnectionVault.loadDeviceToken(for: address),
              let base = try? ConnectionModel.serverURL(from: address) else { return false }
        purgeAuthCookies(for: base)
        var request = URLRequest(url: base.appending(path: "dsh-pocket-ios/refresh"))
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "x-dsh-pocket-device")
        request.timeoutInterval = timeout
        request.httpShouldHandleCookies = true
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<400).contains(http.statusCode) else {
            recordDiagnostic("设备凭证换票失败：请求未成功")
            return false
        }
        if let machine = http.value(forHTTPHeaderField: "x-dsh-machine"), !machine.isEmpty {
            learnMachine(machine, for: address, currentAddress: currentAddress, recordDiagnostic: recordDiagnostic)
        }
        let fresh = HTTPCookieStorage.shared.cookies(for: base)?.contains { $0.name.hasPrefix("dsh-auth") } ?? false
        if fresh {
            authRefreshAttempted = false
            ConnectionVault.saveAuthCookies(from: base, address: address)
            return true
        }
        let snippet = String(data: data.prefix(120), encoding: .utf8) ?? ""
        recordDiagnostic("设备凭证换票失败：未拿到新 cookie（\(snippet)）")
        return false
    }

    @MainActor
    func backfillMachineNames(currentAddress: String, recordDiagnostic: @escaping (String) -> Void) async {
        let pending = hosts.filter { ($0.machine ?? "").isEmpty }
        guard !pending.isEmpty else { return }
        for host in pending {
            guard let endpoint = host.preferredEndpoint,
                  let base = try? ConnectionModel.serverURL(from: endpoint.address) else { continue }
            _ = await tryRefreshAuth(for: endpoint.address, currentAddress: currentAddress, recordDiagnostic: recordDiagnostic)
            if let machine = await fetchMachineName(at: base) {
                learnMachine(machine, for: endpoint.address, currentAddress: currentAddress, recordDiagnostic: recordDiagnostic)
            }
        }
    }

    @MainActor
    func fetchMachineName(at base: URL) async -> String? {
        var request = URLRequest(url: base.appending(path: "dsh-pocket-ios/tailscale.status"))
        request.httpMethod = "POST"
        request.timeoutInterval = 6
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpShouldHandleCookies = true
        let envelope: [String: Any] = [
            "type": "client-request",
            "rpcId": UUID().uuidString,
            "method": "tailscale.status",
            "payload": ["args": [:] as [String: Any]]
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: envelope) else { return nil }
        request.httpBody = body
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              let name = http.value(forHTTPHeaderField: "x-dsh-machine"),
              !name.isEmpty else { return nil }
        return name
    }

    @MainActor
    func purgeAuthCookies(for url: URL) {
        let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
        for cookie in cookies where cookie.name.hasPrefix("dsh-auth") {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
    }
}
