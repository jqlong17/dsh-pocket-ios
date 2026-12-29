# DSH Pocket iOS

<p align="center">
  <img src="assets/banner-v1.5.png" alt="DSH Pocket 1.5 — Control your local AI. Approve from your wrist." width="100%">
</p>

把 **DeepSeek Harness（DSH）** 及主流本机 AI 编程 Agent（**Antigravity、Claude Code、OpenAI Codex、Gemini CLI**）装进口袋——原生 SwiftUI 的 iOS 客户端 + 开源跨平台桥接插件 `dsh-pocket-ios`。

电脑或云服务器上继续跑 AI，**只需一个 DSH Pocket**，免美区账号、免 Tailscale、不抢 iOS VPN 槽位，手机 5G 随时看会话、审 Diff、发指令、接结果。

> **v1.5 亮点（搭配 `dsh-pocket-ios` 插件 `0.10.9`）**
> - **Apple Watch 苹果原生系统通知卡片流**（`watchOS 10+`）：纯黑 OLED `#1C1C1E` 圆角卡片 + 数码表冠翻看（取消上下页按钮），待审批卡片置顶、多条已完成会话卡片流附带真实标题与摘要，支持单条操作及「**同意全部 / 拒绝全部 / 全部继续 / 全部忽略**」，并自带演示模式；
> - **高危操作警示与二次确认**：对 `rm -rf`、`git push --force`、`sudo`、`DROP TABLE` 等高危命令自动标注橙色「高危」徽章并展开完整命令内容；待批队列包含高危项时，点击「同意全部」强制弹出二次确认；
> - **锁屏零知识推送 + 私有通道摘要流转**：iPhone 锁屏与 Apple Watch 抬腕通知仍经 `pob-relay` 零知识 APNs 通道唤醒（`POST /push/v1/approval`、`POST /push/v1/completion`），中继**不触碰命令或对话正文 `reason`、不留存设备令牌**；已完成会话的真实标题与摘要仅在 **Mac ↔ iPhone ↔ Watch** 私有通道内流转；
> - **插件端无状态审批桥（`0.10.9`）**：新增 `/dsh-pocket-ios/approvals/*`、`/dsh-pocket-ios/sessions/quick-reply`、`/dsh-pocket-ios/sessions/quick-reply-batch` 与 `/dsh-pocket-ios/sessions/dismiss-completed` 接口，绕开后台 WebSocket 冷重连，本地直接经 `$events/result` 放行/拒绝或入队续跑（三重幂等防连点）。
>
> **v1.4.0 正式版亮点**
> - **子智能体（Subagents）闭环**（面向 DSH 主机，需搭配 `dsh-pocket-ios` 插件 `0.10.4`）：底部独立「子智能体」Tab、开箱内置 **16 个官方专家**（`@dev` / `@qa` / `@arch` / `@ui-reviewer` / `@security-auditor` / `@deai` / `@link-parser` / `@github-researcher` / `@feishu-ops` / `@cloudflare-ops` 等）、对话输入框 `@` 一键唤出、时间线实时活动卡片、运行中随时「**插话引导 / 一键停止**」与云端热同步；
> - **体验与稳定性升级**：本地 `.md` 文件链接原生预览（含 Pocket 中继下内联图片）、消息长按局部「**部分引用**」、Pocket E2EE 中继全链路补全与 `dsh-auth` 静默续签。
>
> **v1.3.0 亮点**
> - **内置 Pocket 端到端加密中继（`AES-256-GCM`）**：免美区账号下 Tailscale、不抢 iOS 唯一 VPN 槽位，中继服务器零明文可见，装完即用；
> - **三级无感容灾自动切路**：按「局域网 > Tailscale/直连 > Pocket 加密中继」多通道自动选路，离开 Wi-Fi 切 5G 不断流；
> - **不绑定 DSH · 通用 ACP 多 AI × 多设备通控**：一台手机同时连接家里 Mac、云服务器 Linux（DSH CLI / Codex）与公司 Windows（Antigravity CLI / Gemini CLI）；
> - **8× 原生 Gzip 压缩 + 60ms 流式合帧**：百条会话 `0.9s` 秒开，AI 回复图片全面内联预览与缩放保存。

## 快速开始

**已上架 App Store，直接装：**

<p>
  <a href="https://apps.apple.com/app/id6832288744">
    <img src="https://developer.apple.com/assets/elements/badges/download-on-the-app-store.svg" height="44" alt="Download on the App Store">
  </a>
</p>

> **iPhone / iPad（iOS 17+）与 Apple Watch 极速审批伴侣（watchOS 10+）。** 界面支持简体中文与 English（跟随系统）。

**电脑端（插件）：**

```bash
dsh plugin add dsh-pocket-ios
```

装完**重启 DSH**并刷新页面，然后到 **设置 → 手机访问 → 手机访问（iOS）** 点开二维码，手机上扫码即可。

**两步就通了。** 插件内置 **Pocket 端到端加密中继**（同时支持局域网 / Cloudflare / Tailscale / EasyTier 随时切换），
手机端**无需另外安装 Tailscale 或其他组网软件**，也不抢 iOS 唯一 VPN 槽位。详细说明见下方[连接方式](#连接方式)。

<table align="center">
  <tr>
    <td align="center"><img src="assets/screenshots/list.png" width="210" alt="工作区分组"><br><sub>工作区分组</sub></td>
    <td align="center"><img src="assets/screenshots/timeline.png" width="210" alt="时间线模式"><br><sub>时间线模式</sub></td>
    <td align="center"><img src="assets/screenshots/chat.png" width="210" alt="对话与过程"><br><sub>对话与过程</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="assets/screenshots/quote.png" width="210" alt="引用消息"><br><sub>引用消息</sub></td>
    <td align="center"><img src="assets/screenshots/settings.png" width="210" alt="设置与语言"><br><sub>设置与语言</sub></td>
    <td align="center"><img src="assets/screenshots/connect.png" width="210" alt="扫码连接"><br><sub>扫码连接</sub></td>
  </tr>
</table>

<table align="center">
  <tr>
    <td align="center"><img src="assets/screenshots/ipad-list.png" width="300" alt="iPad 会话列表"><br><sub>iPad 会话列表</sub></td>
    <td align="center"><img src="assets/screenshots/ipad-chat.png" width="300" alt="iPad 对话"><br><sub>iPad 对话</sub></td>
  </tr>
</table>

<table align="center">
  <tr>
    <td align="center"><img src="assets/screenshots/watch-approve.png" width="160" alt="Apple Watch 原生通知卡片流（待审批置顶）"><br><sub>Watch 审批卡片流</sub></td>
    <td align="center"><img src="assets/screenshots/watch-high-risk.png" width="160" alt="Apple Watch 高危命令警示卡片"><br><sub>高危命令警示</sub></td>
    <td align="center"><img src="assets/screenshots/watch-continue.png" width="160" alt="Apple Watch 已完成会话卡片流与全部继续"><br><sub>已完成卡片流</sub></td>
  </tr>
</table>

## 产品特色

**一句话**：把电脑上的 AI 编程助手，变成手机上一个「点开就能用」的 App——不用配网络，不用记密码，离开工位也能继续。

### 一、连得上：配置门槛降到「扫一下」

远程访问自己电脑这件事，向来要先折腾网络（端口转发、内网穿透、VPN）。这里把它变成一次扫码：

- **扫码免密**：电脑设置页生成一次性配对二维码（可重复打开、剩余 30 秒自动轮换），手机扫码直接登录；
- **五种连接方式**：**Pocket 加密中继（E2EE · 推荐）** / 局域网 / Cloudflare / Tailscale / EasyTier，随时切换，全部由**一个插件**提供，**手机端只需 DSH Pocket，无需 Tailscale、不抢 VPN 槽位**；
- **服务器也能用**：DSH 装在无图形界面的云服务器上时，用 CLI 在终端出码；
- **连一次长期免密**：设备凭证存进 Keychain（1 年），重装 App、DSH 重启都不用重新扫码。

### 二、连得顺：网络对用户透明

- **自动选路**（默认开启）：同时记住这台电脑的多个地址，**同一个 Wi-Fi 下自动走局域网**（省掉 TLS 握手与隧道封装的固定开销），离开后自动切回最快的隧道；出问题时不会打断正在等回复的会话；
- **连接状态可见**：设置页显示当前方式、状态、地址，以及按地址统计的稳定性评级和最近 20 次时延曲线；
- **两种情况分开说话**：超时或断网提示「重试即可」，配对码过期或密码错误才要求重新扫码。

### 三、看得清：为手机阅读重做过的对话界面

- **实时增量**：`session/follow` 走 WebSocket，不轮询；
- **富文本完整**：Markdown、表格、代码块、图片、引用，原生跨行文字选择；
- **滚动优先于过程**：只把最近几条消息渲染成完整富文本，更早的用纯文本摘要——这是解决长对话滚动掉帧的关键取舍（用户只关心最近几条）；
- **工具过程按需加载**：折叠成「过程 · N 步」，点开才拉正文，收起即丢，不常驻内存；
- **发送可靠**：乐观回显、ACK 后保留至落库、失败重试、生成中可 steer。

### 四、管得住：多任务场景

- 按工作区分组（可展开/收起）或按时间线，两种视图随时切；
- 置顶、归档（可撤销）、长按重命名、搜索；
- 下拉与回前台自动刷新。

### 五、收得到：长任务不盯屏幕

- **完成提醒**：AI 跑完一轮、而你不在看这个会话时提醒你；
- **锁屏也能收到**：用 `BGAppRefreshTask` 定期唤醒 App 检查（**不用远程推送，也不需要任何服务器**）；
- **提醒带内容**：直接显示 AI 回复的开头几句，不是干巴巴的「已完成」；
- **不堆叠**：同一会话的新提醒替换旧的。

> 取舍说明：任务完成提醒默认走本地 `BGAppRefreshTask`，不依赖中心服务器，因此 iOS 会按系统调度策略延迟几分钟。v1.5 另提供可选的零知识 APNs 推送路径（经 `pob-relay` `POST /push/v1/approval` 与 `POST /push/v1/completion`）：中继仅校验证书并转发最小元数据（如 `toolName`、风险标记与事件标识），**不接触命令或对话正文 `reason`、不落盘保存设备令牌**；审批通知可直接同意/拒绝，完成通知抬腕一键「继续」即自动发送 `"继续"` 并三重幂等防连点。

### 六、其他

- **原生体验**：SwiftUI 导航、系统键盘与安全区、原生列表手势、iPad 分栏适配；
- **中英文**：跟随系统 / 中文 / English，设置页、会话、连接页全量覆盖；
- **演示模式**：没有电脑也能体验内置示例，不联网。

> 设置页位置：账号与余额 → 通用设置 → 手机访问 → **手机访问（iOS）** → 模型。

## 连接方式

五种方式都在 **DSH → 设置 → 手机访问（iOS）** 里切换，二维码会跟着当前方式变。

| 方式 | 适合 | 手机端要装 |
| --- | --- | --- |
| **Pocket 中继（E2EE · 推荐）** | 出门 5G / 跨网直连，开着公司或个人代理不冲突 | **什么都不用**（AES-256-GCM 端到端加密，中继零明文） |
| **局域网** | 手机和电脑同一 Wi-Fi（自动优先） | **什么都不用** |
| **Cloudflare** | 自有域名 / 临时隧道 | **什么都不用**（首次电脑自动下载约 20MB） |
| **Tailscale** | 已有 Tailscale 组网环境 | Tailscale |
| **EasyTier** | 自主组网、不依赖境外服务 | Shadowrocket 等代理 App |

> 不再需要第三方 `dsh-pocket` 插件。

### 局域网（同一 Wi-Fi，最快）

电脑选「局域网」，手机连同一个 Wi-Fi 扫二维码即可。

### Cloudflare（手机零安装，支持临时地址与固定域名）

- **临时地址（零配置）**：电脑选「Cloudflare」，首次自动下载 `cloudflared` 并开隧道，扫码即连（重启地址会变）。
- **固定域名（推荐长期使用）**：在面板切换到「固定域名」，填入 Cloudflare 域名与 Zero Trust Tunnel Token（将域名指向 `http://127.0.0.1:3091`），重启地址不变、无 429 限流。

## 连接 Claude Code / Codex / Antigravity（通用 ACP 桥接）

除原生支持 DSH 外，也支持通过标准 **ACP（Agent Client Protocol）** 直连电脑上运行的本地 AI 编程 Agent（包括 **Claude Code、Codex、Gemini CLI、Google Antigravity** 等，默认端口 `3098`，与 DSH 完全独立）：

```bash
# Pocket 端到端加密中继（推荐：免 VPN / 不抢槽位，出门 5G 直连，扫码后可关终端）
npx dsh-pocket-ios@latest acp --relay --daemon

# 局域网（同 Wi-Fi，后台常驻 + macOS 开机自启）
npx dsh-pocket-ios@latest acp --daemon

# Tailscale HTTPS（已有 Tailscale 组网时可用）
npx dsh-pocket-ios@latest acp --tailscale --daemon

# Cloudflare 临时隧道 / 固定域名隧道
npx dsh-pocket-ios@latest acp --cloudflare --daemon
npx dsh-pocket-ios@latest acp --cloudflare-token <TOKEN> --url https://<域名> --daemon

# EasyTier
npx dsh-pocket-ios@latest acp --url http://<EasyTier虚拟IP>:3098 --daemon

# 后台管理：重新出码 / 看状态 / 停止并取消自启
npx dsh-pocket-ios@latest acp qr | status | stop
```

## 免费与 DSH Pocket Pro

- **核心免费（永久有效、无广告）**：1 台 DSH 电脑的全部远程聊天、**Pocket 端到端加密中继**与多通道连接、扫码免密、审批/提问卡片与后台提醒。
- **DSH Pocket Pro（一次买断，国区 ¥28 / 美区 US$9.99，无订阅）**：解锁无限多主机管理秒切（第 2 台及以上电脑/云服务器）以及标准 ACP 多 Agent 桥接（Claude Code / Codex / Gemini CLI / Antigravity 等）。

> 完整中文/英文使用说明：<https://dsh-pocket.pobbot.com/docs>

> 地址会在 DSH 重启后变化；流量经公网中继，敏感场景建议用局域网或 Tailscale。

### Tailscale（地址固定，长期稳定）

1. 电脑和手机都装 Tailscale、登录同一账号；
2. 电脑执行一次 `tailscale serve --bg 3091`（Tailscale 后台需开启 HTTPS Certificates）；
3. 电脑选「Tailscale」，手机扫码即连。

### EasyTier（自建组网）

电脑装 EasyTier 并**装成 launchd 系统服务**（开机自启、崩溃重启），手机用 Shadowrocket 加载面板给出的订阅配置。详见插件目录的 README。

### 云服务器（没有图形界面）

服务器上没有设置页，用 CLI 在终端出码：

```bash
npx dsh-pocket-ios pair                  # 终端直接打印二维码
npx dsh-pocket-ios pair --png ~/q.png    # 存成图片，发到手机再扫
```

**服务器上推荐 Tailscale**（不开公网端口）；有域名的话也可以用 Caddy/Nginx 反代 `127.0.0.1:3091`。

### CLI

```bash
npx dsh-pocket-ios pair              # 出配对二维码（默认命令）
npx dsh-pocket-ios status            # 当前连接方式、地址、是否就绪
npx dsh-pocket-ios mode tailscale    # 切换连接方式
npx dsh-pocket-ios doctor            # 连不上时先跑这个
```

## 工作方式

依赖电脑端 DSH 与插件。主要接口：

| 环节 | 实现 |
| --- | --- |
| 配对登录 | `POST /dsh-pocket-ios/pair`（一次性 token）→ 302 + `dsh-auth` cookie |
| 会话列表 | `session/list`、baseline 的 `archivedSessionIds` / `pinnedSessionIds` |
| 历史分页 | `session/page` |
| 实时消息 | `WebSocket /api/remote.mux`，`session/follow` 流 |
| 发送 | `session/prompt`（`queue` / `steer`） |
| 会话管理 | `session/rename`、`workspace/pinSession` / `unpinSession`、`workspace/archiveSession` / `unarchiveSession` |
| 模型 | `session/modelCatalog`、`session/selectModel` |
| 跨端审批桥 | `GET/POST /dsh-pocket-ios/approvals/*`（`pending` / `decide` / `decide-batch` / `push-device`）、`POST /dsh-pocket-ios/sessions/quick-reply`、`POST /dsh-pocket-ios/sessions/quick-reply-batch`、`POST /dsh-pocket-ios/sessions/dismiss-completed`，可选零知识 APNs `POST /push/v1/approval` & `POST /push/v1/completion` |
| 图片 | `session/attachment`、`api/file?path=` |

## 构建与测试

```bash
# App（模拟器）
xcodebuild -quiet -project DSHPocket.xcodeproj -scheme DSHPocket -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/dsh-pocket-ios-sim-derived \
  CODE_SIGNING_ALLOWED=NO ARCHS=arm64 build

# 逻辑单测（排序 / 待发消息保留 / 401）
cd DSHKit && swift test

# UI 回归（Demo 模式，无需电脑）
scripts/run-ui-tests.sh <模拟器 UDID>
```

## Debug 自测入口（仅 Debug）

```bash
SIMCTL_CHILD_DSH_DEMO=1 \
SIMCTL_CHILD_DSH_OPEN=demo-1 \
SIMCTL_CHILD_DSH_SEND='你好' \
xcrun simctl launch --terminate-running-process <UDID> com.ruska.dsh-pocket-ios
```

- `DSH_DEMO=1`：演示模式；`DSH_OPEN`：打开指定会话；`DSH_SEND`：自动发送
- `DSH_SERVER` / `DSH_PIN`：自动登录；`DSH_CONNECT=1`：停留在连接页
- 诊断写入沙盒 `Documents/diagnostics.log`

## 项目结构

```
DSHPocket/DSHPocketApp.swift   # 连接模型、RPC/WS、消息与全部 SwiftUI 视图
DSHPocketWatch/                # Apple Watch 极速审批伴侣 App（watchOS 10+）
DSHKit/                        # 本地 Swift Package：传输、协议、同步、Store、UI 组件
DSHPocketUITests/              # Demo 模式 UI 回归
plugin/                        # DSH 插件（dsh-pocket-ios）：设置页、配对、3091 代理
docs/qa-conversation-regression.md
```

## 技术索引

**改功能或排查问题前，先看 [TECH_INDEX.md](TECH_INDEX.md)。**

它按「能力」列出每件事落在哪个文件、哪个符号（连接 / 发送 / 渲染 / 图片 / 历史分页 /
通知 / 插件面板 / 设置 / 诊断），并标出容易误判的边界——比如「markdown 里的本地图片」
走的是 `/api/file?path=`，未登录返回 401 而不是 404。

**为什么需要它**：2026-11-22 有一次判断失误，只读了 `markdownImageURL` 的前半段就
断言「本地图不能显示」，差点为此加一套多余的路由。**先查索引、再读完整实现**，
比凭经验猜要快也稳。

**自检**（符号改名或文件搬走后会报失效）：

```bash
./scripts/check-tech-index.sh
```

## 发布

```bash
# 改好 Info.plist 的版本号/build，提交所有改动后：
./scripts/release.sh              # 打包 → 上传 → 打 tag
./scripts/release.sh --no-upload  # 只打包验证，不上传也不打 tag
```

**版本记录只靠 git tag**（`v1.0.9` 这种格式），**不归档 ipa / dSYM**——
真正需要对比的是代码，不是编译产物。

**一致性由脚本强制保证**（这是重点，否则 tag 会骗人）：

1. **工作区必须干净** — 有未提交改动时，tag 记下的 commit 就不是上传的那份代码；
2. **该版本的 tag 不能已存在** — 一版一 tag，防止同一版本重复发布；
3. **build 号必须大于上一个 tag 的 build** — App Store 会拒绝重复 build；
4. **tag 只在上传成功之后才打** — 上传失败就没有 tag，不会留下「tag 了但没发」的状态；
5. 另外会校验导出 ipa 里的实际版本号，确认 `Info.plist` 真的生效了。

**对比任意两个版本**：

```bash
git diff v1.0.8 v1.0.9              # 代码差异
git log v1.0.8..v1.0.9 --oneline    # 这版包含哪些提交
```

## 链接

- App Store：<https://apps.apple.com/app/id6832288744>
- DSH 插件：<https://www.npmjs.com/package/dsh-pocket-ios>
- 使用说明：<https://dsh-pocket.pobbot.com/docs>
- dsh-pocket（第三方，可选）：<https://github.com/shaobeichen/dsh-pocket>

## License

GPL-2.0，见 [LICENSE](LICENSE)。
