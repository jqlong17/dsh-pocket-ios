import Foundation

/// 主机注册表与端点归属的纯逻辑策略（无 UI / 持久化依赖，可单测）。
public enum HostRegistryPolicy {
    public struct HostDescriptor: Equatable, Sendable {
        public let id: String
        public let isAcp: Bool
        public let endpoints: [String]

        public init(id: String, isAcp: Bool, endpoints: [String]) {
            self.id = id
            self.isAcp = isAcp
            self.endpoints = endpoints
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
}
