# 连接报错收成一行：点开才展开详情

> **Status**：Accepted（2026-12-02 12:18 用户明确要求：限制高度、只显示一行、点开再展开）
> **起始日期**：2026-12-02
> **预估工时**：40 分钟
> **对应提交**：`b2edb30`
> **对应问题**：连接失败时，整段报错（含「重新选择连接地址」）铺在会话列表最上方，把列表挤下去

## 背景 / 问题

`DSHPocket/Views/ConnectedView.swift:155-170` 在列表第一个 Section 里渲染：

```swift
if let error = model.connection.errorMessage {
    Section {
        HStack { Label(error, systemImage: "exclamationmark.circle.fill").foregroundStyle(.red) ... }
        if model.connection.addressNeedsRescan { Button("重新选择连接地址") { model.disconnect() } }
    }
}
```

问题有三层：

1. **占位不可控**：`errorMessage` 是面向用户的整句（`ConnectFailureMessage` 产出的文案
   常在 40–70 字，如「电脑上的 DSH 没有响应（HTTP %d）。地址本身没变——确认电脑上 DSH
   还在运行…」），在列表行里折成 3–4 行，首屏几乎被它吃掉。
2. **和顶部提示条重复**：`DisconnectedBanner` 已经说明「未连接 / 正在重连」，
   列表里再来一段长红字，是同一件事说两遍。
3. **`errorMessage` 不只来自连接失败**：`reportActionError`（重命名、归档等动作失败）
   也写这个字段，所以不能简单地「断线时隐藏」。

## 目标与非目标

**目标**

1. 报错默认只占**一行**，末尾截断，右侧有展开指示。
2. 点这一行就地展开：显示完整文案 + 原有操作（重试 / 重新选择连接地址）。
3. 再点收起；`errorMessage` 变化时自动回到收起态（避免旧报错残留展开）。
4. 不新增文案（滚动/展开用系统 chevron，不引入「详情 / 收起」两个新字面量）。

**非目标**

- 不改 `ConnectFailureMessage` 的文案本身（另属连接那条线）。
- 不改 `ConnectView` 里的错误展示（连接页本来就该完整显示）。
- 不做 toast / 自动消失：连接错误需要用户主动处理，消失反而让人错过。
- 不合并 `DisconnectedBanner` 与本行（合并是更大的重构，见「未决问题」）。

## 方案

`ConnectedView`：

- 新增 `@State private var showsErrorDetail = false`。
- 第一个 Section 改成「标题行 + 展开区」：

  ```swift
  Button { withAnimation(.snappy(duration: 0.18)) { showsErrorDetail.toggle() } } label: {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
          Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
          Text(error).font(.footnote)
              .lineLimit(showsErrorDetail ? nil : 1)
              .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
          Image(systemName: showsErrorDetail ? "chevron.up" : "chevron.down")
              .font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
      }
      .contentShape(Rectangle())
  }
  .buttonStyle(.plain)
  if showsErrorDetail {
      HStack(spacing: 16) {
          Button(L10n.t("重试")) { Task { await model.loadSessions() } }
          if model.connection.addressNeedsRescan {
              Button(L10n.t("重新选择连接地址")) { model.disconnect() }
          }
      }
      .font(.footnote.weight(.semibold))
  }
  ```

- **为什么用 Button 而不是 `.onTapGesture`**：`onTapGesture` 会吃掉同一行里按钮的点击
  （本仓库在分组标题处踩过），且没有按钮的按压反馈。
- **为什么操作放展开区**：折叠态只留「发生了什么」，把动作留给用户主动展开后确认，
  避免在一行里塞两个小按钮导致误触。
- **为什么自动收起**：`errorMessage` 被下一次错误覆盖时，旧文案的展开状态会让人误读
  （看起来像新错误已经展开）。

## 测试计划

| # | 检查 | 方式 |
| --- | --- | --- |
| U1 | 断线时列表顶部只有一行红色报错，右侧 chevron | 真机 / 模拟器目视 |
| U2 | 点一行展开完整文案 + 「重试」；再点收起 | 同上 |
| U3 | `addressNeedsRescan` 为真时，展开区出现「重新选择连接地址」 | 真机断线场景 |
| U4 | 报错变化后自动收起 | 代码审查 + 真机连两次 |
| C1 | 干净产物 `xcodebuild` | 模拟器 |
| C2 | `./scripts/preflight.sh` | 8/8 |

## 风险与回滚

| 风险 | 验证 | 回滚 |
| --- | --- | --- |
| 折叠后用户看不到「重新扫码」的提示，以为处理不了 | 真机看 502 时文案首行是否已含关键动作 | 展开区里始终保留完整文案；或首行固定显示「连接失败」标题 |
| chevron 太小，用户不知道能点 | 真机目视 + 让用户试一次 | 换成一整行可点的「查看详情」文字（需新增 l10n） |

## 未决问题

1. 更彻底的做法是把 `DisconnectedBanner` 与本行合成一个组件：断线时只出现一条，
   点开同时给出「为什么」和「怎么办」。本次不动——它要同时改 `RootView` 的
   `safeAreaInset` 与 banner 的入参，属于另一次改动。
