import XCTest
@testable import DSHKit

final class InstanceIdentityTests: XCTestCase {
    // K5：响应头规范化
    func testBlankHeaderIsNil() {
        XCTAssertNil(InstanceIdentity.normalize(header: "   "))
        XCTAssertNil(InstanceIdentity.normalize(header: ""))
        XCTAssertNil(InstanceIdentity.normalize(header: nil))
    }

    func testTrimsAndCapsLength() {
        XCTAssertEqual(InstanceIdentity.normalize(header: " abc-123 "), "abc-123")
        let long = String(repeating: "x", count: 200)
        XCTAssertEqual(InstanceIdentity.normalize(header: long)?.count, 64)
    }

    // K4：归组键优先 instanceId，其次机器名
    func testGroupingKeyPrefersInstanceId() {
        XCTAssertEqual(InstanceIdentity.groupingKey(instanceId: "i-1", machineName: "mac"), "i-1")
        XCTAssertEqual(InstanceIdentity.groupingKey(instanceId: nil, machineName: "mac"), "mac")
        XCTAssertNil(InstanceIdentity.groupingKey(instanceId: nil, machineName: nil))
        XCTAssertEqual(InstanceIdentity.groupingKey(instanceId: "  ", machineName: "mac"), "mac")
    }

    func testServiceIdentityParseReadsBodyAndHeaders() {
        // 兼容当前运行中的旧版插件：whoami JSON 仅含 instanceId/kind，machineName 来自 x-dsh-machine 响应头
        let legacyBody = Data(#"{"ok":true,"value":{"instanceId":"inst-mac-1","kind":"DSH","protocol":1}}"#.utf8)
        let parsed = DSHServiceIdentity.parse(
            data: legacyBody,
            headers: ["X-DSH-Machine": "ruskadeMacBook-Pro.local", "X-DSH-Instance": "inst-mac-1"]
        )
        XCTAssertEqual(parsed.instanceId, "inst-mac-1")
        XCTAssertEqual(parsed.kind, "dsh")
        XCTAssertEqual(parsed.machineName, "ruskadeMacBook-Pro.local")
    }

    func testServiceIdentityParsePrefersBodyFieldsWithHeaderFallback() {
        let body = Data(#"{"ok":true,"value":{"instanceId":"agy-acp-mac","kind":"acp","machineName":"Antigravity (Mac)"}}"#.utf8)
        let parsed = DSHServiceIdentity.parse(
            data: body,
            headers: ["x-dsh-machine": "other-header"]
        )
        XCTAssertEqual(parsed.instanceId, "agy-acp-mac")
        XCTAssertEqual(parsed.kind, "acp")
        XCTAssertEqual(parsed.machineName, "Antigravity (Mac)")

        let headerOnly = DSHServiceIdentity.parse(
            data: Data("not-json".utf8),
            headers: ["x-dsh-instance": "inst-hdr", "x-dsh-machine": "Mac.local"]
        )
        XCTAssertEqual(headerOnly.instanceId, "inst-hdr")
        XCTAssertNil(headerOnly.kind)
        XCTAssertEqual(headerOnly.machineName, "Mac.local")
    }

    func testServiceIdentityProbeDistinguishesReachableOldPluginAndGateway5xx() {
        // 200 正常响应：可达且可进入 Pro 门禁
        let okData = Data(#"{"ok":true,"value":{"instanceId":"inst-1","kind":"dsh"}}"#.utf8)
        let okProbe = DSHServiceIdentityProbe.fromHTTPResponse(
            statusCode: 200,
            data: okData,
            headers: ["x-dsh-machine": "Mac.local"]
        )
        XCTAssertTrue(okProbe.allowsProGateEvaluation)
        XCTAssertEqual(okProbe.identity, DSHServiceIdentity(instanceId: "inst-1", kind: "dsh", machineName: "Mac.local"))

        // 404 老插件（无 /whoami），若响应头带 x-dsh-machine/x-dsh-instance 仍尽力提取
        let legacy404WithHeaders = DSHServiceIdentityProbe.fromHTTPResponse(
            statusCode: 404,
            data: Data(#"{"ok":false}"#.utf8),
            headers: ["x-dsh-machine": "Mac.local", "x-dsh-instance": "inst-1"]
        )
        XCTAssertTrue(legacy404WithHeaders.allowsProGateEvaluation)
        XCTAssertEqual(legacy404WithHeaders.identity, DSHServiceIdentity(instanceId: "inst-1", kind: nil, machineName: "Mac.local"))

        // 404 老插件（无任何头）：可达但无身份
        let legacy404Empty = DSHServiceIdentityProbe.fromHTTPResponse(
            statusCode: 404,
            data: Data("Not Found".utf8),
            headers: [:]
        )
        XCTAssertTrue(legacy404Empty.allowsProGateEvaluation)
        XCTAssertEqual(legacy404Empty.identity, DSHServiceIdentity())

        // 502/530 网关或隧道下线（无身份头）：视为上游不可达，绝不进入 Pro 门禁
        let gateway502 = DSHServiceIdentityProbe.fromHTTPResponse(
            statusCode: 502,
            data: Data("Bad Gateway".utf8),
            headers: [:]
        )
        XCTAssertFalse(gateway502.allowsProGateEvaluation)
        XCTAssertNil(gateway502.identity)

        let cf530 = DSHServiceIdentityProbe.fromHTTPResponse(
            statusCode: 530,
            data: Data("Origin DNS Error".utf8),
            headers: [:]
        )
        XCTAssertFalse(cf530.allowsProGateEvaluation)
    }
}
