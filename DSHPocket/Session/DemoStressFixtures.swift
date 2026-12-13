// DEBUG 压测对话数据生成器（从 ConnectionModel+Demo 剥离）

#if DEBUG
import UIKit
import DSHKit

enum DemoStressFixtures {
    static func stressMessages(scenarios: [StressScenario]) -> [PocketMessage] {
        var result: [PocketMessage] = []
        var sequence = 0

        func append(user: String, assistant: String, image: Bool) {
            sequence += 1
            result.append(PocketMessage(demoText: user, isUser: true, sequence: sequence))
            sequence += 1
            result.append(PocketMessage(demoText: assistant, isUser: false, sequence: sequence,
                                        localImages: image ? [DemoFixtures.demoPicture] : []))
        }

        for scenario in scenarios {
            switch scenario {
            case .messages(let rounds):
                for index in 0..<rounds {
                    append(user: stressUserText(index), assistant: stressAssistantText(index), image: false)
                }
            case .images(let count):
                for index in 0..<count {
                    append(user: "第 \(index + 1) 张图：帮我看下这张截图里的问题。",
                           assistant: "收到，这是第 \(index + 1) 张。图里主要问题在右侧边距，其余正常。",
                           image: true)
                }
            case .steps(let count):
                for index in 0..<count {
                    append(user: "第 \(index + 1) 步任务：跑一下构建看看。",
                           assistant: "这一步有 \(count) 个子步骤，过程已折叠，展开可以看明细。",
                           image: false)
                }
            case .markdownExtreme:
                append(user: "给我一张大表和一段长代码。", assistant: extremeMarkdown(), image: false)
            case .markdownTable(let rows):
                append(user: "给我一张 \(rows) 行的表。", assistant: tableMarkdown(rows: rows), image: false)
            case .markdownCodePlain(let lines):
                append(user: "给我一段 \(lines) 行的代码，不要语言标识。", assistant: codePlainMarkdown(lines: lines), image: false)
            case .markdownCode(let lines):
                append(user: "给我一段 \(lines) 行的代码。", assistant: codeMarkdown(lines: lines), image: false)
            case .markdownText(let paragraphs):
                append(user: "写 \(paragraphs) 段长文字。", assistant: textMarkdown(paragraphs: paragraphs), image: false)
            case .markdownSingleLine(let lines):
                append(user: "写 \(lines) 行、中间不空行的长文本。", assistant: singleLineMarkdown(lines: lines), image: false)
            case .sessions:
                break
            }
        }
        return result
    }

    private static func stressUserText(_ index: Int) -> String {
        "第 \(index + 1) 轮提问：帮我看一下这组数据的趋势，重点说异常项。"
    }

    private static func stressAssistantText(_ index: Int) -> String {
        """
        ### 第 \(index + 1) 轮分析

        下面按指标拆开说。整体结论是**没有严重异常**，两项需要留意。

        | 指标 | 当前值 | 参考区间 | 判断 |
        | --- | --- | --- | --- |
        | 指标 A | \(index * 3 % 97) | 40–80 | 正常 |
        | 指标 B | \(index * 7 % 53) | 10–45 | 略高 |
        | 指标 C | \(index * 11 % 31) | 5–25 | 正常 |

        ```swift
        let sample = \(index)
        let ratio = Double(sample) / 100.0
        print(ratio)
        ```

        **需要留意的两点**

        1. `指标 B` 连续三轮略高（阈值 `> 45`），建议下周复测
        2. `指标 C` 波动较大，但仍在区间 `5–25` 内

        > 行内代码在这里不该有底色：气泡本身是深色的，白底会把文字糊掉。

        如果要把这组数据导成表格，告诉我，我可以直接生成 CSV。
        """
    }

    private static func tableMarkdown(rows: Int) -> String {
        var table = "| 列一 | 列二 | 列三 | 列四 | 列五 | 列六 | 列七 | 列八 |\n"
        table += "| --- | --- | --- | --- | --- | --- | --- | --- |\n"
        for row in 0..<rows {
            table += "| 值 \(row) | 说明 \(row) | 12345 | 中文内容 \(row) | abc | δ | 0.5 | 完成 |\n"
        }
        return "### 表格压测 \(rows) 行\n\n" + table
    }

    private static func singleLineMarkdown(lines: Int) -> String {
        var text = "### 单段落压测 \(lines) 行\n\n"
        for index in 0..<lines {
            text += "第 \(index + 1) 行内容，继续补充一些中文让每行有实际宽度。\n"
        }
        return text
    }

    private static func codePlainMarkdown(lines: Int) -> String {
        var code = "```\n"
        for line in 0..<lines {
            code += "let value\(line) = compute(\(line))\n"
        }
        code += "```\n"
        return "### 无高亮代码压测 \(lines) 行\n\n" + code
    }

    private static func codeMarkdown(lines: Int) -> String {
        var code = "```swift\n"
        for line in 0..<lines {
            code += "let value\(line) = compute(\(line))\n"
        }
        code += "```\n"
        return "### 代码压测 \(lines) 行\n\n" + code
    }

    private static func textMarkdown(paragraphs: Int) -> String {
        let sentence = "整体结论是没有严重异常，两项需要留意。指标 B 连续三轮略高，建议下周复测；指标 C 波动较大但仍在区间内。"
        var text = "### 文本压测 \(paragraphs) 段\n\n"
        for index in 0..<paragraphs {
            text += "第 \(index + 1) 段：" + sentence + "\n\n"
        }
        return text
    }

    private static func extremeMarkdown() -> String {
        var table = "| 列一 | 列二 | 列三 | 列四 | 列五 | 列六 | 列七 | 列八 |\n"
        table += "| --- | --- | --- | --- | --- | --- | --- | --- |\n"
        for row in 0..<100 {
            table += "| 值 \(row) | 说明 \(row) | 12345 | 中文内容 \(row) | abc | δ | 0.5 | 完成 |\n"
        }
        var code = "```swift\n"
        for line in 0..<500 {
            code += "let value\(line) = compute(\(line))\n"
        }
        code += "```\n"
        return """
        ### 极端 Markdown 压测

        \(table)

        \(code)

        以上是 100 行 8 列表格与 500 行代码块。
        """
    }
}
#endif
