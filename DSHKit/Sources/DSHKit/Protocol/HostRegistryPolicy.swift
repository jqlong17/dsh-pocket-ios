import Foundation

/// 主机注册表与端点归属的纯逻辑策略（无 UI / 持久化依赖，可单测）。
public enum HostRegistryPolicy {
    public struct HostDescriptor: Equatable, Sendable {
        public let id: String
        public let isAcp: Bool
        public let endpoints: [String]
        public let instanceId: String?
        public let machineName: String?

        public init(
            id: String,
            isAcp: Bool,
            endpoints: [String],
            instanceId: String? = nil,
            machineName: String? = nil
        ) {
            self.id = id
            self.isAcp = isAcp
            self.endpoints = endpoints
            self.instanceId = instanceId
            self.machineName = machineName
        }
    }

    /// 判定某次连接是否属于 Antigravity ACP 桥接主机。
    public static func isAcpService(serviceKind: String?, instanceId: String?, machine: String?) -> Bool {
        if serviceKind == "acp" { return true }
        if instanceId?.hasPrefix("agy-acp-") == true { return true }
        if machine?.lowercased().contains("antigravity") == true { return true }
        return false
    }

    /// 是否为自动生成的默认占位主机名（如 `DSH 1` / `DSH 2`）。
    public static func isDefaultPlaceholderName(_ name: String) -> Bool {
        name.range(of: #"^DSH\s+\d+$"#, options: .regularExpression) != nil
    }

    /// 启动恢复时挑选「当前选中主机」的优先级：
    /// 1. 上次显式持久化且仍存在的 `persistedId`；
    /// 2. 包含当前 `serverAddress` 的主机；
    /// 3. 第一台主机。
    public static func resolveInitialHostId(
        hosts: [HostDescriptor],
        persistedId: String?,
        currentAddress: String
    ) -> String? {
        if let persistedId, hosts.contains(where: { $0.id == persistedId }) {
            return persistedId
        }
        if let matched = hosts.first(where: { $0.endpoints.contains(currentAddress) }) {
            return matched.id
        }
        return hosts.first?.id
    }

    /// 免费版主主机：第一台非 ACP 主机。
    public static func freePrimaryHostId(in hosts: [HostDescriptor]) -> String? {
        hosts.first(where: { !$0.isAcp })?.id
    }

    /// 免费版主主机（含当前连接态）：仅当当前已连主机**不是 ACP** 时才优先选它，否则回退第一台非 ACP 主机。
    public static func resolveFreePrimaryHostId(
        connectedHostId: String?,
        connectedHostIsAcp: Bool,
        hosts: [HostDescriptor]
    ) -> String? {
        if let connectedHostId, !connectedHostIsAcp {
            return connectedHostId
        }
        return freePrimaryHostId(in: hosts)
    }

    /// 存量老主机在恢复连接后是否需要异步回填身份（缺失 `instanceId`、`machineName` 或 `serviceKind` 任一项即需回填）。
    public static func needsIdentityBackfill(
        instanceId: String?,
        machineName: String?,
        serviceKind: String?
    ) -> Bool {
        if InstanceIdentity.normalize(header: instanceId) == nil { return true }
        if MachineNamePolicy.resolve(header: machineName) == nil { return true }
        let kind = serviceKind?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return kind.isEmpty
    }

    /// 判断新连接 `(targetAddress, targetInstanceId, targetMachineName, targetIsAcp)` 应归属到哪台已有主机。
    ///
    /// 匹配优先级：
    /// 1. `instanceId` 精确匹配（跨 Relay / Tailscale / LAN / Cloudflare 最强身份）；
    /// 2. 端点地址精确匹配（同服务类型且不存在明确的异实例冲突）；
    /// 3. 存量兼容回退：同服务类型、机器名一致（大小写不敏感），且至少一方缺失 `instanceId`
    ///    （两个不同的非空 `instanceId` 永不误合并，避免同机多实例串台；同机多实例且目标无 `instanceId` 时也不猜）。
    public static func matchingHostId(
        in hosts: [HostDescriptor],
        targetAddress: String,
        targetInstanceId: String?,
        targetMachineName: String?,
        targetIsAcp: Bool = false
    ) -> String? {
        let normAddress = DSHURL.normalizedStoredAddress(targetAddress) ?? targetAddress
        let normTargetId = InstanceIdentity.normalize(header: targetInstanceId)
        let normTargetMachine = MachineNamePolicy.resolve(header: targetMachineName)?.lowercased()

        // 1) 最强身份：instanceId 命中
        if let normTargetId,
           let matched = hosts.first(where: { InstanceIdentity.normalize(header: $0.instanceId) == normTargetId }) {
            return matched.id
        }

        // 2) 端点地址命中（排除跨 DSH/ACP 类型或明确指向另一实例的情况）
        if let matched = hosts.first(where: { host in
            guard host.isAcp == targetIsAcp else { return false }
            let hasEndpoint = host.endpoints.contains { endpoint in
                (DSHURL.normalizedStoredAddress(endpoint) ?? endpoint) == normAddress
            }
            guard hasEndpoint else { return false }
            if let normTargetId,
               let hostId = InstanceIdentity.normalize(header: host.instanceId),
               hostId != normTargetId {
                // 仅当机器名也一致时才视为同机端口变动导致的 instanceId 更新，否则视为不同实例。
                let hostMachine = MachineNamePolicy.resolve(header: host.machineName)?.lowercased()
                return normTargetMachine != nil && hostMachine == normTargetMachine
            }
            return true
        }) {
            return matched.id
        }

        // 3) 存量无 instanceId 主机兼容回退：按同服务类型 + 机器名归并
        guard let normTargetMachine else { return nil }
        let sameMachineHosts = hosts.filter { host in
            host.isAcp == targetIsAcp
                && MachineNamePolicy.resolve(header: host.machineName)?.lowercased() == normTargetMachine
        }
        guard !sameMachineHosts.isEmpty else { return nil }

        if normTargetId != nil {
            // 目标已具备 instanceId，仅可归并到尚未记录 instanceId 的旧主机（不与已有不同 instanceId 的主机冲突）
            return sameMachineHosts.first { InstanceIdentity.normalize(header: $0.instanceId) == nil }?.id
        }

        // 目标无 instanceId（如老插件或 whoami 暂时失败）：若同机器已存在 ≥2 个不同 instanceId，宁可不猜
        let distinctIds = Set(sameMachineHosts.compactMap { InstanceIdentity.normalize(header: $0.instanceId) })
        guard distinctIds.count <= 1 else { return nil }
        return sameMachineHosts.first?.id
    }

    /// 免费版 1 台主机额度检查：
    /// 若目标归属于现有唯一主机（含 Relay↔Tailscale 同机换路及存量无 `instanceId` 主机），放行；
    /// 真正连向第 2 台主机或不同实例时拦截并弹 `.multiHost` 付费墙。
    public static func wouldExceedFreeHostLimit(
        hosts: [HostDescriptor],
        primaryHostId: String?,
        targetAddress: String,
        targetInstanceId: String?,
        targetMachineName: String?,
        targetIsAcp: Bool = false
    ) -> Bool {
        guard !hosts.isEmpty else { return false }
        if let matchedId = matchingHostId(
            in: hosts,
            targetAddress: targetAddress,
            targetInstanceId: targetInstanceId,
            targetMachineName: targetMachineName,
            targetIsAcp: targetIsAcp
        ) {
            return hosts.count >= 2 && matchedId != primaryHostId
        }
        return true
    }

    /// 身份握手后的 Pro 权益门禁判定结果（纯逻辑，可单测）。
    public enum ProGateDecision: Equatable, Sendable {
        case allow
        case abortNetworkError
        case requireAcpBridge
        case requireMultiHost
    }

    /// 结合身份握手可达性与主机注册表做 Pro 门禁判定：
    /// - `.unreachable`：直接返回 `.abortNetworkError`，**绝不触发任何付费墙**；
    /// - `.reachable`：按既有 Pro 规则校验 ACP 桥接与 1 台免费主机额度。
    public static func evaluateProGate(
        probe: DSHServiceIdentityProbe,
        hosts: [HostDescriptor],
        primaryHostId: String?,
        targetAddress: String,
        isPro: Bool,
        isDemoMode: Bool
    ) -> ProGateDecision {
        switch probe {
        case .unreachable:
            return .abortNetworkError
        case .reachable(let identity, _):
            guard !isDemoMode, !isPro else { return .allow }
            let targetIsAcp = isAcpService(
                serviceKind: identity.kind,
                instanceId: identity.instanceId,
                machine: identity.machineName
            )
            if targetIsAcp { return .requireAcpBridge }
            if wouldExceedFreeHostLimit(
                hosts: hosts,
                primaryHostId: primaryHostId,
                targetAddress: targetAddress,
                targetInstanceId: identity.instanceId,
                targetMachineName: identity.machineName,
                targetIsAcp: targetIsAcp
            ) {
                return .requireMultiHost
            }
            return .allow
        }
    }
}

/// Keychain / UserDefaults 中 `address → instanceId` 映射键的纯逻辑策略。
///
/// 背景（P1-3）：同一台 Mac 的 Tailscale 域名下常并存 DSH（`https://mac.ts.net`，默认 443）
/// 与 ACP 桥接（`https://mac.ts.net:8444`）。只按 host 做 key 会让两者互相覆盖 `instanceId`
/// 映射并错迁设备凭证。因此非默认端口必须进入 key，同时对单服务老数据的裸 host key 保持兼容。
public enum DSHVaultKeyPolicy {
    /// 区分非默认端口（以及 Relay roomId）的实例映射键：
    /// - `dsh-relay://relay.pobbot.com/roomA` → `relay.relay.pobbot.com.roomA`
    /// - `https://mac.ts.net` / `https://mac.ts.net:443` → `mac.ts.net`
    /// - `http://192.168.1.10:80` → `192.168.1.10`
    /// - `https://mac.ts.net:8444` → `mac.ts.net:8444`
    public static func instanceMapKey(for address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let host = url.host?.lowercased(), !host.isEmpty else {
            return trimmed.replacingOccurrences(of: "/", with: "_")
        }
        if DSHRelayURL.isRelayAddress(trimmed) {
            let room = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !room.isEmpty {
                return "relay.\(host).\(room.replacingOccurrences(of: "/", with: "_"))"
            }
        }
        if let port = url.port {
            let scheme = url.scheme?.lowercased()
            let isDefaultPort = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
            if !isDefaultPort {
                return "\(host):\(port)"
            }
        }
        return host
    }

    /// 旧版裸 host 键（不含端口，用于兼容单服务老数据读取）。
    public static func legacyHostKey(for address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let host = url.host?.lowercased(), !host.isEmpty else {
            return trimmed.replacingOccurrences(of: "/", with: "_")
        }
        if DSHRelayURL.isRelayAddress(trimmed) {
            let room = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !room.isEmpty {
                return "relay.\(host).\(room.replacingOccurrences(of: "/", with: "_"))"
            }
        }
        return host
    }

    /// 查 `address` 对应的 `instanceId`：
    /// 1. 优先命中精确 `instanceMapKey(for:)`；
    /// 2. 未命中且为非默认端口时，仅当该 host 在映射表里没有其他带端口条目时才回退老版裸 host key
    ///    （避免同一域名并存 DSH(:443) 与 ACP(:8444) 时跨服务串读）。
    public static func lookupInstanceId(for address: String, in map: [String: String]) -> String? {
        let key = instanceMapKey(for: address)
        if let exact = map[key] { return exact }
        let legacy = legacyHostKey(for: address)
        guard key != legacy else { return nil }
        // 若 map 中已有同 host 的其他带端口条目，或老 key 已被 default-port 服务占用且当前是不同端口，
        // 为防 DSH(:443) 与 ACP(:8444) 串槽，仅当旧 key 对应的不是不同协议端口冲突时才回退：
        // 规则：HTTPS 非默认端口（如 :8444）永不借用裸 HTTPS(:443) 槽位；
        // 私有局域网 IP（无 443 服务）若无其他端口条目则兼容读取旧版裸 IP key。
        let prefix = "\(legacy):"
        let hasOtherPortEntry = map.keys.contains { $0.hasPrefix(prefix) && $0 != key }
        guard !hasOtherPortEntry else { return nil }
        if let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
           url.scheme?.lowercased() == "https",
           let port = url.port, port != 443 {
            return nil
        }
        return map[legacy]
    }

    /// 写入 `address → instanceId`；返回更新后的字典及「是否允许迁移旧 host 槽凭证」标志。
    /// 只有默认端口或该 host 尚未存在其它端口条目时才允许迁移旧裸 host 槽凭证，防止把 DSH 凭证错迁到 ACP。
    public static func recordInstanceId(
        _ id: String,
        for address: String,
        in existing: [String: String]
    ) -> (updated: [String: String], shouldMigrateLegacyHostSlot: Bool) {
        let key = instanceMapKey(for: address)
        let legacy = legacyHostKey(for: address)
        var next = existing
        next[key] = id
        let isHttpsCustomPort: Bool = {
            guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
                  url.scheme?.lowercased() == "https",
                  let port = url.port, port != 443 else { return false }
            return true
        }()
        let hasSiblingOnSameHost = existing.keys.contains { existingKey in
            (existingKey == legacy || existingKey.hasPrefix("\(legacy):")) && existingKey != key
        }
        let shouldMigrate = !isHttpsCustomPort && !hasSiblingOnSameHost
        return (next, shouldMigrate)
    }

    /// 冷启动设备凭证映射恢复（兼容 1.2.7 升级 1.3.0 的同域名 ACP `:8444` 场景）：
    /// 优先用主机已记录的 `storedHostInstanceId` 补写端口级映射；若仍为空再用 `whoami` 探测到的 `probedInstanceId`。
    /// 绝不覆盖同域名其它端口（如 `:443` DSH）的映射。
    public static func recoverInstanceIdMapping(
        for address: String,
        storedHostInstanceId: String?,
        probedInstanceId: String?,
        in existing: [String: String]
    ) -> (instanceId: String?, updated: [String: String], shouldMigrateLegacyHostSlot: Bool) {
        if let hit = lookupInstanceId(for: address, in: existing) {
            return (hit, existing, false)
        }
        let candidate = InstanceIdentity.normalize(header: storedHostInstanceId)
            ?? InstanceIdentity.normalize(header: probedInstanceId)
        guard let candidate else {
            return (nil, existing, false)
        }
        let recorded = recordInstanceId(candidate, for: address, in: existing)
        return (candidate, recorded.updated, recorded.shouldMigrateLegacyHostSlot)
    }
}
