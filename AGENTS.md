# DSH Pocket iOS · 协作入口

任何 AI 在这个仓库里改代码之前，先读这两处，再动手。

## 0. 产品定位（先看这个，它决定取舍）

```
核心：iOS 体验
重心：让插件在 iOS 上完美体现
理由：插件是 DSH 的核心
```

**所以不追求「通用客户端的完整功能列表」**。判断一个需求该不该做的第一问是：

> 它让插件在手机上更好用了吗？

插件在手机端分三级（详见 [`public/插件移动端分级.md`](public/插件移动端分级.md)）：

| 级别 | 作者要做的 | 手机上的样子 | 学习成本 |
| --- | --- | --- | --- |
| L0 | 不声明 `dsh.mobile` | 列表可见，无「打开」 | 0 |
| L1 | `kind: "web"` + HTML | WebView 打开 | 会 HTML |
| L1.5 | L1 + 调 JS Bridge | 同上，且能用分享/相册/震动 | 0（还是写 JS） |
| L2a | 声明 volatile config（本来就要写） | 原生配置表单 | **0** |
| L2b | `kind: "native"` + 内容 DSL | 原生渲染内容 | 学一套 JSON |

**L2 拆成 a/b 是关键**：L2a 复用 DSH 已有的 `settings` schema（`remote.settings.describe` /
`mutate`），作者零投入、中等工作量；L2b 才需要自建 UI DSL，是重工程。

**但 L2a 别当第一优先**：连 794 stars 的同类项目 Whaleness 都没做配置表单编辑
（它的 `componentField` 是只读展示），说明需求或成本与直觉不符。**先验证再用工。**

**L0 目前不回退展示桌面端 UI，但这不等于做不到**：桌面插件面板虽无独立 URL，
但 DSH Web 的类名是语义化的、布局靠 CSS 变量、右侧栏状态存在稳定的 localStorage key，
理论上可以注入预设 + 收紧 CSS 勾出来。**待实验验证观感后再定**（细节见分级文档 L0 一节）。

## 1. 写代码的规矩（主流程）

真源：`/Users/ruska/projects/skill/代码编写规范/`

| 文件 | 作用 |
| --- | --- |
| `README.md` | 目录索引与阅读路径 |
| `代码编写执行规范.md` | **主流程**：七条原则、八步流程、提交清单 |
| `版本检查点规范.md` | 大改动前后的 git 检查点、JSONL 记录、脚本 |
| `ios架构设计规范.md` | 分层 / 垂直切片 / 依赖方向 / 阈值 / 反模式 |
| `ios交互设计规范.md` | 界面哲学 / 场景细则 / 可执行数值 |
| `开源项目参考规范.md` | 动手前怎么参考高 star 项目，抄思路不抄代码 |

**最短版**：非豁免改动先写 `spec/NN-*.md`（含预估工时）→ 先写失败测试 → 实现 → 全量测试 → 回看 spec。

**接手旧 spec 先校验格式**：按七段对照，缺段先补（历史 spec 多缺「参考实现」与「预估工时」），测试计划要标 target。

## 1.4 重启 DSH：用脚本，不要手工 kill

重启是高频操作（改插件、换连接方式、端口冲突）。手工做容易踩三个坑：只 kill 不启动、
起了没等端口、忘了 serve 还指向旧端口。

```bash
./scripts/restart-dsh.sh            # 立即重启（会等到进程与插件端口真的起来）
./scripts/restart-dsh.sh 20         # 延迟 20 秒
./scripts/restart-dsh.sh --check    # 只检查环境，不重启
```

- **单一真源**：`scripts/restart-dsh.sh`
- **桌面入口**：`~/Desktop/DSH工具箱/重启DSH.command`（薄包装，调用上面这个）
- 日志：`~/.dsh/logs/restart-dsh.log`

## 1.45 插件自有端点：三件必查（2026-11-30 一天踩全）

新增/修改 `/dsh-pocket-ios/<endpoint>` 时，**三个坑必须同时确认**，缺一个就是静默失败：

1. **必须加进免 cookie 白名单**（`isLogin` 那串 `|| rawPath === ...`）。
   漏了它 → 请求在 DSH 层就被 401，插件的设备令牌校验根本没机会执行。
   实测：`identity` 漏加，App 的实例核对与地址自愈全部失效，**没有任何日志**。
2. **参数优先走 query**，body 只作兜底。
   宿主（DSH web）会先消费请求体，插件再 `readBody` 得到空串 →
   `JSON.parse('')` 抛 `Unexpected end of JSON input`。
   实测：`dir.list` 因此让「选择文件夹」第一屏永远「读取目录失败」。
3. **日志要落盘**：`recordDiagnostic` 只进内存缓冲区，排查时等于没有；
   永久线索一律用 `DiagFileLog.log`。

自测方式（别等真机）：
```bash
TOK=$(python3 -c "import json,pathlib;print(next(iter(json.loads((pathlib.Path.home()/'.dsh/dsh-pocket-ios/devices.json').read_text()).keys())))")
curl -sS -X POST "http://127.0.0.1:<插件端口>/dsh-pocket-ios/<endpoint>?path=~" \
  -H 'content-type: application/json' -H "x-dsh-pocket-device: $TOK" -d '{}'
```

## 1.46 发布：Xcode 没登录账号也能发（用 ASC API 建描述文件）

`xcodebuild -exportArchive` 报 `No Accounts / No profiles` 时**不要等账号登录**：

1. 兼容性账号在 ASC 里仍可用，直接用 API：
   - `GET /v1/bundleIds` 找 bundle（本项目 `WMY7L2T3WD`）
   - `GET /v1/certificates` 找分发证书，**按 serial 与钥匙串匹配**
     （`security find-certificate -c "Apple Distribution: …" -p | openssl x509 -noout -serial`）
   - `POST /v1/profiles`（`profileType: IOS_APP_STORE`）+ 下载 `profileContent`
   - base64 写入 `~/Library/MobileDevice/Provisioning Profiles/<id>.mobileprovision`
2. `ExportOptions.plist` 改 `signingStyle=manual` + `provisioningProfiles` 映射，
   再 `xcodebuild -exportArchive`。

## 1.47 地址类状态：缓存必须与环境核对（P0 教训）

见 `spec/2026-11-28-p0-stale-cache.md`。一句话：
**地址/端口/域名/凭据，用于网络动作前必须与真实环境对一次**（`tailscale status`、
`serve status`、`identity`），不一致就改缓存并写 old → new 日志。
2026-11-28 的 502/「未连接」就是缓存到死造成的。

## 1.5 提交前必跑的检查

```bash
./scripts/preflight.sh            # shell 语法/变量检查 + 插件单测 + iOS 单测 + 架构检查 + 本地化棘轮
./scripts/preflight.sh --live     # 额外检查本机真实状态（tailscale serve 端口一致性）
./scripts/preflight.sh --release  # 发版门禁：再加 UI 测试（3-5 分钟，红了不发版）
```

**UI 测试从「告警」提为「阻断」（2026-11-25 PM 决策）**：它不在每次提交的默认路径里（太慢），
但**发版前必须跑 `--release`**，UI 红 = 阻断发版。跳过的用例会单独报出来——跳过等于没测。

**背景（2026-11-25 一天内踩的坑）**：

- **「用了没 import」**：`resolvePairBase` 在 `plugin/lib/index.js` 里被调用却忘了 import。
  `node --check` 过、单测全绿，真跑起来才 `ReferenceError`，面板显示
  `connection: invalid server-response failure`。→ 现在由 `test/import-wiring.test.js` 拦截。
- **「`$VAR` 紧跟中文标点」**：`$RESULT）` 会被 bash 当成变量名的一部分，报
  `unbound variable`。一天踩三次。→ `scripts/check-shell-vars.py` 拦截。
- **面板白屏**：在 `var ref = React.useRef()` 之前读 `ref.current`（提升为 undefined）。
  → `test/panel-wiring.test.js` 用行号断言拦截。

**新增插件脚本或面板代码时，先把「能被自动检查的那部分」写成测试，再改实现。**

## 1.6 发 TestFlight：**"加进组"不够，要看 internalBuildState**

2026-11-26 踩的坑：构建 15/16 **调用加组接口返回 204（成功）**，但内测状态一直停在
`READY_FOR_BETA_TESTING`，**从未真正分发**。手机上（TestFlight 登的是内部测试者 `jqlong@me.com`）
只能看到上次正常分发的 build 14。连查三次"组里有没有它"都回答"有"，于是误判成推送/缓存问题。

**真正的原因是顺序**：15/16 是在 export compliance 还没答（`usesNonExemptEncryption` 为 null）
的时候加进组的，加组成功但分发被卡住；后来补了 compliance，**旧的加组记录也不会自动重试**。
17 是 compliance 已经为 false 之后才加组的，所以立刻变成 `IN_BETA_TESTING`。

**修复动作：把卡住的构建从组里移除再重加一次**（2026-11-26 实测 15/16 立刻变 `IN_BETA_TESTING`）。

**判据（必须看状态，不是看成员）：**

```bash
./scripts/check-testflight.sh 17   # 打印每组是否包含 + 内部/外部状态；状态不对直接失败
```

**三条规矩：**

1. **先答 export compliance（`usesNonExemptEncryption=false`），再加组**。
2. **加完核对 `internalBuildState == IN_BETA_TESTING`**；停在 `READY_FOR_BETA_TESTING` 就移除重加。
3. **诊断顺序**：检查状态 → 再看是否在目标通道 → 最后才怀疑客户端缓存。

**第四个坑（2026-11-26 当天发现）**：**同一版本号可能有多条构建记录**（编号跨时代复用：
`version=19` 同时存在今天上传的 `a9940a24…` 和 11-09 的 `778a404a…`）。
只按 `filter[version]=19&limit=1` 取，会抓到旧的那条，于是反复得出「状态没分发」的错误结论。
→ `check-testflight.sh` 现在按 `uploadedDate` 取最新一条，并打印同版本的多条记录提醒。

**另外**：外部（Public Beta）通道每构建都要 Beta App Review，且**同一时间只能一个在审**
（`Another build is in review`）；内部/外部构建列表互相独立。

## 2. 本仓库的约定

- **`docs/` 一律不入库**（2026-11-21 用户明确）：里面的调研、宣传素材、审核文案、参考项目源码
  全部只留在本地，`.gitignore` 里是整体忽略 `docs/`。
  **不要再问「要不要把某个 docs 文件提交」**——答案永远是不要。
  README 需要展示的界面图放在 `assets/screenshots/`（不在 docs 下），改图时同步该目录。
- **spec 目录**：`spec/NN-主题.md`（已有 01–10，编号递增）。
- **测试**：`cd DSHKit && swift test`；App 编译走模拟器（真机锁屏常不可达）：
  `xcodebuild build -scheme DSHPocket -destination 'platform=iOS Simulator,id=60A51C38-4435-4056-8BE3-0F85B671BA8B'`
- **功能验证**：`ios_sim_boot` → `simctl install/launch` → 演示模式走会话列表与对话视图。
- **检查点**：大改动前后各打一次，记录只追加。

  ```bash
  ./scripts/record-checkpoint.sh baseline --spec spec/NN-xxx.md --estimate 90   # 预估分钟
  # ...改代码、跑测试、提交主改动...
  ./scripts/record-checkpoint.sh result --spec spec/NN-xxx.md --tests "swift test NNN 绿"
  ./scripts/verify-checkpoints.sh
  ./scripts/estimate-accuracy.sh   # 预估 vs 实际，输出倍率中位数用于下次校准
  ```

  记录文件 `git-checkpoints.jsonl`，每行的 `commit` 就是那次提交的完整 sha。
  规则：先提交主改动拿到 sha，再写记录；**不要 amend 合并**（会重算 sha 导致记录失效）。

## 3. 架构事实与历程

- `docs/architecture/fact.json`：**脚本生成，禁止手写**。`./scripts/architecture-facts.sh`
- `docs/architecture/journey.jsonl`：架构决策只追加，字段固定。改动分层/抽象时写一条。
- `./scripts/check-architecture.sh`：违规检查，退出码 1。**新增违规当次修掉**，存量按 spec 还债。

当前存量 **0 处违规**。

阈值按层分（`scripts/architecture-facts.sh` 的 `FILE_LIMITS`）：

| 层 | 上限 | 理由 |
| --- | --- | --- |
| pure-logic（DSHKit 策略/解析） | 400 | 纯逻辑、可单测，必须短 |
| app（编排层 `DSHPocket/Session`） | 600 | 编排天然比策略长 |
| ui-tests | 600 | — |

一刀切 400 曾逼出 197 行的碎片 extension，改一个功能要跳四个文件——真正该管的是「一个文件干几件事」。

`extension-split-smell` 的判据是「≥3 个同前缀 extension **且其中仍有超阈值文件**」，
即「拆了但职责没分开」。按职责拆 extension 是正常做法，文件数本身不是问题。

## 3.5 提交时必须包含工程文件

`DSHPocket.xcodeproj` 在仓库根目录，**不在** `DSHPocket/` 里。新增 Swift 文件后：
- 必须在 `project.pbxproj` 注册（fileRef + group + Sources phase），否则 CI/他人拉下来编译失败；
- `git add` 要显式带上 `DSHPocket.xcodeproj`，只写 `git add DSHPocket` 会漏掉它（已踩两次）。

自检：

```bash
# 工作区每个新增 .swift 都应在 pbxproj 里出现
for f in $(git status --porcelain | awk '$1=="??"{print $2}' | grep '\.swift$'); do
  grep -q "$(basename "$f")" DSHPocket.xcodeproj/project.pbxproj || echo "未注册: $f"
done
```

## 3.6 改了 DSHKit 必须全新构建

本地 Swift Package 修改后，**增量构建可能继续链接旧的包产物**——表现是「代码改了、行为没变」，
甚至「修的 bug 还在」（2026-11-12 真机闪退就是这样：源码已修，设备上仍是旧二进制）。

验证或装机时用干净产物：

```bash
rm -rf /tmp/dd-fresh && xcodebuild build -scheme DSHPocket \
  -destination 'platform=iOS,id=<udid>' -derivedDataPath /tmp/dd-fresh ...
```

另外：`Dictionary(uniqueKeysWithValues:)` 遇到重复 key 是 **fatalError**（不是可选失败）。
服务端返回的列表可能重复，一律改用 `Dictionary(_:uniquingKeysWith:)`。

## 3.7 查 DSH 行为：先读源码，不要猜

**DSH 是开源的（MIT）**：<https://github.com/deepseek-ai/deepseek-harness>

它的 `packages/**/README.zh.md` 写得非常细——接口签名、限制、已知问题、
甚至「我们在等客户端做什么」都有。**比读打包产物靠谱得多**。

查证顺序：

1. **GitHub 的 `README.zh.md`**（`raw.githubusercontent.com` + 具体 commit 才拿得到纯文本；
   `github.com/.../blob/...` 返回的是 HTML 页面，会被截断）
2. **`packages/**/src/*.ts`** 源码，确认签名和边界
3. **本机 `app.asar`**（`npx asar extract`）—— minified，只用来确认「运行时装了什么」

**踩过的教训（2026-11-16）**：为确认「DSH 是否暴露插件配置 schema」，
先在 asar 的 minified 代码里翻了很久没找到结论，还据此写过「大概没有」。
读了源码后一次查清：`remote.settings.describe / mutate` 早就存在，
而且官方文档明说「供按 schema 生成页面的客户端使用；**目前没有已发布的客户端这样做**」。

```bash
# 拿纯文本 README 的正确写法（blob 链接不行）
C=<commit-sha>
curl -sS "https://raw.githubusercontent.com/deepseek-ai/deepseek-harness/$C/packages/settings/settings/README.zh.md"

# 列目录用 API
curl -sS "https://api.github.com/repos/deepseek-ai/deepseek-harness/contents/packages/boot?ref=$C"
```

## 3.8 消息来源：这条是手机发的还是电脑发的

iOS App 发出的消息，正文末尾带 **U+2063 ×2**（INVISIBLE SEPARATOR，零宽不可见）；
Mac 桌面端（DSH Web）发出的消息**不带**。这是唯一可靠的来源判据——
DSH 的 `user/message.source` 只有 `kind` / `rpcId` / `clientTimeZone`，**没有客户端标识**。

**读原始内容判断，不要靠渲染后的视觉**（零宽字符看不见）：

```bash
# 查最近一条用户消息是不是带 iOS 标记
L=$(ls -t ~/.dsh/sessions/*dsh-pocket-ios*/session-*/session.v4.jsonl.zstd | head -1)
zstd -dc "$L" | python3 -c "
import sys, json
last = None
for line in sys.stdin:
    line = line.strip()
    if not line: continue
    try: o = json.loads(line)
    except: continue
    # ⚠️ 必须同时限定 source.kind == 'user'：
    # type 是 user/message 的还有 time-context、agent-instructions 等系统注入，
    # 只按 type 取最后一条会拿到注入内容，判出来永远是 Mac（已踩）。
    if o.get('type') == 'user/message' and o.get('data', {}).get('source', {}).get('kind') == 'user':
        last = o
for b in last['data']['content']:
    if b.get('type') == 'text':
        t = b['text']
        print('iOS' if t.endswith('\u2063\u2063') else 'Mac', '|', repr(t[-8:]))
"
```

**什么时候必须先查这个**：

- 用户报「App 进不去 / 闪退 / 点了没反应」
- 出现「我这边正常、你那边不对」的分歧
- 改过发送路径、鉴权、启动流程之后

**为什么**：这台机器的 iOS 端是 AI 直接装机调试的，**崩的概率明显高于桌面端**。
分不清来源时，会在错误的一侧白查很久（2026-11-18 就发生过：
把 App 跑挂了却在查服务端，来回四轮）。

**注意**：这个标记**只用于归因，不许当功能用**。不要基于它改变回复内容或行为——
用户可能同时在两端发消息。

## 4. 硬性禁止

- 不要把公网地址、token、凭证写进代码或日志（历史已因此重写过一次）。
- 不要新增 `+Feature` extension 堆叠（那是假拆分，见架构规范）。
- 不要用 `.system(size:)` 硬编码字号（用系统文本样式，见交互规范）。
- 不要在小改动里夹带无关重构（漂移是主要回归来源）。
