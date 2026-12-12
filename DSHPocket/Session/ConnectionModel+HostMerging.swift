// ConnectionModel+HostMerging
//
// 「这些地址属于哪台机器」与「地址怎么存」是两件事：后者留在
// ConnectionModel+Endpoints，前者（机器名、重复主机合并）放这里。
// 拆出来的直接原因：原文件超过架构检查的 600 行上限（2026-11-25）。

import Foundation
import DSHKit

extension ConnectionModel {
    /// 从响应头读机器名（插件每个响应都带 `x-dsh-machine`）。
    ///
    /// **必须在 `persistConnectedState()` 之前调用**：主机分组按机器名归并，
    /// 晚一步就会先建出一台新主机，于是同一台 DSH 的局域网和 Cloudflare 地址
    /// 被拆成「DSH 1」「DSH 2」（2026-11-25 用户实测）。
    @MainActor
    func captureMachineName(from response: URLResponse?) {
        guard let http = response as? HTTPURLResponse,
              let name = MachineNamePolicy.resolve(header: http.value(forHTTPHeaderField: "x-dsh-machine")),
              !name.isEmpty else {
            // 拿不到就清空，**不能沿用上一台机器的值**：
            // 否则把 A 的机器名安到 B 的新地址上，两台不同 DSH 会被合并成一台
            // （2026-11-26 iPad 实测：Mac 与阿里云被并成「DSH 1」）。
            currentMachineName = nil
            currentInstanceId = nil
            recordDiagnostic("配对响应没有机器名头，本次不归属任何已知机器")
            return
        }
        currentMachineName = name
        // 实例 id 与机器名一起读：同机多实例必须靠它区分（Issue #1）。
        // 若响应头未带 x-dsh-instance，则保留本次 connect() 前置 /whoami 已拿到的 instanceId（如 ACP 桥接）。
        if let headerInstance = (response as? HTTPURLResponse)
            .flatMap({ InstanceIdentity.normalize(header: $0.value(forHTTPHeaderField: "x-dsh-instance")) }) {
            currentInstanceId = headerInstance
        }
    }

    /// 把「同一台机器被拆成多台主机」的情况合回去。
    ///
    /// 触发场景：早于机器名机制创建的主机 `machine` 是 nil，新地址匹配不上就新建了一台；
    /// 之后两台都带上同一个机器名，这里把它们合成一台（保留当前连接那台）。
    func mergeDuplicateMachines() {
        let groups = HostMerge.duplicateGroups(keys: hosts.map {
            InstanceIdentity.groupingKey(instanceId: $0.instanceId, machineName: $0.machine)
        })
        guard !groups.isEmpty else { return }
        let currentIndex = hosts.firstIndex { $0.id == currentHostId }
        let lastUsed = hosts.map(\.lastUsedAt)
        // 从后往前删，避免下标失效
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

    /// 挑一条可用地址：**局域网优先**，同组内选 RTT 最低。
    ///
    /// 为什么不再「谁先返回用谁」：竞速下一条 502 的 Tailscale 可能比局域网先返回，
    /// 于是切主机时把用户从局域网拽到公网（2026-12-02 真机：手动切局域网又跳回 Tailscale）。
    /// 现在的顺序：先并发探局域网（1.2s 上限），全不可达才探其余地址（3s）。
    /// 代价是离网时最多多等 1.2s；换来的是「在同一 Wi-Fi 就一定走局域网」。
    func firstReachableEndpoint(among endpoints: [SavedEndpoint], timeout: TimeInterval = 3) async -> SavedEndpoint? {
        guard !Task.isCancelled else { return nil }
        let lan = endpoints.filter { $0.kind == .lan }
        let others = endpoints.filter { $0.kind != .lan }
        // 局域网要么毫秒级回应，要么根本不在这个网里：给它更短的超时，
        // 免得在外面时白等满 3 秒（2026-11-25 反馈切 Tailscale 要 5 秒）。
        if let best = await fastestReachable(among: lan, timeout: min(timeout, 1.2)) {
            return best
        }
        guard !Task.isCancelled else { return nil }
        return await fastestReachable(among: others, timeout: timeout)
    }

    /// 并发探测一组地址，返回 RTT 最低的可达地址（没有 RTT 的排最后）。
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

    /// 带超时的会话探测：用「任务竞速」+ 显式请求超时，且被抢占取消时立刻退出。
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
}
