// RemoteMarkdownImage

import SwiftUI
import Security
import DSHKit
import VisionKit
import AVFoundation
import Observation
import PhotosUI
import UIKit
import Photos
import os
import AudioToolbox
import ImageIO
import UserNotifications


/// 消息 Markdown 渲染：交给 `MarkdownRenderer`（自包含，不依赖第三方）。
/// 远程 Markdown 图片（相对 cwd 的本地截图通过 `api/file` 读取）。
struct RemoteMarkdownImage: View {
    enum DisplayStyle: Equatable {
        /// 独立大图内联展示（独占行图片 / 图片链接）。
        case standard
        /// 紧凑圆角缩略图卡片（正文/列表混排多图链接时的底部画廊条）。
        case compactCard(size: CGFloat)
    }

    let url: URL
    var caption: String? = nil
    /// 同会话/同消息的全部图片（按顺序）：点开后可以左右翻。
    var allImageURLs: [URL] = []
    var style: DisplayStyle = .standard
    var isOnUserBubble: Bool = false
    @State private var image: UIImage?
    @State private var failed = false
    @State private var retryTick = 0
    @State private var showsPreview = false
    /// 视图消失后的延迟清理任务（5 秒内回来就取消）。
    @State private var clearTask: Task<Void, Never>?

    var body: some View {
        Group {
            switch style {
            case .standard:
                standardBody
            case .compactCard(let size):
                compactCardBody(size: size)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if image != nil {
                showsPreview = true
            } else if failed {
                failed = false
                retryTick &+= 1
            }
        }
        .fullScreenCover(isPresented: $showsPreview) {
            // 有点开上下文就带上整组图，支持左右翻页；否则退化成单张。
            let urls = allImageURLs.contains(url) ? allImageURLs : (allImageURLs.isEmpty ? [url] : allImageURLs + [url])
            let index = urls.firstIndex(of: url) ?? 0
            let entries = urls.map { target in
                FullscreenEntry(
                    id: ImageSourceKey.remote(target),
                    source: RemoteURLByteSource(url: target),
                    // 只有当前这张已经解码过，其余页进来再拉（避免一次解码十几张）。
                    preview: target == url ? image : nil
                )
            }
            FullscreenImageViewer(entries: entries, startIndex: index)
        }
        .task(id: "\(url.absoluteString)#\(retryTick)") {
            guard image == nil else { return }
            failed = false
            // 与附件图走同一条管线：缓存、降采样、并发去重都由 ImagePipeline 负责，
            // 这里只提供「怎么拿字节」。以前这条线自己缩到 640，导致全屏时是放大的缩略图。
            let source = RemoteURLByteSource(url: url)
            let loaded = await ImagePipeline.shared.image(
                source: source,
                tier: .thumbnail,
                maxPixel: CGFloat(ImageFetchPolicy.thumbnailMaxPixel)
            )
            if let loaded {
                image = loaded
            } else {
                failed = true
            }
        }
        .onAppear {
            // 重新出现在屏幕上：取消待执行的清理。
            clearTask?.cancel()
            clearTask = nil
        }
        .onDisappear {
            // 不立即清空：列表快速滑动时图片反复进出，立即清会一直看到占位图。
            // 5 秒足够覆盖「滑过去又滑回来」，也不会长期占着解码后的位图。
            clearTask?.cancel()
            clearTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                image = nil
            }
        }
    }

    @ViewBuilder
    private var standardBody: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if failed {
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise").foregroundStyle(.secondary)
                        Text(L10n.t("图片加载失败")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    }
                    Text(L10n.t("轻点重试")).font(.caption2).foregroundStyle(.tertiary)
                }
                .frame(width: 200, height: 76)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(Color(uiColor: .tertiarySystemFill))
                    ProgressView()
                }
                .frame(width: 200, height: 120)
            }
        }
        .frame(maxWidth: 280, maxHeight: 260)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            if image != nil, let caption, !caption.isEmpty {
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                    .padding(6)
            }
        }
    }

    @ViewBuilder
    private func compactCardBody(size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else if failed {
                    VStack(spacing: 4) {
                        Image(systemName: "photo")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text(L10n.t("重试"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .tertiarySystemFill))
                } else {
                    Color(uiColor: .tertiarySystemFill)
                    ProgressView()
                        .scaleEffect(0.75)
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isOnUserBubble ? Color.white.opacity(0.22) : Color.primary.opacity(0.08),
                        lineWidth: 0.5
                    )
            )

            if let caption, !caption.isEmpty {
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(isOnUserBubble ? Color.white.opacity(0.86) : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: size, alignment: .leading)
            }
        }
    }
}
