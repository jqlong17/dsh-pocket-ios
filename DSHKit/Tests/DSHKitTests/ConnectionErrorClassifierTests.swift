import XCTest
@testable import DSHKit

final class ConnectionErrorClassifierTests: XCTestCase {
    func testHostNotFound() {
        XCTAssertEqual(ConnectionErrorClassifier.classify(urlErrorCode: URLError.cannotFindHost.rawValue, status: nil), .hostNotFound)
        XCTAssertEqual(ConnectionErrorClassifier.classify(urlErrorCode: URLError.dnsLookupFailed.rawValue, status: nil), .hostNotFound)
    }

    func testTLS() {
        XCTAssertEqual(ConnectionErrorClassifier.classify(urlErrorCode: URLError.secureConnectionFailed.rawValue, status: nil), .tls)
        XCTAssertEqual(ConnectionErrorClassifier.classify(urlErrorCode: URLError.serverCertificateUntrusted.rawValue, status: nil), .tls)
    }

    func testUnauthorizedWinsOverURLError() {
        XCTAssertEqual(ConnectionErrorClassifier.classify(urlErrorCode: URLError.timedOut.rawValue, status: 401), .unauthorized)
        XCTAssertEqual(ConnectionErrorClassifier.classify(urlErrorCode: nil, status: 403), .unauthorized)
    }

    func testNetwork() {
        XCTAssertEqual(ConnectionErrorClassifier.classify(urlErrorCode: URLError.timedOut.rawValue, status: nil), .network)
        XCTAssertEqual(ConnectionErrorClassifier.classify(urlErrorCode: URLError.notConnectedToInternet.rawValue, status: nil), .network)
    }

    func testInstanceMismatchHasPriority() {
        XCTAssertEqual(ConnectionErrorClassifier.classify(urlErrorCode: nil, status: 200, instanceMismatch: true), .instanceMismatch)
    }

    func testUnknownFallsBackToOther() {
        XCTAssertEqual(ConnectionErrorClassifier.classify(urlErrorCode: nil, status: nil), .other)
        XCTAssertEqual(ConnectionErrorClassifier.classify(urlErrorCode: 99999, status: 500), .other)
    }

    func testActionTextsAreActionable() {
        XCTAssertTrue(ConnectionErrorClassifier.action(for: .hostNotFound).contains("重新扫码"))
        XCTAssertTrue(ConnectionErrorClassifier.action(for: .unauthorized).contains("重新扫码"))
        XCTAssertTrue(ConnectionErrorClassifier.action(for: .tls).contains("https"))
    }
}
