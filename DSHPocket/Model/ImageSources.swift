// 图片来源实现

import Foundation
import os
import DSHKit

let imageLog = Logger(subsystem: "com.ruska.dsh-pocket-ios", category: "image")

/// 附件来源：走 `session/attachment` RPC，支持服务端按 `maxPixel` 协商尺寸。
///
/// 与 `RemoteURLByteSource` 的区别只在这里——拿到字节之后的缓存、降采样、
/// 分层（thumbnail / full）完全共用 `ImagePipeline`。
struct AttachmentByteSource: ImageByteSource {
    let attachmentId: String
    let sessionId: String
    let requestJSON: [String: Any]
    /// 附件字节大小（用于判断是否懒加载高清）；0 表示未知。
    let knownBytes: Int
    /// RPC 客户端。用闭包而不是具体类型，避免让协议依赖 DSHClient。
    let rpc: @Sendable (String, [String: Any]) async throws -> [String: Any]

    var cacheKey: String { ImageSourceKey.attachment(attachmentId) }

    func data(maxPixel: Int) async throws -> Data {
        let started = Date()
        let payload = ImageFetchPolicy.requestArgs(sessionId: sessionId,
                                                  attachment: requestJSON,
                                                  maxPixel: maxPixel)
        let value = try await rpc("session/attachment", ["request": payload])
        let rpcMs = Int(Date().timeIntervalSince(started) * 1000)
        guard let base64 = value["data"] as? String,
              let data = Data(base64Encoded: base64) else {
            throw ImageSourceError.empty
        }
        let decodeMs = Int(Date().timeIntervalSince(started) * 1000) - rpcMs
        // 附件线是 RPC + base64：传输体积比原文件大 33%，两端各做一次编解码。
        // 这里分开记，用来和 Markdown 线（纯二进制 GET）对比。
        imageLog.info("attachment fetch id=\(attachmentId, privacy: .public) maxPixel=\(maxPixel) rpc=\(rpcMs)ms base64=\(decodeMs)ms bytes=\(data.count)")
        return data
    }
}

/// 远程 URL 来源：Markdown 内嵌图、以及任何 HTTP 图片。
///
/// `maxPixel` 会被忽略——服务端不支持尺寸协商，拿到什么就是什么；
/// 缩放发生在客户端解码阶段（`ImageMemory.thumbnail` 的 maxPixelSize）。
struct RemoteURLByteSource: ImageByteSource {
    let url: URL

    var cacheKey: String { ImageSourceKey.remote(url) }

    func data(maxPixel: Int) async throws -> Data {
        let started = Date()
        let (data, response) = try await fetchFileFollowingRedirects(url)
        if !(200..<300).contains(response.statusCode) {
            throw ImageSourceError.badStatus(response.statusCode)
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        imageLog.info("remote fetch url=\(url.lastPathComponent, privacy: .public) maxPixel=\(maxPixel) http=\(ms)ms bytes=\(data.count)")
        return data
    }
}

/// 读电脑上的文件（`api/file`）：按连接方式选 transport，并**手动跟随 302**。
/// DSH 的 /api/file 第一次请求必然 302 到 `?path=…&v=<版本>`；URLSession 会自动跟，
/// 中继 transport 不会。两条链路都走这里就一致了。
func fetchFileFollowingRedirects(_ url: URL, timeout: TimeInterval = 20) async throws -> (Data, HTTPURLResponse) {
    try await dshFetchFollowingRedirects(url: url, transport: httpTransport(for: url), timeout: timeout)
}

/// 按 URL 选 HTTP transport：`dsh-relay://` 是自定义 scheme，`URLSession.shared` 认不出
/// （URLError.unsupportedURL）——中继连接下的图片/文件只能用 `DSHRelayHTTPTransport`。
///
/// 中继内容 URL 形如 `dsh-relay://<host>/<roomId>/api/file?...`，canonical address 是去掉
/// 后面路径的 `dsh-relay://<host>/<roomId>`。
func httpTransport(for url: URL) -> any DSHHTTPTransport {
    if let canonical = DSHRelayURL.canonicalAddress(fromContentURL: url),
       let session = RelayConnectionManager.shared.session(for: canonical) {
        return DSHRelayHTTPTransport(session: session)
    }
    return DSHURLSessionHTTPTransport()
}

enum ImageSourceError: Error, Equatable {
    case empty
    case badStatus(Int)
}
