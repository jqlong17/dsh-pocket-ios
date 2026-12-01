# 前端防御性基础设施：LayoutLoopGuard / OutputCut / BottomDocks / #Preview

> **Status**：In Review
> **起始日期**：2026-12-02
> **预估工时**：**P0 60 分钟 · P1 90 分钟 · P2 180 分钟 · P3 持续（每改动 5 分钟）**，合计约 **5.5 小时**
> **来源**：竞品对比 `docs/竞品对比/2026-12-02-frontend-differences.md`
> **参考实现**：Fish Pocket（MIT，`~/projects/40-lab/references/fish-pocket`）——**只学思路，不抄代码**

## 背景 / 问题

竞品对比暴露我们前端的三类结构性问题（均有代码证据）：

1. **布局回路无法被发现**。2026-11/12 多次出现「气泡位置不对 / 卡片压住 / 键盘顶起」，
   每次靠人工看 `.layoutDebug` 数值与截图对比排查。`.layoutDebug` 只**记录数值**，
   不判断「同一视图是否在无意义地反复重排」。
2. **长输出全量渲染**。`MessageRow.markdownContent` 对工具输出一次性全量解析渲染；
   会话变长后卡顿。竞品用 `OutputCut` 做**有界渲染**（折叠 200 行 / 5,000 字符，展开上限 50,000）。
3. **底部浮层位置没有单一真源**。输入栏高度/键盘位移散在 `ConversationView`、`ComposerBar`、
   `PocketScrollGeometry` 三处，各自测量、互相影响，容易出现「提示条压在输入栏上」。
4. **没有 `#Preview`**：我们与竞品都是 0 处，UI 迭代只能整机跑。

**竞品做法（证据）**：

- `app/DshIOS/Core/LayoutLoopGuard.swift`：DEBUG 下按名字计数，1 秒 > 480 次记 fault；
  `-dshLayoutLoopTrap YES` 可断进调试器；Release 下是空函数。
- `app/DshIOS/Core/OutputCut.swift`：折叠 200 行 / 5k 字符，展开 50k 上限，按字节扫行。
- `app/DshIOS/Core/BottomDocks.swift`：每窗口一个 `@Observable` 注册表，**只有 dock 自己写自己的位置**，
  读取方只读不写，因此不会形成回路。

## 目标与非目标

**目标**

1. **P0**：DEBUG 下能自动发现「布局写回回路」，在 console 打一条 fault（不崩、不弹框）。
2. **P1**：长输出默认折叠，用户点「展开」后再渲染上限内容；**折叠态不解析全量 markdown**。
3. **P2**：输入栏/提示条的垂直位置收敛到**一个 `@Observable` 注册表**，写入方唯一。
4. **P3**：给 5 个最高频 View 加 `#Preview`（含深色与长文本两种状态）。

**非目标**

- 不做全局设计系统重构（`PocketChrome` 保留）。
- 不引入第三方观察框架（用系统 `Observation`）。
- 不改消息气泡视觉（本次只改「何时渲染多少」）。
- 不做 `BottomDocks` 的多窗口/多场景支持（当前单窗口，先留结构）。

## 参考实现（Prior art）

| 竞品文件 | 采纳什么 | 不采纳什么 |
| --- | --- | --- |
| `Core/LayoutLoopGuard.swift` | 命名打点 + 阈值 + DEBUG-only + 启动参数断点 | 它的 `os.Logger` 子系统命名 |
| `Core/OutputCut.swift` | 折叠/展开两档上限 + 按字节计行 | 它的具体字数常量（我们按渲染成本重定） |
| `Core/BottomDocks.swift` | 单窗口注册表 + 单向写入 | 它的多窗口/多 tab 场景（我们没有） |
| `Core/*.swift` 目录 | **核心基础设施独立成目录** | 它把业务放进 Core 的习惯 |

## 方案

### 目录结构（新增）

```
DSHKit/Sources/DSHKit/UI/
  LayoutLoopGuard.swift        ← 纯逻辑（计数 + 阈值 + 判定），可单测
  OutputCut.swift              ← 纯逻辑（切分/截断/计行），可单测

DSHPocket/Views/
  LayoutLoopProbe.swift        ← ViewModifier：在测量并写回处 tick("名字")
  BottomDockRegistry.swift     ← @Observable 注册表（App 层，不进 Kit）
  MessageOutputView.swift      ← 折叠/展开容器（替代 markdownContent 直接调用）

DSHKit/Tests/DSHKitTests/
  LayoutLoopGuardTests.swift
  OutputCutTests.swift
```

### P0 · LayoutLoopGuard（60 分钟）

**接口（DSHKit，纯逻辑）**

```swift
public struct LayoutLoopGuard {
    public init(limit: Int = 480, window: TimeInterval = 1.0)
    public mutating func tick(_ name: String, now: TimeInterval) -> Bool  // true = 超阈值
}
```

**App 接线（DEBUG only）**

```swift
// LayoutLoopProbe.swift
extension View {
    func layoutLoopProbe(_ name: StaticString, _ guard: LayoutLoopGuard = .shared) -> some View
}
```

**打点位置（首批 3 处）**：

1. `ConversationView` 的滚动几何写回（`PocketScrollGeometry` 回调处）
2. `ComposerBar` 的高度测量写回
3. `MessageRow` 里 `.layoutDebug("C2"/"C5")` 相邻的 frame 计算处

**判定**：同一名字 1 秒内 > 480 次 → `DiagFileLog.log("layout-loop: \(name) \(count)/s")`（Release 空实现）。

### P1 · OutputCut（90 分钟）

**接口（DSHKit）**

```swift
public struct OutputCut: Equatable {
    public static let foldedLines = 200
    public static let foldedChars = 5_000
    public static let expandedChars = 50_000
    public init(_ text: String)
    public var folded: String   // 行/字符双上限，优先按行切
    public var expanded: String // 上限截断，尾部标注「已截断」
    public var isTruncated: Bool
    public var lineCount: Int   // 按字节扫描，不 split
}
```

**App 接线**：

- 新增 `MessageOutputView`：`@State private var expanded = false`；
  - 折叠态：`OutputCut(text).folded` → 轻量渲染（纯文本 + 行内代码，不做表格/列表全量解析）
  - 展开态：`expanded` → 完整 `MarkdownRenderer`
  - 超过阈值时显示「展开全部（还有 N 行）」
- `MessageRow.markdownContent` 改为调用 `MessageOutputView`。

### P2 · BottomDocks（180 分钟）

**接口（App 层）**

```swift
@MainActor @Observable
final class BottomDockRegistry {
    func setTop(_ top: CGFloat, for id: UUID)
    func remove(_ id: UUID)
    var composerTop: CGFloat? { get }   // 供提示条定位
}
```

**规则（照抄竞品的关键约束）**：**只有 dock 写自己的位置；读取方只读，不写回**。

**迁移点**：`ComposerBar`（写入）、`ConversationView`（只读，用于提示条偏移）、`PocketScrollGeometry`（只读）。

### P3 · #Preview（持续）

首批 5 个：`MessageRow`（长文本 / 图片 / 折叠输出）、`ComposerBar`（空/有草稿）、
`ConnectView`（错误态）、`UserQuestionCard`、`ConversationTimeline`。**每个含深色 + 长文本。**

## 测试计划（TDD：先写失败测试）

### 单元测试（DSHKit，`swift test`）

| # | 用例 | 断言 |
| --- | --- | --- |
| U1 | `LayoutLoopGuard` 未超阈值 | 1 秒内 100 次 tick → 全 false |
| U2 | 超阈值只报一次 | 第 481 次 true，之后 1 秒内仍 true 但不重复计数 |
| U3 | 窗口滚动后重置 | 跨 1 秒后计数归零 |
| U4 | 多名字互不干扰 | A 超阈值不影响 B |
| U5 | `OutputCut` 折叠行上限 | 300 行 → folded 200 行 + isTruncated |
| U6 | `OutputCut` 折叠字符上限 | 超长单行 → 截到 5,000 字符 |
| U7 | `OutputCut` 展开上限 | 60,000 字符 → 50,000 + 尾部标注 |
| U8 | `OutputCut` 行数统计 | CRLF/LF 混合、末尾无换行都正确 |

### App 层测试（XCTest，模拟器）

| # | 用例 | 目标 |
| --- | --- | --- |
| A1 | 长输出消息默认折叠 | `MessageOutputView` 初始状态 `expanded == false` |
| A2 | 点「展开全部」后渲染完整 | `expanded == true` 且字符数 > 折叠上限 |
| A3 | 注册表单向写入 | `setTop` 后 `composerTop` 更新；读取不改变它 |

### 端到端 / UI 测试（`DSHPocketUITests`，`preflight --release` 必须跑）

| # | 场景 | 断言 |
| --- | --- | --- |
| E1 | 打开含长输出的会话 | 首屏出现「展开全部」按钮，界面可滚动不卡（3 秒内可交互） |
| E2 | 点展开 → 再折叠 | 两次状态切换后仍可滚动，无重复展开按钮 |
| E3 | 键盘弹出 | 提示条不压在输入栏上（提示条底部 ≤ composer 顶部） |
| E4 | 深色模式截图 | `#Preview` 对应真机深色下无对比度问题（人工核） |

**通过标准**：U1–U8、A1–A3、E1–E4 全绿 + `./scripts/preflight.sh --release` 通过。

## 预估工时

| 项 | 拆分 |
| --- | --- |
| P0 | 纯逻辑 25 + 接线 20 + 测试 15 = **60** |
| P1 | 纯逻辑 30 + View 30 + 测试 30 = **90** |
| P2 | 注册表 60 + 迁移 3 处 90 + 测试 30 = **180** |
| P3 | 5 个 Preview ≈ **30**（每处 5–6 分钟） |

## 风险与回滚

| 风险 | 验证 | 回滚 |
| --- | --- | --- |
| P0 误报（正常动画超阈值） | 阈值 480/s 远高于 120Hz 帧率；用真机滚动+转场各测 3 分钟 | 提高阈值或关闭该打点 |
| P1 折叠后用户找不到内容 | E1 断言「展开全部」可见 | 改成默认展开 + 手动折叠 |
| P1 折叠渲染与完整渲染差异 | 对比同一消息两种状态的文本 diff | 折叠态改用同一渲染器 + 截断输入 |
| P2 迁移漏改导致位置跳动 | E3 + 真机三种键盘状态 | 保留旧路径开关（一周后删） |

## 被否决的方案

1. **全局替换 markdown 渲染器**：风险大、与本次目标无关。**否决。**
2. **用 Instruments 抓布局回路**：事后排查、不能长期盯。**否决。**
3. **BottomDocks 采用 `PreferenceKey` 汇总**：会引入「写→读→再写」回路，**正是要消除的模式**。**否决。**
4. **把所有 View 一次性补 `#Preview`**：收益递减，**先 5 个**。

## 未决问题

1. P0 的 fault 是否要进 `diag.log`？（倾向：进，便于真机回溯）
2. P1 折叠阈值按「行」还是「字符」优先？（倾向：先撞哪个限哪个，测试覆盖两者）
3. P2 是否顺带统一「滚动到底部」的触发源？（倾向：1.1.6 再做）
