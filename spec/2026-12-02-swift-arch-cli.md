# swift-arch：独立的 Swift 架构排查 CLI（复用 archify 渲染）

> **Status**：In Review
> **起始日期**：2026-12-02
> **预估工时**：PoC 已完成；产品化 **240–360 分钟**
> **PoC 位置**：`~/projects/30-platforms/cli/swift-arch`（`SKILL.md` + `bin/swift-arch.mjs` + `references/`）
> **产物示例**：`dsh-pocket-ios/.archify/swift-arch-poc/swift-arch.html`

## 背景 / 问题

1. **我们的架构检查只有阈值**：`scripts/check-architecture.sh` 能判「文件超 600 行」「extension 拆分味道」，
   但**没有依赖图、没有分层违规、没有模块环**。
2. **架构整理没有可交互产物**：只有文本清单，无法给别人看。
3. **archify 的 Swift 覆盖为零**：它的代码分析适配器只有 ts/py/java/go/rust；
   **实测 fish-pocket（SwiftUI 34.9MB 源码）完全不在报告里**。
4. **archify 的渲染能力是现成的**：Apache-2.0，`finalize` 自带 validate/deliver/check/browser-check 四道门禁。

**所以缺口很明确：一个懂 Swift 结构、但把渲染交给 archify 的 CLI。**

## 目标与非目标

**目标**

1. `swift-arch all <repo>` 一条命令产出：`facts.json` + `architecture.json` + `swift-arch.html`（交互图）。
2. 能回答五个问题：模块规模、层间依赖、**分层违规**、**模块环**、大文件 Top。
3. **产物必须过 archify 的 finalize 四道门禁**（PoC 已验证 pass）。
4. 扫描要**排除注释/字符串里提到的类型名**（否则误报，PoC 已修）。
5. 同名类型（如 DSHKit/DSHClient 与 DSHPocket/DSHClient+AppRPC）**按多所有者处理**，不后写覆盖先写。

**非目标（这次不做）**

- 不解析 Swift AST（不上 SwiftSyntax）；先做词法级，够用再加。
- 不做运行时/性能/崩溃分析（静态结构 ≠ 运行时）。
- 不替代 `check-architecture.sh`（阈值门禁继续用它）。
- 不做跨语言（ObjC/C）支持。

## 参考实现（Prior art）

- **archify v3.3（Apache-2.0）**：小入口 SKILL.md + references 按需加载 + 产物与请求绑定 +
  `finalize` 四道门禁 + 修复轮数上限。**采用**：入口/文档结构、architecture schema、渲染与门禁。
  **不采用**：它的 TS 代码分析适配器（与 Swift 无关）。
- **SwiftSyntax**：官方 AST 库。**暂不采用**（依赖重、构建慢），列为后续升级路径。
- **`scripts/architecture-facts.sh`（我们已有）**：阈值与文件统计。**采用**：作为兜底门禁并行存在。

## 方案

### 已完成的 PoC（`bin/swift-arch.mjs`，211 行）

```
walk(.swift，排除 .build/DerivedData/Pods/node_modules/docs/assets)
  → 每文件：行数 / import / 声明类型（class/struct/enum/protocol/actor/extension）
  → 类型索引（名字 → 所有者列表，支持同名）
  → 引用扫描（先去注释与字符串）
  → 模块边（from → to，refs 计数，示例路径）
  → 分层违规（FORBIDDEN 规则表）
  → 模块环（DFS）
  → 大文件 Top（>400 行）
  → facts.json
  → architecture.json（components=模块，connections=依赖，cards=违规/环/大文件）
  → archify finalize → HTML
```

**实测（dsh-pocket-ios）**：297 文件、7 模块、1 处违规（DSHKit→Session 3 处）、4 个模块环、
3 个大文件；finalize 四道门禁全 pass。

### 产品化待办（P1）

| # | 项 | 说明 |
| --- | --- | --- |
| 1 | **层规则可配置** | 现在 `FORBIDDEN` 写死在代码里；改成仓库根 `swift-arch.json`（layers + allowed） |
| 2 | **类型级依赖（可选）** | 现在只到「模块 → 模块」；加 `--granularity type` 输出类型图（class/erd 图） |
| 3 | **源码证据** | component/connection 带 `sources: [{path, line}]`，让图可点回代码 |
| 4 | **与 preflight 集成** | `preflight.sh --release` 里追加 `swift-arch scan`，违规数**比上次多**才失败（棘轮） |
| 5 | **CI 友好输出** | `--format json|text`，`--fail-on violations` 供 CI 用 |
| 6 | **多仓支持** | 允许 `--layer-rules <file>`，让 fish-pocket 之类仓库也能用 |

## 测试计划（TDD）

| # | 测试 | target | 断言 |
| --- | --- | --- | --- |
| S1 | 同名类型不串味 | `test/scanner.test.mjs` | DSHClient 两处声明 → 同模块引用不计跨模块 |
| S2 | 注释/字符串不算依赖 | 同上 | 注释里写 `ConversationView` → 不产生边 |
| S3 | 测试模块不参与违规 | 同上 | UITests → 任意层不算违规 |
| S4 | 环检测 | 同上 | A→B→A 报 1 个环 |
| S5 | 大文件阈值 | 同上 | 401 行入榜、399 行不入 |
| S6 | architecture.json 过 schema | `archify finalize`（PoC 已 pass） | validate/deliver/check/browser-check 全 pass |
| S7 | 层规则可配置 | 同上 + 临时 `swift-arch.json` | 自定义规则生效 |

**通过标准**：S1–S7 全绿 + 我们在 `dsh-pocket-ios` 上的产物能稳定复现（同一 commit 同一计数）。

## 预估工时

- PoC：**已完成**（约 60 分钟）
- 产品化 P1（规则可配置 + 类型级 + 证据 + preflight 集成 + CI 输出）：**240–360 分钟**

## 风险与回滚

| 风险 | 验证 | 回滚 |
| --- | --- | --- |
| 词法级误报（同名/宏/条件编译） | 与 check-architecture 结果对照 | 关掉违规规则，只留依赖图 |
| 大仓扫描慢 | 297 文件实测 <2s | 加 `--since <commit>` 只扫改动 |
| 层规则写死不适配别的仓 | `swift-arch.json` 覆盖 | 保留内置默认 |
| 依赖 archify 版本 | finalize 失败即报错 | 产物退回 facts.json（文本） |

## 被否决的方案

1. **上一套 SwiftSyntax AST**：PoC 阶段依赖重、构建慢，**先词法验证价值**；列为 P2。
2. **直接改 archify 加 Swift 适配器**：fork 别人 Apache-2.0 项目维护成本高，且它的适配器是 TS 生态。
   **我们自己出 JSON，复用它的渲染** —— 更小的耦合面。
3. **只做文本报告**：没有可交互产物，没法给别人看。**否决。**
4. **把阈值检查也搬进来**：`check-architecture.sh` 已经稳定，重复实现会分叉。**并行存在，不合并。**

## 未决问题

1. 是否要把「违规数棘轮」做成 preflight 的阻断项？（倾向：先告警两周，再阻断）
2. 类型级图用 `class` 还是 `architecture` 图表达更清楚？（倾向 class）
3. 要不要顺手支持 ObjC（`.h/.m`）？（倾向不做）
