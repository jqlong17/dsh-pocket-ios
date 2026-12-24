# 技术索引

> **用途**：改功能或排查问题前，先在这里定位「这件事在哪个文件」。
> **别只看一半**：本文件存在的直接原因是 2026-11-22 的一次判断失误——只读了
> `markdownImageURL` 的前半段（http/https 直用），没读后半段（本地路径转 `/api/file`），
> 于是凭直觉去猜 URL、得出「本地图不能显示」的错误结论，还差点为此加一套多余的路由。
>
> **维护**：新增能力时补一条。用「文件 · 符号」而不是行号（行号会漂移）。
> `scripts/check-tech-index.sh` 会校验每一条的符号是否还存在。

## 0. 架构分层

| 层 | 目录 | 约束 |
| --- | --- | --- |
| 纯逻辑 | `DSHKit/Sources/` | 禁止 import UI 框架；可单测；阈值 400 行 |
| App | `DSHPocket/` | 编排 + 视图；阈值 600 行 |

- 检查脚本：`scripts/check-architecture.sh`（读 `docs/architecture/fact.json`）
- 已知存量：`DSHPocket/Session/ConnectionModel.swift` 663 行（Swift extension 不能加存储属性，拆不动）

## 1. 连接

| 能力 | 位置 | 要点 |
| --- | --- | --- |
| 连接编排 | `DSHPocket/Session/ConnectionModel+Connect.swift` | 地址解析、连/断、重连 |
| 主机注册表与换票 | `DSHPocket/Session/HostConnectionStore.swift` · `HostConnectionStore` | 主机列表、端点 CRUD/撤销、同机合并、探针镜像、设备凭证换票 |
| 地址策略（局域网优先） | `DSHKit/Sources/DSHKit/Protocol/EndpointPolicy.swift` · `DSHEndpointPolicy` | 端点分类 + 配额（lan 3 / 公网 5 / 自定义 2） |
| 自动选路 | `DSHPocket/Session/ConnectionModel.swift` · `autoRouteEnabled` | 默认开；用户可关 |
| 服务器 URL 解析 | `DSHPocket/Session/ConnectionModel+Endpoints.swift` · `serverURL` | 所有相对路径都以它为 base |
| 错误文案 | `DSHPocket/Model/ConnectionError.swift` | 面向用户的中文提示 |

## 2. 发送

| 能力 | 位置 | 要点 |
| --- | --- | --- |
| 发送主流程 | `DSHPocket/Session/ConnectionModel+Send.swift` · `sendMessage` | `requestId` 生成一次、存 outbox，重试复用（不会重复发） |
| 离线队列 | `DSHPocket/Session/ConnectionModel+Facade.swift` · `outboxEntries` | 断网时暂存，恢复后重放 |
| 发送态集合 | `DSHPocket/Session/ConnectionModel+Facade.swift` · `queuedSendRpcIds` / `ackedSendRpcIds` / `failedSendRpcIds` | 三套 id 分别表示 排队/确认/失败 |
| 失败消息删除 | `DSHPocket/Session/ConnectionModel+Outbox.swift` · `discardFailedMessage` | 仅失败态；清气泡 + 发件箱条目 + 排队图片，重启/补发都不会复活 |
| 待发状态行 | `DSHPocket/Views/PendingSendStatusView.swift` · `PendingSendStatusView` | 发送中/已发出/失败（重发 + 删除）/待联网 |

## 3. 对话与渲染

| 能力 | 位置 | 要点 |
| --- | --- | --- |
| 按 turn 合并与单会话自治 | `DSHPocket/Session/ConversationState+Autonomy.swift` · `mergeByTurn` | 单会话自治：合并同 turn 助手消息、步骤/回合状态、就地选字命中 |
| `turn` 从哪来 | `DSHKit/Sources/DSHKit/Protocol/Decoding.swift` · `fromEvent` | 读 `data.turn`；`DSHMessage` 之前漏了这个字段 |
| 精简模式判定 | `DSHPocket/Views/ConversationTimeline.swift` · `fullRenderRecentCount` | 最近 10 条完整渲染，其余纯文本 |
| 精简文本解析 | `DSHPocket/Views/MessageRow.swift` · `compactBlocks` | 空行 = 段落分隔；表格、代码块、整行图片各自成块（代码块不再丢弃） |
| 极简表格 | `DSHPocket/Views/MessageRow.swift` · `CompactTable` | VStack + HStack + Text，不走 Textual |
| 完整 Markdown | `DSHPocket/Views/MarkdownBody.swift` · `MarkdownBody` | Textual `StructuredText` |
| Markdown 渲染 | `DSHPocket/Views/MarkdownRenderer.swift` · `MarkdownRenderer` | 自包含渲染器（不再依赖 Textual） |
| 消息行 | `DSHPocket/Views/MessageRow.swift` · `MessageRow` | 文本/图片/排队态的装配 |
| 时间线构建 | `DSHPocket/Views/ConversationTimeline.swift` · `buildTimelineRows` | 消息 + 过程 + 失败 → 带 `renderDigest` 的预派生 `[TimelineRowItem]` |
| 倒置虚拟化时间线 | `DSHPocket/Views/InvertedTimelineView.swift` · `InvertedTimelineView` | 零业务依赖纯 UI 泛型组件（仅 `SwiftUI + UIKit`），倒置 `UITableView` + `DiffableDataSource` + `UIHostingConfiguration` |
| 实时流式输出 | `DSHKit/Sources/DSHKit/UI/StreamingTextAccumulator.swift` · `StreamingTextAccumulator` | `assistant-stream` 增量缓冲 + 首字 0ms 直出 / 60ms 节流合并，落库无缝切换不闪烁 |
| 重连状态条静默策略 | `DSHKit/Sources/DSHKit/UI/BannerPresentationPolicy.swift` · `BannerPresentationPolicy` | `.connecting` 4 秒静默窗口，消除切会话时顶部悬浮条闪烁 |
| 会话行副标题 | `DSHKit/Sources/DSHKit/UI/SessionTimestampLabel.swift` · `SessionTimestampLabel` | 空闲显示「今天 12:23 / 昨天 …」；`updatedAt` 是**毫秒**；「今天/昨天」由 App 传 L10n |

## 4. 图片（三条路径，别混）

| 来源 | 入口 | 取图方式 |
| --- | --- | --- |
| **用户发的图 / 附件** | `DSHPocket/Views/AttachmentThumbnail.swift` | 走 `attachmentId`，DSH 附件接口 |
| **markdown 里的 http(s) 图** | `DSHPocket/Views/RemoteMarkdownImage.swift` | 直接用该 URL |
| **markdown 里的本地路径** | `ConnectionModel+Endpoints.swift` · `markdownImageURL` | 转成 `/api/file?path=<绝对路径或~/>`，**需要登录态（未登录返回 401，不是 404）** |
| **图片地址判定与规范化** | `DSHKit/Sources/DSHKit/Protocol/MarkdownImageDestination.swift` · `isImageDestination` | 扩展名白名单 + `~/` / `file://localhost` / `#L` 锚点 / 含中文空格远程图规范化 |
| **图片链接提取器** | `DSHKit/Sources/DSHKit/Protocol/MarkdownImageLinks.swift` · `MarkdownImageLinks` | 提取独占行与混排 `[label](dest)` 图片链接（跳过代码块/反引号、去重、不与 `![alt]` 重复） |
| **混排图片缩略图画廊条** | `DSHPocket/Views/InlineImageGalleryStrip.swift` · `InlineImageGalleryStrip` | 消息底部横向缩略图条，复用 `RemoteMarkdownImage` 与 `ImagePipeline` 缓存，点按全屏看图 |
| **全屏图片缩放查看器** | `DSHPocket/Views/FullscreenImageViewer.swift` · `FullscreenImageViewer` | `UIScrollView` 双指缩放/平移/双击复位、下滑关闭、邻近页内存窗口、分享与相册保存 |

- 取字节与缓存：`DSHPocket/Model/ImagePipeline.swift` · `ImagePipeline` / `ThumbnailDiskCache`
- 字节来源抽象：`DSHPocket/Model/ImageSources.swift` · `AttachmentByteSource` / `RemoteURLByteSource`
- **反例（别再犯）**：不要用 `/docs/xxx.png` 这种静态路径去测——DSH 没有静态文件路由，
  但**不代表本地图不能显示**，真实路径是 `/api/file`。

## 5. 历史分页

| 能力 | 位置 | 要点 |
| --- | --- | --- |
| 触发加载 | `DSHPocket/Views/InvertedTimelineView.swift` · `onReachOldestEdge` | 滑到倒置列表最老端（距顶部 120pt 内）触发加载更早历史 |
| 发起请求 | `DSHPocket/Session/ConnectionModel+Live.swift` · `loadOlderMessages` | 记录 `olderAnchorID` 供统计与回溯 |
| 分页与判定 | `DSHKit/Sources/DSHKit/Sync/SessionSyncCoordinator.swift` · `loadOlder` | 每页 10 条；**判据只认「这页有没有新增消息」**，不信任服务端 `hasMore` |
| 历史基线（首屏） | `DSHKit/Sources/DSHKit/Sync/SessionSyncCoordinator.swift` · `loadBaseline` / `retryBaseline` | 失败重试 1 次后发 `.baselineFailed`；APP 显示「更早的历史没加载出来 · 重试」。**不要改回 `try?` 静默吞错**（2026-12-02 真机只剩一条消息） |
| 视口保持 | `DSHPocket/Views/InvertedTimelineView.swift` · `InvertedTimelineViewController` | 倒置列表追加老消息在尾部，原生不跳动；用户拖拽期延迟快照应用 |
| 保留上限 | `DSHPocket/Session/ConnectionModel.swift` · `inSessionMessageLimit`（200）/ `retainedMessageLimit`（24） | 会话内 200，切走回 24 |

## 6. 通知

| 能力 | 位置 | 要点 |
| --- | --- | --- |
| 本地通知 | `DSHPocket/Model/CompletionNotifier.swift` | 无 APNs（凭证属开发者不属用户），用本地通知 |
| 后台刷新 | `DSHPocket/Model/BackgroundRefresh.swift` | `BGAppRefreshTask`，唤醒时机由 iOS 决定 |

## 7. 插件面板

| 能力 | 位置 | 要点 |
| --- | --- | --- |
| 面板容器 | `DSHPocket/Views/PluginPanelSheet.swift` | WebView；数据服务端直出，页面里不 fetch 自己的 RPC |
| 插件侧路由 | `plugin/lib/index.js` · `webServer.register`（`PLUGIN_CHANNEL = /dsh-pocket-ios`） | 前缀注册，可加子路由 |
| 移动端分级 | `public/插件移动端分级.md` | L0/L1/L1.5/L2a/L2b 的定义与成本 |

## 8. 设置与持久化

| 能力 | 位置 | 要点 |
| --- | --- | --- |
| 设置页 | `DSHPocket/Views/AppSettingsSheet.swift` | 开关；部分走 `didSet`，部分走专门方法 |
| 对话模式（Agent Preset） | `DSHKit/Sources/DSHKit/Protocol/AgentPresetProtocol.swift` · `AgentPresetSetting` | `agentPresets/list` 读名单、`settings/update` 写 `agent-preset-registry.selectedDefault`、`agentPresets/select` 同步空白会话 |
| 对话模式设置页 | `DSHPocket/Views/AgentPresetSettingsView.swift` · `AgentPresetSettingsView` | 内置（标准/聊天/PTC/极简/创造）与自定义模式切换，状态由 `AgentPresetStore` 持有 |
| 自动持久化的开关 | `DSHPocket/Session/ConnectionModel.swift` · `showToolProcess` / `autoRouteEnabled`（`didSet`） | 直接赋值即落盘 |
| 手动持久化的开关 | `ConnectionModel+Sessions.swift` · `toggleCompletionAlerts` | 改它**必须**走这个方法，直接赋值不落盘 |
| 密钥/凭证 | `DSHPocket/Support/AppSupport.swift` · `PinKeychain` / `ConnectionVault` | Keychain 封装 |
| 温和原生好评引导策略 | `DSHKit/Sources/DSHKit/UI/ReviewPromptPolicy.swift` · `ReviewPromptPolicy` | 非 Demo + ≥5 轮真实回复 + 无错 + 非输入态 + 90 天冷却 + 同版本不重复，App 侧走 `ReviewPromptStore` + StoreKit 原生 `requestReview` |
| 好评引导持久化 | `DSHPocket/Support/ReviewPromptStore.swift` · `ReviewPromptStore` | 读写 `ReviewPromptPolicy.State` 并驱动 `ConversationView` 原生评分请求 |

## 9. 诊断与遥测

| 能力 | 位置 | 要点 |
| --- | --- | --- |
| 遥测上报 | `DSHPocket/Support/TelemetryReporter.swift` | 写到 `~/Library/Logs/DSHPocket/app-telemetry-*.jsonl` |
| 遥测字段与诊断报告 | `DSHPocket/Session/DiagnosticsRecorder.swift` · `DiagnosticsRecorder` | 含 `rawMsgCount` / `mergedMsgCount` / `hasMoreOlder` / `olderLoadAttempts` 与 `[ Transition ]` 报告 |
| 渲染模式标识 | `DSHPocket/Session/ConnectionModel.swift` · `renderModeLabel` | `showToolProcess ? "full" : "compact"` |
| 本机诊断日志 | `DSHPocket/Support/DiagFileLog.swift` | App 沙盒内，`devicectl` 才拉得到 |
| 会话切换事务追踪 | `DSHKit/Sources/DSHKit/Diagnostics/SessionOpenTrace.swift` · `SessionOpenTrace` | 毫秒级记录 `open → firstFrame → settled` 阶段耗时、条翻转次数与内存峰值，输出诊断 `[ Transition ]` 段 |

## 10. 工具与脚本

| 脚本 | 作用 |
| --- | --- |
| `scripts/architecture-facts.sh` | 扫描分层/依赖/行数/违规 → `docs/architecture/fact.json` |
| `scripts/check-architecture.sh` | 按 fact.json 判违规，退出码 1 |
| `scripts/check-tech-index.sh` | 校验本文件里每条「文件 · 符号」是否还存在 |
| `scripts/record-checkpoint.sh` | 大改动前后记录检查点 |
| `docs/website/build.py` | 文档站 `doc.xml` → `index.html`（本地，不入库） |

## 附：本仓库的三条硬规则

1. **`docs/` 一律不入库**（整体 gitignore）。README 要展示的界面图放 `assets/screenshots/`。
2. **改动需用户验证通过后才提交**，不要自己拍板。
3. **改了 `DSHKit` 必须全新构建**（`rm -rf /tmp/dd-fresh`），否则可能链接旧产物，
   表现是「代码改了、行为没变」。
