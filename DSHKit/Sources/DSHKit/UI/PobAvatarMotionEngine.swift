import Foundation

/// 2D SDF 表情头像语义状态（与 macOS Pobbot NottaKit 1:1 同构）。
public enum PobAvatarMood: String, Sendable, Equatable, CaseIterable {
    case idle
    case thinking
    case happy
    case alert
}

/// DSH Pocket iOS 专属 2D 小鲸鱼双态视觉风格（九宫格 1+2 组合定稿）。
public enum PobAvatarStyle: Int, Sendable, Equatable, Hashable, CaseIterable {
    /// 1 号 · 翡翠水花丸鲸（浅薄荷雾底 + 翡翠圆鲸头，用于会话列表与运行态微标）。
    case emeraldWhale = 0
    /// 2 号 · 翡翠底奶油白鲸（品牌翡翠底 + 奶油小白鲸，用于连接页与空对话品牌大卡）。
    case creamBrandBadge = 1
}

/// 归一化 sRGB 颜色三元组（零 UIKit/SwiftUI 依赖）。
public struct PobAvatarRGB: Sendable, Equatable {
    public let r: Float
    public let g: Float
    public let b: Float

    /// DSH Pocket iOS 品牌翡翠绿 `#147A5E`（对齐 `PocketThemeTokens.brandLight`）。
    public static let defaultMint = PobAvatarRGB(r: 0.08, g: 0.48, b: 0.37)
    /// 审批/提醒暖琥珀 `#D97706`。
    public static let alertAmber = PobAvatarRGB(r: 0.85, g: 0.47, b: 0.06)
    /// 完成待回复轻亮翡翠 `#178A6B`。
    public static let happyCoral = PobAvatarRGB(r: 0.09, g: 0.54, b: 0.42)

    public init(r: Float, g: Float, b: Float) {
        self.r = r
        self.g = g
        self.b = b
    }
}

/// 单帧 Metal 2D SDF 着色器 Uniform 参数包。
public struct PobAvatarFrameParams: Sendable, Equatable {
    public let eyeHalfLength: Float
    public let eyeRadius: Float
    public let eyeTilt: Float
    public let happyAmt: Float
    public let eyeLookX: Float
    public let eyeLookY: Float
    public let headSquash: Float
    public let headTaper: Float
    public let headOffsetY: Float
    public let thinkingSplit: Float
    public let alertSplit: Float
    public let bouncePhase: Float
    public let smoothK: Float
    public let glowStrength: Float
    public let spoutPulse: Float

    public init(
        eyeHalfLength: Float, eyeRadius: Float, eyeTilt: Float, happyAmt: Float,
        eyeLookX: Float, eyeLookY: Float, headSquash: Float, headTaper: Float,
        headOffsetY: Float, thinkingSplit: Float, alertSplit: Float, bouncePhase: Float,
        smoothK: Float, glowStrength: Float, spoutPulse: Float = 0
    ) {
        self.eyeHalfLength = eyeHalfLength; self.eyeRadius = eyeRadius
        self.eyeTilt = eyeTilt; self.happyAmt = happyAmt
        self.eyeLookX = eyeLookX; self.eyeLookY = eyeLookY
        self.headSquash = headSquash; self.headTaper = headTaper
        self.headOffsetY = headOffsetY; self.thinkingSplit = thinkingSplit
        self.alertSplit = alertSplit; self.bouncePhase = bouncePhase
        self.smoothK = smoothK; self.glowStrength = glowStrength
        self.spoutPulse = spoutPulse
    }
}

/// 纯数学 2D SDF 头像运动引擎（零 UIKit/SwiftUI 依赖，100% 可单测）。
public enum PobAvatarMotionEngine {
    /// 将会话实时状态映射为表情优先级：等待授权 > 运行中 > 已完成待回复 > 空闲。
    public static func mood(
        running: Bool,
        finishedAwaiting: Bool,
        needsApproval: Bool
    ) -> PobAvatarMood {
        if needsApproval { return .alert }
        if running { return .thinking }
        if finishedAwaiting { return .happy }
        return .idle
    }

    public static func accentRGB(for mood: PobAvatarMood) -> PobAvatarRGB {
        switch mood {
        case .idle, .thinking, .happy: return .defaultMint
        case .alert: return .alertAmber
        }
    }

    public static func clamp01(_ x: Double) -> Double {
        min(max(x, 0.0), 1.0)
    }

    public static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * clamp01(t)
    }

    public static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge1 > edge0 else { return x >= edge1 ? 1.0 : 0.0 }
        let u = clamp01((x - edge0) / (edge1 - edge0))
        return u * u * (3.0 - 2.0 * u)
    }

    public static func easeInOutExpo(_ x: Double) -> Double {
        let u = clamp01(x)
        if u <= 0.0 { return 0.0 }
        if u >= 1.0 { return 1.0 }
        if u < 0.5 {
            return pow(2.0, 20.0 * u - 10.0) * 0.5
        }
        return (2.0 - pow(2.0, -20.0 * u + 10.0)) * 0.5
    }

    public static func easeOutBack(_ x: Double, overshoot: Double = 1.70158) -> Double {
        let u = clamp01(x)
        let c3 = overshoot + 1.0
        let d = u - 1.0
        return 1.0 + c3 * d * d * d + overshoot * d * d
    }

    /// 跨拓扑液态分裂正弦包络平滑半径：中段粘性飙升拉丝，完全分开后回落崩断。
    public static func smoothBridgeK(
        splitU: Double,
        baseK: Double = 0.012,
        peakK: Double = 0.28,
        scale: Double = 1.0
    ) -> Double {
        let bridgeEnv = sin(clamp01(splitU) * .pi)
        return (baseK + peakK * bridgeEnv) * max(0.0, scale)
    }

    /// 列表内待机行（`animateWhenIdle == false`）返回 `nil`，走静态 Metal 纹理缓存实现 120fps 零卡顿滚动。
    public static func frameInterval(
        mood: PobAvatarMood,
        size: Double,
        reduceMotion: Bool,
        isActive: Bool,
        animateWhenIdle: Bool = false
    ) -> Double? {
        guard !reduceMotion, isActive else { return nil }
        if mood == .idle && !animateWhenIdle {
            return nil
        }
        return 1.0 / 30.0
    }

    public static func evaluate(
        mood: PobAvatarMood,
        time: Double,
        reduceMotion: Bool
    ) -> PobAvatarFrameParams {
        if reduceMotion {
            return staticPose(for: mood)
        }
        let safeTime = (time.isFinite && time >= 0) ? time : 0
        switch mood {
        case .idle:
            return evaluateIdle(time: safeTime)
        case .thinking:
            return evaluateThinking(time: safeTime)
        case .happy:
            return evaluateHappy(time: safeTime)
        case .alert:
            return evaluateAlert(time: safeTime)
        }
    }

    private static func staticPose(for mood: PobAvatarMood) -> PobAvatarFrameParams {
        switch mood {
        case .idle:
            return PobAvatarFrameParams(
                eyeHalfLength: 0.115, eyeRadius: 0.068, eyeTilt: 0, happyAmt: 0,
                eyeLookX: 0, eyeLookY: 0.01, headSquash: 1.0, headTaper: 0,
                headOffsetY: 0, thinkingSplit: 0, alertSplit: 0, bouncePhase: 0,
                smoothK: 0.012, glowStrength: 0.35, spoutPulse: 0.0
            )
        case .thinking:
            return PobAvatarFrameParams(
                eyeHalfLength: 0.02, eyeRadius: 0.04, eyeTilt: 0, happyAmt: 0,
                eyeLookX: 0, eyeLookY: 0, headSquash: 1.0, headTaper: 0,
                headOffsetY: 0, thinkingSplit: 1.0, alertSplit: 0, bouncePhase: 0,
                smoothK: 0.012, glowStrength: 0.72, spoutPulse: 0.55
            )
        case .happy:
            return PobAvatarFrameParams(
                eyeHalfLength: 0.08, eyeRadius: 0.055, eyeTilt: 0, happyAmt: 1.0,
                eyeLookX: 0, eyeLookY: 0.02, headSquash: 0.96, headTaper: 0.06,
                headOffsetY: 0.01, thinkingSplit: 0, alertSplit: 0, bouncePhase: 0,
                smoothK: 0.012, glowStrength: 0.58, spoutPulse: 0.45
            )
        case .alert:
            return PobAvatarFrameParams(
                eyeHalfLength: 0.13, eyeRadius: 0.075, eyeTilt: 0, happyAmt: 0,
                eyeLookX: 0, eyeLookY: 0, headSquash: 1.0, headTaper: 0,
                headOffsetY: 0, thinkingSplit: 0, alertSplit: 1.0, bouncePhase: 0,
                smoothK: 0.012, glowStrength: 0.80, spoutPulse: 0.30
            )
        }
    }

    private static func blinkFactor(cycleTime t: Double, center: Double, halfWidth: Double = 0.14) -> Double {
        let d = abs(t - center)
        if d >= halfWidth { return 0 }
        let u = 1.0 - d / halfWidth
        return u * u * (3.0 - 2.0 * u)
    }

    private static func evaluateIdle(time: Double) -> PobAvatarFrameParams {
        let period = 10.8
        let t = time.truncatingRemainder(dividingBy: period)
        let breath = sin(time * 2.1)

        let blink = max(
            blinkFactor(cycleTime: t, center: 1.65, halfWidth: 0.15),
            max(
                blinkFactor(cycleTime: t, center: 5.35, halfWidth: 0.14),
                blinkFactor(cycleTime: t, center: 9.75, halfWidth: 0.15)
            )
        )

        let lookLeft = smoothstep(2.0, 2.5, t) * (1.0 - smoothstep(3.6, 4.1, t))
        let lookRight = smoothstep(4.0, 4.5, t) * (1.0 - smoothstep(5.4, 5.9, t))
        let skeptical = smoothstep(6.0, 6.45, t) * (1.0 - smoothstep(7.65, 8.15, t))
        let microSmile = smoothstep(8.3, 8.75, t) * (1.0 - smoothstep(9.2, 9.6, t))

        let lookX = -0.075 * lookLeft + 0.075 * lookRight + 0.045 * skeptical
        let lookY = 0.015 * (lookLeft + lookRight) - 0.012 * skeptical + 0.012 * breath
        let baseHalf = lerp(0.115, 0.052, skeptical)
        let eyeHalf = lerp(baseHalf, 0.008, blink)
        let eyeRadius = lerp(0.068, 0.036, blink)
        let tilt = 0.19 * skeptical - 0.04 * lookLeft + 0.04 * lookRight
        let squash = 1.0 + 0.016 * breath - 0.03 * blink - 0.025 * microSmile
        let taper = 0.045 * skeptical + 0.05 * microSmile

        return PobAvatarFrameParams(
            eyeHalfLength: Float(eyeHalf), eyeRadius: Float(eyeRadius),
            eyeTilt: Float(tilt), happyAmt: Float(0.58 * microSmile),
            eyeLookX: Float(lookX), eyeLookY: Float(lookY),
            headSquash: Float(squash), headTaper: Float(taper),
            headOffsetY: Float(0.012 * breath - 0.012 * blink),
            thinkingSplit: 0, alertSplit: 0, bouncePhase: 0,
            smoothK: 0.012, glowStrength: Float(0.34 + 0.06 * breath),
            spoutPulse: Float(0.18 * (0.5 + 0.5 * breath))
        )
    }

    private static func evaluateThinking(time: Double) -> PobAvatarFrameParams {
        let period = 5.6
        let t = time.truncatingRemainder(dividingBy: period)

        let splitU: Double
        if t < 0.25 {
            splitU = 0.0
        } else if t < 1.05 {
            splitU = easeInOutExpo((t - 0.25) / 0.80)
        } else if t < 4.35 {
            splitU = 1.0
        } else if t < 5.15 {
            splitU = 1.0 - easeInOutExpo((t - 4.35) / 0.80)
        } else {
            splitU = 0.0
        }

        let anticipate = smoothstep(0.0, 0.22, t) * (1.0 - smoothstep(0.22, 0.55, t))
        let k = smoothBridgeK(splitU: splitU, baseK: 0.012, peakK: 0.29)
        let breath = sin(time * 3.4)

        return PobAvatarFrameParams(
            eyeHalfLength: Float(lerp(0.105, 0.02, clamp01(splitU * 2.2))),
            eyeRadius: Float(lerp(0.064, 0.025, clamp01(splitU * 2.2))),
            eyeTilt: 0, happyAmt: 0, eyeLookX: 0, eyeLookY: Float(0.02 * (1.0 - splitU)),
            headSquash: Float(1.0 - 0.10 * anticipate), headTaper: Float(0.12 * anticipate),
            headOffsetY: Float(-0.03 * anticipate), thinkingSplit: Float(splitU),
            alertSplit: 0, bouncePhase: Float(time * 5.2), smoothK: Float(k),
            glowStrength: Float(0.65 + 0.18 * (0.5 + 0.5 * breath)),
            spoutPulse: Float(0.5 + 0.45 * sin(time * 5.2))
        )
    }

    private static func evaluateHappy(time: Double) -> PobAvatarFrameParams {
        let period = 3.2
        let t = time.truncatingRemainder(dividingBy: period)

        let squat = smoothstep(0.0, 0.28, t) * (1.0 - smoothstep(0.28, 0.52, t))
        let hopUp = t >= 0.38 && t < 1.05 ? easeOutBack((t - 0.38) / 0.67, overshoot: 1.55) : (t >= 1.05 ? 1.0 : 0.0)
        let hopFall = smoothstep(1.05, 1.55, t)
        let hopEnv = max(0.0, hopUp * (1.0 - hopFall))

        let smileRise = smoothstep(0.18, 0.58, t)
        let smileEase = 1.0 - 0.18 * smoothstep(2.75, 3.2, t)
        let happyAmt = clamp01(0.45 + 0.55 * smileRise * smileEase)
        let sway = sin(time * 3.2)

        return PobAvatarFrameParams(
            eyeHalfLength: 0.09, eyeRadius: 0.056, eyeTilt: 0, happyAmt: Float(happyAmt),
            eyeLookX: Float(0.02 * sway), eyeLookY: Float(0.02 + 0.025 * hopEnv),
            headSquash: Float(1.0 - 0.12 * squat + 0.08 * hopEnv),
            headTaper: Float(0.16 * squat - 0.11 * hopEnv),
            headOffsetY: Float(-0.045 * squat + 0.065 * hopEnv + 0.01 * sway),
            thinkingSplit: 0, alertSplit: 0, bouncePhase: Float(time * 4.0),
            smoothK: 0.012, glowStrength: Float(0.52 + 0.14 * hopEnv),
            spoutPulse: Float(clamp01(0.25 + 0.65 * hopEnv))
        )
    }

    private static func evaluateAlert(time: Double) -> PobAvatarFrameParams {
        let period = 4.4
        let t = time.truncatingRemainder(dividingBy: period)

        let splitU: Double
        if t < 0.35 {
            splitU = 0.0
        } else if t < 0.95 {
            splitU = easeInOutExpo((t - 0.35) / 0.60)
        } else if t < 3.15 {
            splitU = 1.0
        } else if t < 3.75 {
            splitU = 1.0 - easeInOutExpo((t - 3.15) / 0.60)
        } else {
            splitU = 0.0
        }

        let tremorTime = max(0.0, t - 0.85)
        let tremor = splitU > 0.85 ? exp(-tremorTime * 3.2) * sin(tremorTime * 26.0) : 0.0
        let k = smoothBridgeK(splitU: splitU, baseK: 0.012, peakK: 0.28)
        let wideEye = smoothstep(0.0, 0.25, t) * (1.0 - splitU)

        return PobAvatarFrameParams(
            eyeHalfLength: Float(lerp(0.12, 0.148, wideEye)),
            eyeRadius: Float(lerp(0.072, 0.088, wideEye)),
            eyeTilt: 0, happyAmt: 0, eyeLookX: 0, eyeLookY: Float(0.03 * wideEye),
            headSquash: Float(1.0 + 0.06 * wideEye), headTaper: Float(-0.08 * wideEye),
            headOffsetY: Float(0.025 * wideEye), thinkingSplit: 0, alertSplit: Float(splitU),
            bouncePhase: Float(tremor), smoothK: Float(k),
            glowStrength: Float(0.76 + 0.16 * abs(tremor)),
            spoutPulse: Float(0.25 + 0.35 * abs(tremor))
        )
    }
}
