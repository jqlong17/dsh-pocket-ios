# iOS：新建会话时添加「Mac 上已有的目录」为工作区

- 日期：2026-11-26
- 预估：插件 0.5 天 + iOS 0.5 天

## 目标

新建会话的工作区列表里，能直接把 Mac 上**已存在的目录**加成工作区，不必回电脑操作。

## 事实（已实测，2026-11-26）

- `workspace/create` 存在，入参 `request.path`；**路径必须已存在**（否则 `workspace/invalid-path: ENOENT`）
- `workspace/rename` / `delete` / `move` 存在
- DSH **没有**目录浏览 RPC；桌面端的选目录是 Electron 对话框，iOS 无法复用
- 所以「选文件夹」需要插件提供只读的目录列举端点

## 方案

1. **插件**：新增 `POST /dsh-pocket-ios/dir.list`
   - 鉴权：`x-dsh-pocket-device`（与 refresh 同一套设备令牌）
   - 入参 `{ path? }`，默认 `~`；支持 `~/xxx`
   - 只返回**子目录**（不返回文件名、不读内容）；`realpath` 后必须在 **$HOME 或 /Volumes** 之下
   - 返回 `{ path, parent, dirs:[{name,path}] }`
2. **iOS**：
   - `DirectoryPickerView`：进入子目录 / 返回上级 / 「选这个目录」
   - `ConnectionModel.createWorkspace(path:)` → `workspace/create`；`created:false` 视为「已存在，直接选中」
   - 工作区选择页底部加「＋ 添加目录」；创建成功后刷新列表并选中
   - 错误文案：目录不存在 / 无权限 / 已存在，三档分开
3. **缓存**：工作区列表按机器隔离（切主机要重新 follow），与模型清单同一条规则

## 测试计划

- 插件 `plugin/test/dir-list.test.js`（DSHKit 不涉及）：`~` 展开、相对路径拒绝、只列目录、越界路径拒绝、不存在路径报错
- iOS：`swift test`（DSHKit）对路径解析纯逻辑；UI 手动走「新建会话 → 添加目录 → 选中 → 创建」

## 非目标

- 不新建目录（DSH 无 mkdir RPC）
- 不做文件浏览（只看目录）
- 不改桌面端面板
