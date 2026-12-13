import XCTest
@testable import DSHKit

final class BannerPresentationPolicyTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    func testFastConnectingHandshakeStaysHiddenDuringQuietWindow() {
        let vis = BannerPresentationPolicy.visibility(
            kind: .connecting,
            stateEnteredAt: t0,
            now: t0.addingTimeInterval(0.25)
        )
        XCTAssertEqual(vis, .hidden)

        let delay = BannerPresentationPolicy.remainingQuietDelay(
            kind: .connecting,
            stateEnteredAt: t0,
            now: t0.addingTimeInterval(0.25)
        )
        XCTAssertEqual(delay ?? -1, 3.75, accuracy: 0.01)
    }

    func testProlongedConnectingSurfacesAfterQuietWindow() {
        let vis = BannerPresentationPolicy.visibility(
            kind: .reconnecting,
            stateEnteredAt: t0,
            now: t0.addingTimeInterval(4.0)
        )
        XCTAssertEqual(vis, .connecting)
        XCTAssertNil(BannerPresentationPolicy.remainingQuietDelay(
            kind: .reconnecting,
            stateEnteredAt: t0,
            now: t0.addingTimeInterval(4.0)
        ))
    }

    func testDisconnectedShowsImmediatelyWithoutDelay() {
        let vis = BannerPresentationPolicy.visibility(
            kind: .disconnected,
            stateEnteredAt: t0,
            now: t0
        )
        XCTAssertEqual(vis, .disconnected)
        XCTAssertNil(BannerPresentationPolicy.remainingQuietDelay(
            kind: .disconnected,
            stateEnteredAt: t0,
            now: t0
        ))
    }

    func testConnectedAndIdleAreAlwaysHidden() {
        XCTAssertEqual(BannerPresentationPolicy.visibility(kind: .connected, stateEnteredAt: t0, now: t0.addingTimeInterval(30)), .hidden)
        XCTAssertEqual(BannerPresentationPolicy.visibility(kind: .idle, stateEnteredAt: t0, now: t0.addingTimeInterval(30)), .hidden)
    }

    func testDemoRespectsHideOverride() {
        XCTAssertEqual(BannerPresentationPolicy.visibility(kind: .demo, stateEnteredAt: t0, now: t0, hideDemoBanner: false), .demo)
        XCTAssertEqual(BannerPresentationPolicy.visibility(kind: .demo, stateEnteredAt: t0, now: t0, hideDemoBanner: true), .hidden)
    }
}
