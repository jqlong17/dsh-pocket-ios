import Foundation

/// 连接地址所属的通道类型。
///
/// 与 `DSHEndpointKind` 的区别：那个只回答「局域网 / 公网 / 自定义」（用于去重配额），
/// 这个回答「这条路的地址会不会自己变」——它决定 5xx 该解释成「地址失效」还是「上游没响应」。
public enum ConnectRoute: String, Equatable, Sendable {
    case lan
    /// Tailscale：`*.ts.net` 或 100.64/10 的 CGNAT 地址。地址固定，不会自己变。
    case tailscale
    /// Cloudflare quick tunnel：`*.trycloudflare.com`。**重启就换地址**。
    case cloudflare
    /// PobBot E2EE WebSocket Relay：`dsh-relay://<host>/<room_id>`。
    case relay
    /// 自有域名 / 反代。地址由用户掌握，通常不变。
    case otherPublic
    case unknown
}

/// 连接失败的状态码该怎么解释。
///
/// 为什么单独一层：502 只说明「网关收到了无效的上游响应」，
/// 跟「地址是否还有效」是两件事。把 502 一律当「公网地址变了」会让用户
/// 在 Tailscale / 局域网下被引导去重新扫码——而那条路根本没有变。
public enum DSHConnectFailurePolicy {
    /// 公网隧道下线的状态码（Cloudflare quick tunnel 重启后常见）。
    public static let tunnelDownStatusCodes: Set<Int> = [502, 503, 504, 520, 521, 522, 523, 524, 530]

    /// 地址属于哪条通道。无法解析时返回 `.unknown`，调用方按「不确定」处理。
    public static func route(of address: String?) -> ConnectRoute {
        guard let raw = address?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .unknown
        }
        let url = URL(string: raw) ?? URL(string: "http://\(raw)")
        guard let url, let host = url.host?.lowercased(), !host.isEmpty else { return .unknown }

        if url.scheme?.lowercased() == DSHRelayConfig.canonicalScheme { return .relay }
        if host == "localhost" || host.hasSuffix(".local") { return .lan }
        if host.hasSuffix(".trycloudflare.com") { return .cloudflare }
        if host.hasSuffix(".ts.net") { return .tailscale }

        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            let a = parts[0], b = parts[1]
            // Tailscale 的 100.64.0.0/10（CGNAT 段）
            if a == 100 && (64...127).contains(b) { return .tailscale }
            if a == 127 || a == 10 || (a == 192 && b == 168) || (a == 172 && (16...31).contains(b)) {
                return .lan
            }
        }
        if url.scheme == "http" || url.scheme == "https" { return .otherPublic }
        return .unknown
    }

    public static func isTunnelDownStatus(_ code: Int) -> Bool {
        tunnelDownStatusCodes.contains(code)
    }

    /// 这个 5xx 是否真的意味着「地址已经不能用了」。
    ///
    /// 只有 Cloudflare quick tunnel 满足：它的地址随隧道重启而变。
    /// 局域网 / Tailscale / 自有域名返回 502，几乎都是上游（DSH）没起来，
    /// 地址本身仍然有效——这时让用户重新扫码是纯粹的误导。
    public static func isAddressStale(status: Int, address: String?) -> Bool {
        guard isTunnelDownStatus(status) else { return false }
        return route(of: address) == .cloudflare
    }
}
