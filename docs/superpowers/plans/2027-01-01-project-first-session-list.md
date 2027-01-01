# Project-First Two-Level Session List Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把 Computer 首页的单页分组会话列表改成两层导航：第一层项目列表（含 0 会话已注册项目与未归属兜底组），点项目进入该项目会话列表，再点进入现有会话详情。

**Architecture:** 导航栈 `ComputerHomeModel.path` 从 `[RemoteSession]` 改为 `[ComputerRoute]`（`.project(RemoteProjectRoute)` / `.session(RemoteSession)`），`ComputerRootView` 的 `NavigationStack` 按路由枚举分发第一层 `RemoteProjectListView`、第二层按 `groupKey` 实时过滤的 `RemoteSessionListView` 和现有 `RemoteSessionView`。所有分组、筛选、标题解析逻辑下沉到纯函数并单测覆盖，视图只负责组合现有组件。

**Tech Stack:** Swift 5（strict concurrency minimal）、SwiftUI（iOS 26）、Swift Testing（`@Test` / `#expect`）、XcodeGen（`make generate`）、`xcodebuild`（模拟器 `iPhone 17`）。

**Spec:** `docs/superpowers/specs/2027-01-01-project-first-session-list-design.md`

## Global Constraints

- iOS 26+ / SwiftUI；不改 `RemoteMonitorStore` 接口、不改 `RemoteSessionView` 内部、不改 `RemoteProjectPickerPanel` / `RemoteProjectCreateForm` 内部。
- `RemoteSessionGrouping.groups(sessions:projects:pinnedProjects:)` 现有行为与返回顺序必须保持不变（保护 `RemoteSessionGroupingTests`、`RemoteSessionMoveTests`）。
- 归属键统一为 `groupKey(session) = session.projectID.isEmpty ? session.directory : session.projectID`。
- 第一层顶栏（`HomeView.rootTopBar`）与第一层底部「新会话 / 新建项目」双按钮标识保持不变：`remote.search`、`home.more`、`home.provider.segmented`、`remote.listNewSession`、`remote.listNewProject`。
- 第一层列表必须保留 `.safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: ChatTopBarMetrics.height) }`（顶栏画在 `NavigationStack` 外，注释见 `ChatTopBar.swift:20-24`）；第二层用系统导航栏，不得保留这段顶部留白。
- 所有涉及 `.chatToast` / `.glassSurface` / `ChatToastModel` 的新视图文件顶部写 `import FeralSharedCore` 与 `import SwiftUI`；涉及 `KimiWorktreeInspection` 的 `RemoteSessionListView.swift` 继续保留 `import KimiKit`。
- 每次 `xcodebuild` 前先跑 `make generate`（新增/删除文件靠 Makefile 的 manifest 触发 `xcodegen`）。跑测试命令统一带 `set -o pipefail`，**禁止**用 `|| true` 吞掉测试失败（`Makefile` 的 `test` 目标里有 `|| true`，所以本计划直接调 `xcodebuild`，不用 `make test`）。
- 注意 `RemoteSession` 的坑：它自定义了只按 `id` 的 `hash(into:)`，但 `==` 由编译器合成比较全部字段（含 `updatedAt`）。测试里断言路径相等时必须复用同一个 `session(...)` 实例，不要两次调用构造函数生成不同时间戳的值再比 `==`。
- 每个 Task 结束时 `git commit` 只暂存本 Task 相关文件；不提交 `.build/`、`.xcodeproj` 或其他未跟踪杂项（`.xcodeproj` 本身 gitignore）。

## Review Focus

以下 5 类输入/边界最容易在真实使用中咬人，均已把测试钉进所属 Task 的步骤里：

1. **未注册 `projectID` 下多条会话目录不同**（如 Kimi workspace 已注销或子目录/worktree 会话）：必须按 `projectID` 归成同一个兜底组，不能按目录拆成两个，否则同一工作区会话散架。→ Task 1 `unregisteredProjectIDDifferentDirectoriesShareOneFallbackGroup`。
2. **`projects` 里出现重复 `id` 的服务端脏数据**：若不去重，`projectEntries` 会产出相同 `id` 的两个 `RemoteSessionProjectGroup`，SwiftUI `ForEach` 直接报 duplicate identity。→ Task 1 `deduplicatesProjectIDs`。
3. **`projectID` 为空且 `directory` 为根路径 `/`**：目录最后一段是空串，兜底组名必须回退为完整目录 `"/"` 而不是空白标题。→ Task 1 `rootDirectoryFallbackNameIsNotEmpty`。
4. **Catch Up 开启但 `supportsUnread == false`（能力未就绪）或会话被转移到别的项目**：`supportsUnread == false` 时不得把列表筛成空；`attentionSessionIDs` 命中项即使 `isUnread == false` 也要保留；`projectID` 改走后不再出现在原项目。→ Task 1 `sessionFilteringScopesByGroupAndHonorsUnreadCapabilities`。
5. **混合栈 `[.project, .session, .session]` 原位替换会话 / 项目重命名后进入第二层**：只替换匹配的最后一个 `.session`，不动 `.project`；项目改名后第二层标题用 `store.projects` 最新名，项目消失时回退路由名。→ Task 1 `replacesOnlyMatchingSessionRouteInMixedPath`、`appendsSessionRouteWhenCurrentMissingInMixedPath`、`resolvedNamePrefersLatestProjectNameAndFallsBack`。

另有一项 UI 生命周期回归（非纯函数能覆盖，钉在 Task 3）：push 项目页 → push 会话页 → pop 回项目页 → pop 回第一层全程不触发 `activate`/`connect` 重连，由 `RemoteNavigationLifecycleTests/navigatingProjectAndSessionLevelsDoesNotReconnect` 钉住。

---

### Task 1: 路由模型与分组/筛选/路径纯函数（纯新增，TDD）

本 Task 全部是对编译无破坏性的新增：`ComputerRoute` / `RemoteProjectRoute` 新文件、`RemoteSessionGrouping` 新方法、`RemoteSessionPath` 新增 `[ComputerRoute]` 重载（旧 `[RemoteSession]` 重载暂留到 Task 3 删，避免 `ComputerRootView` 中途编译失败）。

**Files:**
- Create: `Feral/Core/Remote/ComputerRoute.swift`
- Modify: `Feral/Core/Remote/RemoteSessionGrouping.swift`
- Modify: `Feral/Core/Remote/RemoteSessionPath.swift`
- Create: `FeralTests/RemoteProjectEntriesTests.swift`
- Modify: `FeralTests/RemoteSessionPathTests.swift`

**Interfaces:**
- Consumes: 现有 `RemoteSession`（`id`、`projectID`、`directory`、`isUnread`）、`RemoteProject`（`id`、`displayName`、`directory`）、`RemoteSessionProjectGroup`（`id`、`name`、`directory`、`sessions`）。
- Produces（Task 2、3 直接依赖以下精确签名）:
  - `struct RemoteProjectRoute: Hashable, Identifiable, Sendable { let id: String; let name: String; let directory: String; func resolvedName(in projects: [RemoteProject]) -> String }`
  - `enum ComputerRoute: Hashable, Sendable { case project(RemoteProjectRoute); case session(RemoteSession) }`
  - `RemoteSessionGrouping.groupKey(for session: RemoteSession) -> String`
  - `RemoteSessionGrouping.projectEntries(sessions: [RemoteSession], projects: [RemoteProject], pinnedProjects: Set<String> = [], includeEmptyProjects: Bool = true) -> [RemoteSessionProjectGroup]`
  - `RemoteSessionGrouping.sessions(forGroupID groupID: String, in sessions: [RemoteSession], showsCatchUp: Bool = false, supportsUnread: Bool = false, attentionSessionIDs: Set<String> = []) -> [RemoteSession]`
  - `RemoteSessionPath.replacingCurrent(in path: [ComputerRoute], currentID: String, with session: RemoteSession) -> [ComputerRoute]`（与旧 `[RemoteSession]` 重载并存）

- [ ] **Step 1: 写失败测试**

创建 `FeralTests/RemoteProjectEntriesTests.swift`：

```swift
import Foundation
import Testing

@testable import Feral

@Suite("远程项目列表条目与项目内筛选")
struct RemoteProjectEntriesTests {
    @Test("全部已注册项目含 0 会话都列出，未归属会话追加兜底组")
    func includesEmptyRegisteredProjectsAndFallbackGroups() {
        let projects = [
            project(id: "p_empty", name: "Empty", directory: "/work/empty"),
            project(id: "p1", name: "Feral", directory: "/work/feral"),
        ]
        let sessions = [
            session(id: "s1", projectID: "p1", directory: "/work/feral"),
            session(id: "s2", projectID: "", directory: "/tmp/scratch"),
        ]
        let groups = RemoteSessionGrouping.projectEntries(
            sessions: sessions, projects: projects, includeEmptyProjects: true
        )
        #expect(groups.map(\.id) == ["p_empty", "p1", "/tmp/scratch"])
        #expect(groups.map(\.name) == ["Empty", "Feral", "scratch"])
        #expect(groups[0].sessions.isEmpty)
        #expect(groups[1].sessions.map(\.id) == ["s1"])
        #expect(groups[2].directory == "/tmp/scratch")
        #expect(groups[2].sessions.map(\.id) == ["s2"])

        let nonEmptyOnly = RemoteSessionGrouping.projectEntries(
            sessions: sessions, projects: projects, includeEmptyProjects: false
        )
        #expect(nonEmptyOnly.map(\.id) == ["p1", "/tmp/scratch"])
        #expect(RemoteSessionGrouping.projectEntries(
            sessions: [], projects: projects, includeEmptyProjects: false
        ).isEmpty)
    }

    @Test("projects 中重复 id 只产出一条，避免 ForEach 重复 identity")
    func deduplicatesProjectIDs() {
        let groups = RemoteSessionGrouping.projectEntries(
            sessions: [session(id: "s1", projectID: "p1", directory: "/a")],
            projects: [
                project(id: "p1", name: "First", directory: "/a"),
                project(id: "p1", name: "Dup", directory: "/a-copy"),
            ],
            includeEmptyProjects: true
        )
        #expect(groups.map(\.id) == ["p1"])
        #expect(groups.first?.name == "First")
        #expect(groups.first?.directory == "/a")
    }

    @Test("未注册 projectID 下不同目录的会话归同一个兜底组")
    func unregisteredProjectIDDifferentDirectoriesShareOneFallbackGroup() {
        let a = session(id: "a", projectID: "ws_missing", directory: "/work/x/subA")
        let b = session(id: "b", projectID: "ws_missing", directory: "/work/x/subB")
        #expect(RemoteSessionGrouping.groupKey(for: a) == "ws_missing")
        let groups = RemoteSessionGrouping.projectEntries(
            sessions: [a, b], projects: [], includeEmptyProjects: true
        )
        #expect(groups.count == 1)
        #expect(groups[0].id == "ws_missing")
        #expect(groups[0].directory == "/work/x/subA")
        #expect(groups[0].name == "subA")
        #expect(groups[0].sessions.map(\.id) == ["a", "b"])
    }

    @Test("根目录兜底组名为完整路径而非空串")
    func rootDirectoryFallbackNameIsNotEmpty() {
        let s = session(id: "s", projectID: "", directory: "/")
        #expect(RemoteSessionGrouping.groupKey(for: s) == "/")
        let groups = RemoteSessionGrouping.projectEntries(
            sessions: [s], projects: [], includeEmptyProjects: true
        )
        #expect(groups.first?.id == "/")
        #expect(groups.first?.name == "/")
    }

    @Test("置顶组在前，置顶内部保持基础顺序（已注册服务器序、兜底首次出现序）")
    func pinningOrdersPinnedFirstWithStableBaseOrder() {
        let groups = RemoteSessionGrouping.projectEntries(
            sessions: [session(id: "s", projectID: "", directory: "/f")],
            projects: [
                project(id: "p1", name: "P1", directory: "/p1"),
                project(id: "p2", name: "P2", directory: "/p2"),
            ],
            pinnedProjects: ["/f", "p2"],
            includeEmptyProjects: true
        )
        #expect(groups.map(\.id) == ["p2", "/f", "p1"])
    }

    @Test("项目内筛选按 groupKey 过滤，尊重 supportsUnread 门控与 attention 集合")
    func sessionFilteringScopesByGroupAndHonorsUnreadCapabilities() {
        // isUnread = idleMilliseconds > (viewedMilliseconds ?? 0)
        let sUnread = session(id: "u", projectID: "p1", directory: "/1", idle: 200, viewed: 0)
        let sAttention = session(id: "a", projectID: "p1", directory: "/1", idle: 100, viewed: 200)
        let sRead = session(id: "r", projectID: "p1", directory: "/1", idle: 100, viewed: 200)
        let sOther = session(id: "o", projectID: "p2", directory: "/2", idle: 300, viewed: 0)
        let all = [sUnread, sAttention, sRead, sOther]

        #expect(RemoteSessionGrouping.sessions(forGroupID: "p1", in: all).map(\.id) == ["u", "a", "r"])
        #expect(RemoteSessionGrouping.sessions(
            forGroupID: "p1", in: all, showsCatchUp: true, supportsUnread: false, attentionSessionIDs: ["a"]
        ).map(\.id) == ["u", "a", "r"])
        #expect(RemoteSessionGrouping.sessions(
            forGroupID: "p1", in: all, showsCatchUp: true, supportsUnread: true, attentionSessionIDs: ["a"]
        ).map(\.id) == ["u", "a"])

        // 模拟 sAttention 被转移到 p2：原项目不再返回它
        var moved = sAttention
        moved.projectID = "p2"
        let afterMove = [sUnread, moved, sRead, sOther]
        #expect(RemoteSessionGrouping.sessions(forGroupID: "p1", in: afterMove).map(\.id) == ["u", "r"])
        #expect(RemoteSessionGrouping.sessions(forGroupID: "p1", in: afterMove).isEmpty == false)
        #expect(RemoteSessionGrouping.sessions(forGroupID: "gone", in: afterMove).isEmpty)
    }

    private func session(
        id: String,
        projectID: String,
        directory: String,
        idle: Int64? = nil,
        viewed: Int64? = nil
    ) -> RemoteSession {
        RemoteSession(
            id: id,
            projectID: projectID,
            title: id,
            directory: directory,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            idleMilliseconds: idle,
            viewedMilliseconds: viewed,
            model: nil,
            parentID: nil
        )
    }

    private func project(id: String, name: String, directory: String) -> RemoteProject {
        RemoteProject(id: id, name: name, directory: directory)
    }
}
```

在 `FeralTests/RemoteSessionPathTests.swift` 的 struct 内追加以下测试（旧两个测试与 `session(_:)` helper 暂不动，Task 3 再迁移）：

```swift
    @Test("混合路由里只把匹配的最后一个会话路由原位替换，不动项目路由")
    func replacesOnlyMatchingSessionRouteInMixedPath() {
        let route = RemoteProjectRoute(id: "p1", name: "P1", directory: "/p1")
        let first = session("a")
        let current = session("c")
        let created = session("n")
        let path: [ComputerRoute] = [.project(route), .session(first), .session(current)]

        let updated = RemoteSessionPath.replacingCurrent(
            in: path, currentID: "c", with: created
        )

        #expect(updated == [.project(route), .session(first), .session(created)])
    }

    @Test("混合路由找不到目标会话时追加到末尾并保留项目路由")
    func appendsSessionRouteWhenCurrentMissingInMixedPath() {
        let route = RemoteProjectRoute(id: "p1", name: "P1", directory: "/p1")
        let created = session("n")
        let path: [ComputerRoute] = [.project(route)]

        let updated = RemoteSessionPath.replacingCurrent(
            in: path, currentID: "missing", with: created
        )

        #expect(updated == [.project(route), .session(created)])
    }

    @Test("项目标题优先取 store.projects 最新名，找不到项目回退路由名")
    func resolvedNamePrefersLatestProjectNameAndFallsBack() {
        let route = RemoteProjectRoute(id: "p1", name: "旧名", directory: "/p1")
        #expect(route.resolvedName(in: [
            RemoteProject(id: "p1", name: "新名", directory: "/p1")
        ]) == "新名")
        #expect(route.resolvedName(in: []) == "旧名")
    }
```

- [ ] **Step 2: 跑测试确认失败**

Run:

```bash
make generate
set -o pipefail
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteProjectEntriesTests \
  -only-testing:FeralTests/RemoteSessionPathTests 2>&1 \
  | grep -E 'error:|✘|Test run with|Executed'
```

Expected: 编译失败（`projectEntries` / `groupKey` / `sessions(forGroupID:...)` / `RemoteProjectRoute` / `ComputerRoute` 尚未定义）。若报 `make generate` 未收录新文件，检查 `project.yml` 的 `sources: - path: Feral` / `FeralTests` 未被改动并重跑 `make generate`（必要时 `rm -rf Feral.xcodeproj && make generate` 强制重建）。

- [ ] **Step 3: 实现 `ComputerRoute.swift` 与 `RemoteSessionGrouping` / `RemoteSessionPath` 新方法**

创建 `Feral/Core/Remote/ComputerRoute.swift`：

```swift
import Foundation

nonisolated struct RemoteProjectRoute: Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let directory: String

    func resolvedName(in projects: [RemoteProject]) -> String {
        projects.first { $0.id == id }?.displayName ?? name
    }
}

nonisolated enum ComputerRoute: Hashable, Sendable {
    case project(RemoteProjectRoute)
    case session(RemoteSession)
}
```

在 `Feral/Core/Remote/RemoteSessionGrouping.swift` 的 `RemoteSessionGrouping` 内新增以下三个方法（`fallbackName` 保持现有 `private static` 不动并直接复用；把现有 `groups` 里的 `let key = session.projectID.isEmpty ? session.directory : session.projectID` 换成 `let key = groupKey(for: session)`，其余逻辑一字不动）：

```swift
    static func groupKey(for session: RemoteSession) -> String {
        session.projectID.isEmpty ? session.directory : session.projectID
    }

    static func projectEntries(
        sessions: [RemoteSession],
        projects: [RemoteProject],
        pinnedProjects: Set<String> = [],
        includeEmptyProjects: Bool = true
    ) -> [RemoteSessionProjectGroup]

    static func sessions(
        forGroupID groupID: String,
        in sessions: [RemoteSession],
        showsCatchUp: Bool = false,
        supportsUnread: Bool = false,
        attentionSessionIDs: Set<String> = []
    ) -> [RemoteSession]
```

`projectEntries` 函数体规则（实现者按此写）：
1. 先把 `sessions` 按 `groupKey(for:)` 分进 `buckets: [String: [RemoteSession]]`，同时按在 `sessions` 中首次出现的顺序记录所有 key 到 `allKeysInOrder: [String]`。`knownIDs = Set(projects.map(\.id))`。
2. 已注册组：遍历 `projects`，用 `seenProjectIDs: Set<String>` 跳过已见过的 `project.id`（重复 id 只保留第一个，空串 id 也照样去重），组会话取 `buckets[project.id] ?? []`；当 `!includeEmptyProjects && groupSessions.isEmpty` 时跳过；生成 `RemoteSessionProjectGroup(id: project.id, name: project.displayName, directory: project.directory, sessions: groupSessions)`。
3. 兜底组：遍历 `allKeysInOrder` 中 `!knownIDs.contains(key)` 的键，生成 `RemoteSessionProjectGroup(id: key, name: fallbackName(for: bucket), directory: bucket.first?.directory ?? "", sessions: bucket)`（桶非空所以 `name` 走 `fallbackName` 的目录尾段/完整目录回退）。
4. 基础数组 = 已注册组 + 兜底组，返回前用与 `groups` 第 40–47 行完全相同的 `enumerated().sorted` 稳定置顶比较（`leftPinned != rightPinned` 时置顶优先，否则 `lhs.offset < rhs.offset`）输出。

`sessions(forGroupID:in:showsCatchUp:supportsUnread:attentionSessionIDs:)` 函数体：先 `sessions.filter { groupKey(for: $0) == groupID }`，再当 `showsCatchUp && supportsUnread` 时追加 `.filter { $0.isUnread || attentionSessionIDs.contains($0.id) }`。

在 `Feral/Core/Remote/RemoteSessionPath.swift` 中**保留旧方法不动**，新增重载：

```swift
    static func replacingCurrent(
        in path: [ComputerRoute],
        currentID: String,
        with session: RemoteSession
    ) -> [ComputerRoute] {
        guard let index = path.lastIndex(where: { route in
            if case .session(let s) = route { return s.id == currentID }
            return false
        }) else {
            return path + [.session(session)]
        }
        var updated = path
        updated[index] = .session(session)
        return updated
    }
```

- [ ] **Step 4: 跑测试确认通过**

Run:

```bash
set -o pipefail
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteProjectEntriesTests \
  -only-testing:FeralTests/RemoteSessionPathTests \
  -only-testing:FeralTests/RemoteSessionGroupingTests \
  -only-testing:FeralTests/RemoteSessionMoveStoreTests \
  -only-testing:FeralTests/RemoteMoveSessionTargetTests \
  -only-testing:FeralTests/RemoteProjectOrderingTests 2>&1 \
  | grep -E 'error:|✘|Test run with|Executed'
```

Expected: 编译通过，`RemoteProjectEntriesTests`、`RemoteSessionPathTests`（新旧用例）、`RemoteSessionGroupingTests`、`RemoteSessionMoveStoreTests`、`RemoteMoveSessionTargetTests`、`RemoteProjectOrderingTests` 全部 PASS，命令退出码为 0（注意各 Suite 的真实结构体名见上，不是文件名）。

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote/ComputerRoute.swift \
  Feral/Core/Remote/RemoteSessionGrouping.swift \
  Feral/Core/Remote/RemoteSessionPath.swift \
  FeralTests/RemoteProjectEntriesTests.swift \
  FeralTests/RemoteSessionPathTests.swift
git commit -m "feat(remote): add two-level project route and grouping helpers"
```

---

### Task 2: 第一层项目列表视图 `RemoteProjectListView`（新增独立视图，暂不接线）

本 Task 只新增一个自包含 SwiftUI 文件，不改任何现有调用方，保证 App 行为完全不变、`xcodebuild build` 直接通过。把两层共用的胶囊按钮 label 和浏览文件目标类型也放在这个文件里（internal，供 Task 3 的第二层直接复用，不重复造）。

**Files:**
- Create: `Feral/Features/Remote/RemoteProjectListView.swift`
- Test: 复用 Task 1 单测（本视图纯组合已测纯函数，不新增 view-mirror 假测试）+ `xcodebuild build`

**Interfaces:**
- Consumes: Task 1 的 `RemoteProjectRoute`；现有 `RemoteSessionGrouping.projectEntries`；`RemoteMonitorStore` 的 `sessions`、`archivedSessions`、`projects`、`pinnedProjectIDs`、`activeSessionIDs`、`phase`、`presentedBannerPhase`、`showsArchived`、`capabilities`、`server.provider`、`sessionActionError` 及方法 `refresh()`、`loadProjects()`、`toggleProjectPin(_:)`、`isProjectPinned(_:)`、`consumePendingDeepLinkIfNeeded()`、`retry()`、`setShowsArchived`（本视图不调归档切换，归档切换在 `HomeView` 菜单与第二层菜单）；现有 `RemoteConnectionBanner`、`RemoteFileTreeView`、`RemoteProjectPickerPanel`（`store:projects:isPresented:onSessionCreated:`）、`RemoteProjectCreateForm`（`store:onCreated:`）、`CloseButton`、`ChatToastModel`、`.chatToast`、`.glassSurface`、`FeralTheme.chatBackground`、`ChatTopBarMetrics.height`。
- Produces（Task 3 依赖的精确类型与签名）:
  - `struct RemoteProjectFilesTarget: Identifiable { let id: String; let directory: String }`（internal，文件级非 private）
  - `struct RemoteCreateCapsuleLabel: View`：`init(title: String, systemImage: String, isLoading: Bool = false)`（由属性 `let title: String`、`let systemImage: String`、`var isLoading = false` 自动生成 memberwise init 即可，不要加多余参数）
  - `struct RemoteProjectListView: View`：
    ```swift
    init(
        store: RemoteMonitorStore,
        showsCatchUp: Binding<Bool>,
        onOpenProject: @escaping (RemoteProjectRoute) -> Void,
        onOpenSession: @escaping (RemoteSession) -> Void,
        onRepair: (() -> Void)? = nil
    )
    ```

- [ ] **Step 1: 创建 `RemoteProjectListView.swift`**

按以下结构与精确文案/标识实现（`import FeralSharedCore`、`import SwiftUI`）：

1. 文件级共享小组件：
   - `struct RemoteProjectFilesTarget: Identifiable { let id: String; let directory: String }`
   - `RemoteCreateCapsuleLabel` body：`HStack(spacing: 6)` 内 `if isLoading { ProgressView().controlSize(.small) } else { Image(systemName: systemImage) }` + `Text(title)`，修饰器逐行照搬原 `RemoteSessionListView.createButtonLabel`（`.font(.subheadline.weight(.semibold))`、`.foregroundStyle(.primary)`、`.frame(maxWidth: .infinity)`、`.frame(height: 44)`、`.contentShape(Capsule())`、`.glassSurface(in: Capsule(), interactive: true)`）。注意保留固定的 44pt 高度与 `maxWidth: .infinity`，加载时也不能让胶囊缩成一个小 spinner。

2. `RemoteProjectListView` 存储属性与显式 `init`（按 Produces 的 `init` 签名给 `_showsCatchUp = showsCatchUp` 等赋值）：
   - `let store: RemoteMonitorStore`、`@Binding var showsCatchUp: Bool`、`let onOpenProject: (RemoteProjectRoute) -> Void`、`let onOpenSession: (RemoteSession) -> Void`、`var onRepair: (() -> Void)?`
   - `@State private var browsingFiles: RemoteProjectFilesTarget?`、`@State private var isShowingProjectPanel = false`、`@State private var isShowingCreateProject = false`、`@State private var toast = ChatToastModel()`

3. 计算属性：
   - `supportsUnread: Bool` → `store.capabilities.readReceipts || store.capabilities.localUnread`
   - `catchUpActive: Bool` → `showsCatchUp && supportsUnread`
   - `candidateSessions: [RemoteSession]` → `store.showsArchived ? store.archivedSessions : (catchUpActive ? store.sessions.filter { $0.isUnread || store.attentionSessionIDs.contains($0.id) } : store.sessions)`
   - `entries: [RemoteSessionProjectGroup]` → `RemoteSessionGrouping.projectEntries(sessions: candidateSessions, projects: store.projects, pinnedProjects: store.pinnedProjectIDs, includeEmptyProjects: !store.showsArchived && !catchUpActive)`
   - `orderedProjects: [RemoteProject]` → `RemoteProjectOrdering.ordered(projects: store.projects, pinned: store.pinnedProjectIDs)`（供 `RemoteProjectPickerPanel` 使用）

4. `body` 的 `List`（`.listStyle(.plain)`、`.listSectionSpacing(0)`、`.scrollContentBackground(.hidden)`、`.background(FeralTheme.chatBackground)`）：
   - 顶部连接横幅 Section（照搬现 `RemoteSessionListView` 第 83–91 行：`store.presentedBannerPhase` 非空时 `Section { RemoteConnectionBanner(phase: presented, provider: store.server.provider, onRetry: { _Concurrency.Task { await store.retry() } }, onRepair: onRepair).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }`）。
   - `entries.isEmpty` 时放 `Section { ContentUnavailableView(emptyTitle, systemImage: store.showsArchived ? "archivebox" : (catchUpActive ? "bell" : "folder"), description: Text(emptyDescription)).listRowBackground(Color.clear) }`。
     - `emptyTitle`：归档 → `"没有已归档的会话"`；Catch Up → `"没有待跟进的会话"`；普通且 `store.phase == .connected` → `"这台电脑还没有项目"`；普通未连接 → `"还没有加载到项目"`。
     - `emptyDescription`：归档 → `"归档的会话会出现在这里。"`；Catch Up → `"未读或需要注意的会话会出现在这里。"`；普通已连接 → `"点下方「新建项目」或「新会话」开始。"`；普通未连接 → `"检查电脑连接后再试。"`。
   - 否则 `ForEach(entries)` 生成项目行（见第 5 点）。`List` 修饰器链：
     - `.safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: ChatTopBarMetrics.height) }`
     - `.safeAreaInset(edge: .bottom, spacing: 0) { bottomCreateBar }`
     - `.refreshable { await store.refresh() }`
     - `.task(id: store.phase)`：`guard store.phase == .connected else { return }`；先 `if store.projects.isEmpty { await store.loadProjects() }`，再 `if let session = await store.consumePendingDeepLinkIfNeeded() { onOpenSession(session) }`。
     - sheets（见第 6 点）、`.onChange(of: store.sessionActionError) { _, error in if let error { toast.show(error) } }`、`.chatToast(toast)`。

5. 项目行（**严禁把 📁/pin 按钮放进主 Button 的 label 里造成嵌套 Button**；用外层 `HStack(spacing: 4)` 放三个平级 `Button`）：
   - 主 `Button`（`.buttonStyle(.plain)`，action `open(group)` 即 `onOpenProject(RemoteProjectRoute(id: group.id, name: group.name, directory: group.directory))`）：
     - label 为 `HStack(spacing: 12)`：`Image(systemName: "folder")`（`.font(.body)`、`.foregroundStyle(.secondary)`）+ `VStack(alignment: .leading, spacing: 3)`（`Text(group.name).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(1)` + `Text(subtitle(for: group)).font(.caption).foregroundStyle(.secondary).lineLimit(1)`）+ `Spacer(minLength: 8)` + `Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)`。
     - 外层 `.padding(.vertical, 6).frame(minHeight: 52, alignment: .leading).contentShape(Rectangle())`。
     - `.accessibilityIdentifier("remote.project.\(group.id)")`
   - 若 `!group.directory.isEmpty`：`Button` 打开文件浏览（`browsingFiles = RemoteProjectFilesTarget(id: group.id, directory: group.directory)`）label `Image(systemName: "folder")`，`.frame(width: 44, height: 44).contentShape(Rectangle())`，`.buttonStyle(.plain)`，`.disabled(store.phase != .connected)`，`.accessibilityLabel("浏览 \(group.name) 的文件")`。
   - 置顶 `Button`：`store.toggleProjectPin(group.id)`，label `Image(systemName: store.isProjectPinned(group.id) ? "pin.fill" : "pin")`，`.frame(width: 44, height: 44).contentShape(Rectangle())`，`.buttonStyle(.plain)`，`.foregroundStyle(store.isProjectPinned(group.id) ? Color.orange : Color.secondary)`（或 `.secondary` 单色均可，与原 header 风格协调即可），`.accessibilityLabel(store.isProjectPinned(group.id) ? "取消置顶 \(group.name)" : "置顶 \(group.name)")`。
   - 行修饰器：`.listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 8))`。
   - `subtitle(for group: RemoteSessionProjectGroup) -> String`：从 `"\(group.sessions.count) 个会话"` 开始；当 `!store.showsArchived` 时，`supportsUnread` 且 `unread = group.sessions.filter(\.isUnread).count > 0` 追加 `" · \(unread) 未读"`，再算 `running = group.sessions.filter { store.activeSessionIDs.contains($0.id) }.count > 0` 追加 `" · \(running) 运行中"`。
   - 项目行长按 `contextMenu`（可选，有则只放）：置顶/取消置顶按钮 + `!group.directory.isEmpty` 时「浏览文件」按钮（复用上面两个 action）。加 contextMenu 时确认不与右侧平级按钮抢点击（contextMenu 挂在行 `HStack` 上即可）。

6. 底部双按钮条与 sheets：
   - `bottomCreateBar`：完全照搬现有 `RemoteSessionListView` 第 351–384 行结构，`createButtonLabel(...)` 换成 `RemoteCreateCapsuleLabel(title:systemImage:)`；「新会话」的 `.popover(isPresented: $isShowingProjectPanel)` 里 `RemoteProjectPickerPanel(store: store, projects: orderedProjects, isPresented: $isShowingProjectPanel, onSessionCreated: { created in _Concurrency.Task { await store.loadProjects() }; onOpenSession(created) })` + `.presentationCompactAdaptation(.popover)`。
   - `.sheet(item: $browsingFiles)`：`NavigationStack { RemoteFileTreeView(store: store, directory: target.directory, mode: .browse).presentationDragIndicator(.visible).toolbar { ToolbarItem(placement: .cancellationAction) { CloseButton { browsingFiles = nil } } } }`。
   - `.sheet(isPresented: $isShowingCreateProject)`：`NavigationStack { RemoteProjectCreateForm(store: store) { created in isShowingCreateProject = false; _Concurrency.Task { await store.loadProjects() }; onOpenSession(created) }.toolbar { ToolbarItem(placement: .cancellationAction) { CloseButton { isShowingCreateProject = false } } } }` 外加 `.presentationDetents([.large])`、`.presentationDragIndicator(.visible)`（与现第 307–321 行一致）。

- [ ] **Step 2: 编译 App 并跑 Task 1 相关单测确认无回归**

Run:

```bash
make generate
set -o pipefail
xcodebuild build -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData 2>&1 | grep -E 'error:|BUILD SUCCEEDED|BUILD FAILED'

xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteProjectEntriesTests \
  -only-testing:FeralTests/RemoteSessionGroupingTests 2>&1 \
  | grep -E 'error:|✘|Test run with|Executed'
```

Expected: `BUILD SUCCEEDED`，测试全部通过（`RemoteProjectListView` 尚未接线所以现有 App 行为与测试不变）。

- [ ] **Step 3: Commit**

```bash
git add Feral/Features/Remote/RemoteProjectListView.swift
git commit -m "feat(remote): add first-level project list view"
```

---

### Task 3: 第二层会话列表与两层导航原子接线（TDD 生命周期与路径测试）

为什么原子切：`ComputerHomeModel.path` 类型改成 `[ComputerRoute]`、`RemoteSessionListView` 改为必传 `project` 后，`HomeView`、`ComputerRootView`、`RemoteComputerView`、`RemoteSessionPath` 旧重载和两处测试在同一个 `Feral` / `FeralTests` 模块里必须同时更新才能编译。一个提交切通可保证仓库每个提交都可构建。

**Files:**
- Modify: `Feral/Core/Remote/RemoteSessionPath.swift`（删除旧 `[RemoteSession]` 重载）
- Modify: `Feral/Features/Home/ComputerHomeModel.swift:23`（`path` 类型）
- Modify: `Feral/App/HomeView.swift:60,133`（搜索 append `.session`；Catch Up 门控加 `localUnread`）
- Modify: `Feral/Features/Remote/ComputerRootView.swift`（路由分发 + 回调接线）
- Modify: `Feral/Features/Remote/RemoteComputerView.swift`（根视图改承载 `RemoteProjectListView`，加 `onOpenProject`）
- Modify: `Feral/Features/Remote/RemoteSessionListView.swift`（改为第二层单项目会话列表；保留文件底部 `RemoteSessionRow` 不动）
- Test: `FeralTests/RemoteSessionPathTests.swift`、`FeralTests/RemoteNavigationLifecycleTests.swift`
- 验证: `FeralUITests/ComputerOnlyHomeUITests.swift`（不修改，跑通过）

**Interfaces:**
- Consumes: Task 1 的 `ComputerRoute`、`.project(RemoteProjectRoute)`、`.session(RemoteSession)`、`RemoteSessionGrouping.sessions(forGroupID:in:showsCatchUp:supportsUnread:attentionSessionIDs:)`、`RemoteSessionGrouping.projectEntries`；Task 2 的 `RemoteProjectListView(store:showsCatchUp:onOpenProject:onOpenSession:onRepair:)`、`RemoteCreateCapsuleLabel`、`RemoteProjectFilesTarget`。
- Produces:
  - `ComputerHomeModel.path: [ComputerRoute]`（`var path: [ComputerRoute] = []`）
  - `RemoteComputerRootView` 属性顺序（显式 memberwise 调用按此顺序传参）：`store`、`isActive`、`showsCatchUp`（Binding）、`onOpenProject: (RemoteProjectRoute) -> Void`、`onOpenSession: (RemoteSession) -> Void`、`onRepair: () -> Void`、`onAddComputer: () -> Void`。
  - `RemoteSessionListView` 显式 init：`init(store: RemoteMonitorStore, project: RemoteProjectRoute, showsCatchUp: Binding<Bool>, onOpenSession: @escaping (RemoteSession) -> Void, onRepair: (() -> Void)? = nil)`。
  - `RemoteSessionPath.replacingCurrent(in path: [ComputerRoute], currentID: String, with session: RemoteSession) -> [ComputerRoute]`（唯一版本，旧的 `[RemoteSession]` 版本删除）。

- [ ] **Step 1: 先改两个测试文件（RED）**

1. `FeralTests/RemoteSessionPathTests.swift`：
   - 把旧 `replacesCurrent` 和 `appendsWhenMissing` 两个测试里的 `let path = [session("old"), ...]` 改为显式 `[ComputerRoute]`，并且复用实例避免 `updatedAt` 不等：

```swift
    @Test("把路径里的当前会话原地替换成新会话")
    func replacesCurrent() {
        let old = session("old")
        let current = session("current")
        let created = session("new")
        let path: [ComputerRoute] = [.session(old), .session(current)]

        let updated = RemoteSessionPath.replacingCurrent(
            in: path, currentID: "current", with: created
        )

        #expect(updated == [.session(old), .session(created)])
    }

    @Test("路径里找不到当前会话时追加新会话")
    func appendsWhenMissing() {
        let old = session("old")
        let created = session("new")
        let path: [ComputerRoute] = [.session(old)]

        let updated = RemoteSessionPath.replacingCurrent(
            in: path, currentID: "missing", with: created
        )

        #expect(updated == [.session(old), .session(created)])
    }
```

   （Task 1 加的 3 个新测试已符合新签名，保持不变。）

2. `FeralTests/RemoteNavigationLifecycleTests.swift`：
   - `PathBox.path` 改为 `var path: [ComputerRoute] = []`。
   - 第一个测试 `returningFromSessionDoesNotReconnect` 改名为 `navigatingProjectAndSessionLevelsDoesNotReconnect`，把第 61–67 行的 `box.path = ...` 段替换为下面流程（`store`、`api`、`connections` 准备代码不动）：

```swift
        let route = RemoteProjectRoute(id: "p", name: "A", directory: "/a")
        box.path = [.project(route)]
        await settle()
        #expect(api.messagesCalls.isEmpty)
        #expect(api.infoCalls.count == connections)

        box.path = [.project(route), .session(session)]
        for _ in 0..<200 where api.messagesCalls.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(api.messagesCalls == ["s1"])
        #expect(api.infoCalls.count == connections)

        box.path = [.project(route)]
        await settle()
        #expect(store.phase == .connected)
        #expect(api.infoCalls.count == connections)

        box.path = []
        await settle()

        #expect(store.phase == .connected)
        #expect(api.infoCalls.count == connections)
```

   - 第二个测试 `reappearingListRootDoesNotReconnect` 里 `RemoteComputerRootView(...)` 调用按新属性顺序补 `onOpenProject: { _ in }`（放在 `showsCatchUp:` 之后、`onOpenSession:` 之前），其余参数不动。

- [ ] **Step 2: 跑测试确认编译失败（RED）**

Run:

```bash
make generate
set -o pipefail
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteNavigationLifecycleTests \
  -only-testing:FeralTests/RemoteSessionPathTests 2>&1 \
  | grep -E 'error:|✘|Test run with|Executed'
```

Expected: 编译失败（`box.path = [.project(route)]` 无法赋给 `[RemoteSession]`、`RemoteComputerRootView` 没有 `onOpenProject` 参数等）。

- [ ] **Step 3: 修改路径、Home 模型与 `HomeView`**

1. `RemoteSessionPath.swift`：删除旧 `in path: [RemoteSession]` 的 `replacingCurrent`，只留 Task 1 加的 `[ComputerRoute]` 版本。
2. `ComputerHomeModel.swift`：`var path: [RemoteSession] = []` 改为 `var path: [ComputerRoute] = []`（`selectProvider` / `select` / `remove` 里的 `path = []` 不用动，类型自动推断）。
3. `HomeView.swift`：
   - 第 60 行搜索回调 `computer.path.append(session)` 改为 `computer.path.append(.session(session))`。
   - 第 133 行 `if store.capabilities.readReceipts {`（Catch Up 按钮门控）改为 `if store.capabilities.readReceipts || store.capabilities.localUnread {`，按钮 label 不动。

- [ ] **Step 4: 把 `RemoteSessionListView` 改为第二层单项目会话列表**

只改 `RemoteSessionListView` struct 本身（第 6–608 行）；文件末尾的 `RemoteSessionRow` 原样保留，不再使用的 `PinnedAwareHeader`（原第 610–635 行）整个删除。

1. 属性与显式 `init`（替换原 `let store ... @Binding var showsCatchUp` 头部属性区，保留下面的 sheet 状态属性）：
   - 删除状态：`collapsedProjects`、`listTopInset`、`isShowingProjectPanel`、`isShowingCreateProject`；删除计算属性 `projectGroups`、`orderedProjects`、`isProblem`、方法 `toggle(_:)` 和 `create(in group: RemoteSessionProjectGroup)`。
   - 新存储属性：`let store: RemoteMonitorStore`、`let project: RemoteProjectRoute`、`@Binding var showsCatchUp: Bool`、`let onOpenSession: (RemoteSession) -> Void`、`var onRepair: (() -> Void)?`；新增 `@State private var creatingSession = false`、`@State private var browsingFiles: RemoteProjectFilesTarget? = nil`（复用 Task 2 的 `RemoteProjectFilesTarget` 和下面保留的 `$browsingFiles` sheet，删除原 private `struct ProjectFiles`）。
   - 保留状态：`renaming`、`renameText`、`movingSession`、`deleting`、`share`、`toast`、`worktreeDeletion`。
   - 显式 `init` 按 Produces 的签名写：`self.store = store; self.project = project; self._showsCatchUp = showsCatchUp; self.onOpenSession = onOpenSession; self.onRepair = onRepair`。
2. 会话数据源：
   - `supportsUnread` 保持 `store.capabilities.readReceipts || store.capabilities.localUnread`。
   - `projectSessions: [RemoteSession]` → `RemoteSessionGrouping.sessions(forGroupID: project.id, in: store.showsArchived ? store.archivedSessions : store.sessions, showsCatchUp: showsCatchUp, supportsUnread: supportsUnread, attentionSessionIDs: store.attentionSessionIDs)`。
   - `resolvedName: String` → `project.resolvedName(in: store.projects)`。
3. `body` 的 `List`：
   - 保留顶部连接横幅 `Section`（原第 83–91 行）。
   - `projectSessions.isEmpty` → `Section { ContentUnavailableView(emptyTitle, systemImage: store.showsArchived ? "archivebox" : (showsCatchUp && supportsUnread ? "bell" : "bubble.left.and.bubble.right"), description: Text(emptyDescription)).listRowBackground(Color.clear) }`。
     - `emptyTitle`：归档 → `"该项目没有已归档的会话"`；Catch Up 生效（`showsCatchUp && supportsUnread`）→ `"该项目没有待跟进的会话"`；`store.phase == .connected` → `"这个项目还没有会话"`；否则 → `"还没有加载到会话"`。
     - `emptyDescription`：归档 → `"归档的会话会出现在这里。"`；Catch Up 生效 → `"未读或需要注意的会话会出现在这里。"`；已连接 → `"点下方「新会话」开始。"`；未连接 → `"检查电脑上的 OpenCode 是否还在运行。"`。
   - 否则直接 `ForEach(projectSessions) { session in ... }`（不再包 `Section`/`ForEach(projectGroups)`）：行内容**原样复制**原第 105–129 行（`Button { onOpenSession(session) } label: { RemoteSessionRow(...) }` + `.buttonStyle(.plain)` + `.contextMenu { menu(for: session) }` + `.swipeActions` 删除按钮），`RemoteSessionRow` 参数原样保留（`isWorking` / `hasAttention` / `isPinned` / `isMuted` / `showsUnread`）。
   - `List` 修饰器：保留 `.listStyle(.plain)`、`.listSectionSpacing(0)`、`.safeAreaInset(edge: .bottom, spacing: 0) { bottomCreateBar }`、`.scrollContentBackground(.hidden)`、`.background(FeralTheme.chatBackground)`、`.refreshable { await store.refresh() }`。**删除** `.coordinateSpace(name: "remoteSessionList")`、`.onScrollGeometryChange`、顶部 `safeAreaInset`（`ChatTopBarMetrics.height`）和深链 `.task(id: store.phase)`（深链已由第一层负责）。
   - 新增导航栏修饰器（放在 `List` 链上）：`.navigationTitle(resolvedName)`、`.navigationBarTitleDisplayMode(.inline)`、`.toolbar(.visible, for: .navigationBar)`、`.toolbar { ... }`：
     ```swift
     .toolbar {
         ToolbarItemGroup(placement: .topBarTrailing) {
             if !project.directory.isEmpty {
                 Button {
                     browsingFiles = RemoteProjectFilesTarget(
                         id: project.id, directory: project.directory
                     )
                 } label: {
                     Image(systemName: "folder")
                 }
                 .disabled(store.phase != .connected)
                 .accessibilityLabel("浏览 \(resolvedName) 的文件")
             }

             Menu {
                 if supportsUnread {
                     Button {
                         showsCatchUp.toggle()
                     } label: {
                         Label("Catch Up", systemImage: showsCatchUp ? "bell.fill" : "bell")
                     }
                 }
                 Button(store.showsArchived ? "显示进行中" : "显示归档") {
                     _Concurrency.Task { await store.setShowsArchived(!store.showsArchived) }
                 }
             } label: {
                 Image(systemName: "ellipsis")
             }
             .accessibilityLabel("更多")
             .accessibilityIdentifier("remote.projectSessions.more")
         }
     }
     ```
4. 保留的弹层与回调：原样保留 `$worktreeDeletion` sheet、`$movingSession` sheet、`$share` sheet、`$browsingFiles` sheet（把 `ProjectFiles` 类型名换成 `RemoteProjectFilesTarget`）、重命名 `.alert`、删除 `.confirmationDialog`、`.onChange(of: store.sessionActionError)`、`.chatToast(toast)`；**删除** `.sheet(isPresented: $isShowingCreateProject)`（新建项目表单 sheet）。`menu(for:)`、`requestDelete(_:)`、`renamePresented`、`deletePresented` 原样保留。
5. 底部条换成单个项目内直建胶囊 `bottomCreateBar`：

```swift
    private var bottomCreateBar: some View {
        Button {
            createSession()
        } label: {
            RemoteCreateCapsuleLabel(
                title: "新会话",
                systemImage: "square.and.pencil",
                isLoading: creatingSession
            )
        }
        .buttonStyle(.plain)
        .disabled(store.phase != .connected || project.directory.isEmpty || creatingSession)
        .accessibilityLabel("新会话")
        .accessibilityIdentifier("remote.projectNewSession")
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func createSession() {
        guard !creatingSession, store.phase == .connected, !project.directory.isEmpty else { return }
        creatingSession = true
        _Concurrency.Task {
            let created = await store.createSession(directory: project.directory)
            await MainActor.run {
                creatingSession = false
                if let created {
                    onOpenSession(created)
                } else {
                    toast.show(store.sessionActionError ?? "操作失败")
                }
            }
        }
    }
```

- [ ] **Step 5: 接线 `RemoteComputerView`、`ComputerRootView`**

1. `RemoteComputerView.swift` 的 `RemoteComputerRootView`：
   - 在 `showsCatchUp` 后加 `let onOpenProject: (RemoteProjectRoute) -> Void`，保持其余属性声明顺序：`store`、`isActive`、`showsCatchUp`、`onOpenProject`、`onOpenSession`、`onRepair`、`onAddComputer`。
   - `body` 里把 `RemoteSessionListView(store: store, onOpenSession: ..., onRepair: ..., showsCatchUp: ...)` 换成：

```swift
                RemoteProjectListView(
                    store: store,
                    showsCatchUp: $showsCatchUp,
                    onOpenProject: onOpenProject,
                    onOpenSession: onOpenSession,
                    onRepair: onRepair
                )
```

   - 外层修饰器（`.toolbar(.hidden, for: .navigationBar)`、`.accessibilityIdentifier("remote.home")` 等）和 `store == nil` 的「还没有电脑」分支原样保留；文件顶部注释改为 `/// Computer 第一层：远程项目列表。顶栏由 HomeView 统一绘制。`。

2. `ComputerRootView.swift`：
   - `@Binding var path: [ComputerRoute]`。
   - `NavigationStack(path: $path)` 根内容 `RemoteComputerRootView` 传参：

```swift
            RemoteComputerRootView(
                store: store,
                isActive: isActive,
                showsCatchUp: $showsCatchUp,
                onOpenProject: { path.append(.project($0)) },
                onOpenSession: { path.append(.session($0)) },
                onRepair: onRepair,
                onAddComputer: onAddComputer
            )
```

   - 用单个 `.navigationDestination(for: ComputerRoute.self)` 替换原 `.navigationDestination(for: RemoteSession.self)`：

```swift
            .navigationDestination(for: ComputerRoute.self) { route in
                if let store {
                    switch route {
                    case .project(let project):
                        RemoteSessionListView(
                            store: store,
                            project: project,
                            showsCatchUp: $showsCatchUp,
                            onOpenSession: { path.append(.session($0)) },
                            onRepair: onRepair
                        )
                    case .session(let session):
                        RemoteSessionView(
                            store: store,
                            session: session,
                            onRepair: onRepair,
                            onSessionCreated: { created in
                                path = RemoteSessionPath.replacingCurrent(
                                    in: path, currentID: session.id, with: created
                                )
                            }
                        )
                    }
                }
            }
```

   - 文件头注释改为 `/// Computer 模式的导航栈：项目列表 → 项目会话列表 → 远程会话详情。`。`NavigationStack` 外保留现有的 `.task(id: RemoteComputerRootView.ActivationKey(...))`（含注释）一字不动，确保 push/pop 任何一层都不触发重连或断连。

- [ ] **Step 6: 跑路径与导航生命周期测试确认 GREEN**

Run:

```bash
make generate
set -o pipefail
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteNavigationLifecycleTests \
  -only-testing:FeralTests/RemoteSessionPathTests 2>&1 \
  | grep -E 'error:|✘|Test run with|Executed'
```

Expected: 编译通过，全部测试 PASS（重点：push 项目页时 `api.messagesCalls` 为空且不增加 `infoCalls`；推进会话页加载 `s1` 消息不增加 `infoCalls`；pop 回项目页、pop 回第一层都保持 `.connected` 且不重连）。

- [ ] **Step 7: 跑相关单测回归与 Home UI 测试**

Run（一条 `xcodebuild test` 同时跑多个 target 的 `-only-testing:`）:

```bash
set -o pipefail
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteProjectEntriesTests \
  -only-testing:FeralTests/RemoteSessionGroupingTests \
  -only-testing:FeralTests/RemoteSessionMoveClientTests \
  -only-testing:FeralTests/RemoteSessionMoveStoreTests \
  -only-testing:FeralTests/RemoteMoveSessionTargetTests \
  -only-testing:FeralTests/RemoteSessionManagementClientTests \
  -only-testing:FeralTests/RemoteSessionManagementStoreTests \
  -only-testing:FeralTests/RemoteSessionSearchTests \
  -only-testing:FeralTests/RemoteProjectFlowTests \
  -only-testing:FeralTests/RemoteProjectPickerContentTests \
  -only-testing:FeralTests/RemoteProjectPickerRefreshTests \
  -only-testing:FeralTests/RemoteProjectOrderingTests \
  -only-testing:FeralTests/RemoteSessionPathTests \
  -only-testing:FeralTests/RemoteNavigationLifecycleTests \
  -only-testing:FeralTests/ComputerHomeStoreReuseTests \
  -only-testing:FeralTests/ComputerSingleConnectionTests \
  -only-testing:FeralTests/ComputerProviderSwitchTests \
  -only-testing:FeralUITests/ComputerOnlyHomeUITests 2>&1 \
  | grep -E 'error:|✘|Test run with|Executed|failed'
```

Expected: 命令退出码 0，上述套件全部通过，无 `✘` / `failed`（`ComputerOnlyHomeUITests` 4 个顶栏测试在第一层 `path.isEmpty` 下应原样通过）。

- [ ] **Step 8: 模拟器走查清单（有配对环境时执行；无配对环境至少核对代码路径并在提交说明中注明）**

若本机模拟器已有配对电脑（或在 `ComputerOnlyHomeUITests` 之外手动跑一次 App 连接电脑），逐项点一遍：
1. 第一层出现所有已注册项目（含 0 会话的），未归属会话在底部兜底组；置顶排前；点 `📁` 弹文件树、点 `pin` 只切置顶不进项目，点行主体才进第二层。
2. 第二层标题为项目名、有系统返回键；`⋯` 里 OpenCode 和 Kimi 都能看到 Catch Up（Kimi 本次修复生效）与「显示归档 / 显示进行中」；底部「新会话」不弹项目选择，直接建当前项目会话并推入详情；详情返回回到该项目会话列表。
3. 在第二层长按会话「转移到项目…」（OpenCode）后 toast 出现、该会话从本页消失；返回第一层两个项目计数都更新。
4. 顶栏搜索任意会话 → 点结果进详情 → 返回直接回第一层；扫码深链（若方便触发）→ 进详情 → 返回回第一层。
5. 切 `Kimi Code / Opencode` 分段或切电脑后回到第一层项目列表且重新加载对应电脑数据。

- [ ] **Step 9: Commit**

```bash
git add Feral/Core/Remote/RemoteSessionPath.swift \
  Feral/Features/Home/ComputerHomeModel.swift \
  Feral/App/HomeView.swift \
  Feral/Features/Remote/ComputerRootView.swift \
  Feral/Features/Remote/RemoteComputerView.swift \
  Feral/Features/Remote/RemoteSessionListView.swift \
  FeralTests/RemoteSessionPathTests.swift \
  FeralTests/RemoteNavigationLifecycleTests.swift
git commit -m "feat(remote): switch computer session list to two-level project navigation"
```
