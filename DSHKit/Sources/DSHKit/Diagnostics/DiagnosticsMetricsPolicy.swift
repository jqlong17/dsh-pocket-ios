import Foundation

/// 诊断报告与遥测上报的纯数值计算策略（无 UI 依赖、可单测）。
public enum DiagnosticsMetricsPolicy {
    public struct LiveSignalSummary: Equatable, Sendable {
        public let frameCount: Int
        public let capacity: Int
        public let ratePerSecond: Double?
        public let windowSeconds: Double?
        public let avgGapMs: Int?
        public let maxGapMs: Int?
        public let sinceLastFrameMs: Int
    }

    public static func summarizeLiveSignal(
        frameTimes: [Date],
        lastFrameAt: Date,
        now: Date,
        capacity: Int = 120
    ) -> LiveSignalSummary {
        let sinceMs = max(0, Int(now.timeIntervalSince(lastFrameAt) * 1000))
        guard frameTimes.count >= 2, let oldest = frameTimes.first, let newest = frameTimes.last else {
            return LiveSignalSummary(
                frameCount: frameTimes.count,
                capacity: capacity,
                ratePerSecond: nil,
                windowSeconds: nil,
                avgGapMs: nil,
                maxGapMs: nil,
                sinceLastFrameMs: sinceMs
            )
        }
        let window = newest.timeIntervalSince(oldest)
        let rate = window > 0 ? Double(frameTimes.count - 1) / window : 0
        let gaps = zip(frameTimes.dropFirst(), frameTimes).map { $0.timeIntervalSince($1) }
        let avgGap = gaps.reduce(0, +) / Double(max(gaps.count, 1))
        let maxGap = gaps.max() ?? 0
        return LiveSignalSummary(
            frameCount: frameTimes.count,
            capacity: capacity,
            ratePerSecond: rate,
            windowSeconds: window,
            avgGapMs: Int(avgGap * 1000),
            maxGapMs: Int(maxGap * 1000),
            sinceLastFrameMs: sinceMs
        )
    }

    public static func liveSignalRows(from summary: LiveSignalSummary) -> [(String, String)] {
        var rows: [(String, String)] = [
            ("Frames", "\(summary.frameCount) / \(summary.capacity) (ring buffer)")
        ]
        if let rate = summary.ratePerSecond,
           let window = summary.windowSeconds,
           let avgGapMs = summary.avgGapMs,
           let maxGapMs = summary.maxGapMs {
            rows.append(("Rate", String(format: "%.2f /s over %.1fs", rate, window)))
            rows.append(("Gap avg", "\(avgGapMs) ms"))
            rows.append(("Gap max", "\(maxGapMs) ms"))
        }
        rows.append(("Since frame", "\(summary.sinceLastFrameMs) ms"))
        return rows
    }

    /// 断线/重连状态带时长后缀的英文诊断标签。
    public static func networkLabel(reportLabel: String, isDownState: Bool, downSince: Date?, now: Date) -> String {
        guard isDownState else { return reportLabel }
        let seconds = max(Int(now.timeIntervalSince(downSince ?? now)), 0)
        return "\(reportLabel) \(seconds)s"
    }

    public static func renderModeLabel(showToolProcess: Bool) -> String {
        showToolProcess ? "full" : "compact"
    }

    public static func roundOneDecimal(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    public static func roundThreeDecimals(_ value: Double) -> Double {
        (value * 1000).rounded() / 1000
    }
}
