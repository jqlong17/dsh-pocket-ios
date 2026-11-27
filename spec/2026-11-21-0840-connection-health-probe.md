# 设置页连接健康：多路可达性探测 + 按地址稳定性

- 日期：2026-11-21 08:40
- 预估工时：90 分钟
- 状态：已实现（449 测试通过 · 已装机验证）

## 背景 / 问题

用户有两种高频状态：

1. **大概率**：手机和 Mac 在同一个 Wi-Fi（家里或公司）
2. **经常**：Mac 在家里/公司，**人在外面**

现状的问题是**设置页看不出「现在哪条路能用」**：

- 「切换连接」只列出连过的地址，**不显示每条是否可达**
- 人在外面时，局域网地址其实不可达，但列表里和在家时长得一模一样，
  用户只能点一下、等它失败、再点另一条
- 「稳定性」按最近 5 分钟的全局重连比例算，**切换地址后数据混在一起**，
  没法回答「局域网和 Tailscale 哪条更稳」

实测证据（2026-11-21 08:08 两次截图相隔 10 秒）：
`当前连接` 从 Tailscale 变成局域网，但**列表里两条都只显示地址**，
用户无法判断哪条此刻真的通。

## 目标

1. **每条已保存的地址显示可达性和 RTT**（不可达时明确写「不在同一网络」）
2. **稳定性按地址分别统计**，不再跨地址混算
3. **探测方式随网络类型自适应**，把流量控制在每月十几 MB 量级

非目标（明确不做）：
- 不做后台常驻探测（App 不在前台时停止）
- 不探测「没保存过的地址」

## 方案

### 一、DSHKit：纯逻辑（可单测）

**`ConnectionHealthPolicy`**（新文件，`DSHKit/Sources/DSHKit/Protocol/`）

```swift
public enum NetworkClass: Sendable { case wifi, cellular, other }

public enum ProbeStrategy: Sendable { case http, tcp, none }

public enum ConnectionHealthPolicy {
    /// Wi-Fi 下做 HTTP 探测（能拿到 RTT，且 Wi-Fi 流量免费）；
    /// 蜂窝下只做 TCP（避开每次 ~5 KB 的 TLS 握手）。
    public static func strategy(for network: NetworkClass) -> ProbeStrategy

    /// 该不该探测这条地址：当前地址每次探，其余地址也探（用于显示可达性）。
    public static func shouldProbe(address: String, saved: [String]) -> Bool

    /// 把一次探测结果归纳成展示状态。
    public static func summarize(reachable: Bool, rttMs: Int?) -> HealthState
}

public enum HealthState: Equatable {
    case unreachable          // 不可达（含「不在同一网络」）
    case rtt(Int)             // 可达 + 毫秒
}
```

**`AddressStabilityWindow`**（新文件，同目录）

```swift
public struct AddressStabilityWindow {
    /// 按地址累积「重连/断开」与「正常」次数
    public mutating func record(address: String, connected: Bool)
    /// 某地址最近 N 次采样的可用率
    public func stability(for address: String) -> AddressStability
}

public struct AddressStability: Equatable {
    public let samples: Int
    public let healthy: Int
    /// 0...1；健康占比
    public var ratio: Double
    /// 稳定 / 偶尔抖动 / 较不稳定 / 频繁断连
    public var grade: StabilityGrade
}
```

**为什么放 DSHKit**：这三块都是无网络、无 UI 的纯判断，最容易测，也最该测。

### 二、App：探测执行

**`EndpointProbeRunner`**（新文件，`DSHPocket/Session/`）

- `NWPathMonitor` 拿 `NetworkClass`
- 每 60 秒一轮，对 `savedEndpoints` 逐条探测
- Wi-Fi → `URLSession` 发 `HEAD`；蜂窝 → `NWConnection` 连端口即断
- 结果写进 `@Observable` 的 `probeResults: [String: ProbeResult]`
- **App 进后台即停**（`scenePhase` 监听）

### 三、UI：设置页

`切换连接` 每条右侧显示：

```
局域网   http://192.168.1.18:3091     ● 3 ms      ✓
公网     https://...ts.net            ● 18 ms
局域网   http://192.168.1.13:3091     ✕ 不可达（不在同一网络）
```

`当前连接` 的「稳定性」改为**只统计当前地址**：

```
稳定性   ● 稳定（连续 12 分钟无重连）
```

## 影响面

| 文件 | 变更 |
| --- | --- |
| `DSHKit/.../ConnectionHealthPolicy.swift` | 新增 |
| `DSHKit/.../AddressStabilityWindow.swift` | 新增 |
| `DSHKit/Tests/.../ConnectionHealthPolicyTests.swift` | 新增 |
| `DSHKit/Tests/.../AddressStabilityWindowTests.swift` | 新增 |
| `DSHPocket/Session/EndpointProbeRunner.swift` | 新增 |
| `DSHPocket/Views/AppSettingsSheet.swift` | 改「切换连接」+「稳定性」 |
| `DSHPocket.xcodeproj/project.pbxproj` | 注册 1 个新 Swift 文件 |

**不动**：连接建立流程、Proxy、认证。

## 测试计划

`cd DSHKit && swift test`

**`ConnectionHealthPolicyTests`**
1. `testWiFiUsesHTTPProbe`
2. `testCellularUsesTCPProbe`（流量约束）
3. `testOtherNetworkSkipsProbe`
4. `testUnreachableIsExplicitState`（不是沉默）
5. `testReachableCarriesRTT`

**`AddressStabilityWindowTests`**
6. `testSeparateAddressesDoNotMix`（核心回归：切换后不串数据）
7. `testGradesByRatio`（0 / <20% / <50% / ≥50%）
8. `testTooFewSamplesIsUnknown`
9. `testRollingWindowDropsOldSamples`

## 参考实现

- `DSHKit/Sources/DSHKit/Protocol/EndpointPolicy.swift`
  —— 同样的「纯策略 + 可单测」写法，`dedup` 的配额判断直接可参照
- `DSHPocket/Session/NetworkWatcher.swift`
  —— 已有 `NWPathMonitor` 用法，探测器的网络类型判断照它写
- `DSHPocket/Session/Diagnostics.swift`
  —— 采样窗口的滚动写法（`samples` 只留最近 N 条）

## 风险

| 风险 | 处理 |
| --- | --- |
| **探测流量超标** | 蜂窝只做 TCP（~0.2 KB/次）；Wi-Fi 才 HTTP |
| **后台耗电** | `scenePhase != .active` 即停；一轮最多 3 条 × 1 次 |
| **探测拖慢主线程** | 全部 `async`，结果回主线程只赋值 |
| **不可达判断误报** | TCP 超时 3 秒，HTTP 超时 5 秒；超时才算不可达 |
| **把「服务卡死」误判为可达** | TCP 探测本来就有这个盲区，**明确写进 UI 提示**（`✕ 不可达` 只代表端口不通） |

## 预估依据

| 项 | 分钟 |
| --- | --- |
| spec | 10 |
| DSHKit 两个类型 + 9 个测试 | 30 |
| `EndpointProbeRunner`（NWPathMonitor + HTTP/TCP） | 25 |
| 设置页 UI | 15 |
| 构建 + 装机 + 验证 | 10 |
| **合计** | **90** |

## 回看（2026-11-21 09:00）

**实际耗时**约 85 分钟，与预估 90 分钟基本一致。

**实现中偏离 spec 的两处**：
1. `probeRound()` 原本设计成无参，实际需要 `addresses` 入参
   （Go/异步任务组里拿不到调用方的地址列表）。改成 `start(addresses:)` + `update(addresses:)`。
2. 「稳定性」原本打算继续用 `diagnosticSamples`，实现时换成探测历史——
   采样只带 network 标签、不带地址，无法满足「按地址分开统计」这个核心目标。

**踩到的坑**：`pbxproj` 注册时把新文件挂到了 `TeleportReporter` 所在的 `Support` group，
但文件实际在 `Session/`，构建报 `Build input file cannot be found`。
教训与 AGENTS.md §3.5 一致：注册时**四条引用都要核对 group 归属**，不只看数量。
