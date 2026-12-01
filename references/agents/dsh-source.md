# 3.7 查 DSH 行为：先读源码，不要猜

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

