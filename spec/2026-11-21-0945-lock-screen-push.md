# 锁屏推送：让「等你回复」在锁屏上也能到达

- 日期：2026-11-21 09:45
- 预估工时：180 分钟
- 状态：实现中

## 背景 / 问题

**现在的通知在锁屏时完全收不到。**

触发链路（`ConnectionModel+Sessions.swift:33`）：

```
RootView 每 10 秒轮询 session/list
  → loadSessions() 比对出「刚完成」
  → playCompletionFeedback() → CompletionNotifier.notify()（本地通知）
```

**这条链路要求 App 在运行。** 锁屏后 iOS 几秒内挂起 App，轮询停止，
于是「AI 跑完了」这个事件**永远不会被发现**，通知也就不存在。

更糟的是 **APNs 通道只建了一半**：

- App 侧：`registerForRemoteNotifications()` 拿到 token，调 `push.register`
- Mac 侧：**插件里搜不到 `push.register`**（0 处实现）→ 注册失败（静默）
- 结果：**没人发推送**

2026-11-21 用户已在 Apple Developer 创建 APNs Key
（`dshpocketpush` / Key ID `57VPS8PNTZ` / Team ID `T6266DUR47`，Sandbox & Production +
Team Scoped），JWT 已用 openssl 验证可签发。

## 目标

1. **锁屏 / App 后台**时，「AI 回复完等你回复」能收到推送（横幅 + 提示音）
2. **只推「等你回复」**：一轮回复结束后、且没有新的用户输入时才推
3. **App 前台正在看该会话时不推**（避免打扰）

非目标：
- **不做语音播报**：iOS 不允许后台 App 主动 TTS；点开 App 后再说
- 不做「静默推送唤醒」（本方案用直接通知，不需要）

## 方案

### 一、插件侧：检测「等你回复」

**注入限制**：插件只有 `connection` / `webServer`，**拿不到会话状态**。
所以直接读磁盘上的会话日志（与 `dsh-net-record.py` 同一手法）：

```
~/.dsh/sessions/*/session-*/session.v4.jsonl.zstd
```

**扫描逻辑**（每 10 秒）：

1. 记录每个会话文件的 `turn/end` 的最后 `seq` 与时间
2. 出现**新的 `turn/end`** → 标记「待通知」
3. **抑制条件**（任一命中则不推）：
   - 该会话的 `turn/end` 之后又出现了 `user/message`（用户已经继续了）
   - 用户正在 App 前台看这个会话（见第四节）
   - App 已经确认看过（`push.ack`）

**只读尾部**（同 `probe_session`）：读最后 1 MB、按 zstd magic 切 frame。

### 二、插件侧：APNs 发送

**`push.register` / `push.unregister`**（补上现在缺失的 RPC）

- 存 `~/.dsh/dsh-pocket-ios/push-tokens.json`：`{ token: { env, addedAt, lastSeenAt } }`
- token 由 App 通过 `push.register` 上报

**发送**（`plugin/lib/apns.js`，新文件）

- JWT：ES256（`.p8` + Key ID + Team ID），**DER 必须转 raw r||s**（本仓库踩过）
- 端点：Sandbox `api.sandbox.push.apple.com` / 生产 `api.push.apple.com`
- HTTP/2（Node 内置 `node:http2`）
- payload：`{"aps":{"alert":{"title":"对话已完成","body":"「标题」等你回复"},"sound":"default","badge":1}}`
- token 失效（410 / `Unregistered`）→ 从文件里删掉

**凭证位置**：`~/.dsh/dsh-pocket-ios/apns/AuthKey_<KEYID>.p8`（**绝不入库**）

### 三、App 侧：接收推送

- **`DSHPocket.entitlements`** 加 `aps-environment`
- **`AppDelegate.didReceiveRemoteNotification`**：把 `sessionId` 放进 `userInfo`，
  冷启动/热启动都能点进对应会话
- **`push.register` 带上 token + 当前 `aps-environment`**

### 四、前台抑制（关键，用户明确要求）

**App 每 10 秒上报「当前可见会话」**（搭在已有的遥测上报里，不新增流量）：

```json
{"visibleSessionId": "session-xxx", "appActive": true}
```

插件记住这份状态（内存 + 30 秒过期），**推送前检查**：
`visibleSessionId == 目标会话 && appActive` → 不推。

**过期 30 秒**：App 被杀/锁屏后状态应失效，否则会一直不推。

## 影响面

| 文件 | 变更 |
| --- | --- |
| `plugin/lib/index.js` | `push.register` / `push.unregister` / `push.ack`；会话扫描循环 |
| `plugin/lib/apns.js` | **新增**：JWT + HTTP/2 发送 |
| `plugin/lib/push-scan.js` | **新增**：会话文件扫描与「等你回复」判定（纯函数，可测） |
| `plugin/test/push-scan.test.js` | **新增** |
| `plugin/test/apns-jwt.test.js` | **新增**（DER→raw 的回归） |
| `DSHPocket/DSHPocket.entitlements` | **新增** `aps-environment` |
| `DSHPocket/Support/AppSupport.swift` | 推送回调 + 前台状态上报 |
| `DSHPocket/Session/NotificationBridge.swift` | `push.register` 带 token |
| `DSHPocket.xcodeproj/project.pbxproj` | 注册新文件 + entitlement |

**不动**：本地通知链路（`CompletionNotifier` 继续在 App 前台工作）。

## 测试计划

**Node（`cd plugin && node --test`）**

1. `testDetectsNewTurnEnd`：新 `turn/end` 被识别为待通知
2. `testSkipsWhenUserRepliedAfter`：`turn/end` 后又出现 `user/message` → 不推
3. `testSkipsWhenViewingSameSession`：前台可见同一会话 → 不推
4. `testPushesOtherSessionWhileViewingOne`：看 A 会话时 B 完成 → 要推
5. `testStaleVisibleStateExpires`：可见状态超过 30 秒失效 → 恢复推送
6. `testJwtIsES256RawSignature`：签名是 64 字节 raw（不是 DER）

**Swift（`cd DSHKit && swift test`）**

7. 现有 457 条必须全绿（推送不改 DSHKit 逻辑）

**端到端（真机）**

8. **锁屏 → AI 回复完成 → 收到推送**（本次核心）
9. **App 前台看该会话 → 不推送**
10. **点通知 → 直接进入对应会话**

## 参考实现

- `plugin/lib/index.js` 的 `refresh`：同一套「读设备凭证 → 校验 → 返回」模式，
  `push.register` 照它写
- `dsh-net-record.py` 的 `probe_session`：zstd 多 frame 的读法（本方案复用）
- 本仓库踩坑记录 §22：**ES256 的 DER 必须转 raw r||s**，否则 APNs 直接 403

## 风险

| 风险 | 处理 |
| --- | --- |
| **`turn/end` 太频繁 → 通知轰炸** | 只推「等你回复」；前台抑制；同一会话 60 秒内只推一次 |
| **APNs 证书/环境错配** | Key 已选 Sandbox & Production；token 记录 env，按 env 选端点 |
| **`.p8` 泄露** | 放 `~/.dsh/dsh-pocket-ios/apns/`，`chmod 600`，不入库 |
| **Mac 睡眠时扫描停** | 已知限制：Mac 睡觉期间不推（和「服务不可达」是同一件事） |
| **token 失效堆积** | 410 时立即删除该 token |
| **App 被杀后可见状态残留** | 30 秒过期 |

## 预估依据

| 项 | 分钟 |
| --- | --- |
| spec | 15 |
| `push-scan.js` + 6 条测试 | 50 |
| `apns.js`（JWT + HTTP/2）+ 2 条测试 | 40 |
| 插件接线（register/unregister/ack + 循环） | 30 |
| App：entitlement + 推送回调 + 上报 | 35 |
| 构建 + 装机 + 端到端验证 | 30 |
| **合计** | **200** |
