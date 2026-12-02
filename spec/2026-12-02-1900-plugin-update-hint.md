# 插件面板提示「有新版本」

> **Status**：Accepted（2026-12-02 18:52 用户确认要提示）
> **起始日期**：2026-12-02
> **对应提交**：见提交
> **对应问题**：插件发布到 npm 后不会自动更新，用户没有任何察觉途径

## 背景

`dsh plugin add` 只是把包装进 profile 的 pnpm 依赖（版本记成 `^0.9.7`），
DSH 不轮询 npm，pnpm 也不会自动升级已装依赖。用户不手动执行
`dsh plugin add dsh-pocket-ios@latest` 就永远停在旧版。

## 目标

- 面板打开时查一次 `https://registry.npmjs.org/dsh-pocket-ios/latest`；
- 有新版本就在二维码上方显示一行：版本号 + 升级命令；
- **只提示，不自动安装**（改用户 profile 依赖风险高，且失败无法回滚）；
- 离线/超时/解析失败时**静默**，不影响面板其它功能。

## 方案

1. `plugin/lib/update-check.js`（纯逻辑，可单测）：`parseVersion` / `isNewer`。
2. `plugin/lib/index.js` 加端点 `update.status`：
   - 本地版本读 `plugin/package.json`；
   - 远端版本用 `fetch` + 4 秒超时；
   - 缓存：成功 6 小时、失败 10 分钟（避免每次开面板都打 registry）。
3. `plugin/client/client.js`：面板挂载后调一次 `update.status`，有更新时渲染提示条。

## 隐私

只请求包元数据（GET 一个公开 JSON），不上报设备、账号或使用信息。

## 测试

| # | 测试 | 断言 |
| --- | --- | --- |
| T1 | 版本解析 | `0.9.7` / `v1.2.3` 正确，垃圾字符串返回 null |
| T2 | 新版本判定 | 0.9.8>0.9.7、0.10.0>0.9.9、相同不提示 |
| T3 | 预发布 | `0.10.0-rc.1` 视为高于 `0.9.7` |

面板显示需重启 DSH 后在真机/浏览器目视确认（断开网络时应无提示、无报错）。
