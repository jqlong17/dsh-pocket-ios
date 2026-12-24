import Foundation

/// 对话消息里指向**本地 Markdown 文件**的链接：识别 + 解析成可预览的绝对路径。
///
/// 背景（2026-12-24 用户反馈）：助手回复里给了 `[docs/future/x.md](/Users/me/proj/docs/future/x.md)`
/// 这样的链接，点开只会弹「复制链接」。文件其实就在电脑上，应该直接预览。
///
/// Markdown 链接里常见的写法有三种：`/abs/path.md`（无 scheme）、`file:///abs/path.md`、
/// 相对会话 cwd 的 `docs/x.md`。这里只做「是不是可预览的 md 文件」的判断与路径归一化，
/// 不发网络请求（读取由 App 走 `api/file`）。
public enum MarkdownFileLink {
    /// 可预览的扩展名（小写）。先只做 Markdown，其他类型以后再加。
    public static let previewableExtensions: Set<String> = ["md", "markdown", "mdx"]

    /// 如果是可预览的本地 Markdown 文件链接，返回**绝对路径**（已解码百分比、已规范化 `..`）。
    ///
    /// - Parameters:
    ///   - url: 消息里链接的 URL（可能是无 scheme 的绝对路径、`file://`、或相对路径）。
    ///   - cwd: 会话的工作目录；相对路径需要它才能变成绝对路径。
    public static func previewPath(for url: URL, cwd: String? = nil) -> String? {
        let scheme = url.scheme?.lowercased()
        guard scheme == nil || scheme == "file" else { return nil }

        var path = url.path
        if path.isEmpty { path = url.absoluteString.removingPercentEncoding ?? url.absoluteString }
        guard !path.isEmpty else { return nil }

        let ext = (path as NSString).pathExtension.lowercased()
        guard previewableExtensions.contains(ext) else { return nil }

        if path.hasPrefix("/") {
            return (path as NSString).standardizingPath
        }
        guard let cwd, cwd.hasPrefix("/") else { return nil }
        return ((cwd as NSString).appendingPathComponent(path) as NSString).standardizingPath
    }

    /// 预览标题用的文件名。
    public static func displayName(for path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }
}
