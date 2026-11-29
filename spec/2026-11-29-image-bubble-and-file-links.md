# 图片气泡重做 + 生成文件可点预览（Markdown/Word 等）

> **Status**：In Review
> **起始日期**：2026-11-29
> **预估工时**：图片 70–90 分钟；文件预览 180–240 分钟

## 背景 / 问题

**① 图片显示位置与尺寸不对（用户 2026-11-29 真机截图）**

用户发一张图，气泡里是 88pt 小缩略图（`MessageRow.thumbnailSize = 88`），
单图时视觉上像一张小卡片贴在会话中段：既不是「大图消息」，也没有明确的右侧对齐感。
现状代码：`MessageRow.userImageThumbnails` 固定 88pt + `ThumbnailWrapLayout` 换行。

**② AI 生成的文件无法预览**

DSH 在电脑上会产出 `.md` / `.docx` / `.pdf` / 图片等文件，回复里通常只有路径或文件名。
手机端现在只是纯文本，**不能点开**。用户要的是「给一个链接，点开能预览」。

## 目标与非目标

**目标**

1. 用户发的图片：单图 → 右对齐大图气泡（最大边 240pt，保持比例）；多图 → 2–3 列网格。
2. 助手消息里的文件路径/链接：识别 `.md/.markdown/.docx/.pdf/.xlsx/.png/.jpg` 等，
   渲染成可点链接，点开走 QuickLook 预览（支持滚动、缩放、分享）。
3. 文件读取走插件新端点（只读、白名单目录、**不缓存内容到手机**）。

**非目标**

- 不做文件编辑、不做上传回写。
- 不渲染 Office 文档为原生 UI（用 QuickLook）。
- 不改 Markdown 渲染器本身的选择/复制逻辑。

## 方案

### A. 图片气泡（iOS only）

`MessageRow.userImageThumbnails`：

- 单图：`Image.resizable().scaledToFit()`，`maxWidth = min(availableWidth, 240)`，
  圆角 14，**右对齐**（跟绿色气泡同一侧）。
- 多图：复用 `ThumbnailWrapLayout`，尺寸 110pt，两列优先。
- 点击仍走 `previewItem`（全屏预览）。

**为什么不用固定 88**：88pt 在 3x 屏上约等于「头像」，用户无法判断图片内容；
240pt 是在 720pt 最大宽度内既能看清又不至于占满整屏的折中值。

### B. 文件链接与预览

**B1 插件**：新增 `POST /dsh-pocket-ios/file.read`

```
body: { path }
鉴权：设备令牌（同 dir.list）
校验：realpath 必须在白名单根（$HOME、/Volumes）内；只允许白名单扩展名；
     大小上限 20MB；返回 { ok, value: { name, size, mime, base64 } }
错误：越界 / 不存在 / 超限 分别给明确 code
```

**为什么返回 base64 而不是流**：QuickLook 需要本地临时文件；base64 在 20MB 内可接受，
实现简单且不需要 Range/断点（当前不需要）。

**B2 客户端**：识别与下载

- `FileLinkParser`（DSHKit 纯逻辑，可单测）：从 Markdown 里提取
  「绝对路径 + 白名单扩展名」与 `file://` 链接，产出可点 token。
- 点击 → 调 `file.read` → 写临时文件 → `QLPreviewController` 展示；
  失败给明确文案（越界/不存在/过大）。

**B3 渲染**：在 `MarkdownRenderer` 的文本块里，把识别到的文件替换成
`Button`（图标 + 文件名 + 大小），保留原文为长按可复制的文本。

## 测试计划

| # | 测试 | 位置 | 断言 |
| --- | --- | --- | --- |
| T1 | 单图/多图布局计算 | `DSHKit/Tests/.../ImageBubbleLayoutTests.swift` | 单图 240 上限；多图 110 两列 |
| T2 | 文件路径识别 | `DSHKit/Tests/.../FileLinkParserTests.swift` | .md/.docx 命中；普通句子不误判；`file://` 解析 |
| T3 | 越界拒绝 | `plugin/test/file-read.test.js` | `../etc/passwd` → 拒绝 |
| T4 | 扩展名白名单 | 同上 | `.sh` 拒绝；`.md` 通过 |
| T5 | 大小上限 | 同上 | >20MB 拒绝并给 code |
| U1 | 真机：发图 / 点文件 | 手工 | 大图右对齐；文件能预览 |

## 预估工时

- 图片气泡：**70–90 分钟**（含 UI 测试）
- 文件预览：**180–240 分钟**（插件 60 / 解析 40 / UI 与 QuickLook 60 / 验证 40）

## 风险与回滚

| 风险 | 处理 |
| --- | --- |
| 大图消息撑高列表、影响滚动 | 上限 240pt + `scaledToFit` |
| base64 20MB 在慢网络下卡顿 | 显示下载进度；超时 30s 可取消 |
| 路径泄露（用户不该看到的文件） | 白名单根 + 扩展名白名单 + **只读** |
| QuickLook 不支持的类型 | 先只放开白名单扩展名 |

## 被否决的方案

1. **文件用 WebView 打开**：Office 文件在 WebView 里只能下载不能预览，体验更差。
2. **把文件转成 Markdown 直接渲染**：`.docx` 转换会丢格式且成本高。**否决**。
3. **图片继续用 88pt**：用户已明确指出位置/尺寸不对。**否决**。

## 未决问题

1. 助手消息里的文件是否要显示「文件来自电脑」标记？
2. 是否允许长按文件 → 「复制路径」？（倾向允许）
3. 预览时是否支持「在电脑上打开位置」？（暂不做）
