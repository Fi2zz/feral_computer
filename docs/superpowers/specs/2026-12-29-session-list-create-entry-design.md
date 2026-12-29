# 会话列表页底部「新会话 / 新建项目」入口设计

- 日期：2026-12-29
- 状态：已批准
- 范围：Computer 会话列表页（`RemoteSessionListView`）底部操作区

## 意图与目标

在会话列表页给用户一个顺手、常驻的入口，既能「在已有项目（或不使用项目）下创建新会话」，也能「新建项目」。底部没有 Tab 栏或输入框，空间空置且处于拇指热区，放底部不挤顶栏的搜索、`Opencode | Kimi Code` 分段胶囊（保持居中）和 `⋯` 菜单。

- 在 `RemoteSessionListView` 的 `List` 底部加常驻毛玻璃安全区条（`.safeAreaInset(edge: .bottom, spacing: 0)`），自动给列表内容留出底部 inset，不遮挡最后一行会话。
- 条内放两颗等宽液态玻璃胶囊按钮（高 44pt、`glassSurface(in: Capsule(), interactive: true)`、间距 12pt、左右 16pt 边距、上下 10pt、`.background(.bar)`）：
  - 左：`square.and.pencil` + 「新会话」。点击在按钮上方弹出详情页同款 `RemoteProjectPickerPanel`（popover，`.presentationCompactAdaptation(.popover)`）：选已有项目直接建会话；面板底部已有「新建项目」和「不使用项目」。创建成功后关闭弹层并调 `onOpenSession(created)` 推入详情页。
  - 右：`folder.badge.plus` + 「新建项目」。点击直接弹 `.sheet` 打开 `RemoteProjectCreateForm`（内含 `NavigationStack`、左上 `CloseButton`、`.presentationDetents([.large])`、`.presentationDragIndicator(.visible)`，与 `RemoteProjectPickerPanel` 内弹表单的方式一致），不再经过项目列表。创建成功后关闭 sheet 并调 `onOpenSession(created)`；取消只关闭 sheet。
- 项目列表顺序复用 `RemoteProjectOrdering.ordered(projects: store.projects, pinned: store.pinnedProjectIDs)`（置顶在前），`ComputerRootView` 激活时已调 `store.loadProjects()`，面板内 `projects.isEmpty` 时也会自行加载。
- 两个按钮都在 `store.phase != .connected` 时禁用，靠按钮自身 `accessibilityLabel`（「新会话」「新建项目」）及标识区分：
  - 「新会话」：`.accessibilityIdentifier("remote.listNewSession")`
  - 「新建项目」：`.accessibilityIdentifier("remote.listNewProject")`
- 底部条挂在 `List` 上、放在 `visibleSessions.isEmpty` 分支之外：普通列表、Catch Up 筛选、归档视图、空会话列表下都常驻可见；从归档视图创建成功后直接打开新会话详情，不强改归档筛选状态。

## 非目标

- 不改 `HomeView` 顶栏（搜索、provider 分段、`⋯` 菜单内容均不动），不往 `⋯` 塞新建入口。
- 不删改分组头现有的 `📁`（浏览文件）、`+`（该项目新建会话）、置顶按钮；与底部全局入口互补（分组 `+` 一键建当前可见项目，底部按钮覆盖所有已注册项目、无项目会话和新项目目录）。
- 不在列表上方恢复横向项目胶囊条（12/23 已撤掉），不用遮挡列表右下角的悬浮 FAB。
- 不改 `RemoteProjectPickerPanel`、`RemoteProjectCreateForm` 内部逻辑，不启用闲置的 `RemoteProjectPickerSheet`。
- 不改 `RemoteMonitorStore` 创建接口和 `ComputerRootView` 的导航栈结构（直接复用现有 `onOpenSession` 回调 `path.append`）。

## 方案取舍（已选 B1）

| 方案 | 取舍 |
|---|---|
| 顶栏加 `square.and.pencil` 按钮 + popover | 与详情页一致，但右侧变两颗按钮，中间 provider 分段胶囊偏移、窄屏变挤；放弃 |
| 放进 `⋯` 菜单 + 空态按钮 | 顶栏最干净，但高频主操作多一步且与近期精简 `⋯` 的方向相反；放弃 |
| 底部单胶囊统一弹 `RemoteProjectPickerPanel`（B2） | 最轻，但「新建项目」要先弹项目面板再点一行，多一步；放弃 |
| **底部双按钮（B1，选定）** | 两个需求各自两步内直达：「新会话」弹 popover 选项目（或不使用项目），「新建项目」直接弹创建表单；不占顶栏、不遮列表行 |

popover 内「新建项目」sheet 的宿主问题（commit `e400838`）已由 `RemoteProjectPickerPanel` 内部承载解决，本次直接复用即可；底部直接弹出的「新建项目」sheet 挂在 `RemoteSessionListView` 自身上，不经 popover。

## 改动文件与测试

- `Feral/Features/Remote/RemoteSessionListView.swift`：新增底部安全区操作条、`isShowingProjectPanel` / `isShowingCreateProject` 状态、`orderedProjects` 计算属性、popover 与 sheet 挂载；补充底部创建表单 sheet。
- 纯视图组合改动，不新增 store/API 与人为纯函数抽象。验证：
  - 模拟器 `xcodebuild build` 通过（目标模拟器 `iPhone 17`）。
  - 相关现有单测通过：`RemoteProjectFlowTests`、`RemoteProjectPickerContentTests`、`RemoteSessionManagementTests`、`RemoteSessionGroupingTests`。
  - 现有 UI 测试 `ComputerOnlyHomeUITests` 通过（确认顶栏未受影响）；若有已配对环境，手工/模拟器验证底部两按钮的弹层方向、创建成功跳转详情、空态与未连接禁用态。
