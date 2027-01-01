# 会话列表改为两层（项目列表 → 项目内会话列表）设计

- 日期：2027-01-01
- 状态：待批准
- 范围：Computer 模式首页会话导航（第一层项目列表、第二层指定项目会话列表、相关路由与分组纯函数）

## 意图与目标

现在 Computer 首页把所有项目的会话按项目分组合并在一页里，项目多、会话多时单屏信息混杂。改成两层导航：进来先看**项目列表**，点某个项目进入**该项目的会话列表**，再点会话进入现有的会话详情页。

链路：`项目列表（第一层） → 项目会话列表（第二层） → 会话详情（现有 RemoteSessionView，不改内部）`。

- 第一层：所有已注册项目都可见（方案 A，用户已拍板），包含 0 会话项目；不属于任何已注册项目的会话按现有兜底键各归为一个分组项。
- 第二层：只显示当前项目的会话，去掉分组头、折叠与吸顶 header；保留现有会话行的全部交互（点按打开、左滑删除、长按菜单、重命名、归档、转移项目、Fork、分享/导出、未读/置顶/静音等）和 worktree 删除确认。
- 保留底部常驻创建入口、连接横幅、下拉刷新、深链直达与全局搜索跳会话；切换电脑或 provider 仍然清空导航栈回第一层。

## 非目标

- 不改 `RemoteSessionView` 会话详情内部布局与功能，不改 `RemoteMonitorStore` 的接口、缓存或 API 协议。
- 不做跨项目合并会话列表页，不在第一层提供「全部会话」虚拟项（全局找会话继续走顶栏搜索）。
- 不改 `RemoteProjectPickerPanel`、`RemoteProjectCreateForm` 内部逻辑（仍复用；`RemoteProjectCreateForm` 创建后回调 `RemoteSession` 的行为不变）。
- 不改项目/会话在 `store` 层的排序来源；不改 worktree 会话归属规则（继续按 `groupKey` 即 `projectID` 归组）。
- 不做跨启动记忆「上次停留的项目」：冷启动永远从第一层项目列表开始（与现在冷启动落在列表根页一致）。

## 反目标（不能做成这样）

- 进入第二层就断开重连、丢失实时刷新，或返回第一层时触发重连。
- 扫码深链（`consumePendingDeepLinkIfNeeded`）或顶栏搜索跳会话失效、返回后卡白屏或栈错乱。
- 在第二层归档/重命名/转移/删除会话后，返回时列表或第一层项目计数不更新。
- 嵌套按钮导致项目行点按与「置顶 / 浏览文件」按钮手势冲突。

## 约束与现状事实

- `HomeView` 的自定义顶栏 `rootTopBar`（`remote.search`、`home.provider.segmented`、`home.more`）在 `computer.path.isEmpty` 时显示；第一层位于栈底（`path` 为空），因此这些现有 UI 测试（`ComputerOnlyHomeUITests`）不受影响。
- `RemoteComputerRootView` 根视图 `.toolbar(.hidden, for: .navigationBar)` 只隐藏栈底根页导航栏；推入的第二层、第三层用系统导航栏（与现有 `RemoteSessionView` 一致，`.navigationBarTitleDisplayMode(.inline)` + `.toolbar`）。
- 连接/激活 `.task(id: ActivationKey)` 挂在 `ComputerRootView` 的 `NavigationStack` 上，不在列表页上；新增一层 push 不会触发重连。须保持这一结构，并补测试覆盖「push 项目页、再 push 会话页、再 pop 回项目页/根页都不重连」。
- 项目与会话的归属键沿用现有规则：`groupKey(session) = session.projectID.isEmpty ? session.directory : session.projectID`；已注册项目匹配 `project.id == groupKey(session)`（Kimi `project.id = workspace.id`，OpenCode 为 `/api/project` 的 `id`）。
- Kimi 能力为 `readReceipts: false, localUnread: true`。`HomeView` 菜单目前用 `store.capabilities.readReceipts` 门控 Catch Up，导致 Kimi 下不显示 Catch Up，而列表过滤用的是 `readReceipts || localUnread`。本次顺带把 `HomeView` 与第二层菜单的 Catch Up 显示条件统一为 `readReceipts || localUnread`（与 README 和列表过滤一致）。
- 新 Swift 文件放进 `Feral/` 或 `FeralTests/` 对应目录后，Makefile 的 `generate` 会按文件清单自动重跑 `xcodegen`，无需手改 `project.yml`。

## 方案取舍

### 第一层收录范围（已选定 A）

| 方案 | 取舍 | 结论 |
|---|---|---|
| **A：全部已注册项目（含 0 会话）+ 未归属会话兜底分组** | 项目列表稳定、空项目可点进去直接建会话；「不使用项目」或未知 `projectID` 的会话不丢失 | **用户选定** |
| B：只列当前有会话的分组 | 更短，但已注册空项目不可见，和现状「从会话反推分组」无本质差别 | 放弃 |

### 导航栈类型（实现方案，我的选择）

| 方案 | 取舍 | 结论 |
|---|---|---|
| **`[ComputerRoute]` 强类型枚举数组**（`case project(RemoteProjectRoute)`、`case session(RemoteSession)`） | 改动集中在 `ComputerHomeModel.path`、`ComputerRootView`、`HomeView` 和少量测试；类型安全，编译器兜底所有 `path.append` 点 | **采用** |
| `NavigationPath` 类型擦除栈 | 可用多个 `navigationDestination(for:)`，但丢失静态类型、测试断言麻烦 | 放弃 |
| 保持 `[RemoteSession]` 不变，另用布尔/`selectedProject` 状态切第二层 | 返回手势、深链、跨项目 push 都要手工同步两份状态，极易出 bug | 放弃 |

## 详细设计

### 1. 路由与导航状态（`ComputerRoute`、`ComputerHomeModel`、`ComputerRootView`、`HomeView`）

- 新增（可放在 `Feral/Core/Remote/ComputerRoute.swift` 或并入 `RemoteSessionPath.swift`）：
  ```swift
  nonisolated struct RemoteProjectRoute: Hashable, Identifiable, Sendable {
      let id: String        // groupKey：已注册项目为 project.id，兜底组为 groupKey
      let name: String      // 进入时的展示名（导航标题）
      let directory: String // 该项目用于新建会话/浏览文件的目录
  }

  nonisolated enum ComputerRoute: Hashable, Sendable {
      case project(RemoteProjectRoute)
      case session(RemoteSession)
  }
  ```
  第二层不从路由里取会话快照，只用 `id` 作为 `groupKey` 实时过滤 `store` 的会话；标题优先取 `store.projects` 里同 `id` 项目的最新 `displayName`，取不到再用路由里的 `name`（项目重命名后标题也能更新）。
- `ComputerHomeModel.path` 改为 `var path: [ComputerRoute] = []`。`selectProvider` / `select` / `remove` 里现有的 `path = []` 不变，切电脑/provider 仍回第一层。
- `HomeView`：
  - `if computer.path.isEmpty { rootTopBar }` 不变。
  - 全局搜索 `RemoteSessionSearchPanel` 选中会话改为 `computer.path.append(.session(session))`；在第一层发起搜索时栈为 `[.session]`，从会话详情返回即回第一层项目列表。
  - `computerMoreItems` 的 Catch Up 门控改为 `store.capabilities.readReceipts || store.capabilities.localUnread`，文案/图标不变。
- `ComputerRootView`：
  - `@Binding var path: [ComputerRoute]`，`NavigationStack(path: $path)` 内用单个 `.navigationDestination(for: ComputerRoute.self)` 分发：
    - `.project(let route)` → 第二层 `RemoteSessionListView(store: sessionScope..., group: route, ...)`（见第 3 节），`onOpenSession` 执行 `path.append(.session(session))`。
    - `.session(let session)` → 现有 `RemoteSessionView`；`onSessionCreated` 调改造后的 `RemoteSessionPath.replacingCurrent(in:with:)`，把路径中最后一个 `id == currentID` 的 `.session` 原位替换为 `.session(created)`（找不到则 `append(.session(created))`），保持 Fork/原地重建会话时返回行为不变。
  - 第一层 `RemoteComputerRootView` 内部渲染新的 `RemoteProjectListView`，向外提供 `onOpenSession`（供第一层底部「新会话」弹层/新建项目表单/深链成功后 `path.append(.session(session))`）与 `onOpenProject`（供项目行点按 `path.append(.project(route))`；若项目行直接用 `NavigationLink(value: ComputerRoute.project(route))` 也可，二选一由实现定，推荐回调闭包与现有 `onOpenSession` 风格一致）。根页保留 `.accessibilityIdentifier("remote.home")`、`.accessibilityHidden(!isActive)`、隐藏根导航栏。
  - `NavigationStack` 上现有的激活 `.task` 原样保留。
- `RemoteSessionPath`：`replacingCurrent` 改为处理 `[ComputerRoute]`（匹配 `.session` 且 `session.id == currentID` 的最后下标），或新增同名重载供 `ComputerRootView` 调用；更新 `RemoteSessionPathTests`。

### 2. 第一层：项目列表（新文件 `Feral/Features/Remote/RemoteProjectListView.swift`）

- 数据源与纯函数：在 `RemoteSessionGrouping` 中保留现有 `groups(sessions:projects:pinnedProjects:)` 不动（保护现有 `RemoteSessionGroupingTests`、`RemoteSessionMoveTests` 的顺序与语义断言），新增：
  - `static func groupKey(for session: RemoteSession) -> String`（`projectID` 非空取 `projectID`，否则取 `directory`），`groups` 与新函数共用这一键规则。
  - `static func projectEntries(sessions: [RemoteSession], projects: [RemoteProject], pinnedProjects: Set<String>, includeEmptyProjects: Bool) -> [RemoteSessionProjectGroup]`：
    1. 先按 `groupKey` 把 `sessions` 分桶（桶内保持传入顺序）。
    2. 按 `projects` 的服务器原始顺序为每个项目生成 `RemoteSessionProjectGroup(id: project.id, name: project.displayName, directory: project.directory, sessions: buckets[project.id] ?? [])`；当 `includeEmptyProjects == false` 时跳过 `sessions.isEmpty` 的项目。
    3. 把不属于任何 `project.id` 的桶按在 `sessions` 中首次出现的顺序追加为兜底组（`id = key`、`directory = 该桶首个 session.directory`、`name = 目录最后一段（空则目录全路径）`，与现有 `fallbackName` 一致）；当 `includeEmptyProjects == false` 时这些桶本来就有会话。
    4. 最后做一次稳定排序：置顶项目（`pinnedProjects.contains(group.id)`）整体排在非置顶前，同置顶状态内保持上述基础顺序（与现有 `groups` 置顶规则一致）。
- 三种模式下调入参数：
  - 普通模式（`!store.showsArchived` 且 Catch Up 未生效）：`sessions = store.sessions`，`includeEmptyProjects = true` → 全部已注册项目（含 0 会话）+ 全部兜底会话组。
  - Catch Up 生效（`showsCatchUp && (readReceipts || localUnread)`）：`sessions = store.sessions.filter { $0.isUnread || store.attentionSessionIDs.contains($0.id) }`，`includeEmptyProjects = false` → 只显示有匹配会话的项目/兜底组。
  - 归档模式（`store.showsArchived`）：`sessions = store.archivedSessions`，`includeEmptyProjects = false` → 只显示有归档会话的项目/兜底组。
- 页面结构：
  - `List` + `.listStyle(.plain)`，顶部 `store.presentedBannerPhase` 连接横幅 Section（同现有），顶部 `safeAreaInset` 留白 `ChatTopBarMetrics.height` 避让 `HomeView.rootTopBar`，背景 `FeralTheme.chatBackground`，`.refreshable { await store.refresh() }`。
  - 每行布局（避免嵌套按钮）：用 `HStack` + 左侧主区域 `onTapGesture`（`contentShape(Rectangle())`、最小高 56pt、`.accessibilityAddTraits(.isButton)`）触发 `onOpenProject`；右侧放独立 44×44 按钮。
    - 左侧内容：`folder` 图标（secondary）+ 项目名（`.headline` 或 `.body` medium，单行截断）+ 右侧 chevron 由尾部或左侧副标题区呈现；副标题显示会话数（`"\(group.sessions.count) 个会话"`），普通非归档模式下若未读数 > 0 追加「· N 未读」、运行中数（`activeSessionIDs` 命中）> 0 追加「· N 运行中」（Catch Up 模式下计数就是匹配会话数，同样附加未读/运行摘要即可，简单清晰）。
    - 右侧按钮：`📁` 浏览文件（`directory` 非空时显示，点击弹现有 `RemoteFileTreeView` `.browse` sheet，带 `CloseButton`；未连接时禁用）和 `pin` / `pin.fill` 置顶切换（`store.toggleProjectPin(group.id)`，44×44，label 与现有一致「置顶 X / 取消置顶 X」）。
    - 长按 context menu（可选轻量补充）：置顶/取消置顶、浏览文件；不塞会话级操作。
    - 行标识：`accessibilityIdentifier("remote.project.\(group.id)")` 设在主按钮/行容器上，置顶与浏览文件按钮各自的 `accessibilityLabel` 沿用现有「置顶 …」「浏览 … 的文件」。
  - 空态：
    - 普通模式下，只有「一个已注册项目都没有、且没有任何兜底会话」时显示 `ContentUnavailableView`：未连接显示「还没有加载到项目」（描述提示检查连接），已连接显示「这台电脑还没有项目」（描述「点下方「新建项目」或「新会话」开始」）。
    - Catch Up / 归档模式下无条目：显示「没有待跟进的会话」/「没有已归档的会话」（或沿用「没有匹配的会话」文案），副文案提示可在 `⋯` 菜单关闭筛选。
  - 底部 `safeAreaInset(edge: .bottom)`：原样保留现有「新会话 / 新建项目」双胶囊条（`remote.listNewSession`、`remote.listNewProject`）。
    - 「新会话」弹 `RemoteProjectPickerPanel`（`projects` 用 `RemoteProjectOrdering.ordered`），创建成功调 `onOpenSession(created)` → `path.append(.session(created))`，返回回第一层。
    - 「新建项目」弹 `RemoteProjectCreateForm` sheet，创建成功关闭 sheet 并 `onOpenSession(created)`（栈为 `[.session(created)]`，返回回第一层；新注册项目也已 `loadProjects()` 或可在创建回调里 `Task { await store.loadProjects() }` 确保回到第一层时新项目立即在列）。
    - 两个按钮均在 `store.phase != .connected` 时禁用（与现状一致）。创建失败 toast 复用 `ChatToastModel` + `.chatToast(toast)` + `.onChange(of: store.sessionActionError)`。
  - 深链：把现有 `.task(id: store.phase)` 的 `consumePendingDeepLinkIfNeeded()` 从会话列表移到第一层 `RemoteProjectListView`（栈底根视图，进入 App 即存在）。成功后 `onOpenSession(session)` 推入 `.session`（栈 `[.session]`，返回回第一层项目列表）。另外 `.task` 中若 `store.phase == .connected && store.projects.isEmpty` 则 `await store.loadProjects()` 兜底（`ComputerRootView` 激活任务已会调一次）。

### 3. 第二层：指定项目的会话列表（改造 `Feral/Features/Remote/RemoteSessionListView.swift`）

- 职责收窄为「单个项目组下的会话列表」：初始化接收 `let group: RemoteProjectRoute`（或等价小组结构），保留 `store`、`onOpenSession`、`onRepair`、`@Binding showsCatchUp`。
- 会话过滤（纯计算属性，实时响应 `store` 变化）：
  ```swift
  private var projectSessions: [RemoteSession] {
      let source = store.showsArchived ? store.archivedSessions : store.sessions
      var result = source.filter { RemoteSessionGrouping.groupKey(for: $0) == group.id }
      if showsCatchUp && supportsUnread {
          result = result.filter { $0.isUnread || store.attentionSessionIDs.contains($0.id) }
      }
      return result
  }
  ```
  - 效果：转移会话到别的项目后它立刻从本页消失、第一层对应项目计数同步变化；某项目最后一条会话被删除/归档后本页留在原地显示空态（不强制 pop）。
- 列表 UI：
  - 平铺 `ForEach(projectSessions)`，复用现有 `RemoteSessionRow`（`showsProjectName` 默认 false；Kimi worktree 会话可在标题下显示分支或 worktree 目录尾段——若实现成本低，当 `session.worktreePath` 非空且不同于 `group.directory` 时传 `showsProjectName = true` 或显示分支，非必须，默认保持现有行样式即可）。
  - 行包装 `Button { onOpenSession(session) }`、`.contextMenu { menu(for: session) }`、trailing swipe「删除」、全部 sheet/alert/confirmationDialog（重命名、删除确认、worktree 删除检查、`RemoteMoveSessionSheet`、分享/导出、toast）整体保留不变。
  - 删除 `Section` 分组头、`PinnedAwareHeader`、`collapsedProjects`、`toggle(_:)`、`listTopInset`、`coordinateSpace` 滚动几何追踪（这些只服务旧的吸顶分组头）。连接横幅 Section 保留在列表顶部（`RemoteConnectionBanner`）。
  - 空态 `ContentUnavailableView`：按当前状态区分文案——归档模式「该项目没有已归档的会话」、Catch Up「该项目没有待跟进的会话」、普通已连接「这个项目还没有会话」（描述「点下方「新会话」开始」）、未连接「还没有加载到会话」。`listRowBackground(Color.clear)`，空态下底部「新会话」条依然可见。
  - 去掉 `safeAreaInset(edge: .top)` 的 `ChatTopBarMetrics.height` 留白（第二层使用系统导航栏，系统已处理 inset）。
- 导航栏与底部条：
  - `.navigationTitle(resolvedProjectName)` + `.navigationBarTitleDisplayMode(.inline)` + `.toolbar`（不隐藏导航栏）：
    - 左侧由系统提供返回按钮（返回第一层项目列表）。
    - 右侧 `ToolbarItemGroup(placement: .topBarTrailing)`：
      - `📁` 浏览项目文件按钮（`group.directory` 非空时显示；未连接禁用；打开现有 `.browse` sheet，逻辑可放第二层或复用小组件），accessibilityLabel `"浏览 \(resolvedProjectName) 的文件"`。
      - `⋯` `Menu`（label `ellipsis`，accessibilityLabel `"更多"`，identifier `"remote.projectSessions.more"`）：
        - Catch Up 开关：`store.capabilities.readReceipts || store.capabilities.localUnread` 时显示，绑定 `showsCatchUp`，文案/图标与 `HomeView` 一致（`Catch Up`、`bell.fill` / `bell`）。
        - 归档切换：`Button(store.showsArchived ? "显示进行中" : "显示归档") { Task { await store.setShowsArchived(!store.showsArchived) } }`。
  - 底部 `safeAreaInset(edge: .bottom)` 常驻单个等宽玻璃胶囊「新会话」（样式复用现有 `createButtonLabel(title:systemImage:)` 与 bar 背景内边距，identifier `"remote.projectNewSession"`，label「新会话」）：
    - 点击直接 `store.createSession(directory: group.directory)`（带 `creating` 防重入与 `ProgressView`，`store.phase == .connected && !group.directory.isEmpty` 才可点），成功后 `onOpenSession(created)` → 栈变为 `[.project, .session(created)]`，从详情返回回到该项目会话列表；失败 toast 显示 `sessionActionError`。
    - 不再弹 `RemoteProjectPickerPanel`（项目已确定）。若以后还想在第二层跨项目建会话，可用顶部搜索/返回第一层，本次不做。
- `RemoteComputerView.swift`：`RemoteComputerRootView` 改为承载第一层 `RemoteProjectListView`，属性加 `onOpenProject: (RemoteProjectRoute) -> Void`（或内部用回调由 `ComputerRootView` 传入），其余签名/样式保持。

### 4. 会话转移边界（OpenCode「转移到项目…」）

- `RemoteMoveSessionSheet` 现在列出 `store.projects` 排除当前项目的候选。在第二层执行转移后，该会话 `projectID/directory` 更新，`projectSessions` 自动把它从当前项目过滤掉，toast「已转移到「…」」照常显示，停留本页不自动返回。
- 若转移后原项目会话数为 0，该已注册项目在第一层普通模式下仍保留（方案 A），计数变为 0；若是兜底组（非已注册项目），返回第一层后该兜底组自然消失（符合方案 A：兜底组只为真实存在的未归属会话生成）。

## 改动文件与测试

- 新增/修改源码：
  - `Feral/Core/Remote/RemoteSessionPath.swift`（或新增 `ComputerRoute.swift`）：`RemoteProjectRoute`、`ComputerRoute`、`RemoteSessionPath.replacingCurrent` 支持 `[ComputerRoute]`。
  - `Feral/Core/Remote/RemoteSessionGrouping.swift`：暴露 `groupKey(for:)`，新增 `projectEntries(...)`；`groups(...)` 行为不变。
  - `Feral/Features/Home/ComputerHomeModel.swift`：`path: [ComputerRoute]`。
  - `Feral/App/HomeView.swift`：搜索跳转 append `.session`，Catch Up 门控支持 `localUnread`。
  - `Feral/Features/Remote/ComputerRootView.swift`：`NavigationStack(path:)` 按 `ComputerRoute` 分发 `.project` / `.session`；接线 `onOpenProject` / `onOpenSession`。
  - `Feral/Features/Remote/RemoteComputerView.swift`：根页改为第一层 `RemoteProjectListView`。
  - `Feral/Features/Remote/RemoteProjectListView.swift`（新增）：第一层项目列表、项目行、置顶/浏览文件、底部双按钮与弹层、深链 task、空态与横幅。
  - `Feral/Features/Remote/RemoteSessionListView.swift`：改为第二层单项目会话列表（去掉分组头/折叠/吸顶，加系统导航栏 toolbar 和项目内「新会话」直建底部条）；`RemoteSessionRow` 保持可复用。
- 单元测试（`FeralTests/`）：
  - 新增 `RemoteProjectEntriesTests`（或在 `RemoteSessionGroupingTests` 加 Suite，不动旧用例）覆盖：
    - 0 会话已注册项目包含在内、名与目录取 `project`；未归属会话生成兜底组且 `projectID` 为空时用 `directory` 作 key。
    - 归属键优先 `projectID`、空则 `directory`；worktree 目录不同但同 `projectID` 的会话归到同一项目。
    - 置顶组在前、多个置顶与未置顶保持基础顺序（已注册按服务器顺序、兜底按首次出现顺序）。
    - `includeEmptyProjects = false` 时剔除 0 匹配会话的项目（对应 Catch Up / 归档）。
  - 更新 `RemoteSessionPathTests` 适配 `[ComputerRoute]`（替换最后一个匹配 session、找不到时追加 `.session`、项目路由元素不被误替换）。
  - 更新 `RemoteNavigationLifecycleTests`：`PathBox.path` 改 `[ComputerRoute]`；新增/调整断言：push `.project` → push `.session` → pop 回 `.project` → pop 回 `[]` 全程 `store.phase == .connected` 且 `api.infoCalls` 不增加；同时 `RemoteComputerRootView` 初始化签名变化处同步修正。
  - 跑相关现有测试不回归：`RemoteSessionGroupingTests`、`RemoteSessionMoveTests`、`RemoteProjectFlowTests`、`RemoteProjectPickerContentTests`、`RemoteProjectOrderingTests`、`RemoteSessionManagementTests`、ComputerHomeModel 相关测试。
- UI / 构建验证：
  - `make build`（或 `xcodebuild build` 目标 `iPhone 17` 模拟器）编译通过（新增文件触发 `make generate`）。
  - `ComputerOnlyHomeUITests` 4 个用例通过（第一层顶栏 `remote.search`、`home.more`、`home.provider.segmented` 不变）。
  - 手动/模拟器走查：第一层含 0 会话项目与置顶排序；点项目进第二层标题/返回/📁/⋯（Catch Up、归档）/底部项目内直建新会话并跳转详情；会话转移后从当前项目消失；深链与全局搜索跳详情后返回第一层；切 provider/电脑清空回第一层。

## 留给实现者的小决定

- 项目行主区域用 `Button` 样式还是 `HStack + onTapGesture`（以不吞右侧 44×44 按钮、支持 `.plain` 列表样式与 accessibility 为准）。
- `RemoteProjectRoute` / `ComputerRoute` 放在新文件还是并入 `RemoteSessionPath.swift`（需确保 XcodeGen 收录）。
- 第二层 worktree 会话是否额外显示分支副标题（默认不加，保持 `RemoteSessionRow` 现状）。
