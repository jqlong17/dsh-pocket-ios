import Foundation

/// 手动跟随 HTTP 重定向（最多 maxRedirects 跳），两种 transport 行为统一。
///
/// 为什么不用 URLSession 自带的重定向：中继连接走 `DSHRelayHTTPTransport`，
/// 它把原始响应交回客户端，不会跟随 3xx。而 DSH 的 `/api/file` **第一次请求必然 302**
/// 到 `?path=...&v=<文件版本>`（带 v 的 URL 才返回文件内容；见
/// deepseek-harness packages/api/session-controller/src/media-references.ts）。
///
/// 只跟随有 Location 的 3xx；Location 可以是相对地址（`?path=..&v=..`）。
public func dshFetchFollowingRedirects(
    url: URL,
    transport: any DSHHTTPTransport,
    timeout: TimeInterval = 20,
    maxRedirects: Int = 5
) async throws -> (Data, HTTPURLResponse) {
    var current = url
    for _ in 0...maxRedirects {
        var request = URLRequest(url: current)
        request.timeoutInterval = timeout
        let (data, response) = try await transport.data(for: request)
        if (300..<400).contains(response.statusCode),
           let location = response.value(forHTTPHeaderField: "Location"),
           let next = URL(string: location, relativeTo: current)?.absoluteURL {
            current = next
            continue
        }
        return (data, response)
    }
    throw URLError(.httpTooManyRedirects)
}
