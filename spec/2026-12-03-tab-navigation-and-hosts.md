# 底部 Tab 导航：会话 / 机器 / 设置（多机切换）

> **Status**：Approved（2026-12-03 PM 决策：方案 C + “机器”命名）
> **起始日期**：2026-12-03
> **预估工时**：约 **1 天**（480 分钟）；与 BottomDocks（P2）合并做，见「时机」
> **前置**：`spec/2026-12-02-frontend-defenses-from-fish-pocket.md`（P2 BottomDocks）

## 背景 / 问题

1. **功能变多，但入口没变**：会话、连接、设置、主机管理、扫码、插件全部挤在
   首页用「左上角汉堡 + 右上角齿轮」承载。用户找不到，我们也难描述位置。
2. **多机切换成本高**：切一台机器 = 打开设置 → 找主机 → 选地址 → 点切换（**4 步**）。
   用户已有多台 DSH（MacBook + 云主机），这个动作会越来越频繁。
3. **“连接首页”是个过渡页**：它承载的是**配对流程**，不该是“没有会话时看的东西”。
   现在它同时兼任「主入口」与「空状态」，职责混在一起。
4. **设置里混了两类东西**：偏好（外观/通知）与连接管理（主机/地址/删除）。
   后者天然属于「机器」，不属于「设置」。

## 决策（已定）

| 决策 | 选择 |
| --- | --- |
| Tab 数量 | **3 个**（会话 / 机器 / 设置） |
| Tab 2 命名 | **机器** |
| 多机会话展示 | **方案 C：分组保留（现有工作区）+ 机器胶囊过滤** |
| 连接首页去向 | **降级为「无机器时的会话空状态」与「+ 扫码配对流程」** |
| 设置拆分 | **连接管理 → 机器 tab；偏好 → 设置 tab** |
| 时机 | **1.1.6，与 BottomDocks 合并** |

## 目标与非目标

**目标**

1. 三个 Tab 职责单一：会话（内容）/ 机器（连接对象）/ 设置（偏好）。
2. **切机器 ≤ 1 步**（机器 tab 点卡片）。
3. 会话列表支持「全部 / 各机器」胶囊过滤，**分组规则不变**（工作区）。
4. 通知/深链打开会话时，自动落到「会话」tab（不出现悬空的 tab 栈）。
5. iPad 上不崩：仍是单列 + 底栏（分栏留给 1.2）。

**非目标**

- 不做 iPad 侧边栏分栏（`NavigationSplitView`）。
- 不做「跨机器统一搜索」（会话搜索仍只搜当前过滤范围）。
- 不做第四个 Tab（插件市场；等有独立入口需求再说）。
- 不改会话详情页结构。

## 参考实现（Prior art）

- **Apple HIG Tab bars**：3–5 个 tab、每个 tab 保持自己的导航栈、切 tab 保留状态。
- **Fish Pocket**：底部 4 tab（对话 / Bot / 收集 / 探索），`BottomDocks` 统一底部浮层位置。
  **采纳**：底部 dock 的「单一测量源」思路；**不采纳**它的 4 tab 与 Bot 概念。
- **现有代码**：`RootView`（汉堡 + 齿轮）、`ConnectView`、`AppSettingsSheet`、`SessionListMode`。

## 信息架构

### Tab ① 会话（默认）

```
┌ 顶栏：[当前机器 ▾]         [搜索]
├ 胶囊：[全部] [MacBook] [阿里云]
├ 列表（按工作区分组，原样保留）
└ 空状态：没有机器 → 引导「去添加机器」；有机器但无会话 → 「新建会话」
```

- 顶栏「当前机器 ▾」= 快捷切换（**与机器 tab 共享同一状态**，改一处两边同步）。
- 胶囊过滤 = 前端过滤 `sessions` 的 `hostId`（**新增字段，见数据**）。

### Tab ② 机器

```
┌ 顶栏：机器            [+]
├ 卡片：MacBook
│    ● 在线 · 局域网 12ms · Tailscale 48ms
│    当前使用 ✓
├ 卡片：阿里云
│    ● 在线 · 公网 120ms
└ 左滑：删除 / 重命名 / 改默认地址
```

- 点卡片 = 切换（**1 步**）；二次确认仅当旧机器有进行中的发送。
- `+` = 现有扫码配对（复用 `ConnectView` 的扫描与 PIN 流程）。
- 卡片展开可看地址列表（原「设置 → 主机」里的地址管理搬这里）。

### Tab ③ 设置

```
通用    外观（跟随系统/浅色/深色）· 字号 · 显示工具过程
通知    完成提醒 · 失败提醒
隐私    隐私政策 · 数据说明 · 导出诊断
关于    版本 · 开源许可
```

**（连接相关项全部移出）**

## 数据与状态流转

| 状态 | 归属 | 说明 |
| --- | --- | --- |
| `selectedTab` | `AppTab`（新枚举） | `RootView` 持有，深层可写（深链跳转） |
| `currentHostId` | `ConnectionModel`（已有） | 会话过滤与机器卡片共用 |
| 胶囊选择 | `SessionFilter`（新，App 层） | `all` / `host(id)`；**默认 all** |
| `PocketSession.hostId` | **新增字段** | 会话归属机器；刷新时补齐，旧数据回填当前机器 |

**深链规则**：通知打开会话 → `selectedTab = .sessions`，再 push 对应会话。

## 具体改动（文件级）

### 新增

```
DSHPocket/Views/Tabs/RootTabView.swift        三 tab 容器（TabView）
DSHPocket/Views/Tabs/SessionListView.swift    会话 tab（现 ConnectView 的“已连接”分支拆出）
DSHPocket/Views/Tabs/HostsTabView.swift       机器 tab（卡片 + 切换 + 地址管理）
DSHPocket/Views/Tabs/SettingsTabView.swift    设置 tab（从 AppSettingsSheet 拆偏好部分）
DSHPocket/Views/Tabs/HostChipsRow.swift       顶部机器胶囊
DSHPocket/Model/AppTab.swift                  enum AppTab { sessions, hosts, settings }
DSHPocket/Model/SessionFilter.swift           all / host(id)  + 过滤纯逻辑
```

### 修改

```
DSHPocket/Views/RootView.swift            → 改为持有 AppTab + 渲染 RootTabView
DSHPocket/Views/ConnectView.swift         → 仅作「配对流程」与「无机器空状态」
DSHPocket/Views/AppSettingsSheet.swift    → 只留偏好（连接部分迁出；或直接废弃改 SettingsTabView）
DSHPocket/Model/PocketSession.swift       → 新增 hostId
DSHPocket/Session/ConnectionModel+HostSwitch.swift → 暴露 switchHost(id) 给机器 tab（已在）
DSHPocket/Support/Localization.swift      → 新增「机器 / 全部 / 当前使用」等文案（en 映射）
DSHPocketUITests/DemoFlowUITests.swift    → 入口断言从「齿轮」改为「设置 tab」
```

## 测试计划（TDD：先写失败测试）

### 单元测试（DSHKit 或 App 层纯逻辑）

| # | 用例 | 断言 |
| --- | --- | --- |
| U1 | `SessionFilter.all` 返回全部 | 3 台机器 6 会话 → 6 |
| U2 | `SessionFilter.host(id)` 只留该机器 | 过滤后均 `hostId == id` |
| U3 | 机器被删除后过滤回退 | 当前过滤的 host 不存在 → 自动 `all` |
| U4 | 会话 `hostId` 缺省回填 | 旧数据无 hostId → 归当前机器 |

### App 层测试（模拟器 XCTest）

| # | 用例 | 断言 |
| --- | --- | --- |
| A1 | 切 tab 保留栈 | 会话→机器→会话，仍停在原会话详情 |
| A2 | 机器卡片点击切换 | `currentHostId` 变化且列表刷新 |
| A3 | 顶栏 ▾ 与机器 tab 同步 | 一处切换，另一处显示同步 |

### 端到端（`DSHPocketUITests`，`preflight --release` 必须跑）

| # | 场景 | 断言 |
| --- | --- | --- |
| E1 | 演示模式：三 tab 可见 | 「会话 / 机器 / 设置」都存在 |
| E2 | 点机器 tab → 切第二台 | 列表胶囊出现该机器，且会话数变化 |
| E3 | 无机器空状态 | 会话 tab 显示「去添加机器」，点击进入配对 |
| E4 | 深链（`DSH_OPEN`） | 启动后停在会话 tab 且打开目标会话 |

**通过标准**：U1–U4、A1–A3、E1–E4 全绿 + `preflight --release` 通过。

## 预估工时

| 项 | 分钟 |
| --- | --- |
| AppTab / SessionFilter / hostId 数据层 | 60 |
| RootTabView + 三 tab 骨架迁移 | 120 |
| 会话 tab（胶囊 + 过滤 + 空状态） | 90 |
| 机器 tab（卡片 + 切换 + 地址管理迁移） | 120 |
| 设置 tab 拆分 + 本地化 | 60 |
| UI 测试改动与修复 | 60 |
| 合计 | **510（约 1 天）** |

## 时机：与 BottomDocks 合并

Tab 栏本身就是底部 dock 的一个实例。**先做 Tab 再做 BottomDocks = 同一处改两遍。**

```
顺序：1) Tab 骨架（本 spec）  2) BottomDocks 接管 dock 位置  3) 提示条读注册表
```

## 风险与回滚

| 风险 | 验证 | 回滚 |
| --- | --- | --- |
| 切机器丢未发送内容 | E2 + 手动：草稿存在时切换 → 弹确认 | 切换前自动存草稿 |
| 会话 `hostId` 回填错 | U4 + 真机看两台机器列表 | 回填前按地址前缀推断 |
| UI 测试大面积红 | E1–E4 先跑通再合并 | 保留旧 RootView 开关（一周后删） |
| Tab 遮挡底部内容 | E3 + 真机长列表滚到底 | 内容区加 `safeAreaInset` |

## 被否决的方案

1. **方案 A（只显示当前机器）**：最简单，但用户看不到“另一台上有什么”，切换后像换了 App。**否决。**
2. **方案 B（统一时间线 + 徽标）**：列表变长、误点风险高。**否决。**
3. **第四个 Tab「插件」**：目前无独立入口需求，先留空位。**暂不做。**
4. **iPad 侧边栏分栏**：工作量翻倍，且我们 iPad 用户占比小。**放到 1.2。**
5. **保留“连接首页”作为 Tab**：它只是配对流程，长期无内容。**否决。**

## 未决问题

1. 「机器」卡片是否要显示**实时延迟**（需要探测）还是只用“在线/离线”？（倾向先只用在线状态）
2. 会话胶囊是否记最近选择（下次打开还记得）？（倾向不记，默认“全部”）
3. 设置 tab 是否需要「导出诊断」入口？（现有诊断入口在会话页，倾向保留原处）
