// Sparkline
//
// 最近若干次探测时延的迷你曲线。从 AppSettingsSheet.swift 拆出（2026-12-02）：
// 它与设置页无关，只被设置页的「稳定性」一行使用；独立成文件让主文件回到 600 行阈值内。

import SwiftUI
import DSHKit

/// 最近若干次探测时延的迷你曲线。
///
/// 三条优化（2026-11-21 用户反馈「像折线碎片」）：
/// 1. **均匀铺满宽度**：不受失败点占位影响，2 个点也画满整条，不再缩在右边；
/// 2. **单点画圆**：刚启动只有一次探测时给一个点，而不是什么都不画；
/// 3. **失败点标红**：曲线断开处补一个红点，一眼看出「这里断了」。
struct Sparkline: View {
    let series: LatencySeries?
    var height: CGFloat = 14

    var body: some View {
        Canvas { context, size in
            guard let series, let range = series.plotRange else { return }
            let values = series.samples
            guard !values.isEmpty else { return }

            let span = range.upperBound - range.lowerBound
            let stepX = values.count > 1 ? size.width / CGFloat(values.count - 1) : 0
            let midY = size.height / 2

            // 按失败点切段：成功点连线，失败点断开
            var segments: [[CGPoint]] = []
            var current: [CGPoint] = []
            var failures: [CGPoint] = []
            for (index, value) in values.enumerated() {
                let x = values.count > 1 ? CGFloat(index) * stepX : size.width / 2
                guard let value else {
                    if !current.isEmpty { segments.append(current); current = [] }
                    failures.append(CGPoint(x: x, y: size.height - 2))
                    continue
                }
                let normalized = (Double(value) - range.lowerBound) / span
                let y = size.height - CGFloat(normalized) * (size.height - 4) - 2
                current.append(CGPoint(x: x, y: y))
            }
            if !current.isEmpty { segments.append(current) }

            let tint = Color.green
            for segment in segments {
                if segment.count == 1, let only = segment.first {
                    // 只有一个成功点时画实心圆，否则看不出变化
                    let r: CGFloat = 1.8
                    let rect = CGRect(x: only.x - r, y: only.y - r, width: r * 2, height: r * 2)
                    context.fill(Path(ellipseIn: rect), with: .color(tint))
                } else {
                    var path = Path()
                    path.move(to: segment[0])
                    for point in segment.dropFirst() { path.addLine(to: point) }
                    context.stroke(path, with: .color(tint),
                                   style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
            }

            for point in failures {
                let r: CGFloat = 1.4
                let rect = CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2)
                context.fill(Path(ellipseIn: rect), with: .color(.red))
            }
        }
        .frame(height: height)
        .accessibilityLabel(L10n.t("最近时延曲线"))
    }


}
