import Foundation

/// 地址规范化与 WebSocket URL 构造（模块 01 / 用例 P01–P02）。
public enum DSHURL {
    private static let zeroWidthCharacters: Set<Character> = ["\u{200B}", "\u{200C}", "\u{200D}", "\u{FEFF}"]

    /// 规范化用户输入的服务器地址：去空白/零宽字符，`ws://`/`wss://` 映射到 `http://`/`https://`，缺协议头时补 `http://`。
    public static func normalizedBase(_ address: String) -> URL? {
        var cleaned = stripInvisibleAndWhitespace(address)
        guard !cleaned.isEmpty else { return nil }
        if DSHRelayURL.isRelayAddress(cleaned), let relayURL = URL(string: cleaned) {
            return relayURL
        }
        let lower = cleaned.lowercased()
        if lower.hasPrefix("\(DSHRelayConfig.canonicalScheme)://") {
            return URL(string: cleaned)
        }
        if lower.hasPrefix("wss://") {
            cleaned = "https://" + cleaned.dropFirst(6)
        } else if lower.hasPrefix("ws://") {
            cleaned = "http://" + cleaned.dropFirst(5)
        } else if lower.hasPrefix("https://") {
            cleaned = "https://" + cleaned.dropFirst(8)
        } else if lower.hasPrefix("http://") {
            cleaned = "http://" + cleaned.dropFirst(7)
        } else if !cleaned.contains("://") {
            cleaned = "http://" + cleaned
        } else {
            return nil
        }
        guard let components = URLComponents(string: cleaned),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty,
              let url = components.url else { return nil }
        return url
    }

    /// 规范化已保存或迁移来的历史地址：自动去空白、补 `http://`、`ws(s)://` 映射并剥离 query/fragment/末尾孤立 `/`。
    /// 无法解析成合法 http(s) 地址（包括空串、`"http://"` 等）时返回 `nil`。
    public static func normalizedStoredAddress(_ address: String?) -> String? {
        guard let address else { return nil }
        let cleaned = stripInvisibleAndWhitespace(address)
        if DSHRelayURL.isRelayAddress(cleaned), let relayURL = URL(string: cleaned) {
            return relayURL.absoluteString
        }
        guard let url = normalizedBase(cleaned) else { return nil }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host, !host.isEmpty else { return nil }
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        if components.path == "/" {
            components.path = ""
        }
        guard components.path.isEmpty, let normalized = components.string else { return nil }
        return normalized
    }

    /// 构造 WebSocket URL；path 不带前导斜杠时自动补上（历史 bug：缺 `/` 导致 URLComponents.url 返回 nil）。
    public static func webSocketURL(from base: URL, path: String) -> URL? {
        guard let baseHost = base.host, !baseHost.isEmpty,
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        switch components.scheme?.lowercased() {
        case "https": components.scheme = "wss"
        case "http": components.scheme = "ws"
        default: break
        }
        let normalizedPath = path.hasPrefix("/") ? path : "/" + path
        components.path = normalizedPath
        components.query = nil
        components.fragment = nil
        return components.url
    }

    /// 去掉 query 与 fragment 的地址，用于保存和比较；扫码地址里的配对 token 不会留在这里。
    public static func baseAddress(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.host ?? ""
        }
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        return components.string ?? (url.host ?? "")
    }

    /// 写日志用的地址。查询串和片段一律不写，避免把 token 带进日志和诊断文件。
    public static func redacted(_ url: URL) -> String {
        let hadSecrets = URLComponents(url: url, resolvingAgainstBaseURL: false)
            .map { $0.query != nil || $0.fragment != nil } ?? false
        let base = baseAddress(url)
        return hadSecrets ? base + "（参数已省略）" : base
    }

    /// 同上，但输入是可能带参数、甚至无法解析的原始字符串。
    public static func redactedAddress(_ raw: String) -> String {
        guard let url = URL(string: raw), let host = url.host, !host.isEmpty else {
            return "（地址无法解析）"
        }
        return redacted(url)
    }

    /// 安全脱敏展示「非法地址原文」：保留足够排查信息，绝不泄露 query/fragment 中的 token 或 user:pass 凭据。
    public static func redactedInvalidAddress(_ raw: String) -> String {
        let stripped = stripInvisibleAndWhitespace(raw)
        guard !stripped.isEmpty else { return "<空>" }

        var sanitized = stripped
        var hadSecrets = false
        if let hashIdx = sanitized.firstIndex(of: "#") {
            sanitized = String(sanitized[..<hashIdx])
            hadSecrets = true
        }
        if let queryIdx = sanitized.firstIndex(of: "?") {
            sanitized = String(sanitized[..<queryIdx])
            hadSecrets = true
        }

        // 脱敏 scheme://user:pass@host 中的凭据段
        if let schemeRange = sanitized.range(of: "://") {
            let afterScheme = sanitized[schemeRange.upperBound...]
            let authorityEnd = afterScheme.firstIndex(of: "/") ?? afterScheme.endIndex
            let authority = afterScheme[..<authorityEnd]
            if let atIdx = authority.lastIndex(of: "@") {
                let prefix = sanitized[..<schemeRange.upperBound]
                let hostAndRest = sanitized[sanitized.index(after: atIdx)...]
                sanitized = "\(prefix)***@\(hostAndRest)"
            }
        }

        sanitized = sanitized
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if sanitized.isEmpty {
            return hadSecrets ? "（参数已省略）" : "<空>"
        }
        let limit = 64
        if sanitized.count > limit {
            sanitized = String(sanitized.prefix(limit)) + "…"
        }
        return hadSecrets ? sanitized + "（参数已省略）" : sanitized
    }

    private static func stripInvisibleAndWhitespace(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{200C}", with: "")
            .replacingOccurrences(of: "\u{200D}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
