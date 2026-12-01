# DSH Pocket iOS · 协作入口

> 这是**入口**，不是手册。完整细则在 `references/agents/`，**按下面这张表按需读**。
> 借鉴 archify 的做法：小入口 + 按需加载 + 产物绑定 + 门禁回执 + 覆盖范围明说。

## 这个仓库是什么

DSH Pocket：把 **DeepSeek Harness** 装进 iPhone/iPad 的客户端 + 配套 DSH 插件。
核心是 **iOS 体验**，重心是**让插件在手机上完美体现**（插件是 DSH 的核心）。

**判断一个需求该不该做，只问一句：它让插件在手机上更好用了吗？**

## 什么时候读哪篇

| 你在做什么 | 读这篇 | 什么时候读 |
| --- | --- | --- |
| 0. 产品定位（先看这个，它决定取舍） | `references/agents/product-positioning.md` | 接手需求、判断该不该做时 |
| 1. 写代码的规矩（主流程） | `references/agents/coding-workflow.md` | 写任何代码前 |
| 1.4 启停 DSH：用脚本，不要手工 kill，也不要保活 | `references/agents/dsh-lifecycle.md` | 重启/关闭 DSH、排查进程与端口时 |
| 1.45 插件自有端点：三件必查（2026-11-30 一天踩全） | `references/agents/plugin-endpoints.md` | 新增或修改插件端点时 |
| 1.46 发布：Xcode 没登录账号也能发（用 ASC API 建描述文件） | `references/agents/release-asc.md` | 发版、导出 IPA、签名报错时 |
| 1.47 地址类状态：缓存必须与环境核对（P0 教训） | `references/agents/stale-cache.md` | 连接/地址/端口类问题时 |
| 1.5 提交前必跑的检查 | `references/agents/preflight.md` | 提交前、发版前 |
| 1.6 发 TestFlight：**"加进组"不够，要看 internalBuildState** | `references/agents/testflight.md` | 发 TestFlight、构建没出现在手机时 |
| 2. 本仓库的约定 | `references/agents/repo-conventions.md` | 新文件、spec、测试、检查点 |
| 3. 架构事实与历程 | `references/agents/architecture-facts.md` | 改分层/抽象、看阈值与违规时 |
| 3.5 提交时必须包含工程文件 | `references/agents/ios-build.md` | 新增 Swift 文件、改 Xcode 工程时 |
| 3.6 改了 DSHKit 必须全新构建 | `references/agents/ios-build.md` | 改 DSHKit 后构建/装机 |
| 3.7 查 DSH 行为：先读源码，不要猜 | `references/agents/dsh-source.md` | 查 DSH 行为/API 时 |
| 3.8 消息来源：这条是手机发的还是电脑发的 | `references/agents/message-origin.md` | 排查「我这边正常你那边不对」时 |
| 4. 硬性禁止 | `references/agents/hard-rules.md` | 任何时候（违反即返工） |

**读的顺序**：接手需求先读产品定位；动手前读写代码规矩 + 硬性禁止；
提交前读 preflight；发版读 release-asc + testflight；改插件端点读 plugin-endpoints。

## 五条铁律（不读细则也必须遵守）

1. **不猜**：DSH 行为查源码，不读 minified 产物下结论；地址/端口/域名先用真实环境核对。
2. **先写失败测试**：非豁免改动先 spec（含预估工时）→ 失败测试 → 实现 → 全量测试 → 回看 spec。
3. **提交前 `./scripts/preflight.sh` 必须全绿**；发版前 `--release`（UI 红 = 阻断）。
4. **不把凭证/地址写进代码或日志**；`docs/` 一律不入库。
5. **小改动不夹带无关重构**；新增 Swift 文件必须提交 `DSHPocket.xcodeproj`。

## 本仓库的目录速查

```
DSHKit/                纯逻辑 + 单测（Swift Package）
DSHPocket/             App（Views / Session / Model / Support）
plugin/                DSH 插件（REST/RPC + 面板 UI）
scripts/               preflight / 架构检查 / DSH 生命周期 / 检查点
spec/                  设计文档（gitignored，用 git add -f）
references/agents/     本文件的细则分册（新增）
docs/                  调研与素材（gitignored，只在本地）
```

## 覆盖范围（这份入口不保证什么）

- 入口只保证**路由正确**；细则的正确性以各分册为准。
- 分册里的数字（阈值、端口、路径）**会过期**，以脚本与代码为准。
- 本结构 2026-12-02 从单文件 AGENTS.md 拆分而来；**旧的「全文读」习惯要改成「按表读」**。
