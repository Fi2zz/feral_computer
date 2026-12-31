# OpenCode Contract Reliability (Batch 1, OpenCode) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 修复 Feral 连接 OpenCode V2 server 时的目录加载、模型/Agent 切换、停止、Prompt 附件、SSE 字段、Inbox、表单与权限、转录一致性和 Code Mode `execute` 黑盒问题，使远程接管在 OpenCode v2.6.7（及后续版本）上行为与上游契约一致。

**Architecture:** 以 `RemoteClient`（OpenCode V2 REST/SSE wire 层）和 `RemoteEventDecoder`（SSE 解码层）修复真实接口/事件编解码为主；协议演进一律用「新增带完整参数的 requirement + protocol extension 默认转发旧方法」保护 `FakeRemoteAPI` 与 `KimiBridgeClient` 的 witness；共享状态改动收敛在 `RemoteMonitorStore` 与纯函数 helper（`RemoteMessageMerger`、表单 active 投影、`RemoteCodeModeParser`），OC 与 Kimi 分支严格隔离。

**Tech Stack:** Swift、SwiftUI、Foundation (`URLSession`/`URLComponents`/`JSONEncoder`/`JSONDecoder`)、KimiKit `JSONValue`、Swift Testing (`@Suite`/`@Test`/`#expect`)、`MockRemoteServer`（`URLProtocol`）、`FakeRemoteAPI`、XcodeGen + xcodebuild。

**Spec:** `docs/superpowers/specs/2026-12-31-upstream-contract-reliability-design.md`（实现设计 B1–B5 的 OpenCode 部分；Kimi 部分见姊妹计划 `2026-12-31-kimi-contract-reliability.md`，两份计划先后执行，本计划先行）

## Global Constraints

- **目标版本**：用户本机 OpenCode 为 `v2.6.7`（commit `6ad66a71a`）；本计划所有 OC REST 路径与 SSE 事件在 `v2.6.7` 均已存在。`full_codemode` 默认开启属 HEAD 未发布行为，本计划只按消息/SSE 实际出现的 `metadata.toolCalls` 或 `metadata.files` 自适应渲染。
- **Kimi 兼容与包边界**：绝不修改外部 `KimiKit` 包源码或升级 `project.yml` 中 KimiKit 的 `exactVersion: "0.1.0"`；不破坏 Kimi 的 `replyForm`/`cancelForm`、Kimi `mergeMessages` 分支和 `mergeSubagentSnapshot` 的行为（它们的代码一行不改，只把 OC 分支拆开）。
- **协议演进纪律**：不得直接改 `RemoteAPI` 现有 requirement 的参数个数导致 `FakeRemoteAPI` 编译失败；新增签名必须同时给出 `extension RemoteAPI` 默认转发旧签名的实现。
- **URL 编码纪律**：不得对手工 percent-encode 后的字符串再赋给 `URLComponents.path`（防 `%25` 双编码）；`components.path` 只赋原始路径字符串。
- **OC 404 边界**：OC HTTP 404 判为「交互已失效」只允许出现在 `replyPermission`/`replyForm`/`cancelForm` 三处且限定 `server.provider == .opencode && error.code == nil`，不得改共享 `expiredInteraction` 函数本体。
- **SSE 边界**：`/api/event` 必须设置 `Accept-Encoding: identity`；保持忽略所有 `tui.*` 事件；不得添加 `X-OpenCode-Capabilities: experimental-media-uri`。
- **非目标（不要顺手实现）**：OC `/command` 命令发送、内联 `@`/`/` 补全、OC Skills 激活、OC Revert/Redo UI 按钮、OC `/compact` 按钮、Inbox `PATCH` UI、后台 Shell 实时中心、注意力分级列表 UI 改版、VCS 面板。压缩后**不折叠历史**（与 `GET /message` 一致保留完整历史并显示压缩卡）。
- **测试纪律**：Swift Testing（`import Testing`、`@Test`、`#expect`），凡用 `MockRemoteServer` 的 Suite 标 `.serialized`；新增文件后跑 `make generate`（或 `make build`）自动重新生成工程。
- **构建与测试命令（真实退出码；不用 `make test`，因其末尾 `|| true` 会吞掉失败码）**：
  - 编译：`make build SIM_NAME="iPhone 17"`。
  - 跑指定测试套件（多个套件时重复追加 `-only-testing:FeralTests/<OtherSuite>`）：
    ```bash
    bash -c 'xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug -destination "platform=iOS Simulator,name=iPhone 17" -derivedDataPath .build/DerivedData -only-testing:FeralTests/<SuiteName> > .build/test-plan.log 2>&1; s=$?; tail -n 40 .build/test-plan.log; exit $s'
    ```
- **已核实可直接使用的测试 fixture 与 API**：
  - `RemoteClient(session: MockRemoteServer.session())`；`MockRemoteServer.respond { req in (status, Data(json.utf8)) }` / `.json(str, status:)` / `.reset()` / `.requests` / `.lastRequest` / `MockRemoteServer.body(of: req)`（自动从 `httpBodyStream` 读 body）。
  - `RemoteServer(id: "srv-1", name: "Mac", url: "http://127.0.0.1:4096", token: "tok", provider: .opencode)`。
  - `RemoteCommand(name: "review")`（`description` 有默认值 nil）。
  - `RemoteSession` 用带默认值的 memberwise init：`RemoteSession(id: "s1", projectID: "p", title: "t", directory: "/d", updatedAt: Date(), model: nil, parentID: nil)`（`idleMilliseconds`/`viewedMilliseconds`/`activity` 等可选参数都有默认值，放在声明顺序位置传即可）。
  - `RemoteMessagesPage(messages: [...], nextCursor: nil, contextUsage: nil)`（`nextCursor`/`contextUsage` 有默认值）。
  - `RemoteInboxItem(id: "i1", sessionID: "s", text: "hi", delivery: .queue, isCompaction: false)`。
  - `FakeRemoteAPI` handler 属性：`commandsHandler`, `agentsHandler`, `mcpServersHandler`, `modelsHandler`, `switchModelHandler`, `switchAgentHandler`, `sessionsHandler`, `sessionHandler`, `messagesHandler`, `messageHandler`, `inboxHandler`, `cancelInboxHandler`, `pendingHandler`, `replyPermissionHandler`, `replyFormHandler`, `cancelFormHandler`, `activeHandler`, `promptHandler`；已记录属性 `promptCalls`, `interruptCalls`, `pendingCalls`。
  - Store 是 `@MainActor`，测试选中会话的标准流程（`RemoteMonitorStoreTests.swift` 用法）为：
    ```swift
    let store = RemoteMonitorStore(
        server: server, api: api,
        cache: RemoteCache(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
        defaults: UserDefaults(suiteName: UUID().uuidString)!,
        persistServer: { _ in }, sleep: { _ in }
    )
    await store.connect()
    await store.select("s1")
    ```
    `connect()` 和 `select` 内部会拉 `sessions` / `messagesPage` / `inbox` / `pendingRequests`（Fake 的默认 handler 多数能返回空或对应值；若某个默认抛错，显式给 `pendingHandler`、`inboxHandler`、`messagesHandler` 设上返回空值的闭包）。`store.messages`、`store.inbox`、`store.sendError`、`store.attentionSessionIDs`、`store.activeSessionIDs`、`store.lastTurnOutcomeBySession` 均为 `private(set)` 可直接读断言。
  - 动手前先跑 `make build SIM_NAME="iPhone 17"` 与基线套件 `RemoteClientTests`、`RemoteEventTests`、`RemoteMonitorStoreTests` 确认基线全绿（或记录已知基线失败项）。

## Review Focus

以下 5 个边缘输入/失效模式最容易伤害真实用户，已分别把对应测试写进所属 Task 的 Step 1：

1. **`server.url` 带尾部 `/` 或带反代子路径前缀**（如 `http://host/opencode/`）：请求路径不得出现 `//api` 双斜杠，也不得丢 `/opencode` 前缀 → Task 1 `makeRequestPreservesBasePath`。
2. **`.inboxDelivered` 对应的是 `compaction`/`move` 类型的 inbox 项**（投递后没有对应 user 消息，`GET /message/:id` 返回 nil 或非 user 消息）：不得插入空白/非用户气泡 → Task 6 `inboxDeliveredNonUserIgnored`。
3. **条件字段 B 依赖 A，C 又依赖 B**（级联隐藏链，B 在原始 `answers` 里有残留旧值）：A 不满足时 B 与 C 都必须判 inactive 并从提交字典剔除 → Task 9 `formCascadeHidesDependentFields`。
4. **表单 `when` 条件引用多选字段的自定义 other 文本**（`selection(ids, other)`）：用户只勾「其他」填匹配文本时条件字段应判 active → Task 9 `formWhenMatchesSelectionOther`。
5. **`.richTool` 事件先于任何带 `name` 的事件到达**（如漏掉 `input.started`）：工具先以默认名占位并带 `codeModeCalls`，后续带 `name` 事件只补名称而**不清空**已有 `codeModeCalls` → Task 8 `richToolMergesLateNameWithoutLosingCalls`。

---

### Task 1: OC 网络传输与错误模型基础（B1）

**Files:**
- Modify: `Feral/Core/Remote/RemoteClient.swift:999-1052`（`makeRequest` / `send` / `serverMessage` / `events`）
- Modify: `Feral/Core/Remote/RemoteModels.swift:1277-1308`（`RemoteError`）
- Test: `FeralTests/RemoteClientTransportTests.swift`（新建）

**Interfaces:**
- Consumes: `RemoteClient(session: URLSession)`、`RemoteServer`。
- Produces: `RemoteError.tag: String?`（init 末尾默认参数 `tag: String? = nil`）；`makeRequest` 保留 `server.url` 的 path 前缀；SSE 请求固定 `Accept-Encoding: identity`。

- [ ] **Step 1: 写失败测试**

新建 `FeralTests/RemoteClientTransportTests.swift`：

```swift
import Foundation
import Testing
@testable import Feral

@Suite("OC 传输与错误契约", .serialized)
struct RemoteClientTransportTests {
    private func server(url: String = "http://127.0.0.1:4096") -> RemoteServer {
        RemoteServer(id: "srv-1", name: "Mac", url: url, token: "tok", provider: .opencode)
    }

    @Test("反代 base path 保留且无双重编码/双斜杠")
    func makeRequestPreservesBasePath() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.json(#"{"id":"s1","projectID":"p","time":{"updated":1},"location":{"directory":"/a"},"cost":0}"#)
        let client = RemoteClient(session: MockRemoteServer.session())
        _ = try await client.session(server: server(url: "http://127.0.0.1:4096/opencode/"), id: "s1")
        #expect(MockRemoteServer.lastRequest?.url?.path == "/opencode/api/session/s1")

        MockRemoteServer.json(#"{"location":{"directory":"/中文目录"},"data":[]}"#)
        _ = try await client.listDirectory(server: server(url: "http://127.0.0.1:4096/opencode"), directory: "/中文目录")
        let raw = MockRemoteServer.lastRequest?.url?.absoluteString ?? ""
        #expect(!raw.contains("%25E"))
        #expect(!raw.contains("/opencode//api/"))
    }

    @Test("非 2xx 解析 _tag 与 data.message")
    func errorTagAndDataMessage() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.json(#"{"_tag":"FormNotFoundError","data":{"message":"form gone"}}"#, status: 404)
        let client = RemoteClient(session: MockRemoteServer.session())
        do {
            try await client.cancelForm(server: server(), sessionID: "global", formID: "f1")
            Issue.record("404 应抛错")
        } catch let e as RemoteError {
            #expect(e.statusCode == 404)
            #expect(e.tag == "FormNotFoundError")
            #expect(e.message == "form gone")
        }
    }

    @Test("SSE 请求带 Accept-Encoding: identity")
    func sseDisablesGzip() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.json("data: {\"type\":\"server.connected\"}\n\n")
        let client = RemoteClient(session: MockRemoteServer.session())
        var iterator = client.events(server: server()).makeAsyncIterator()
        _ = try? await iterator.next()
        #expect(MockRemoteServer.lastRequest?.value(forHTTPHeaderField: "Accept-Encoding") == "identity")
    }
}
```

- [ ] **Step 2: 运行测试确认失败（RED）**

Run:
```bash
bash -c 'make generate && xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug -destination "platform=iOS Simulator,name=iPhone 17" -derivedDataPath .build/DerivedData -only-testing:FeralTests/RemoteClientTransportTests > .build/test-plan.log 2>&1; s=$?; tail -n 30 .build/test-plan.log; exit $s'
```
Expected: 非 0 退出，编译报错 `value of type 'RemoteError' has no member 'tag'`（编译 RED 合法），或在先加 `tag` 空壳属性后断言失败。

- [ ] **Step 3: 最小实现**
- `RemoteError` 增加 `var tag: String?` 与 `init` 末尾参数 `tag: String? = nil`（位于 `errorDataJSON` 之后），赋 `self.tag = tag`。
- `RemoteClient.makeRequest`：
  ```swift
  let trimmedBase = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
  components.path = trimmedBase + (path.hasPrefix("/") ? path : "/" + path)
  ```
- `RemoteClient.serverMessage(from:)`：在 `object["error"]["message"]` 之后增加 `object["data"] as? [String: Any]` 的 `message`，再检查 `object["message"]`。
- `RemoteClient.send` 非 2xx 分支：从响应 JSON 解析 `tag = (json?["_tag"] as? String) ?? ((json?["error"] as? [String: Any])?["_tag"] as? String)` 传给 `RemoteError`。
- `RemoteClient.events(server:)`：构造 `request` 后加 `request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")`。

- [ ] **Step 4: 运行测试确认通过（GREEN）并回归相邻套件**

Run: 同 Step 2 命令（去掉 `make generate &&` 并把 `-only-testing:` 改为两个：`-only-testing:FeralTests/RemoteClientTransportTests -only-testing:FeralTests/RemoteClientTests`）。
Expected: 退出码 0，两个 Suite 全部 passed。

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote/RemoteClient.swift Feral/Core/Remote/RemoteModels.swift FeralTests/RemoteClientTransportTests.swift
git commit -m "fix(remote): preserve base path and parse OC error tags"
```

---

### Task 2: OC MCP 解码修复、目录 location 传参与三路独立容错（B2 第 1–2 项）

**Files:**
- Modify: `Feral/Core/Remote/RemoteClient.swift`（`RemoteAPI` 新重载、具体方法、`MCPPayload`）
- Modify: `Feral/Core/Remote/RemoteModels.swift:524-530`（`RemoteMCPServer.errorMessage`）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift:1377-1396`（`refreshCommandCatalog`）与新增 `reloadCommandCatalog`
- Modify: `Feral/Features/Remote/RemoteSessionView.swift`（`moreMenu`/`runControlsMenuSection` 中 `controlError` 重试按钮）
- Modify: `FeralTests/FakeRemoteAPI.swift`
- Test: `FeralTests/RemoteCatalogReliabilityTests.swift`（新建）

**Interfaces:**
- Consumes: `RemoteAPI`、`FakeRemoteAPI`。
- Produces（Task 3 与第二批计划依赖）:
  - `protocol RemoteAPI` 新增 requirements（由 `extension RemoteAPI` 默认转发旧签名实现）：
    - `func commands(server: RemoteServer, directory: String?) async throws -> [RemoteCommand]`
    - `func agents(server: RemoteServer, directory: String?) async throws -> [RemoteAgentInfo]`
    - `func mcpServers(server: RemoteServer, directory: String?) async throws -> [RemoteMCPServer]`
    - `func setMCPConnected(server: RemoteServer, name: String, connected: Bool, directory: String?) async throws`
  - `RemoteMCPServer` 增加 `var errorMessage: String? = nil`。
  - Store 方法：`func reloadCommandCatalog(directory: String? = nil) async`（internal；供 UI 重试、本任务测试以及 Task 3 目录失效事件调用；内部执行目录刷新逻辑并 await 完成）。

- [ ] **Step 1: 写失败测试**

新建 `FeralTests/RemoteCatalogReliabilityTests.swift`：

```swift
import Foundation
import Testing
@testable import Feral

@Suite("OC 目录与 MCP 契约", .serialized)
@MainActor
struct RemoteCatalogReliabilityTests {
    private func server() -> RemoteServer {
        RemoteServer(id: "oc-cat", name: "Mac", url: "http://127.0.0.1:4096", token: "t", provider: .opencode)
    }

    @Test("MCP status 对象解码且不拖垮 commands/agents，三路带 location[directory]")
    func mcpObjectStatusAndCatalogIsolation() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.respond { req in
            switch req.url?.path {
            case "/api/mcp":
                return (200, Data(#"{"location":{"directory":"/proj"},"data":[{"name":"fs","status":{"status":"failed","error":"bad token"}},{"name":"gh","status":{"status":"connected"}}]}"#.utf8))
            case "/api/command":
                return (200, Data(#"{"location":{"directory":"/proj"},"data":[{"name":"review","description":"r"}]}"#.utf8))
            case "/api/agent":
                return (200, Data(#"{"location":{"directory":"/proj"},"data":[{"id":"build","name":"Build"}]}"#.utf8))
            default:
                return (200, Data(#"{"code":0,"data":[]}"#.utf8))
            }
        }
        let api = RemoteClient(session: MockRemoteServer.session())
        let mcp = try await api.mcpServers(server: server(), directory: "/proj")
        #expect(mcp.count == 2)
        #expect(mcp[0].status == "failed")
        #expect(mcp[0].errorMessage == "bad token")
        #expect(mcp[1].isConnected)

        let store = RemoteMonitorStore(
            server: server(), api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            persistServer: { _ in }, sleep: { _ in }
        )
        await store.reloadCommandCatalog(directory: "/proj")
        #expect(store.commands.map(\.name) == ["review"])
        #expect(store.mcpServers.first?.errorMessage == "bad token")
        #expect(store.controlError == nil)
        let catRequests = MockRemoteServer.requests.filter {
            ["/api/mcp", "/api/command", "/api/agent"].contains($0.url?.path ?? "")
        }
        #expect(catRequests.count == 3)
        for req in catRequests {
            let items = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems
            #expect(items?.contains(URLQueryItem(name: "location[directory]", value: "/proj")) == true)
        }
    }

    @Test("MCP 单独失败不再清空 commands 和 agents")
    func catalogPartialFailureKeepsOthers() async throws {
        let api = FakeRemoteAPI()
        api.commandsHandler = { _ in [RemoteCommand(name: "review", description: nil)] }
        api.agentsHandler = { _ in [RemoteAgentInfo(name: "build", description: nil)] }
        api.mcpServersHandler = { _ in throw RemoteError("mcp failed", statusCode: 500) }
        let store = RemoteMonitorStore(
            server: server(), api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            persistServer: { _ in }, sleep: { _ in }
        )
        await store.reloadCommandCatalog(directory: "/proj")
        #expect(store.commands.map(\.name) == ["review"])
        #expect(store.agents.map(\.name) == ["build"])
        #expect(store.controlError != nil)
    }
}
```

- [ ] **Step 2: 运行测试确认失败（RED）**

Run:
```bash
bash -c 'make generate && xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug -destination "platform=iOS Simulator,name=iPhone 17" -derivedDataPath .build/DerivedData -only-testing:FeralTests/RemoteCatalogReliabilityTests > .build/test-plan.log 2>&1; s=$?; tail -n 30 .build/test-plan.log; exit $s'
```
Expected: 编译失败（`mcpServers(server:directory:)` / `reloadCommandCatalog` / `errorMessage` 不存在）。

- [ ] **Step 3: 最小实现**
- 协议新增 4 个 requirement + `extension RemoteAPI` 默认实现转发旧签名（旧签名默认再调新签名传 `nil` —— 注意避免无限递归：**默认 extension 里旧→新和新→旧只能单向转发**。最干净的做法是：在 protocol 里保留旧 requirement 原样不动，新 requirement 的默认 extension 实现调旧方法（忽略 directory）；`RemoteClient` 同时实现新方法和旧方法（旧方法一行调 `try await commands(server: server, directory: nil)` 调自己的新实现）——因为 `RemoteClient` 显式提供了两个方法的 witness，互不递归）。
- `FakeRemoteAPI` 新增可选新参数 handler（默认 nil）并实现新 4 方法：非 nil 时调新 handler，否则调 `self.commandsHandler(server)` 等旧 handler（例如 `var commandsDirHandler: ((RemoteServer, String?) async throws -> [RemoteCommand])? = nil`）。`KimiBridgeClient` 不实现新 4 方法，自动走默认 extension。
- `MCPPayload` 自定义 `init(from:)`：`StatusPayload { status: String, error: String? }` 优先 `try?` 解，再试 String，再否则 `"unknown"`；`errorMessage` 透出到 `RemoteMCPServer`。
- `setMCPConnected`：`guard !name.contains("/")` 否则抛 `RemoteError("MCP 名称包含路径分隔符，请在电脑端管理该服务。")`；path 直接拼 `name` 不预编码，query 带 `location[directory]`（非空时）。
- Store：把 `refreshCommandCatalog` 的实现改为 private 内部方法 `performRefreshCommandCatalog(directory: String?)`，并新增 internal `func reloadCommandCatalog(directory: String? = nil) async { await performRefreshCommandCatalog(directory: directory ?? selectedSession?.directory ?? sessions.first?.directory) }`（把原 `refreshCommandCatalog()` 的私有调用点也改为调 `performRefreshCommandCatalog(directory: selectedSession?.directory ?? sessions.first?.directory)` 或保持无参包装方法）。
  - `performRefreshCommandCatalog`：三路各自 `do/catch`（用 `async let` 返回 `Result<[...], any Error>` 值捕获：在 closure 内 `do { return .success(try await api...) } catch { return .failure(error) }`），全部 `await` 后独立赋值（成功更新，失败保留旧值），全成功 `controlError = nil`，有失败把错误信息拼进 `controlError`。Kimi `kimiGates` 更新逻辑保持原样（`if let kimi = api.kimiFeature` 段不放进 throwing 元组里受 OC 失败影响，保持独立 try/catch）。
  - grep 其它调用 `api.commands` / `api.agents` / `api.mcpServers` / `api.setMCPConnected` 的地方，改为带 `directory` 的新方法（传当前会话/选中会话 `directory`）。
  - `RemoteSessionView`：在 `runControlsMenuSection`（`:1454`）或 `moreMenu` 合适位置加 `if let controlError = store.controlError { Button("重新加载列表（\(controlError)）") { Task { await store.reloadCommandCatalog() } } }`（检查 `controlError` 是否已在别处渲染：若 `grep -n controlError Feral/Features` 已有真实视图显示它，则不重复加，只确保那个视图入口可点重试；若只有死视图 `RemoteFilesView` 则在此处加）。

- [ ] **Step 4: 运行测试确认通过（GREEN）并回归**

Run: `-only-testing:FeralTests/RemoteCatalogReliabilityTests -only-testing:FeralTests/RemoteControlTests` 的 `xcodebuild test` 命令。
Expected: 退出码 0。

- [ ] **Step 5: Commit**
```bash
git add Feral/Core/Remote/RemoteClient.swift Feral/Core/Remote/RemoteModels.swift Feral/Core/Remote/RemoteMonitorStore.swift Feral/Features/Remote/RemoteSessionView.swift FeralTests/FakeRemoteAPI.swift FeralTests/RemoteCatalogReliabilityTests.swift
git commit -m "fix(remote): isolate OC catalog loads and pass directory location"
```

---

### Task 3: OC Agent 切换 id 与过滤、模型 `catalogID` 与 `matches`、放开运行中切换与 selected 事件（B2 第 3–4 项）

**Files:**
- Modify: `Feral/Core/Remote/RemoteClient.swift`（`AgentPayload`、`switchModel`、`agents`）
- Modify: `Feral/Core/Remote/RemoteModels.swift`（`RemoteAgentInfo`、`RemoteModelInfo.matches`）
- Modify: `Feral/Core/Remote/RemoteEvent.swift`
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`（`switchAgent`、`selectableAgents`、SSE `handle`）
- Modify: `Feral/Features/Remote/RemoteSessionView.swift`（`moreMenu` Agent 菜单、模型 ref 读 `currentSession`、删除 `blockModelSwitch` 拦截）
- Test: `FeralTests/RemoteAgentModelReliabilityTests.swift`（新建）、`FeralTests/RemoteEventTests.swift` / `RemoteModelPickerTests.swift`（按需更新断言）

**Interfaces:**
- Consumes: Task 2 的 `reloadCommandCatalog(directory:)`。
- Produces:
  - `RemoteAgentInfo`：`var agentID: String? = nil`、`var mode: String? = nil`、`var hidden: Bool = false`（注意它是隐式 memberwise init，字段声明顺序调整为放在 `name`/`description` 后；`id` 计算属性改为 `agentID ?? name`）。
  - Store `var selectableAgents: [RemoteAgentInfo]`；`switchAgent(_:)` 传 `agent.id`。
  - `RemoteEvent` 新 case：`sessionModelSelected(sessionID: String, model: String?, variant: String?)`、`sessionAgentSelected(sessionID: String, agent: String?)`、`controlCatalogInvalidated`。
  - `RemoteModelInfo.matches(_ ref: String)` 支持 `"providerID/\(catalogID)"`。

- [ ] **Step 1: 写失败测试**

新建 `FeralTests/RemoteAgentModelReliabilityTests.swift`：

```swift
import Foundation
import Testing
@testable import Feral

@Suite("OC Agent 与模型契约", .serialized)
@MainActor
struct RemoteAgentModelReliabilityTests {
    private func server() -> RemoteServer {
        RemoteServer(id: "oc-am", name: "Mac", url: "http://127.0.0.1:4096", token: "t", provider: .opencode)
    }

    private func ocSession(_ id: String) -> RemoteSession {
        RemoteSession(id: id, projectID: "p", title: "t", directory: "/proj", updatedAt: Date(), model: nil, parentID: nil)
    }

    private func makeStore(api: any RemoteAPI) -> RemoteMonitorStore {
        RemoteMonitorStore(
            server: server(), api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            persistServer: { _ in }, sleep: { _ in }
        )
    }

    @Test("AgentPayload 解 id/mode/hidden，store 过滤 subagent/hidden 且 switchAgent 传 agent.id")
    func agentUsesIDAndFilters() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.respond { req in
            let path = req.url?.path ?? ""
            if path == "/api/agent" {
                return (200, Data(#"{"data":[{"id":"build","name":"Build","mode":"primary"},{"id":"plan","name":"Plan","mode":"primary"},{"id":"explore","name":"Explore","mode":"subagent"},{"id":"title","name":"Title","mode":"primary","hidden":true}]}"#.utf8))
            }
            if path.hasSuffix("/agent") && req.httpMethod == "POST" {
                return (204, Data())
            }
            if path == "/api/session" {
                return (200, Data(#"{"data":[{"id":"s1","projectID":"p","time":{"updated":100},"location":{"directory":"/proj"},"model":"prov/cat-model","agent":"build","cost":0}]}"#.utf8))
            }
            if path == "/api/session/active" { return (200, Data(#"{"data":{}}"#)) }
            if path.hasSuffix("/message") { return (200, Data(#"{"data":[],"cursor":{}}"#)) }
            if path.hasSuffix("/inbox") || path.hasSuffix("/permission/request") || path.hasSuffix("/form") {
                return (200, Data(#"{"data":[]}"#))
            }
            return (200, Data("{}".utf8))
        }
        let api = RemoteClient(session: MockRemoteServer.session())
        let store = makeStore(api: api)
        await store.connect()
        await store.select("s1")
        await store.reloadCommandCatalog(directory: "/proj")
        #expect(Set(store.selectableAgents.map(\.id)) == Set(["build", "plan"]))
        let planAgent = try #require(store.selectableAgents.first { $0.id == "plan" })
        #expect(planAgent.name == "Plan")
        MockRemoteServer.reset()
        MockRemoteServer.json("", status: 204)
        await store.switchAgent(planAgent)
        let agentReq = try #require(MockRemoteServer.requests.first { $0.httpMethod == "POST" })
        let body = try JSONSerialization.jsonObject(with: MockRemoteServer.body(of: agentReq)!) as? [String: Any]
        #expect(body?["agent"] as? String == "plan")
        #expect(store.sessions.first(where: { $0.id == "s1" })?.agent == "plan")
    }

    @Test("模型切换 body 用 catalogID，matches 支持 providerID/catalogID，store 本地回写一致")
    func switchModelUsesCatalogID() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.json("", status: 204)
        let api = RemoteClient(session: MockRemoteServer.session())
        let m = RemoteModelInfo(providerID: "prov", modelID: "api-model", name: "M", catalogID: "cat-model")
        try await api.switchModel(server: server(), sessionID: "s1", model: m, variant: "high")
        let json = try JSONSerialization.jsonObject(with: MockRemoteServer.body(of: MockRemoteServer.lastRequest)!) as? [String: Any]
        let modelRef = json?["model"] as? [String: Any]
        #expect(modelRef?["id"] as? String == "cat-model")
        #expect(modelRef?["variant"] as? String == "high")
        #expect(m.matches("prov/cat-model"))
        #expect(m.matches("prov/api-model"))

        let fake = FakeRemoteAPI()
        fake.switchModelHandler = { _, _, _, _ in }
        fake.sessionsHandler = { _ in [self.ocSession("s1")] }
        fake.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
        fake.pendingHandler = { _, _, _ in RemotePendingRequests() }
        fake.inboxHandler = { _, _ in [] }
        let store = makeStore(api: fake)
        await store.connect()
        await store.select("s1")
        await store.switchModel(m, variant: "high")
        #expect(store.sessions.first(where: { $0.id == "s1" })?.model == "prov/cat-model")
    }

    @Test("运行中切换模型不被 blockModelSwitch 拦截")
    func midTurnModelSwitchNotBlocked() async throws {
        let fake = FakeRemoteAPI()
        var switched = 0
        fake.switchModelHandler = { _, _, _, _ in switched += 1 }
        fake.sessionsHandler = { _ in [self.ocSession("s1")] }
        fake.activeHandler = { _ in ["s1"] }
        fake.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
        fake.pendingHandler = { _, _, _ in RemotePendingRequests() }
        fake.inboxHandler = { _, _ in [] }
        let store = makeStore(api: fake)
        await store.connect()
        await store.select("s1")
        #expect(store.activeSessionIDs.contains("s1"))
        await store.switchModel(RemoteModelInfo(providerID: "prov", modelID: "m", name: "M", catalogID: "c"), variant: nil)
        #expect(switched == 1)
    }

    @Test("selected 与目录失效事件解码并驱动 sessions 更新")
    func selectedEventsDecodeAndApply() async throws {
        #expect(try RemoteEventDecoder.decode(#"{"type":"session.model.selected","data":{"sessionID":"s1","model":{"id":"cat-x","providerID":"prov","variant":"default"}}}"#) == .sessionModelSelected(sessionID: "s1", model: "prov/cat-x", variant: nil))
        #expect(try RemoteEventDecoder.decode(#"{"type":"session.agent.selected","data":{"sessionID":"s1","agent":"plan"}}"#) == .sessionAgentSelected(sessionID: "s1", agent: "plan"))
        #expect(try RemoteEventDecoder.decode(#"{"type":"agent.updated","data":{}}"#) == .controlCatalogInvalidated)
        #expect(try RemoteEventDecoder.decode(#"{"type":"command.updated","data":{}}"#) == .controlCatalogInvalidated)
        #expect(try RemoteEventDecoder.decode(#"{"type":"model.updated","data":{}}"#) == .modelsInvalidated)

        let fake = FakeRemoteAPI()
        fake.sessionsHandler = { _ in [self.ocSession("s1")] }
        fake.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
        fake.pendingHandler = { _, _, _ in RemotePendingRequests() }
        fake.inboxHandler = { _, _ in [] }
        let store = makeStore(api: fake)
        await store.connect()
        await store.select("s1")
        store.handle(.sessionModelSelected(sessionID: "s1", model: "prov/cat-x", variant: nil))
        store.handle(.sessionAgentSelected(sessionID: "s1", agent: "plan"))
        #expect(store.sessions.first(where: { $0.id == "s1" })?.model == "prov/cat-x")
        #expect(store.sessions.first(where: { $0.id == "s1" })?.agent == "plan")
    }
}
```
（其中 `midTurnModelSwitchNotBlocked` 测的是 store 层 `switchModel` 未被拦；View 层的 `selectModel`/`selectVariant` 拦截在 Step 3 删除，同时 grep `FeralTests` 中是否已有断言「运行中切换被 block」的测试，若有改为断言新行为。）

- [ ] **Step 2: 运行测试确认失败（RED）**
Run: `make generate` 后跑 `-only-testing:FeralTests/RemoteAgentModelReliabilityTests`。
Expected: 编译失败（新字段/新 case 不存在）。

- [ ] **Step 3: 最小实现**
- `AgentPayload` 补 `id`/`mode`/`hidden`；`RemoteAgentInfo` 补 3 个字段（放在 `description` 后，给默认值 nil/false），`id` 改为 `{ agentID ?? name }`。检查全库 `RemoteAgentInfo(...)` 调用点（`RemoteClient` 映射填上 `agentID/mode/hidden`；若有其它构造点不受影响）。
- `RemoteModelInfo.matches` 增加 `"providerID/\(catalogID)"` 比较。
- `RemoteClient.switchModel` 的 `id` 改为 `model.catalogID ?? model.modelID`。
- Store `switchModel`（`:1403`）本地成功回写 `sessions[index].model` 为 `model.explicitID ?? "\(model.providerID)/\(model.catalogID ?? model.modelID)"`（`providerID` 为空时只写 `model.catalogID ?? model.modelID`）；`switchAgent`（`:1501`）传 `agent.id` 并回写 `agent.id`；增加 `selectableAgents`。
- `RemoteEvent` 加 3 个新 case；decoder 处理 `session.model.selected`、`session.agent.selected`、`agent.updated`/`command.updated`（→ `.controlCatalogInvalidated`）、`model.updated`（→ `.modelsInvalidated`）。`ModelRef` 定义在 `RemoteEvent.swift` 内部。Store `handle` 更新 `sessions[index]` 对应字段（`.controlCatalogInvalidated` 用 store 新加的 `catalogInvalidatedTask` 防抖（`sleep(0.3)` 用注入的 `self.sleep`）调 `await reloadCommandCatalog()`）。
- `RemoteSessionView`：删除 `selectModel`/`selectVariant` 中的 `blockModelSwitch()` 拦截（`blockModelSwitch` 无引用则删）；模型 ref/variant 读取改为 `currentSession?.model ?? session.model` / `currentSession?.modelVariant ?? session.modelVariant`；`moreMenu` 中 `:1245` 的只读 Agent `Label` 在非 Kimi 且 `!store.selectableAgents.isEmpty` 时改成 `Menu`（label 显示 `currentSession?.agent ?? session.agent ?? "Agent"`，子项列 `store.selectableAgents`、标题 `name`、`currentAgent == agent.id` 打勾、点击 `Task { await store.switchAgent(agent) }`），否则保留原 `Label`。不要改任何 Kimi 分支 UI。

- [ ] **Step 4: 运行测试确认通过（GREEN）并回归**
Run: `-only-testing:FeralTests/RemoteAgentModelReliabilityTests -only-testing:FeralTests/RemoteEventTests -only-testing:FeralTests/RemoteModelPickerTests -only-testing:FeralTests/RemoteControlTests`。
Expected: 退出码 0（若旧测试断言 `modelID` 切换或运行中拦截，更新为新契约并核对是 OC 而非 Kimi）。

- [ ] **Step 5: Commit**
```bash
git add Feral/Core/Remote/RemoteClient.swift Feral/Core/Remote/RemoteModels.swift Feral/Core/Remote/RemoteEvent.swift Feral/Core/Remote/RemoteMonitorStore.swift Feral/Features/Remote/RemoteSessionView.swift FeralTests/RemoteAgentModelReliabilityTests.swift FeralTests/RemoteEventTests.swift FeralTests/RemoteModelPickerTests.swift
git commit -m "fix(remote): fix OC model and agent switching ids and sync selected events"
```

---

### Task 4: OC 会话列表游标分页拉全（B2 第 5 项）

**Files:**
- Modify: `Feral/Core/Remote/RemoteClient.swift`（`sessions`/`archivedSessions`/`sessionsPage`/`fetchSessions`、`SessionsPayload`）
- Test: `FeralTests/RemoteSessionPaginationTests.swift`（新建）

**Interfaces:**
- Consumes: `getRaw`。
- Produces: `RemoteClient.sessionsPage(server:cursor:pageSize:)` 实现；`sessions` / `archivedSessions` 内部自动拉全所有页（最多 10 页安全阀）。store `performRefresh` 不改。

- [ ] **Step 1: 写失败测试**

新建 `FeralTests/RemoteSessionPaginationTests.swift`：

```swift
import Foundation
import Testing
@testable import Feral

@Suite("OC 会话分页契约", .serialized)
struct RemoteSessionPaginationTests {
    private func server() -> RemoteServer {
        RemoteServer(id: "pg", name: "Mac", url: "http://127.0.0.1:4096", token: "t")
    }

    private static func itemJSON(_ id: String) -> String {
        "{\"id\":\"\(id)\",\"projectID\":\"p\",\"time\":{\"updated\":1},\"location\":{\"directory\":\"/a\"},\"cost\":0}"
    }

    @Test("sessionsPage 首页带过滤条件，翻页只带 limit 与 cursor")
    func sessionsPageCursors() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.respond { req in
            let q = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let cursor = q.first(where: { $0.name == "cursor" })?.value
            if cursor == nil {
                #expect(q.contains(URLQueryItem(name: "parentID", value: "null")))
                #expect(q.contains(URLQueryItem(name: "order", value: "desc")))
                return (200, "{\"data\":[\(Self.itemJSON("s1")),\(Self.itemJSON("s2"))],\"cursor\":{\"next\":\"c2\"}}")
            }
            #expect(cursor == "c2")
            #expect(q.contains(where: { $0.name == "order" }) == false)
            return (200, "{\"data\":[\(Self.itemJSON("s3"))],\"cursor\":{}}")
        }
        let client = RemoteClient(session: MockRemoteServer.session())
        let p1 = try await client.sessionsPage(server: server(), cursor: nil, pageSize: 2)
        #expect(p1.items.map(\.id) == ["s1", "s2"])
        #expect(p1.nextCursor == "c2")
        let p2 = try await client.sessionsPage(server: server(), cursor: "c2", pageSize: 2)
        #expect(p2.items.map(\.id) == ["s3"] && p2.nextCursor == nil)
    }

    @Test("sessions 自动翻完所有页并按 id 去重")
    func sessionsFetchAllPages() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.respond { req in
            let cursor = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "cursor" })?.value
            switch cursor {
            case nil: return (200, "{\"data\":[\(Self.itemJSON("a")),\(Self.itemJSON("b"))],\"cursor\":{\"next\":\"n2\"}}")
            case "n2": return (200, "{\"data\":[\(Self.itemJSON("b")),\(Self.itemJSON("c"))],\"cursor\":{\"next\":\"n3\"}}")
            default: return (200, "{\"data\":[\(Self.itemJSON("d"))],\"cursor\":{}}")
            }
        }
        let all = try await RemoteClient(session: MockRemoteServer.session()).sessions(server: server())
        #expect(all.map(\.id) == ["a", "b", "c", "d"])
    }
}
```

- [ ] **Step 2: 运行测试确认失败（RED）**
Run: `make generate` 后跑 `-only-testing:FeralTests/RemoteSessionPaginationTests`。
Expected: `sessions` 只返回 `["a", "b"]`（断言失败）。

- [ ] **Step 3: 最小实现**
- `SessionsPayload` 增加 `struct Cursor: Decodable { var next: String? }; var cursor: Cursor?`。
- `RemoteClient` 实现 `func sessionsPage(server: RemoteServer, cursor: String?, pageSize: Int) async throws -> (items: [RemoteSession], nextCursor: String?)`：首页 query 带 `limit=pageSize, parentID="null", archived="false", order="desc"`；翻页只带 `limit` 与 `cursor`；返回过滤 `parentID == nil` 后的数组和 `next`（空串转 nil）。
- `fetchSessions(server:archived:search:)` 改为循环最多 10 页：`limit=100`，首页 query 带 `parentID="null", archived, order="desc"` 及可选 `search`，后续页只带 `limit` 与 `cursor`；维护 `seenIDs: Set<String>` 去重；`nextCursor` 为空或与前值相同则终止。store 无需改动。

- [ ] **Step 4: 运行测试确认通过（GREEN）并回归**
Run: `-only-testing:FeralTests/RemoteSessionPaginationTests -only-testing:FeralTests/RemoteClientTests`。
Expected: 退出码 0。

- [ ] **Step 5: Commit**
```bash
git add Feral/Core/Remote/RemoteClient.swift FeralTests/RemoteSessionPaginationTests.swift
git commit -m "fix(remote): paginate OC session listing beyond first page"
```

---

### Task 5: OC Prompt 结构化附件、receipt、interrupt、SSE 字段与字符串 input 防炸（B3 第 1–5 项 + ToolInput 基础）

**Files:**
- Create: `Feral/Core/Remote/RemoteToolInputPayload.swift`（共享非抛出解码 struct）
- Modify: `Feral/Core/Remote/RemoteClient.swift`（`prompt` / `promptReceipt` / `interrupt` / `inbox` / `inboxItem` / `ToolStatePayload.input`）
- Modify: `Feral/Core/Remote/RemoteEvent.swift`（`Envelope.Payload` 补 `requestID`/`delivery`，`permission.replied`、`delivery.changed`、`inbox.enqueued` 映射，工具 `.tool` 的 `input` 填 `p.input?.jsonText`）
- Modify: `Feral/Core/Remote/RemoteModels.swift` 或新建小文件放 `RemoteInboxMapping`（供 REST 与 SSE 共用的纯映射）
- Test: `FeralTests/RemotePromptInboxContractTests.swift`（新建）、`FeralTests/RemoteEventTests.swift`（更新旧 `permission.replied` 样例 `"id":"p1"` → `"requestID":"p1"`，以及工具 `.tool` 的 `input` 预期非 nil）

**Interfaces:**
- Consumes: `RemoteInboxItem(id:sessionID:text:delivery:isCompaction:)`、`KimiKit.JSONValue`。
- Produces:
  - `nonisolated struct RemoteToolInputPayload: Decodable { var description: String?; var agent: String?; var subagentType: String?; var jsonText: String? }`（internal、非 private，init 不抛错；`subagentType` 对应 JSON `"subagent_type"`）。`ToolStatePayload.input` 与 SSE `Envelope.Payload.input` 均使用它。
  - `enum RemoteInboxMapping { static func make(type: String, text: String?, delivery: String?, id: String, sessionID: String) -> RemoteInboxItem }`（internal 静态纯函数）。

- [ ] **Step 1: 写失败测试**

新建 `FeralTests/RemotePromptInboxContractTests.swift`：

```swift
import Foundation
import Testing
@testable import Feral

@Suite("OC Prompt 与 Inbox 契约", .serialized)
struct RemotePromptInboxContractTests {
    private func server() -> RemoteServer {
        RemoteServer(id: "p1", name: "Mac", url: "http://127.0.0.1:4096", token: "t")
    }

    @Test("非图片文件写结构化 file:// uri 且 text 不重复拼路径，queue receipt 解析为 queued")
    func promptFilesAndReceipt() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.json(#"{"data":{"id":"msg_client1","sessionID":"s","type":"user","delivery":"queue","payload":{"text":"看这里"}}}"#)
        let client = RemoteClient(session: MockRemoteServer.session())
        let files = [RemoteFileReference(name: "main.swift", mime: "text/x-swift", path: "/proj/Sources/main.swift")]
        let receipt = try await client.prompt(
            server: server(), sessionID: "s", text: "看这里",
            images: [], files: files, delivery: .queue, messageID: "msg_client1"
        )
        #expect(receipt.promptID == "msg_client1")
        #expect(receipt.status == .queued)
        let json = try JSONSerialization.jsonObject(with: MockRemoteServer.body(of: MockRemoteServer.lastRequest)!) as? [String: Any]
        #expect(json?["text"] as? String == "看这里")
        let fileArr = json?["files"] as? [[String: Any]]
        #expect(fileArr?.first?["uri"] as? String == "file:///proj/Sources/main.swift")
    }

    @Test("interrupt 不带 resume 且 interrupted=false 不抛错")
    func interruptWithoutResume() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.json(#"{"interrupted":false}"#)
        let client = RemoteClient(session: MockRemoteServer.session())
        try await client.interrupt(server: server(), sessionID: "s1")
        let comps = URLComponents(url: MockRemoteServer.lastRequest!.url!, resolvingAgainstBaseURL: false)
        #expect(comps?.queryItems?.contains(where: { $0.name == "resume" }) != true)
    }

    @Test("REST 与 SSE inbox 四种类型统一映射且带 sessionID")
    func inboxFourTypesMapping() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.json(#"{"data":[{"id":"i1","type":"compaction","payload":{},"delivery":"queue"},{"id":"i2","type":"move","payload":{},"delivery":"queue"},{"id":"i3","type":"user","payload":{"text":"hi"},"delivery":"steer"}]}"#)
        let client = RemoteClient(session: MockRemoteServer.session())
        let items = try await client.inbox(server: server(), sessionID: "s1")
        #expect(items.count == 3)
        #expect(items[0].isCompaction == true && items[0].text == "压缩会话上下文")
        #expect(items[1].isCompaction == false && items[1].text == "迁移会话目录")
        #expect(items.allSatisfy { $0.sessionID == "s1" })

        let ev = try RemoteEventDecoder.decode(#"{"type":"session.inbox.enqueued","data":{"sessionID":"s1","inboxID":"i1","item":{"type":"compaction","payload":{},"delivery":"queue"}}}"#)
        #expect(ev == .inboxEnqueued(RemoteInboxItem(id: "i1", sessionID: "s1", text: "压缩会话上下文", delivery: .queue, isCompaction: true)))
    }

    @Test("SSE permission.replied 读 requestID，delivery.changed 读顶层 delivery")
    func sseFixedFields() throws {
        #expect(try RemoteEventDecoder.decode(#"{"type":"permission.replied","data":{"sessionID":"s","requestID":"per_1","reply":"once"}}"#) == .permissionReplied(sessionID: "s", requestID: "per_1"))
        #expect(try RemoteEventDecoder.decode(#"{"type":"session.inbox.delivery.changed","data":{"sessionID":"s","inboxID":"i1","delivery":"steer"}}"#) == .inboxDeliveryChanged(sessionID: "s", inputID: "i1", delivery: .steer))
    }

    @Test("message.list 含字符串 input 的 streaming 工具行也能整页解码并透出 input")
    func streamingStringInputDecodes() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.json(#"{"data":[{"id":"m1","type":"assistant","time":{"created":1},"content":[{"type":"tool","id":"t1","name":"bash","state":{"status":"streaming","input":"{\"comm"}}]}],"cursor":{}}"#)
        let client = RemoteClient(session: MockRemoteServer.session())
        let page = try await client.messagesPage(server: server(), sessionID: "s1", cursor: nil)
        #expect(page.messages.count == 1)
        #expect(page.messages.first?.tools.first?.input == #"{"comm"#)
    }

    @Test("SSE tool.called 的 input 透传到 .tool input 参数")
    func toolCalledInputInSSE() throws {
        let ev = try RemoteEventDecoder.decode(#"{"type":"session.tool.called","data":{"sessionID":"s","assistantMessageID":"m","id":"t1","input":{"command":"ls"}}}"#)
        guard case let .tool(_, _, tid, _, _, _, input, _) = ev else {
            Issue.record("应为 .tool，实际 \(String(describing: ev))"); return
        }
        #expect(tid == "t1" && (input ?? "").contains("ls"))
    }
}
```

同步更新 `FeralTests/RemoteEventTests.swift`：
- `permission.replied` 测试输入改为 `"requestID":"p1"`。
- 既有 `session.tool.called` / `input.started` 断言：仅 `called` 带非空 `input` 时 `input` 参数变为非 nil JSON 字符串（`input.started` 无 `input` 字段仍为 `nil`，`success` 无 `input` 仍为 `nil` —— 更新对应的那一条 `called` 断言或把该用例的 `input` 断言改为按 payload 有无 `input` 判断）。先读 `RemoteEventTests.swift` 现有 `toolEvents` 用例后精准修改对应行。

- [ ] **Step 2: 运行测试确认失败（RED）**
Run: `make generate` 后跑 `-only-testing:FeralTests/RemotePromptInboxContractTests -only-testing:FeralTests/RemoteEventTests`。
Expected: 非 0 退出，各断言失败（文件没进 `files`、receipt `.running`、interrupt 带 `resume`、`requestID` 为 nil、字符串 `input` 解码失败）。

- [ ] **Step 3: 最小实现**
- 新建 `RemoteToolInputPayload.swift`：`nonisolated struct RemoteToolInputPayload: Decodable`（字段 `description/agent/subagentType/jsonText`），自定义非抛出 `init(from:)`：`let single = try decoder.singleValueContainer()`；`if let dict = try? single.decode([String: JSONValue].self)`：从 `dict` 的 `.string` 值取 `description/agent` 和 `subagent_type` 填 `subagentType`，`jsonText` 用 `JSONEncoder` compact 序列化 `dict` 得到的字符串（`jsonText` 截断 4000 字）并确保解码 `CodingKeys` 的 `subagentType = "subagent_type"`；`else if let raw = try? single.decode(String.self)`：`jsonText = String(raw.prefix(4000))`；否则全 nil。
  - 把 `RemoteClient.swift` 的私有 `ToolInputPayload` 替换引用为 `RemoteToolInputPayload`（删除旧私有 `ToolInputPayload` 定义），`ToolStatePayload.input` 改为 `RemoteToolInputPayload?`；把 `RemoteEvent.swift` 里嵌套 `ToolInput` 也换成 `RemoteToolInputPayload`（替换 `p.input?.agent` 引用处为 `p.input?.agent` 同名字段，字段名保持 `description`/`agent`/`subagentType` 一致）。
- `RemoteClient.prompt`：`fileItems` 由 `files` 中 `path` 非空项构造 `Body.File(uri: URL(fileURLWithPath: file.path).absoluteString, name: file.name)`；`Body.files` 为 `imageFiles + fileItems`（空则 nil）；`Body.text = text`；`metadata.attachments` 保留 `files`。`message(from:)` user 分支补传 `createdMilliseconds: payload.time?.created`。
- `promptReceipt` 改签名 `private static func promptReceipt(data: Data, messageID: String, requestedDelivery: RemoteDelivery?) -> RemotePromptReceipt`：`Payload` 解 `{id, delivery, status}`（支持 `{data:...}` 或裸对象），`status` 若 `payload.status` 是 `"blocked"`/`"failed"` 则取对应，否则 `receiptDelivery == .queue ? .queued : .running`；`userMessageID = payload.id`（nil 或空串时回退 `messageID` —— 注意 `openCodeHasPrompt` 对账用 messageID 查 `/message/:id`，两者在 OC 投递后一致；`receipt.promptID` 保持 `messageID` 与 outbox 去重键一致以免 outbox 清理逻辑不匹配：`promptID` 用 `payload.id ?? messageID` 并在测试中已一致）。
- `interrupt` query 改为 `[]`，忽略返回值。
- `RemoteInboxMapping.make(...)`（放新小文件 `Feral/Core/Remote/RemoteInboxMapping.swift`）供 `RemoteClient.inbox` 与 SSE `inbox.enqueued` 共用：`compaction` → `"压缩会话上下文"` + `isCompaction: true`；`move` → `"迁移会话目录"` + `isCompaction: false`；`user`/`synthetic` → 原 `text ?? ""`；`sessionID` 统一传入（SSE 传 `p.sessionID`，`inboxID` 兜底 id 逻辑放在调用处传入映射）。
- `Envelope.Payload` 加 `requestID`、`delivery` 顶层字段；`permission.replied` 读 `requestID`；`delivery.changed` 读 `payload?.delivery ?? payload?.item?.delivery`。SSE 工具 `.tool` 的 `input` 参数改为 `p.input?.jsonText`（`input.started` 时 nil）。

- [ ] **Step 4: 运行测试确认通过（GREEN）并回归**
Run: `-only-testing:FeralTests/RemotePromptInboxContractTests -only-testing:FeralTests/RemoteEventTests -only-testing:FeralTests/RemoteFileSendTests -only-testing:FeralTests/RemoteMonitorStoreTests`。
Expected: 退出码 0。

- [ ] **Step 5: Commit**
```bash
git add Feral/Core/Remote/RemoteClient.swift Feral/Core/Remote/RemoteEvent.swift Feral/Core/Remote/RemoteToolInputPayload.swift Feral/Core/Remote/RemoteInboxMapping.swift FeralTests/RemotePromptInboxContractTests.swift FeralTests/RemoteEventTests.swift
git commit -m "fix(remote): fix OC prompt files, interrupt resume flag and SSE inbox fields"
```

---

### Task 6: OC 投递补消息、统一 Attention 维护与 compaction/synthetic/skill 消息补齐（B3 第 5–7 部分）

**Files:**
- Create: `Feral/Core/Remote/RemoteMessageMerge.swift`（纯函数工具枚举 `RemoteMessageMerger`，本任务先实现 `upsertDeliveredMessage`）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`（`.inboxDelivered` 拆分、Attention 本地即时修正与非选中 OC 防抖快照、新静态映射接入）
- Modify: `Feral/Core/Remote/RemoteClient.swift`（`MessagePayload` 补字段、`ErrorPayload.type`、`message(from:)` 新类型与真实错误）
- Test: `FeralTests/RemoteInboxAttentionTests.swift`（新建）、`FeralTests/RemoteClientMessageTypesTests.swift`（新建）

**Interfaces:**
- Consumes: Task 5 的 `RemoteInboxMapping.make`。
- Produces（Task 7 继续扩展 `RemoteMessageMerger`）：
  - `enum RemoteMessageMerger { static func upsertDeliveredMessage(current: [RemoteMessage], fetched: RemoteMessage) -> [RemoteMessage] }`（internal 纯函数）。
  - Store 私有 `scheduleAttentionCheckForOC(sessionID: String, directory: String)`（在 `RemoteMonitorStore.swift` 类内）。

- [ ] **Step 1: 写失败测试**

新建 `FeralTests/RemoteInboxAttentionTests.swift`：

```swift
import Foundation
import Testing
@testable import Feral

@Suite("OC Inbox 投递与 Attention", .serialized)
@MainActor
struct RemoteInboxAttentionTests {
    private func server() -> RemoteServer {
        RemoteServer(id: "oc-att", name: "Mac", url: "http://127.0.0.1:4096", token: "t", provider: .opencode)
    }

    private func session(_ id: String) -> RemoteSession {
        RemoteSession(id: id, projectID: "p", title: id, directory: "/proj", updatedAt: Date(), model: nil, parentID: nil)
    }

    private func perm(_ id: String, sessionID: String) -> RemotePermissionRequest {
        RemotePermissionRequest(id: id, sessionID: sessionID, action: "shell", resources: ["ls"])
    }

    private func makeStore(api: FakeRemoteAPI) -> RemoteMonitorStore {
        RemoteMonitorStore(
            server: server(), api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            persistServer: { _ in }, sleep: { _ in }
        )
    }

    private func pump(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("upsertDeliveredMessage 纯函数按 id 幂等并按时间插入")
    func upsertPureFunction() {
        let m1 = RemoteMessage(id: "u1", role: .user, text: "第一条", createdMilliseconds: 10)
        let m3 = RemoteMessage(id: "a3", role: .assistant, text: "第三条", createdMilliseconds: 30)
        let inserted = RemoteMessageMerger.upsertDeliveredMessage(current: [m1, m3], fetched: RemoteMessage(id: "u2", role: .user, text: "第二条", createdMilliseconds: 20))
        #expect(inserted.map(\.id) == ["u1", "u2", "a3"])
        let same = RemoteMessageMerger.upsertDeliveredMessage(current: inserted, fetched: RemoteMessage(id: "u2", role: .user, text: "第二条", createdMilliseconds: 20))
        #expect(same.map(\.id) == ["u1", "u2", "a3"])
        let placeholder = RemoteMessage(id: "u4", role: .user, text: "", createdMilliseconds: 40)
        let replaced = RemoteMessageMerger.upsertDeliveredMessage(current: [placeholder], fetched: RemoteMessage(id: "u4", role: .user, text: "正文", createdMilliseconds: 40))
        #expect(replaced.count == 1 && replaced.first?.text == "正文")
    }

    @Test("inboxDelivered 拉取 user 消息插入；inboxDeliveredNonUserIgnored（nil 或非 user 不插入）")
    func inboxDeliveredNonUserIgnored() async throws {
        let api = FakeRemoteAPI()
        api.sessionsHandler = { _ in [self.session("s1")] }
        api.sessionHandler = { _, _ in self.session("s1") }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
        api.pendingHandler = { _, _, _ in RemotePendingRequests() }
        api.inboxHandler = { _, _ in [
            RemoteInboxItem(id: "u1", sessionID: "s1", text: "电脑插话", delivery: .steer, isCompaction: false),
            RemoteInboxItem(id: "mv1", sessionID: "s1", text: "迁移会话目录", delivery: .queue, isCompaction: false),
        ] }
        var msgCalls = 0
        api.messageHandler = { _, _, mid in
            msgCalls += 1
            if mid == "u1" { return RemoteMessage(id: "u1", role: .user, text: "电脑插话", createdMilliseconds: 50) }
            return nil // mv1 不存在 user 消息
        }
        let store = makeStore(api: api)
        await store.connect()
        await store.select("s1")
        await pump { store.inbox.count == 2 }

        store.handle(.inboxDelivered(sessionID: "s1", inputID: "u1"))
        await pump { store.messages.contains(where: { $0.id == "u1" }) }
        #expect(store.messages.filter { $0.id == "u1" }.count == 1)
        #expect(!store.inbox.contains { $0.id == "u1" })

        store.handle(.inboxDelivered(sessionID: "s1", inputID: "mv1"))
        await pump { msgCalls >= 2 && !store.inbox.contains { $0.id == "mv1" } }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(store.messages.count == 1)
        #expect(store.messages.first?.id == "u1")
    }

    @Test("同会话回掉 1/2 张卡不提前清 attention，清空后清除；非选中会话由 OC 快照校准且失败保留")
    func attentionLifecycle() async throws {
        let api = FakeRemoteAPI()
        api.sessionsHandler = { _ in [self.session("s1"), self.session("s2")] }
        api.sessionHandler = { _, id in self.session(id) }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: []) }
        api.inboxHandler = { _, _ in [] }
        var remaining: [RemotePermissionRequest] = [perm("p1", sessionID: "s1"), perm("p2", sessionID: "s1")]
        var nonSelectedRemaining: [RemotePermissionRequest] = [perm("p3", sessionID: "s2")]
        var failFetch = false
        api.pendingHandler = { _, sessionID, _ in
            if sessionID == "s1" { return RemotePendingRequests(permissions: remaining.filter { $0.sessionID == "s1" || $0.sessionID.hasPrefix("child"), forms: [] }) }
            if sessionID == "s2" { return RemotePendingRequests(permissions: nonSelectedRemaining, forms: []) }
            return RemotePendingRequests()
        }
        api.pendingHandler = { _, sessionID, _ in
            if failFetch { throw RemoteError("offline") }
            if sessionID == "s1" { return RemotePendingRequests(permissions: remaining.filter { $0.sessionID == "s1" }, forms: []) }
            if sessionID == "s2" { return RemotePendingRequests(permissions: nonSelectedRemaining, forms: []) }
            return RemotePendingRequests()
        }
        api.replyPermissionHandler = { _, _, reqID, _, _ in
            remaining.removeAll { $0.id == reqID }
        }
        let store = makeStore(api: api)
        await store.connect()
        await store.select("s1")
        await pump { store.pendingPermissions.count == 2 && store.attentionSessionIDs.contains("s1") }

        // 非选中会话 s2 也通过事件被标 attention（模拟电脑端另一会话有审批）
        nonSelectedRemaining = [perm("p3", sessionID: "s2")]
        store.handle(.permissionAsked(sessionID: "s2"))
        await pump { store.attentionSessionIDs.contains("s2") }

        // 回掉 2 张中的 1 张：刷新后仍剩 p2，不应误清 attention
        await store.replyPermission(perm("p1", sessionID: "s1"), decision: .once)
        await pump { store.pendingPermissions.count == 1 }
        #expect(store.attentionSessionIDs.contains("s1"))

        // 回掉最后一张：清除
        remaining = []
        await store.replyPermission(perm("p2", sessionID: "s1"), decision: .once)
        await pump { !store.attentionSessionIDs.contains("s1") }
        #expect(!store.attentionSessionIDs.contains("s1"))

        // 非选中会话 s2 在电脑端回掉（SSE 只来 replied）：快照 pendingHandler 为空 → 清掉 attention
        nonSelectedRemaining = []
        store.handle(.permissionReplied(sessionID: "s2", requestID: "p3"))
        await pump { !store.attentionSessionIDs.contains("s2") }
        #expect(!store.attentionSessionIDs.contains("s2"))

        // 非选中会话重新亮起来后，若快照失败（failFetch=true）且本地无已知卡 → 保留旧 attention 不误删
        store.handle(.permissionAsked(sessionID: "s2"))
        await pump { store.attentionSessionIDs.contains("s2") }
        failFetch = true
        store.handle(.permissionReplied(sessionID: "s2", requestID: "other"))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(store.attentionSessionIDs.contains("s2"))
    }
}
```
注意：上面 `perm("p1"...)` 作为 `replyPermission` 入参传的是单条结构体，`store.replyPermission` 后本地按 id 删卡不影响其它 id —— 测试中 `pendingHandler` 按 `sessionID` 精确过滤（上面第二份赋值已覆盖第一份冗余赋值，正式写入测试文件时删掉第一份 `api.pendingHandler = ...` 冗余赋值，只保留第二份）。另外 `replyPermission` 末尾的 `scheduleRefreshPending()` 有 150ms 去抖，测试中 `pump` 轮询 1s 上限足够覆盖。非选中会话的 `.permissionAsked` 触发 `scheduleRefreshPending`（只刷选中会话 `s1`）不影响 `s2`，由新的非选中 OC 快照检查处理。

新建 `FeralTests/RemoteClientMessageTypesTests.swift`：

```swift
import Foundation
import Testing
@testable import Feral

@Suite("OC 转录新消息类型映射", .serialized)
struct RemoteClientMessageTypesTests {
    @Test("compaction/synthetic/skill 映射可见，真实 error 与 length 截断提示")
    func messageTypeMapping() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.json(#"{"data":[
          {"id":"c1","type":"compaction","status":"failed","reason":"auto","error":{"message":"ctx too big"},"time":{"created":1}},
          {"id":"c2","type":"compaction","status":"completed","reason":"manual","summary":"压缩摘要正文","time":{"created":2}},
          {"id":"sy1","type":"synthetic","text":"后台任务完成","description":"子代理结果","time":{"created":3}},
          {"id":"sk1","type":"skill","skill":"sk-id","name":"review","text":"skill body","time":{"created":4}},
          {"id":"a1","type":"assistant","time":{"created":5},"finish":"length","error":{"type":"provider.go-limit","message":"limit reached"},"content":[{"type":"text","text":"partial"}]},
          {"id":"idle1","type":"idle","time":{"created":6}}
        ],"cursor":{}}"#)
        let page = try await RemoteClient(session: MockRemoteServer.session()).messagesPage(
            server: RemoteServer(id: "s", name: "m", url: "http://127.0.0.1:4096", token: "t"), sessionID: "s1", cursor: nil
        )
        #expect(page.messages.map(\.id) == ["c1", "c2", "sy1", "sk1", "a1"])
        let c1 = page.messages[0]
        #expect(c1.kindHint == "compaction" && c1.severity == "error" && c1.summaryMarkdown == "ctx too big")
        #expect(c1.text.contains("ctx too big"))
        let c2 = page.messages[1]
        #expect(c2.kindHint == "compaction" && c2.text == "上下文已压缩" && c2.summaryMarkdown == "压缩摘要正文" && c2.severity == nil)
        #expect(page.messages[2].role == .system && page.messages[2].text.contains("后台任务完成") && page.messages[2].text.contains("子代理结果"))
        #expect(page.messages[3].skillBadge == "review" && page.messages[3].text == "skill body")
        let a1 = page.messages[4]
        #expect(a1.status == .failed("provider.go-limit: limit reached"))
        #expect(a1.text.contains("provider.go-limit: limit reached") && a1.text.contains("输出达到长度上限"))
        #expect(a1.createdMilliseconds == 5)
    }
}
```

- [ ] **Step 2: 运行测试确认失败（RED）**
Run: `make generate` 后跑 `-only-testing:FeralTests/RemoteInboxAttentionTests -only-testing:FeralTests/RemoteClientMessageTypesTests`。
Expected: 编译失败或行为断言失败。

- [ ] **Step 3: 最小实现**
- `RemoteMessageMerge.swift` 定义 `enum RemoteMessageMerger` 与 `static func upsertDeliveredMessage(current: [RemoteMessage], fetched: RemoteMessage) -> [RemoteMessage]`：
  - 若 `current` 中存在同 `id` 元素：若该元素 `!$0.text.isEmpty || !$0.tools.isEmpty` 则原样返回 `current`；否则移除该 id 的旧元素继续按下方插入。
  - 按 `createdMilliseconds`（nil 当 `Double.greatestFiniteMagnitude`）稳定插入：找到第一个 `($0.createdMilliseconds ?? .greatestFiniteMagnitude) > (fetched.createdMilliseconds ?? .greatestFiniteMagnitude)` 的下标插入，否则 append。
- `RemoteClient.message(from:)` 与 `MessagePayload`/`ErrorPayload` 补字段实现 spec B3 映射：
  - `compaction`：failed → `text` 为 `"上下文压缩失败"`（若 `error?.message` 非空拼 `：\(msg)`，msg 截断 120 字）+ `severity: "error"` + `badges: ["压缩失败"]` + `summaryMarkdown: payload.error?.message`；running → `"正在压缩上下文…"`；completed → `reason == "auto" ? "上下文已自动压缩" : "上下文已压缩"`；后两者 `summaryMarkdown = payload.summary`。统一 `kindHint: "compaction"`、`role: .assistant`、`createdMilliseconds: payload.time?.created`。
  - `synthetic`：`role: .system`，`text` 把非空 `description` 与非空 `text` 用 `\n` 拼在一起（都空则返回 nil）。
  - `skill`：`role: .assistant`、`skillBadge: payload.name ?? payload.skill`、`text: payload.text ?? ""`。
  - `assistant` error：有非空 `error.message` 时 `errText = error.type 非空 ? "\(type!): \(msg)" : msg`，`text` 原内容非空则拼 `\n\n\(errText)`，否则 `errText`，`status = .failed(errText)`；若 `finish == "length"` 再追加 `"\n\n（输出达到长度上限，内容可能未完整）"`。
  - 其余未识别类型（含 `idle`、`system`、`*-switched`）返回 `nil`。
- Store `.inboxDelivered` 与 `.inboxCancelled` 拆成两个独立 `case`：
  - `.inboxCancelled`：原逻辑删 `inbox`。
  - `.inboxDelivered(sessionID, inputID)`：`inbox.removeAll { $0.id == inputID }`；若 `sessionID == selectedSessionID` 捕获 `gen = generation` 启动 `Task { @MainActor [weak self] in ... }` 调 `try? await api.message(server: server, sessionID: sessionID, messageID: inputID)`，guard `let fetched, fetched.role == .user, generation == gen, selectedSessionID == sessionID` 后 `messages = RemoteMessageMerger.upsertDeliveredMessage(current: messages, fetched: fetched); cache.saveMessages(messages, sessionID: sessionID)`（`gen`/`generation`/`cache` 写在类内私有 helper 或直接写在 `handle` 所在的类文件中，因为是私有成员访问）。
- Store Attention（写在 `RemoteMonitorStore.swift` 类内）：
  - 私有 helper `cachedRootIDForAttention(_ sessionID: String) -> String`：若 `parentIDs[sessionID]` 非空则返回它（或 `sessions` 里 `parentID` 非空返回 `parentID`），`KimiSubagentKey.parse` 命中取 root，否则返回 `sessionID`（**只读内存，不发网络请求**）。
  - 私有 helper `knownRemainingPendingCount(rootID: String) -> Int`：统计 `pendingPermissions` 和 `pendingForms` 中 `sessionID` 经 `cachedRootIDForAttention` 映射等于 `rootID`（或表单 `isGlobal` 时不计，避免 global 卡影响非对应 root 判定 —— 简单口径：非 global 卡按 root 归组，global 卡存在时不删 `attentionSessionIDs` 中被选 root 之外项即可；最简：`pendingForms` 中属于 `rootID` 的非 global 项）。
  - `.permissionReplied` / `.formReplied` / `.formCancelled`：本地按 ID 删卡与记墓碑后：
    - `let root = cachedRootIDForAttention(sessionID)`；若 `knownRemainingPendingCount(rootID: root) == 0` 则 `attentionSessionIDs.remove(root)`（不无条件清）。
    - 照常 `scheduleRefreshPending()`。
    - 若 `server.provider == .opencode` 额外调用 `scheduleAttentionCheckForOC(sessionID: sessionID, rootID: root)`。
  - `.permissionAsked` / `.formCreated`：保持 `markAttention` 与 `scheduleRefreshPending`（或 `refreshPendingSoon`），并若 `server.provider == .opencode` 也调 `scheduleAttentionCheckForOC`（保证非选中会话在快照返回前也能快速对齐）。注意 `performRefreshPending` 末尾对**选中会话**的 `attentionSessionIDs.insert/remove` 逻辑保持不动（它用服务端真实列表校准）。
  - `scheduleAttentionCheckForOC(sessionID: String, rootID: String)`：用 store 的 `attentionCheckTask`（取消旧 Task）延迟 `await self.sleep(0.3)`（注入 sleep 时零延迟）→ 先取 `sessions.first(where: { $0.id == rootID || $0.id == sessionID })?.directory`（找不到则不发起，返回）→ `attentionCheckSeq &+= 1` 捕获 seq → `let reqs = try? await api.pendingRequests(server: server, sessionID: rootID, directory: dir)` → guard `seq == attentionCheckSeq`（**且 `phase == .connected`**）才更新：若 `let reqs` 为 nil（拉取失败/抛错）**不动 `attentionSessionIDs`**；若 `reqs` 非 nil，计算属于该 root 的 pending（过滤条件用 `r.sessionID == rootID || cachedRootIDForAttention(r.sessionID) == rootID`，表单同理排除 tombstoned 的 `isRequestTombstoned`），为空则 `attentionSessionIDs.remove(rootID)`，非空则 `attentionSessionIDs.insert(rootID)`。注意 `isRequestTombstoned` 是类内私有方法可直接调用。

- [ ] **Step 4: 运行测试确认通过（GREEN）并回归**
Run: `-only-testing:FeralTests/RemoteInboxAttentionTests -only-testing:FeralTests/RemoteClientMessageTypesTests -only-testing:FeralTests/RemoteMonitorStoreTests`。
Expected: 退出码 0。

- [ ] **Step 5: Commit**
```bash
git add Feral/Core/Remote/RemoteMessageMerge.swift Feral/Core/Remote/RemoteClient.swift Feral/Core/Remote/RemoteMonitorStore.swift FeralTests/RemoteInboxAttentionTests.swift FeralTests/RemoteClientMessageTypesTests.swift
git commit -m "fix(remote): sync OC inbox delivery and attention state"
```

---

### Task 7: OC 重试横幅、execution.failed 错误与 revert.committed 权威尾部合并（B3 第 7 部分）

**Files:**
- Modify: `Feral/Core/Remote/RemoteMessageMerge.swift`（增加 `mergeOpenCodeMessages`）
- Modify: `Feral/Core/Remote/RemoteEvent.swift`（`session.retry.scheduled`、`session.execution.failed`、`session.revert.committed`）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`（`handle` 分支、`reconcileMainTranscriptAfterRevert`、`mergeDetail` 与 `loadSubagentTranscript` 的 OC 分支）
- Test: `FeralTests/RemoteRevertAndRetryTests.swift`（新建）、`FeralTests/RemoteEventTests.swift`（更新 `execution.failed` 断言为 `.executionFailed`）

**Interfaces:**
- Consumes: Task 6 的 `RemoteMessageMerger`。
- Produces:
  - `RemoteMessageMerger.mergeOpenCodeMessages(_ fresh: [RemoteMessage], into existing: [RemoteMessage]) -> [RemoteMessage]`（internal 静态纯函数）。
  - `RemoteEvent.executionFailed(sessionID: String, message: String?)`、`.sessionRevertCommitted(sessionID: String)`。
  - Store `func reconcileMainTranscriptAfterRevert(sessionID: String) async`（internal，定义在 `RemoteMonitorStore.swift` 类内）。

- [ ] **Step 1: 写失败测试**

新建 `FeralTests/RemoteRevertAndRetryTests.swift`：

```swift
import Foundation
import Testing
@testable import Feral

@Suite("OC Revert 与重试状态", .serialized)
@MainActor
struct RemoteRevertAndRetryTests {
    private func server() -> RemoteServer {
        RemoteServer(id: "rv", name: "Mac", url: "http://127.0.0.1:4096", token: "t", provider: .opencode)
    }

    private func ocSession(_ id: String) -> RemoteSession {
        RemoteSession(id: id, projectID: "p", title: "t", directory: "/d", updatedAt: Date(), model: nil, parentID: nil)
    }

    @Test("mergeOpenCodeMessages 只保留更早分页历史并清除 revert 删除的尾部")
    func ocMergeRemovesGhostTail() {
        let old1 = RemoteMessage(id: "old1", role: .user, text: "更早分页", createdMilliseconds: 10)
        let cur1 = RemoteMessage(id: "c1", role: .user, text: "保留轮", createdMilliseconds: 100)
        let ghost = RemoteMessage(id: "g1", role: .assistant, text: "已撤销幽灵", createdMilliseconds: 120)
        let fresh = [RemoteMessage(id: "c1", role: .user, text: "保留轮", createdMilliseconds: 100)]
        let merged = RemoteMessageMerger.mergeOpenCodeMessages(fresh, into: [old1, cur1, ghost])
        #expect(merged.map(\.id) == ["old1", "c1"])
        #expect(merged.last?.text == "保留轮")
    }

    @Test("SSE retry.scheduled 映射为 turnRetryUpdated；execution.failed 带错误；仅 revert.committed 映射")
    func eventDecoding() throws {
        let r = try RemoteEventDecoder.decode(#"{"type":"session.retry.scheduled","data":{"sessionID":"s","attempt":3,"at":12345,"error":{"message":"rate limit"}}}"#)
        guard case let .turnRetryUpdated(sid, attempt, maxA, _, msg) = r else {
            Issue.record("应为 turnRetryUpdated，实际 \(String(describing: r))"); return
        }
        #expect(sid == "s" && attempt == 3 && maxA == nil && msg?.contains("rate limit") == true)
        #expect(try RemoteEventDecoder.decode(#"{"type":"session.execution.failed","data":{"sessionID":"s","error":{"type":"provider.x","message":"boom"}}}"#) == .executionFailed(sessionID: "s", message: "boom"))
        #expect(try RemoteEventDecoder.decode(#"{"type":"session.revert.committed","data":{"sessionID":"s","to":"m1"}}"#) == .sessionRevertCommitted(sessionID: "s"))
        #expect(try RemoteEventDecoder.decode(#"{"type":"session.revert.staged","data":{"sessionID":"s"}}"#) == .ignored)
        #expect(try RemoteEventDecoder.decode(#"{"type":"session.revert.cleared","data":{"sessionID":"s"}}"#) == .ignored)
        #expect(try RemoteEventDecoder.decode(#"{"type":"tui.command.execute","data":{}}"#) == .ignored)
    }

    @Test("reconcileMainTranscriptAfterRevert 清除幽灵尾部，首次 detailRevision 变化时重试成功")
    func revertReconcileClearsGhostWithRetry() async throws {
        let api = FakeRemoteAPI()
        let freshUser = RemoteMessage(id: "m1", role: .user, text: "m1", createdMilliseconds: 10)
        let staleGhost = RemoteMessage(id: "ghost", role: .assistant, text: "ghost", createdMilliseconds: 120)
        let messagesBox = KBox<[RemoteMessage]>([freshUser, staleGhost])
        let storeBox = KBox<RemoteMonitorStore?>(nil)
        let simState = KBox((calls: 0, didConflict: false))

        api.sessionsHandler = { _ in [self.ocSession("s1")] }
        api.sessionHandler = { _, _ in self.ocSession("s1") }
        api.pendingHandler = { _, _, _ in RemotePendingRequests() }
        api.inboxHandler = { _, _ in [] }
        api.messagesHandler = { _, _, _ in
            let cur = simState.with { st -> (calls: Int, doConflict: Bool) in
                st.calls += 1
                let fire = st.calls >= 3 && !st.didConflict
                if fire { st.didConflict = true }
                return (st.calls, fire)
            }
            if cur.doConflict {
                let store = storeBox.value
                await MainActor.run {
                    store?.handle(.textDelta(sessionID: "s1", messageID: "m-live", ordinal: 0, delta: "x"))
                }
            }
            return RemoteMessagesPage(messages: messagesBox.value)
        }
        let store = RemoteMonitorStore(
            server: server(), api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            persistServer: { _ in }, sleep: { _ in }
        )
        storeBox.set(store)
        await store.connect()
        await store.select("s1")
        #expect(store.messages.contains { $0.id == "ghost" })

        await store.reconcileMainTranscriptAfterRevert(sessionID: "s1")
        #expect(!store.messages.contains { $0.id == "ghost" })
        #expect(store.messages.contains { $0.id == "m1" })
        #expect(simState.value.calls >= 4)
    }

    @Test("retry.scheduled 驱动 retryBySession 并在 textDelta 后清除；execution.failed 设置 sendError")
    func retryAndFailedExecutionState() async throws {
        let api = FakeRemoteAPI()
        api.sessionsHandler = { _ in [self.ocSession("s1")] }
        api.sessionHandler = { _, _ in self.ocSession("s1") }
        api.pendingHandler = { _, _, _ in RemotePendingRequests() }
        api.inboxHandler = { _, _ in [] }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: [RemoteMessage(id: "m1", role: .user, text: "m1", createdMilliseconds: 10)]) }
        let store = RemoteMonitorStore(
            server: server(), api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.select("s1")

        store.handle(.turnRetryUpdated(sessionID: "s1", attempt: 2, maxAttempts: nil, delayMs: nil, message: "限流"))
        #expect(store.retryBySession["s1"] != nil)
        store.handle(.textDelta(sessionID: "s1", messageID: "m-a", ordinal: 0, delta: "好"))
        #expect(store.retryBySession["s1"] == nil)

        store.handle(.executionFailed(sessionID: "s1", message: "模型请求失败：boom"))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(store.sendError == "模型请求失败：boom")
        #expect(!store.activeSessionIDs.contains("s1"))
    }
}

private final class KBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ value: T) { storage = value }
    var value: T {
        lock.lock(); defer { lock.unlock() }
        return storage
    }
    func set(_ value: T) { lock.lock(); storage = value; lock.unlock() }
    func with<R>(_ body: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&storage) }
}
```
（注意测试里 `var simulateFirstConflict = true` 被并发闭包捕获会有并发警告风险：改成用 `KBox(true)` 存储 `simulateFirstConflict` 并用 `with` 原子读取/翻转为 false，不写裸 `var` 跨闭包捕获。写测试时把 `callCount.value >= 3` 与 `KBox` 合并在一个 `KBox<(calls: Int, shouldConflict: Bool)>` 里用一次 `with` 原子判断和递增。）

- [ ] **Step 2: 运行测试确认失败（RED）**
Run: `make generate` 后跑 `-only-testing:FeralTests/RemoteRevertAndRetryTests`。
Expected: 编译失败或行为断言失败。

- [ ] **Step 3: 最小实现**
- `RemoteEvent` 加 `.executionFailed(sessionID: String, message: String?)` 与 `.sessionRevertCommitted(sessionID: String)`；decoder 把 `session.execution.failed` 单独映射到 `.executionFailed`（`p.error?.message`；若 `error` 还带 `type` 可在 message 里拼 `type: msg` 或直接用 `message` —— 测试样本只断言 `message` 原样，按 `p.error?.message` 原样传），`session.retry.scheduled` 映射为 `.turnRetryUpdated(sessionID: id, attempt: attempt, maxAttempts: nil, delayMs: nil, message: p.error?.message)`（`Envelope.Payload` 加 `attempt: Int?`），`session.revert.committed` 映射 `.sessionRevertCommitted(sessionID:)`，`staged`/`cleared` 返回 `.ignored`。更新 `RemoteEventTests.swift` 里 `session.execution.failed` 的断言为 `.executionFailed(sessionID: "s", message: ...)`（若该用例测试 JSON 没带 `error` 则 message 为 nil 并断言 `.executionFailed(sessionID: "s", message: nil)`）。
- `RemoteMessageMerger` 增加 `mergeOpenCodeMessages`（按 spec 4.4 规则）。
- Store `handle`：把 `.executionStarted`/`.executionEnded` 中原收尾抽成私有 `finishExecutionState(sessionID:)` 或直接分支处理：`.executionFailed` 执行与 `.executionEnded` 相同的本地 `activeSessionIDs` 清理等逻辑（不触发 `refresh()` 立即清 `sendError`），在选中会话先 `await refresh()` 后再设 `sendError = message`（注意 `refresh()` 内部可能有 Task 包装异步 —— 既然 `refresh()` 是 `await` 到 `refreshTask.value` 的，直接 `await self.refresh()` 后再设 `sendError = message` 即可）。`.sessionRevertCommitted` 在选中会话启动 `Task { await self.reconcileMainTranscriptAfterRevert(sessionID: sessionID) }`，在已加载子会话 `subagentTranscripts[sessionID] != nil` 时启动 `Task { await self.reloadSubagentTranscript(sessionID) }`。
- `reconcileMainTranscriptAfterRevert(sessionID:)`（写在 `RemoteMonitorStore.swift` 类内，internal）：
  - `let gen = generation`；`for attempt in 0..<3`：每次开头 guard `generation == gen, selectedSessionID == sessionID` else { return }；若 `isLoadingDetail && detailLoadingSessionID == sessionID` → `await sleep(0.05)` 后 `continue`；`let rev = detailRevision`；`guard let page = try? await api.messagesPage(server: server, sessionID: sessionID, cursor: nil)` else { return }；若 `detailRevision == rev`：执行 `messages = RemoteMessageMerger.mergeOpenCodeMessages(page.messages, into: messages); cache.saveMessages(messages, sessionID: sessionID); adoptCursorFromLatestPage(page.nextCursor); contextUsage = page.contextUsage` 后 `return`；否则 `await sleep(0.05)`。
  - 3 次循环结束后若仍满足 `generation == gen, selectedSessionID == sessionID`，用最后一次拉到的数据（或再拉一次）强制 `messages = RemoteMessageMerger.mergeOpenCodeMessages` 写盘一次兜底。
  - 测试脚本第一次对齐拉取时注入 `textDelta` 改变 `detailRevision` 使第 1 次对齐跳过写入，第 2 次对齐拉取时 `detailRevision` 稳定，写入 `mergeOpenCodeMessages` 清掉幽灵消息（因此测试断言 `ghost` 消失、`m1` 存在且 `simState.value.calls >= 4`）。
- `mergeDetail` 中 `server.provider == .opencode` 时 `messages = RemoteMessageMerger.mergeOpenCodeMessages(fresh, into: messages)`，否则原 `Self.mergeMessages(fresh, into: messages, preserveTrailing: server.provider != .kimiCode)` 逻辑对非 OC（Kimi）保持 `false` 原分支（拆开 `if server.provider == .opencode { ... } else { messages = Self.mergeMessages(fresh, into: messages, preserveTrailing: false) }` —— 核对原代码非 OC 就是 Kimi `false`，确保一致）。
- `loadSubagentTranscript`（`:3616`）拆成 `if server.provider == .opencode { transcript.messages = RemoteMessageMerger.mergeOpenCodeMessages(page.messages, into: transcript.messages) } else { transcript.messages = Self.mergeMessages(page.messages, into: transcript.messages, preserveTrailing: false) }`。`mergeSubagentSnapshot` 与 `mergeMessages` 函数体一行不动。

- [ ] **Step 4: 运行测试确认通过（GREEN）并回归**
Run: `-only-testing:FeralTests/RemoteRevertAndRetryTests -only-testing:FeralTests/RemoteEventTests -only-testing:FeralTests/RemoteMonitorStoreTests`。
Expected: 退出码 0。

- [ ] **Step 5: Commit**
```bash
git add Feral/Core/Remote/RemoteMessageMerge.swift Feral/Core/Remote/RemoteEvent.swift Feral/Core/Remote/RemoteMonitorStore.swift FeralTests/RemoteRevertAndRetryTests.swift FeralTests/RemoteEventTests.swift
git commit -m "fix(remote): clear OC reverted ghost messages and surface retry state"
```

---

### Task 8: OC Code Mode `execute` 子步骤与 `metadata.files` 实时解析（B4）

**Files:**
- Create: `Feral/Core/Remote/RemoteCodeModeModels.swift`
- Modify: `Feral/Core/Remote/RemoteModels.swift:584-640`（`RemoteTool.codeModeCalls`）
- Modify: `Feral/Core/Remote/RemoteEvent.swift`
- Modify: `Feral/Core/Remote/RemoteClient.swift`（`ToolMetadataPayload` 补 `toolCalls`、REST 工具 `message(from:)` 映射）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`（`.tool` 与 `.richTool` 统一走 `applyToolUpdate`）
- Modify: `Feral/Features/Remote/RemoteToolDetailViews.swift`（子步骤列表 UI）
- Test: `FeralTests/RemoteCodeModeToolTests.swift`（新建）

**Interfaces:**
- Consumes: Task 5 的 `RemoteToolInputPayload.jsonText`。
- Produces:
  - `struct RemoteCodeModeCall: Equatable, Sendable { var tool: String; var status: String; var inputSummary: String? }`（`inputSummary` 默认 nil）。
  - `struct RemoteRichToolUpdate: Equatable, Sendable`（字段：`sessionID: String`, `messageID: String`, `toolID: String`, `name: String?`, `status: RemoteTool.Status`, `output: String?`, `input: String?`, `subagent: RemoteSubagentToolInfo?`, `codeModeCalls: [RemoteCodeModeCall]?`, `changedFiles: [String]?`, `diff: String?`；`name/output/input/subagent/codeModeCalls/changedFiles/diff` 默认 nil，`status` 默认 `.running`）。
  - `RemoteEvent.richTool(RemoteRichToolUpdate)`（唯一新增工具事件 case）。
  - `RemoteTool.codeModeCalls: [RemoteCodeModeCall]`（默认 `[]`）。

- [ ] **Step 1: 写失败测试**

新建 `FeralTests/RemoteCodeModeToolTests.swift`：

```swift
import Foundation
import Testing
@testable import Feral

@Suite("OC Code Mode 工具解析", .serialized)
@MainActor
struct RemoteCodeModeToolTests {
    private func server() -> RemoteServer {
        RemoteServer(id: "cm", name: "Mac", url: "http://127.0.0.1:4096", token: "t", provider: .opencode)
    }

    @Test("普通工具仍产 .tool 且带 input；含非空 toolCalls 或 files 产唯一 .richTool")
    func decoderRouting() throws {
        let plain = try RemoteEventDecoder.decode(#"{"type":"session.tool.called","data":{"sessionID":"s","assistantMessageID":"m","id":"t1","input":{"command":"ls"}}}"#)
        guard case let .tool(_, _, tid, _, _, _, input, _) = plain else {
            Issue.record("期望普通 .tool，实际 \(String(describing: plain))"); return
        }
        #expect(tid == "t1" && (input ?? "").contains("ls"))

        let rich = try RemoteEventDecoder.decode(#"{"type":"session.tool.progress","data":{"sessionID":"s","assistantMessageID":"m","id":"ex1","metadata":{"toolCalls":[{"tool":"read","status":"completed","input":{"path":"a.swift"}}],"files":[{"file":"b.swift","patch":"@@ -1 +1"}]}}}"#)
        guard case let .richTool(u) = rich else {
            Issue.record("期望 .richTool，实际 \(String(describing: rich))"); return
        }
        #expect(u.toolID == "ex1")
        #expect(u.codeModeCalls?.first?.tool == "read")
        #expect(u.codeModeCalls?.first?.status == "completed")
        #expect(u.codeModeCalls?.first?.inputSummary?.contains("a.swift") == true)
        #expect(u.changedFiles == ["b.swift"])
        #expect(u.diff == "@@ -1 +1")
    }

    @Test("richToolMergesLateNameWithoutLosingCalls：先富元数据后补 name，codeModeCalls/files 不丢")
    func richToolMergesLateNameWithoutLosingCalls() async throws {
        let api = FakeRemoteAPI()
        let s = RemoteSession(id: "s1", projectID: "p", title: "t", directory: "/d", updatedAt: Date(), model: nil, parentID: nil)
        api.sessionsHandler = { _ in [s] }
        api.sessionHandler = { _, _ in s }
        api.messagesHandler = { _, _, _ in RemoteMessagesPage(messages: [RemoteMessage(id: "m1", role: .assistant, text: "thinking", createdMilliseconds: 1)]) }
        api.pendingHandler = { _, _, _ in RemotePendingRequests() }
        api.inboxHandler = { _, _ in [] }
        let store = RemoteMonitorStore(
            server: server(), api: api,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            persistServer: { _ in }, sleep: { _ in }
        )
        await store.connect()
        await store.select("s1")
        #expect(store.selectedSessionID == "s1")

        store.handle(.richTool(RemoteRichToolUpdate(
            sessionID: "s1", messageID: "m1", toolID: "ex1",
            name: nil, status: .running, output: nil, input: nil, subagent: nil,
            codeModeCalls: [RemoteCodeModeCall(tool: "read", status: "completed", inputSummary: "{\"path\":\"a.swift\"}")],
            changedFiles: ["b.swift"], diff: "@@ -1 +1"
        )))
        store.handle(.tool(sessionID: "s1", messageID: "m1", toolID: "ex1", name: "execute", status: .succeeded, output: "done", input: nil, subagent: nil))
        let tools = store.messages.flatMap(\.tools).filter { $0.id == "ex1" }
        #expect(tools.count == 1)
        #expect(tools.first?.name == "execute")
        #expect(tools.first?.codeModeCalls.count == 1)
        #expect(tools.first?.changedFiles == ["b.swift"])
        #expect(tools.first?.diff == "@@ -1 +1")
        #expect(tools.first?.output == "done")
    }

    @Test("REST message.list 工具项解出全部 files 文件名与 codeModeCalls")
    func restToolMetadataDecoded() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.json(#"{"data":[{"id":"m1","type":"assistant","time":{"created":1},"content":[{"type":"tool","id":"ex1","name":"execute","state":{"status":"completed","input":{"script":"1"},"content":[{"type":"text","text":"ok"}],"metadata":{"files":[{"file":"a.swift","patch":"p1"},{"file":"b.swift","patch":"p2"}],"toolCalls":[{"tool":"edit","status":"completed","input":{"file":"a.swift"}}]}}}],"cursor":{}}"#)
        let page = try await RemoteClient(session: MockRemoteServer.session()).messagesPage(server: server(), sessionID: "s1", cursor: nil)
        let tool = try #require(page.messages.first?.tools.first)
        #expect(Set(tool.files) == Set(["a.swift", "b.swift"]))
        #expect(tool.diff == "p1")
        #expect(tool.codeModeCalls.count == 1 && tool.codeModeCalls.first?.tool == "edit")
        #expect(tool.input != nil)
    }
}
```

- [ ] **Step 2: 运行测试确认失败（RED）**
Run: `make generate` 后跑 `-only-testing:FeralTests/RemoteCodeModeToolTests`。
Expected: 编译失败（`RemoteRichToolUpdate` / `.richTool` / `codeModeCalls` 不存在）。

- [ ] **Step 3: 最小实现**
- 新建 `RemoteCodeModeModels.swift`：`RemoteCodeModeCall`、`RemoteRichToolUpdate` 与纯函数 `enum RemoteCodeModeParser { static func makeCall(tool: String?, status: String?, input: JSONValue?) -> RemoteCodeModeCall? }`（`tool` 非空白才收，`status` 默认 `"running"`，`input` 用 `JSONEncoder` compact 编码成字符串截断 300 字作为 `inputSummary`）。
- `RemoteTool` 增加 `var codeModeCalls: [RemoteCodeModeCall] = []`（声明位置放在末尾 `afterText` 后即可让隐式 memberwise init 带默认值，原有初始化参数顺序不变！）。
- `RemoteEvent` 加 `case richTool(RemoteRichToolUpdate)`；`Envelope.Payload.ToolMetadata` 增加 `files`（本文件内部 struct `FilePatch { var file: String?; var patch: String? }`）与 `toolCalls: [CodeModeCallPayload]?`（`CodeModeCallPayload` 也在 `RemoteEvent.swift` 或 `RemoteCodeModeModels.swift` 定义为 internal `Decodable` 供 `RemoteClient` 复用 —— **放在 `RemoteCodeModeModels.swift` 中定义为 internal `struct RemoteCodeModeCallPayload: Decodable` 供两处共用**，避免重复定义）。SSE 工具 decoder 在算好原 `.tool` 各参数后：解析 `calls = (p.metadata?.toolCalls ?? []).compactMap { RemoteCodeModeParser.makeCall(tool: $0.tool, status: $0.status, input: $0.input) }` 与 `patches = p.metadata?.files ?? []`：
  - 若 `!calls.isEmpty || !patches.isEmpty`：构造 `RemoteRichToolUpdate`（`codeModeCalls: calls.isEmpty ? nil : calls`，`changedFiles: patches 中非空 file 去重排序` 空则 nil，`diff: patches 首个非空 patch` 截断 50_000 字，`output` 等与原 `.tool` 一致）返回 `.richTool(u)`。
  - 否则返回原 `.tool(...)`（`input` 已是 `p.input?.jsonText`）。
- REST `ToolMetadataPayload` 加 `var toolCalls: [RemoteCodeModeCallPayload]?`；`message(from:)` 构造 `RemoteTool` 时：`input: part.state?.input?.jsonText`（截断 4000 字），`fileNames` 全部 `patches.compactMap(\.file)` 非空去重排序，`diff` 首个非空 `patch`（截断 20_000），`codeModeCalls` 用共享 `makeCall` 映射。确认 `applyToolEvent`（store `:3895`）签名与行为：读源码后提取私有 `applyToolUpdate(_ update: RemoteRichToolUpdate)`（`handle` 的 `.tool` 分支构造对应 `RemoteRichToolUpdate`（附加字段传 nil）后调用，`.richTool` 直接调用）；内部统一处理已有工具与新建工具，保证 `name/input/output` 非 nil 才覆盖、`codeModeCalls/changedFiles/diff` 非 nil 才更新到 `RemoteTool` 对应字段（`changedFiles` 同时写 `files` 和 `changedFiles`），`subagent` 非 nil 调 `mergeSubagent`。
- UI：在 `RemoteToolDetailViews.swift` 中渲染单个 `RemoteTool` 详情的视图（读文件找到渲染 `tool.input`/`tool.output` 的 body），加入 `if !tool.codeModeCalls.isEmpty` 区块：`DisclosureGroup("内部步骤（\(tool.codeModeCalls.count)）")`（或默认折叠的展开按钮）内 `ForEach` 展示每行 `HStack { Text(call.tool).fontWeight(.medium); Text(call.inputSummary ?? "").lineLimit(1).foregroundStyle(.secondary); Spacer(); Text(call.status).font(.caption2) }`，容器加 `.accessibilityIdentifier("remote.tool.codemode.\(tool.id)")`。按该文件现有字体/颜色样式写。

- [ ] **Step 4: 运行测试确认通过（GREEN）并构建**
Run: `-only-testing:FeralTests/RemoteCodeModeToolTests -only-testing:FeralTests/RemoteEventTests` + `make build SIM_NAME="iPhone 17"`。
Expected: 退出码 0。

- [ ] **Step 5: Commit**
```bash
git add Feral/Core/Remote/RemoteCodeModeModels.swift Feral/Core/Remote/RemoteModels.swift Feral/Core/Remote/RemoteEvent.swift Feral/Core/Remote/RemoteClient.swift Feral/Core/Remote/RemoteMonitorStore.swift Feral/Features/Remote/RemoteToolDetailViews.swift FeralTests/RemoteCodeModeToolTests.swift FeralTests/RemoteEventTests.swift
git commit -m "fix(remote): render OC Code Mode execute inner steps and files"
```

---

### Task 9: OC 表单模型、单遍 active 投影、协议重载、OC wire 编码与 404 判定（B5 第 1–5 项）

**Files:**
- Modify: `Feral/Core/Remote/RemoteModels.swift:1197-1276`（`RemoteFormCondition`、`RemoteFormField`、`RemoteFormRequest`）
- Modify: `Feral/Core/Remote/RemoteClient.swift`（`FormFieldPayload`、`form(from:)`、`pendingRequests`、`replyForm`/`cancelForm` 新重载与 OC `[String: JSONValue]` wire 编码）
- Modify: `Feral/Core/Remote/RemoteRequestPresentation.swift:256-338`（`activeFormFieldKeys`、`formSubmissionAnswers`、`legacyFormSubmissionAllowed`）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`（`replyForm`/`cancelForm` 改调新重载 + 三处 404 局部 catch）
- Modify: `FeralTests/FakeRemoteAPI.swift`（新重载可选 handler 记录）
- Test: `FeralTests/RemoteFormReliabilityTests.swift`（新建）

**Interfaces:**
- Consumes: Task 1 的 `RemoteError.tag`。
- Produces:
  - `struct RemoteFormCondition: Equatable, Sendable, Codable { var key: String; var op: String; var value: RemoteFormValue }`（默认 memberwise init）。
  - `RemoteFormField` 在声明末尾（`otherDescription` 之后）追加带默认值属性：`var url: String? = nil`、`var when: [RemoteFormCondition]? = nil`、`var hidden: Bool? = nil`。
  - `RemoteFormRequest` 在声明末尾（`metadata` 后）追加 `var locationDirectory: String? = nil` 与计算属性 `var promptMessage: String?`。
  - `RemoteRequestPresentation.activeFormFieldKeys(form: RemoteFormRequest, answers: [String: RemoteFormValue]) -> Set<String>`（internal static 纯函数）。
  - `RemoteAPI` 新 requirements（默认 extension 转发旧签名）：`replyForm(server: RemoteServer, form: RemoteFormRequest, answer: [String: RemoteFormValue]) async throws`、`cancelForm(server: RemoteServer, form: RemoteFormRequest) async throws`。

- [ ] **Step 1: 写失败测试**

新建 `FeralTests/RemoteFormReliabilityTests.swift`：

```swift
import Foundation
import Testing
@testable import Feral

@Suite("OC 表单契约", .serialized)
@MainActor
struct RemoteFormReliabilityTests {
    private func server() -> RemoteServer {
        RemoteServer(id: "oc-form", name: "Mac", url: "http://127.0.0.1:4096", token: "t", provider: .opencode)
    }

    private func strField(_ key: String, required: Bool? = nil, when: [RemoteFormCondition]? = nil, hidden: Bool? = nil) -> RemoteFormField {
        RemoteFormField(key: key, type: .string, title: key, description: nil, required: required, options: nil, custom: nil, defaultValue: nil, url: nil, when: when, hidden: hidden)
    }

    @Test("formCascadeHidesDependentFields：单遍 active 投影级联隐藏 B 与引用 B 的 C，neq 在 nil 时为 false，external 恒在 active keys")
    func formCascadeHidesDependentFields() {
        let f1 = strField("a")
        let f2 = strField("b", when: [RemoteFormCondition(key: "a", op: "eq", value: .string("yes"))])
        let f3 = strField("c", required: true, when: [RemoteFormCondition(key: "b", op: "neq", value: .string("no"))])
        let ext = RemoteFormField(key: "ext", type: .external, title: nil, description: nil, required: false, options: nil, custom: nil, defaultValue: nil, url: "https://example.com", when: nil, hidden: true)
        let form = RemoteFormRequest(id: "f", sessionID: "global", title: "t", fields: [f1, f2, f3, ext], metadata: nil, locationDirectory: "/proj")
        let raw: [String: RemoteFormValue] = ["a": .string("no"), "b": .string("stale-b"), "c": .string("stale-c")]
        let keys = RemoteRequestPresentation.activeFormFieldKeys(form: form, answers: raw)
        #expect(keys.contains("a") && keys.contains("ext"))
        #expect(!keys.contains("b") && !keys.contains("c"))

        let submitted = RemoteRequestPresentation.formSubmissionAnswers(form: form, answers: raw, skippedKeys: [])
        #expect(submitted["a"] != nil && submitted["b"] == nil && submitted["c"] == nil)
    }

    @Test("formWhenMatchesSelectionOther：when 匹配多选自定义 other 文本")
    func formWhenMatchesSelectionOther() {
        let m = RemoteFormField(key: "m", type: .multiselect, title: nil, description: nil, required: nil, options: nil, custom: true, defaultValue: nil)
        let c = strField("detail", when: [RemoteFormCondition(key: "m", op: "eq", value: .string("自定义项"))])
        let form = RemoteFormRequest(id: "f", sessionID: "s", title: "t", fields: [m, c], metadata: nil)
        #expect(RemoteRequestPresentation.activeFormFieldKeys(form: form, answers: ["m": .selection([], "自定义项")]).contains("detail"))
        #expect(RemoteRequestPresentation.activeFormFieldKeys(form: form, answers: ["m": .selection(["opt1"], nil)]).contains("detail") == false)
    }

    @Test("external 恒要求 .boolean(true) 才可提交（与 required=false 无关）")
    func externalRequiresTrue() {
        let ext = RemoteFormField(key: "ext", type: .external, title: nil, description: nil, required: false, options: nil, custom: nil, defaultValue: nil, url: nil)
        let form = RemoteFormRequest(id: "f", sessionID: "s", title: "t", fields: [ext], metadata: nil)
        #expect(!RemoteRequestPresentation.formSubmissionAllowed(form: form, answers: [:], skippedKeys: []))
        #expect(RemoteRequestPresentation.formSubmissionAllowed(form: form, answers: ["ext": .boolean(true)], skippedKeys: []))
        let sub = RemoteRequestPresentation.formSubmissionAnswers(form: form, answers: ["ext": .boolean(true)], skippedKeys: [])
        #expect(sub["ext"] == .boolean(true))
    }

    @Test("global form reply/cancel 带 location[directory]，多选 other 编成 JSON 数组，external 为 true，inactive key 不出现")
    func globalReplyWireEncoding() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.json("", status: 204)
        let client = RemoteClient(session: MockRemoteServer.session())
        let fields = [
            RemoteFormField(key: "m", type: .multiselect, title: nil, description: nil, required: nil, options: nil, custom: true, defaultValue: nil),
            strField("hiddenField", when: [RemoteFormCondition(key: "missing", op: "eq", value: .string("x"))]),
            RemoteFormField(key: "ext", type: .external, title: nil, description: nil, required: nil, options: nil, custom: nil, defaultValue: nil, url: "https://auth.example"),
        ]
        let form = RemoteFormRequest(id: "f1", sessionID: "global", title: "授权", fields: fields, metadata: ["message": "请授权"], locationDirectory: "/work/proj")
        try await client.replyForm(server: server(), form: form, answer: [
            "m": .selection([], "other-v"), "hiddenField": .string("should-not-send"), "ext": .boolean(true)
        ])
        let req = try #require(MockRemoteServer.lastRequest)
        #expect(req.url?.path.hasSuffix("/api/session/global/form/f1/reply") == true)
        let comps = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)
        #expect(comps?.queryItems?.contains(URLQueryItem(name: "location[directory]", value: "/work/proj")) == true)
        let body = try JSONSerialization.jsonObject(with: MockRemoteServer.body(of: req)!) as? [String: Any]
        let ans = body?["answer"] as? [String: Any]
        #expect(ans?["m"] as? [String] == ["other-v"])
        #expect(ans?["ext"] as? Bool == true)
        #expect(ans?["hiddenField"] == nil)
        #expect(form.promptMessage == "请授权")

        MockRemoteServer.json("", status: 204)
        try await client.cancelForm(server: server(), form: form)
        let cReq = try #require(MockRemoteServer.lastRequest)
        #expect(cReq.httpMethod == "DELETE")
        #expect(URLComponents(url: cReq.url!, resolvingAgainstBaseURL: false)?.queryItems?.contains(URLQueryItem(name: "location[directory]", value: "/work/proj")) == true)
    }

    @Test("/api/form 外层 location.directory 存入 locationDirectory")
    func listLocationDecoded() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.respond { req in
            if req.url?.path == "/api/form" {
                return (200, Data(#"{"location":{"directory":"/projA"},"data":[{"id":"f9","sessionID":"global","title":"T","fields":[],"metadata":{"message":"hello"}}]}"#.utf8))
            }
            return (200, Data(#"{"data":[]}"#))
        }
        let client = RemoteClient(session: MockRemoteServer.session())
        let reqs = try await client.pendingRequests(server: server(), sessionID: "s1", directory: "/projA")
        #expect(reqs.forms.first?.locationDirectory == "/projA")
        #expect(reqs.forms.first?.promptMessage == "hello")
    }

    @Test("store 对 OC reply 的 404 判为已处理提示且不弹普通错误，Kimi 默认转发旧 replyForm 仍收到 .selection")
    func store404AndKimiRouting() async throws {
        // OC：api 走默认 extension 转发（FakeRemoteAPI 未 override 新 5 参 handler 时），抛 404
        let ocAPI = FakeRemoteAPI()
        ocAPI.replyFormHandler = { _, _, _, _ in throw RemoteError("gone", statusCode: 404, tag: "FormNotFoundError") }
        ocAPI.pendingHandler = { _, _, _ in RemotePendingRequests() }
        let ocStore = RemoteMonitorStore(
            server: server(), api: ocAPI,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            persistServer: { _ in }, sleep: { _ in }
        )
        let form = RemoteFormRequest(id: "foc", sessionID: "global", title: "t", fields: [], metadata: nil, locationDirectory: "/d")
        await ocStore.replyForm(form, answer: [:])
        #expect(ocStore.sendError == "已在别处处理或已过期。")

        // 非 OC（用 Kimi provider 的 server + 未实现新重载的替身）验证默认 extension 走旧 4 参方法
        let fake = FakeRemoteAPI()
        var sawSelection = false
        fake.replyFormHandler = { _, _, _, ans in
            if case .selection = ans["q0"] { sawSelection = true }
        }
        let kimiLike = RemoteServer(id: "k1", name: "K", url: "https://code-rc.kimi.com", token: "", provider: .kimiCode, deviceID: "d")
        let kStore = RemoteMonitorStore(
            server: kimiLike, api: fake,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            persistServer: { _ in }, sleep: { _ in }
        )
        fake.replyFormHandler = { _, _, _, ans in
            if case .selection = ans["q0"] { sawSelection = true }
            throw RemoteError("validation failed", statusCode: 400)
        }
        let kForm = RemoteFormRequest(id: "kf", sessionID: "ks", title: "t", fields: [strField("q0")], metadata: nil)
        await kStore.replyForm(kForm, answer: ["q0": .selection(["a"], nil)])
        #expect(sawSelection == true)
        #expect(kStore.sendError == "validation failed") // 400 不会被误当 404/409 已处理
    }
}
```
（Kimi provider 走 `store.replyForm` 时注意 store 里是否有 `supportsKimiInteractions` 守卫导致没调 `api.replyForm` —— 若 `store.replyForm` 内有 guard（读 `RemoteMonitorStore.swift:5577` 确认它直接调 `api.replyForm` 无 guard，前面读过代码它是直接 `try await api.replyForm` 无 guard），故 Fake 路径可直接测通。）

- [ ] **Step 2: 运行测试确认失败（RED）**
Run: `make generate` 后跑 `-only-testing:FeralTests/RemoteFormReliabilityTests`。
Expected: 编译失败（新字段/新重载/新函数不存在）。

- [ ] **Step 3: 最小实现**
- 模型按 Interfaces 增加字段（`RemoteFormCondition` 放 `RemoteModels.swift`）；`FormFieldPayload` 自定义 `init(from:)` 补解 `url`、`hidden`，`when` 用 `try? c.decode([FormWhenPayload].self, forKey: .when)`，`FormWhenPayload` 自定义 init 把 `key`/`op`/`value` 解码（`key`/`op` 必需 String，`value` 用 `try?` 解 `RemoteFormValue`，nil 则抛错让外层 `try?` 数组解码失败？**更好**：把 `when` 用 `lossy` 解析 —— 自定义 `init` 在 `FormFieldPayload` 里用 `let rawWhen = (try? c.decode([RemoteFormCondition].self, forKey: .when)) ?? []`（`RemoteFormCondition` 本身标准 Codable 就能解，因 `RemoteFormValue` 已实现 `Codable`！直接用 `RemoteFormCondition` 类型不需要另写 `FormWhenPayload`），无 key 报错风险：`RemoteFormCondition` 字段都是非可选 String / `RemoteFormValue`，上游 schema 必填它们，直接 `try?` 数组解码失败则回退 `[]` 足够稳妥）。
- `pendingRequests` 的 `/api/form` 改用 `FormListPayload`（内部 `struct FormListPayload: Decodable { var location: LocationPayload?; var data: [FormPayload] }`），`form(from:locationDirectory:)` 填 `locationDirectory`（`formPayload.location?.directory ?? directory` 非空）与现有 `metadata`。
- `RemoteAPI` 新增 `replyForm(server:form:answer:)` / `cancelForm(server:form:)` requirement + `extension RemoteAPI` 默认转发旧 4/3 参方法。
  - `FakeRemoteAPI` 增加 `var replyFormObjectHandler: ((RemoteServer, RemoteFormRequest, [String: RemoteFormValue]) async throws -> Void)? = nil` 与 `var cancelFormObjectHandler: ((RemoteServer, RemoteFormRequest) async throws -> Void)? = nil`，并实现新 2 方法：handler 非 nil 调 handler，否则转发 `try await replyForm(server: server, sessionID: form.sessionID, formID: form.id, answer: answer)` / `cancelForm`（**注意**：Task 9 测试中「`ocAPI` 只设了 `replyFormHandler` 期望走默认转发」—— 由于 `FakeRemoteAPI` 自己实现了新 5 参方法并转发到 `replyFormHandler`，测试照样调到 `replyFormHandler` 抛 404，行为一致！而 `kStore` 的 `Fake` 也会经转发调到 `replyFormHandler` 并收到 `.selection` —— 完全满足测试断言，两者都兼容）。
- `RemoteClient` 实现新 2 方法：
  - `replyForm`：query 为 `form.isGlobal && !(form.locationDirectory ?? "").isEmpty` 时 `[URLQueryItem(name: "location[directory]", value: form.locationDirectory!)]` 否则 `[]`。
  - OC wire answer：先调 `RemoteRequestPresentation.formSubmissionAnswers(form: form, answers: answer, skippedKeys: [])` 得已过滤 active key 的 `.selection` 保留字典，再遍历 `form.fields` 对每个存在的值按 `field.type` 转为 `JSONValue`：
    - `.external`：若原值非 nil → `.bool(true)`（非 true 时 UI 已拦，编码器也只接受 `.boolean(true)` 才写，保守只在 `v == .boolean(true)` 时写 `.bool(true)`）。
    - `.multiselect`：`.selection(ids, other)` → `.array((ids + (other.map { [$0] } ?? [])).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.map { JSONValue.string($0) })`；`.strings(s)` → `.array(s.map { .string($0) })`；`.string(s)` → `.array([.string(s)])`。
    - `.string`：`.string(s)` → `.string(s)`；`.selection(ids, other)` → `.string(ids.first ?? other ?? "")`。
    - `.number` / `.integer`：`.number(n)` → `.number(n)`；`.string(s)` 若能 `Double(s)` → `.number(d)`。
    - `.boolean`：`.boolean(b)` → `.bool(b)`。
    编码 `try JSONEncoder().encode(["answer": wireDict])`（`[String: JSONValue]` 本身就是 `Encodable`）发 POST。
  - `cancelForm` query 同规则。
- `RemoteRequestPresentation`：
  - 实现 `activeFormFieldKeys`（内部单遍遍历 `form.fields` 维护 `projected: [String: RemoteFormValue]`：external 恒入 activeKeys 且写入 `.boolean(true)` 若已确认；非 external 先判 `when` 在 `projected` 上求值（匹配函数：nil → false；`.strings(arr)` 包含 `when.value`；`.string(s)` 若 `when.value` 是 `.string(ws)` 则相等，`neq` 取反但 nil 已先返回 false），active 且有非空白有效值（或 `defaultValue`）时把规范化值写入 `projected` 并把 key 入 `activeKeys`）。
  - `formSubmissionAnswers(form:answers:skippedKeys:)`：改为遍历 `form.fields`，保留 `key` 在 `activeFormFieldKeys(form: form, answers: answers)` 内且未被 `skippedKeys` 跳过（仅 question 的 skippedKeys 生效）且 `answers[field.key]` 非 nil 的条目；value 原样（**`.selection` 原样保留**）。注意非 question 的空白字符串不强制过滤（保留 UI 已输入值），仅过滤 inactive。
  - `legacyFormSubmissionAllowed`：先算 `activeKeys`，对每个 `field`：`external` 恒要求 `answers[field.key] == .boolean(true)`；非 external 的 `required == true` 且 `activeKeys.contains(field.key)` 且 `field.hidden != true` 时按原类型非空规则检查；其余通过。`canSubmitQuestion` 保持不变。

- [ ] **Step 4: 运行测试确认通过（GREEN）并回归**
Run: `-only-testing:FeralTests/RemoteFormReliabilityTests` 以及用 `grep -l "Suite\|final class.*Tests" FeralTests/RemoteKimiRequestPresentationTests.swift FeralTests/RemoteRequestPresentationTests.swift` 确认的既有表单测试类名（把存在的都加进 `-only-testing:`）+ `RemoteControlTests`。
Expected: 退出码 0，Kimi 表单测试全绿。

- [ ] **Step 5: Commit**
```bash
git add Feral/Core/Remote/RemoteModels.swift Feral/Core/Remote/RemoteClient.swift Feral/Core/Remote/RemoteRequestPresentation.swift Feral/Core/Remote/RemoteMonitorStore.swift FeralTests/FakeRemoteAPI.swift FeralTests/RemoteFormReliabilityTests.swift
git commit -m "fix(remote): complete OC form elicitation contract and external fields"
```

---

### Task 10: OC 表单 external 操作 UI、`metadata.message`、权限卡参数摘要与本计划全量回归

**Files:**
- Modify: `Feral/Features/Remote/RemoteRequestCards.swift`（`RemoteFormCard` 字段过滤与 `external`/`promptMessage` 区、`RemotePermissionCard`）
- Modify: `Feral/Core/Remote/RemoteModels.swift`（`RemotePermissionRequest.detailMessage`）
- Modify: `Feral/Core/Remote/RemoteClient.swift`（`PermissionPayload`、`PermissionMetadataPayload`、`permission(from:)`）
- Test: `FeralTests/RemoteFormReliabilityTests.swift`（追加权限卡解码测试）

**Interfaces:**
- Consumes: Task 9 的 `activeFormFieldKeys`、`RemoteFormField.url`。
- Produces: `RemotePermissionRequest.detailMessage: String?`（默认 nil）；OC 权限卡显示 `message` 与 `metadata.input`。

- [ ] **Step 1: 写失败测试**

在 `FeralTests/RemoteFormReliabilityTests.swift` 的 `RemoteFormReliabilityTests` 结构体内追加：

```swift
    @Test("权限卡解出 message 与 metadata.input 参数摘要")
    func permissionMessageAndInput() async throws {
        MockRemoteServer.reset()
        MockRemoteServer.respond { req in
            if req.url?.path == "/api/permission/request" {
                return (200, Data(#"{"location":{"directory":"/proj"},"data":[{"id":"per1","sessionID":"s1","action":"mcp_call","resources":["x"],"message":"允许查询数据库？","metadata":{"input":{"sql":"select 1"}}}]}"#.utf8))
            }
            return (200, Data(#"{"location":{"directory":"/proj"},"data":[]}"#))
        }
        let reqs = try await RemoteClient(session: MockRemoteServer.session()).pendingRequests(
            server: server(), sessionID: "s1", directory: "/proj"
        )
        let p = try #require(reqs.permissions.first)
        #expect(p.detailMessage == "允许查询数据库？")
        #expect(p.originalToolInput?.contains("select 1") == true)
    }
```

- [ ] **Step 2: 运行测试确认失败（RED）**
Run: `-only-testing:FeralTests/RemoteFormReliabilityTests`。
Expected: 编译失败（`detailMessage` 不存在）。

- [ ] **Step 3: 最小实现**
- `RemotePermissionRequest` 在末尾加 `var detailMessage: String? = nil`；`PermissionPayload` 加 `var message: String?`，`PermissionMetadataPayload` 加 `var input: JSONValue?`（`import KimiKit` 在 `RemoteClient.swift` 顶部确认已 import，若没有则加上或改用 `[String: JSONValue]`? `RemoteClient.swift` 未 import KimiKit 时加 `import KimiKit` —— 检查文件头第 1 行，必要时 import KimiKit）。`permission(from:)` 填 `detailMessage`（`payload.message` trim 非空时）与 `originalToolInput`（`metadata.input` 经 `JSONEncoder` `.prettyPrinted, .sortedKeys` 编码成字符串，截断 20_000 字）。
- `RemoteRequestCards.swift`：
  - 先读 `RemoteFormCard` 的 `answers` 属性声明（`:315` 附近是 `Binding<[String: RemoteFormValue]>` 或 `let`），找到其写答案的现有函数（如 `setAnswer(key:value:)`）或直接用 `answers.wrappedValue[key] = ...`（若为 `Binding`）/ 现有 setter。若 `answers` 是外部传入的不可变 `[String: RemoteFormValue]` 只通过 `onChange` 回调写回，则沿用该回调。
  - 字段 `ForEach` 改为遍历 `visibleFields`（规则：`$0.type == .external || ($0.hidden != true && activeKeys.contains($0.key))`，`activeKeys` 用当前 `answers` 值计算 `activeFormFieldKeys`）。
  - 标题下方加 `if let msg = form.promptMessage { Text(msg)... }`。
  - `.external` 分支替换静态文字为：URL 文本（若有）、HStack（「打开链接」`Button`：`guard let urlStr = field.url, let url = URL(string: urlStr), ["http","https"].contains(url.scheme?.lowercased())` 才启用，`openURL(url)` 并写入 `.boolean(true)`；「复制」按钮写 `UIPasteboard.general.string = field.url`；确认切换 `Button`：`answers[key] == .boolean(true)` 时显示 `Label("已确认完成", systemImage: "checkmark.circle.fill")` 点按改回未确认，否则显示 `Button("我已完成，确认")` 点按写 `.boolean(true)`），以及 caption loopback 提示文字。
  - `RemotePermissionCard` 在 `Text(request.action)` 下方加 `if let msg = request.detailMessage, !msg.isEmpty { Text(msg).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }`；在 `else` 分支（非 `commandText`）当 `let input = request.originalToolInput, !input.isEmpty` 时加 `Text(input).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).lineLimit(8).textSelection(.enabled)`。

- [ ] **Step 4: 运行本任务测试并执行全计划全量回归（完整 FeralTests）**
先跑表单/权限相关套件，然后跑**无 `-only-testing` 过滤的全量 `FeralTests` 回归**：
```bash
bash -c 'xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug -destination "platform=iOS Simulator,name=iPhone 17" -derivedDataPath .build/DerivedData > .build/full-regression-oc.log 2>&1; s=$?; tail -n 60 .build/full-regression-oc.log; exit $s'
```
Expected: 退出码 0（仅允许动手前基线日志里已存在且数量未增加的既有失败；新增失败必须为 0），且 `make build SIM_NAME="iPhone 17"` 通过。

- [ ] **Step 5: Commit**
```bash
git add Feral/Features/Remote/RemoteRequestCards.swift Feral/Core/Remote/RemoteModels.swift Feral/Core/Remote/RemoteClient.swift FeralTests/RemoteFormReliabilityTests.swift
git commit -m "feat(remote): add OC external form actions and permission detail display"
```
