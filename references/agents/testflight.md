# 1.6 发 TestFlight：**"加进组"不够，要看 internalBuildState**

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

