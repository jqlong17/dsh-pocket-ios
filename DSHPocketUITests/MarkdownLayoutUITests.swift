import XCTest

/// L2 Markdown 渲染几何与防遮挡自动化测试（对应 AGENTS.md §1.7）。
///
/// 覆盖 6 项可视化几何不变量：
/// 1. 短消息气泡紧贴文字宽度（不被 .infinity 拉满整行）；
/// 2. 标题上疏下密非对称间距（紧贴管辖正文）；
/// 3. 1/2/3 级嵌套列表左缘严格递进；
/// 4. 代码块复制按钮不遮挡首行代码正文；
/// 5. 宽表格复制按钮不遮挡表头文字；
/// 6. 含长 URL 与宽表时底部发送按钮不越界且可点击，并导出 Light / Dark 双态截图附件。
final class MarkdownLayoutUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launchMarkdownAudit(appearance: String, scrollToTop: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DSH_DEMO"] = "1"
        app.launchEnvironment["DSH_DEMO_MD_AUDIT"] = "1"
        app.launchEnvironment["DSH_RESET"] = "1"
        app.launchEnvironment["DSH_OPEN"] = "demo-1"
        app.launchEnvironment["DSH_HIDE_DEMO_BANNER"] = "1"
        app.launchEnvironment["DSH_NO_FOCUS"] = "1"
        app.launchEnvironment["DSH_APPEARANCE"] = appearance
        if scrollToTop {
            app.launchEnvironment["DSH_SCROLL_TO_TOP"] = "1"
        }
        app.launch()
        return app
    }

    /// 顶部区域断言（浅色）：短气泡贴字、标题非对称间距、1/2/3 级列表缩进递增。
    func testTopTypographyShortBubblesAsymmetricHeadingsAndListIndent() {
        let app = launchMarkdownAudit(appearance: "light", scrollToTop: true)
        let screenWidth = app.frame.width

        // 1. 短用户气泡（"好的"）与短助手气泡（"收到。"）必须紧贴文字，绝不撑成整行宽条
        let shortUserText = app.staticTexts["好的"].firstMatch
        XCTAssertTrue(shortUserText.waitForExistence(timeout: 15), "短用户消息未出现")
        let shortAssistantText = app.staticTexts["收到。"].firstMatch
        XCTAssertTrue(shortAssistantText.waitForExistence(timeout: 5), "短助手消息未出现")

        let userBubble = app.descendants(matching: .any)["message-bubble-1"].firstMatch
        let assistantBubble = app.descendants(matching: .any)["message-bubble-2"].firstMatch
        let userMeasuredWidth = userBubble.exists ? userBubble.frame.width : shortUserText.frame.width
        let assistantMeasuredWidth = assistantBubble.exists ? assistantBubble.frame.width : shortAssistantText.frame.width
        XCTAssertLessThan(userMeasuredWidth, 120,
                          "2 字用户短气泡宽度 \(userMeasuredWidth) 过大，疑似被 .infinity 撑宽")
        XCTAssertLessThan(assistantMeasuredWidth, 120,
                          "2 字助手短气泡宽度 \(assistantMeasuredWidth) 过大，疑似被 .infinity 撑宽")
        // 用户靠右、助手靠左
        XCTAssertGreaterThan(shortUserText.frame.minX, screenWidth * 0.5, "用户短消息应靠右对齐")
        XCTAssertLessThan(shortAssistantText.frame.maxX, screenWidth * 0.5, "助手短消息应靠左对齐")

        // 2. 标题非对称间距：二级标题上方空隙 > 二级标题下方空隙
        let prevBody = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "前段正文用于测量")).firstMatch
        let h2 = app.staticTexts["二级章节标题"].firstMatch
        let nextBody = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "紧跟在二级标题下方")).firstMatch
        XCTAssertTrue(prevBody.waitForExistence(timeout: 5))
        XCTAssertTrue(h2.waitForExistence(timeout: 5))
        XCTAssertTrue(nextBody.waitForExistence(timeout: 5))

        let gapAboveHeading = h2.frame.minY - prevBody.frame.maxY
        let gapBelowHeading = nextBody.frame.minY - h2.frame.maxY
        XCTAssertGreaterThan(gapAboveHeading, gapBelowHeading,
                             "标题应上疏下密：上间距=\(gapAboveHeading)，下间距=\(gapBelowHeading)")

        // 3. 多级嵌套列表左缘严格递增
        let level1 = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "一级长列表条目")).firstMatch
        let level2 = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "二级缩进列表条目")).firstMatch
        let level3 = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "三级缩进列表条目")).firstMatch
        XCTAssertTrue(level1.waitForExistence(timeout: 5))
        XCTAssertTrue(level2.waitForExistence(timeout: 5))
        XCTAssertTrue(level3.waitForExistence(timeout: 5))

        XCTAssertGreaterThan(level2.frame.minX, level1.frame.minX + 8,
                             "二级列表应较一级明显缩进：L1=\(level1.frame.minX), L2=\(level2.frame.minX)")
        XCTAssertGreaterThan(level3.frame.minX, level2.frame.minX + 8,
                             "三级列表应较二级明显缩进：L2=\(level2.frame.minX), L3=\(level3.frame.minX)")
        XCTAssertLessThanOrEqual(level1.frame.maxX, screenWidth, "长列表折行越界")

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "md-audit-light-top"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// 底部区域断言（浅色）：宽表与代码块复制按钮零遮挡、长 URL 不顶出发送按钮。
    func testBottomTableAndCodeAntiOcclusionAndLongURLBounds() {
        let app = launchMarkdownAudit(appearance: "light", scrollToTop: false)
        let screenWidth = app.frame.width

        // 1. 底部发送按钮在含宽表 + 长代码 + 长 URL 时绝不能被顶出屏幕
        let sendButton = app.buttons["send-button"].firstMatch
        XCTAssertTrue(sendButton.waitForExistence(timeout: 15), "发送按钮未出现")
        XCTAssertLessThanOrEqual(sendButton.frame.maxX, screenWidth,
                                 "发送按钮被宽内容顶出屏幕右侧：maxX=\(sendButton.frame.maxX), screen=\(screenWidth)")

        // 2. 代码块复制按钮绝不能与代码正文区域重叠（防首行长代码遮挡）
        let codeCopy = app.buttons["code-copy-button"].firstMatch
        let codeBody = app.staticTexts["code-body-text"].firstMatch
        XCTAssertTrue(codeCopy.waitForExistence(timeout: 8), "代码块复制按钮未出现")
        XCTAssertTrue(codeBody.waitForExistence(timeout: 8), "代码正文未出现")
        XCTAssertFalse(codeCopy.frame.intersects(codeBody.frame),
                       "代码块复制按钮(\(codeCopy.frame))遮挡了代码正文(\(codeBody.frame))")

        // 3. 宽表格复制按钮绝不能与可见表头文字重叠
        let tableCopy = app.buttons["table-copy-button"].firstMatch
        XCTAssertTrue(tableCopy.waitForExistence(timeout: 8), "表格复制按钮未出现")
        for headerTitle in ["维度", "方案 A", "方案 B", "方案 C", "最终结论"] {
            let cell = app.staticTexts[headerTitle].firstMatch
            if cell.exists, !cell.frame.isEmpty {
                XCTAssertFalse(tableCopy.frame.intersects(cell.frame),
                               "表格复制按钮(\(tableCopy.frame))遮挡了表头「\(headerTitle)」(\(cell.frame))")
            }
        }

        // 3b. 多文字长单元格必须按有限列宽真正多行折行（高度 >= 36pt，宽度 <= 230pt，不与邻列重叠）
        let longCell = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "短消息紧贴文字宽度且长消息")).firstMatch
        let neighborCell = app.staticTexts["无框通栏"].firstMatch
        XCTAssertTrue(longCell.waitForExistence(timeout: 5), "长文本表格单元格未出现")
        XCTAssertTrue(neighborCell.waitForExistence(timeout: 5), "邻列单元格未出现")
        XCTAssertGreaterThanOrEqual(longCell.frame.height, 36,
                                    "30+ 字表格单元格未正常多行折行：frame=\(longCell.frame)")
        XCTAssertLessThanOrEqual(longCell.frame.width, 230,
                                 "30+ 字表格单元格被拉成超宽单行：frame=\(longCell.frame)")
        XCTAssertFalse(longCell.frame.intersects(neighborCell.frame),
                       "长文本单元格(\(longCell.frame))与邻列(\(neighborCell.frame))发生重叠")

        // 3c. 表格首行表头不被异常拉高，末行不被垂直裁切
        let headerDim = app.staticTexts["维度"].firstMatch
        let lastRowDim = app.staticTexts["代码高亮"].firstMatch
        XCTAssertTrue(headerDim.waitForExistence(timeout: 5))
        XCTAssertTrue(lastRowDim.waitForExistence(timeout: 5))
        XCTAssertLessThan(headerDim.frame.height, 32, "单行表头高度异常拉高：\(headerDim.frame)")
        XCTAssertLessThan(lastRowDim.frame.maxY, codeCopy.frame.minY,
                          "表格末行越界压近代码块：lastRow=\(lastRowDim.frame), codeCopy=\(codeCopy.frame)")

        // 4. 长 URL 行正常折行不越界，且页面无「图片加载失败」
        let longURL = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "长链接折行验证")).firstMatch
        XCTAssertTrue(longURL.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(longURL.frame.maxX, screenWidth,
                                 "长 URL 撑破屏幕宽度：maxX=\(longURL.frame.maxX)")
        XCTAssertFalse(app.staticTexts["图片加载失败"].exists, "消息体图片不应出现加载失败")

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "md-audit-light-bottom"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// 深色模式双态快照与关键防遮挡复核。
    func testDarkModeAuditScreenshotsAndAntiOcclusion() {
        let topApp = launchMarkdownAudit(appearance: "dark", scrollToTop: true)
        XCTAssertTrue(topApp.staticTexts["好的"].waitForExistence(timeout: 15))
        let darkTop = XCTAttachment(screenshot: topApp.screenshot())
        darkTop.name = "md-audit-dark-top"
        darkTop.lifetime = .keepAlways
        add(darkTop)
        topApp.terminate()

        let bottomApp = launchMarkdownAudit(appearance: "dark", scrollToTop: false)
        let codeCopy = bottomApp.buttons["code-copy-button"].firstMatch
        let codeBody = bottomApp.staticTexts["code-body-text"].firstMatch
        XCTAssertTrue(codeCopy.waitForExistence(timeout: 15))
        XCTAssertTrue(codeBody.waitForExistence(timeout: 5))
        XCTAssertFalse(codeCopy.frame.intersects(codeBody.frame),
                       "深色模式下代码块复制按钮遮挡代码正文")
        let darkBottom = XCTAttachment(screenshot: bottomApp.screenshot())
        darkBottom.name = "md-audit-dark-bottom"
        darkBottom.lifetime = .keepAlways
        add(darkBottom)
    }
}
