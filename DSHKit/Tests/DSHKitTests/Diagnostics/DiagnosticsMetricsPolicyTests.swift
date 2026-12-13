import XCTest
@testable import DSHKit

final class DiagnosticsMetricsPolicyTests: XCTestCase {
    func testLiveSignalSummaryWithMultipleFrames() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let t1 = t0.addingTimeInterval(0.5)
        let t2 = t0.addingTimeInterval(2.0)
        let now = t0.addingTimeInterval(2.25)

        let summary = DiagnosticsMetricsPolicy.summarizeLiveSignal(
            frameTimes: [t0, t1, t2],
            lastFrameAt: t2,
            now: now
        )
        XCTAssertEqual(summary.frameCount, 3)
        XCTAssertEqual(summary.avgGapMs, 1000)
        XCTAssertEqual(summary.maxGapMs, 1500)
        XCTAssertEqual(summary.sinceLastFrameMs, 250)
        XCTAssertEqual(summary.ratePerSecond ?? -1, 1.0, accuracy: 0.01)

        let rows = DiagnosticsMetricsPolicy.liveSignalRows(from: summary)
        XCTAssertEqual(rows.count, 5)
        XCTAssertEqual(rows[0].1, "3 / 120 (ring buffer)")
        XCTAssertEqual(rows[4].1, "250 ms")
    }

    func testLiveSignalSummaryWithSingleFrameOmitsRateAndGaps() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let summary = DiagnosticsMetricsPolicy.summarizeLiveSignal(
            frameTimes: [t0],
            lastFrameAt: t0,
            now: t0.addingTimeInterval(1.5)
        )
        let rows = DiagnosticsMetricsPolicy.liveSignalRows(from: summary)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[1].1, "1500 ms")
    }

    func testNetworkLabelAndRounding() {
        let start = Date(timeIntervalSince1970: 500)
        XCTAssertEqual(
            DiagnosticsMetricsPolicy.networkLabel(reportLabel: "reconnecting", isDownState: true, downSince: start, now: start.addingTimeInterval(12.8)),
            "reconnecting 12s"
        )
        XCTAssertEqual(
            DiagnosticsMetricsPolicy.networkLabel(reportLabel: "connected", isDownState: false, downSince: start, now: start.addingTimeInterval(12.8)),
            "connected"
        )
        XCTAssertEqual(DiagnosticsMetricsPolicy.renderModeLabel(showToolProcess: false), "compact")
        XCTAssertEqual(DiagnosticsMetricsPolicy.renderModeLabel(showToolProcess: true), "full")
        XCTAssertEqual(DiagnosticsMetricsPolicy.roundOneDecimal(1.26), 1.3)
        XCTAssertEqual(DiagnosticsMetricsPolicy.roundThreeDecimals(0.1236), 0.124)
    }
}
