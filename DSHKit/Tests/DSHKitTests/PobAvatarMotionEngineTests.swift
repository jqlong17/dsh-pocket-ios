import Foundation
import Metal
import XCTest
@testable import DSHKit

final class PobAvatarMotionEngineTests: XCTestCase {
    func testIPA01_SessionMoodPriorityNeedsApprovalOverRunningOverFinishedOverIdle() {
        XCTAssertEqual(
            PobAvatarMotionEngine.mood(running: true, finishedAwaiting: true, needsApproval: true),
            .alert,
            "等待授权必须拥有最高优先级（显示感叹号提醒）"
        )
        XCTAssertEqual(
            PobAvatarMotionEngine.mood(running: true, finishedAwaiting: true, needsApproval: false),
            .thinking,
            "运行中优先于已完成待回复（显示思考三圆点）"
        )
        XCTAssertEqual(
            PobAvatarMotionEngine.mood(running: false, finishedAwaiting: true, needsApproval: false),
            .happy,
            "已完成待回复应显示微笑弹性态"
        )
        XCTAssertEqual(
            PobAvatarMotionEngine.mood(running: false, finishedAwaiting: false, needsApproval: false),
            .idle,
            "空闲会话应显示待机眨眼态"
        )
    }

    func testIPA02_IdleCycleCoversBlinkGlanceAndSkepticalTilt() {
        var minEyeHalf: Float = 1.0
        var maxEyeHalf: Float = 0.0
        var minLookX: Float = 1.0
        var maxLookX: Float = -1.0
        var maxAbsTilt: Float = 0.0

        for step in 0..<240 {
            let t = Double(step) * 0.05
            let frame = PobAvatarMotionEngine.evaluate(mood: .idle, time: t, reduceMotion: false)
            XCTAssertEqual(frame.thinkingSplit, 0, accuracy: 0.0001)
            XCTAssertEqual(frame.alertSplit, 0, accuracy: 0.0001)
            minEyeHalf = min(minEyeHalf, frame.eyeHalfLength)
            maxEyeHalf = max(maxEyeHalf, frame.eyeHalfLength)
            minLookX = min(minLookX, frame.eyeLookX)
            maxLookX = max(maxLookX, frame.eyeLookX)
            maxAbsTilt = max(maxAbsTilt, abs(frame.eyeTilt))
        }

        XCTAssertLessThan(minEyeHalf, 0.025, "idle 周期必须包含眨眼压缩")
        XCTAssertGreaterThan(maxEyeHalf, 0.09)
        XCTAssertLessThan(minLookX, -0.04)
        XCTAssertGreaterThan(maxLookX, 0.04)
        XCTAssertGreaterThan(maxAbsTilt, 0.08)
    }

    func testIPA03_ThinkingCycleProducesSineEnvelopeSmoothBridgeAndSplit() {
        var maxSplit: Float = 0
        var midSmoothK: Float = 0
        var fullSplitSmoothK: Float = 1

        for step in 0..<180 {
            let t = Double(step) * 0.04
            let frame = PobAvatarMotionEngine.evaluate(mood: .thinking, time: t, reduceMotion: false)
            XCTAssertEqual(frame.alertSplit, 0, accuracy: 0.0001)
            maxSplit = max(maxSplit, frame.thinkingSplit)
            if frame.thinkingSplit > 0.35 && frame.thinkingSplit < 0.65 {
                midSmoothK = max(midSmoothK, frame.smoothK)
            }
            if frame.thinkingSplit > 0.96 {
                fullSplitSmoothK = min(fullSplitSmoothK, frame.smoothK)
            }
        }

        XCTAssertGreaterThan(maxSplit, 0.95)
        XCTAssertGreaterThan(midSmoothK, 0.20, "分裂中段 smoothK 必须达到正弦峰值以拉出液态桥")
        XCTAssertLessThan(fullSplitSmoothK, 0.04, "完全分开后 smoothK 必须回落崩断")
    }

    func testIPA04_HappyAndAlertCyclesActivateArcSmileAndExclamationBridge() {
        var maxHappy: Float = 0
        var maxAbsTaper: Float = 0
        for step in 0..<120 {
            let frame = PobAvatarMotionEngine.evaluate(mood: .happy, time: Double(step) * 0.04, reduceMotion: false)
            maxHappy = max(maxHappy, frame.happyAmt)
            maxAbsTaper = max(maxAbsTaper, abs(frame.headTaper))
        }
        XCTAssertGreaterThan(maxHappy, 0.92)
        XCTAssertGreaterThan(maxAbsTaper, 0.08)

        var maxAlert: Float = 0
        var midAlertK: Float = 0
        for step in 0..<160 {
            let frame = PobAvatarMotionEngine.evaluate(mood: .alert, time: Double(step) * 0.04, reduceMotion: false)
            XCTAssertEqual(frame.thinkingSplit, 0, accuracy: 0.0001)
            maxAlert = max(maxAlert, frame.alertSplit)
            if frame.alertSplit > 0.35 && frame.alertSplit < 0.65 {
                midAlertK = max(midAlertK, frame.smoothK)
            }
        }
        XCTAssertGreaterThan(maxAlert, 0.95)
        XCTAssertGreaterThan(midAlertK, 0.20)
    }

    func testIPA05_ReduceMotionStaticPosesAndNilInterval() {
        for mood in PobAvatarMood.allCases {
            let a = PobAvatarMotionEngine.evaluate(mood: mood, time: 0.0, reduceMotion: true)
            let b = PobAvatarMotionEngine.evaluate(mood: mood, time: 19.4, reduceMotion: true)
            XCTAssertEqual(a, b)
            XCTAssertNil(PobAvatarMotionEngine.frameInterval(mood: mood, size: 40, reduceMotion: true, isActive: true))
        }
    }

    func testIPA06_FrameIntervalThrottlesByActiveStateAndSize() {
        XCTAssertNil(PobAvatarMotionEngine.frameInterval(mood: .thinking, size: 40, reduceMotion: false, isActive: false))
        // 回归测试（1014ms 列表卡顿）：列表内 40pt 待机行默认禁止挂载 TimelineView
        XCTAssertNil(
            PobAvatarMotionEngine.frameInterval(mood: .idle, size: 40, reduceMotion: false, isActive: true),
            "会话列表待机行默认必须零 TimelineView 重绘，防止列表滚动掉帧"
        )
        XCTAssertEqual(
            PobAvatarMotionEngine.frameInterval(mood: .idle, size: 40, reduceMotion: false, isActive: true, animateWhenIdle: true) ?? 0,
            1.0 / 30.0,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            PobAvatarMotionEngine.frameInterval(mood: .thinking, size: 20, reduceMotion: false, isActive: true) ?? 0,
            1.0 / 30.0,
            accuracy: 0.0001
        )
    }

    func testIPA07_InvalidTimeClampsAndMetalShaderSourceCompiles() throws {
        let frame = PobAvatarMotionEngine.evaluate(mood: .idle, time: .nan, reduceMotion: false)
        XCTAssertTrue(frame.eyeHalfLength.isFinite && frame.smoothK.isFinite)
        let neg = PobAvatarMotionEngine.evaluate(mood: .thinking, time: -3.0, reduceMotion: false)
        XCTAssertTrue(neg.thinkingSplit.isFinite)

        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("当前无头环境无可用 Metal GPU")
        }
        let library = try device.makeLibrary(source: PobAvatarShaderSource.msl, options: nil)
        XCTAssertNotNil(library.makeFunction(name: PobAvatarShaderSource.vertexFunctionName))
        XCTAssertNotNil(library.makeFunction(name: PobAvatarShaderSource.fragmentFunctionName))
    }

    func testIPA08_WhaleStylesAndSpoutPulseContract() {
        XCTAssertEqual(PobAvatarStyle.allCases, [.emeraldWhale, .creamBrandBadge])
        XCTAssertEqual(PobAvatarStyle.emeraldWhale.rawValue, 0)
        XCTAssertEqual(PobAvatarStyle.creamBrandBadge.rawValue, 1)

        var minThinkSpout: Float = 10
        var maxThinkSpout: Float = -10
        for step in 0..<120 {
            let f = PobAvatarMotionEngine.evaluate(mood: .thinking, time: Double(step) * 0.04, reduceMotion: false)
            XCTAssertTrue(f.spoutPulse.isFinite)
            minThinkSpout = min(minThinkSpout, f.spoutPulse)
            maxThinkSpout = max(maxThinkSpout, f.spoutPulse)
        }
        XCTAssertGreaterThan(maxThinkSpout - minThinkSpout, 0.35, "运行中顶部水花必须产生明显轻律动")

        var maxHappySpout: Float = 0
        for step in 0..<100 {
            let f = PobAvatarMotionEngine.evaluate(mood: .happy, time: Double(step) * 0.03, reduceMotion: false)
            maxHappySpout = max(maxHappySpout, f.spoutPulse)
        }
        XCTAssertGreaterThan(maxHappySpout, 0.35, "完成微笑态水花应轻跃呼应")

        for mood in PobAvatarMood.allCases {
            let a = PobAvatarMotionEngine.evaluate(mood: mood, time: 0.0, reduceMotion: true)
            let b = PobAvatarMotionEngine.evaluate(mood: mood, time: 8.5, reduceMotion: true)
            XCTAssertEqual(a.spoutPulse, b.spoutPulse, accuracy: 0.0001)
        }
    }

    func testIPA09_MetalShaderRendersDistinctEmeraldAndCreamWhaleVariants() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            throw XCTSkip("当前无头环境无可用 Metal GPU")
        }

        struct TestUniforms {
            var sizeAndPx: SIMD4<Float>
            var accentColor: SIMD4<Float>
            var eyeParams: SIMD4<Float>
            var headParams: SIMD4<Float>
            var morphParams: SIMD4<Float>
            var fxParams: SIMD4<Float>
        }

        let library = try device.makeLibrary(source: PobAvatarShaderSource.msl, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: PobAvatarShaderSource.vertexFunctionName)
        desc.fragmentFunction = library.makeFunction(name: PobAvatarShaderSource.fragmentFunctionName)
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        let pipeline = try device.makeRenderPipelineState(descriptor: desc)

        let side = 96
        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false
        )
        texDesc.usage = [.renderTarget, .shaderRead]
        texDesc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: texDesc))

        func renderPixels(style: PobAvatarStyle) throws -> [UInt8] {
            let frame = PobAvatarMotionEngine.evaluate(mood: .idle, time: 0, reduceMotion: true)
            let accent = PobAvatarMotionEngine.accentRGB(for: .idle)
            var uniforms = TestUniforms(
                sizeAndPx: SIMD4<Float>(Float(side), Float(side), 2.2 / Float(side), 0),
                accentColor: SIMD4<Float>(accent.r, accent.g, accent.b, 1.0),
                eyeParams: SIMD4<Float>(frame.eyeHalfLength, frame.eyeRadius, frame.eyeTilt, frame.happyAmt),
                headParams: SIMD4<Float>(frame.eyeLookX, frame.eyeLookY, frame.headSquash, frame.headTaper),
                morphParams: SIMD4<Float>(frame.headOffsetY, frame.thinkingSplit, frame.alertSplit, frame.bouncePhase),
                fxParams: SIMD4<Float>(frame.smoothK, frame.glowStrength, Float(style.rawValue), frame.spoutPulse)
            )
            let cb = try XCTUnwrap(queue.makeCommandBuffer())
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = tex
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            let enc = try XCTUnwrap(cb.makeRenderCommandEncoder(descriptor: pass))
            enc.setRenderPipelineState(pipeline)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<TestUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()

            var bytes = [UInt8](repeating: 0, count: side * side * 4)
            tex.getBytes(&bytes, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
            return bytes
        }

        func rgb(_ bytes: [UInt8], x: Int, y: Int) -> (r: Float, g: Float, b: Float) {
            let i = (y * side + x) * 4
            return (Float(bytes[i + 2]) / 255.0, Float(bytes[i + 1]) / 255.0, Float(bytes[i]) / 255.0)
        }

        let emerald = try renderPixels(style: .emeraldWhale)
        let eCorner = rgb(emerald, x: 6, y: 6)
        let eBody = rgb(emerald, x: 48, y: 44)
        XCTAssertGreaterThan(eCorner.g, 0.90, "1 号翡翠丸鲸背景角应为极浅薄荷亮底")
        XCTAssertGreaterThan(eBody.g, eBody.r + 0.15, "1 号中心鲸头应为翡翠绿色")
        XCTAssertLessThan(eBody.r, 0.30, "1 号中心鲸头不应发白")

        let cream = try renderPixels(style: .creamBrandBadge)
        let cCorner = rgb(cream, x: 6, y: 6)
        let cBody = rgb(cream, x: 48, y: 44)
        XCTAssertGreaterThan(cCorner.g, cCorner.r + 0.15, "2 号奶油白鲸背景角应为品牌翡翠底")
        XCTAssertLessThan(cCorner.r, 0.25)
        XCTAssertGreaterThan(cBody.r, 0.85, "2 号中心鲸头应为暖奶油白")
        XCTAssertGreaterThan(cBody.g, 0.85)
        XCTAssertGreaterThan(cBody.b, 0.80)
    }
}
