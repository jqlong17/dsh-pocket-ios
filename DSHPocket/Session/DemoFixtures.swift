// 演示模式与 App Store 截图静态数据（从 ConnectionModel 剥离）

import UIKit
import DSHKit

enum DemoFixtures {
    /// 演示会话列表。标题走 L10n——英文界面的 App Store 截图不能出现中文标题。
    static var demoSessionList: [PocketSession] {
        let now = Date().timeIntervalSince1970
        #if DEBUG
        if let scaled = DebugLaunch.stressScenarios.first(where: {
            if case .sessions = $0 { return true }
            return false
        }), case .sessions(let count) = scaled {
            return (0..<count).map { index in
                PocketSession(
                    sessionId: "stress-session-\(index)",
                    updatedAt: now - Double(index * 60),
                    running: false,
                    blank: false,
                    title: "压测会话 \(index + 1)",
                    cwd: DemoModePolicy.stressSessionCwd(at: index)
                )
            }
        }
        #endif
        return [
            PocketSession(sessionId: "demo-1", updatedAt: now - 60, running: false, blank: false,
                          title: L10n.t("做一个 iOS 版 DSH"), cwd: "~/projects/ios-client"),
            PocketSession(sessionId: "demo-2", updatedAt: now - 3600, running: false, blank: false,
                          title: L10n.t("插件市场里有什么好玩的"), cwd: "~/projects/dsh"),
            PocketSession(sessionId: "demo-3", updatedAt: now - 7200, running: false, blank: false,
                          title: L10n.t("规划东京 5 天行程"), cwd: "~/Documents/trip"),
            PocketSession(sessionId: "demo-4", updatedAt: now - 86400, running: false, blank: false,
                          title: L10n.t("这份体检报告怎么看"), cwd: "~/Documents/health"),
            PocketSession(sessionId: "demo-5", updatedAt: now - 172800, running: false, blank: false,
                          title: L10n.t("把会议记录变成行动项"), cwd: "~/Documents/work")
        ]
    }

    static let demoPicture: UIImage = {
        if let cover = UIImage(named: "DemoHarnessCover") { return cover }
        let size = CGSize(width: 640, height: 420)
        return UIGraphicsImageRenderer(size: size).image { context in
            let colors = [UIColor(red: 0.12, green: 0.30, blue: 0.82, alpha: 1).cgColor,
                          UIColor(red: 0.06, green: 0.14, blue: 0.42, alpha: 1).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero,
                                                     end: CGPoint(x: size.width, y: size.height), options: [])
            }
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(x: 205, y: 105, width: 230, height: 210)).fill()
        }
    }()

    /// 商店截图用的插件设置卡片。程序绘制，不放二维码，也不打进额外图片资源。
    static var storeShotPicture: UIImage {
        let en = LanguageStore.shared.isEnglish
        let size = CGSize(width: 900, height: 900)
        let brand = UIColor(red: 0.08, green: 0.48, blue: 0.37, alpha: 1)
        return UIGraphicsImageRenderer(size: size).image { _ in
            UIColor(red: 0.95, green: 0.95, blue: 0.97, alpha: 1).setFill()
            UIBezierPath(rect: CGRect(origin: .zero, size: size)).fill()
            UIColor.white.setFill()
            UIBezierPath(roundedRect: CGRect(x: 48, y: 64, width: 804, height: 772), cornerRadius: 36).fill()
            brand.setFill()
            UIBezierPath(roundedRect: CGRect(x: 88, y: 108, width: 84, height: 84), cornerRadius: 20).fill()
            let title = en ? "Phone access" : "手机访问"
            title.draw(at: CGPoint(x: 196, y: 118), withAttributes: [
                .font: UIFont.systemFont(ofSize: 48, weight: .semibold),
                .foregroundColor: UIColor.black
            ])
            (en ? "iOS connector" : "iOS 连接器").draw(at: CGPoint(x: 196, y: 176), withAttributes: [
                .font: UIFont.systemFont(ofSize: 28, weight: .medium),
                .foregroundColor: brand
            ])
            UIColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 88, y: 236, width: 724, height: 132), cornerRadius: 22).fill()
            (en ? "Fixed address" : "固定地址").draw(at: CGPoint(x: 116, y: 256), withAttributes: [
                .font: UIFont.systemFont(ofSize: 24, weight: .medium),
                .foregroundColor: UIColor.secondaryLabel
            ])
            "studio.example.ts.net".draw(at: CGPoint(x: 116, y: 300), withAttributes: [
                .font: UIFont.monospacedSystemFont(ofSize: 30, weight: .medium),
                .foregroundColor: UIColor.black
            ])
            let note = en
                ? "Pairing code rotates every 60 seconds and works once."
                : "配对码每 60 秒轮换，用一次即失效。"
            note.draw(in: CGRect(x: 88, y: 400, width: 724, height: 150), withAttributes: [
                .font: UIFont.systemFont(ofSize: 34, weight: .regular),
                .foregroundColor: UIColor.darkGray
            ])
            brand.setFill()
            UIBezierPath(roundedRect: CGRect(x: 88, y: 640, width: 724, height: 104), cornerRadius: 26).fill()
            let button = en ? "Copy address" : "复制地址"
            let buttonAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 36, weight: .semibold),
                .foregroundColor: UIColor.white
            ]
            let buttonSize = button.size(withAttributes: buttonAttr)
            button.draw(at: CGPoint(x: 88 + (724 - buttonSize.width) / 2, y: 668), withAttributes: buttonAttr)
        }
    }

    static var storeShotSessions: [PocketSession] {
        let en = LanguageStore.shared.isEnglish
        let now = Date().timeIntervalSince1970
        let rows: [(String, String, String, TimeInterval)] = en ? [
            ("shot-chat", "Build an iOS client for DSH", "~/projects/ios-client", 180),
            ("shot-media", "Tighten the Phone access card", "~/projects/dsh-pocket-ios", 2400),
            ("shot-3", "What can I reuse from the plugin market", "~/projects/dsh", 7200),
            ("shot-4", "Fix the sent-image thumbnail", "~/projects/ios-client", 20000),
            ("shot-5", "Fill in the missing English strings", "~/projects/ios-client", 40000),
            ("shot-6", "Why did this plugin fail to install", "~/projects/dsh", 80000),
            ("shot-7", "Show a rescan hint when login expires", "~/projects/dsh-pocket-ios", 140000),
            ("shot-8", "Add a badge when a session finishes", "~/projects/ios-client", 200000),
            ("shot-9", "Switch the session list to a timeline", "~/projects/ios-client", 260000)
        ] : [
            ("shot-chat", "做一个 iOS 版 DSH", "~/projects/ios-client", 180),
            ("shot-media", "把手机访问卡片收紧", "~/projects/dsh-pocket-ios", 2400),
            ("shot-3", "插件市场里有什么能复用", "~/projects/dsh", 7200),
            ("shot-4", "修一下发送图片的缩略图", "~/projects/ios-client", 20000),
            ("shot-5", "补齐缺的英文文案", "~/projects/ios-client", 40000),
            ("shot-6", "看看这个插件为什么装失败", "~/projects/dsh", 80000),
            ("shot-7", "登录过期时提示重新扫码", "~/projects/dsh-pocket-ios", 140000),
            ("shot-8", "会话跑完后在列表上标红点", "~/projects/ios-client", 200000),
            ("shot-9", "会话列表改成时间线", "~/projects/ios-client", 260000)
        ]
        return rows.map { id, title, cwd, age in
            PocketSession(sessionId: id, updatedAt: now - age, running: false, blank: false, title: title, cwd: cwd)
        }
    }

    static func storeShotMessages(for sessionId: String) -> [PocketMessage] {
        let en = LanguageStore.shared.isEnglish
        if sessionId == "shot-media" {
            if en {
                return [
                    PocketMessage(demoText: "The Phone access card in Settings is too cramped. Show me a tighter version.", isUser: true, sequence: 1),
                    PocketMessage(demoText: "One card: the fixed address on top, and a note that the pairing code rotates every 60 seconds and works once. The only button is Copy address.", isUser: false, sequence: 2, localImages: [storeShotPicture])
                ]
            }
            return [
                PocketMessage(demoText: "设置页的「手机访问」卡片太挤了，配一张收紧后的样子。", isUser: true, sequence: 1),
                PocketMessage(demoText: "收成一张卡片：上面是固定地址，下面写配对码 60 秒轮换、用一次即失效。按钮只留「复制地址」。", isUser: false, sequence: 2, localImages: [storeShotPicture])
            ]
        }
        if en {
            return [
                PocketMessage(demoText: "Build an iOS client for DSH. It should reach the sessions on my Mac, and it has to be native — not a web wrapper.", isUser: true, sequence: 1),
                PocketMessage(demoText: "DSH is plugins all the way down. I'll look for a connector in the plugin market, then keep the interface in the app.", isUser: false, sequence: 2),
                PocketMessage(demoText: "Split them. The connector is a plugin. The app only renders sessions, live messages, and images.", isUser: true, sequence: 3),
                PocketMessage(demoText: "That's the split. dsh-pocket-ios handles pairing and forwarding. The app renders the session list, the live stream, and images.", isUser: false, sequence: 4),
                PocketMessage(demoText: "Don't make people type a password after they scan.", isUser: true, sequence: 5),
                PocketMessage(demoText: "The pairing code rotates every 60 seconds and works once. Scan to log in. The address stays on Tailscale.", isUser: false, sequence: 6)
            ]
        }
        return [
            PocketMessage(demoText: "帮我做一个 iOS 版的 DSH，要能连电脑上的会话，原生客户端，不要网页套壳。", isUser: true, sequence: 1),
            PocketMessage(demoText: "可以。DSH 讲究万物皆插件。我先去插件市场找现成的连接能力，界面留在 App 里。", isUser: false, sequence: 2),
            PocketMessage(demoText: "连接和界面拆开。连接做成插件，App 只负责会话、实时消息和图片。", isUser: true, sequence: 3),
            PocketMessage(demoText: "就这么拆。dsh-pocket-ios 负责配对和转发，App 渲染会话列表、实时流和图片。", isUser: false, sequence: 4),
            PocketMessage(demoText: "扫码那一步别让用户再填密码。", isUser: true, sequence: 5),
            PocketMessage(demoText: "配对码 60 秒轮换，用一次就失效。扫完直接登录。地址走 Tailscale，换网络也不用重扫。", isUser: false, sequence: 6)
        ]
    }

    static func demoMessages(for sessionId: String) -> [PocketMessage] {
#if DEBUG
        if DebugLaunch.storeShots { return storeShotMessages(for: sessionId) }
        if !DebugLaunch.stressScenarios.isEmpty { return DemoStressFixtures.stressMessages(scenarios: DebugLaunch.stressScenarios) }
#endif
        if LanguageStore.shared.isEnglish { return demoMessagesEN(for: sessionId) }
        switch sessionId {
        case "demo-1":
            return [
                PocketMessage(demoText: "帮我做一个 iOS 版的 DSH：要能连我电脑上的 `会话`，原生客户端，不要网页套壳。",
                              isUser: true, sequence: 1),
                PocketMessage(demoText: "可以。DSH 讲究「万物皆插件」，我先去插件市场找现成能力，再组装起来。",
                              isUser: false, sequence: 2),
                PocketMessage(demoText: """
                搞定了，整个客户端是这样拼出来的：

                | 层 | 插件 | 作用 |
                | --- | --- | --- |
                | 连接 | dsh-pocket-ios | 把手机接到电脑上的 DSH |
                | 用量 | dsh-usage | 余额与 Token 统计 |
                | 转写 | parse-convert | 语音/链接转文字 |

                ### 已经完成

                - 原生 SwiftUI 客户端：`会话`、`实时流`、`图片`、`Markdown`
                - 扫码即连，局域网 / Tailscale / 公网三种通道
                - 模拟器已跑通，会话历史和电脑端实时同步

                想再加什么能力，直接去插件市场里装一个就行。

                > 行内代码（上面打反引号的词）不该有底色：气泡本身有颜色，
                > 加浅色底会把文字糊成白块。
                """, isUser: false, sequence: 7)
            ]
        case "demo-2":
            return [
                PocketMessage(demoText: "DSH 的插件市场里都有什么好玩的？", isUser: true, sequence: 1),
                PocketMessage(demoText: """
                DSH 的理念就是「万物皆插件」：连接、工具、界面、技能都能单独装卸。

                | 类别 | 插件举例 | 能做什么 |
                | --- | --- | --- |
                | 连接 | dsh-pocket-ios | 手机远程用电脑上的 DSH |
                | 用量 | dsh-usage | 余额、Token、花费趋势 |
                | 转写 | parse-convert | 视频/音频转文字、提取字幕 |
                | 设计 | huashu-design | 高保真原型、幻灯片、动画 |

                装插件不用改启动器，重启后设置页里就出现新能力。
                """, isUser: false, sequence: 2)
            ]
        case "demo-3":
            return [
                PocketMessage(demoText: "帮我规划东京 5 天行程，住新宿，喜欢咖啡和建筑，不要太赶。",
                              isUser: true, sequence: 1),
                PocketMessage(demoText: """
                按「半天一个重点」排，留出咖啡和散步时间：

                | 天 | 上午 | 下午 | 晚上 |
                | --- | --- | --- | --- |
                | D1 | 抵达 / 新宿 | 都厅展望台 | 思い出横丁 |
                | D2 | 浅草寺 | 隅田川散步 | 神保町旧书店 |
                | D3 | 表参道建筑 | 青山咖啡 | 六本木夜景 |
                | D4 | 代官山 | 中目黑 | 目黑川 |
                | D5 | 筑地 | 银座 | 返程 |

                **小建议**：买一张 Suica，咖啡店按区域就近排，别跨区折返。
                """, isUser: false, sequence: 2)
            ]
        case "demo-4":
            return [
                PocketMessage(demoText: "帮我看下这份体检报告，几个指标是什么意思？",
                              isUser: true, sequence: 1, localImages: [demoPicture]),
                PocketMessage(demoText: """
                整体问题不大，重点关注这三项：

                | 指标 | 结果 | 解读 |
                | --- | --- | --- |
                | 总胆固醇 | 略高 | 先调整饮食，3 个月复查 |
                | 尿酸 | 偏高 | 少喝含糖饮料，多喝水 |
                | 维D | 偏低 | 多晒太阳，必要时补充 |

                其余指标在正常范围。建议把报告带去门诊让医生结合症状判断。
                """, isUser: false, sequence: 2)
            ]
        default:
            return [
                PocketMessage(demoText: "把今天的会议记录整理成行动项，标上负责人。", isUser: true, sequence: 1),
                PocketMessage(demoText: """
                整理好了：

                1. **周三前** 出 Q2 数据口径文档 — @小王
                2. **周四** 和设计确认新版首页 — @小李
                3. **下周一** 给客户发演示环境 — @我
                4. 待定：是否接入第三方登录

                原始记录里没写负责人的两条，我标成「待定」了，确认后我再补。
                """, isUser: false, sequence: 2)
            ]
        }
    }

    static func demoSteps(for sessionId: String) -> [PocketStep] {
#if DEBUG
        if DebugLaunch.storeShots { return [] }
        if let scaled = DebugLaunch.stressScenarios.first(where: {
            if case .steps = $0 { return true }
            return false
        }), case .steps(let count) = scaled {
            return (0..<count).map { index in
                PocketStep(id: "stress-step-\(index)", sequence: index * 2 + 3, turn: 1, number: index + 1,
                           name: index % 3 == 0 ? "bash" : (index % 3 == 1 ? "read" : "write"),
                           detail: "压测步骤 \(index + 1) · 执行中",
                           resultText: "步骤 \(index + 1) 的输出结果：done",
                           finished: true)
            }
        }
#endif
        guard sessionId == "demo-1" else { return [] }
        let en = LanguageStore.shared.isEnglish
        return [
            PocketStep(id: "demo-step-1", sequence: 3, turn: 1, number: 1,
                       name: "search",
                       detail: en ? "plugin market · ios" : "插件市场 · ios",
                       resultText: en
                           ? "dsh-pocket-ios (connector) · dsh-usage (billing) · huashu-design (design)"
                           : "dsh-pocket-ios（连接） · dsh-usage（用量） · huashu-design（设计）",
                       finished: true),
            PocketStep(id: "demo-step-2", sequence: 4, turn: 1, number: 2,
                       name: "bash", detail: "dsh plugin --profile web add dsh-pocket-ios",
                       resultText: "installed dsh-pocket-ios@0.9.9", finished: true),
            PocketStep(id: "demo-step-3", sequence: 5, turn: 1, number: 3,
                       name: "write",
                       detail: en ? "Generated SwiftUI app + DSHKit" : "生成 SwiftUI 工程 + DSHKit",
                       resultText: en ? "App target / DSHKit generated" : "App target / DSHKit 已生成",
                       finished: true),
            PocketStep(id: "demo-step-4", sequence: 6, turn: 1, number: 4,
                       name: "bash", detail: "xcodebuild → BUILD SUCCEEDED",
                       resultText: en ? "Verified on simulator · session synced" : "模拟器验证通过，会话已同步",
                       finished: true)
        ]
    }

    static func demoMessagesEN(for sessionId: String) -> [PocketMessage] {
        switch sessionId {
        case "demo-1":
            return [
                PocketMessage(demoText: "Build an iOS client for DSH — it has to reach the sessions on my Mac, native, not a web wrapper.",
                              isUser: true, sequence: 1),
                PocketMessage(demoText: "Sure. DSH is plugins all the way down — let me find a ready-made connector first, then assemble the app around it.",
                              isUser: false, sequence: 2),
                PocketMessage(demoText: """
                Done. Here is how the client is assembled:

                | Plugin | What it does |
                | --- | --- |
                | dsh-pocket-ios | Phone → Mac |
                | dsh-usage | Balance, tokens |
                | parse-convert | Audio → text |

                ### What shipped

                - Native SwiftUI client: sessions, live stream, images, Markdown
                - Pair by QR: LAN, Tailscale, or public tunnel
                - Verified on simulator; history stays in sync with the Mac

                Want more capability? Install another plugin from the market.
                """, isUser: false, sequence: 7)
            ]
        case "demo-2":
            return [
                PocketMessage(demoText: "What is there to play with in the DSH plugin market?",
                              isUser: true, sequence: 1),
                PocketMessage(demoText: """
                The whole idea of DSH is that everything is a plugin — connectors, tools, UI, skills all load and unload independently.

                | Plugin | What it does |
                | --- | --- |
                | dsh-pocket-ios | Phone → Mac DSH |
                | dsh-usage | Balance, tokens |
                | parse-convert | Audio → text |
                | huashu-design | Prototypes, slides |

                Installing one needs no launcher change — restart and the new capability shows up in settings.
                """, isUser: false, sequence: 2)
            ]
        case "demo-3":
            return [
                PocketMessage(demoText: "Plan a 5-day Tokyo trip. Staying in Shinjuku, into coffee and architecture, not too rushed.",
                              isUser: true, sequence: 1),
                PocketMessage(demoText: """
                One focus per half-day, leaving room for coffee and walking:

                | Day | Morning | Evening |
                | --- | --- | --- |
                | D1 | Shinjuku | Omoide Yokocho |
                | D2 | Senso-ji | Jimbocho books |
                | D3 | Omotesando | Roppongi view |
                | D4 | Daikanyama | Meguro river |
                | D5 | Tsukiji | Departure |

                **Tip**: get a Suica, and cluster coffee stops by area so you don't zig-zag across the city.
                """, isUser: false, sequence: 2)
            ]
        case "demo-4":
            return [
                PocketMessage(demoText: "Can you look at this health report and explain a few of the numbers?",
                              isUser: true, sequence: 1, localImages: [demoPicture]),
                PocketMessage(demoText: """
                Nothing alarming overall — three items worth watching:

                | Marker | Result | Reading |
                | --- | --- | --- |
                | Cholesterol | Slightly high | Diet, retest 3 mo |
                | Uric acid | High | Less sugar, more water |
                | Vitamin D | Low | More daylight |

                Everything else is in range. Take the report to a clinic so a doctor can weigh it against your symptoms.
                """, isUser: false, sequence: 2)
            ]
        default:
            return [
                PocketMessage(demoText: "Turn today's meeting notes into action items with owners.",
                              isUser: true, sequence: 1),
                PocketMessage(demoText: """
                Done:

                1. **By Wednesday** — Q2 metric definitions doc — @Wang
                2. **Thursday** — confirm new home screen with design — @Li
                3. **Next Monday** — send demo environment to client — @me
                4. TBD: whether to add third-party sign-in

                Two items had no owner in the notes, so I marked them TBD — tell me and I'll fill them in.
                """, isUser: false, sequence: 2)
            ]
        }
    }
}
