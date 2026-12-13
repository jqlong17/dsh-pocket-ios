import XCTest
@testable import DSHKit

final class AgentPresetProtocolTests: XCTestCase {
    func testMethodAndNamespaceConstantsMatchOfficialDSH() {
        // 必须用斜杠，且与 deepseek-harness 的 Typert Remote 注册名完全一致。
        XCTAssertEqual(AgentPresetSetting.listMethod, "agentPresets/list")
        XCTAssertEqual(AgentPresetSetting.selectMethod, "agentPresets/select")
        XCTAssertEqual(AgentPresetSetting.readMethod, "agentPresets/read")
        XCTAssertEqual(AgentPresetSetting.composedMethod, "agentPresets/composed")
        XCTAssertEqual(AgentPresetSetting.settingsUpdateMethod, "settings/update")
        XCTAssertEqual(AgentPresetSetting.settingsNamespace, "agent-preset-registry")
        XCTAssertEqual(AgentPresetSetting.selectedDefaultField, "selectedDefault")
    }

    func testParseRosterPreservesOrderAndClassifiesBuiltInVsCustom() {
        let payload: [String: Any] = [
            "presets": [
                ["id": "standard", "isDefault": true],
                ["id": "chat", "isDefault": false],
                ["id": "ptc", "isDefault": false],
                ["id": "minimal", "isDefault": false],
                ["id": "cordis", "isDefault": false],
                [
                    "id": "my-custom",
                    "isDefault": false,
                    "name": "研究助手",
                    "description": "专注论文与笔记整理",
                ],
                [
                    "id": "ptc",
                    "isDefault": false,
                    "name": "重复项应被忽略",
                ],
                [
                    "id": "broken-one",
                    "isDefault": false,
                    "name": "坏掉的预设",
                    "broken": "missing service foo",
                ],
                [
                    "id": "   ",
                    "isDefault": false,
                ],
            ]
        ]

        let roster = AgentPresetSetting.parseRoster(from: payload)
        XCTAssertEqual(roster.map(\.id), ["standard", "chat", "ptc", "minimal", "cordis", "my-custom", "broken-one"])

        XCTAssertTrue(roster[0].isBuiltIn)
        XCTAssertTrue(roster[0].isDefault)
        XCTAssertFalse(roster[0].isBroken)

        XCTAssertTrue(roster[2].isBuiltIn)
        XCTAssertEqual(roster[2].builtInKind, .ptc)

        XCTAssertTrue(roster[4].isBuiltIn)
        XCTAssertEqual(roster[4].builtInKind, .cordis)

        XCTAssertFalse(roster[5].isBuiltIn)
        XCTAssertEqual(roster[5].name, "研究助手")
        XCTAssertEqual(roster[5].description, "专注论文与笔记整理")

        XCTAssertTrue(roster[6].isBroken)
        XCTAssertEqual(roster[6].broken, "missing service foo")
        XCTAssertEqual(AgentPresetSetting.defaultPresetId(in: roster), "standard")
    }

    func testNamedOverrideOfBuiltInIdCountsAsCustom() {
        // 对齐官方 display.ts：自带 name 的覆盖声明拥有自己的文案，不走内置字典翻译。
        let payload: [String: Any] = [
            "presets": [
                ["id": "ptc", "isDefault": true, "name": "我的 PTC", "description": "自定义工具组合"]
            ]
        ]
        let roster = AgentPresetSetting.parseRoster(from: payload)
        XCTAssertEqual(roster.count, 1)
        XCTAssertFalse(roster[0].isBuiltIn)
        XCTAssertEqual(roster[0].name, "我的 PTC")
    }

    func testBlankOptionalStringsNormalizeToNil() {
        let payload: [String: Any] = [
            "presets": [
                ["id": "standard", "isDefault": true, "name": "   ", "description": "", "broken": " "]
            ]
        ]
        let roster = AgentPresetSetting.parseRoster(from: payload)
        XCTAssertEqual(roster.count, 1)
        XCTAssertNil(roster[0].name)
        XCTAssertNil(roster[0].description)
        XCTAssertNil(roster[0].broken)
        XCTAssertTrue(roster[0].isBuiltIn)
        XCTAssertFalse(roster[0].isBroken)
    }

    func testUpdateDefaultArgsMatchSettingsControllerSignature() {
        let args = AgentPresetSetting.updateDefaultArgs(presetId: "ptc")
        XCTAssertEqual(args["ns"] as? String, "agent-preset-registry")
        let patch = args["patch"] as? [String: Any]
        XCTAssertEqual(patch?["selectedDefault"] as? String, "ptc")
    }

    func testSelectSessionArgsMatchAgentPresetRegistryWireNames() {
        // Wire 签名：agentId + agentPreset（packages/preset/agent-preset-registry/lib/typert.host.js）。
        let args = AgentPresetSetting.selectSessionArgs(sessionId: "session-1", presetId: "cordis")
        XCTAssertEqual(args["agentId"] as? String, "session-1")
        XCTAssertEqual(args["agentPreset"] as? String, "cordis")
    }

    func testApplyingDefaultMarksOnlyTargetPreset() {
        let updated = AgentPresetSetting.applyingDefault("cordis", to: AgentPresetSetting.demoPresets)
        XCTAssertEqual(AgentPresetSetting.defaultPresetId(in: updated), "cordis")
        XCTAssertEqual(updated.filter(\.isDefault).map(\.id), ["cordis"])
    }

    func testUnavailableErrorDetection() {
        XCTAssertTrue(AgentPresetSetting.isUnavailableError(message: "gateway/invocation-unavailable: agentPresets/list"))
        XCTAssertTrue(AgentPresetSetting.isUnavailableError(message: "Unknown method agentPresets/list"))
        XCTAssertTrue(AgentPresetSetting.isUnavailableError(message: "Method not found"))
        XCTAssertFalse(AgentPresetSetting.isUnavailableError(message: "settings namespace conflict"))
        XCTAssertFalse(AgentPresetSetting.isUnavailableError(message: nil))
    }

    func testDemoPresetsIncludeCoreOfficialModes() {
        let ids = AgentPresetSetting.demoPresets.map(\.id)
        XCTAssertEqual(ids, ["standard", "chat", "ptc", "minimal", "cordis"])
        XCTAssertEqual(AgentPresetSetting.defaultPresetId(in: AgentPresetSetting.demoPresets), "standard")
    }

    func testDSHClientListAndUpdateDefaultWireRoundTrip() async throws {
        let transport = MockHTTPTransport { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/agentPresets/list") {
                let json = """
                {"result":{"ok":true,"value":{"presets":[
                  {"id":"standard","isDefault":false},
                  {"id":"ptc","isDefault":true},
                  {"id":"cordis","isDefault":false}
                ]}}}
                """
                return .init(status: 200, body: Data(json.utf8), headers: [:])
            }
            if path.hasSuffix("/api/settings/update") {
                let json = """
                {"result":{"ok":true,"value":{"ns":"agent-preset-registry","revision":3,"value":{"selectedDefault":"cordis"}}}}
                """
                return .init(status: 200, body: Data(json.utf8), headers: [:])
            }
            if path.hasSuffix("/api/agentPresets/select") {
                // 官方 agentPresets/select 返回字符串（非字典），必须用 rpcVoid 兼容。
                let json = """
                {"result":{"ok":true,"value":"cordis"}}
                """
                return .init(status: 200, body: Data(json.utf8), headers: [:])
            }
            return .init(status: 404, body: Data("{}".utf8), headers: [:])
        }

        let client = DSHClient(baseURL: URL(string: "http://127.0.0.1:3095")!, http: transport)

        let listValue = try await client.rpc(method: AgentPresetSetting.listMethod, args: [:])
        let presets = AgentPresetSetting.parseRoster(from: listValue)
        XCTAssertEqual(presets.map(\.id), ["standard", "ptc", "cordis"])
        XCTAssertEqual(AgentPresetSetting.defaultPresetId(in: presets), "ptc")

        let updateValue = try await client.rpc(
            method: AgentPresetSetting.settingsUpdateMethod,
            args: AgentPresetSetting.updateDefaultArgs(presetId: "cordis")
        )
        XCTAssertEqual(updateValue["ns"] as? String, "agent-preset-registry")

        try await client.rpcVoid(
            method: AgentPresetSetting.selectMethod,
            args: AgentPresetSetting.selectSessionArgs(sessionId: "session-blank-1", presetId: "cordis")
        )

        XCTAssertEqual(transport.requests.count, 3)
        // 验证 settings/update 请求体 args 精确包含 ns + patch.selectedDefault
        let updateBody = try XCTUnwrap(transport.requests[1].httpBody)
        let updateJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: updateBody) as? [String: Any])
        let updateArgs = (updateJSON["payload"] as? [String: Any])?["args"] as? [String: Any]
        XCTAssertEqual(updateArgs?["ns"] as? String, "agent-preset-registry")
        XCTAssertEqual((updateArgs?["patch"] as? [String: Any])?["selectedDefault"] as? String, "cordis")

        // 验证 agentPresets/select 请求体 args 精确包含 agentId + agentPreset
        let selectBody = try XCTUnwrap(transport.requests[2].httpBody)
        let selectJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: selectBody) as? [String: Any])
        let selectArgs = (selectJSON["payload"] as? [String: Any])?["args"] as? [String: Any]
        XCTAssertEqual(selectArgs?["agentId"] as? String, "session-blank-1")
        XCTAssertEqual(selectArgs?["agentPreset"] as? String, "cordis")
    }

    func testDSHClientInvocationUnavailableClassifiedAsUnsupported() async {
        let transport = MockHTTPTransport { _ in
            let json = """
            {"result":{"ok":false,"error":{"code":"gateway/invocation-unavailable","message":"gateway/invocation-unavailable: agentPresets/list"}}}
            """
            return .init(status: 200, body: Data(json.utf8), headers: [:])
        }
        let client = DSHClient(baseURL: URL(string: "http://127.0.0.1:3095")!, http: transport)
        do {
            _ = try await client.rpc(method: AgentPresetSetting.listMethod, args: [:])
            XCTFail("expected error")
        } catch let DSHError.server(_, message) {
            XCTAssertTrue(AgentPresetSetting.isUnavailableError(message: message))
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }
}
