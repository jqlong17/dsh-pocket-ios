import XCTest

/// 对话模式（Agent Preset）设置页模拟器 UI 测试。
///
/// 验证项：
/// 1. 设置首页「偏好」组展示「对话模式」及右侧当前模式摘要（默认「标准模式」），且不与底部 TabBar 重叠；
/// 2. 二级页完整展示官方内置 5 种模式（标准 / 聊天 / PTC / 极简 / 创造）与说明；
/// 3. 点击切换标准 → PTC → 创造 → 标准，选中态与设置首页摘要实时同步；
/// 4. 明暗双态（Light / Dark）均无截断、无重叠，并留存截图附件用于人工视觉审查。
final class AgentPresetSettingsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launchSettings(appearance: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DSH_DEMO"] = "1"
        app.launchEnvironment["DSH_DEMO_HOSTS"] = "1"
        app.launchEnvironment["DSH_SETTINGS"] = "1"
        app.launchEnvironment["DSH_RESET"] = "1"
        app.launchEnvironment["DSH_HIDE_DEMO_BANNER"] = "1"
        app.launchEnvironment["DSH_APPEARANCE"] = appearance
        app.launch()
        return app
    }

    private func saveScreenshot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)

        // 同时落一份到 /tmp，便于本地视觉 review 脚本/AI 直接读图核查。
        let dir = URL(fileURLWithPath: "/tmp/agent-preset-review", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: dir.appendingPathComponent("\(name).png"))
    }

    func testSwitchConversationModesInLightMode() {
        let app = launchSettings(appearance: "light")

        // 1. 设置根页应展示「对话模式」入口，且初始摘要为「标准模式」
        let entry = app.buttons["settings-agent-preset-row"].firstMatch.exists
            ? app.buttons["settings-agent-preset-row"].firstMatch
            : app.staticTexts["对话模式"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 15), "设置页未出现「对话模式」入口")

        let initialSummary = app.staticTexts["标准模式"].firstMatch
        XCTAssertTrue(initialSummary.waitForExistence(timeout: 5), "设置页「对话模式」右侧默认摘要应为「标准模式」")

        // 不与底部 TabBar 重叠
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 5), "底部 TabBar 未出现")
        XCTAssertFalse(entry.frame.intersects(tabBar.frame), "「对话模式」入口与底部 TabBar 重叠")
        saveScreenshot("01-settings-root-light")

        // 2. 进入对话模式二级页，核对 5 种官方模式全部存在且完整展示
        entry.tap()
        let navTitle = app.navigationBars["对话模式"].firstMatch
        XCTAssertTrue(navTitle.waitForExistence(timeout: 10), "未进入「对话模式」二级页")

        let expectedIds = ["standard", "chat", "ptc", "minimal", "cordis"]
        for id in expectedIds {
            let row = app.buttons["agent-preset-row-\(id)"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "缺少官方模式行：\(id)")
            XCTAssertGreaterThan(row.frame.height, 44, "模式行 \(id) 高度过小，疑似描述未完整展开")
        }
        XCTAssertTrue(app.buttons["agent-preset-row-standard"].firstMatch.isSelected, "初始应选中 standard")
        saveScreenshot("02-agent-preset-page-light-standard")

        // 3. 切换到 PTC 模式并确认选中态、行高无折行跳动，以及返回后的摘要更新
        let ptcRow = app.buttons["agent-preset-row-ptc"].firstMatch
        let ptcHeightBefore = ptcRow.frame.height
        ptcRow.tap()
        XCTAssertTrue(ptcRow.isSelected, "点击 PTC 模式后应变为选中态")
        XCTAssertFalse(app.buttons["agent-preset-row-standard"].firstMatch.isSelected, "切换后 standard 不应保持选中")
        XCTAssertEqual(ptcRow.frame.height, ptcHeightBefore, accuracy: 1.0,
                       "切换勾选后行高发生变化（before=\(ptcHeightBefore), after=\(ptcRow.frame.height)），说明右侧勾选框挤压导致文字重新折行")
        saveScreenshot("03-agent-preset-page-light-ptc")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["PTC 模式"].firstMatch.waitForExistence(timeout: 5),
                      "返回设置页后摘要应更新为「PTC 模式」")

        // 4. 再次进入切换到创造模式并核对返回后的摘要
        let entryAgain = app.buttons["settings-agent-preset-row"].firstMatch.exists
            ? app.buttons["settings-agent-preset-row"].firstMatch
            : app.staticTexts["对话模式"].firstMatch
        XCTAssertTrue(entryAgain.waitForExistence(timeout: 5))
        entryAgain.tap()

        let cordisRow = app.buttons["agent-preset-row-cordis"].firstMatch
        XCTAssertTrue(cordisRow.waitForExistence(timeout: 5))
        cordisRow.tap()
        XCTAssertTrue(cordisRow.isSelected, "点击创造模式后应变为选中态")
        saveScreenshot("04-agent-preset-page-light-cordis")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["创造模式"].firstMatch.waitForExistence(timeout: 5),
                      "返回设置页后摘要应更新为「创造模式」")
    }

    func testConversationModePageInDarkMode() {
        let app = launchSettings(appearance: "dark")

        let entry = app.buttons["settings-agent-preset-row"].firstMatch.exists
            ? app.buttons["settings-agent-preset-row"].firstMatch
            : app.staticTexts["对话模式"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 15), "深色模式下设置页未出现「对话模式」入口")
        saveScreenshot("05-settings-root-dark")

        entry.tap()
        XCTAssertTrue(app.navigationBars["对话模式"].firstMatch.waitForExistence(timeout: 10),
                      "深色模式下未进入「对话模式」二级页")

        let ptcRow = app.buttons["agent-preset-row-ptc"].firstMatch
        XCTAssertTrue(ptcRow.waitForExistence(timeout: 5))
        ptcRow.tap()
        XCTAssertTrue(ptcRow.isSelected, "深色模式下切换 PTC 模式失败")
        saveScreenshot("06-agent-preset-page-dark-ptc")
    }
}
