# 设置页分组重排：按使用前提与频率排座次

> **Status**：**Accepted**
> 说明：本项目 spec 的 Status 四态（Draft / In Review / Accepted / Superseded）**没有 Done 态**，
> 已完成的事实靠下表与文末「验收记录」表达，不改四态语义。
> **起始日期**：2026-12-02
> **预估工时**：90 分钟（实际约 100 分钟，其中 40 分钟耗在类型检查与跨文件可见性上，见「踩坑记录」）
> **对应提交**：`1ea71ee`（设置重排）+ `f12c1ed`（install-device.sh）
> **对应问题**：用户「设置页面感觉都是随便放的，缺少逻辑」

**完成度一览**

| 项 | 状态 |
| --- | --- |
| 分组顺序重排（10 组） | ✅ 完成 |
| 三段碎组合并（外观与阅读 / 提醒与发送） | ✅ 完成 |
| 「断开连接」并入「当前连接」段 | ✅ 完成（2026-12-02 11:55 用户反馈后调整；原方案是移到底部，见文末「后续调整」） |
| 拆文件让主文件回到 600 行阈值内 | ✅ 完成（598 → 338 行） |
| `xcodebuild` 编译 | ✅ `** BUILD SUCCEEDED **` |
| 真机安装并启动 | ✅ iPhone 17 Pro |
| 静态检查（架构 / 本地化） | ✅ 0 违规、无新增未翻译 |
| 真机目视确认（S1–S4） | ⏳ 已装机，等用户翻一遍 |
| 提交 git | ⬜ 未提交（工作区 11 改 4 新） |

## 背景 / 问题

设置页此前是逐次加功能堆出来的，症状有三类：

1. **顺序没有依据**：字号、显示方式、工具过程各占一个 Section，中间夹着别的组；
   完成提醒和「繁忙时发送行为」隔得很远，虽然服务的是同一个场景。
2. **同一件事说两遍**：「主机」列出所有机器，「当前连接」又列一遍地址与状态，
   用户看不出这两块的区别。
3. **破坏性操作在屏幕中间**：「断开连接」原本标称「连接组内最后」，
   但它下面还有一整屏设置——组内最后 ≠ 屏幕底部，误触一次就要重新扫码。

## 目标与非目标

**目标（可验证）**

1. 分组顺序能对应上一条口头解释，不靠翻代码。
2. 「断开连接」与它所属的「当前连接」同段，不再单独占一段；按下后必有确认弹窗
   （原目标写的是「不在首屏、位于全部配置项之后」，2026-12-02 11:55 用户反馈后改判，
   见文末「后续调整」）。
3. 主文件行数回到 app 层 600 行阈值内，且不触发类型检查超时。
4. 新增文案全部有英文映射。

**非目标**

- 不改任何控件的行为、不删任何设置项。
- 不做「微信『我』页」那种视觉重构（那是 `2026-12-03-wechat-shell-style.md`）。

## 方案

### 1. 四条排序原则（写进 `AppSettingsSheet.body` 顶部注释）

1. **连接置顶独占一组**：连不上就什么都看不到，它是唯一前提。
2. **越少改的越靠前，越像调试的越靠后**；语言按 iOS 惯例靠尾
   （系统设置里「语言与地区」也在「通用」靠后），且改语言会重建整个界面，不该在首屏。
3. **同一件事只出现一次**。
4. **破坏性操作跟随它所属的那一组，防误触交给确认弹窗**（2026-12-02 调整）。

### 2. 最终顺序

```
连接 → 添加 → 当前连接（含「断开连接」一行）
→ 外观与阅读 → 提醒与发送 → 工作区
→ 数据与隐私 → 语言 → 关于 → 调试
```

### 3. 文件拆分

| 文件 | 行数 | 内容 |
| --- | --- | --- |
| `Views/AppSettingsSheet.swift` | 338 | 状态、alert 链、`body` 顺序声明 |
| `Views/AppSettingsSheet+Sections.swift` | 229 | 6 个 `@ViewBuilder` 段 |
| `Views/SettingsTailSections.swift` | 152 | 数据与隐私 / 语言 / 关于 / 调试 |
| `Views/Sparkline.swift` | 73 | 从主文件抽出的延迟迷你图 |

拆分的**直接原因不是行数，是类型检查**：全部塞进一个 `Form { }` 闭包时，
整个表达式超过 Swift 类型检查时限 → `unable to type-check this expression in reasonable time`
（报错指向「自动切换连接」那一行）。每段独立成 `some View` 属性后秒过。

## 踩坑记录（供后来者省时间）

1. **跨文件可见性**：`private` / `fileprivate` 成员在 `body` 所在文件之外**不可见**，
   即使用同一个类型的 `extension` 也不行。`@AppStorage` 的 `$` 投影同样受限。
   连踩三轮构建失败，最终把 `textSizeRaw` / `sessionListModeRaw` / `showingScanner` /
   `showingDisconnectConfirm` / `openReorder()` 全改 internal。
   代价：这些成员对 app 目标全局可见。可接受——它们只被这两三个文件使用，
   靠文件头注释约束；若将来扩散，改成把 Binding 通过 init 传入而不是直接读属性。
2. **`SelectionValue` 推断失败是假象**：`$sessionListModeRaw` 不可访问时，
   `Picker(selection:)` 同时报 `generic parameter 'SelectionValue' could not be inferred`。
   修掉可见性后这条自动消失。
3. **别用脚本改缩进**：两次尝试用 Python 批量搬代码块都把缩进/结构改坏，
   最后改成「从 `git show HEAD:` 读原块 → 手写目标文件」。

## 测试计划

| # | 检查 | 方式 | 结果 |
| --- | --- | --- | --- |
| S1 | 分组顺序符合上表 | 真机目视 | ⏳ 待用户确认 |
| S2 | 「断开连接」滚到尾部才出现 | 真机目视 | ⏳ 待用户确认 |
| S3 | 外观与阅读三项仍在同一段、能改 | 真机点一遍 | ⏳ 待用户确认 |
| S4 | 语言切换后界面立即生效 | 真机切一次 | ⏳ 待用户确认 |
| C1 | 架构检查 | `bash scripts/check-architecture.sh` | ✅ 通过（211 文件，0 违规） |
| C2 | 本地化 | `python3 scripts/check-l10n.py` | ✅ 无新增未翻译 |
| C3 | 编译 | `scripts/install-device.sh` | ✅ `** BUILD SUCCEEDED **` |
| C4 | 装机 | `xcrun devicectl device install app` | ✅ iPhone 17 Pro（`00008150-…401C`） |

## 验收记录（2026-12-02 11:34）

**做过什么**

1. `AppSettingsSheet.swift`：`Form` 内只保留 11 段的顺序声明（每段一行 + 一句用途注释），
   把 4 条排序原则写成顶部注释。598 → 338 行。
2. 新建 `AppSettingsSheet+Sections.swift`：7 个 `@ViewBuilder` 段
   （connectionSection / addSection / currentConnectionSection / appearanceSection /
   alertsAndSendSection / workspaceSection；断开一行并入 currentConnectionSection）。
3. 重写 `SettingsTailSections.swift`：数据与隐私 / 语言 / 关于（新建，吸收原本散落的版本号）/
   调试；`versionText` 由主文件传入，避免两处各读一遍 Bundle。
4. 抽出 `Sparkline.swift`（需 `import DSHKit`，用 `LatencySeries`）。
5. `project.pbxproj` 里为两个新文件各补 4 处登记（PBXFileReference / PBXBuildFile /
   group children / Sources phase），已核对计数 = 4。

**构建过程（三次失败，原因都在「跨文件可见性」，不在业务逻辑）**

| 轮次 | 报错 | 修法 |
| --- | --- | --- |
| 1 | `unable to type-check this expression in reasonable time` @ `AppSettingsSheet.swift:155`（「自动切换连接」） | 拆成 7 个 `some View` 属性 |
| 2 | `'connectionSection' is inaccessible due to 'private'` ×7 | 段属性去掉 `private` |
| 3 | `'$sessionListModeRaw'` / `'openReorder'` 不可访问 + `SelectionValue` 推断失败 | 三个属性与 `openReorder()` 改 internal |

**未做 / 未验证**

- `swift test` 未跑：与连接 spec 同因（沙箱内 `swift test` 也要调 `sandbox-exec`）。
  本次改动无 DSHKit 逻辑，只动了视图层，风险主要是编译期而非行为，但仍应跑一次 `preflight.sh`。
- 用户尚未在真机上确认 S1–S4。

## 后续调整（2026-12-02 11:55，用户反馈）

**用户原话**：「断开连接这个模块的位置是不是还应该优化下，应该放在连接那里。」

采纳。理由：断开的语义是「结束这条连接」，用户找它时的上下文就是「我现在连的是哪台、
哪条路」；放在页面尾部（原方案）解决了误触，但把寻找成本转嫁给了用户。
**防误触的闸是按下后的确认弹窗，不是行在页面里的位置**——藏起来挡不住误触，只让人找不到。

**改动**：

- 删除独立的 `disconnectSection`（11 组 → 10 组）；
- 在 `currentConnectionSection` 的 `Section` 内加一行 `Button(role: .destructive)`
  （居中红字，不填满、不加重 icon），原来的 footer 说明并入该段；
- `AppSettingsSheet.body` 的顺序声明与「原则四」注释同步改掉——**旧注释写着「永远压在本页最后」，
  与实际顺序不符，属于会误导后来者的漂移**。

## 遗留 / 待完成

1. ~~「断开连接」并未真正在全页最末~~ → 已由上面的「后续调整」解决（并入「当前连接」）。
2. **外观与阅读三项挤在一段**：真机上可能显得密。若用户反馈，改为「字号 + 显示方式」一段、
   「工具过程」单独一段（它带长说明，本来就更像一条独立偏好）。
3. **「关于」段的 `replayOnboardingRequested`**：改到了尾部四段里，
   `accessibilityIdentifier("settings-replay-onboarding")` 已保留，但 UI 测试是否按位置定位过，
   本次没核对。
4. **仍未处理的历史遗留**（与本 spec 无关，一并列出免得丢）：
   - tab 切换时「深度求索中」这一行的闪烁（建议固定行高占位）；
   - 气泡下方的复制/引用图标、气泡与头像顶部对齐；
   - `CHANGELOG.md` 停在 1.0.7；
   - `CONTEXT.md` 写 `inSessionMessageLimit` 为 30，实际 200；
   - `spec/` 与 `docs/` 在 `.gitignore` 里但历史上被跟踪过。
5. **未提交**：建议拆两个 commit
   （`fix(connection): …` 与 `refactor(settings): …`），尚未执行。
