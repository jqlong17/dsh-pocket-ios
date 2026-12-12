import Foundation

/// DSH Pocket iOS 专属 2D 翡翠小鲸鱼 SDF Metal 着色器真源（1+2 组合定稿）：
/// - 90% 纯正面 2D 平面图形 + 10% 轻柔空气笔触微立体（零手办拟物、零重黑块、无嘴重眼神）；
/// - 承接现有 App Icon（翡翠绿 × 奶油白 × 三滴浅薄荷水花）血缘，彻底区隔于 Pobbot 机器人；
/// - `fxParams.z == 0`：1 号「翡翠水花丸鲸」（浅薄荷雾底 + 翡翠圆鲸头，列表主力）；
/// - `fxParams.z >= 0.5`：2 号「翡翠底奶油白鲸」（品牌翡翠底 + 奶油小白鲸，品牌大卡/空态）。
public enum PobAvatarShaderSource {
    public static let vertexFunctionName = "pobAvatarVertex"
    public static let fragmentFunctionName = "pobAvatarFragment"

    public static let msl: String = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct PobAvatarUniforms {
        float4 sizeAndPx;   // x: widthPx, y: heightPx, z: aaPx, w: unused
        float4 accentColor; // rgb: brand emerald #147A5E (or alert amber), a: 1.0
        float4 eyeParams;   // x: eyeHalfLength, y: eyeRadius, z: eyeTilt, w: happyAmt
        float4 headParams;  // x: eyeLookX, y: eyeLookY, z: headSquash, w: headTaper
        float4 morphParams; // x: headOffsetY, y: thinkingSplit, z: alertSplit, w: bouncePhase
        float4 fxParams;    // x: smoothK, y: glowStrength, z: style(0=emerald,1=creamBadge), w: spoutPulse
    };

    struct VertexOut {
        float4 position [[position]];
        float2 ndc;
    };

    vertex VertexOut pobAvatarVertex(uint vid [[vertex_id]]) {
        float2 pos = float2((vid == 1) ? 3.0f : -1.0f, (vid == 2) ? 3.0f : -1.0f);
        VertexOut out;
        out.position = float4(pos, 0.0f, 1.0f);
        out.ndc = pos;
        return out;
    }

    namespace {

    inline float sdCircle(float2 p, float r) {
        return length(p) - r;
    }

    inline float sdRoundedBox(float2 p, float2 b, float r) {
        float2 q = abs(p) - b + float2(r);
        return min(max(q.x, q.y), 0.0f) + length(max(q, 0.0f)) - r;
    }

    inline float sdCapsule(float2 p, float2 a, float2 b, float r) {
        float2 pa = p - a;
        float2 ba = b - a;
        float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6f), 0.0f, 1.0f);
        return length(pa - ba * h) - r;
    }

    inline float sdUnevenCapsule(float2 p, float r1, float r2, float h) {
        p.x = abs(p.x);
        float b = (r1 - r2) / max(h, 1e-5f);
        float a = sqrt(max(1.0f - b * b, 0.0f));
        float k = dot(p, float2(-b, a));
        if (k < 0.0f) return length(p) - r1;
        if (k > a * h) return length(p - float2(0.0f, h)) - r2;
        return dot(p, float2(a, b)) - r1;
    }

    inline float sdArc(float2 p, float2 sc, float ra, float rb) {
        p.x = abs(p.x);
        return ((sc.y * p.x > sc.x * p.y) ? length(p - sc * ra) : abs(length(p) - ra)) - rb;
    }

    inline float2 rotate2(float2 p, float angle) {
        float c = cos(angle);
        float s = sin(angle);
        return float2(c * p.x - s * p.y, s * p.x + c * p.y);
    }

    inline float opUnion(float d1, float d2) {
        return min(d1, d2);
    }

    inline float opIntersection(float d1, float d2) {
        return max(d1, d2);
    }

    inline float opSmoothUnion(float d1, float d2, float k) {
        float h = clamp(0.5f + 0.5f * (d2 - d1) / max(k, 0.0001f), 0.0f, 1.0f);
        return mix(d2, d1, h) - k * h * (1.0f - h);
    }

    inline float evalWhaleThinkingSDF(float2 pf, float splitU, float bouncePhase, float k) {
        float spread = 0.255f * splitU;
        float dotR = mix(0.082f, 0.062f, splitU);
        float amp = 0.056f * splitU * splitU;
        float bL = amp * sin(bouncePhase);
        float bM = amp * sin(bouncePhase - 1.15f);
        float bR = amp * sin(bouncePhase - 2.30f);

        float dL = sdCircle(pf - float2(-spread, bL), dotR);
        float dM = sdCircle(pf - float2(0.0f, bM), dotR);
        float dR = sdCircle(pf - float2(spread, bR), dotR);
        float kv = k * 0.44f;
        return opSmoothUnion(opSmoothUnion(dL, dM, kv), dR, kv);
    }

    inline float evalWhaleAlertSDF(float2 pf, float splitU, float tremor, float k) {
        float2 q = float2(pf.x + tremor * 0.14f * pf.y, pf.y - 0.045f);
        float barBottomY = mix(-0.01f, -0.015f, splitU);
        float barHeight = mix(0.02f, 0.175f, splitU);
        float rBottom = mix(0.078f, 0.030f, splitU);
        float rTop = mix(0.078f, 0.054f, splitU);
        float dBar = sdUnevenCapsule(q - float2(0.0f, barBottomY), rBottom, rTop, barHeight);

        float dotY = mix(0.0f, -0.125f, splitU);
        float dotR = mix(0.078f, 0.045f, splitU);
        float dDot = sdCircle(q - float2(0.0f, dotY), dotR);
        return opSmoothUnion(dBar, dDot, k * 0.44f);
    }

    inline float evalWaterSpoutSDF(float2 p, float pulse) {
        float lift = 0.040f * pulse;
        // 中央主水花（上圆下尖水滴，高翘居中）
        float dMid = sdUnevenCapsule(
            p - float2(0.0f, 0.47f + lift * 0.70f),
            0.014f,
            0.056f + 0.006f * pulse,
            0.215f + lift * 0.65f
        );
        // 左右对称外展水花（+0.68 rad 映射外展向量到胶囊 +y 轴，呈自然喷泉扇形）
        float2 pSide = float2(abs(p.x), p.y);
        float2 qSide = rotate2(pSide - float2(0.072f + 0.012f * pulse, 0.435f + lift * 0.40f), 0.68f);
        float dSide = sdUnevenCapsule(
            qSide,
            0.013f,
            0.049f + 0.005f * pulse,
            0.165f + lift * 0.50f
        );
        return opUnion(dMid, dSide);
    }

    } // namespace

    fragment half4 pobAvatarFragment(
        VertexOut in [[stage_in]],
        constant PobAvatarUniforms& u [[buffer(0)]]
    ) {
        float2 size = max(u.sizeAndPx.xy, float2(1.0f));
        float aspect = size.x / size.y;
        float2 p = in.ndc;
        if (aspect >= 1.0f) {
            p.x *= aspect;
        } else {
            p.y /= aspect;
        }
        float px = max(u.sizeAndPx.z, 2.2f / min(size.x, size.y));

        float eyeHalf = clamp(u.eyeParams.x * 0.44f, 0.005f, 0.056f);
        float eyeRadius = clamp(u.eyeParams.y * 1.04f, 0.034f, 0.072f);
        float eyeTilt = u.eyeParams.z;
        float happyAmt = clamp(u.eyeParams.w, 0.0f, 1.0f);

        float eyeLookX = u.headParams.x * 0.72f;
        float eyeLookY = u.headParams.y * 0.65f;
        float headSquash = clamp(u.headParams.z, 0.86f, 1.12f);
        float headTaper = clamp(u.headParams.w, -0.20f, 0.20f);

        float headOffsetY = u.morphParams.x * 0.42f;
        float thinkingSplit = clamp(u.morphParams.y, 0.0f, 1.0f);
        float alertSplit = clamp(u.morphParams.z, 0.0f, 1.0f);
        float bouncePhase = u.morphParams.w;

        float smoothK = max(u.fxParams.x, 0.005f);
        float glowStrength = clamp(u.fxParams.y, 0.0f, 1.0f);
        float isCreamBadge = step(0.5f, u.fxParams.z);
        float spoutPulse = clamp(u.fxParams.w, 0.0f, 1.0f);

        // 1. 正面 2D 圆润胖鲸头 + 贴身短圆小胸鳍（锚定下腹中心做弹性微跃）
        float2 anchor = float2(0.0f, -0.17f);
        float2 pRel = p - anchor - float2(0.0f, headOffsetY);
        float yNorm = clamp(pRel.y / 0.52f, -1.0f, 1.0f);
        float taperScale = clamp(1.0f - headTaper * 0.34f * yNorm, 0.88f, 1.12f);
        float sy = mix(1.0f, headSquash, 0.58f);
        float sx = (1.0f / sy) * taperScale;
        float distScale = min(sx, sy);
        float2 pW = float2(pRel.x / sx, pRel.y / sy);

        // 圆滚滚饱满鲸鱼头（略宽的圆润椭球轮廓，消除梨形尖顶感）
        float2 pOval = float2(pW.x / 1.12f, (pW.y - 0.02f) / 0.96f);
        float dHead = (length(pOval) - 0.515f) * 0.96f * distScale;

        float2 pFlip = float2(abs(pW.x), pW.y);
        float dFlippers = sdCapsule(pFlip, float2(0.45f, -0.19f), float2(0.64f, -0.32f), 0.082f) * distScale;
        float dBody = opSmoothUnion(dHead, dFlippers, 0.045f);

        // 2. 底部浅薄荷弧形小肚皮（裁切于鲸头内）
        float dBellyArc = sdCircle(pW - float2(0.0f, -0.71f), 0.52f) * distScale;
        float dBelly = opIntersection(dBellyArc, dHead);

        // 3. 顶部标志性三滴外展薄荷水花
        float dSpout = evalWaterSpoutSDF(p - float2(0.0f, headOffsetY * 0.65f), spoutPulse);

        // 4. 宽距双眸与四态 2D SDF 表情
        float2 faceCenter = float2(eyeLookX * 0.28f, -0.02f + eyeLookY * 0.22f);
        float2 pf = pW - faceCenter;

        float2 eyeCenterL = float2(-0.265f + eyeLookX * 0.52f, eyeLookY * 0.50f);
        float2 eyeCenterR = float2(0.265f + eyeLookX * 0.52f, eyeLookY * 0.50f);

        float2 pEyeL = rotate2(pf - eyeCenterL, eyeTilt * 0.65f);
        float2 pEyeR = rotate2(pf - eyeCenterR, -eyeTilt);

        float dCapL = sdCapsule(pEyeL, float2(0.0f, -eyeHalf), float2(0.0f, eyeHalf), eyeRadius);
        float dCapR = sdCapsule(pEyeR, float2(0.0f, -eyeHalf), float2(0.0f, eyeHalf), eyeRadius);
        float dCapEyes = opUnion(dCapL, dCapR);

        float2 arcSC = float2(sin(1.06f), cos(1.06f));
        float dArcL = sdArc(pf - eyeCenterL - float2(0.0f, -0.055f), arcSC, 0.088f, 0.032f);
        float dArcR = sdArc(pf - eyeCenterR - float2(0.0f, -0.055f), arcSC, 0.088f, 0.032f);
        float dArcEyes = opUnion(dArcL, dArcR);

        float dEyes = mix(dCapEyes, dArcEyes, happyAmt);

        float dFeature = dEyes;
        float activeMorph = 0.0f;
        if (thinkingSplit > 0.001f) {
            float dThink = evalWhaleThinkingSDF(pf, thinkingSplit, bouncePhase, smoothK);
            activeMorph = smoothstep(0.0f, 0.25f, thinkingSplit);
            dFeature = mix(dEyes, dThink, activeMorph);
        } else if (alertSplit > 0.001f) {
            float dAlert = evalWhaleAlertSDF(pf, alertSplit, bouncePhase, smoothK);
            activeMorph = smoothstep(0.0f, 0.25f, alertSplit);
            dFeature = mix(dEyes, dAlert, activeMorph);
        }
        float dFeatureClipped = opIntersection(dFeature, dHead + 0.04f);

        // 5. 90% 纯 2D 扁平色 + 10% 柔和空气笔触微立体配色（1 号翡翠丸鲸 / 2 号奶油白鲸）
        float3 brand = u.accentColor.rgb;
        float isAlert = step(brand.g, brand.r); // 翡翠绿 g>r，暖琥珀 r>g

        // 背景色
        float bgGrad = clamp((p.y + 1.0f) * 0.5f, 0.0f, 1.0f);
        float3 emeraldTileBg = mix(float3(0.955f, 0.982f, 0.972f), float3(0.985f, 0.995f, 0.991f), bgGrad);
        float3 alertTileBg = mix(float3(0.998f, 0.955f, 0.900f), float3(1.000f, 0.978f, 0.945f), bgGrad);
        float3 style0Bg = mix(emeraldTileBg, alertTileBg, isAlert);
        float3 style1Bg = mix(brand * 0.84f, min(brand * 1.14f, float3(1.0f)), bgGrad);
        float3 col = mix(style0Bg, style1Bg, isCreamBadge);

        // 鲸头主体（带 10% 径向轻柔空气感体积）
        float softVol = clamp(1.0f - length(pW - float2(-0.10f, 0.16f)) * 0.82f, 0.0f, 1.0f);
        float3 emHeadBase = mix(float3(0.095f, 0.555f, 0.430f), float3(0.145f, 0.655f, 0.510f), softVol);
        float3 alertHeadBase = mix(float3(0.820f, 0.440f, 0.060f), float3(0.925f, 0.560f, 0.110f), softVol);
        float3 style0Body = mix(emHeadBase, alertHeadBase, isAlert);
        float3 style1Body = mix(float3(0.938f, 0.930f, 0.896f), float3(0.990f, 0.984f, 0.960f), softVol);
        float3 bodyCol = mix(style0Body, style1Body, isCreamBadge);

        // 侧胸鳍微微压深一点营造柔体积分层
        float flipperBias = smoothstep(-0.02f, 0.05f, dHead - dFlippers);
        float3 flipperShade = mix(bodyCol * 0.86f, float3(0.915f, 0.910f, 0.880f), isCreamBadge);
        float3 finalBodyCol = mix(bodyCol, flipperShade, flipperBias * 0.72f);

        // 浅薄荷圆腹
        float bellyGrad = clamp((pW.y + 0.42f) / 0.28f, 0.0f, 1.0f);
        float3 mintBelly = mix(float3(0.740f, 0.905f, 0.855f), float3(0.870f, 0.965f, 0.935f), bellyGrad);
        float3 warmBelly = mix(float3(0.990f, 0.880f, 0.670f), float3(0.998f, 0.945f, 0.820f), bellyGrad);
        float3 bellyCol = mix(mintBelly, warmBelly, isAlert);

        // 三滴水花
        float spoutGrad = clamp((p.y - 0.42f) / 0.36f, 0.0f, 1.0f);
        float3 mintSpout = mix(float3(0.450f, 0.835f, 0.725f), float3(0.680f, 0.935f, 0.860f), spoutGrad);
        float3 mintSpoutOnDark = mix(float3(0.560f, 0.885f, 0.785f), float3(0.790f, 0.965f, 0.910f), spoutGrad);
        float3 warmSpout = mix(float3(0.970f, 0.750f, 0.390f), float3(0.995f, 0.875f, 0.620f), spoutGrad);
        float3 spoutCol = mix(mix(mintSpout, mintSpoutOnDark, isCreamBadge), warmSpout, isAlert);

        // 表情色：常规双眸用极干净深墨绿；1 号进入三圆点思考或感叹号时切暖白高反差，20pt 依旧一眼看清
        float3 darkInk = mix(float3(0.055f, 0.205f, 0.160f), float3(0.280f, 0.110f, 0.020f), isAlert);
        float3 brightFaceInk = float3(0.985f, 0.985f, 0.968f);
        float3 style0FeatureCol = mix(darkInk, brightFaceInk, activeMorph);
        float3 style1FeatureCol = mix(darkInk, float3(0.440f, 0.180f, 0.025f), isAlert * activeMorph);
        float3 featureCol = mix(style0FeatureCol, style1FeatureCol, isCreamBadge);

        // 6. 分层抗锯齿合成
        float spoutMask = smoothstep(px, -px, dSpout);
        col = mix(col, min(spoutCol * (1.0f + 0.04f * glowStrength), float3(1.0f)), spoutMask);

        float bodyMask = smoothstep(px, -px, dBody);
        col = mix(col, finalBodyCol, bodyMask);

        float bellyMask = smoothstep(px, -px, dBelly);
        col = mix(col, bellyCol, bellyMask);

        float featureMask = smoothstep(px, -px, dFeatureClipped);
        col = mix(col, featureCol, featureMask);

        return half4(half3(col), half(1.0f));
    }
    """#
}
