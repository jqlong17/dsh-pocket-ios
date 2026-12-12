// ConnectionModel+HostSwitch
//
// 主机的增删改与切换（从 ConnectionModel+Endpoints 抽出，2026-11-27）。
// 为什么拆：原文件 631 行超过 app 层 600 行阈值；这里是一组自洽的「换主机」操作，
// 与「地址记录/端点解析」职责不同。

import DSHKit
import Foundation
import SwiftUI

extension ConnectionModel {
    @MainActor
    func renameHost(id: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = hosts.firstIndex(where: { $0.id == id }) else { return }
        hosts[index].name = trimmed
        persistHosts()
    }

    /// 删掉整台主机（连同它的所有地址）。
    @MainActor
    func removeHost(id: String) {
        guard let host = hosts.first(where: { $0.id == id }) else { return }
        let wasCurrent = (host.id == currentHostId)
        let removingCurrentAddress = host.endpoints.contains { $0.address == connection.serverAddress }

        // 整台删除：**每一条**地址的凭证和探测历史都要清。
        // 只清「当前正在用的那条」会留下残留——重新添加同名主机时可能带出早就删掉的
        // 局域网地址，或拿着旧 cookie 得到 401，表现就是「切过去连不上」（2026-11-25 反馈）。
        for endpoint in host.endpoints {
            ConnectionVault.clearEndpointCredentials(address: endpoint.address)
            probeLatency.removeValue(forKey: endpoint.address)
        }
        if removingCurrentAddress {
            ConnectionVault.clear(address: connection.serverAddress)
            UserDefaults.standard.removeObject(forKey: Self.savedServerAddressKey)
        }

        hosts.removeAll { $0.id == id }
        if wasCurrent {
            // 删的是当前主机：必须真的断开，否则会停在「已连接但没有主机」的状态。
            disconnect()
            connection.serverAddress = ""
        }
        if currentHostId == id { currentHostId = hosts.first?.id }
        persistHosts()
        persistCurrentHostId()
    }

    /// 按主机切换：在它的地址里挑最优的一条（局域网优先），逐个试，第一个成功即完成。
    @MainActor


    func switchHost(to hostId: String) async -> Bool {
        guard let host = hosts.first(where: { $0.id == hostId }) else { return false }
        if host.id == currentHostId, connection.isConnected { return true }
        let switchStarted = Date()
        DiagFileLog.log("switch begin host=\(host.name) endpoints=\(host.endpoints.count)")
        // 先并发探一遍：哪条通就用哪条，避免在不通的地址上等超时。
        for endpoint in host.endpoints {
            if let url = try? Self.serverURL(from: endpoint.address) {
                ConnectionVault.restoreAuthCookies(to: url, address: endpoint.address)
            }
        }
        if let fast = await firstReachableEndpoint(among: host.endpoints) {
            DiagFileLog.log("switch picked \(fast.kind.label) after \(Int(Date().timeIntervalSince(switchStarted) * 1000))ms")
            if await switchConnection(to: fast.address, verified: true) {
                DiagFileLog.log("switch done in \(Int(Date().timeIntervalSince(switchStarted) * 1000))ms")
                invalidateModelCatalog()   // 模型清单是每台机器各自的配置
                currentHostId = hostId
                persistHosts()
                persistCurrentHostId()
                return true
            }
        }
        // 并发探针全失败时，还有一种常见情况：**网络通、但对方的 dsh-auth 已随 DSH 重启失效**。
        // 探针用的是需要登录态的 sessions()，401 会被当成「不可达」，于是这条路径
        // 从来不会去换票——2026-11-27 实测：Mac 上只看到一次 /api/session/list 401，
        // 全程没有任何 /dsh-pocket-ios/refresh，用户看到的是「连不上，检查 DSH 是否在运行」。
        // 这里补上：对每条地址，只要有长期设备凭证，就换票 → 重探 → 再切。
        for endpoint in host.endpoints {
            guard ConnectionVault.loadDeviceToken(for: endpoint.address) != nil,
                  let url = try? Self.serverURL(from: endpoint.address) else { continue }
            DiagFileLog.log("switch retry via refresh \(endpoint.kind.label)")
            guard await tryRefreshAuth(for: endpoint.address) else { continue }
            ConnectionVault.restoreAuthCookies(to: url, address: endpoint.address)
            guard await probeSessions(at: url) else { continue }
            if await switchConnection(to: endpoint.address, verified: true) {
                invalidateModelCatalog()
                currentHostId = hostId
                persistHosts()
                persistCurrentHostId()
                recordDiagnostic("切换成功（设备凭证换票后）：\(DSHURL.redactedAddress(endpoint.address))")
                return true
            }
        }
        return false
    }

    /// 手动切换到某个已保存地址（失败时回滚，保持原连接）。
    @MainActor
    func switchToEndpoint(_ endpoint: SavedEndpoint) async {
        guard !isDemoMode else { return }
        let previous = connection.serverAddress
        connection.serverAddress = endpoint.address
        connection.errorMessage = nil
        do {
            sessionStore.sessions = try await fetchSessions()
            connection.isConnected = true
            recordEndpoint(endpoint.address)
            syncCurrentHostIdWithConnection()
            recordDiagnostic("切换连接：\(endpoint.kind.label) \(DSHURL.redactedAddress(endpoint.address))")
        } catch {
            connection.serverAddress = previous
            // 换票也失败：先别急着报错——可能只是「这条路在这个网络里不通」。
            // 冷启动时上面只试了「上次用的那一条」，那条如果是公网而人正在家里/公司，
            // 必然失败并退回连接页（2026-11-23 反馈「每次都是公网」）。
            if await restoreFallbackRoute() { return }
            // ③ 仍失败：退回「上次连成功的那台」。
            // 场景：上次选中的主机（比如阿里云）现在彻底不通，而上次连成功的 Mac 还在。
            // 没有这一步，用户会停在连接页——而他其实有一台能用的机器。
            if let lastGood = UserDefaults.standard.string(forKey: Self.savedServerAddressKey),
               lastGood != connection.serverAddress,
               hosts.contains(where: { $0.endpoints.contains { $0.address == lastGood } }) {
                recordDiagnostic("仍连不上，退回上次连接成功的地址：\(DSHURL.redactedAddress(lastGood))")
                connection.serverAddress = lastGood
                connection.errorMessage = nil
                await connect()
                if connection.isConnected { return }
            }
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

        // 若粘贴的是带 ?pair= 或 ?token= 的配对链接，走与扫码一致的安全切换路径。
        if let components = URLComponents(string: trimmedAddress),
           let items = components.queryItems,
           items.contains(where: { ($0.name == "pair" || $0.name == "token") && !($0.value ?? "").isEmpty }) {
            let ok = await switchConnection(scannedValue: trimmedAddress)
            if ok {
                isDemoMode = false
                return (true, nil)
            }
            return (false, L10n.t("配对链接连接失败，已保持原连接不变。请确认链接未过期且电脑服务正在运行。"))
        }

        do {
            _ = try Self.serverURL(from: trimmedAddress)
        } catch {
            return (false, ConnectFailureMessage(error: error, context: .address).text)
        }

        let previousAddress = connection.serverAddress
        let wasConnected = connection.isConnected
        let wasDemo = isDemoMode

        pendingPairToken = nil
        pendingLoginToken = nil
        // 先断开旧连接再换地址：否则旧的实时流任务不会被取消，
        // 它会继续用旧地址重试，并在新连接上写「正在重连」（2026-12-12 反馈）。
        disconnect()
        connection.serverAddress = trimmedAddress
        connection.pin = trimmedPin
        connection.errorMessage = nil
        connection.isConnected = false
        recordDiagnostic("手动添加主机：\(DSHURL.redactedAddress(trimmedAddress))")

        await connect()

        if connection.isConnected && connection.errorMessage == nil {
            isDemoMode = false
            invalidateModelCatalog()
            return (true, nil)
        }

        let failureText = connection.errorMessage ?? L10n.t("连接失败，请检查地址与访问密码。")
        recordDiagnostic("手动添加失败，回滚到 \(DSHURL.redactedAddress(previousAddress))")
        pendingPairToken = nil
        pendingLoginToken = nil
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
