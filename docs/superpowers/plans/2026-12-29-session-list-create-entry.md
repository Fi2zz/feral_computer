# 会话列表页底部「新会话 / 新建项目」入口 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 Computer 会话列表页底部加常驻的两个入口按钮，让用户能选项目新建会话或直接新建项目。

**Architecture:** 所有改动收在 `RemoteSessionListView` 内：用 `List` 的 `.safeAreaInset(edge: .bottom, spacing: 0)` 加底部毛玻璃操作条，「新会话」按钮弹出复用的 `RemoteProjectPickerPanel`（popover），「新建项目」按钮直接弹 `RemoteProjectCreateForm`（sheet）。创建成功统一走现有的 `onOpenSession` 回调推入详情页，不改 `HomeView`、导航栈或 store。

**Tech Stack:** SwiftUI（iOS 26+ Liquid Glass，`FeralSharedCore.glassSurface`）、Swift Testing / XCTest 验证、XcodeGen 工程 `Feral.xcodeproj`。

**Spec:** `docs/superpowers/specs/2026-12-29-session-list-create-entry-design.md`

## Global Constraints

- 只改 `Feral/Features/Remote/RemoteSessionListView.swift` 的产品代码；不改 `HomeView` 顶栏、分组头 `📁 / + / 置顶` 按钮、`RemoteProjectPickerPanel`、`RemoteProjectCreateForm`、`RemoteMonitorStore`。
- 底部条挂在 `List` 上、在 `visibleSessions.isEmpty` 分支之外：普通列表、Catch Up、归档视图、空会话列表都常驻可见。
- 底部条样式：`.safeAreaInset(edge: .bottom, spacing: 0)`，内部 `HStack(spacing: 12)`，`.padding(.horizontal, 16)`、`.padding(.vertical, 10)`、`.background(.bar)`；两颗按钮均 `.frame(maxWidth: .infinity)`、高 `44`、`.buttonStyle(.plain)`、`.glassSurface(in: Capsule(), interactive: true)`。
- 左按钮：`square.and.pencil` + 文案「新会话」，`accessibilityLabel("新会话")`，`accessibilityIdentifier("remote.listNewSession")`；右按钮：`folder.badge.plus` + 文案「新建项目」，`accessibilityLabel("新建项目")`，`accessibilityIdentifier("remote.listNewProject")`。
- 两颗按钮都 `.disabled(store.phase != .connected)`。
- 「新会话」弹 `RemoteProjectPickerPanel` 时用 `.popover(isPresented:)` 且 `.presentationCompactAdaptation(.popover)`；「新建项目」sheet 内含 `NavigationStack`、`.cancellationAction` 的 `CloseButton`、`.presentationDetents([.large])`、`.presentationDragIndicator(.visible)`。
- 不引入新依赖，不新增 store/API 或人为纯函数抽象（本次为纯视图组合，沿用 spec 的验证口径）。

## Review Focus

以下为运行期输入/状态条件；本次无新增纯函数可单测，底层创建逻辑由既有单测钉住，视图状态按 Task 1 的验证步骤逐项检查：

1. **未连接 / 连接中 / 重连失败**（`store.phase != .connected`）：底部两颗按钮禁用，不误触创建；由 Step 4 编译期绑定与 Step 6 模拟器/代码核对钉住。
2. **空会话列表、Catch Up 筛选为空、归档视图**：底部入口仍在屏幕底部且不被空态 `ContentUnavailableView` 顶掉；由 Step 6 布局核对钉住。
3. **从「新会话」popover 内再点「新建项目」**：sheet 必须能弹在 popover 之上（`RemoteProjectPickerPanel` 内部已承载，commit `e400838`），创建失败弹「操作失败」alert 不闪退；由 `RemoteProjectPickerContentTests`、`RemoteProjectFlowTests`（Step 4）及 Step 6 核对钉住。
4. **直接「新建项目」sheet 的取消与成功路径**：取消只关 sheet 留在列表；成功关闭 sheet 并通过 `onOpenSession(created)` 只推入一次详情页；由 Step 2 的精确回调代码与 Step 4 编译及既有测试钉住。
5. **项目很多或项目名为空/重名**：popover 复用 `RemoteProjectOrdering.ordered(projects:pinned:)`（置顶在前）和面板自带 `maxHeight: 320` 滚动；排序行为由既有 `RemoteProjectOrderingTests`（加入 Step 4 测试命令）钉住。

---

### Task 1: `RemoteSessionListView` 底部双按钮入口

**Files:**
- Modify: `Feral/Features/Remote/RemoteSessionListView.swift`（`@State` 声明区 12-22 行附近、`body` 的 `safeAreaInset` 区 223-225 行附近、`.sheet` 挂载区 280-295 行附近、私有视图属性区）

**Interfaces:**
- Consumes（均已存在，签名不变）:
  - `store: RemoteMonitorStore`（`store.phase`、`store.projects`、`store.pinnedProjectIDs`）
  - `onOpenSession: (RemoteSession) -> Void`（在 `ComputerRootView` 中对应 `{ path.append($0) }`）
  - `RemoteProjectOrdering.ordered(projects: [RemoteProject], pinned: Set<String>) -> [RemoteProject]`
  - `RemoteProjectPickerPanel(store: RemoteMonitorStore, projects: [RemoteProject], isPresented: Binding<Bool>, onSessionCreated: @escaping (RemoteSession) -> Void)`
  - `RemoteProjectCreateForm(store: RemoteMonitorStore, onCreated: @escaping (RemoteSession) -> Void)`
  - `CloseButton`（`RemoteSessionListView` 第 288 行已在用）、`glassSurface(in:interactive:)`（`FeralSharedCore` 已 import）
- Produces: 无对外新接口；视图内新增可访问性标识 `remote.listNewSession`、`remote.listNewProject`。

- [ ] **Step 1: 新增状态与有序项目属性**

在 `RemoteSessionListView` 的 `@State` 区加两个状态，在 `projectGroups` 附近加 `orderedProjects`：

```swift
@State private var isShowingProjectPanel = false
@State private var isShowingCreateProject = false
```

```swift
private var orderedProjects: [RemoteProject] {
    RemoteProjectOrdering.ordered(
        projects: store.projects,
        pinned: store.pinnedProjectIDs
    )
}
```

- [ ] **Step 2: 实现底部操作条、popover 与直接新建项目 sheet**

1. 在 `body` 现有的 `.safeAreaInset(edge: .top, spacing: 0) { ... }` 下方紧邻加上：

```swift
.safeAreaInset(edge: .bottom, spacing: 0) {
    bottomCreateBar
}
```

2. 在 `.sheet(item: $browsingFiles)` 之后（或紧邻其他 `.sheet` 处）加：

```swift
.sheet(isPresented: $isShowingCreateProject) {
    NavigationStack {
        RemoteProjectCreateForm(store: store) { created in
            isShowingCreateProject = false
            onOpenSession(created)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                CloseButton { isShowingCreateProject = false }
            }
        }
    }
    .presentationDetents([.large])
    .presentationDragIndicator(.visible)
}
```

3. 新增私有计算属性 `private var bottomCreateBar: some View`（放在 `menu(for:)` 上方或私有视图区）：
   - `HStack(spacing: 12)` 包两颗按钮，统一在按钮 label 上用 `HStack(spacing: 6)` 放 `Image(systemName:)` 与 `Text(...)`，`.font(.subheadline.weight(.semibold))`、`.foregroundStyle(.primary)`、`.frame(maxWidth: .infinity)`、`.frame(height: 44)`、`.contentShape(Capsule())`、`.buttonStyle(.plain)`、`.glassSurface(in: Capsule(), interactive: true)`、`.disabled(store.phase != .connected)`；HStack 外依次 `.padding(.horizontal, 16)`、`.padding(.vertical, 10)`、`.background(.bar)`。
   - 左按钮（「新会话」）action 为 `{ isShowingProjectPanel = true }`，图标 `"square.and.pencil"`，带 `.accessibilityLabel("新会话")`、`.accessibilityIdentifier("remote.listNewSession")` 和 `.popover(isPresented: $isShowingProjectPanel)`，popover 内容为：

```swift
RemoteProjectPickerPanel(
    store: store,
    projects: orderedProjects,
    isPresented: $isShowingProjectPanel,
    onSessionCreated: { onOpenSession($0) }
)
.presentationCompactAdaptation(.popover)
```

   - 右按钮（「新建项目」）action 为 `{ isShowingCreateProject = true }`，图标 `"folder.badge.plus"`，带 `.accessibilityLabel("新建项目")`、`.accessibilityIdentifier("remote.listNewProject")`。
   - 不改 `emptyTitle` / `emptyDescription` 文案：空态下底部按钮常驻可点，原空态样式保持不动。

- [ ] **Step 3: 编译 App 确认无类型/导入错误**

Run（工作目录为仓库根目录）:

```bash
xcodebuild build \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData
```

Expected: 输出末尾含 `** BUILD SUCCEEDED **`（无 `error:`）。若报 `glassSurface` 找不到，确认文件首行已有 `import FeralSharedCore`（不要新建同名 helper）。

- [ ] **Step 4: 跑相关既有单测与 `ComputerOnlyHomeUITests` 防回归**

Run:

```bash
xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteProjectFlowTests \
  -only-testing:FeralTests/RemoteProjectPickerContentTests \
  -only-testing:FeralTests/RemoteSessionManagementTests \
  -only-testing:FeralTests/RemoteSessionGroupingTests \
  -only-testing:FeralTests/RemoteProjectOrderingTests \
  -only-testing:FeralUITests/ComputerOnlyHomeUITests
```

Expected: 输出含 `** TEST SUCCEEDED **`（若个别既有测试存在环境性基线失败，单独重跑该用例确认与本次改动无关并如实记录；`ComputerOnlyHomeUITests` 必须全过，证明顶栏未被改动影响）。

- [ ] **Step 5: Review Focus 自查（代码与状态分支核对）**

逐项检查 `git diff Feral/Features/Remote/RemoteSessionListView.swift` 确认以下全部成立：
1. `bottomCreateBar` 中两颗按钮都有 `.disabled(store.phase != .connected)`。
2. `.safeAreaInset(edge: .bottom, spacing: 0)` 修饰的是 `List` 本身，不在 `if visibleSessions.isEmpty` 任一分支内，因此空列表/归档/Catch Up 都显示；底部条加在 `.background(FeralTheme.chatBackground)` 之前或之后均可，但确认底栏自身有 `.background(.bar)` 不被列表背景色盖掉。
3. popover 里传的是 `isPresented: $isShowingProjectPanel`，`RemoteProjectPickerPanel` 内部自管 `showingCreateForm` sheet 和 `errorMessage` alert；外层不要再挂第二个新建项目弹窗状态。
4. `isShowingCreateProject` sheet 的 `onCreated` 先 `isShowingCreateProject = false` 再 `onOpenSession(created)`；`CloseButton` 只设 `isShowingCreateProject = false`（不调 `onOpenSession`）。
5. `orderedProjects` 走 `RemoteProjectOrdering.ordered`，不是直接传未排序的 `store.projects`。

- [ ] **Step 6: 提交**

把已批准的设计文档、本计划和产品改动一起提交（若之前已单独提交文档则只提交代码）：

```bash
git add Feral/Features/Remote/RemoteSessionListView.swift \
  docs/superpowers/specs/2026-12-29-session-list-create-entry-design.md \
  docs/superpowers/plans/2026-12-29-session-list-create-entry.md
git commit -m "feat(remote): add new session and new project buttons to session list bottom bar"
```
