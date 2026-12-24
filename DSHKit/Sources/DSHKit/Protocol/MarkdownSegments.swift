import Foundation

/// 把「一条消息里的 Markdown」切成文本段与图片段。
///
/// 为什么要下沉到这里：这是纯字符串处理，App 层没有单测 target，
/// 放在视图/模型里等于无法测试（spec/12：判断可测、IO 隔离）。
/// 独立成行的 `![说明](地址)` 与指向图片的独立链接 `[名称](图片地址)` 均按图片段内联渲染；
/// 行内/列表混排的图片链接保留在文本段内，同时交由外层画廊条补充缩略图预览。
public enum MarkdownSegment: Equatable, Sendable {
    case text(String)
    case image(URL, caption: String?)
}

public enum MarkdownSegments {
    /// - Parameters:
    ///   - markdown: 原始 Markdown。
    ///   - resolve: 把图片地址变成可加载 URL 的解析器（相对路径需要会话 cwd，属于调用方知识）。
    public static func split(_ markdown: String,
                             resolve: (String) -> URL?) -> [MarkdownSegment] {
        guard markdown.contains("](") else { return [.text(markdown)] }
        var segments: [MarkdownSegment] = []
        var buffer: [String] = []
        var activeFence: String? = nil

        func flushText() {
            let joined = buffer.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                segments.append(.text(joined))
            }
            buffer.removeAll()
        }

        for line in markdown.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let marker = String(trimmed.prefix(3))
                if activeFence == nil {
                    activeFence = marker
                } else if activeFence == marker {
                    activeFence = nil
                }
                buffer.append(line)
                continue
            }
            if activeFence != nil {
                buffer.append(line)
                continue
            }

            if let image = MarkdownImageLinks.standaloneStandardImage(in: trimmed)
                ?? MarkdownImageLinks.standaloneImageLink(in: trimmed),
               let url = resolve(image.destination) {
                flushText()
                segments.append(.image(url, caption: image.label.isEmpty ? nil : image.label))
                continue
            }
            buffer.append(line)
        }
        flushText()
        return segments.isEmpty ? [.text(markdown)] : segments
    }
}
