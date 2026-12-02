import XCTest

/// 模块 05b：Demo 模式 UI 端到端（无需电脑/网络，覆盖发送、滚动回底、复制）。
final class DemoFlowUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// 演示 + 预置两台主机（A 有三条地址、B 一条），用来验证删除粒度。
    private func launchDemoHosts(settings: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DSH_DEMO"] = "1"
        app.launchEnvironment["DSH_DEMO_HOSTS"] = "1"
        app.launchEnvironment["DSH_RESET"] = "1"
        if settings { app.launchEnvironment["DSH_SETTINGS"] = "1" }
        app.launch()
        return app
    }

    /// 删除**一台主机**不能连累另一台（回归：用户以为删的是一条连接，结果整台没了）。
    func testDeleteOneHostKeepsOtherHost() {
        let app = launchDemoHosts(settings: true)
        let rowB = app.staticTexts["DSH 2 阿里云"].firstMatch
        XCTAssertTrue(rowB.waitForExistence(timeout: 15), "主机 B 没出现")
        rowB.swipeLeft()
        let del = app.buttons["删除整台"].firstMatch
        XCTAssertTrue(del.waitForExistence(timeout: 5), "左滑没有「删除整台」")
        del.tap()
        let confirm = app.alerts.buttons["删除"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "删除确认没出现")
        confirm.tap()
        XCTAssertFalse(app.staticTexts["DSH 2 阿里云"].waitForExistence(timeout: 3), "主机 B 应被删除")
        XCTAssertTrue(app.staticTexts["DSH 1 Mac"].exists, "删主机 B 连累了主机 A —— 这就是那个 bug")
    }

    /// 删除**一条地址**不能连累同一台机器的其它地址。
    func testDeleteOneAddressKeepsOtherAddresses() {
        let app = launchDemoHosts(settings: true)
        let del = app.buttons["endpoint-delete-https://demo-a.ts.net"].firstMatch
        XCTAssertTrue(del.waitForExistence(timeout: 15), "地址行没有独立的删除按钮")
        del.tap()
        let confirm = app.alerts.buttons["删除"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "删除地址没有确认")
        confirm.tap()
        XCTAssertFalse(app.buttons["endpoint-delete-https://demo-a.ts.net"].firstMatch.waitForExistence(timeout: 3),
                       "该地址应被删除")
        XCTAssertTrue(app.buttons["endpoint-delete-https://demo-a.trycloudflare.com"].firstMatch.exists,
                      "删一条地址连累了同主机的其它地址")
    }

    private func launchDemo(session: String = "demo-1", failedMessage: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DSH_DEMO"] = "1"
        app.launchEnvironment["DSH_RESET"] = "1"
        app.launchEnvironment["DSH_OPEN"] = session
        if failedMessage { app.launchEnvironment["DSH_DEMO_FAILED"] = "1" }
        app.launch()
        return app
    }

    func testSendMessageFromComposer() {
        let app = launchDemo()
        let field = app.textFields["composer-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 15), "输入框未出现")
        field.tap()
        field.typeText("UI 测试消息")
        let send = app.buttons["send-button"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()
        // 演示模式：1 秒后待发送气泡被示例回复替换，用回复文本确认发送链路成功。
        let reply = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "这是内置的示例回复")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 12), "发送后未出现示例回复，发送链路失败")
    }

    /// 真实会话：生成中发送应触发 steer（"已引导"或用户气泡立即出现）。
    /// 需要外部传入 TEST_RUNNER_LIVE_SESSION_ID，否则跳过。
    func testSendWhileTurnRunningUsesSteer() throws {
        guard let session = ProcessInfo.processInfo.environment["LIVE_SESSION_ID"], !session.isEmpty else {
            throw XCTSkip("未提供 LIVE_SESSION_ID")
        }
        let app = XCUIApplication()
        app.launchEnvironment["DSH_SERVER"] = ProcessInfo.processInfo.environment["LIVE_SERVER"] ?? ""
        app.launchEnvironment["DSH_PIN"] = ProcessInfo.processInfo.environment["LIVE_PIN"] ?? ""
        app.launchEnvironment["DSH_OPEN"] = session
        app.launch()

        let running = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "深度求索中")).firstMatch
        XCTAssertTrue(running.waitForExistence(timeout: 25), "turn 未处于运行状态")

        let field = app.textFields["composer-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("请先停一下，总结当前已完成的内容。")
        app.buttons["send-button"].tap()

        let sent = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "请先停一下")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 12), "steer 消息未出现在对话中")
    }



    /// 发送失败的消息要能删除：确认后气泡消失，不再只能重发。
    /// 回归：2026-11-25 用户反馈「失败的消息会一直存在，除非点重新发送」。
    func testDeleteFailedMessage() {
        let app = launchDemo(failedMessage: true)
        let delete = app.buttons["pending-delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 15), "失败消息没有删除按钮")
        XCTAssertTrue(app.staticTexts["发送失败"].exists)

        delete.tap()
        let confirmDelete = app.alerts.buttons["删除"].firstMatch
        XCTAssertTrue(confirmDelete.waitForExistence(timeout: 5), "删除确认弹窗未出现")
        confirmDelete.tap()

        XCTAssertFalse(app.staticTexts["发送失败"].waitForExistence(timeout: 3),
                       "确认删除后失败消息仍在")
        XCTAssertFalse(app.buttons["pending-delete"].exists, "删除按钮应随失败消息一起消失")
    }

    /// 删除确认可以取消：失败气泡与重发入口必须原样保留。
    func testDeleteFailedMessageCanCancel() {
        let app = launchDemo(failedMessage: true)
        let delete = app.buttons["pending-delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 15), "失败消息没有删除按钮")
        delete.tap()
        let cancel = app.alerts.buttons["取消"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "删除确认弹窗未出现")
        cancel.tap()
        XCTAssertTrue(app.staticTexts["发送失败"].exists, "取消删除后失败消息不应消失")
        XCTAssertTrue(app.buttons["pending-resend"].exists, "取消删除后重发入口应仍在")
    }

    /// 发送后输入框必须清空（回归：偶发残留已发送文字）。
    func testSendClearsComposer() {
        let app = launchDemo(session: "demo-1")
        let field = app.textFields["composer-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("清空测试")
        let send = app.buttons["send-button"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()
        // 空输入框的 value 会是占位符「发送消息」，因此断言"不再是刚发送的文字"。
        let cleared = NSPredicate(format: "value != %@", "清空测试")
        expectation(for: cleared, evaluatedWith: field)
        waitForExpectations(timeout: 8)
    }

    /// 草稿按会话隔离：切换会话再回来，原草稿应恢复。
    func testDraftIsPerSession() {
        let app = launchDemo(session: "demo-1")
        let field = app.textFields["composer-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 15), "输入框未出现")
        field.tap()
        field.typeText("草稿-会话1")

        // 返回列表
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let otherSession = app.staticTexts["插件市场里有什么好玩的"]
        XCTAssertTrue(otherSession.waitForExistence(timeout: 10), "会话列表未出现")
        otherSession.tap()
        let otherField = app.textFields["composer-field"]
        XCTAssertTrue(otherField.waitForExistence(timeout: 10))
        XCTAssertNotEqual(otherField.value as? String, "草稿-会话1", "不同会话不应共享草稿")

        // 回到原会话，草稿应恢复
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let original = app.staticTexts["做一个 iOS 版 DSH"]
        XCTAssertTrue(original.waitForExistence(timeout: 10))
        original.tap()
        let restored = app.textFields["composer-field"]
        XCTAssertTrue(restored.waitForExistence(timeout: 10))
        XCTAssertEqual(restored.value as? String, "草稿-会话1", "切回会话后草稿未恢复")
    }



    /// 发送后不允许出现「取消发送」红叉（已移除）。
    func testNoCancelSendButtonAfterSending() {
        let app = launchDemo()
        let field = app.textFields["composer-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap(); field.typeText("取消按钮回归测试")
        app.buttons["send-button"].tap()
        XCTAssertFalse(app.buttons["cancel-send"].waitForExistence(timeout: 2), "发送后不应出现取消发送按钮")
        XCTAssertTrue(app.buttons["send-button"].exists, "发送按钮应始终存在")
    }

    /// 发送后「回到底部」箭头不应立刻出现并盖住消息（0.9s 防抖 + 未读>5 才显示）。
    func testBackToBottomButtonHiddenRightAfterSend() {
        let app = launchDemo()
        let field = app.textFields["composer-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap(); field.typeText("箭头回归测试")
        app.buttons["send-button"].tap()
        XCTAssertFalse(app.buttons["back-to-bottom"].waitForExistence(timeout: 1.2), "发送后箭头不应立即出现")
    }

    /// 发送后的用户消息必须一直可见；并且排在助手回复上方。
    func testSentMessageStaysVisibleAndAboveReply() {
        let app = launchDemo()
        let field = app.textFields["composer-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap(); field.typeText("顺序回归测试")
        app.buttons["send-button"].tap()

        let sent = app.staticTexts["顺序回归测试"]
        XCTAssertTrue(sent.waitForExistence(timeout: 5), "发送后气泡未出现")
        let reply = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "这是内置的示例回复")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 12), "未出现示例回复")
        XCTAssertTrue(sent.exists, "回复到达后用户消息不应消失")
        XCTAssertLessThan(sent.frame.minY, reply.frame.minY, "用户消息应排在回复上方")
    }
    /// 回归：消息正文是单一可选中文本；表格内容必须在里面；长按进入系统选择。
    func testLongPressStartsNativeSelection() {
        let app = XCUIApplication()
        app.launchEnvironment["DSH_DEMO"] = "1"
        app.launchEnvironment["DSH_RESET"] = "1"
        app.launchEnvironment["DSH_OPEN"] = "demo-1"
        app.launch()
        // 找到含表格的那条助手消息（按内容定位，不依赖顺序）
        let candidates = app.textViews.matching(identifier: "message-selectable-text")
        XCTAssertTrue(candidates.firstMatch.waitForExistence(timeout: 15), "消息正文不是可选中文本视图")
        var target: XCUIElement?
        for index in 0..<candidates.count {
            let element = candidates.element(boundBy: index)
            let value = (element.value as? String) ?? ""
            if value.contains("dsh-pocket-ios") {
                target = element
                break
            }
        }
        let textView = try? XCTUnwrap(target)
        XCTAssertNotNil(textView, "没有找到含表格内容的可选中文本")
        guard let textView else { return }
        textView.press(forDuration: 1.2)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "after-long-press"; shot.lifetime = .keepAlways; add(shot)
        // 系统编辑菜单：iOS 在 XCUITest 里暴露为 menuItems（不同系统版本也可能是 buttons）
        let menuItem = app.menuItems.firstMatch
        let fallback = app.buttons.matching(
            NSPredicate(format: "label IN %@", ["Copy", "拷贝", "全选", "Select All"])
        ).firstMatch
        XCTAssertTrue(menuItem.waitForExistence(timeout: 3) || fallback.waitForExistence(timeout: 2),
                      "长按没有进入系统文本选择")
        XCTAssertFalse(app.buttons["选择文本"].exists, "长按菜单应该已经删除")
    }

}
