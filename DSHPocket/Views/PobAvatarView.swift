// PobAvatarView

import CoreGraphics
import DSHKit
import Metal
import SwiftUI

private struct PobAvatarMetalUniforms {
    var sizeAndPx: SIMD4<Float>
    var accentColor: SIMD4<Float>
    var eyeParams: SIMD4<Float>
    var headParams: SIMD4<Float>
    var morphParams: SIMD4<Float>
    var fxParams: SIMD4<Float>
}

private struct PobAvatarStaticCacheKey: Hashable, Sendable {
    let mood: PobAvatarMood
    let style: PobAvatarStyle
    let rByte: UInt8
    let gByte: UInt8
    let bByte: UInt8
    let pixelSide: Int
}

/// 离屏共享 Metal 2D SDF 渲染器（零 `CAMetalLayer` / 零 `nextDrawable()` 主线程阻塞）。
private final class PobAvatarOffscreenRenderer: @unchecked Sendable {
    static let shared: PobAvatarOffscreenRenderer? = PobAvatarOffscreenRenderer()

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private let renderQueue = DispatchQueue(label: "ai.pobbot.ios.avatar.metal", qos: .userInteractive)
    private let cacheLock = NSLock()
    private var staticCache: [PobAvatarStaticCacheKey: CGImage] = [:]
    private var texturePool: [Int: MTLTexture] = [:]
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue() else {
            return nil
        }
        do {
            let library = try device.makeLibrary(source: PobAvatarShaderSource.msl, options: nil)
            guard let vertexFn = library.makeFunction(name: PobAvatarShaderSource.vertexFunctionName),
                  let fragmentFn = library.makeFunction(name: PobAvatarShaderSource.fragmentFunctionName) else {
                return nil
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vertexFn
            desc.fragmentFunction = fragmentFn
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            self.device = device
            self.commandQueue = commandQueue
            self.pipelineState = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            return nil
        }
    }

    static func bucketPixelSide(for pointSize: CGFloat, scale: CGFloat) -> Int {
        let raw = Int((pointSize * max(scale, 2.0)).rounded())
        let bucketed = ((max(raw, 48) + 15) / 16) * 16
        return min(max(bucketed, 48), 160)
    }

    func cachedStaticImage(
        mood: PobAvatarMood,
        style: PobAvatarStyle,
        accent: PobAvatarRGB,
        pixelSide: Int
    ) -> CGImage? {
        let key = PobAvatarStaticCacheKey(
            mood: mood,
            style: style,
            rByte: UInt8(clamping: Int((accent.r * 255).rounded())),
            gByte: UInt8(clamping: Int((accent.g * 255).rounded())),
            bByte: UInt8(clamping: Int((accent.b * 255).rounded())),
            pixelSide: pixelSide
        )
        cacheLock.lock()
        let hit = staticCache[key]
        cacheLock.unlock()
        if let hit { return hit }

        let frame = PobAvatarMotionEngine.evaluate(mood: mood, time: 0, reduceMotion: true)
        guard let rendered = renderQueue.sync(execute: {
            renderFrameOnQueue(frame: frame, style: style, accent: accent, pixelSide: pixelSide)
        }) else {
            return nil
        }
        cacheLock.lock()
        if staticCache.count > 64 { staticCache.removeAll(keepingCapacity: true) }
        staticCache[key] = rendered
        cacheLock.unlock()
        return rendered
    }

    func renderAsync(
        frame: PobAvatarFrameParams,
        style: PobAvatarStyle,
        accent: PobAvatarRGB,
        pixelSide: Int,
        completion: @escaping @Sendable (CGImage?) -> Void
    ) {
        renderQueue.async { [self] in
            let image = renderFrameOnQueue(frame: frame, style: style, accent: accent, pixelSide: pixelSide)
            completion(image)
        }
    }

    private func texture(for pixelSide: Int) -> MTLTexture? {
        if let existing = texturePool[pixelSide] { return existing }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: pixelSide,
            height: pixelSide,
            mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        texturePool[pixelSide] = tex
        return tex
    }

    private func renderFrameOnQueue(
        frame: PobAvatarFrameParams,
        style: PobAvatarStyle,
        accent: PobAvatarRGB,
        pixelSide: Int
    ) -> CGImage? {
        guard let tex = texture(for: pixelSide),
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return nil
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.985, green: 0.992, blue: 0.988, alpha: 1.0)

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            return nil
        }

        let side = Float(pixelSide)
        var uniforms = PobAvatarMetalUniforms(
            sizeAndPx: SIMD4<Float>(side, side, 2.2 / side, 0),
            accentColor: SIMD4<Float>(accent.r, accent.g, accent.b, 1.0),
            eyeParams: SIMD4<Float>(frame.eyeHalfLength, frame.eyeRadius, frame.eyeTilt, frame.happyAmt),
            headParams: SIMD4<Float>(frame.eyeLookX, frame.eyeLookY, frame.headSquash, frame.headTaper),
            morphParams: SIMD4<Float>(frame.headOffsetY, frame.thinkingSplit, frame.alertSplit, frame.bouncePhase),
            fxParams: SIMD4<Float>(frame.smoothK, frame.glowStrength, Float(style.rawValue), frame.spoutPulse)
        )

        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PobAvatarMetalUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let bytesPerRow = pixelSide * 4
        var data = Data(count: bytesPerRow * pixelSide)
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            tex.getBytes(
                base,
                bytesPerRow: bytesPerRow,
                from: MTLRegionMake2D(0, 0, pixelSide, pixelSide),
                mipmapLevel: 0
            )
        }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        return CGImage(
            width: pixelSide,
            height: pixelSide,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

@MainActor
private struct PobAvatarAnimatedCanvas: View {
    let mood: PobAvatarMood
    let style: PobAvatarStyle
    let accent: PobAvatarRGB
    let pixelSide: Int
    let scale: CGFloat
    let interval: Double
    let fallbackImage: CGImage?

    @State private var currentImage: CGImage?
    @State private var inFlight = false

    var body: some View {
        TimelineView(.animation(minimumInterval: interval, paused: false)) { context in
            renderedImageView
                .onChange(of: context.date) { _, newDate in
                    requestFrame(at: newDate.timeIntervalSinceReferenceDate)
                }
        }
        .onAppear {
            requestFrame(at: Date.timeIntervalSinceReferenceDate)
        }
    }

    @ViewBuilder
    private var renderedImageView: some View {
        if let cg = currentImage ?? fallbackImage {
            Image(decorative: cg, scale: scale)
                .resizable()
                .interpolation(.high)
        } else {
            Color(red: 0.985, green: 0.992, blue: 0.988)
        }
    }

    private func requestFrame(at time: TimeInterval) {
        guard !inFlight, let renderer = PobAvatarOffscreenRenderer.shared else { return }
        inFlight = true
        let frame = PobAvatarMotionEngine.evaluate(mood: mood, time: time, reduceMotion: false)
        renderer.renderAsync(frame: frame, style: style, accent: accent, pixelSide: pixelSide) { cg in
            Task { @MainActor in
                if let cg { self.currentImage = cg }
                self.inFlight = false
            }
        }
    }
}

/// 原生离屏 Metal 2D SDF 翡翠小鲸鱼动态表情头像视图（iOS 17+，列表 120fps 零卡顿）。
struct PobAvatarView: View {
    let mood: PobAvatarMood
    var style: PobAvatarStyle = .emeraldWhale
    var size: CGFloat = 40
    var cornerRadius: CGFloat?
    var accentOverride: PobAvatarRGB?
    var animated: Bool = true
    var animateWhenIdle: Bool = false

    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale

    private var effectiveReduceMotion: Bool {
        accessibilityReduceMotion || PocketMotion.reduceMotion || !animated
    }

    private var accentRGB: PobAvatarRGB {
        accentOverride ?? PobAvatarMotionEngine.accentRGB(for: mood)
    }

    private var resolvedCornerRadius: CGFloat {
        cornerRadius ?? (size * 0.25)
    }

    private var refreshInterval: Double? {
        PobAvatarMotionEngine.frameInterval(
            mood: mood,
            size: Double(size),
            reduceMotion: effectiveReduceMotion,
            isActive: scenePhase == .active,
            animateWhenIdle: animateWhenIdle
        )
    }

    var body: some View {
        let scale = max(displayScale, 2.0)
        let pixelSide = PobAvatarOffscreenRenderer.bucketPixelSide(for: size, scale: scale)
        let staticImg = PobAvatarOffscreenRenderer.shared?.cachedStaticImage(
            mood: mood,
            style: style,
            accent: accentRGB,
            pixelSide: pixelSide
        )

        Group {
            if let interval = refreshInterval {
                PobAvatarAnimatedCanvas(
                    mood: mood,
                    style: style,
                    accent: accentRGB,
                    pixelSide: pixelSide,
                    scale: scale,
                    interval: interval,
                    fallbackImage: staticImg
                )
                .id("\(mood.rawValue)-\(style.rawValue)")
            } else if let staticImg {
                Image(decorative: staticImg, scale: scale)
                    .resizable()
                    .interpolation(.high)
            } else {
                ZStack {
                    Color(red: 0.955, green: 0.985, blue: 0.975)
                    Circle().fill(PocketTheme.brand).padding(size * 0.22)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: resolvedCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: resolvedCornerRadius, style: .continuous)
                .stroke(
                    style == .creamBrandBadge ? Color.white.opacity(0.14) : PocketTheme.brand.opacity(0.14),
                    lineWidth: 0.5
                )
        )
    }
}
