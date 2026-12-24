// FullscreenImageViewer
//
// 全屏图片查看器：原生 UIScrollView 双指捏合缩放 + 放大平移 + 双击缩放 +
// 翻页自动复位 + 下滑关闭 + 失败点击重试 + 邻近页内存窗口 + 相册保存/分享。

import SwiftUI
import DSHKit
import UIKit
import Photos

struct FullscreenImageViewer: View {
    @State private var entries: [FullscreenEntry]
    @State private var index: Int
    /// 仅保留当前页 ±2 的高清图，超出窗口自动释放（回看走 ImagePipeline 有界 NSCache）。
    @State private var loaded: [String: UIImage] = [:]
    @State private var loadingIds: Set<String> = []
    @State private var failedIds: Set<String> = []
    @State private var isZoomed = false
    @State private var resetZoomTick = 0
    @State private var dismissDragOffset: CGFloat = 0
    @Environment(\.dismiss) private var dismiss
    @State private var toast: String?

    /// 纯本地图（草稿图预览等）：单张，不翻页。
    init(image: UIImage) {
        let entry = FullscreenEntry(id: "local", source: nil, preview: image)
        _entries = State(initialValue: [entry])
        _index = State(initialValue: 0)
    }

    /// 单张附件（有 ref 时按需拉高清）。
    init(ref: PocketImageRef, model: ConnectionModel, startingWith preview: UIImage) {
        let source = AttachmentByteSource(
            attachmentId: ref.attachmentId,
            sessionId: model.sessionStore.selected?.sessionId ?? "",
            requestJSON: ref.requestJSON,
            knownBytes: ref.bytes,
            rpc: { [weak model] method, args in
                guard let model else { throw ConnectionError.invalidURL("") }
                return try await model.rpcClient.rpcAdapted(method, args: args)
            }
        )
        let entry = FullscreenEntry(id: ImageSourceKey.attachment(ref.attachmentId),
                                    source: source, preview: preview)
        _entries = State(initialValue: [entry])
        _index = State(initialValue: 0)
    }

    /// 多张图翻页。`startIndex` 是点开的那一张。
    init(entries: [FullscreenEntry], startIndex: Int) {
        _entries = State(initialValue: entries)
        _index = State(initialValue: min(max(startIndex, 0), max(entries.count - 1, 0)))
    }

    private var currentImage: UIImage? {
        guard entries.indices.contains(index) else { return nil }
        let entry = entries[index]
        return loaded[entry.id] ?? entry.preview
    }

    private var fullMaxPixel: CGFloat {
        let screen = UIScreen.main.bounds
        let longSide = Int(max(screen.width, screen.height) * UIScreen.main.scale)
        return CGFloat(ImageFetchPolicy.fullMaxPixel(screenLongSide: longSide))
    }

    private var backdropOpacity: Double {
        let progress = min(max(abs(dismissDragOffset) / 280, 0), 0.75)
        return 1.0 - progress
    }

    var body: some View {
        ZStack {
            Color.black.opacity(backdropOpacity).ignoresSafeArea()
            TabView(selection: $index) {
                // 使用 offset 作为唯一 ID，避免同会话重复引用同一图片 URL 时 TabView 串页。
                ForEach(Array(entries.enumerated()), id: \.offset) { pageIndex, entry in
                    pageView(for: entry, pageIndex: pageIndex)
                        .tag(pageIndex)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: entries.count > 1 ? .automatic : .never))
            .indexViewStyle(.page(backgroundDisplayMode: .interactive))
            .ignoresSafeArea()
            .offset(y: dismissDragOffset)
            .simultaneousGesture(dismissDragGesture)
        }
        .overlay(alignment: .top) { topBar.opacity(backdropOpacity) }
        .overlay(alignment: .bottom) { bottomBar }
        .onChange(of: index) { _, _ in
            isZoomed = false
            resetZoomTick &+= 1
            pruneDistantLoadedImages()
        }
        .task(id: index) { await loadFullForCurrentPage() }
        .accessibilityIdentifier("fullscreen-image-viewer")
    }

    private var dismissDragGesture: some Gesture {
        DragGesture(minimumDistance: 20, coordinateSpace: .local)
            .onChanged { value in
                guard !isZoomed else { return }
                let vertical = value.translation.height
                let horizontal = abs(value.translation.width)
                guard vertical > 0, vertical > horizontal * 1.4 else { return }
                dismissDragOffset = vertical
            }
            .onEnded { value in
                guard !isZoomed else {
                    dismissDragOffset = 0
                    return
                }
                if dismissDragOffset > 110 || value.predictedEndTranslation.height > 220 {
                    dismiss()
                } else {
                    withAnimation(.snappy(duration: 0.22)) {
                        dismissDragOffset = 0
                    }
                }
            }
    }

    private func pageView(for entry: FullscreenEntry, pageIndex: Int) -> some View {
        ZStack {
            if let shown = loaded[entry.id] ?? entry.preview {
                ZoomableImageView(
                    image: shown,
                    resetToken: resetZoomTick,
                    onZoomStateChanged: { zoomed in
                        if pageIndex == index { isZoomed = zoomed }
                    }
                )
                .ignoresSafeArea()
            } else if loadingIds.contains(entry.id) {
                ProgressView().tint(.white)
            } else {
                Button {
                    Task { await loadFull(at: pageIndex, showFailureToast: true, forceReload: true) }
                } label: {
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.clockwise.circle")
                            .font(.largeTitle)
                            .foregroundStyle(.white.opacity(0.8))
                        Text(L10n.t("图片加载失败"))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white.opacity(0.85))
                        Text(L10n.t("轻点重试"))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .padding(20)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("fullscreen-retry-button")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button { dismiss() } label: { circleIcon("xmark") }
                .accessibilityLabel(L10n.t("关闭"))
                .accessibilityIdentifier("fullscreen-close-button")
            Spacer()
            if entries.count > 1 {
                Text("\(index + 1) / \(entries.count)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .monospacedDigit()
                    .accessibilityIdentifier("fullscreen-page-indicator")
            }
            Spacer()
            if let image = currentImage {
                ShareLink(item: Image(uiImage: image),
                          preview: SharePreview(L10n.t("图片"), image: Image(uiImage: image))) {
                    circleIcon("square.and.arrow.up")
                }
                .accessibilityLabel(L10n.t("分享"))
                Button { saveToAlbum() } label: { circleIcon("square.and.arrow.down") }
                    .accessibilityLabel(L10n.t("保存到相册"))
                    .accessibilityIdentifier("fullscreen-save-button")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    @ViewBuilder
    private var bottomBar: some View {
        if let toast {
            Text(toast)
                .font(.footnote)
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.black.opacity(0.65), in: Capsule())
                .padding(.bottom, 24)
        }
    }

    private func pruneDistantLoadedImages() {
        let lower = max(0, index - 2)
        let upper = min(entries.count - 1, index + 2)
        guard lower <= upper else { return }
        let keepIds = Set(entries[lower...upper].map(\.id))
        loaded = loaded.filter { keepIds.contains($0.key) }
    }

    private func loadFullForCurrentPage() async {
        let targets = [index - 1, index, index + 1].filter { entries.indices.contains($0) }
        await withTaskGroup(of: Void.self) { group in
            for target in targets {
                group.addTask { await loadFull(at: target, showFailureToast: target == index, forceReload: false) }
            }
        }
    }

    private func loadFull(at target: Int, showFailureToast: Bool, forceReload: Bool) async {
        guard entries.indices.contains(target) else { return }
        let entry = entries[target]
        guard let source = entry.source else { return }
        if !forceReload, loaded[entry.id] != nil { return }
        await MainActor.run {
            _ = loadingIds.insert(entry.id)
            failedIds.remove(entry.id)
        }
        let image = await ImagePipeline.shared.image(source: source, tier: .full, maxPixel: fullMaxPixel)
        await MainActor.run {
            loadingIds.remove(entry.id)
            if let image {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { loaded[entry.id] = image }
            } else {
                failedIds.insert(entry.id)
                if showFailureToast, entry.preview != nil {
                    showToast(L10n.t("高清图没拉到，当前是预览图"))
                }
            }
        }
    }

    private func circleIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 40, height: 40)
            .background(.black.opacity(0.45), in: Circle())
    }

    private func showToast(_ message: String) {
        toast = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            if toast == message { toast = nil }
        }
    }

    private func saveToAlbum() {
        guard let image = currentImage else { return }
        Task { @MainActor in
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                showToast(L10n.t("请在系统设置中允许访问相册"))
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            } completionHandler: { success, error in
                DispatchQueue.main.async {
                    if success {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        showToast(L10n.t("已保存到相册"))
                    } else {
                        showToast(L10n.tf("保存失败：%@", error?.localizedDescription ?? L10n.t("未知错误")))
                    }
                }
            }
        }
    }
}

/// 基于原生 `UIScrollView` 的缩放平移图片容器：
/// - 1x 态不抢占水平分页手势，与 `TabView(.page)` 无缝共存；
/// - 支持双指捏合（1x–4x）、放大后自由平移、双击居中缩放、切页自动复位。
private struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage
    let resetToken: Int
    var onZoomStateChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onZoomStateChanged: onZoomStateChanged)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.0
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(imageView)

        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            imageView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor)
        ])

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        context.coordinator.scrollView = scrollView
        context.coordinator.imageView = imageView
        context.coordinator.lastResetToken = resetToken
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.onZoomStateChanged = onZoomStateChanged
        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
        }
        if context.coordinator.lastResetToken != resetToken {
            context.coordinator.lastResetToken = resetToken
            if scrollView.zoomScale != 1.0 {
                scrollView.setZoomScale(1.0, animated: false)
                onZoomStateChanged(false)
            }
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: UIScrollView?
        weak var imageView: UIImageView?
        var lastResetToken: Int = 0
        var onZoomStateChanged: (Bool) -> Void

        init(onZoomStateChanged: @escaping (Bool) -> Void) {
            self.onZoomStateChanged = onZoomStateChanged
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            onZoomStateChanged(scrollView.zoomScale > 1.02)
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView, let imageView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let targetScale: CGFloat = 2.5
                let point = gesture.location(in: imageView)
                let size = CGSize(
                    width: scrollView.bounds.width / targetScale,
                    height: scrollView.bounds.height / targetScale
                )
                let origin = CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
                scrollView.zoom(to: CGRect(origin: origin, size: size), animated: true)
            }
        }
    }
}
