// DebugLaunch

import SwiftUI
import Security
import DSHKit
import VisionKit
import AVFoundation
import Observation
import PhotosUI
import UIKit
import Photos
import os
import AudioToolbox
import ImageIO
import UserNotifications

enum DebugLaunch {
    static var server: String? { environment["DSH_SERVER"] ?? value(for: "--dsh-server") }
    static var pin: String? { environment["DSH_PIN"] ?? value(for: "--dsh-pin") }
    static var sessionId: String? { environment["DSH_OPEN"] ?? value(for: "--dsh-open") }
    static var sendText: String? { environment["DSH_SEND"] ?? value(for: "--dsh-send") }
    static var loadOlderCount: Int {
        guard let raw = environment["DSH_LOAD_OLDER"] else { return 0 }
        return Int(raw) ?? (raw == "1" ? 1 : 0)
    }
    static var showConnect: Bool { environment["DSH_CONNECT"] == "1" }
    /// 截图/自测：打开会话后直接弹出最后一条助手消息的「选择文本」面板。
    static var selectLastMessage: Bool { environment["DSH_SELECT"] == "1" }
    static var attachPath: String? { environment["DSH_ATTACH"] ?? value(for: "--dsh-attach") }
    static var demoMode: Bool { environment["DSH_DEMO"] == "1" }
    /// 调试/UI 测试：演示会话里带一条发送失败的消息，用来验证「重发 / 删除」。
    static var demoFailedMessage: Bool { environment["DSH_DEMO_FAILED"] == "1" }
    /// 调试/UI 测试：演示模式里预置两台主机（一台 3 条地址、一台 1 条），
    /// 用来验证「删一条地址不能连累别的地址」「删一台不能连累别的机器」。
    static var demoHosts: Bool { environment["DSH_DEMO_HOSTS"] == "1" }
    /// 调试/UI 测试：加载 Markdown 全元素排版压测会话（短气泡/标题/多级列表/引用/宽表/长代码/长URL）。
    static var demoMarkdownAudit: Bool { environment["DSH_DEMO_MD_AUDIT"] == "1" }
    /// 调试/截图用：强制浅色或深色模式（`light` / `dark`），便于双态自动化走查。
    static var forcedAppearance: AppearancePreference? {
        guard let raw = environment["DSH_APPEARANCE"] else { return nil }
        return AppearancePreference(rawValue: raw)
    }
    /// 截图/演示用：隐藏「演示模式」状态行，让界面更接近真实使用。
    static var hideDemoBanner: Bool { environment["DSH_HIDE_DEMO_BANNER"] == "1" }
    /// 截图用：打开会话后自动展开所有「过程」。
    static var expandSteps: Bool { environment["DSH_EXPAND_STEPS"] == "1" }
    /// 截图用：打开会话后滚动到顶部。
    static var scrollToTop: Bool { environment["DSH_SCROLL_TO_TOP"] == "1" }
    /// 截图用：启动后直接打开设置页。
    static var showSettings: Bool { environment["DSH_SETTINGS"] == "1" }
    /// 截图用：打开会话后自动引用最后一条助手消息。
    static var quoteDemo: Bool { environment["DSH_QUOTE"] == "1" }
    /// 截图用：不自动聚焦输入框（避免键盘挡住画面）。
    static var noFocus: Bool { environment["DSH_NO_FOCUS"] == "1" }
    /// 截图用：使用商店截图专用示例（多轮对话 / 图文 / 时间线标题）。
    static var storeShots: Bool { environment["DSH_STORE_SHOTS"] == "1" }
    /// 压测：打开会话后立刻连发 N 条消息（每条间隔 30ms），用来验证连发时的顺序与丢失。
    /// 只在演示模式生效。
    static var sendBurst: Int {
        guard let raw = environment["DSH_SEND_BURST"], let n = Int(raw), n > 0 else { return 0 }
        return min(n, 50)
    }
    /// 压测场景列表，语法见 `StressScenario`：`messages:400,images:120,steps:80`。
    /// 只在演示模式生效。
    static var stressScenarios: [StressScenario] { StressScenario.parse(environment["DSH_STRESS"]) }

    /// 模拟器用 `SIMCTL_CHILD_DSH_SERVER`，真机用 `DEVICECTL_CHILD_DSH_SERVER`，
    /// 由 simctl / devicectl 去掉前缀后注入进程环境。
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    private static func value(for key: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: key), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    /// Markdown 排版 L2 几何压测消息夹具（对应 AGENTS.md §1.7 七项视觉几何不变量）。
    static var markdownAuditMessages: [PocketMessage] {
        let sampleImage: UIImage = {
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 140))
            return renderer.image { ctx in
                UIColor(red: 0.08, green: 0.48, blue: 0.37, alpha: 1).setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 140))
            }
        }()
        return [
            PocketMessage(demoText: "好的", isUser: true, sequence: 1),
            PocketMessage(demoText: "收到。", isUser: false, sequence: 2),
            PocketMessage(
                demoText: """
                # 排版基线验证
                前段正文用于测量标题上方留白是否大于标题下方留白，并检查行内代码 `MarkdownBlockSpacing.topPadding` 与正文的视觉平衡。

                ## 二级章节标题
                紧跟在二级标题下方的第一段正文，用来断言上疏下密的非对称间距。

                - 一级长列表条目会自动折行，验证折行后的第二行左缘是否精准对齐正文起点而不是缩回圆点下方。
                  - 二级缩进列表条目用于断言二级左缘严格右移。
                    - 三级缩进列表条目用于断言三级左缘继续右移。
                1. 有序列表首项验证编号与正文对齐。

                > 第一行引用文本用于检查左侧细竖线对齐。
                > 第二行较长的引用文本会自动折行并保持次级字色且无厚重灰底盒。

                | 维度 | 方案 A | 方案 B | 方案 C | 最终结论 |
                | --- | --- | --- | --- | --- |
                | 气泡边界 | 浅灰圆角气泡，短消息紧贴文字宽度且长消息在气泡上限内自然多行折行不截断 | 无框通栏 | 纯白描边 | 回归浅灰圆角气泡 |
                | 宽表渲染 | 原生自适应网格配有限列宽，多字长单元格必须完整折行不压列不省略 | 定宽均分 | 纯文本折行 | 自适应网格配横滑 |
                | 代码高亮 | 翡翠绿配灰阶 | 高饱和多色 | 无高亮 | 极简同色系高亮 |

                ```swift
                let veryLongFirstLineIdentifierForOcclusionCheck = calculateEditorialSpacing(top: 12, bottom: 4)
                // 注释保持灰阶斜体
                func render() -> Bool { return true }
                ```

                长链接折行验证：https://example.com/very/long/unbroken/path/segment-alpha/segment-beta/index.html
                """,
                isUser: false,
                sequence: 3,
                localImages: [sampleImage]
            ),
        ]
    }
}
