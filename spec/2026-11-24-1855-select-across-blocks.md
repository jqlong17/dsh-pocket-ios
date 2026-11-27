# 回复消息不能跨块选择：把文本块合并成一个可选择整体

> **Status**：Implemented
> **起始日期**：2026-11-24
> **预估工时**：120 分钟（实际约 40 分钟）

## 背景 / 问题

用户报（2026-11-24，截图 `docs/selection-bug.jpg`）：「回复消息当中没法去整体做选择，拖拽的时候
只能在某一些行内才能选择，不能跨行选择」。截图里选中了列表项的两行，下一条列表项只能单独选。

**现状与根因**：`MarkdownRenderer` 早先是「块级解析 + 每块一个 SwiftUI `Text`」：

```swift
VStack {
    ForEach(blocks) { block in
        blockView(block)      // 段落/标题/列表/引用各自一个 Text
    }
}
```

SwiftUI 的 `.textSelection(.enabled)` 只能让**每个 `Text` 自己**可选中，没有跨视图选择的能力
（[Apple 文档](https://developer.apple.com/documentation/swiftui/view/textselection(_:))：
「applied to a container to make **each** contained text view selectable」）。
列表项还是 `HStack { Text(marker); inline(text) }`，连标记和正文之间都断。

**与 turn 合并的关系**：不是 turn 合并引入的。渲染器在 2026-11-24 `3a8f22b`（为降到 iOS 17
移除 Textual）就变成了一块一个 `Text`；turn 合并让一条消息包含更多段落，问题被放大、更容易被感知。

## 目标与非目标

**目标**

1. 一条消息里连续的**文本类块**（段落 / 标题 / 列表项 / 引用）合并成**一个** `Text`，
   拖拽选择可以一路越过换行、越过列表项、越过引用。
2. 视觉不倒退到「看不出结构」：标题字号、加粗/斜体/行内代码、列表标记、引用缩进仍在。
3. 代码块 / 表格 / 图片保持独立渲染（结构不可合并），并在文档里写清这是选择边界。

**非目标**

- 不重新引入 Textual（会放弃 iOS 17，是产品决定，见 `3a8f22b`）。
- 不改 `UITextView` 方案（另一次评估，见「被否决的方案」B）。
- 不改表格布局、图片预览、代码块横向滚动。
- 不动 turn 合并逻辑。

## 参考实现（Prior art）

- **Apple `textSelection` 文档**：选择作用域是「单个文本视图」或「容器内每个文本视图」，
  没有跨视图——这是必须合并的硬约束。
- **[BasedHardware/omi · SelectableMarkdown.swift](https://github.com/BasedHardware/omi/blob/768905c6/desktop/Desktop/Sources/MainWindow/Components/SelectableMarkdown.swift)**：
  注释直说「supports text selection across paragraph breaks」，做法是
  「文本段合并 + 代码块单独」。**采用它的拆分思路**：文本块合成一段，代码/表格/图片是边界。
- **Textual**（本项目曾用）：自己实现跨块选择协调，是放弃 iOS 17 才能换来的能力。

**不采用**：用 `Text` 的 `.textSelection` 配合容器修饰符硬试——Apple 的行为就是逐视图。

## 方案

### 第 1 步：文本块分组做成纯逻辑（DSHKit，可单测）

- 新增 `DSHKit/Sources/DSHKit/UI/MarkdownTextRuns.swift`：

  ```swift
  public enum MarkdownTextRun: Equatable, Sendable {
      case text([MarkdownBlock])   // 可合并成一段的连续文本块
      case block(MarkdownBlock)    // 代码/表格/图片/分隔线：选择边界
  }
  public enum MarkdownTextRuns {
      public static func group(_ blocks: [MarkdownBlock]) -> [MarkdownTextRun]
      /// 两块之间的间隔：连续列表项用换行，其余用空行。
      public static func separator(previous: MarkdownBlock?, current: MarkdownBlock) -> String
  }
  ```

- **为什么**：哪几类块能合并、块之间空多少，是规则而不是样式；写在视图里只能靠截图回归。
- 改动范围：`DSHKit/Sources/DSHKit/UI/MarkdownTextRuns.swift` + 测试。

### 第 2 步：渲染器按 run 输出一个 `Text`

- `MarkdownRenderer.body` 改成：`ForEach(MarkdownTextRuns.group(blocks))` → `.text` 分支输出
  **一个** `Text(AttributedString)`，`.block` 分支照旧走 `blockView`。
- `inline()` 拆成 `inlineAttributed(_:) -> AttributedString`（同一套链接改色/下划线逻辑），
  `Text` 由它构造，避免重写两份。
- 各块的样式写进 AttributedString 的 range：
  - 标题：`.font(.title3.weight(.semibold))` / `.headline`；
  - 列表项：标记与正文拼进同一段（`"• "` + 正文），标记用 0.6 透明度；
  - 引用：每行前缀 `▍ `、前景色降到 0.75（**放弃独立的引用竖条视图**：竖条是另一个视图，
    会把选择切断；`▍` 字符保住视觉提示）；
  - 代码块 / 表格 / 图片 / 分隔线：保持独立视图（选择边界）。
- **为什么**：SwiftUI 只有「一个 Text」才有连续的选择作用域；AttributedString 的 range 样式
  足以保住标题/加粗/行内代码。
- **为什么不那样做**：不把代码块也合并——合并会丢掉代码底色与横向滚动，且代码块本来就有
  「长按选中本块」的路径；表格是网格、图片是异步加载，都不可能进 `AttributedString`。

## 被否决的方案（Rationale & Alternatives）

**A. 重新引入 Textual** —— 它的跨块选择是现成的，但会放弃 iOS 17（`3a8f22b` 的产品决定）。**否决。**

**B. 每个消息文本段用 `UITextView`（`UIViewRepresentable` + `sizeThatFits`）** ——
能拿到最完整的原生选择（连标记、行内背景都能保真），omi 就是这么做的。但要在消息列表里
挂几十个 UITextView，而本项目在「UIKit 文本行参与滚动」上踩过抖动/行高错位的坑
（skill「UIKit 列表实验结论」）。收益（保住引用竖条、代码底色）不值这个风险。**本次否决，
若合并方案视觉不可接受再单独评估。**

**C. 只加「复制整条」按钮** —— 已经有（消息头部的复制图标），用户要的是拖拽选择。**否决。**

**D. 用 `Text("a") + Text("b")` 拼接** —— 与合并 AttributedString 等价，但对齐/换行属性更弱，
且没法按 range 控制字体。**否决。**

## 代价与风险（Drawbacks & Risks）

| 风险 | 处理 |
| --- | --- |
| 引用竖条变成 `▍` 前缀，视觉不完全一致 | 截图确认；不能接受就再把引用拆回独立视图（只牺牲引用处选择） |
| 列表项换行后**续行不悬挂缩进**（在标记左边对齐） | 文本流里无法做悬挂缩进；`Text` 会忽略 `NSParagraphStyle`。接受，并在 skill 记一条 |
| 块间距从 `VStack spacing 10` 变成空行 | 连续列表项仍用单换行保持紧凑；其余用空行，视觉更接近 GitHub |
| 一个 `Text` 很长（合并后的消息可能上千字） | SwiftUI Text 是单视图，行数多但无 TextKit 逐块开销；`.equatable()` 仍在 |

## 已定结论（Decisions）

- 选择边界 = 代码块 / 表格 / 图片 / 分隔线；文本类块永远合并。
- 合并后仍保留「复制整条」按钮（整条 Markdown 原文，含表格）。

## 测试计划（先红后绿）

**target**：`DSHKit/Tests/DSHKitTests/UI/MarkdownTextRunsTests.swift`（新增）

1. 连续段落 / 标题 / 列表 / 引用 → 一个 `.text` run
2. 代码块、表格、图片、分隔线各自成 `.block`，且把左右文本切开
3. 空输入 → 空数组
4. `separator`：列表项接列表项 = `"\n"`；标题之后 = `"\n"`；其余 = `"\n\n"`

**手工验收（模拟器截图）**

5. 一条含「段落 + 列表 + 引用 + 代码块 + 表格」的回复：顶部到底部的文本能一次拖选，
   代码/表格处停住；标题字号、加粗、行内代码、列表标记、`▍` 引用都还在
6. 用户绿色气泡里的引用卡片（`leadingQuote`）不受影响

## 预估依据

| 项 | 分钟 |
| --- | --- |
| DSHKit 分组 + 分隔符 + 单测 | 25 |
| 渲染器改造（AttributedString 组合） | 40 |
| 样式回归（标题/列表/引用/代码）+ 截图调 | 30 |
| 全量测试 + 架构检查 + 文档/检查点 | 25 |
| **合计** | **120** |

## 验收记录（2026-11-24）

| 项 | 结果 |
| --- | --- |
| `swift test`（DSHKit 全量） | 494 tests，0 failures（本 spec 新增 8 例） |
| `./scripts/check-architecture.sh` | ✅ 通过（180 个文件） |
| 渲染回归（demo-1：段落 + 表格 + 标题 + 列表 + 引用） | `docs/merged-text-preview.png`：标题/列表/引用/表格齐全，引用为 `▍` 前缀 |
| 跨行选择 | 单条消息内的文本块已是同一个 `Text`（结构性保证，非逐块）；真机手感待用户确认 |
| 遗留 | 代码块/表格/图片仍是选择边界；列表续行无悬挂缩进 |

**方向决策**：用户选择「保持自包含渲染器 + 合并文本块」，不恢复 Textual（否则最低系统回到 iOS 18）。
