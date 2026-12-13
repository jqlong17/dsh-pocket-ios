import Foundation

/// 一次「从列表进入会话」的毫秒级事务轨迹（纯逻辑，零 UI 依赖）。
///
/// 目的：把闪烁/卡顿排查从「按秒猜」升级为「按毫秒直接指认阶段」：
/// 记录 `open → firstAppear → firstContent → settled` 及期间的快照应用、Cell 局部刷新、
/// 状态横幅翻转和程序化滚动次数，直接输出到诊断报告 `[ Transition ]` 小节。
public struct SessionOpenTrace: Equatable, Sendable {
    public enum CacheStatus: String, Equatable, Sendable {
        case warm
        case cold
    }

    public let sessionId: String
    public let title: String
    public let startedAt: Date
    public let cacheStatus: CacheStatus
    public let initialMessageCount: Int

    public private(set) var firstAppearMs: Int?
    public private(set) var firstContentMs: Int?
    public private(set) var settledMs: Int?
    public private(set) var settledSource: String?

    public private(set) var snapshotApplies: Int = 0
    public private(set) var reconfigureCount: Int = 0
    public private(set) var bannerFlips: Int = 0
    public private(set) var scrollToBottomCount: Int = 0
    public private(set) var lastProjectionMs: Double = 0
    public private(set) var peakMemoryMB: Int = 0

    public init(
        sessionId: String,
        title: String,
        startedAt: Date = Date(),
        initialMessageCount: Int,
        initialMemoryMB: Int = 0
    ) {
        self.sessionId = sessionId
        self.title = title
        self.startedAt = startedAt
        self.cacheStatus = initialMessageCount > 0 ? .warm : .cold
        self.initialMessageCount = initialMessageCount
        self.peakMemoryMB = max(0, initialMemoryMB)
        if initialMessageCount > 0 {
            self.firstContentMs = 0
        }
    }

    public mutating func markFirstAppear(at now: Date = Date()) {
        guard firstAppearMs == nil else { return }
        firstAppearMs = elapsedMs(at: now)
    }

    public mutating func markFirstContent(at now: Date = Date()) {
        guard firstContentMs == nil else { return }
        firstContentMs = elapsedMs(at: now)
    }

    public mutating func markSettled(source: String, at now: Date = Date()) {
        if firstContentMs == nil {
            firstContentMs = elapsedMs(at: now)
        }
        if settledMs == nil {
            settledMs = elapsedMs(at: now)
            settledSource = source
        }
    }

    public mutating func recordSnapshotApply(reconfigured: Int = 0) {
        snapshotApplies += 1
        reconfigureCount += max(0, reconfigured)
    }

    public mutating func recordBannerFlip() {
        bannerFlips += 1
    }

    public mutating func recordScrollToBottom() {
        scrollToBottomCount += 1
    }

    public mutating func recordProjection(ms: Double) {
        lastProjectionMs = max(0, ms)
    }

    public mutating func observeMemory(mb: Int) {
        if mb > peakMemoryMB {
            peakMemoryMB = mb
        }
    }

    /// 供 `DiagnosticsReport` 直接渲染的键值对行。
    public func reportRows() -> [(String, String)] {
        var rows: [(String, String)] = [
            ("Cache", "\(cacheStatus.rawValue) (initial \(initialMessageCount) msgs)"),
            ("Timeline", timelineSummary())
        ]
        let proj = String(format: "%.2f ms", lastProjectionMs)
        rows.append(("Layout", "snapshots \(snapshotApplies) · reconfig \(reconfigureCount) · proj \(proj)"))
        rows.append(("Stability", "banner flips \(bannerFlips) · scrolls \(scrollToBottomCount) · peak \(peakMemoryMB) MB"))
        return rows
    }

    private func timelineSummary() -> String {
        var parts = ["open +0ms"]
        if let appear = firstAppearMs { parts.append("appear +\(appear)ms") }
        if let content = firstContentMs { parts.append("content +\(content)ms") }
        if let settled = settledMs {
            let src = settledSource ?? "unknown"
            parts.append("settled +\(settled)ms (\(src))")
        }
        return parts.joined(separator: " → ")
    }

    private func elapsedMs(at now: Date) -> Int {
        max(0, Int((now.timeIntervalSince(startedAt) * 1000).rounded()))
    }
}
