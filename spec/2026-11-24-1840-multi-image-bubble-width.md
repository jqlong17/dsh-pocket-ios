# 多图消息撑爆气泡宽度：缩略图换行 + 气泡最大宽度

> **Status**：Implemented
> **起始日期**：2026-11-24
> **预估工时**：90 分钟（实际约 95 分钟，含两轮构建/装机验证）
> **对应提交**：（实现后回填）

## 背景 / 问题

用户报（2026-11-24）：「发送消息多图比如 5 个图的时候宽度会被撑爆，iOS 端甚至看不到发送按钮。」

真机 + 模拟器复现（`DSH_DEMO=1 DSH_OPEN=demo-4`，把示例用户消息的图片改成 5 张，截图 `/tmp/repro-5img.png`）：

1. 用户气泡里的缩略图是 `HStack` 里 5 个固定 **88pt** 的图：
   `5 × 88 + 4 × 6 = 464pt`，而 iPhone 一屏内容宽约 361pt（393 - 32 padding）。
2. `HStack` 对固定宽度子视图**不会收缩**，`Spacer(minLength: 44)` 也被压到最小 44，
   于是这一行的最小宽度 = 44 + 464 + 26（气泡内边距）≈ 534pt > 屏宽。
3. 消息列表内层 `VStack` 因此报出超大宽度，外层 `ScrollView` 的**整页宽度被撑开**：
   截图里标题、气泡、表格全部左移被裁，底部输入行按撑宽后的页宽布局，
   **发送按钮被推到屏幕右侧之外**（这就是用户说的「看不到发送按钮」）。

一句话：**一处超宽内容把整页宽度撑开，毁掉的是整个对话页的布局，不止是那张气泡。**

## 目标与非目标

**目标**

1. 用户消息的图片缩略图按可用宽度**自动换行**（5 张 → 3 + 2，两行），不再单行溢出。
2. 气泡（用户 / 助手）宽度**上限 = 列表行宽 - 44**，任何内容都不能把整页撑宽。
3. 模拟器截图验证：5 图消息 + 输入栏发送按钮同时完整可见。

**非目标**

- 不改缩略图尺寸（仍是 88pt）、圆角、点击全屏逻辑。
- 不动 `ComposerBar` 的草稿图行（它本来就是横向 `ScrollView`，不溢出）。
- 不改助手消息的 150pt 图片（纵向排列，不会横向溢出）。
- 不引入通用的 `FlowLayout` 组件（见「被否决的方案」B）。

## 参考实现（Prior art）

- **本仓库既有结论**：`ios-conversation-ui` skill 明确「不要在纵向列表里嵌套横向 `ScrollView`」，
  所以图片行不能用横向滚动解决，只能换行。
- **WeChat / iMessage**：多图消息用固定列数的网格（3 列），行数随数量增长——采用「按可用宽度算列数」。
- **Element X iOS**（`docs/参考项目` 之外，公开仓库）：媒体消息用 `UICollectionView` 网格 + 每行最大宽度约束；
  它靠现成布局系统算列数，我们这里是 SwiftUI `VStack`，没有等价能力，只能用「算出每行几个」的显式布局。

**不采用**：通用 `FlowLayout: Layout`（见下）。

## 方案

### 第 1 步：把「每行几个」做成纯逻辑（DSHKit，可单测）

- 做什么：新增 `DSHKit/Sources/DSHKit/Store/ThumbnailWrapLayout.swift`

  ```swift
  public enum ThumbnailWrapLayout {
      /// 一行能放几个缩略图。至少 1（再窄也不返回 0，否则永不显示）。
      public static func columnsPerRow(availableWidth: CGFloat, itemSize: CGFloat, spacing: CGFloat) -> Int
      /// 按行切块，供 UI 分行渲染。
      public static func rows<T>(_ items: [T], availableWidth: CGFloat, itemSize: CGFloat, spacing: CGFloat) -> [[T]]
  }
  ```

- **为什么这么做**：列数计算是纯函数，边界（宽度 0、负数、itemSize 0、极窄屏）必须可测；
  放进 `MessageRow` 里就只能靠截图猜。
- **为什么不那样做**：不把算好的行直接交给 `LazyVGrid`——`LazyVGrid` 在 `VStack` 里同样要报 ideal width，
  又会把「一行的总宽」当成 ideal 宽度，回到同一个坑（见被否决方案 A）。

### 第 2 步：气泡拿到「行宽」，缩略图按行渲染

- 做什么：
  - `ConversationView` 用 `onGeometryChange` 量出列表内容宽度 → `@State listContentWidth`；
    传给 `MessageRow(maxBubbleWidth: max(160, listContentWidth - 44))`。
  - `MessageRow.userImageThumbnails` 改成 `VStack(spacing: 6) { ForEach(rows) { HStack { ... } } }`，
    `availableWidth = maxBubbleWidth - 13 * 2`（气泡内边距）。
  - 气泡内容 `.frame(maxWidth: maxBubbleWidth, alignment: .leading)` 兜底。
- **为什么这么做**：`MessageRow` 在 `HStack { Spacer(minLength: 44); content }` 里，
  可用宽度不是自有属性；显式传入让「列数」与「实际排版宽度」用同一个数，不会错位。
- **为什么不用 GeometryReader 包气泡**：`GeometryReader` 是贪心的（吃满宽高），
  会破坏气泡的「按内容自适应高度」，把每个气泡撑成整行高。
- 改动范围：`DSHPocket/Views/MessageRow.swift`、`DSHPocket/Views/ConversationView.swift`。

## 被否决的方案（Rationale & Alternatives）

**A. 自定义 `FlowLayout: Layout` 做换行** —— 最"正统"，但在 `HStack` 里它的 ideal width
（nil proposal 时）只能返回"一张图宽"或"一整行宽"，前者让气泡永远单列、后者继续撑爆。
要修好还得把可用宽度传进来，那就和第 2 步一样了，却多一个不可单测的布局类型。**否决。**

**B. 横向 `ScrollView` 包图片行**（与输入栏草稿图一致）—— 违反本仓库既有结论：
纵向列表里嵌套横向滚动在 iOS 26 上会出现错位绘制。**否决。**

**C. 把缩略图改小（如 5 张时缩到 60pt）** —— 治不了 9 张、12 张；宽度计算仍会溢出。**否决。**

**D. 只加 `.clipped()`** —— 内容仍超宽，整页依旧被撑开，发送按钮照样看不见。**否决。**

## 代价与风险（Drawbacks & Risks）

| 风险 | 处理 |
| --- | --- |
| 宽度测量晚一拍，首帧列数可能按 0 宽算成 1 列 | `maxBubbleWidth` 默认值取 `UIScreen` 级保守值（`max(160, ...)`），且测量回调在首次布局后立即触发，仅影响一帧 |
| 传给 `MessageRow` 的宽度在 iPad 分栏 / 旋转后会变 | 用 `onGeometryChange` 持续更新，而不是只取一次 |
| 气泡加了 `maxWidth` 后长英文单词仍可能溢出 | `Text`/Markdown 自身会断行；这不是本次要解决的问题 |

## 已定结论（Decisions）

- 换行规则：按可用宽度算列数，**不做**「5 张以上缩成 2 行宫格」之类的特例。
- 最大宽度用「列表行宽 - 44」而不是「屏宽 - 常数」：Spacer 的最小宽度就是 44，跟着它走。

## 测试计划（先红后绿）

**target**：`DSHKIT/Tests/DSHKITests/Store/ThumbnailWrapLayoutTests.swift`（新增）

1. 5 张 88pt、间距 6、可用 291pt → 每行 3 张，行数 2
2. 可用宽度超大 → 全部一行
3. 可用宽度 < 一张图 → 每行 1 张（不返回 0）
4. 可用宽度 0 / 负数 / itemSize 0 / spacing 负数 → 不崩溃，每行 1 张
5. `rows` 保持原顺序、不丢元素（9 张 → 3 行 × 3）

**手工验收（模拟器截图）**

6. `DSH_DEMO=1 DSH_OPEN=demo-4`（临时 5 图）→ 两行缩略图、页面不左移、发送按钮可见
7. 同页面把示例改回 1 图 → 单图样式不变

## 预估依据

| 项 | 分钟 |
| --- | --- |
| 复现 + 定位（构建、装机、截图） | 25 |
| DSHKit 纯逻辑 + 单测 | 20 |
| MessageRow / ConversationView 改动 | 25 |
| 模拟器验证 + 回退临时 demo 改动 | 15 |
| 文档（skill 条目 + 检查点） | 5 |
| **合计** | **90** |

## 验收记录（2026-11-24）

| 项 | 结果 |
| --- | --- |
| `swift test`（DSHKit 全量） | 486 tests，0 failures |
| `./scripts/check-architecture.sh` | ✅ 通过（179 个文件） |
| 5 图复现（修复前） | 整页左移、发送按钮出屏（`/tmp/repro-5img.png`） |
| 5 图修复后 | 缩略图 3+2 两行、页面完整、发送按钮可见（`/tmp/final-5img.png`） |
| 单图回归 | 与修复前一致（`/tmp/final-1img.png`） |

**target**：`DSHKit/Tests/DSHKitTests/ThumbnailWrapLayoutTests.swift`（6 个用例）、
`DSHKit/Tests/DSHKitTests/UI/BubbleWidthPolicyTests.swift`（5 个用例）。

> **工时口径说明**：`estimate-accuracy.sh` 记到 168.6 分钟，是因为 baseline 检查点落在当天
> 15:48 的旧 HEAD（c9c4ef8）上，脚本按 **commit 时间**算差值。本次实际墙钟约 10 分钟
> （18:32 开始复现 → 18:36 提交）。下次开 bugfix 前先把工作区提交干净，baseline 才准。
