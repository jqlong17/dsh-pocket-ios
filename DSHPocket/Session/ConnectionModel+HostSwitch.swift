// ConnectionModel+HostSwitch
//
// 主机的增删改与切换（从 ConnectionModel+Endpoints 抽出，2026-11-27）。
// 为什么拆：原文件 631 行超过 app 层 600 行阈值；这里是一组自洽的「换主机」操作，
// 与「地址记录/端点解析」职责不同。

import DSHKit
import Foundation
import SwiftUI

enum HostSwitchOutcome: Equatable {
    case succeeded
    case failed
    case cancelled
}

extension ConnectionModel {
    /// 开始一次新的手动连接/切换意图：递增代次并立刻取消挂起中的旧恢复或旧切换任务。
    @MainActor
    @discardableResult
    func beginConnectionIntent(switchingTo hostId: String? = nil) -> UInt64 {
        connection.connectionEpoch &+= 1
        let epoch = connection.connectionEpoch
        connection.activeRestoreTask?.cancel()
        connection.activeRestoreTask = nil
        connection.activeSwitchTask?.cancel()
        connection.activeSwitchTask = nil
        connection.switchingHostId = hostId
        return epoch
    }

    @MainActor
    func isCurrentIntent(_ epoch: UInt64) -> Bool {
        !Task.isCancelled && connection.connectionEpoch == epoch
    }

    /// 免费版允许保留并正常使用的唯一主主机 id（跳过 ACP 主机：优先当前已连的非 ACP 主机，其次第一台非 ACP 主机）。
    @MainActor
    var freePrimaryHostId: String? {
        HostRegistryPolicy.resolveFreePrimaryHostId(
            connectedHostId: connectedHost?.id,
            connectedHostIsAcp: connectedHost?.isAcp ?? false,
            hosts: hostStore.hostDescriptors()
        )
    }

    /// 切换到这台主机是否需要 Pro（免费版支持 1 台 DSH 电脑；第 2 台及以上需买断 Pro）。
    @MainActor
    func requiresProToSwitch(to host: DSHHost) -> Bool {
        guard !demo.isDemoMode, !ProEntitlementStore.shared.isPro else { return false }
        guard hostStore.hosts.count >= 2 else { return false }
        return host.id != freePrimaryHostId
    }

    /// 新增/连接一个地址是否会超出免费版的「1 台主机」额度。
    /// 若地址、instanceId 或存量无 instanceId 主机的同类型机器名已归属于现有唯一主机，视为同机换路/重配对，放行。
    @MainActor
    func wouldExceedFreeHostLimit(
        targetAddress: String,
        targetInstanceId: String?,
        targetMachineName: String? = nil,
        targetIsAcp: Bool = false
    ) -> Bool {
        guard !demo.isDemoMode, !ProEntitlementStore.shared.isPro else { return false }
        return HostRegistryPolicy.wouldExceedFreeHostLimit(
            hosts: hostStore.hostDescriptors(),
            primaryHostId: freePrimaryHostId,
            targetAddress: Self.normalizedAddress(targetAddress),
            targetInstanceId: targetInstanceId,
            targetMachineName: targetMachineName,
            targetIsAcp: targetIsAcp
        )
    }

    @MainActor
    func presentProPaywall(_ reason: ProGateReason, onUnlocked: (() -> Void)? = nil) {
        connection.pendingProAction = onUnlocked
        connection.activeProPaywall = reason
    }

    @MainActor
    func rollbackFailedProAttempt() {
        hostStore.pendingPairToken = nil
        hostStore.pendingLoginToken = nil
        if let tempRelay = hostStore.pendingUnpersistedRelayAddress {
            hostStore.pendingUnpersistedRelayAddress = nil
            RelayConnectionManager.shared.removeConfig(for: tempRelay)
        }
        if let rollback = hostStore.connectRollback {
            connection.serverAddress = rollback.address
            connection.isConnected = rollback.wasConnected
            hostStore.connectRollback = nil
        }
        connection.errorMessage = nil
    }

    @MainActor
    func renameHost(id: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = hostStore.hosts.firstIndex(where: { $0.id == id }) else { return }
        hostStore.hosts[index].name = trimmed
        hostStore.persistHosts()
    }

    /// 删掉整台主机（连同它的所有地址）。
    @MainActor
    func removeHost(id: String) {
        guard let host = hostStore.hosts.first(where: { $0.id == id }) else { return }
        let wasCurrent = (host.id == hostStore.currentHostId)
        let removingCurrentAddress = host.endpoints.contains { $0.address == connection.serverAddress }

        for endpoint in host.endpoints {
            ConnectionVault.clearEndpointCredentials(address: endpoint.address)
            hostStore.probeLatency.removeValue(forKey: endpoint.address)
        }
        if removingCurrentAddress {
            ConnectionVault.clear(address: connection.serverAddress)
            UserDefaults.standard.removeObject(forKey: Self.savedServerAddressKey)
        }

        hostStore.hosts.removeAll { $0.id == id }
        if wasCurrent {
            disconnect()
            connection.serverAddress = "http://"
        }
        if hostStore.currentHostId == id { hostStore.currentHostId = hostStore.hosts.first?.id }
        hostStore.persistHosts()
        hostStore.persistCurrentHostId()
    }

    /// 按主机切换（可被新切换立刻抢占取消）：返回成功 / 失败 / 被新切换取消。
    @MainActor
    func switchHostPreemptible(to hostId: String) async -> HostSwitchOutcome {
        guard let host = hostStore.hosts.first(where: { $0.id == hostId }) else { return .failed }
        if host.id == connectedHost?.id, connection.isConnected { return .succeeded }
        if requiresProToSwitch(to: host) {
            presentProPaywall(.multiHost) { [weak self] in
                guard let self else { return }
                Task { _ = await self.switchHostPreemptible(to: hostId) }
            }
            return .cancelled
        }
        let epoch = beginConnectionIntent(switchingTo: hostId)
        let task = Task { @MainActor [weak self] () -> Bool in
            guard let self else { return false }
            return await self.performHostSwitch(to: host, epoch: epoch)
        }
        connection.activeSwitchTask = task
        let ok = await task.value
        if connection.connectionEpoch == epoch {
            connection.activeSwitchTask = nil
            if connection.switchingHostId == hostId {
                connection.switchingHostId = nil
            }
            if !ok, connection.activeProPaywall != nil { return .cancelled }
            return ok ? .succeeded : .failed
        }
        return .cancelled
    }

    /// 按主机切换：在它的地址里挑最优的一条（局域网优先），逐个试，第一个成功即完成。
    @MainActor
    func switchHost(to hostId: String) async -> Bool {
        await switchHostPreemptible(to: hostId) == .succeeded
    }

    @MainActor
    private func performHostSwitch(to host: DSHHost, epoch: UInt64) async -> Bool {
        let switchStarted = Date()
        DiagFileLog.log("switch begin host=\(host.name) endpoints=\(host.endpoints.count)")
        // 先并发探一遍：哪条通就用哪条，避免在不通的地址上等超时。
        for endpoint in host.endpoints {
            if let url = try? Self.serverURL(from: endpoint.address) {
                ConnectionVault.restoreAuthCookies(to: url, address: endpoint.address)
            }
        }
        guard isCurrentIntent(epoch) else { return false }
        if let fast = await firstReachableEndpoint(among: host.endpoints) {
            guard isCurrentIntent(epoch) else { return false }
            if !ProEntitlementStore.shared.isPro,
               let fastURL = try? Self.serverURL(from: fast.address),
               await fetchServiceIdentity(at: fastURL).kind == "acp" {
                guard isCurrentIntent(epoch) else { return false }
                presentProPaywall(.acpBridge) { [weak self] in
                    guard let self else { return }
                    Task { _ = await self.switchHostPreemptible(to: host.id) }
                }
                return false
            }
            DiagFileLog.log("switch picked \(fast.kind.label) after \(Int(Date().timeIntervalSince(switchStarted) * 1000))ms")
            if await switchConnection(to: fast.address, verified: true, epoch: epoch) {
                guard isCurrentIntent(epoch) else { return false }
                DiagFileLog.log("switch done in \(Int(Date().timeIntervalSince(switchStarted) * 1000))ms")
                invalidateModelCatalog()   // 模型清单是每台机器各自的配置
                hostStore.currentHostId = host.id
                hostStore.persistHosts()
                hostStore.persistCurrentHostId()
                return true
            }
        }
        guard isCurrentIntent(epoch) else { return false }
        // 并发探针全失败时，补一次短超时换票重探（支持随时被新切换抢占取消）。
        for endpoint in host.endpoints {
            guard isCurrentIntent(epoch) else { return false }
            guard ConnectionVault.loadDeviceToken(for: endpoint.address) != nil,
                  let url = try? Self.serverURL(from: endpoint.address) else { continue }
            DiagFileLog.log("switch retry via refresh \(endpoint.kind.label)")
            guard await tryRefreshAuth(for: endpoint.address, timeout: 3), isCurrentIntent(epoch) else { continue }
            ConnectionVault.restoreAuthCookies(to: url, address: endpoint.address)
            guard await probeSessionsFast(at: url, timeout: 2), isCurrentIntent(epoch) else { continue }
            if await switchConnection(to: endpoint.address, verified: true, epoch: epoch), isCurrentIntent(epoch) {
                invalidateModelCatalog()
                hostStore.currentHostId = host.id
                hostStore.persistHosts()
                hostStore.persistCurrentHostId()
                recordDiagnostic("切换成功（设备凭证换票后）：\(DSHURL.redactedAddress(endpoint.address))")
                return true
            }
        }
        return false
    }

    /// 手动切换到某个已保存地址（失败时回滚，保持原连接；可被新的手动切换抢占）。
    @MainActor
    func switchToEndpoint(_ endpoint: SavedEndpoint) async {
        guard !demo.isDemoMode else { return }
        if let targetHost = hostStore.hosts.first(where: { $0.endpoints.contains { $0.address == endpoint.address } }),
           requiresProToSwitch(to: targetHost) {
            presentProPaywall(.multiHost) { [weak self] in
                guard let self else { return }
                Task { await self.switchToEndpoint(endpoint) }
            }
            return
        }
        if !ProEntitlementStore.shared.isPro,
           let url = try? Self.serverURL(from: endpoint.address),
           await fetchServiceIdentity(at: url).kind == "acp" {
            presentProPaywall(.acpBridge) { [weak self] in
                guard let self else { return }
                Task { await self.switchToEndpoint(endpoint) }
            }
            return
        }
        let targetHostId = hostStore.hosts.first { $0.endpoints.contains { $0.address == endpoint.address } }?.id
        let epoch = beginConnectionIntent(switchingTo: targetHostId)
        defer {
            if connection.connectionEpoch == epoch, connection.switchingHostId == targetHostId {
                connection.switchingHostId = nil
            }
        }
        let previous = connection.serverAddress
        let wasConnected = connection.isConnected
        connection.serverAddress = endpoint.address
        connection.errorMessage = nil
        do {
            let sessions = try await fetchSessions()
            guard isCurrentIntent(epoch) else { return }
            sessionStore.sessions = sessions
            connection.isConnected = true
            hostStore.recordEndpoint(endpoint.address, connection: connection, recordDiagnostic: { [weak self] in self?.recordDiagnostic($0) })
            hostStore.syncCurrentHostId(for: connection.serverAddress)
            recordDiagnostic("切换连接：\(endpoint.kind.label) \(DSHURL.redactedAddress(endpoint.address))")
        } catch {
            guard isCurrentIntent(epoch) else { return }
            // 若仅因 cookie 过期导致 401，用该地址的长期设备凭证换票重试一次。
            if ConnectionVault.loadDeviceToken(for: endpoint.address) != nil,
               await tryRefreshAuth(for: endpoint.address, timeout: 3),
               isCurrentIntent(epoch) {
                do {
                    let sessions = try await fetchSessions()
                    guard isCurrentIntent(epoch) else { return }
                    sessionStore.sessions = sessions
                    connection.isConnected = true
                    hostStore.recordEndpoint(endpoint.address, connection: connection, recordDiagnostic: { [weak self] in self?.recordDiagnostic($0) })
                    hostStore.syncCurrentHostId(for: connection.serverAddress)
                    recordDiagnostic("切换连接（换票后）：\(endpoint.kind.label) \(DSHURL.redactedAddress(endpoint.address))")
                    return
                } catch {
                    guard isCurrentIntent(epoch) else { return }
                }
            }
            connection.serverAddress = previous
            connection.isConnected = wasConnected
            if await restoreFallbackRoute(epoch: epoch) { return }
            guard isCurrentIntent(epoch) else { return }
            if let lastGood = UserDefaults.standard.string(forKey: Self.savedServerAddressKey),
               lastGood != connection.serverAddress,
               hostStore.hosts.contains(where: { $0.endpoints.contains { $0.address == lastGood } }) {
                recordDiagnostic("仍连不上，退回上次连接成功的地址：\(DSHURL.redactedAddress(lastGood))")
                connection.serverAddress = lastGood
                connection.errorMessage = nil
                await connect()
                if !isCurrentIntent(epoch) || connection.isConnected { return }
            }
            guard isCurrentIntent(epoch) else { return }
            applyConnectError(error)
            if connection.isConnected { recordDiagnostic("切换连接失败，已回滚：\(error.localizedDescription)") }
        }
    }

    /// 手动添加并切换主机（支持「地址 + 访问密码」或直接粘贴带 `?pair=` / `?token=` 的链接）。
    /// 失败时完整回滚到原主机，绝不让用户卡在未连接状态。
    @MainActor
    func switchConnection(manualAddress rawAddress: String, pin rawPin: String) async -> (ok: Bool, error: String?) {
        let trimmedAddress = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPin = rawPin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAddress.isEmpty else {
            return (false, L10n.t("请输入电脑地址"))
        }

        // 若粘贴的是带 ?pair= / ?token= 的配对链接或 dsh-pocket://relay 链接，走与扫码一致的安全切换路径。
        let isRelayURI = DSHRelayURL.isRelayPairingURI(trimmedAddress)
        if isRelayURI || (URLComponents(string: trimmedAddress)?.queryItems?.contains(where: {
            ($0.name == "pair" || $0.name == "token") && !($0.value ?? "").isEmpty
        }) == true) {
            let ok = await switchConnection(scannedValue: trimmedAddress)
            if ok {
                demo.isDemoMode = false
                return (true, nil)
            }
            if connection.activeProPaywall != nil {
                return (false, nil)
            }
            let detail = connection.errorMessage
            connection.errorMessage = nil
            return (false, detail ?? L10n.t("配对链接连接失败，已保持原连接不变。请确认链接未过期且电脑服务正在运行。"))
        }

        let normalizedAddress: String
        do {
            let url = try Self.serverURL(from: trimmedAddress)
            normalizedAddress = DSHURL.normalizedStoredAddress(url.absoluteString) ?? DSHURL.baseAddress(url)
        } catch {
            return (false, ConnectFailureMessage(error: error, context: .address, address: trimmedAddress).text)
        }

        let previousAddress = connection.serverAddress
        let wasConnected = connection.isConnected
        let wasDemo = demo.isDemoMode

        hostStore.pendingPairToken = nil
        hostStore.pendingLoginToken = nil
        // 先断开旧连接再换地址：否则旧的实时流任务不会被取消，
        // 它会继续用旧地址重试，并在新连接上写「正在重连」（2026-12-12 反馈）。
        disconnect()
        connection.serverAddress = normalizedAddress
        connection.pin = trimmedPin
        connection.errorMessage = nil
        connection.isConnected = false
        recordDiagnostic("手动添加主机：\(DSHURL.redactedAddress(normalizedAddress))")

        await connect()

        if connection.isConnected && connection.errorMessage == nil {
            demo.isDemoMode = false
            invalidateModelCatalog()
            return (true, nil)
        }
        if connection.activeProPaywall != nil {
            let retryAddress = trimmedAddress
            let retryPin = trimmedPin
            connection.pendingProAction = { [weak self] in
                guard let self else { return }
                Task { _ = await self.switchConnection(manualAddress: retryAddress, pin: retryPin) }
            }
            recordDiagnostic("命中 Pro 门禁，保持原连接 \(DSHURL.redactedAddress(previousAddress)) 不中断")
            hostStore.pendingPairToken = nil
            hostStore.pendingLoginToken = nil
            connection.pin = ""
            connection.serverAddress = previousAddress
            connection.errorMessage = nil
            connection.isConnected = wasConnected
            if wasConnected && !wasDemo && !previousAddress.isEmpty {
                _ = await restoreSavedSession(for: previousAddress)
            } else if wasDemo {
                demo.isDemoMode = true
            }
            return (false, nil)
        }

        let failureText = connection.errorMessage ?? L10n.t("连接失败，请检查地址与访问密码。")
        recordDiagnostic("手动添加失败，回滚到 \(DSHURL.redactedAddress(previousAddress))")
        hostStore.pendingPairToken = nil
        hostStore.pendingLoginToken = nil
        connection.pin = ""
        connection.serverAddress = previousAddress
        connection.errorMessage = nil
        connection.isConnected = wasConnected
        if wasConnected && !wasDemo && !previousAddress.isEmpty {
            _ = await restoreSavedSession(for: previousAddress)
        }
        return (false, failureText)
    }
}
