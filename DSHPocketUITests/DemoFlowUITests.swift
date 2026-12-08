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

    /// 删除**一条地址**不能连累同一台机器的其它地址（地址管理收拢在主机的 ⓘ 详情页内）。
    func testDeleteOneAddressKeepsOtherAddresses() {
        let app = launchDemoHosts(settings: true)
        let infoButton = app.buttons["host-info-DSH 1 Mac"].firstMatch
        XCTAssertTrue(infoButton.waitForExistence(timeout: 15), "主机 A 缺少 ⓘ 详情入口")
        infoButton.tap()
        let del = app.buttons["endpoint-delete-https://demo-a.ts.net"].firstMatch
        XCTAssertTrue(del.waitForExistence(timeout: 10), "主机详情页里地址行没有独立的删除按钮")
        del.tap()
        let confirm = app.alerts.buttons["删除"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "删除地址没有确认")
        confirm.tap()
        XCTAssertFalse(app.buttons["endpoint-delete-https://demo-a.ts.net"].firstMatch.waitForExistence(timeout: 3),
                       "该地址应被删除")
        XCTAssertTrue(app.buttons["endpoint-delete-https://demo-a.trycloudflare.com"].firstMatch.exists,
                      "删一条地址连累了同主机的其它地址")
    }

    /// 设置 Tab 必须与会话 Tab 统一：紧凑 inline 顶部导航栏、一机一行无原始 URL 噪音，且列表底边与悬浮 TabBar 保留 >= 10pt 呼吸间距。
    func testSettingsTabHasNoTabBarOverlapAndMatchesInlineChrome() {
        let app = launchDemoHosts(settings: true)
        let navBar = app.navigationBars.firstMatch
        XCTAssertTrue(navBar.waitForExistence(timeout: 15), "设置页导航栏未出现")
        let firstHeader = app.staticTexts["电脑与连接"].firstMatch
        XCTAssertTrue(firstHeader.waitForExistence(timeout: 10), "设置页首组标题未出现")

        // inline 导航栏高度紧凑（<= 64pt），不得退回高 ~96pt 的 .large 大标题栏导致切 Tab 跳动
        XCTAssertLessThanOrEqual(
            navBar.frame.height,
            64,
            "设置 Tab 导航栏高度 \(navBar.frame.height) 超过 inline 上限，说明仍在使用 .large 大标题"
        )

        // Wi-Fi 式一机一行：首页不得直接摊开原始 URL，应提供 ⓘ 详情入口
        XCTAssertTrue(app.buttons["host-info-DSH 1 Mac"].firstMatch.waitForExistence(timeout: 5), "主机 A 应显示 ⓘ 详情入口")
        XCTAssertFalse(app.staticTexts["http://192.168.1.10:3093"].exists, "设置首页不应直接铺开原始 URL")

        // 底部 TabBar 存在，且设置列表容器底边必须与 TabBar 顶边保持 >= 10pt 呼吸间距（消除擦边局促与重叠）
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 5), "底部 TabBar 未出现")
        let settingsList = app.collectionViews["settings-root-list"].firstMatch.exists
            ? app.collectionViews["settings-root-list"].firstMatch
            : app.tables["settings-root-list"].firstMatch
        XCTAssertTrue(settingsList.waitForExistence(timeout: 5), "设置根列表容器未出现")
        XCTAssertLessThanOrEqual(
            settingsList.frame.maxY,
            tabBar.frame.minY - 10,
            "设置根列表底边 \(settingsList.frame.maxY) 距离底部 TabBar(\(tabBar.frame.minY)) 不足 10pt 缓冲"
        )
        // 可见文字标签不得与 TabBar 相交
        for label in ["外观与阅读", "提醒与发送", "语言"] {
            let text = app.staticTexts[label].firstMatch
            XCTAssertTrue(text.waitForExistence(timeout: 3), "设置项「\(label)」未显示")
            XCTAssertFalse(
                text.frame.intersects(tabBar.frame),
                "设置项「\(label)」(\(text.frame)) 与底部 TabBar(\(tabBar.frame)) 重叠"
            )
        }

        // 扫码添加下方应有「手动添加」入口，点击可弹出地址/密码表单并正常取消关闭
        let manualAdd = app.buttons["settings-manual-add-row"].firstMatch.exists
            ? app.buttons["settings-manual-add-row"].firstMatch
            : app.staticTexts["手动添加"].firstMatch
        XCTAssertTrue(manualAdd.waitForExistence(timeout: 3), "设置页应显示「手动添加」入口")
        manualAdd.tap()
        XCTAssertTrue(app.textFields["manual-add-address"].waitForExistence(timeout: 5), "手动添加弹窗的地址输入框未出现")
        XCTAssertTrue(app.buttons["manual-add-submit"].waitForExistence(timeout: 3), "手动添加弹窗的连接按钮未出现")
        XCTAssertTrue(app.buttons["manual-add-copy-acp-cmd"].waitForExistence(timeout: 3), "手动添加弹窗的反重力一键命令复制按钮未出现")
        app.buttons["manual-add-cancel"].tap()
        XCTAssertTrue(firstHeader.waitForExistence(timeout: 5), "关闭手动添加弹窗后应回到设置页")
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

    /// B 方案回归：平时是旧渲染；长按该条切换为可选中文本并选中手指下的词。
    func testLongPressSwitchesToSelectableText() {
        let app = XCUIApplication()
        app.launchEnvironment["DSH_DEMO"] = "1"
        app.launchEnvironment["DSH_RESET"] = "1"
        app.launchEnvironment["DSH_OPEN"] = "demo-1"
        app.launch()
        let before = XCTAttachment(screenshot: app.screenshot()); before.name = "before"; before.lifetime = .keepAlways; add(before)
        // 选一条靠后的文字（引用行），用来验证定位不是永远落在第一行
        let target = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "加浅色底")).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 15), "示例消息没出现")
        target.press(forDuration: 0.8)
        let select = app.buttons["选择文本"].firstMatch
        XCTAssertTrue(select.waitForExistence(timeout: 5), "长按没有弹出菜单")
        select.tap()
        let textView = app.textViews["message-selectable-text"].firstMatch
        XCTAssertTrue(textView.waitForExistence(timeout: 5), "选「选择文本」后没有切换")
        let after = XCTAttachment(screenshot: app.screenshot()); after.name = "after"; after.lifetime = .keepAlways; add(after)
    }

    /// 回归：已选中一条消息时，长按另一条应切换过去（不是没反应）。
    func testLongPressSwitchesSelectionToAnotherMessage() {
        let app = XCUIApplication()
        app.launchEnvironment["DSH_DEMO"] = "1"
        app.launchEnvironment["DSH_RESET"] = "1"
        app.launchEnvironment["DSH_OPEN"] = "demo-1"
        app.launch()
        let first = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "加浅色底")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15), "第一条消息没出现")
        first.press(forDuration: 0.8)
        let menuSelect = app.buttons["选择文本"].firstMatch
        XCTAssertTrue(menuSelect.waitForExistence(timeout: 5), "第一条长按没有菜单")
        menuSelect.tap()
        let selectable = app.textViews["message-selectable-text"].firstMatch
        XCTAssertTrue(selectable.waitForExistence(timeout: 5), "第一条没有进入选择模式")
        XCTAssertTrue(((selectable.value as? String) ?? "").contains("加浅色底"), "进入的不是第一条")

        // 换一条**真正不同**的消息（「搞定了…」和「加浅色底…」是同一条消息里的两段）
        let second = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "万物皆插件")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 5), "第二条消息没出现")
        second.press(forDuration: 0.8)
        let menuSelect2 = app.buttons["选择文本"].firstMatch
        XCTAssertTrue(menuSelect2.waitForExistence(timeout: 5), "第二条长按没有菜单")
        menuSelect2.tap()
        let switched = app.textViews["message-selectable-text"].firstMatch
        XCTAssertTrue(switched.waitForExistence(timeout: 5), "第二条没有进入选择模式")
        XCTAssertTrue(((switched.value as? String) ?? "").contains("万物皆插件"), "选择没有切换到第二条")
    }

    /// 回归：进入选择模式后，长按正文应该是「选词」，不能再弹回长按菜单。
    func testLongPressInsideSelectionDoesNotShowMenu() {
        let app = XCUIApplication()
        app.launchEnvironment["DSH_DEMO"] = "1"
        app.launchEnvironment["DSH_RESET"] = "1"
        app.launchEnvironment["DSH_OPEN"] = "demo-1"
        app.launch()
        let target = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "加浅色底")).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 15), "示例消息没出现")
        target.press(forDuration: 0.8)
        let select = app.buttons["选择文本"].firstMatch
        XCTAssertTrue(select.waitForExistence(timeout: 5), "长按没有弹出菜单")
        select.tap()
        let textView = app.textViews["message-selectable-text"].firstMatch
        XCTAssertTrue(textView.waitForExistence(timeout: 5), "没有进入选择模式")

        // 选择模式内再长按：菜单不应出现，文本视图要还在
        textView.press(forDuration: 0.9)
        XCTAssertFalse(app.buttons["选择文本"].waitForExistence(timeout: 1.5),
                       "选择模式里长按又弹出了菜单")
        XCTAssertTrue(app.textViews["message-selectable-text"].firstMatch.exists,
                      "选择模式被菜单打断")
    }

}
