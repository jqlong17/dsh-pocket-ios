import XCTest
@testable import DSHKit

final class CrashSummaryTests: XCTestCase {
    func testFormatsCrashWithAllFields() {
        let crash = CrashSummary.Crash(exceptionType: 6, signal: 5, terminationReason: "Namespace SIGNAL, Code 0x5",
                                       topFrames: ["BackgroundRefresh.register()", "MainActor.assumeIsolated", "fatalError"])
        let lines = CrashSummary.format([crash])
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].contains("exception=6"))
        XCTAssertTrue(lines[0].contains("signal=5"))
        XCTAssertTrue(lines[0].contains("MainActor.assumeIsolated"))
    }

    func testTruncatesFrames() {
        let frames = (1...10).map { "frame\($0)" }
        let crash = CrashSummary.Crash(exceptionType: nil, signal: nil, terminationReason: nil, topFrames: frames)
        let line = CrashSummary.format([crash], maxFrames: 3)[0]
        XCTAssertTrue(line.contains("frame1"))
        XCTAssertTrue(line.contains("frame3"))
        XCTAssertFalse(line.contains("frame4"))
    }

    func testEmptyFramesAndNilFields() {
        let crash = CrashSummary.Crash(exceptionType: nil, signal: nil, terminationReason: nil, topFrames: [])
        XCTAssertEqual(CrashSummary.format([crash]), ["crash#1"])
    }

    func testMetricsLine() {
        let line = CrashSummary.metricsLine(launchSeconds: 0.84, memoryPeakMB: 132.4, hangSeconds: 2.2)
        XCTAssertTrue(line.contains("launch=0.84s"))
        XCTAssertTrue(line.contains("memPeak=132MB"))
        XCTAssertTrue(line.contains("hang=2.2s"))
    }
}
