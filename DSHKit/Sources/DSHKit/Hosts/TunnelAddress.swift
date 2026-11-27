// TunnelAddress

import Foundation

/// 连接地址是否固定（纯逻辑，可单测）。
///
/// 背景（Issue #2，2026-11-24 用户反馈）：quick tunnel 的 `*.trycloudflare.com` 每次重启都变，
/// 手机上保存的地址随之失效。命名隧道（named）的地址由配置的域名决定，不随进程变化。
public enum TunnelAddress {
    /// 命名隧道 → 固定地址；quick 或配置不全 → nil（调用方继续用解析日志的旧逻辑）。
    public static func fixedHostname(mode: String?, hostname: String?) -> String? {
        guard mode?.lowercased() == "named" else { return nil }
        guard let host = normalizedHostname(hostname) else { return nil }
        return "https://\(host)"
    }

    /// 只接受裸域名：不允许 scheme 与路径（避免把 URL 写进配置）。
    public static func normalizedHostname(_ hostname: String?) -> String? {
        guard let raw = hostname?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.contains("://") || raw.contains("/") { return nil }
        return raw
    }
}
