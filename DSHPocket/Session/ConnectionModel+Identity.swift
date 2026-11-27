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
        guard !isDemoMode, connection.isConnected else { return }
        let address = connection.serverAddress
        guard let base = try? Self.serverURL(from: address),
              let token = ConnectionVault.loadDeviceToken(for: address) else { return }

        var request = URLRequest(url: base.appending(path: "dsh-pocket-ios/identity"))
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "x-dsh-pocket-device")
        request.timeoutInterval = 8

        // 网络失败视为「未知」：不阻断连接，只记诊断（宁可少一次保护，不能误伤）。
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = payload["value"] as? [String: Any] else {
            recordDiagnostic("identity 核对跳过（网络或格式不可用）")
            return
        }

        let actualId = InstanceIdentity.normalize(header: value["instanceId"] as? String)
        let actualPort = value["port"] as? Int
        let expectedId = hosts.first { $0.id == currentHostId }?.instanceId
            ?? hosts.first { $0.endpoints.contains { $0.address == DSHURL.baseAddress(base) } }?.instanceId

        if let expectedId, let actualId, expectedId != actualId {
            recordDiagnostic("实例不匹配：期望 \(expectedId.prefix(8))，实际 \(actualId.prefix(8))")
            connection.isConnected = false
            connection.errorMessage = L10n.t("连到了另一个 DSH 实例（可能端口被占用）。已断开，请重新选择主机。")
            return
        }

        // 回填实例 id 与端口：老数据（nil）在这里被补齐，不要求用户重扫。
        if let index = hosts.firstIndex(where: { $0.id == currentHostId }) {
            if hosts[index].instanceId == nil, let actualId { hosts[index].instanceId = actualId }
            if let actualPort { hosts[index].port = actualPort }
            hosts[index].degraded = (value["degraded"] as? Bool) ?? false
            persistHosts()
        }
    }
}
