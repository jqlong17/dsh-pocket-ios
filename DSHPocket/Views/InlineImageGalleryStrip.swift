// InlineImageGalleryStrip
//
// 当消息正文或列表项里混排了指向图片的 Markdown 链接 `[label](dest)` 时，
// 保持原文字排版完整不被打断，同时在消息底部补充一条清爽克制的横向缩略图画廊条，
// 复用 RemoteMarkdownImage 与 ImagePipeline 缓存，点按即可全屏看图与保存。

import SwiftUI
import DSHKit

struct InlineImageGalleryItem: Identifiable, Equatable {
    let id: String
    let url: URL
    let label: String
}

struct InlineImageGalleryStrip: View {
    let items: [InlineImageGalleryItem]
    let allImageURLs: [URL]
    var isOnUserBubble: Bool = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    RemoteMarkdownImage(
                        url: item.url,
                        caption: item.label,
                        allImageURLs: allImageURLs,
                        style: .compactCard(size: 92),
                        isOnUserBubble: isOnUserBubble
                    )
                    .accessibilityIdentifier("inline-image-card-\(index)")
                }
            }
            .padding(.vertical, 2)
        }
        .accessibilityIdentifier("inline-image-gallery")
    }
}
