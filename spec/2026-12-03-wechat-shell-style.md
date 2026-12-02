# 微信式骨架：会话列表 / 对话页 / 输入栏（纯样式）

> **Status**：Approved（2026-12-03 PM：保留品牌绿；范围＝列表+对话+输入栏；做头像）
> **预估工时**：120 分钟
> **性质**：**纯样式**，不改任何连接/数据/发送逻辑

## 背景

PM 反馈：喜欢微信的「稳定感」。拆解下来，稳定感来自六件与功能无关的事：

1. 颜色极少（白 / 浅灰 / 一个品牌色）
2. 间距恒定（4·8 网格）
3. 圆角小（气泡 6–8，不是 18）
4. 有头像作锚点
5. 分隔线内缩，不顶边
6. 状态变化不改变行高（无骨架闪动）

**目标：把这三处降到微信的克制程度，内容能力（Markdown/代码块/过程折叠）不动。**

## 目标与非目标

**目标**

1. 会话列表：行高 72、图标 44 圆角 10、标题 17 semibold、副标题 15 灰、分隔线左内缩 16。
2. 对话页：背景浅灰、气泡圆角 8、内边距 12×9、最大宽度 75%、行距 10、时间分隔居中。
3. 头像：助手用品牌图标（36pt 圆），用户用默认头像（36pt 圆）。
4. 输入栏：白底 + 顶部 0.5pt 分隔线；圆角 8；`+` 在左、发送在右（有文字时品牌绿）。

**非目标**

- 不改设置页（微信「我」页风格留待后续）。
- 不改 Markdown/代码块/表格渲染。
- 不改气泡尾巴（我们不做三角）。
- 不改任何连接、发送、存储逻辑。

## 设计令牌（新增到 PocketChrome）

```swift
/// 对话页背景（微信 #EDEDED 的克制版，略浅）
static let chatBackground = Color(red: 0.95, green: 0.95, blue: 0.95)
/// 列表行高 / 图标 / 分隔线内缩
static let listRowHeight: CGFloat = 72
static let listIconSize: CGFloat = 44
static let separatorInset: CGFloat = 16
/// 气泡
static let bubbleRadius: CGFloat = 8
static let bubblePaddingH: CGFloat = 12
static let bubblePaddingV: CGFloat = 9
static let bubbleMaxWidthRatio: CGFloat = 0.75
static let messageSpacing: CGFloat = 10
/// 头像
static let avatarSize: CGFloat = 36
```

## 具体改动

| 文件 | 改动 |
| --- | --- |
| `Views/JobsToolbarButton.swift`（PocketChrome） | 加上述令牌 |
| `Views/ConnectedView.swift` | 行：图标 28→44 圆角 10；标题 `.body.weight(.medium)`→17 semibold；副标题 `.caption`→15；行内边距；分隔线内缩 16 |
| `Views/MessageRow.swift` | 加头像（助手品牌圆 / 用户默认圆）；气泡圆角 18→8；内边距 14×11→12×9；消息间距 8→10；对话页背景色由父视图设置 |
| `Views/ConversationView.swift` | 列表背景改为 `PocketChrome.chatBackground` |
| `Views/ComposerBar.swift` | 白底 + 顶部 0.5pt 分隔线；输入框圆角 10→8；`+` 移到最左；发送按钮固定右侧品牌绿 |
| `Support/Localization.swift` | 新文案（如「我」）如需要 |

## 测试计划（样式，仍要可验证）

| # | 检查 | 方式 |
| --- | --- | --- |
| S1 | 列表行高 72±1、图标 44 | 模拟器截图 + `.layoutDebug` 标注 |
| S2 | 气泡圆角 8、内边距 12×9 | 截图对比 |
| S3 | 头像存在且不挤压文字（长标题不换行崩溃） | 真机长标题 |
| S4 | 输入栏：有文字时发送按钮为品牌绿 | 手动 |
| S5 | 深色模式下对比度仍可读 | 模拟器切换外观截图 |
| S6 | `preflight` 8 项全绿；`check-architecture` 0 违规 | 脚本 |

## 风险与回滚

| 风险 | 验证 | 回滚 |
| --- | --- | --- |
| 行高变高导致一屏可见会话变少 | S1 截图对比 | 行高 72→68 |
| 气泡变窄（75%）后表格更挤 | 长表格消息真机试 | 上限改 82% |
| 头像使气泡可用宽度变小 | 长文本换行情况 | 头像 36→32，或仅在列表显示 |
| 输入栏改结构影响发送 | 发送/长文本/图片各一次 | 保留旧结构，只改配色 |

## 被否决的方案

1. **换成微信绿**：PM 明确保留品牌绿。**否决。**
2. **气泡加小三角**：AI 长内容下显啰嗦。**否决。**
3. **设置页一起微信化**：范围过大，先做三处。**否决（后续）。**
4. **引入设计系统库**：纯 SwiftUI 手写够用，加依赖不值。**否决。**

## 未决问题

1. 头像里的「用户」用什么图？（倾向：品牌色的首字母圆）
2. 时间分隔要不要每条都显示？（倾向：按微信规则，超过 5 分钟才显示）
