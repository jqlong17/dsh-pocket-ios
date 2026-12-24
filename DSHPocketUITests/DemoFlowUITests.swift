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
        let firstHeader = app.staticTexts["DSH 电脑与连接"].firstMatch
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
        // 首屏可见文字标签不得与 TabBar 相交
        for label in ["DSH 电脑与连接", "ACP 多 Agent", "外观与阅读"] {
            let text = app.staticTexts[label].firstMatch
            XCTAssertTrue(text.waitForExistence(timeout: 3), "设置项「\(label)」未显示")
            XCTAssertFalse(
                text.frame.intersects(tabBar.frame),
                "设置项「\(label)」(\(text.frame)) 与底部 TabBar(\(tabBar.frame)) 重叠"
            )
        }

        // ACP 多 Agent 独立入口应位于设置根页
        let acpRow = app.buttons["settings-acp-connect-row"].firstMatch.exists
            ? app.buttons["settings-acp-connect-row"].firstMatch
            : app.staticTexts["连接 ACP Agent"].firstMatch
        XCTAssertTrue(acpRow.waitForExistence(timeout: 3), "设置页应显示「连接 ACP Agent」入口")

        // 扫码添加下方应有「手动添加」入口，点击可弹出地址/密码表单并正常取消关闭
        let manualAdd = app.buttons["settings-manual-add-row"].firstMatch.exists
            ? app.buttons["settings-manual-add-row"].firstMatch
            : app.staticTexts["手动添加"].firstMatch
        XCTAssertTrue(manualAdd.waitForExistence(timeout: 3), "设置页应显示「手动添加」入口")
        manualAdd.tap()
        XCTAssertTrue(app.textFields["manual-add-address"].waitForExistence(timeout: 5), "手动添加弹窗的地址输入框未出现")
        XCTAssertTrue(app.buttons["manual-add-submit"].waitForExistence(timeout: 3), "手动添加弹窗的连接按钮未出现")
        app.buttons["manual-add-cancel"].tap()
        XCTAssertTrue(firstHeader.waitForExistence(timeout: 5), "关闭手动添加弹窗后应回到设置页")

        // 向下滚动后，底部「语言」项也应正常可见且不与 TabBar 重叠
        settingsList.swipeUp()
        let langText = app.staticTexts["语言"].firstMatch
        XCTAssertTrue(langText.waitForExistence(timeout: 5), "滚动后设置项「语言」未显示")
        XCTAssertFalse(
            langText.frame.intersects(tabBar.frame),
            "设置项「语言」(\(langText.frame)) 与底部 TabBar(\(tabBar.frame)) 重叠"
        )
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

    /// A 方案回归：平时是富文本渲染；长按该条直接进入可选中文本并显示底部操作条（不再弹「选择文本」菜单）。
    func testLongPressSwitchesToSelectableText() {
        let app = XCUIApplication()
        app.launchEnvironment["DSH_DEMO"] = "1"
        app.launchEnvironment["DSH_RESET"] = "1"
        app.launchEnvironment["DSH_OPEN"] = "demo-1"
        app.launch()
        let before = XCTAttachment(screenshot: app.screenshot()); before.name = "before"; before.lifetime = .keepAlways; add(before)
        // 选一条靠后的文字（引用行），用来验证定位不是永远落在第一行
        let target = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "手机随时接力")).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 15), "示例消息没出现")
        target.press(forDuration: 0.8)
        let textView = app.textViews["message-selectable-text"].firstMatch
        XCTAssertTrue(textView.waitForExistence(timeout: 5), "长按后没有直接进入可选中文本态")
        XCTAssertTrue(app.buttons["完成"].firstMatch.waitForExistence(timeout: 3), "选择态底部「完成」操作按钮未出现")
        let after = XCTAttachment(screenshot: app.screenshot()); after.name = "after"; after.lifetime = .keepAlways; add(after)
    }

    /// 回归：已选中一条消息时，长按另一条应直接切换过去（不是没反应）。
    func testLongPressSwitchesSelectionToAnotherMessage() {
        let app = XCUIApplication()
        app.launchEnvironment["DSH_DEMO"] = "1"
        app.launchEnvironment["DSH_RESET"] = "1"
        app.launchEnvironment["DSH_OPEN"] = "demo-1"
        app.launch()
        let first = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "手机随时接力")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15), "第一条消息没出现")
        first.press(forDuration: 0.8)
        let selectable = app.textViews["message-selectable-text"].firstMatch
        XCTAssertTrue(selectable.waitForExistence(timeout: 5), "第一条没有进入选择模式")
        XCTAssertTrue(((selectable.value as? String) ?? "").contains("手机随时接力"), "进入的不是第一条")

        // 换一条**真正不同**的消息（「搞定了…」和「加浅色底…」是同一条消息里的两段）
        let second = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "万物皆插件")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 5), "第二条消息没出现")
        second.press(forDuration: 0.8)
        let switched = app.textViews["message-selectable-text"].firstMatch
        XCTAssertTrue(switched.waitForExistence(timeout: 5), "第二条没有进入选择模式")
        let switchedPred = NSPredicate(format: "value CONTAINS %@", "万物皆插件")
        expectation(for: switchedPred, evaluatedWith: switched)
        waitForExpectations(timeout: 5)
    }

    /// 回归：进入选择模式后，长按正文应该是「选词」，不能弹回旧菜单也不能打断选择态。
    func testLongPressInsideSelectionDoesNotShowMenu() {
        let app = XCUIApplication()
        app.launchEnvironment["DSH_DEMO"] = "1"
        app.launchEnvironment["DSH_RESET"] = "1"
        app.launchEnvironment["DSH_OPEN"] = "demo-1"
        app.launch()
        let target = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "手机随时接力")).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 15), "示例消息没出现")
        target.press(forDuration: 0.8)
        let textView = app.textViews["message-selectable-text"].firstMatch
        XCTAssertTrue(textView.waitForExistence(timeout: 5), "没有进入选择模式")

        // 选择模式内再长按：旧菜单不应出现，文本视图要还在
        textView.press(forDuration: 0.9)
        XCTAssertFalse(app.buttons["选择文本"].waitForExistence(timeout: 1.5),
                       "选择模式里长按又弹出了旧菜单")
        XCTAssertTrue(app.textViews["message-selectable-text"].firstMatch.exists,
                      "选择模式被意外打断")
    }

    /// 真实 App 层端到端中继配对回归：启动真实 App → 进设置 → 手动添加 → 输入实时 dsh-pocket://relay 配对链接 → 连接 → 走完扫码同源链路且不崩溃、真正进入已连接态。
    /// 需要外部传入 TEST_RUNNER_LIVE_RELAY_PAIR_URI，否则跳过。
    func testPocketRelayRealPairingEndToEnd() throws {
        guard let uri = ProcessInfo.processInfo.environment["LIVE_RELAY_PAIR_URI"], !uri.isEmpty else {
            throw XCTSkip("未提供 LIVE_RELAY_PAIR_URI")
        }
        let app = XCUIApplication()
        app.launchEnvironment["DSH_RESET"] = "1"
        app.launchEnvironment["DSH_NO_NOTIF_PROMPT"] = "1"
        app.launch()

        let acceptBtn = app.buttons["同意并继续"].firstMatch
        if acceptBtn.waitForExistence(timeout: 4) {
            acceptBtn.tap()
        }

        let settingsTab = app.tabBars.buttons["设置"].firstMatch
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 10), "底部设置 Tab 未出现")
        settingsTab.tap()

        let manualRow = app.buttons["settings-manual-add-row"].firstMatch.exists
            ? app.buttons["settings-manual-add-row"].firstMatch
            : app.staticTexts["手动添加"].firstMatch
        XCTAssertTrue(manualRow.waitForExistence(timeout: 8), "设置页未出现「手动添加」入口")
        manualRow.tap()

        let addressField = app.textFields["manual-add-address"].firstMatch
        XCTAssertTrue(addressField.waitForExistence(timeout: 5), "未出现地址输入框")
        addressField.tap()
        addressField.typeText(uri)

        let submitBtn = app.buttons["manual-add-submit"].firstMatch
        XCTAssertTrue(submitBtn.waitForExistence(timeout: 5), "未出现「连接」提交按钮")
        XCTAssertTrue(submitBtn.isEnabled, "输入配对链接后「连接」按钮应为可点状态")
        submitBtn.tap()

        // 必须不崩溃，且弹窗在 25s 内关闭并成功回到设置页 / 会话页且无「地址格式不对」红字
        let closed = NSPredicate(format: "exists == false")
        expectation(for: closed, evaluatedWith: submitBtn)
        waitForExpectations(timeout: 25)

        let sessionsTab = app.tabBars.buttons["会话"].firstMatch
        XCTAssertTrue(sessionsTab.waitForExistence(timeout: 8), "连接后未回到主 TabBar（可能闪退）")
        sessionsTab.tap()

        // 给 workspace/follow 和 remote events 2 秒运行时间，确认不发生延迟 WebSocket 崩溃
        sleep(2)
        XCTAssertTrue(app.state == .runningForeground, "连接后 App 应保持前台运行不崩溃")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "地址格式不对")).firstMatch.exists,
                       "中继连接后不应出现「地址格式不对」红字")
        XCTAssertFalse(app.buttons["扫一扫，连接电脑"].exists, "应已进入已连接会话页，而非停留在未连接扫码页")
    }

    /// 联调：点对话里的本地 md 链接 → 预览页出现。
    /// 需要 LIVE_SERVER / LIVE_PIN / LIVE_SESSION_ID（否则跳过）。
    func testLiveMarkdownFilePreview() throws {
        var env = ProcessInfo.processInfo.environment
        // xcodebuild 不一定把 shell env 传给 test runner；读一个本机 JSON 兜底。
        if env["LIVE_SERVER"] == nil,
           let data = FileManager.default.contents(atPath: "/tmp/live_test_env.json"),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            env.merge(obj) { _, new in new }
        }
        guard let session = env["LIVE_SESSION_ID"], !session.isEmpty,
              let server = env["LIVE_SERVER"], !server.isEmpty else {
            throw XCTSkip("未提供 LIVE_SERVER / LIVE_SESSION_ID")
        }
        let app = XCUIApplication()
        app.launchEnvironment["DSH_SERVER"] = server
        app.launchEnvironment["DSH_PIN"] = env["LIVE_PIN"] ?? ""
        app.launchEnvironment["DSH_OPEN"] = session
        app.launch()
        let linkText = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "面向Agent的CLI设计.md")).firstMatch
        XCTAssertTrue(linkText.waitForExistence(timeout: 30), "含 md 链接的消息没出现")
        let link = app.links.containing(NSPredicate(format: "label CONTAINS %@", "面向Agent的CLI设计.md")).firstMatch
        if link.exists { link.tap() } else { linkText.tap() }
        let title = app.staticTexts["2026-12-24-面向Agent的CLI设计.md"]
        let appeared = title.waitForExistence(timeout: 15)
        if !appeared { print("TREE<<<\(app.debugDescription)>>>TREE") }
        XCTAssertTrue(appeared, "预览标题没出现")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "面向 Agent 的 CLI 设计")).firstMatch.waitForExistence(timeout: 15),
                      "预览正文没渲染出来")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "md-preview-live"; shot.lifetime = .keepAlways; add(shot)
    }

}
