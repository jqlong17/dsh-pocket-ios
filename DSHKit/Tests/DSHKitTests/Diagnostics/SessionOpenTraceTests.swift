import XCTest
@testable import DSHKit

final class SessionOpenTraceTests: XCTestCase {
    func testWarmOpenMarksZeroMsFirstContentAndFormatsReport() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var trace = SessionOpenTrace(sessionId: "s1", title: "Demo", startedAt: t0, initialMessageCount: 18, initialMemoryMB: 62)
        XCTAssertEqual(trace.cacheStatus, .warm)
        XCTAssertEqual(trace.firstContentMs, 0)

        trace.markFirstAppear(at: t0.addingTimeInterval(0.012))
        trace.markSettled(source: "cache", at: t0.addingTimeInterval(0.015))
        trace.recordSnapshotApply(reconfigured: 0)
        trace.recordProjection(ms: 0.42)
        trace.observeMemory(mb: 68)

        let rows = Dictionary(uniqueKeysWithValues: trace.reportRows())
        XCTAssertEqual(rows["Cache"], "warm (initial 18 msgs)")
        XCTAssertEqual(rows["Timeline"], "open +0ms → appear +12ms → content +0ms → settled +15ms (cache)")
        XCTAssertEqual(rows["Layout"], "snapshots 1 · reconfig 0 · proj 0.42 ms")
        XCTAssertEqual(rows["Stability"], "banner flips 0 · scrolls 0 · peak 68 MB")
    }

    func testColdOpenTracksMilestonesOnceAndCountsInstabilitySignals() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var trace = SessionOpenTrace(sessionId: "s2", title: "Cold", startedAt: t0, initialMessageCount: 0, initialMemoryMB: 55)
        XCTAssertEqual(trace.cacheStatus, .cold)
        XCTAssertNil(trace.firstContentMs)

        trace.markFirstAppear(at: t0.addingTimeInterval(0.008))
        trace.markFirstAppear(at: t0.addingTimeInterval(0.500)) // idempotent
        trace.markFirstContent(at: t0.addingTimeInterval(0.185))
        trace.markSettled(source: "snapshot", at: t0.addingTimeInterval(0.190))
        trace.recordBannerFlip()
        trace.recordScrollToBottom()
        trace.recordSnapshotApply(reconfigured: 2)
        trace.observeMemory(mb: 74)
        trace.observeMemory(mb: 60) // peak must stay 74

        XCTAssertEqual(trace.firstAppearMs, 8)
        XCTAssertEqual(trace.firstContentMs, 185)
        XCTAssertEqual(trace.settledMs, 190)
        XCTAssertEqual(trace.peakMemoryMB, 74)
        XCTAssertEqual(trace.bannerFlips, 1)
        XCTAssertEqual(trace.scrollToBottomCount, 1)
    }
}
