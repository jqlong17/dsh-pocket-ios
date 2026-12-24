// MarkdownImageDestination
//
// Markdown 图片地址规范化与 URL 构造单一真源：
// 所有解析入口（MarkdownSegments / MarkdownBlockParser / MarkdownImageLinks / MessageRow / ConnectionModel.markdownImageURL）
// 一律复用这里，彻底杜绝「一处剥了尖括号、另一处没剥导致 /api/file 404」的历史分叉。

import Foundation

public enum MarkdownImageDestination {
    /// 支持内联渲染与看图的图片扩展名白名单（小写）。
    public static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "bmp", "avif"
    ]

    /// 剥离首尾空白与 CommonMark 尖括号（如 `</tmp/a b.png>` → `/tmp/a b.png`）。
    public static func unwrap(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("<"), value.hasSuffix(">"), value.count >= 2 {
            value = String(value.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }

    /// 判断目标地址是否指向受支持的图片文件（先剥尖括号、query/fragment 与 percent-encoding）。
    public static func isImageDestination(_ raw: String) -> Bool {
        let cleaned = unwrap(raw)
        guard !cleaned.isEmpty else { return false }

        // 已解析的 /api/file?path=... 链接：按 path 查询参数判定。
        if let web = webURL(from: cleaned),
           let components = URLComponents(url: web, resolvingAgainstBaseURL: false),
           components.path == "/api/file" || components.path.hasSuffix("/api/file"),
           let pathParam = components.queryItems?.first(where: { $0.name == "path" })?.value,
           !pathParam.isEmpty {
            return hasSupportedImageExtension(pathParam)
        }

        return hasSupportedImageExtension(cleaned)
    }

    /// 从 `file://` 或绝对路径提取本地文件路径（已剥离 `#L...` 锚点并做 percent-decoding）。
    public static func localFilePath(from destination: String) -> String? {
        let cleaned = unwrap(destination)
        guard !cleaned.isEmpty else { return nil }
        if webURL(from: cleaned) != nil { return nil }
        guard let raw = extractRawLocalPath(from: cleaned), raw.hasPrefix("/") else {
            return nil
        }
        return raw
    }

    /// 把 Markdown 图片目标地址解析为可加载的 URL（含演示模式网络隔离）：
    /// - 演示模式（`isDemoMode == true`）严禁拼接 `serverURL` 向真实主机发起网络请求，
    ///   仅允许加载已存在的本地演示沙盒文件；
    /// - 非演示模式走标准 `resolveURL(destination:serverURL:cwd:)`。
    public static func resolveURL(
        destination: String,
        serverURL: URL?,
        cwd: String?,
        isDemoMode: Bool,
        localFileExists: (String) -> Bool = { _ in false }
    ) -> URL? {
        if isDemoMode {
            guard let localPath = localFilePath(from: destination), localFileExists(localPath) else {
                return nil
            }
            return URL(fileURLWithPath: localPath)
        }
        return resolveURL(destination: destination, serverURL: serverURL, cwd: cwd)
    }

    /// 把 Markdown 图片目标地址解析为可加载的 URL：
    /// - `http://` / `https://` 直接返回远程 URL；
    /// - `file://` / `~/` / 绝对路径 / 相对 `cwd` 路径统一拼成 `<serverURL>/api/file?path=<path>`。
    public static func resolveURL(destination: String, serverURL: URL?, cwd: String?) -> URL? {
        let cleaned = unwrap(destination)
        guard !cleaned.isEmpty else { return nil }

        if let web = webURL(from: cleaned) {
            return web
        }

        guard let base = serverURL else { return nil }
        guard let raw = extractRawLocalPath(from: cleaned), !raw.isEmpty else { return nil }

        let targetPath: String
        if raw.hasPrefix("~/") || raw == "~" {
            // 透传给服务端 `/api/file?path=~/...`（pocket-server.js 负责 `~` 展开）。
            targetPath = raw
        } else if raw.hasPrefix("/") {
            targetPath = raw
        } else if let cwd, cwd.hasPrefix("/") {
            targetPath = URL(fileURLWithPath: cwd).appendingPathComponent(raw).standardized.path
        } else if let cwd, cwd.hasPrefix("~/") {
            let trimmedCwd = cwd.hasSuffix("/") ? String(cwd.dropLast()) : cwd
            let trimmedRel = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
            targetPath = "\(trimmedCwd)/\(trimmedRel)"
        } else {
            return nil
        }

        var components = URLComponents(url: base.appending(path: "api/file"), resolvingAgainstBaseURL: false)
        // 对 query 值中的 `+` 显式编码，防止 Node.js `URLSearchParams` 把 `+` 还原成空格。
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=#")
        let encodedPath = targetPath.addingPercentEncoding(withAllowedCharacters: allowed) ?? targetPath
        components?.percentEncodedQueryItems = [URLQueryItem(name: "path", value: encodedPath)]
        return components?.url
    }

    // MARK: - Helpers

    private static func webURL(from cleaned: String) -> URL? {
        let lower = cleaned.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return nil }
        if let url = URL(string: cleaned),
           let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
           let host = url.host, !host.isEmpty {
            return url
        }
        if let encoded = cleaned.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
           let url = URL(string: encoded),
           let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
           let host = url.host, !host.isEmpty {
            return url
        }
        return nil
    }

    private static func hasSupportedImageExtension(_ value: String) -> Bool {
        let stripped = stripQueryAndFragment(value)
        let decoded = (stripped.removingPercentEncoding ?? stripped)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty else { return false }

        let lastSegment = decoded
            .split(whereSeparator: { $0 == "/" || $0 == "\\" })
            .last
            .map(String.init) ?? decoded
        guard let dot = lastSegment.lastIndex(of: "."), dot > lastSegment.startIndex else {
            return false
        }
        let ext = String(lastSegment[lastSegment.index(after: dot)...]).lowercased()
        return supportedImageExtensions.contains(ext)
    }

    private static func stripQueryAndFragment(_ value: String) -> String {
        if let cut = value.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            return String(value[..<cut])
        }
        return value
    }

    private static func extractRawLocalPath(from cleaned: String) -> String? {
        var raw = cleaned
        var hadFileScheme = false
        if raw.lowercased().hasPrefix("file://localhost/") {
            raw = String(raw.dropFirst("file://localhost".count))
            hadFileScheme = true
        } else if raw.lowercased().hasPrefix("file://") {
            raw = String(raw.dropFirst("file://".count))
            hadFileScheme = true
        } else if raw.lowercased().hasPrefix("file:") {
            raw = String(raw.dropFirst("file:".count))
            hadFileScheme = true
        }

        // 先剥 fragment / query，再做 percent-decoding：保留文件名中的 `%23` (#)，同时清理 `#L12` 行号锚点。
        if hadFileScheme {
            raw = stripQueryAndFragment(raw)
        } else {
            raw = stripTrailingLineAnchor(raw)
        }

        raw = (raw.removingPercentEncoding ?? raw)
        raw = unwrap(raw)
        return raw.isEmpty ? nil : raw
    }

    /// 对裸路径剥离常见行号或锚点（如 `/tmp/a.png#L12`、`~/a.jpg#L1-L5`）。
    private static func stripTrailingLineAnchor(_ value: String) -> String {
        guard let hash = value.lastIndex(of: "#") else { return value }
        if let lastSlash = value.lastIndex(of: "/"), hash < lastSlash {
            return value
        }
        let before = String(value[..<hash])
        let after = String(value[value.index(after: hash)...])
        let isLineAnchor = after.hasPrefix("L") && after.dropFirst().first?.isNumber == true
        if isLineAnchor || hasSupportedImageExtension(before) {
            return before
        }
        return value
    }
}
