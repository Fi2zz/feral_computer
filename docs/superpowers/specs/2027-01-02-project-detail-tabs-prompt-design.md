# 项目详情页改为「对话 / 资料」双标签 + 底部首条输入框设计

- 日期：2027-01-02
- 状态：待批准
- 范围：Computer 第二层「项目详情页」（`RemoteSessionListView`）与文件树组件 `RemoteFileTreeView` 的嵌入模式；不改 `RemoteMonitorStore` 接口与 `RemoteSessionView` 内部逻辑

## 意图与目标

把刚上线的第二层「单项目会话列表」升级成参考图（Kimi App 项目页）那种结构：顶部是大号项目头，下面两个文字标签「对话 / 资料」切换内容，底部是一个在该项目发起新对话的输入框。参考图中的「乱七八糟」即动态当前项目名（`resolvedName`）。

- 标签一「对话」：显示该项目会话列表，行样式改成参考图的「标题 + 灰色单行摘要」两行形态。
- 标签二「资料」：直接内嵌**现在的文件浏览功能**（`RemoteFileTreeView` browse 模式），不做参考图里的「项目指令 / 参考资料 / 记忆」卡片。
- 底部输入框：占位文案 `在「<项目名>」中开始对话…`；输入文字发送后自动在该项目创建新会话、推入会话详情并把这条文字作为第一条 prompt 发出去。
- **不做**参考图底部输入框上方那一排「录音转写 / 3D Make / PPT / 集群」功能胶囊。

## 非目标

- 不改第一层 `RemoteProjectListView`（项目列表及其底部「新会话 / 新建项目」双按钮、行内 `📁` 和置顶都不动）。
- 不改 `RemoteMonitorStore` 任何接口或内部实现；不改 `RemoteSessionView` 的 composer、详情 `.task` 或内部 UI（只复用其现有行为）。
- 不做「项目指令 / 参考资料 / 记忆」三张卡片（Kimi 消费者版概念，我们 App 无此功能）。
- 不做输入框上方的功能胶囊横条，不做首条输入框里的语音按钮或 `+` 附件面板（首条输入框为纯文本；要发图片/文件附件，进入详情后用详情页完整 composer 发送）。
- 不强行给 OpenCode 会话拉历史消息来生成列表摘要（OpenCode 会话列表模型当前没有 `lastPrompt`，逐行拉消息性能不可接受）。

## 反目标

- 首条消息发到错误的会话，或进详情后乐观气泡被覆盖消失。
- 创建会话失败后用户刚输入的文字被清空丢失，或连点发送按钮重复建多个会话。
- 嵌入「资料」标签的文件树把外层项目页的导航栏标题改成「全部文件 (N)」、覆盖返回按钮或 toolbar。
- 影响 `RemoteSessionSearchPanel` 使用的现有 `RemoteSessionRow` 外观或原有 sheet 浏览文件方式。

## 约束与现状事实（已核对代码）

- `RemoteSession` 有 `lastPrompt: String?`，目前仅 Kimi 映射填充（`KimiBridgeMapper.swift:24` 取 `s.lastPrompt`）；OpenCode `RemoteClient.session(from:)`（`RemoteClient.swift:1054-1069`）不填 `lastPrompt`，恒为 `nil`。
- `RemoteMonitorStore` 已有现成能力，可直接组合，**无需改 store**：
  - `createSession(directory:) async -> RemoteSession?`（`RemoteMonitorStore.swift:977`）：创建时自动沿用最近模型并 `upsertSession` 进 `sessions`。
  - `select(_:) async`（`:868-906`）：设置 `selectedSessionID`、`isDetailVisible = true`、加载缓存与远端历史，末尾固定调 `applyOutboxToMessages()`；有 `alreadyLoadingSame` 并发保护（与详情页 `.task` 里的 `await store.select(session.id)` 并发安全）。
  - `send(to:text:) async`（`:1942`）→ `sendDraft(RemoteSendDraft(sessionID:text:))` → outbox 持久化（`saveOutbox()`）+ `attemptOutbox`；`applyOutboxToMessages()`（`:5196-5215`）按 `item.sessionID == selectedSessionID` 把 outbox 里的消息补进 `messages` 并更新状态。因此即使详情页的 `loadDetail` 稍后覆盖 `messages`，outbox 合并也会把首条乐观气泡补回来；`attemptOutbox` 用 `item.sessionID` 发请求，不受之后切换选中会话影响（`RemoteMonitorStore+Outbox.swift:96-104`）。
  - `performSendDraft` 会先把乐观气泡 append 到当前 `store.messages`，所以发送前必须先 `await store.select(created.id)`，确保 `selectedSessionID == created.id`、`messages` 属于新会话。
  - `finishOutboxSuccess` 会自动把 prompt 记入 Prompt 历史（`:114`），无需额外调用。
- `KimiLongTextPolicy.overLimitMessage(for:gates:)` 可在建会话前拦截超长文本（与 `RemoteSessionView.swift:1938` 相同用法，文件已 `import KimiKit`）。
- `RemoteFileTreeView`（`RemoteFileTreeView.swift`）目前是独立页面式写法：自带 `.navigationTitle("全部文件 (\(model.fileCount))")`、`.navigationBarTitleDisplayMode(.inline)` 和 `.toolbar`（`显示隐藏/忽略文件` Toggle、`下载全部文件`），列表内部 `.task { await model.load() }`、`.refreshable`、`.onDisappear { model.cancel() ... }`，预览与 QuickLook 全部用 `.sheet` / `.quickLookPreview` 弹出（不走 push）。默认构造参数有默认值，给显式 init 末尾加默认参数 `embeddedInTab: Bool = false` 不会破坏任何现有调用点。
- 现有 UI 测试不引用 `remote.projectNewSession`（只有 `remote.search`、`home.more`、`home.provider.segmented`、`settings.pane` 等），改造第二层底部条不会打破现有 UI 测试。

## 方案取舍

### 首条消息如何发送（在已选定的 B 之下）

| 方案 | 取舍 | 结论 |
|---|---|---|
| **组合现有 store 方法 + 不随视图销毁的 `Task`**：`createSession` → 立即 `onOpenSession` 推详情 → `await store.select(id)` → `await store.send(to:id,text:)`，编排逻辑抽成 `@MainActor static` 纯闭包方法便于单测 | 不改 store 和 `RemoteSessionView`；详情立刻打开有即视感；发送任务不挂在视图 `.task` 上，推入详情/快速返回不会取消首条发送；outbox 持久化与合并保证不丢气泡；输入框在建会话成功时即清空 | **采用** |
| 把 `initialPrompt` 传进 `RemoteSessionView` 等它自己 `.task` 里 `select` 完再发 | 要改 `RemoteSessionView` 签名与 `.task`；若用户在 `select` 完成前快速 pop，视图 `.task` 被取消导致首条消息漏发，需再加持久化补偿 | 放弃 |
| 在底部直接复用完整 `ChatComposer` | 自带 `+` 附件、语音、`/` 命令面板、`isSending` 依赖 `store.isSelectedSessionWorking`（未选中会话时状态错乱），违背「简洁输入框」且耦合详情页状态 | 放弃 |

### 标签切换容器（我的选择）

- 用根 `VStack(spacing: 0)` 固定上方「项目头 + 标签切换条」，下面放 `content` 容器（`frame(maxWidth: .infinity, maxHeight: .infinity)`）内按 `selectedTab` 二选一渲染会话列表或嵌入文件树；底部输入框用根容器的 `.safeAreaInset(edge: .bottom, spacing: 0)` 常驻（**两个标签下都显示**，与参考图一致，内部两个 `List` 自动获得底部 inset 不被遮挡）。
- 放弃 `TabView(.page)`：会引入横向滑动手势与系统 page indicator，且内嵌两个独立 `List` 的 safe area 不如单容器直观；也不需要 `TabView` 顶部系统胶囊样式。
- 进入项目默认停在「对话」（`@State` 初始 `.chat`）；切回第一层再进来也默认「对话」。「资料」用条件分支渲染：切走时触发其 `.onDisappear` 取消文件加载并清理临时预览，切回时重新 `.task` 拉最新文件，数据新鲜且实现最简单。

## 详细设计

### 1. 纯函数与可测编排逻辑（先写失败测试）

1. **会话摘要纯函数**：在 `RemoteSessionGrouping` 新增：
   ```swift
   static func previewText(for session: RemoteSession) -> String?
   ```
   - 取 `session.lastPrompt`；将换行、回车、制表符合并为单个空格（`components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")`），再 `trimmingCharacters(in: .whitespacesAndNewlines)`；结果为空则返回 `nil`，否则返回单行文本（保留原文中的 markdown 符号如 `**`，与参考图一致）。
2. **标签枚举**：新增内部枚举 `RemoteProjectDetailTab: String, CaseIterable, Identifiable, Equatable, Sendable`（放 `RemoteSessionListView.swift` 文件级非 private）：
   - `case chat`、`case files`；`var id: String { rawValue }`；`var title: String { self == .chat ? "对话" : "资料" }`。
3. **首条输入编排纯逻辑**：在 `RemoteSessionListView` 新增静态方法（internal，`@MainActor`）：
   ```swift
   @MainActor
   static func runStarterPrompt(
       text: String,
       directory: String,
       createSession: () async -> RemoteSession?,
       onCreatedOpen: (RemoteSession) -> Void,
       selectSession: (String) async -> Void,
       sendPrompt: (String, String) async -> Void,
       onCreateFailed: () -> Void
   ) async -> Bool
   ```
   行为契约（用单测钉死）：
   - `trimmed` 为空或 `directory` 为空 → 直接返回 `false`，六个闭包一律不调用。
   - `await createSession()` 返回 `nil` → 调用一次 `onCreateFailed()`，**不调用** `onCreatedOpen` / `selectSession` / `sendPrompt`，返回 `false`（视图保持 `projectPrompt` 原文不动）。
   - `createSession` 成功返回 `created` → 依次执行 `onCreatedOpen(created)`（同步闭包，视图在此清输入框并 `onOpenSession(created)` push 详情）→ `await selectSession(created.id)` → `await sendPrompt(created.id, trimmed)` → 返回 `true`。`selectSession` 和 `sendPrompt` 永远传 `created.id`，绝不误用旧 `selectedSessionID`；文本传 `trimmed`。
4. **store 集成测试**（`FakeRemoteAPI` + `RemoteMonitorStore`，沿用 `RemoteSessionMoveStoreTests` 的连接桩模式，放新测试文件 `FeralTests/RemoteProjectDetailTests.swift`）：
   - 构造假 API：`createSessionHandler` 返回新会话 `created`（`id: "new-1"`, `projectID: "p1"`, `directory: "/p1"`），`sessionHandler` / `messagesHandler` 模拟新会话详情与历史（`messagesHandler` 可人为延迟一点以模拟 `loadDetail` 在发送附近完成），`promptRequestHandler` 记录收到的 `RemotePromptRequest` 并返回 `RemotePromptReceipt(promptID: request.messageID, userMessageID: nil, status: .running)`。
   - 测试场景 A（正常链路顺序与目标会话）：把上面的编排方法用真实 `store.createSession` / `store.select` / `store.send(to:text:)` 闭包接上跑完，断言：
     - `openSession` 收到 `new-1`；`promptRequestHandler` 收到的 `request.sessionID == "new-1"`、`request.text` 为修剪后的输入文本；`store.selectedSessionID == "new-1"`。
   - 测试场景 B（`loadDetail` 后完成覆盖 `messages` 不丢气泡）：让 `messagesHandler` 在 prompt 请求发出之后才返回空历史（用 `Task.sleep` 或挂起 gate 控制时序，确保 `select` 与详情二次 `select` 交错），最终 `store.messages` 里仍包含该用户文本的消息（证明 `applyOutboxToMessages` 合并生效，UI 不会丢首条气泡）。
     - 注：若受 `alreadyLoadingSame` 影响两次 `select` 并发走同一 load token 导致时序难精确控制，可用更直接的确定性测法：先 `await store.select(created.id)`，调用 `send`（outbox 已落盘），再模拟一次 `await store.select(created.id)` 触发缓存/空历史重载，断言 `store.messages` 仍含首条文本——行为等价且完全确定。
   - 测试场景 C（创建失败不跳详情、不发送）：`createSessionHandler` 抛错，断言 `onCreateFailed` 触发、`promptRequestHandler` 0 次、`onCreatedOpen` 0 次、返回 `false`，且 `store.sessionActionError` 非 nil。

### 2. 项目详情页 `RemoteSessionListView` 布局重构

文件：`Feral/Features/Remote/RemoteSessionListView.swift`。文件底部 `RemoteSessionRow` 保持原样导出（搜索页继续用）。

- **存储属性与状态调整**：
  - 保留 `store`、`project`、`showsCatchUp`（Binding）、`onOpenSession`、`onRepair`、`creatingSession`、`renaming`、`renameText`、`movingSession`、`deleting`、`share`、`toast`、`worktreeDeletion`，显式 `init` 签名不变（`store:project:showsCatchUp:onOpenSession:onRepair:`）。
  - 删除 `browsingFiles`（连同 `$browsingFiles` sheet 和顶部 `📁` 按钮——文件功能已进「资料」标签；第一层 `RemoteProjectListView` 的 `📁` 和 sheet 不动）。
  - 新增 `@State private var selectedTab: RemoteProjectDetailTab = .chat`、`@State private var projectPrompt = ""`、`@State private var isStartingFromPrompt = false`、`@FocusState private var promptFieldFocused: Bool`。
  - 保留 `projectSessions`（按 `groupKey` + 互斥后的 `catchUpActive` 实时过滤）、`supportsUnread`、`catchUpActive`、`resolvedName` 计算逻辑不变。
- **根容器**（替代现在直接把修饰器挂在 `List` 上的写法）：
  ```swift
  VStack(spacing: 0) {
      projectHeader
      tabBar
      Group {
          if selectedTab == .chat {
              chatList
          } else {
              filesTabContent
          }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
  .background(FeralTheme.chatBackground)
  .navigationBarTitleDisplayMode(.inline)
  .navigationTitle("")
  .toolbar(.visible, for: .navigationBar)
  .toolbar { topToolbar }   // 见下
  .safeAreaInset(edge: .bottom, spacing: 0) { starterPromptBar }
  ```
  - 所有会话级 sheet / alert / confirmationDialog（`$worktreeDeletion`、`$movingSession`、`$share`、重命名、删除确认）、`.onChange(of: store.sessionActionError)`、`.chatToast(toast)` 统一挂在这个根 `VStack` 上（与原逻辑一字不差）。
  - 顶部导航栏 `topToolbar`（trailing `ToolbarItemGroup(placement: .topBarTrailing)`）：
    - 左侧由系统自动给返回按钮 `<`（因为 `.navigationTitle("")` 为空，返回键不带冗长文字标题）。
    - `Button`「新会话」：图标 `square.and.pencil`（`creatingSession` 时显示小号 `ProgressView`），action 调现有 `createSession()`（直接建空会话并 `onOpenSession(created)`），`.disabled(store.phase != .connected || project.directory.isEmpty || creatingSession || isStartingFromPrompt)`，`.accessibilityLabel("新会话")`、`.accessibilityIdentifier("remote.projectNewSession")`。
    - 原有 `⋯` `Menu`（`remote.projectSessions.more`）：内容与现在完全一致——非归档且支持未读时 `Catch Up`、`显示归档 / 显示进行中`。
  - `projectHeader`：`HStack(spacing: 14)`：`Image(systemName: "folder")`（`.font(.system(size: 30))`、`.foregroundStyle(.secondary)`）+ `Text(resolvedName)`（`.font(.title.weight(.bold))`、`.foregroundStyle(.primary)`、`.lineLimit(1)`）+ `Spacer(minLength: 0)`；`.padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 12)`，`.accessibilityAddTraits(.isHeader)`。
  - `tabBar`：`HStack(spacing: 12)` + `Spacer(minLength: 0)` 左对齐，内部 `ForEach(RemoteProjectDetailTab.allCases)` 两个平级 `Button`（`.buttonStyle(.plain)`）：
    - label：`Text(tab.title).font(.body.weight(selectedTab == tab ? .semibold : .regular)).foregroundStyle(selectedTab == tab ? .primary : .secondary).padding(.horizontal, 18).padding(.vertical, 8).background { if selectedTab == tab { Capsule().fill(Color.primary.opacity(0.07)).matchedGeometryEffect(id: "projectDetailTab", in: tabNamespace) } }.contentShape(Capsule())`，外加 `.accessibilityAddTraits(selectedTab == tab ? .isSelected : [])` 和 `.accessibilityIdentifier("remote.projectTab.\(tab.rawValue)")`（即 `remote.projectTab.chat` / `remote.projectTab.files`）。
    - 点击用 `withAnimation(.snappy(duration: 0.2)) { selectedTab = tab }`；外层 `.padding(.horizontal, 20).padding(.bottom, 8)`；加 `@Namespace private var tabNamespace`。
- **「对话」标签内容 `chatList`**：
  - 复用现有 `List`（保留顶部 `RemoteConnectionBanner` Section、`projectSessions.isEmpty` 空态 Section 与现有文案、`refreshable { await store.refresh() }`、`.listStyle(.plain)`、`.listSectionSpacing(0)`、`.scrollContentBackground(.hidden)`）。
  - 会话行改用新的私有视图构建器 `sessionPreviewRow(for:)`（不动全局 `RemoteSessionRow`），外观贴近参考图：
    ```swift
    Button { onOpenSession(session) } label: {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(session.displayTitle)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let preview = RemoteSessionGrouping.previewText(for: session) {
                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            // 只保留轻量状态提示：工作中 ProgressView，否则未读蓝点（归档态不显示）
            if !store.showsArchived && store.activeSessionIDs.contains(session.id) {
                ProgressView().controlSize(.small)
            } else if !store.showsArchived && supportsUnread && session.isUnread {
                Circle().fill(.blue).frame(width: 6, height: 6)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .contextMenu { menu(for: session) }   // 原封不动保留全部菜单项
    .swipeActions(edge: .trailing, allowsFullSwipe: false) { ... 原样保留删除按钮 ... }
    ```
  - OpenCode 会话 `previewText` 为 `nil` 时自然只渲染一行标题（不硬塞目录副标题）；保留 `.contextMenu` 与左滑删除后，置顶/重命名/归档/转移/Fork/分享/导出/删除一个都不少。
- **「资料」标签内容 `filesTabContent`**：
  - `project.directory` 非空时：内嵌 `RemoteFileTreeView(store: store, directory: project.directory, mode: .browse, embeddedInTab: true)`，外加 `.id(project.directory)`（目录变化时重建 `model`）。
  - `project.directory` 为空时：显示 `ContentUnavailableView("没有项目目录", systemImage: "folder", description: Text("当前项目缺少可用目录，无法浏览文件。"))`。
  - 外层不再包 `NavigationStack`（复用当前 `NavigationStack` 但不设自己的 navigationTitle，见第 3 节）。

### 3. `RemoteFileTreeView` 增加 `embeddedInTab` 模式

文件：`Feral/Features/Remote/RemoteFileTreeView.swift`（纯向后兼容扩展，默认行为零变化）。

- 新增 `let embeddedInTab: Bool`（`var` 均可，与现有风格一致写 `var embeddedInTab: Bool` 或 `let`），显式 `init` 末尾追加参数 `embeddedInTab: Bool = false` 并赋值（`_model` 初始化逻辑不变）。
- 把 `body` 里的 `List { ... }`（含空态、截断提示、错误重试 Section）及 `.listStyle(.plain)`、`.overlay { loading }`、`.task { await model.load() }`、`.refreshable`、`.onDisappear`、`.onChange(of: quickLookURL)` 抽成 `private var fileList: some View`；把 `.confirmationDialog`、两个 `.sheet`、`.quickLookPreview` 保持挂在最外层容器上（两种模式共享）。
- `body` 改为：
  ```swift
  Group {
      if embeddedInTab {
          fileList
      } else {
          fileList
              .navigationTitle("全部文件 (\(model.fileCount))")
              .navigationBarTitleDisplayMode(.inline)
              .toolbar { fileToolbar }
      }
  }
  // confirmationDialog / sheets / quickLookPreview 挂在 Group 外
  ```
- 现有 `.toolbar { ... }` 的内容原样搬进 `@ToolbarContentBuilder private var fileToolbar: some ToolbarContent`（供非嵌入模式原样使用），并把「显示隐藏/忽略文件」的 `Binding<Bool>` 提成 `private var hiddenFilesBinding: Binding<Bool>`，让 toolbar 的 `Toggle` 和嵌入模式的图标按钮共用同一个 Binding 与 set 逻辑（DRY，不复制 `setShowsHiddenAndIgnored` 调用代码）。
- 嵌入模式（`embeddedInTab == true`）在 `fileList` 的 `List` 最顶部多一个 `Section` 工具行（仅嵌入模式显示，非嵌入模式 `List` 首行仍是第一个文件行，绝不改变原 sheet 内容）：
  - `HStack(spacing: 12)`：左侧 `Text("全部文件 (\(model.fileCount))").font(.subheadline).foregroundStyle(.secondary)` + `Spacer(minLength: 8)` + 隐藏文件开关按钮（`Image(systemName: showsHiddenAndIgnored ? "eye" : "eye.slash")`，写同一个 `hiddenFilesBinding.wrappedValue.toggle()`，44×44 点击区，`.accessibilityLabel` 与现有 toolbar 相同）+ 当 `mode == .browse && store.supportsRawDownload` 时显示「下载全部」按钮（复用 `requestDownloadAll()` 与 `isDownloadingAll`/`ProgressView`、`.disabled(model.fileCount == 0 || isDownloadingAll)`、`.accessibilityLabel("下载全部文件")`）。
  - 样式保持 `.listRowInsets` 紧凑（左右 16pt），`List` 背景默认（与项目页一致用 `.scrollContentBackground(.hidden)` 与否均可，非嵌入模式保持原样；嵌入模式外层背景已是 `chatBackground`，给 `fileList` 保留原 `.scrollContentBackground` 默认或加 `.scrollContentBackground(.hidden)` 让两张标签背景统一——选嵌入时加 `.scrollContentBackground(.hidden)`，非嵌入不加，避免改动原 sheet 外观）。

### 4. 底部首条输入框 `starterPromptBar`（B 方案，用户已选定）

- 形态（两个标签下都常驻显示）：
  - 外层 `.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10).background(.bar)`（或透明底直接放玻璃胶囊——选与现底部条一致的 `.background(.bar)` 更稳，键盘弹出时不会被列表内容穿透）。
  - 胶囊主体：`HStack(spacing: 10)`：左侧 `TextField` + 右侧发送按钮。
    - `TextField("在「\(resolvedName)」中开始对话…", text: $projectPrompt, axis: .vertical)`：`.lineLimit(1...4)`（多行最多 4 行，超高内滚），`.textFieldStyle(.plain)`，`.focused($promptFieldFocused)`，`.onSubmit { sendStarterPrompt() }`（若系统对多行 axis 的 Return 默认换行，保留点击右侧发送键为主；不回车强发以防换行意外），`.disabled(isStartingFromPrompt || store.phase != .connected)`，`.accessibilityIdentifier("remote.projectStarterField")`。
    - 右侧发送 `Button { sendStarterPrompt() }`：label `Image(systemName: "arrow.up.circle.fill").font(.system(size: 28))`（`isStartingFromPrompt` 时换小号 `ProgressView`），`.disabled(!canSendStarterPrompt)`，`.accessibilityLabel("发送并开始对话")`，`.accessibilityIdentifier("remote.projectStarterSend")`。
    - 胶囊修饰器：`.padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 6).frame(minHeight: 48)` + `.glassSurface(in: Capsule(), interactive: true)`（与现有胶囊玻璃风格一致）。
  - `canSendStarterPrompt: Bool`（计算属性）：`!projectPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isStartingFromPrompt && store.phase == .connected && !project.directory.isEmpty`（空文本/未连接/发送中禁用，发空消息或重复点击在视图层直接挡住）。
- `sendStarterPrompt()` 视图方法：
  1. 守卫 `canSendStarterPrompt`。
  2. 取 `let text = projectPrompt`；Kimi 长文本预检：`if store.supportsKimiInteractions, let limitMessage = KimiLongTextPolicy.overLimitMessage(for: text, gates: store.kimiGates) { toast.show(limitMessage); return }`（**不建会话、不清输入框**）。
  3. `isStartingFromPrompt = true`；`promptFieldFocused = false`（收起键盘）。
  4. 启动**非视图 `.task` 生命周期绑定**的 `_Concurrency.Task { @MainActor in ... }`（保证推入详情后不被取消），调用第 1 节的 `Self.runStarterPrompt`：
     - `createSession`: `{ await store.createSession(directory: project.directory) }`（store 内部已自动沿用最近模型）
     - `onCreatedOpen`: `{ created in projectPrompt = ""; onOpenSession(created) }`（清输入框 + 推入详情，栈为 `[.project, .session(created)]`，详情返回回到项目详情页）
     - `selectSession`: `{ await store.select($0) }`
     - `sendPrompt`: `{ sid, t in await store.send(to: sid, text: t) }`
     - `onCreateFailed`: `{ toast.show(store.sessionActionError ?? "创建会话失败") }`（失败时 `projectPrompt` 未清空，文字保留）
     结束后 `isStartingFromPrompt = false`。
  - 发送失败（网络等）：会话已创建且已推入详情，消息已在本地 outbox 持久化，详情页现有的 `sendError` 横幅与重试机制接管展示，不额外弹误导性「创建失败」toast（create 失败与 send 失败严格分开）。

## 改动文件与测试

- 修改源码：
  - `Feral/Core/Remote/RemoteSessionGrouping.swift`：新增 `previewText(for:)`（其余不动）。
  - `Feral/Features/Remote/RemoteFileTreeView.swift`：新增 `embeddedInTab`（默认 `false`），拆出 `fileList` / `fileToolbar` / `hiddenFilesBinding`，嵌入模式顶部工具行；默认行为零改动。
  - `Feral/Features/Remote/RemoteSessionListView.swift`：改为「项目头 + 对话/资料标签 + 底部首条输入框」布局；保留全部会话菜单/删除/sheet/worktree 逻辑；新增 `RemoteProjectDetailTab`、`previewText` 行样式、`starterPromptBar`、`runStarterPrompt` 静态编排；去掉旧底部单胶囊 `bottomCreateBar` 和第二层 `browsingFiles` sheet（新建空会话入口移到顶栏 `square.and.pencil`）。
- 测试（新增 `FeralTests/RemoteProjectDetailTests.swift`，不新增视图假测试）：
  - `previewText` 纯函数：正常摘要、`nil`、纯空白、`nil` 边界、多行/制表符折叠成单空格。
  - `runStarterPrompt` 闭包单测：成功链路调用顺序 `create → open(created) → select(created.id) → send(created.id, trimmedText)` 与参数精确；create 返回 nil 只触发 `onCreateFailed` 不 open/select/send；空文本或空目录全部短路。
  - `FakeRemoteAPI` + `RemoteMonitorStore` 集成测试：走真实 `createSession`/`select`/`send(to:)` 后 `promptRequestHandler` 收到正确 `sessionID` 与文本；模拟后续 `select` 重载空/部分历史后 `store.messages` 仍保留首条用户消息（outbox 合并）；create 失败时 `sessionActionError` 非空且不发 prompt。
  - `RemoteFileTreeView` 非嵌入调用点编译回归：现有 `RemoteSessionView` 的 `📁` sheet 与第一层 `RemoteProjectListView` 的 `📁` sheet、附件选择 `mode: .pick` 调用点均不传 `embeddedInTab`，靠默认参数原样编译。
  - 回归验证：
    - `make generate` 后 `xcodebuild test`（`iPhone 17` 模拟器，`set -o pipefail`，禁止 `|| true`）跑：`RemoteProjectDetailTests`、`RemoteProjectEntriesTests`、`RemoteSessionGroupingTests`、`RemoteNavigationLifecycleTests`、`RemoteFileTreeTests`（及文件相关 store 测试）、`RemoteProjectFlowTests`，再加全量 `FeralTests` 与 `ComputerOnlyHomeUITests`，全部通过且新增/修改代码零新 warning。
    - 模拟器手动走查（有连接电脑环境时）：默认「对话」标签与两行摘要行；切「资料」标签文件树正常加载/预览/显示隐藏切换、页面导航栏标题与返回键不被改、底部输入框仍在；底部输入文字发送 → 立即进详情且首条气泡/回复出现 → 返回仍在该项目详情页；顶栏 `square.and.pencil` 一键建空会话；Kimi 与 OpenCode 两端行为符合预期。

## 留给实现者的小决定

- 标签切换选中底色透明度在 `0.06`–`0.08` 之间微调以贴近参考图；`matchedGeometryEffect` 滑动动画沿用现有 `ComputerProviderSegmentedControl` 模式。
- `runStarterPrompt` 的闭包参数名在不改变外部语义与调用标签的前提下保持与本文一致，测试直接调用该静态方法。
