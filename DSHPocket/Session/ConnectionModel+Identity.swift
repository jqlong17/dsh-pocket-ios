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

    struct ServiceIdentity: Sendable {
        let instanceId: String?
        let kind: String?
    }

    /// 免认证的服务身份握手：同时拿 instanceId 与服务类型（`dsh` / `acp`）。
    @MainActor
    func fetchServiceIdentity(at url: URL) async -> ServiceIdentity {
        var request = URLRequest(url: url.appending(path: "dsh-pocket-ios/whoami"))
        request.httpMethod = "GET"
        request.timeoutInterval = 5
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = object["value"] as? [String: Any] else {
            return ServiceIdentity(instanceId: nil, kind: nil)
        }
        let rawId = (value["instanceId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawKind = (value["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ServiceIdentity(
            instanceId: (rawId?.isEmpty == false) ? rawId : nil,
            kind: (rawKind?.isEmpty == false) ? rawKind : nil
        )
    }

    @MainActor
    func fetchServiceInstanceId(at url: URL) async -> String? {
        await fetchServiceIdentity(at: url).instanceId
    }
}
