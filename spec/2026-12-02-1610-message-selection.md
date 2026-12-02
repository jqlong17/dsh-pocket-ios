# 消息文本选择：默认用原渲染，长按该条才切成可选中文本

> **Status**：Accepted（2026-12-02 16:10 用户确认；19:40 改为长按菜单，见文末「20:00 调整」）
> **起始日期**：2026-12-02
> **预估工时**：不适用（经过了 6 次方案迭代，最终形态稳定；迭代过程见文末「被否决的方案」）
> **对应提交**：`d84f3f1`（第二轮定位修正，最终版）；首个提交 `c217380`
> **对应问题**：长按消息要能直接选中文字、跨表格复制；同时不能牺牲平时的排版

## 背景 / 问题

消息正文原始方案是 SwiftUI `MarkdownBody`（表格、代码块、图片都是独立视图）。
SwiftUI 的 `.textSelection` 只能在一个 `Text` 内部选，**拖选到表格/代码块就断**，
用户想「把表格前后的文字一起选上」时做不到。

## 目标与解决方案（最终形态）

**平时**：保持原渲染（`MarkdownBody` / `CompactTable` / 图片原位），排版不变。

**长按某条消息**：

1. 该条就地切换成**一个 `UITextView`**（`SelectableMessageText`），内容为**原始 Markdown**：
   `###`、`-`、`>`、反引号、`**` 都原样显示，**不做任何行内高亮**；
2. **表格仍按表格渲染**：用 TextKit 1 的 `NSTextTable` 画进同一段文本（边框、表头底色、
   按内容算列宽的制表位对齐）——原始 `| --- |` 不可读，且表格要能整块选中；
3. **定位到按下的那一行**：
   - 长按识别器装在 window 上（`LongPressOnScrollView`，`cancelsTouchesInView = false`，
     不抢点击与滚动），拿到窗口坐标；
   - 每条消息登记窗口 frame，命中后**先算出原文字符偏移，再切换**（顺序很关键，见「踩坑」）；
   - 偏移算法：渲染器给每个文本 run 上报 frame + 纯文本（PreferenceKey，不改布局）→
     用同宽度测量出触点所在的字符 → 取该行文字（剥掉 `•`/`▍`/`-`/`>` 等渲染装饰）→
     回原文 `range(of:)` 得到偏移；
   - 按偏移选中该词，并把它滚进可视区（切换后内容变高，否则选区在屏幕外）；
4. 气泡下方「**完成**」退回渲染态；
5. **字号跟随 App 设置**：SwiftUI 的 `.dynamicTypeSize` 不会被 `UITextView` 继承，
   必须读 `TextSizePreference` 换算成 `UIContentSizeCategory` + `UIFontMetrics`。

## 踩过的坑（改这块之前先看）

1. **切换与定位的顺序**：先切换、后在 `onChange` 里算偏移 → 视图按「无偏移」渲染一次并标记
   「已定位」，之后偏移算好也不会再用，**永远停在第一行**。必须「命中即算，再切换」。
2. **行首装饰字符**：渲染时加的 `•`（列表）、`▍`（引用）原文里没有，直接按行首查找必然失败。
3. **选择模式内长按**：window 识别器会接管每一次长按，导致文本框里**选不动**。
   已在 `handleMessageLongPress` 里加 `guard selectingMessageId == nil`。
4. **行内 Markdown**：不要用 Foundation 的 `AttributedString(markdown:)`——中文夹 `**`
   会整段失效（`前**表格（含 H1/H2）**后` 原样输出）。用 DSHKit `InlineMarkdownParser`。
5. **字号**：`UITextView` 不继承 SwiftUI 的 dynamicTypeSize，会大一号。
6. **架构阈值**：这几块代码一度把两个 app 文件顶到 600 行以上，长按桥接放
   `PocketScrollGeometry.swift`、定位逻辑放 `ConnectionModel+Process.swift`。

## 被否决的方案（都实现过）

| 方案 | 否决理由 |
| --- | --- |
| 一直是可选中文本（不分模式） | 用户明确「之前的渲染效果更好」，表格/图片/标题观感下降 |
| 长按弹菜单（复制/选择文本/引用） | 用户明确不要这个菜单 |
| 长按 → 面板（正文/原文切换） | 多一层页面，用户要的是就地选 |
| 初次进入全选 | 用户明确「不要默认全选」 |
| 按高度比例映射位置 | 偏差大（原始 md 与渲染行数不同），改逐行映射 |
| 用 SwiftUI 组合手势取触点 | 「长按 + drag」在按住不动时不触发，长按根本进不来 |
| 触点在点击后由 SwiftUI 提供 | 长按回调不提供坐标 |

## 测试

- `DSHPocketUITests/testLongPressSwitchesToSelectableText`：平时是静态文本 → 长按后出现
  `message-selectable-text`；诊断断言定位偏移（实测 `offset=252/343`）。
- `InlineMarkdownParserTests`（8 条）、`SelectableTextPlannerTests`（5 条）覆盖行内/块级解析。
- `preflight` 8/8。

## 2026-12-02 20:00 调整：长按改回菜单（可扩展）

用户要求：「长按消息弹出选项，比如选择文本、生成记忆，扩展性更好」。

- 长按 → 原生菜单：**复制 / 选择文本 / 引用 / 生成记忆**；
- 「选择文本」仍进入原来的就地可选中文（原始 md + NSTextTable 表格 + 「完成」退出），
  并用长按那一刻记录的**窗口触点**做逐行定位（窗口识别器与 contextMenu 同时工作，
  诊断确认 offset 仍然算出来了）；
- 「生成记忆」打开 `SaveMemorySheet`（预填消息正文、选作用域：全局/本会话/本工作区），
  保存走 `MemoryModel.add`；
- 已选中一条时，长按**同一条**仍交给文本框（选词/拖把手），长按**另一条**会弹它的菜单，
  点「选择文本」即可切换（修掉了「点第二条没反应」）。

回归测试：`testLongPressSwitchesToSelectableText`、
`testLongPressSwitchesSelectionToAnotherMessage`（都先点菜单里的「选择文本」）。
