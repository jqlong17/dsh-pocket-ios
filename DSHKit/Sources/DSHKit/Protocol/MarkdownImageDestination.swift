// MarkdownImageDestination
//
// Markdown 图片地址规范化与 URL 构造单一真源：
// 所有解析入口（MarkdownSegments / MarkdownBlockParser / MessageRow 精简模式 / ConnectionModel.markdownImageURL）
// 一律复用这里，彻底杜绝「一处剥了尖括号、另一处没剥导致 /api/file 404」的历史分叉。

import Foundation

public enum MarkdownImageDestination {
    /// 剥离首尾空白与 CommonMark 尖括号（如 `</tmp/a b.png>` → `/tmp/a b.png`）。
    public static func unwrap(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("<"), value.hasSuffix(">"), value.count >= 2 {
            value = String(value.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }

    /// 把 Markdown 图片目标地址解析为可加载的 URL：
    /// - `http://` / `https://` 直接返回远程 URL；
    /// - `file://` / 绝对路径 / 相对 `cwd` 路径统一拼成 `<serverURL>/api/file?path=<absolute>`。
    public static func resolveURL(destination: String, serverURL: URL?, cwd: String?) -> URL? {
        let cleaned = unwrap(destination)
        guard !cleaned.isEmpty else { return nil }

        if let url = URL(string: cleaned),
           let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            return url
        }

        guard let base = serverURL else { return nil }
        var raw = cleaned.removingPercentEncoding ?? cleaned
        if raw.hasPrefix("file://") {
            raw = String(raw.dropFirst("file://".count))
        } else if raw.hasPrefix("file:") {
            raw = String(raw.dropFirst("file:".count))
        }
        raw = unwrap(raw)
        guard !raw.isEmpty else { return nil }

        let absolute: String
        if raw.hasPrefix("/") {
            absolute = raw
        } else if let cwd, cwd.hasPrefix("/") {
            absolute = URL(fileURLWithPath: cwd).appendingPathComponent(raw).standardized.path
        } else {
            return nil
        }

        var components = URLComponents(url: base.appending(path: "api/file"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "path", value: absolute)]
        return components?.url
    }
}
