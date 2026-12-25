# Computer-only 分支设计（已批准）

- 分支：`feat/computer-only`（基于本地 `master` `e759902`，含 P0 公共包）。
- 目标：本分支 Feral 只保留 Computer（远程接管）模式，移除本地 Chat 模式的入口、界面、本地会话存储、LLM 运行时与搜索。
- 非目标：不改 bundle id，不删除设备/模拟器沙盒里的旧 SwiftData 磁盘数据库文件，不拆 Remote 的 `:btw` 旁路会话，不推翻 P0 `FeralShared` 公共包。
- 方案选择：采用彻底清理（方案 A），不采用只隐藏入口但保留死代码的方案 B。

## 首页与设置

- `FeralApp` 移除 `RuntimeStore` 与 `.modelContainer(FeralContainer.shared)`。
- `HomeView` 只管理 `ComputerHomeModel`：直接展示 `ComputerRootView`，根页顶栏只放远程搜索与原来的「更多」菜单（设置、电脑控制、Catch Up、归档、诊断、刷新、切换电脑）。
- 连接前台可见策略改为 `RemoteConnectionPolicy.isVisible(sceneActive:)`，不再引用 `HomeMode`；删除 `ModeSegmentedControl.swift`（含 `HomeMode`）。
- `SettingSheet` 保留 4 个分段标签（账号、密钥、电脑、存储，`settings.pane` 标识不变）：
  - 账号：OpenCode 登录、OpenCode 订阅与模型用量（后按用户补充要求保留）+ Kimi 登录、AGENTS.md、设备管理、用量。
  - 密钥：DeepSeek Key（Remote 语音/TTS 仍需）。
  - 电脑：远程电脑管理（不变）。
  - 存储：仅远程缓存大小与清理，移除聊天数据清理。

## 保留（Remote 仍复用）

- `FeralSharedCore`、`FeralSharedVoice`、`FeralSharedUI` 全部保留。
- `ChatComposer`、`ComposerTextEditor`、`HoldToTalkModifier`、`ModelPickerPanel`，以及从 `ChatModelButton.swift` 拆出的 `ModelPillButton`（可拆成独立文件并删除 `ChatModelButton`）。
- `Core/Attachments` 中 `PendingAttachment`（去掉 Chat 专用的 `llmImage`/Swiftus 扩展）、相册选择、图片压缩和 Mantis 编辑链路；删除 `AttachmentStore`（SwiftData）和只被 `ChatComposerHost` 用的 `TextFileLoader`。
- Markdown 主题、`CodeBlockCard`、`CodeHighlightCache`、图片预处理/复制、消息复制/朗读、思考样式、两种远程缓存；删除依赖 `KimiChatMessage` 的 `MarkdownContentCache` 和 Chat 专属 `ChatScrollSignal`。
- `Core/Mermaid` + Pele 资源（`FeralMarkdownTheme`/`CodeBlockCard` 仍引用）。

## 删除

- `Feral/Features/Chat` 全目录、`Feral/Core/Chat` 全目录、`Feral/Core/Search` 全目录、`Feral/Core/Runtime` 全目录、`Feral/Core/Models` 全目录。
- `ChatComposerHost.swift`、`ChatModelButton.swift`（拆出 `ModelPillButton`）、Chat 专属设置文件与 `StorageSettingsSection` 里的 Chat 部分。
- 不再使用的 Swiftus 5 个包产品（确认剩余代码无 `import Swiftus*` 后连同 package 声明移除）。

## 测试与验证

- 先写失败的测试：更新 `RemoteConnectionPolicyTests` 为新的无 mode 签名；新增/改造 UI 测试验证启动即 Computer 首页且没有 Chat 模式切换按钮。先跑 RED 再实现 GREEN。
- 删除 Chat 专属单测和 UI 测试，修掉仍保留测试中对 `HomeMode`/Chat 设置的引用。
- 验证：模拟器 `xcodebuild build` 通过；保留的 `FeralTests` 全量跑绿（仅允许已知的基线失败，若仍在则如实记录）；Remote 相关 UI 测试在干净模拟器状态运行并报告结果。
