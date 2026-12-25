# Computer-Only Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** 在 `feat/computer-only` 分支彻底移除本地 Chat，Feral 启动即 Computer 远程接管模式。

**Architecture:** `FeralApp` 只提供 `ComputerHomeModel` 驱动的主页，不再挂 SwiftData 或 Chat `RuntimeStore`；首页直接渲染 `ComputerRootView`，顶栏保留远程搜索与更多菜单。设置页改为 Kimi 账号、DeepSeek 密钥、电脑和远程存储四段。删除 Chat 专属目录，保留 Remote 复用的输入、图片附件、Markdown/Mermaid、P0 公共包。

**Tech Stack:** Swift 5、SwiftUI、SPM、XcodeGen、swift-testing / XCTest。

**Spec:** `docs/superpowers/specs/2026-12-25-computer-only-design.md`

## Global Constraints

- 分支固定为 `feat/computer-only`，不改 `PRODUCT_BUNDLE_IDENTIFIER = com.fi2zz.feral`。
- 不主动删除设备沙盒里的旧 SwiftData 数据库文件；只停止挂载容器。
- Keychain service/account、Kimi/Remote 设置 key、`settings.pane`、`home.more`、远程搜索标识保持兼容。
- 旧 `-feral.home.mode` 启动参数/偏好不再影响首页；直接展示 Computer。
- 保留所有与 Remote 行为有关的有效测试；Chat 专属测试随被删代码移除。

## Review Focus

- 启动时后台/前台策略只在前台激活连接：由 `RemoteConnectionPolicyTests` 覆盖。
- 忽略历史 `feral.home.mode=chat` 偏好，启动无模式切换按钮：由 `ComputerOnlyHomeUITests` 覆盖。
- Remote 语音/图片/Markdown 仍可用：由保留的共享测试和编译检查覆盖。
- 远程缓存清理不误删远程未发送消息逻辑：`StorageSettingsSection` 只调用既有 `RemoteCache` API。

---

### Task 1: Computer 首页、连接策略与设置页

**Files:**
- Modify: `Feral/App/HomeView.swift`、`Feral/App/FeralApp.swift`
- Modify: `Feral/Core/Remote/RemoteConnectionPolicy.swift`
- Modify: `Feral/Features/Setting/SettingSheet.swift`、`StorageSettingsSection.swift`
- Modify/Delete UI test: `FeralUITests/HomeModeUITests.swift` → `ComputerOnlyHomeUITests.swift`
- Test: `FeralTests/RemoteConnectionPolicyTests.swift`

**Interfaces:**
- Produces: `RemoteConnectionPolicy.isVisible(sceneActive: Bool) -> Bool`；`SettingSheet` 无 `ChatStore`/`onAuthChanged` 参数（保留 computers、statuses、选择/移除/添加/刷新回调）；`StorageSettingsSection` 无 `ChatStore` 参数。

- [x] **Step 1:** 重写 UI 测试断言忽略 `-feral.home.mode chat`、无 `home.mode.*`、有 `remote.search` 与 `home.more`；运行确认 RED（无 `remote.search` 或有 mode 按钮）。
- [x] **Step 2:** 重写 `RemoteConnectionPolicyTests` 用 `isVisible(sceneActive:)` 断言前台 true、后台 false；运行确认 RED（参数标签编译失败）。
- [x] **Step 3:** 重写 `HomeView` 为纯 Computer 主页与菜单/sheets，修改 `FeralApp`、Policy、`SettingSheet`、`StorageSettingsSection`；旧 Chat 文件暂存（下一任务删除）。
- [x] **Step 4:** `make generate` 后跑 policy 单测与 `ComputerOnlyHomeUITests`，期望 PASS。
- [x] **Step 5:** Commit：`refactor(computer): make Computer the only root mode`

### Task 2: 删除 Chat 生产代码与未用依赖

**Files:**
- Delete: `Feral/Features/Chat/`、`Feral/Core/Chat/`、`Feral/Core/Runtime/`、`Feral/Core/Search/`、`Feral/Core/Models/`
- Delete: `Feral/Features/Setting/{ChatDataCleanupModel,ChatDataCleanupView,OpenCodeAuthSection,OpenCodeLoginCoordinator,OpenCodeSubscriptionSource,OpenCodeUsageSection}.swift`
- Delete: `ChatComposerHost.swift`、`AttachmentStore.swift`、`TextFileLoader.swift`、`MarkdownContentCache.swift`、`ChatScrollSignal.swift`
- Create: `Feral/Core/Composer/ModelPillButton.swift`；Modify: `PendingAttachment.swift`（去 Swiftus）、`project.yml`（去 Swiftus 包/产品，如确认无 import）

- [x] **Step 1:** 拆出 `ModelPillButton`，删除 `ChatModelButton` 和上述 Chat 文件/目录。
- [x] **Step 2:** 用 `grep` 确认剩余代码无 `SwiftData`、`Swiftus`、`ChatStore` 引用；调整 `project.yml` 并 `make generate`。
- [x] **Step 3:** 跑模拟器 `xcodebuild build` 直至 **BUILD SUCCEEDED**。
- [x] **Step 4:** Commit：`refactor(chat): remove local chat domain and runtime`

### Task 3: 清理 Chat 测试并跑保留测试

**Files:**
- Delete: 仅测已删 Chat 域的单测与 UI 测试（含 `HomeModeTests`、Chat 会话/压缩/搜索/Provider/Runtime 测试及 Chat UI 测试）。
- Modify: 同时引用共享组件和已删 Chat API 的测试文件，只保留对共享行为的测试；`RemoteMonitorUITests` 不再传旧 mode 参数或依赖模式切换。

- [x] **Step 1:** 跑 `xcodebuild test -only-testing:FeralTests` 编译，根据编译错误定位仍引用已删类型的测试文件，区分“整文件测试已删域”（删除）与“混合文件”（只删已删用例）。
- [x] **Step 2:** 保留的 `FeralTests` 全量运行，报告通过数及任何基线既有失败（基线 Remote 生命周期失败曾在 P0 前存在）。
- [x] **Step 3:** 跑 Remote 相关 UI 测试（`ComputerOnlyHomeUITests`、`RemoteMonitorUITests`）与 `StreamTTSCore` 包测试。
- [x] **Step 4:** Commit：`test: drop local chat suites for computer-only branch`

### Task 4: 文档说明、全量验证与审查

- [x] README 顶部增加 Computer-only 分支说明；复核 `project.yml`、无残留 Chat 入口、无未预期生成文件。
- [x] 跑最终 build + 保留单测；fresh reviewer 只读审查 diff；处理后更新 ledger。


### Task 5: 保留 OpenCode 账号与订阅/模型用量（用户补充，已完成）

- 恢复 `OpenCodeAuth`、`OpenCodeUsage`、`OpenCodeKeychain`（沿用原 service/account）与 4 个设置源文件及 2 个单测文件。
- `OpenCodeUsageSection` 内置原 OpenCode Go 模型标题映射，不依赖已删 `ChatProvider`；`SettingSheet` 账号段恢复 OpenCode 区块。
- TDD 验证：单测 RED（缺类型）→ 45/45 GREEN；UI RED（缺 `opencode.usage.mode`）→ 全量 UI 验证 4/4 GREEN。


### Task 6: Home provider 分段切换电脑（用户补充，已完成）

- 顶栏中间加入分段控件（标识 `home.provider.segmented`），顺序与文案固定为 `Kimi Code`、`Opencode`。
- `ComputerHomeModel` 增加 `selectedProvider` / `selectProvider(_:)`：优先切回该 provider 上次选过的电脑，无记录取第一台；未配置该 provider 时清空 store 并由 `RemoteStoreLifecycle` 断开旧连接；外部 `select` / 初始 `start` 同步分段。
- TDD：UI 先 RED（无 `home.provider.segmented`）→ 3 个 `ComputerOnlyHomeUITests` 全绿；模型测试 4/4 绿；排除基线偶发 Remote 生命周期套件后单测 840/840 通过。


### 跟进：分段按钮等高（已完成）

原生 segmented `Picker` 忽略 `.frame(height:)`，分段按钮仍 32pt。改用自定义 `ComputerProviderSegmentedControl`（胶囊外框、保留 `home.provider.segmented` 标识与分段按钮文案），分段按钮 `.frame(height: 44)`。UI 高度断言实测 32 vs 44 RED → 44 vs 44 GREEN，切换选中态同步通过。


### 跟进：恢复液态玻璃与胶囊造型（已完成）

去掉圆角矩形描边底，恢复与旧 `ModeSegmentedControl` 一致的 `Capsule` + `.glassSurface(in: Capsule(), interactive: true)` 与内部滑动选中 `Capsule`；内层视觉 pill 用 `padding(3)` 内缩以保持按钮自身 44pt 高度。模拟器截图核对顶栏胶囊玻璃与左右圆形玻璃按钮同高齐平，`ComputerOnlyHomeUITests` 4/4 通过。
