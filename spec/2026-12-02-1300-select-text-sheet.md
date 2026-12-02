# 「选择文本」修好：长按 → 选择文本 → 原始 Markdown 可选中

> **Status**：Accepted（2026-12-02 12:59 用户明确交互：长按显示「选择文本」，点开后展示原始 md 并支持选择）
> **起始日期**：2026-12-02
> **预估工时**：30 分钟
> **对应问题**：长按菜单里点「选择文本」没有任何反应

## 背景 / 问题

`7f446b5`（2026-12-02，「消息能力改为长按菜单」）给消息行加了 `.contextMenu`，
把三个操作收进菜单——但同一次改动**删掉了弹出「选择文本」面板的 `.sheet`**：

```swift
Button { showingSelectableText = true } label: { ... }   // 状态被置 true
// ✗ 没有 .sheet(isPresented: $showingSelectableText)
```

于是点菜单项毫无反应。真机反馈「选择文本似乎失效了」。

## 目标与非目标

**目标**

1. 长按消息 → 菜单（复制 / 选择文本 / 引用）。
2. 点「选择文本」→ 打开 `SelectableTextSheet`，内容为**原始 Markdown**，
   用 `UITextView` 原生选中与复制（支持跨段、跨行，不受 SwiftUI `Text` 切块限制）。
3. 不新增任何常驻可见元素（不在气泡旁加按钮）。

**非目标**

- 不恢复气泡内的就地拖选：iOS 上 `.textSelection` 只能按单个 `Text` 生效，
  长按也常被系统菜单接管（2026-11-26 iPad 实测）；面板才是可靠出口。
- 不改 `SelectableTextSheet` 本身（它已经是 UITextView + 复制全部）。

## 方案

- `MessageRow` 恢复：
  ```swift
  .contextMenu { messageActions }
  .sheet(isPresented: $showingSelectableText) { SelectableTextSheet(text: message.text) }
  ```
- `messageActions` 只保留三个按钮（复制 / 选择文本 / 引用），不新增 UI。
- 同步更新项目技能库：把「长按菜单允许整行挂」和「加菜单项必须确认面板接上」记进去。

## 测试计划

| # | 检查 | 方式 |
| --- | --- | --- |
| U1 | 长按消息出现菜单 | 真机 |
| U2 | 点「选择文本」弹出面板，内容是原始 md | 真机 |
| U3 | 面板内可跨段选中并复制 | 真机 |
| C1 | 编译 | `xcodebuild` 模拟器 |
| C2 | preflight | 8/8 |

## 风险与回滚

| 风险 | 验证 | 回滚 |
| --- | --- | --- |
| 整行 `.contextMenu` 再次影响气泡内选择 | 真机长按 | 已明确不依赖气泡内选择；面板是主路径 |
| 面板打开时消息被裁掉（只显示已加载部分） | 真机 | `message.text` 是完整正文，不受渲染裁剪影响 |

## 被否决的方案

| 方案 | 否决理由 |
| --- | --- |
| 气泡旁常驻 `⋯` 按钮 | 用户明确不要新增可见元素 |
| 长按头像弹菜单 | 不可发现，且用户要的是长按消息本身 |
| 只修 `.textSelection` 就地选 | iOS 上做不到跨块；长按还会被系统菜单抢 |
