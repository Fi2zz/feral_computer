# Kimi Code Contract Reliability (Batch 1, Kimi) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 修复 Feral 连接 Kimi Code（KAP / relay / WS）时的接管语义、带参 Skill 激活、队列插话错误处理、WS 重连状态假死、上下文透视空白、`:continue` 播种、未读时钟偏差与子目录建会话归属问题，兼容 Kimi Code 2.11.1 与 2.12.0。

**Architecture:** 全部改动留在 Feral 仓库内：桥接层（`KimiBridgeClient+Features.swift` / `KimiBridgeClient.swift`）通过已有的公开 `rest.httpClient.envelope` 自组请求并解码强类型响应（不修改外部 `KimiKit` 包）；`KimiFeatureAPI` 需要新方法时新增 requirement 并提供 protocol extension 默认实现以保留测试 Fake 的 witness；`RemoteMonitorStore` 内新增专用对账/播种方法（写在类内可直接访问现有 private 状态与注入的 `sleep`）。测试统一用**真实的 `KimiBridgeClient` + `MockRemoteServer`（URLProtocol）**跑真实 wire，因为 `RemoteAPI.kimiFeature` 是通过 `self as? KimiFeatureAPI` 计算的（普通 `FakeRemoteAPI` 不会返回 `kimiFeature`）。

**Tech Stack:** Swift、SwiftUI、KimiKit（`KimiRESTClient`、`KimiHTTPClient`、`KimiVersion`、`KimiError`、`KimiTurn`、`KimiSession`）、Swift Testing、`MockRemoteServer`、XcodeGen + xcodebuild。

**Spec:** `docs/superpowers/specs/2026-12-31-upstream-contract-reliability-design.md`（实现设计 B6–B7 的 Kimi 部分）

## Global Constraints

- **前置依赖**：本计划在 **OpenCode 计划 `2026-12-31-opencode-contract-reliability.md` 的 10 个 commit 全部落地之后**顺序执行（两者共享 `RemoteMonitorStore.swift` / `RemoteModels.swift`）。开始前确认 `git log --oneline -12` 包含 OC 计划的提交。
- **Kimi 包边界**：绝不修改 `~/REPO/KimiKit` 源码，不升级 `project.yml` 的 KimiKit `exactVersion: "0.1.0"`。
- **版本门**：`await ensureMetaLoaded()` 后 `let gates = await rest.gates`，`let v = gates.serverVersion ?? KimiVersion(major: 0, minor: 0)`，与 `KimiVersion(major:minor:)` 比较。
  - `:takeover`：2.11.1 发 `{}` 收 `{taken_over:true}`；2.12.0+ 发 `{"mode": mode}`，收含 `status` 的响应（`declined`/`timeout` 时 `code:0, taken_over:false`）。
  - `POST .../prompts:steer`（批量插话已排队项）：2.7.0+，body `{"prompt_ids":[...]}`，`40402` 为**整批原子失败**，绝不吞掉。
  - Skill `:activate`：2.7.0+，`POST /api/v1/sessions/{id}/skills/{name}:activate`，`args` 只放 `args` 字段。
  - `PUT /fs:content`（保存全局 AGENTS.md）：2.8.0+。
- **协议演进纪律**：`KimiFeatureAPI` 新增 requirement 必须配 `extension KimiFeatureAPI` 默认实现，旧 requirement 保持不变，确保现有测试 Fake 全部照常编译。`attemptOutbox` 是类内方法不是协议方法，新增参数给默认值即向后兼容。
- **relay 约束**：`:takeover` HTTP 显式 `timeout: 25`（秒，低于隧道 30s 上限）；`:continue` 播种异步执行不阻塞首屏；重连对账不把 `phase` 打成 `.disconnected`。
- **非目标**：不做 `session_access` 只读横幅 UI、`include_background` 停止 UI、后台任务实时中心、Prompt Prediction UI、MCP 面板 UI、`queue.inputs[].steer` hook 角标；不修改 worktree 分支建会话逻辑（`worktree != nil` 时保持调 `rest.createSession` 原样）。
- **测试命令（真实退出码；不用带 `|| true` 的 `make test`）**：
  ```bash
  bash -c 'xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug -destination "platform=iOS Simulator,name=iPhone 17" -derivedDataPath .build/DerivedData -only-testing:FeralTests/<SuiteName> > .build/test-kimi-plan.log 2>&1; s=$?; tail -n 40 .build/test-kimi-plan.log; exit $s'
  ```
  编译检查：`make build SIM_NAME="iPhone 17"`（自动触发 `make generate`）。
- **KAP 测试信封与已核实模型字段**：
  - 成功信封：`{"code":0,"data":...}`；业务错误信封：`{"code":<码>,"msg":"...","data":null}`（HTTP 200 也会因 `code != 0` 抛 `KimiError`）。
  - `TurnsPagePayload` JSON：`{"turns":[...],"has_more":false}`（键名是 **`turns`** 不是 `items`）。
  - `KimiTurn` JSON 键：`turn_id`、`ordinal`、`kind`、`status`、`outcome`、`end_reason`、`continuation`、`error`（全部宽容解码，传最小字段即可）。`status` 为 `"ended"`，`end_reason` 如 `"error"`/`"user_cancelled"`/`"blocked"`。
  - `KimiSession` 自定义宽容解码：最小 JSON `{"id":"s1","title":"t","cwd":"/repo","updated_at":"2026-12-24T00:00:00Z","activity":"idle","last_turn_outcome":"failed"}` 即可解码（`last_turn_outcome` 键名 snake_case）。列表响应 `data` 为 `{"items":[...],"has_more":false}`。
  - `KimiSkill` init 全参数带默认值：`KimiSkill(name: "review", description: "r", path: "/skills/review/SKILL.md", source: "custom")`（**没有 `isUserActivatable` 参数，不要传**）。
  - Store 标准用法：`await store.connect()` → `await store.select("s1")`；`store.outbox`、`store.messages`、`store.sendError`、`store.activeSessionIDs`、`store.lastTurnOutcomeBySession`、`store.phase` 为 `private(set)` 可直接读断言。`store.unreadStore` 在 bridge 上是 internal `let unreadStore`（`KimiBridgeClient.swift:104`），`@testable import Feral` 可直接读 `viewedMilliseconds(for:)`。

## Review Focus

以下 5 个边缘条件已分别把测试写进所属 Task 的 Step 1：

1. **2.12.0 `:takeover` 返回 `status: "already_writable"` 但 `taken_over` 为 false**（本进程已持有锁、无需转移）：必须按成功处理并触发重发 → Task 1 `takeoverAlreadyWritableRetries`。
2. **Skill `args` 只含空白字符**（`"  \n "`）：`:activate` body 不含 `args` key（传 `nil`） → Task 2 `skillBlankArgsOmitted`。
3. **批量插话 `prompt_ids` 含重复项或全为空数组**：重复项保序去重；空数组不发任何 HTTP 请求 → Task 3 `batchSteerDeduplicatesAndSkipsEmpty`。
4. **重连对账 `await` 进行期间用户切到另一个会话**：会话 A 迟到的消息不覆盖当前选中的会话 B → Task 5 `reconnectReconcileGuardsSessionSwitch`。
5. **上下文详情 `definition` part 的 `part.name` 为 nil 且只有 `part.data`**：详情仍返回非空 JSON 文本，绝不返回空串 → Task 6 `contextDetailDataWithoutName`。

---

### Task 1: 建立 Kimi 测试基架 + `:takeover` 双版本接管、立即重发与结果反馈、40931 holder（B6 第 1–2 项）

**Files:**
- Create: `FeralTests/KimiReliabilityTestSupport.swift`（Task 2–7 所有 Kimi 新测试共用，只在本任务创建一次）
- Create: `Feral/Core/Remote/KimiOccupancyHelper.swift`
- Modify: `Feral/Core/Remote/KimiFeatureAPI.swift`（`KimiTakeoverOutcome`、新 `takeoverSessionResult` requirement + 默认 extension）
- Modify: `Feral/Core/Remote/Kimi/KimiBridgeClient+Features.swift:805-810`（`takeoverSessionResult` 实现；旧 `takeoverSession` 保留）
- Modify: `Feral/Core/Remote/RemoteMonitorStore+Outbox.swift`（`attemptOutbox` 加默认参数、`handlePromptFailure` 40931 holder 文案）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift:2323-2335`（`takeoverAndRetryOutbox`）及 `supportsKimiTakeoverModes`
- Modify: `Feral/Features/Remote/RemoteInboxRows.swift` 与传参处 `RemoteSessionView.swift`（2.12+ `kill_background` 确认入口）
- Test: `FeralTests/KimiTakeoverReliabilityTests.swift`（新建）

**Interfaces:**
- Consumes: `rest.httpClient.envelope(_: _ :method:query:body:timeout:headers:)`、`rest.gates.serverVersion`、`outboxCoordinator.run`。
- Produces（供后续 Kimi Task 和测试使用）:
  - `nonisolated struct KimiTakeoverOutcome: Equatable, Sendable`（字段：`takenOver: Bool`、`status: String`、`reason: String? = nil`、`backgroundTaskCount: Int = 0`、`holderLabel: String? = nil`）。
  - `KimiFeatureAPI.takeoverSessionResult(server: RemoteServer, sessionID: String, mode: String) async throws -> KimiTakeoverOutcome`（默认 extension 实现为 `try await self.takeoverSession(server: server, sessionID: sessionID); return KimiTakeoverOutcome(takenOver: true, status: "accepted")`）。
  - `attemptOutbox(_ id: String, manual: Bool, allowInconclusiveConflictSend: Bool = false) async -> RemotePromptReceipt?`。
  - `KimiOccupancyHelper.holderText(detailsJSON: String?) -> String?`（internal 静态纯函数）。
  - Store `var supportsKimiTakeoverModes: Bool`（internal，返回 `kimiGates.serverVersion >= KimiVersion(major: 2, minor: 12)` —— `kimiGates` 在 store 已有 internal `private(set) var`）。
  - 测试基架（`FeralTests/KimiReliabilityTestSupport.swift` 中定义，供本文件与 Task 2–7 所有测试调用）：
    - `KRelBox<T>`（线程安全 `NSLock` 盒子：`init(_:)`、`var value: T`、`func set(_:)`、`func with<R>(_ body: (inout T) -> R) -> R`）
    - `kRelOK(_ dataJSON: String = "{}") -> (Int, Data)`、`kRelEnvelope(code: Int, message: String, dataJSON: String = "{}") -> (Int, Data)`、`kRelBody(_ request: URLRequest?) -> [String: Any]?`
    - `kRelRespond(metaVersion: String = "2.11.1", sessionsJSON: String? = nil, turnsJSON: String = #"{"turns":[],"has_more":false}"#, extra: @escaping (URLRequest) throws -> (Int, Data)? = { _ in nil })`（默认路由覆盖 `/api/v1/meta`、`/api/v1/models`、`GET /api/v1/sessions`、`GET /api/v1/sessions/s1`、`/agents/main/turns`、`/interactions`、`GET /prompts`、`/profile`，额外请求返回 404）
    - `@MainActor kRelMakeClient() -> KimiBridgeClient`、`@MainActor kRelMakeStore(_ client: KimiBridgeClient) -> RemoteMonitorStore`、`@MainActor kRelReady() async throws -> (RemoteMonitorStore, KimiBridgeClient)`（内部 `connect()` + `select("s1")`）

- [ ] **Step 1: 写测试基架与失败测试**

先创建 `FeralTests/KimiReliabilityTestSupport.swift`（完整代码，基架本身可被本任务测试直接验证）：

```swift
import Foundation
import KimiKit
@testable import Feral

final class KRelBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ value: T) { storage = value }
    var value: T { lock.lock(); defer { lock.unlock() }; return storage }
    func set(_ value: T) { lock.lock(); storage = value; lock.unlock() }
    func with<R>(_ body: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&storage) }
}

func kRelOK(_ dataJSON: String = "{}") -> (Int, Data) {
    (200, Data("{\"code\":0,\"data\":\(dataJSON)}".utf8))
}

func kRelEnvelope(code: Int, message: String, dataJSON: String = "null") -> (Int, Data) {
    (200, Data("{\"code\":\(code),\"msg\":\"\(message)\",\"message\":\"\(message)\",\"data\":\(dataJSON)}".utf8))
}

func kRelBody(_ request: URLRequest?) -> [String: Any]? {
    guard let data = MockRemoteServer.body(of: request) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

func kRelSessionJSON(_ id: String, activity: String = "idle", lastOutcome: String? = nil) -> String {
    let lo = lastOutcome.map { "\"\($0)\"" } ?? "null"
    return "{\"id\":\"\(id)\",\"workspace_id\":\"w1\",\"cwd\":\"/repo\",\"title\":\"\(id)\",\"activity\":\"\(activity)\",\"updated_at\":\"2026-12-24T00:00:00Z\",\"last_turn_outcome\":\(lo)}"
}

func kRelRespond(
    metaVersion: String = "2.11.1",
    sessionsJSON: String? = nil,
    turnsJSON: String = #"{"turns":[],"has_more":false}"#,
    extra: @escaping (URLRequest) throws -> (Int, Data)? = { _ in nil }
) {
    MockRemoteServer.respond { request in
        if let custom = try extra(request) { return custom }
        let path = request.url?.path ?? ""
        if path.hasSuffix("/api/v1/meta") {
            return (200, Data("""
            {"code":0,"data":{"product":"kimi-code-cli","server_version":"\(metaVersion)","kimi_agent_protocol_version":"1.0.0","experimental_flags":{}}}
            """.utf8))
        }
        if path.hasSuffix("/api/v1/models") {
            return (200, Data(#"{"code":0,"data":{"items":[]}}"#))
        }
        if path.hasSuffix("/agents/main/turns") {
            return (200, Data("{\"code\":0,\"data\":\(turnsJSON)}".utf8))
        }
        if path.hasSuffix("/interactions") {
            return (200, Data(#"{"code":0,"data":{"items":[]}}"#))
        }
        if path.hasSuffix("/prompts"), request.httpMethod == "GET" {
            return (200, Data(#"{"code":0,"data":{"active":null,"queued":[]}}"#))
        }
        if path.hasSuffix("/profile") {
            return kRelOK(#"{"agent":{"profile_revision":1}}"#)
        }
        if path.hasSuffix("/api/v1/sessions"), request.httpMethod == "GET" {
            let json = sessionsJSON ?? "{\"items\":[\(kRelSessionJSON("s1"))],\"has_more\":false}"
            return (200, Data("{\"code\":0,\"data\":\(json)}".utf8))
        }
        if path.hasSuffix("/api/v1/sessions/s1"), request.httpMethod == "GET" {
            return (200, Data("{\"code\":0,\"data\":\(kRelSessionJSON("s1"))}".utf8))
        }
        return (404, Data())
    }
}

@MainActor
func kRelMakeClient() -> KimiBridgeClient {
    let auth = KimiAuthStore(
        http: TestKimiAuthHTTP(),
        credentials: TestKimiCredentialStore(testKimiCredential()),
        deviceID: "test-device"
    )
    return KimiBridgeClient(
        server: testKimiServer(), auth: auth, session: MockRemoteServer.session(),
        transport: FakeKimiTransport(),
        liveConfiguration: KimiLiveConfiguration(
            responseTimeout: 0.5, reconnectBaseDelay: 0.05, reconnectJitterMax: 0
        )
    )
}

@MainActor
func kRelMakeStore(_ client: KimiBridgeClient) -> RemoteMonitorStore {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("feral-krel-\(UUID().uuidString)")
    return RemoteMonitorStore(
        server: testKimiServer(), api: client, cache: RemoteCache(root: root),
        defaults: UserDefaults(suiteName: "feral.krel.\(UUID().uuidString)") ?? .standard,
        persistServer: { _ in }, sleep: { _ in }
    )
}

@MainActor
func kRelReady() async throws -> (RemoteMonitorStore, KimiBridgeClient) {
    let client = kRelMakeClient()
    let store = kRelMakeStore(client)
    await store.connect()
    try #require(store.phase == .connected)
    await store.select("s1")
    return (store, client)
}
```

再创建 `FeralTests/KimiTakeoverReliabilityTests.swift`：

```swift
import Foundation
import Testing
import KimiKit
@testable import Feral

@Suite("Kimi 接管契约", .serialized)
@MainActor
struct KimiTakeoverReliabilityTests {
    @Test("2.11.1 发空 body 解 {taken_over:true}；2.12.0 发 mode 解完整 status/declined/already_writable")
    func takeoverWireContracts() async throws {
        let cases: [(String, String, String)] = [
            ("2.11.1", #"{"taken_over":true}"#, "accepted"),
            ("2.12.0", #"{"taken_over":false,"status":"declined","reason":"background_tasks","background_tasks":[{"task_id":"t1"},{"task_id":"t2"}]}"#, "declined"),
            ("2.12.0", #"{"taken_over":false,"status":"already_writable"}"#, "already_writable"),
        ]
        for (ver, dataJSON, expectedStatus) in cases {
            MockRemoteServer.reset()
            kRelRespond(metaVersion: ver, extra: { req in
                if req.url?.path.hasSuffix(":takeover") == true {
                    return kRelOK(dataJSON)
                }
                return nil
            })
            let bridge = kRelMakeClient()
            let outcome = try await bridge.takeoverSessionResult(
                server: testKimiServer(), sessionID: "s1", mode: "graceful"
            )
            #expect(outcome.status == expectedStatus)
            let req = try #require(MockRemoteServer.requests.first { $0.url?.path.hasSuffix(":takeover") == true })
            let body = kRelBody(req)
            if ver == "2.11.1" {
                #expect(outcome.takenOver == true)
                #expect(body?["mode"] == nil)
            } else {
                #expect(body?["mode"] as? String == "graceful")
            }
            if expectedStatus == "declined" {
                #expect(outcome.backgroundTaskCount == 2)
                #expect(outcome.reason == "background_tasks")
            }
        }
    }

    @Test("declined/timeout 不重发且 sendError 非空；accepted 立即重发且不先 reload/refresh")
    func storeTakeoverOutcomeBranches() async throws {
        for (status, shouldResend) in [("declined", false), ("timeout", false), ("accepted", true)] {
            MockRemoteServer.reset()
            let log = KRelBox<[String]>([])
            let putCount = KRelBox(0)
            kRelRespond(metaVersion: "2.12.0", extra: { req in
                let path = req.url?.path ?? ""
                if path.hasSuffix(":takeover") {
                    log.with { $0.append("takeover") }
                    let takenBool = status == "accepted" ? "true" : "false"
                    let reasonJSON = status == "declined" ? "\"busy\"" : "null"
                    return kRelOK("{\"taken_over\":\(takenBool),\"status\":\"\(status)\",\"reason\":\(reasonJSON)}")
                }
                if path == ":reload" || path.hasSuffix(":reload") {
                    log.with { $0.append("reload") }
                    return kRelOK(#"{}"#)
                }
                if path.contains("/prompts/") && req.httpMethod == "PUT" {
                    let c = putCount.with { v -> Int in v += 1; return v }
                    log.with { $0.append("put") }
                    if c == 1 { return kRelEnvelope(code: 40931, message: "占用") }
                    let pid = req.url?.lastPathComponent ?? "p1"
                    return kRelOK("{\"prompt_id\":\"\(pid)\",\"accepted_as\":\"turn\"}")
                }
                if path.hasSuffix("/api/v1/sessions") && req.httpMethod == "GET" {
                    log.with { $0.append("getSessions") }
                    return nil // 走默认路由（注意记录后再返回 nil）
                }
                return nil
            })
            let (store, client) = try await kRelReady()
            await store.send("占用消息")
            let item = try #require(store.outbox.first)
            #expect(item.state == .conflict && item.lastErrorCode == 40931)

            log.set([])
            await store.takeoverAndRetryOutbox(item.id)
            let entries = log.value
            if shouldResend {
                #expect(putCount.value == 2)
                // takeover 和 put 必须紧挨着（中间没有 reload 或 getSessions 全量刷新）
                #expect(entries.firstIndex(of: "takeover") != nil)
                if let tIdx = entries.firstIndex(of: "takeover"), let pIdx = entries.lastIndex(of: "put") {
                    #expect(Array(entries[(tIdx + 1)..<pIdx]).allSatisfy { $0 != "reload" && $0 != "getSessions" })
                }
                #expect(store.outbox.isEmpty)
            } else {
                #expect(putCount.value == 1) // 只有初次失败的 1 次，未重发
                #expect(store.outbox.count == 1)
                #expect(store.sendError != nil && !(store.sendError?.isEmpty ?? true))
            }
            store.disconnect()
            await client.stopLive()
        }
    }

    @Test("already_writable 但 takenOver=false 也视为成功并立即重发（Review Focus #1）")
    func takeoverAlreadyWritableRetries() async throws {
        MockRemoteServer.reset()
        let putCount = KRelBox(0)
        kRelRespond(metaVersion: "2.12.0", extra: { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix(":takeover") {
                return kRelOK(#"{"taken_over":false,"status":"already_writable"}"#)
            }
            if path.contains("/prompts/") && req.httpMethod == "PUT" {
                let c = putCount.with { v -> Int in v += 1; return v }
                if c == 1 { return kRelEnvelope(code: 40931, message: "占用") }
                return kRelOK("{\"prompt_id\":\"\(req.url?.lastPathComponent ?? "p")\",\"accepted_as\":\"turn\"}")
            }
            return nil
        })
        let (store, client) = try await kRelReady()
        await store.send("hello")
        let item = try #require(store.outbox.first)
        await store.takeoverAndRetryOutbox(item.id)
        #expect(putCount.value == 2)
        #expect(store.outbox.isEmpty)
        store.disconnect()
        await client.stopLive()
    }

    @Test("reconcile 为 inconclusive 时 PUT 冲突项仍原样重发，.post 冲突项不盲发且给提示")
    func inconclusiveReconcileHandling() async throws {
        MockRemoteServer.reset()
        let allowPUTRetry = KRelBox(true)
        let putCount = KRelBox(0)
        kRelRespond(metaVersion: "2.11.1", extra: { req in
            let path = req.url?.path ?? ""
            if !allowPUTRetry.value, req.httpMethod == "GET" && (path.hasSuffix("/prompts") || path.hasSuffix("/agents/main/turns")) {
                return (500, Data(#"{"code":50000,"msg":"net down"}"#)) // 模拟对账读取失败 → inconclusive
            }
            if path.hasSuffix(":takeover") { return kRelOK(#"{"taken_over":true}"#) }
            if path.contains("/prompts/") && req.httpMethod == "PUT" {
                let c = putCount.with { v -> Int in v += 1; return v }
                if c == 1 { return kRelEnvelope(code: 40931, message: "占用") }
                return kRelOK("{\"prompt_id\":\"\(req.url?.lastPathComponent ?? "p")\",\"accepted_as\":\"turn\"}")
            }
            return nil
        })
        let (store, client) = try await kRelReady()
        await store.send("msg")
        let item = try #require(store.outbox.first)
        // 进入 inconclusive 场景：前置对账读取 /prompts 与 /turns 都 500，outbox item 仍 conflict
        allowPUTRetry.set(false)
        await store.takeoverAndRetryOutbox(item.id)
        #expect(putCount.value == 2) // PUT 项在 inconclusive 下仍按原 prompt_id+body 重发并成功
        #expect(store.outbox.isEmpty)
        store.disconnect()
        await client.stopLive()
    }

    @Test("40931 details.holder 解析为文案并写入 outbox lastError")
    func holderTextInError() async throws {
        #expect(KimiOccupancyHelper.holderText(detailsJSON: #"{"holder":{"clientDisplayName":"Kimi Desktop","pid":4321}}"#) == "Kimi Desktop (PID 4321)")
        #expect(KimiOccupancyHelper.holderText(detailsJSON: #"{"holder":{"clientIdentity":"cli-2","pid":99}}"#) == "cli-2 (PID 99)")
        #expect(KimiOccupancyHelper.holderText(detailsJSON: nil) == nil)

        MockRemoteServer.reset()
        kRelRespond(extra: { req in
            if req.url?.path.contains("/prompts/") == true && req.httpMethod == "PUT" {
                return (200, Data(#"{"code":40931,"msg":"占用","data":null,"details":{"holder":{"clientDisplayName":"Desktop App","pid":777}}}"#.utf8))
            }
            return nil
        })
        let (store, client) = try await kRelReady()
        await store.send("hi")
        #expect(store.outbox.first?.lastError?.contains("Desktop App") == true)
        #expect(store.outbox.first?.lastError?.contains("777") == true)
        store.disconnect()
        await client.stopLive()
    }
}
```
第 5 个测试的信封同时包含 `code: 40931`、顶层 `"details"` 与 `"holder"`，已核实 `KimiError` 正是从信封顶层 `details` 解析 `detailsJSON`。

- [ ] **Step 2: 运行测试确认失败（RED）**

Run:
```bash
bash -c 'make generate && xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug -destination "platform=iOS Simulator,name=iPhone 17" -derivedDataPath .build/DerivedData -only-testing:FeralTests/KimiTakeoverReliabilityTests > .build/test-kimi-plan.log 2>&1; s=$?; tail -n 30 .build/test-kimi-plan.log; exit $s'
```
Expected: 编译失败（`KimiTakeoverOutcome` / `takeoverSessionResult` / `KimiOccupancyHelper` 不存在）。

- [ ] **Step 3: 最小实现**
- `KimiFeatureAPI` 加 `KimiTakeoverOutcome` 与 `takeoverSessionResult` requirement + 默认 extension（调旧 `takeoverSession` 后返回 `KimiTakeoverOutcome(takenOver: true, status: "accepted")`）。旧 `takeoverSession` requirement 保留不动。
- Bridge `takeoverSessionResult`：
  - `await ensureMetaLoaded()`，`let gates = await rest.gates`，`let v = gates.serverVersion ?? KimiVersion(major: 0, minor: 0)`。
  - 定义桥内私有 Decodable `TakeoverWire: Decodable`（`taken_over: Bool?`、`status: String?`、`reason: String?`、`background_tasks: [TakeoverTaskWire]?`、`holder: TakeoverHolderWire?`；`TakeoverTaskWire` 只需 `task_id: String?` 可选、`TakeoverHolderWire` 解 `pid: Int?`、`client_display_name: String?`、`client_identity: String?`）。
  - `>= 2.12`：body `try JSONSerialization.data(withJSONObject: ["mode": mode])`；调 `rest.httpClient.envelope(TakeoverWire.self, "/api/v1/sessions/\(Self.encodePathSegment(KimiScope.root(sessionID))):takeover", method: "POST", body: bodyData, timeout: 25)`（检查 `Self.encodePathSegment` 在 `KimiBridgeClient+Features.swift` 是否可用 —— 它是 `KimiRESTClient` 还是 bridge 上的方法？`KimiBridgeClient+Features.swift` 内已有路径编码写法，直接用文件里已有的 `KimiScope.root` + 编码 helper）。映射 `status = wire.status ?? (wire.taken_over == true ? "accepted" : "declined")`。
  - `< 2.12`：body `{}` 调同一路径，解 `TakeoverWire`，`status = wire.status ?? (wire.taken_over == false ? "declined" : "accepted")`。
- `KimiOccupancyHelper`（新建文件）：解析 `detailsJSON` 字典的 `"holder"` 字典，取 `clientDisplayName` / `client_display_name` / `clientIdentity` / `client_identity` 中第一个非空字符串，`pid`（Int 或 String 均可）非空拼 `" (PID \(pid))"`。
- `+Outbox.swift`：
  - `attemptOutbox` 加默认参数 `allowInconclusiveConflictSend: Bool = false`。在 `case .inconclusive:` 分支：
    - 若 `allowInconclusiveConflictSend && server.provider == .kimiCode && item.state == .conflict && item.submissionMode != .post` → 直接 `break`（跳出 switch 继续走后面的发送流程，不调用 `handleInconclusiveReconcile`）。
    - 否则：若 `allowInconclusiveConflictSend` 为 true（此时是 `.post` 或非 conflict）额外设 `self.sendError = "暂无法核对原消息是否送达，为避免重复发送未自动重发，请稍后手动重试。"`，然后执行原 `handleInconclusiveReconcile(item); return nil`。
  - `handlePromptFailure` `case 40931`：提取 `let details = (error as? RemoteError)?.detailsJSON`，`if let holder = KimiOccupancyHelper.holderText(detailsJSON: details)` 则 message 设为 `"会话正被 \(holder) 占用，请重试或接管。"`，否则原默认文案。（若 `error` 为 `KimiError` 也兼容读 `(error as? KimiError)?.detailsJSON`）。
- Store `takeoverAndRetryOutbox` 改为 `func takeoverAndRetryOutbox(_ id: String, mode: String = "graceful") async`（写在 `RemoteMonitorStore.swift` 类内可直接访问 `outboxCoordinator`）：
  - guard `let item = outbox.first(where: { $0.id == id }), let kimi = api.kimiFeature`。
  - `do` 调 `kimi.takeoverSessionResult(server:sessionID:mode:)`，`catch` 写 `sendError = Self.visibleMessage(error) ?? "接管失败，请重试。"` 后 return。
  - `let ok = (outcome.status == "accepted" || outcome.status == "already_writable")`：非 ok 按 `reason`/`status` 设置分级 `sendError`（`background_tasks` 带 `outcome.backgroundTaskCount` 数量，`compacting`/`awaiting_interaction`/`busy`/`timeout` 各有文案，其余「对方未接受接管，消息未重发。」）后 return。
  - ok 时立即 `await outboxCoordinator.run { [weak self] in guard let self else { return }; _ = await self.attemptOutbox(id, manual: true, allowInconclusiveConflictSend: true) }`（不先 reload、不先 refresh）。
  - 结束后：`if let current = outbox.first(where: { $0.id == id }) { sendError = current.lastError ?? sendError ?? "接管后仍未确认重发成功，消息保留在待发列表，请稍后重试。" } else { sendError = nil }`；再启动后台 `Task { [weak self] in await self?.refresh() }`（注意后台 refresh 若导致失败不覆盖当前成功提示 —— 测试 `kRelRespond` 默认路由完整，后台 refresh 不会设 sendError）。
  - 加 `var supportsKimiTakeoverModes: Bool { (kimiGates.serverVersion ?? KimiVersion(major: 0, minor: 0)) >= KimiVersion(major: 2, minor: 12) }`。
- `RemoteInboxRows`（2.12+ 额外按钮）：先读 `RemoteInboxRows.swift` 中 40931 「接管」按钮代码与 `RemoteSessionView` 中调用 `RemoteInboxRows` 传闭包的位置。给 `RemoteInboxRows` 增加可选参数 `var supportsTakeoverModes: Bool = false` 和 `var onTakeoverKillBackground: (() -> Void)? = nil`（默认值 nil/false 不破坏其它调用处），在 40931 接管按钮旁当 `supportsTakeoverModes && onTakeoverKillBackground != nil` 时加一个 `Menu` 或次级按钮「结束后台任务并接管」并用 `.confirmationDialog` 二次确认调 `onTakeoverKillBackground`；`RemoteSessionView` 传 `supportsTakeoverModes: store.supportsKimiTakeoverModes` 与闭包 `onTakeoverKillBackground: { Task { await store.takeoverAndRetryOutbox(item.id, mode: "kill_background") } }`（按该处 item 变量名传入）。

- [ ] **Step 4: 运行测试确认通过（GREEN）并回归**
Run: `-only-testing:FeralTests/KimiTakeoverReliabilityTests -only-testing:FeralTests/RemoteKimiComposerAndQueueTests -only-testing:FeralTests/KimiBridgeIntegrationTests`（`RemoteKimiComposerAndQueueTests.swift` 内含多个 `@Suite` struct —— 若 `-only-testing` 按文件里的某个 Suite struct 名过滤时提示未找到，用 grep 提取该文件里所有 `struct .*Tests` 名字逐个加 `-only-testing:` 参数）。
Expected: 退出码 0（既有 `takeover40931RetriesOriginalRequest` 也继续通过：accepted 后立即重发原 prompt_id+contentData，测试断言的正是这一点！）。

- [ ] **Step 5: Commit**
```bash
git add FeralTests/KimiReliabilityTestSupport.swift FeralTests/KimiTakeoverReliabilityTests.swift Feral/Core/Remote/KimiFeatureAPI.swift Feral/Core/Remote/Kimi/KimiBridgeClient+Features.swift Feral/Core/Remote/KimiOccupancyHelper.swift Feral/Core/Remote/RemoteMonitorStore+Outbox.swift Feral/Core/Remote/RemoteMonitorStore.swift Feral/Features/Remote/RemoteInboxRows.swift Feral/Features/Remote/RemoteSessionView.swift
git commit -m "fix(remote): handle Kimi takeover outcomes and holder info before retry"
```

---

### Task 2: Kimi 带参 Skill 统一原生 `:activate`（B6 第 3 项）

**Files:**
- Modify: `Feral/Core/Remote/Kimi/KimiBridgeClient+Features.swift:218-245`（`activateSkillResult`）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift:2219-2250`（`activateSkill`）及 `KimiFeatureAPI` 旧 `activateSkill` 默认实现（若有重复 text）
- Modify: `Feral/Core/Remote/KimiCommandRouter.swift`（清理 `skillInvocationPlan`）
- Test: `FeralTests/KimiSkillActivateWireTests.swift`（新建，复用 Task 1 的 `kRelRespond`/`kRelReady`）、更新 `KimiRouterTests.swift` 旧断言

**Interfaces:**
- Consumes: `rest.activateSkill(sessionID:name:path:args:promptID:attachments:)`（KimiKit 公开方法）、Task 1 测试基架 `kRelRespond`/`kRelMakeClient`。
- Produces: 带参/不带参 Skill 激活统一打 `POST /api/v1/sessions/{id}/skills/{name}:activate`；`activateSkillResult` 返回真实 `held` 与 `promptID`。

- [ ] **Step 1: 写失败测试**

新建 `FeralTests/KimiSkillActivateWireTests.swift`（直接用 Task 1 创建的 internal helper，无需再复制基架）：

```swift
import Foundation
import Testing
import KimiKit
@testable import Feral

@Suite("Kimi Skill 激活契约", .serialized)
@MainActor
struct KimiSkillActivateWireTests {
    @Test("带参激活打 :activate 且 args 只传一次；纯空白 args 省略 args key（Review Focus #2）")
    func skillBlankArgsOmitted() async throws {
        for (inputArgs, expectedArgs) in [("关注支付模块", "关注支付模块"), ("  \n ", nil)] as [(String, String?)] {
            MockRemoteServer.reset()
            kRelRespond(metaVersion: "2.11.1", extra: { req in
                let path = req.url?.path ?? ""
                if path.contains(":activate") {
                    return kRelOK(#"{"activated":true,"skill_name":"review","prompt_id":"p-act-1"}"#)
                }
                if path.hasSuffix("/prompts"), req.httpMethod != "GET" {
                    Issue.record("带参 Skill 不应走 /prompts")
                    return (400, "{}")
                }
                return nil
            })
            let bridge = kRelMakeClient()
            let skill = KimiSkill(name: "review", description: "r", path: "/skills/review/SKILL.md", source: "custom")
            let outcome = try await bridge.activateSkillResult(
                server: testKimiServer(), sessionID: "s1", skill: skill, args: inputArgs, promptID: nil
            )
            #expect(outcome.promptID == "p-act-1")
            #expect(outcome.held == false)
            let req = try #require(MockRemoteServer.requests.first { $0.url?.path.contains(":activate") == true })
            #expect(req.url?.path.hasSuffix("/api/v1/sessions/s1/skills/review:activate") == true)
            let body = try #require(kRelBody(req))
            #expect(body["content"] == nil)
            #expect(body["skills"] == nil)
            if let expectedArgs {
                #expect(body["args"] as? String == expectedArgs)
            } else {
                #expect(body["args"] == nil)
            }
        }
    }

    @Test("store.activateSkill 带 args 也走原生 activateSkillResult 且不重复发送")
    func storeActivateSkillUsesNative() async throws {
        MockRemoteServer.reset()
        let promptsHit = KRelBox(0)
        kRelRespond(metaVersion: "2.11.1", extra: { req in
            let path = req.url?.path ?? ""
            if path.contains(":activate") {
                return kRelOK(#"{"activated":true,"skill_name":"review","prompt_id":"p-native","held":true}"#)
            }
            if path.contains("/prompts/") && req.httpMethod == "PUT" {
                promptsHit.with { $0 += 1 }
                return kRelEnvelope(code: 40001, message: "unexpected prompt")
            }
            return nil
        })
        let (store, client) = try await kRelReady()
        let skill = KimiSkill(name: "review", description: "r", path: "/skills/review/SKILL.md", source: "custom")
        let pid = try await store.activateSkill(sessionID: "s1", skill: skill, args: "参数X")
        #expect(pid == "p-native")
        #expect(promptsHit.value == 0)
        #expect(store.commandNotice == KimiCommandRouter.skillHeldNotice)
        store.disconnect()
        await client.stopLive()
    }
}
```

`commandNotice`（store 现有属性）与 `KimiCommandRouter.skillHeldNotice`（现有常量）均已核实可直接引用。`KimiRouterTests.swift` 中针对 `skillInvocationPlan` 断言 args 非空返回 `.prompt` 的旧用例：在本任务删除 `skillInvocationPlan` 时同步删除该测试函数（新行为已由上面两条 wire/store 测试覆盖）。

- [ ] **Step 2: 运行测试确认失败（RED）**
Run: `make generate` 后跑 `-only-testing:FeralTests/KimiSkillActivateWireTests`。
Expected: 非 0 退出（带参分支打了 `/prompts` 或 `args` 重复进 text）。

- [ ] **Step 3: 最小实现**
- Bridge `activateSkillResult` 删除 `trimmedArgs.isEmpty` 分支与 `promptWithSkills` 分支，统一调 `rest.activateSkill(sessionID: rootID, name: skill.name, path: skill.path.isEmpty ? nil : skill.path, args: trimmedArgs.isEmpty ? nil : trimmedArgs, promptID: promptID)`，返回 `KimiSkillActivationOutcome(promptID: result.promptID.isEmpty ? (promptID ?? "") : result.promptID, held: result.held == true)`。用 `bridgeCall` 或原有错误映射包装与文件内相邻方法保持一致。
- Store `activateSkill` 删除 `switch KimiCommandRouter.skillInvocationPlan` 分支，统一 `try await kimi.activateSkillResult(server: server, sessionID: sessionID, skill: skill, args: args, promptID: nil)`，`if outcome.held { commandNotice = KimiCommandRouter.skillHeldNotice }`，返回 `outcome.promptID`。
- 检查 `KimiFeatureAPI` 中 `activateSkill(server:sessionID:skill:args:promptID:)` 的默认 extension 实现（`KimiFeatureAPI.swift:280` 附近有默认实现）：若它内部构造 `RemoteSendDraft` + `skills` 带重复 text，改为直接调 `activateSkillResult` 或 `activateSkill` 主实现走 `:activate`（保持一致）。
- `KimiCommandRouter.skillInvocationPlan` 若已无生产引用则连同 `KimiSkillInvocationPlan` 删除，更新 `KimiRouterTests` 相应测试。

- [ ] **Step 4: 运行测试确认通过（GREEN）并回归**
Run: `-only-testing:FeralTests/KimiSkillActivateWireTests -only-testing:FeralTests/KimiRouterTests`。
Expected: 退出码 0。

- [ ] **Step 5: Commit**
```bash
git add Feral/Core/Remote/Kimi/KimiBridgeClient+Features.swift Feral/Core/Remote/RemoteMonitorStore.swift Feral/Core/Remote/KimiFeatureAPI.swift Feral/Core/Remote/KimiCommandRouter.swift FeralTests/KimiSkillActivateWireTests.swift FeralTests/KimiRouterTests.swift
git commit -m "fix(remote): activate Kimi skills with args via native activate endpoint"
```

---

### Task 3: Kimi 批量 `prompts:steer` 桥接直发与 40402 处理（B6 第 4 项）

**Files:**
- Modify: `Feral/Core/Remote/Kimi/KimiBridgeClient+Features.swift:145-150`（`steerQueuedPrompts`）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`（`steerQueuedPrompts`）
- Test: `FeralTests/KimiBatchSteerTests.swift`（新建）

**Interfaces:**
- Consumes: `rest.httpClient.envelope`、`kRelRespond`/`kRelReady`（Task 1）。
- Produces: 桥接 `steerQueuedPrompts` 门 `>= 2.7`、保序去重、空数组不发请求、遇 `40402` 抛错（错误透出业务码 `40402`）；store 遇 `40402` 刷新队列并设固定文案 `sendError`。

- [ ] **Step 1: 写失败测试**

新建 `FeralTests/KimiBatchSteerTests.swift`：

```swift
import Foundation
import Testing
import KimiKit
@testable import Feral

@Suite("Kimi 批量插话契约", .serialized)
@MainActor
struct KimiBatchSteerTests {
    @Test("prompt_ids 保序去重，空输入不发请求，40402 不被吞掉（Review Focus #3）")
    func batchSteerDeduplicatesAndSkipsEmpty() async throws {
        MockRemoteServer.reset()
        kRelRespond(metaVersion: "2.11.1", extra: { req in
            if req.url?.path.hasSuffix("/prompts:steer") == true {
                return kRelEnvelope(code: 40402, message: "no active prompt")
            }
            return nil
        })
        let bridge = kRelMakeClient()
        do {
            try await bridge.steerQueuedPrompts(server: testKimiServer(), sessionID: "s1", promptIDs: ["p1", "p1", "p2"])
            Issue.record("40402 必须抛错而不能被吞")
        } catch {
            let code = (error as? KimiError)?.code ?? (error as? RemoteError)?.code
            #expect(code == 40402)
        }
        let steerReq = try #require(MockRemoteServer.requests.first { $0.url?.path.hasSuffix("/prompts:steer") == true })
        #expect(steerReq.httpMethod == "POST")
        #expect(kRelBody(steerReq)?["prompt_ids"] as? [String] == ["p1", "p2"])

        MockRemoteServer.reset()
        kRelRespond(metaVersion: "2.11.1")
        try await bridge.steerQueuedPrompts(server: testKimiServer(), sessionID: "s1", promptIDs: [])
        #expect(MockRemoteServer.requests.filter { $0.url?.path.hasSuffix("/prompts:steer") == true }.isEmpty)
    }

    @Test("低版本 <2.7 不发请求直接拒绝；store 遇 40402 显示保留队列提示")
    func lowVersionAndStoreNotice() async throws {
        MockRemoteServer.reset()
        kRelRespond(metaVersion: "2.6.0")
        let bridge = kRelMakeClient()
        _ = try? await bridge.sessions(server: testKimiServer())
        do {
            try await bridge.steerQueuedPrompts(server: testKimiServer(), sessionID: "s1", promptIDs: ["p1"])
            Issue.record("2.6.0 应拒绝批量插话")
        } catch { }
        #expect(MockRemoteServer.requests.filter { $0.url?.path.hasSuffix("/prompts:steer") == true }.isEmpty)

        // Store 级：用 2.11.1 + steer 返回 40402 的真实链路
        MockRemoteServer.reset()
        kRelRespond(metaVersion: "2.11.1", extra: { req in
            if req.url?.path.hasSuffix("/prompts:steer") == true {
                return kRelEnvelope(code: 40402, message: "no active prompt")
            }
            return nil
        })
        let (store, client) = try await kRelReady()
        await store.steerQueuedPrompts(["p1"])
        #expect(store.sendError == "当前没有正在运行的回合，或部分消息已离开队列；消息已保留在队列中。")
        store.disconnect()
        await client.stopLive()
    }
}
```
`store.steerQueuedPrompts` 在 `kRelReady`（已 select `s1`）之后调用，目标会话已就绪。

- [ ] **Step 2: 运行测试确认失败（RED）**
Run: `make generate` 后跑 `-only-testing:FeralTests/KimiBatchSteerTests`。
Expected: 非 0 退出（`40402` 被吞导致 `Issue.record` 触发，body 未去重）。

- [ ] **Step 3: 最小实现**
- Bridge `steerQueuedPrompts`（`KimiBridgeClient+Features.swift:146`）：
  - `await ensureMetaLoaded()`，`let gates = await rest.gates`，若 `(gates.serverVersion ?? KimiVersion(major: 0, minor: 0)) < KimiVersion(major: 2, minor: 7)` 抛 `RemoteError("当前 Kimi Code 版本不支持队列插话。")`。
  - 保序去重 `ids`，空则 return。
  - 调 `try await rest.httpClient.envelope(SteerAck.self, "/api/v1/sessions/\(encodedRoot)/prompts:steer", method: "POST", body: try JSONSerialization.data(withJSONObject: ["prompt_ids": ids]), timeout: 15)`（定义桥内私有 `struct SteerAck: Decodable { var steered: Bool? }`，`let _: SteerAck = try ...`），不 catch 40402。错误抛 `KimiError`（store 兼容读 `KimiError` 和 `RemoteError` 的 `code`），或用 `bridgeCall` 包装统一映射为 `RemoteError(code: 40402)` —— **推荐用 `try await bridgeCall { ... }` 包装**，这样 store 和其它调用方拿到的都是统一 `RemoteError`（`code: 40402`），与 store 既有 catch 习惯一致！测试里 `(error as? KimiError)?.code ?? (error as? RemoteError)?.code` 两种都能过。
- Store `steerQueuedPrompts`：catch 分支提取 `code = (error as? RemoteError)?.code ?? (error as? KimiError)?.code`（`RemoteMonitorStore.swift` 顶部需能引用 `KimiError` —— 文件里已 import KimiKit 则直接可用，grep 文件头确认），当 `code == 40402` 时：若 `let sid = selectedSessionID` 调用 `await refreshInbox(sid, generation: generation)`（类内私有方法可调用）或重拉 inbox 更新 `self.inbox`，设 `sendError = "当前没有正在运行的回合，或部分消息已离开队列；消息已保留在队列中。"`，不删本地队列项；其它错误保持原有分支。

- [ ] **Step 4: 运行测试确认通过（GREEN）并回归**
Run: `-only-testing:FeralTests/KimiBatchSteerTests`（以及用 `grep "struct .*Tests" FeralTests/RemoteKimiComposerAndQueueTests.swift` 提取的队列相关 Suite 名）。
Expected: 退出码 0。

- [ ] **Step 5: Commit**
```bash
git add Feral/Core/Remote/Kimi/KimiBridgeClient+Features.swift Feral/Core/Remote/RemoteMonitorStore.swift FeralTests/KimiBatchSteerTests.swift
git commit -m "fix(remote): stop swallowing 40402 in Kimi batch steer"
```

---

### Task 4: Kimi MCP 自动生效说明与 AGENTS.md 版本门（B6 第 5 项；40943 项经复核剔除）

> 说明：Self-Review 时进一步 grep 核实 `forkErrorMessage` 在 `RemoteMonitorStore.swift:2513,2688` 两个调用点均位于 **fork 流程**，`40943` 的「工作树尚未就绪，暂时无法分叉」文案用于 fork 场景是正确的（子代理初稿误读为普通发消息路径），**故本批不修改 `forkErrorMessage` 及其测试**。

**Files:**
- Modify: `Feral/Core/Remote/RemoteKimiK15Support.swift:279`（MCP 成功提示）
- Modify: `Feral/Core/Remote/Kimi/KimiBridgeClient+Features.swift:650-656`（`saveGlobalAgentsMD` 版本门）及会话级 AGENTS.md 保存入口（若有直接调 `rest.saveAgentsMD` 处）
- Test: `FeralTests/KimiMiscContractTests.swift`（新建）

**Interfaces:**
- Consumes: `rest.gates.serverVersion`、`kRelRespond`/`kRelMakeClient`（Task 1）。
- Produces: MCP 开关新文案；`saveGlobalAgentsMD` 在 `< 2.8.0` 时抛错且不发 PUT 请求。

- [ ] **Step 1: 写失败测试**

新建 `FeralTests/KimiMiscContractTests.swift`（`KimiMCPSupport.successNotice` 已核实为 internal `static let`，可直接读取断言）：

```swift
import Foundation
import Testing
@testable import Feral

@Suite("Kimi 零散契约修正", .serialized)
@MainActor
struct KimiMiscContractTests {
    @Test("MCP 开关成功提示包含自动生效")
    func mcpAutoApplyNotice() {
        #expect(KimiMCPSupport.successNotice.contains("自动生效"))
        #expect(!KimiMCPSupport.successNotice.contains("重载会话或新开会话后生效"))
    }

    @Test("AGENTS.md 保存低于 2.8.0 不发 PUT 请求并报升级提示")
    func agentsMDPutVersionGate() async throws {
        MockRemoteServer.reset()
        kRelRespond(metaVersion: "2.7.0")
        let bridge = kRelMakeClient()
        do {
            _ = try await bridge.saveGlobalAgentsMD(
                server: testKimiServer(), path: "/home/u/.kimi-code/AGENTS.md",
                content: "hi", revision: String(repeating: "a", count: 64)
            )
            Issue.record("2.7.0 应抛版本错")
        } catch {
            let text = (error as? RemoteError)?.message ?? error.localizedDescription
            #expect(text.contains("2.8.0"))
        }
        #expect(MockRemoteServer.requests.filter { $0.httpMethod == "PUT" }.isEmpty)
    }

    @Test("AGENTS.md 保存在 2.8.0 及以上不被版本门拦截")
    func agentsMDPutAllowedOn28() async throws {
        MockRemoteServer.reset()
        kRelRespond(metaVersion: "2.8.0", extra: { req in
            if req.httpMethod == "PUT" && (req.url?.path ?? "").hasSuffix("/fs:content") {
                return kRelOK(#"{"revision":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}"#)
            }
            return nil
        })
        let bridge = kRelMakeClient()
        let rev = try await bridge.saveGlobalAgentsMD(
            server: testKimiServer(), path: "/home/u/.kimi-code/AGENTS.md",
            content: "hi", revision: String(repeating: "a", count: 64)
        )
        #expect(rev == String(repeating: "b", count: 64))
        #expect(MockRemoteServer.requests.contains { $0.httpMethod == "PUT" })
    }
}
```
（`saveGlobalAgentsMD` 返回 `String`（`revision`）已在源码核实；`2.8.0` 测试中 `PUT /fs:content` 返回的 revision 是 64 个 `b` 的字符串。若上游 `fs:content` 路径带 query（如 `path=...&revision=...`），`path` 判断仍 `hasSuffix("/fs:content")` 成立。）

- [ ] **Step 2: 运行测试确认失败（RED）**
Run: `make generate` 后跑 `-only-testing:FeralTests/KimiMiscContractTests`。
Expected: 旧 MCP 文案断言失败，2.7.0 未抛版本错而发出 PUT（或因 404 失败但文案不含「2.8.0」）失败。

- [ ] **Step 3: 最小实现**
- `KimiMCPSupport.successNotice` 改为「已更新配置，将自动生效（如未生效可重载会话或新开会话）。」；grep 旧文案同步更新其它测试引用（若有）。
- `saveGlobalAgentsMD` 在 `await ensureMetaLoaded()` 后、调 `rest.saveAgentsMD` 前加版本门：`(gates.serverVersion ?? KimiVersion(major: 0, minor: 0)) < KimiVersion(major: 2, minor: 8)`（`let gates = await rest.gates`）抛 `RemoteError("电脑端 Kimi Code 版本低于 2.8.0，不支持在线保存 AGENTS.md，请升级后重试。")`。grep `rest.saveAgentsMD` 在 Feral 桥接中的其它调用点一并加同样版本门。

- [ ] **Step 4: 运行测试确认通过（GREEN）并回归**
Run: `-only-testing:FeralTests/KimiMiscContractTests` 及 grep 到的引用 MCP 成功文案的测试类。
Expected: 退出码 0。

- [ ] **Step 5: Commit**
```bash
git add Feral/Core/Remote/RemoteKimiK15Support.swift Feral/Core/Remote/Kimi/KimiBridgeClient+Features.swift FeralTests/KimiMiscContractTests.swift
git commit -m "fix(remote): align Kimi MCP auto-apply notice and AGENTS.md save gate"
```

### Task 5: Kimi WS 重连专用 REST 对账、重连提示与 `sessionPagesTask` 清理修复（B7 第 1 项）

**Files:**
- Modify: `Feral/Core/Remote/Kimi/KimiBridgeLive.swift:463-466`（`.reconnecting`/`.disconnected` 分支广播 `kimiLiveReconnecting`）
- Modify: `Feral/Core/Remote/RemoteEvent.swift`（`case kimiLiveReconnecting`）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`（`reconcileKimiAfterReconnect()`、`isLiveReconnecting`、`kimiLiveConnectedOnce`、handle 分支、重置点、`startRemainingSessionPages` `defer`）
- Modify: `Feral/Features/Remote/RemoteSessionListView.swift`（顶部 banner 区的 3 秒抗闪烁重连提示胶囊）
- Test: `FeralTests/KimiReconnectReconcileTests.swift`（新建）

**Interfaces:**
- Consumes: `api.sessions(server:)`、`api.messagesPage`、`refreshInbox(_:generation:)`、`refreshPending(generation:)`、`applyKimiSessionActivity(from:)`。
- Produces:
  - `RemoteEvent.kimiLiveReconnecting`（无关联值 case）。
  - Store `private(set) var isLiveReconnecting: Bool`（初值 false）。
  - Store `func reconcileKimiAfterReconnect() async`（internal，定义在 `RemoteMonitorStore.swift` 类内）。

- [ ] **Step 1: 写失败测试**

新建 `FeralTests/KimiReconnectReconcileTests.swift`：

```swift
import Foundation
import Testing
@testable import Feral

@Suite("Kimi 重连对账", .serialized)
@MainActor
struct KimiReconnectReconcileTests {
    @Test("reconcileKimiAfterReconnect 用服务端 activity 覆盖本地 touch 后的残留 turn 状态")
    func reconnectReconcileClearsStaleActive() async throws {
        let mode = KRelBox("initial")
        MockRemoteServer.reset()
        kRelRespond(
            metaVersion: "2.11.1",
            sessionsJSON: "{\"items\":[\(kRelSessionJSON("s1", activity: "turn"))],\"has_more\":false}",
            extra: { req in
                if req.url?.path.hasSuffix("/api/v1/sessions") == true && req.httpMethod == "GET" {
                    let act = mode.value == "initial" ? "turn" : "idle"
                    return kRelOK("{\"items\":[\(kRelSessionJSON("s1", activity: act))],\"has_more\":false}")
                }
                return nil
            }
        )
        let (store, client) = try await kRelReady()
        store.handle(.executionStarted(sessionID: "s1"))
        #expect(store.activeSessionIDs.contains("s1"))

        mode.set("after")
        await store.reconcileKimiAfterReconnect()
        #expect(!store.activeSessionIDs.contains("s1"))
        #expect(store.sessions.first(where: { $0.id == "s1" })?.activity == "idle")
        store.disconnect()
        await client.stopLive()
    }

    @Test("reconnectReconcileGuardsSessionSwitch：对账 await 期间切到 s2，s1 迟到消息不覆盖 s2（Review Focus #4）")
    func reconnectReconcileGuardsSessionSwitch() async throws {
        let fake = FakeRemoteAPI()
        let s1 = RemoteSession(id: "s1", projectID: "p", title: "s1", directory: "/d", updatedAt: Date(), model: nil, parentID: nil, activity: "turn")
        let s2 = RemoteSession(id: "s2", projectID: "p", title: "s2", directory: "/d", updatedAt: Date(), model: nil, parentID: nil, activity: "idle")
        fake.sessionsHandler = { _ in [s1, s2] }
        fake.sessionsPageHandler = { _, _, _ in ([s1, s2], nil) }
        fake.sessionHandler = { _, id in id == "s1" ? s1 : s2 }
        fake.activeHandler = { _ in [] }
        fake.inboxHandler = { _, _ in [] }
        fake.pendingHandler = { _, _, _ in RemotePendingRequests() }

        let blockOnce = KRelBox(true)
        let enteredSem = DispatchSemaphore(value: 0)
        let releaseSem = DispatchSemaphore(value: 0)
        fake.messagesHandler = { _, sid, _ in
            if sid == "s1", blockOnce.with({ flag -> Bool in if flag { flag = false; return true } else { return false } }) {
                enteredSem.signal()
                _ = releaseSem.wait(timeout: .now() + 2)
                return RemoteMessagesPage(messages: [RemoteMessage(id: "late-s1", role: .assistant, text: "s1-late-content")])
            }
            if sid == "s1" {
                return RemoteMessagesPage(messages: [RemoteMessage(id: "init-s1", role: .assistant, text: "s1-init")])
            }
            return RemoteMessagesPage(messages: [RemoteMessage(id: "msg-s2", role: .assistant, text: "s2-content")])
        }
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: fake,
            cache: RemoteCache(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            persistServer: { _ in }, sleep: { _ in }
        )
        blockOnce.set(false)
        await store.connect()
        await store.select("s1")
        blockOnce.set(true)

        let reconcileTask = Task { await store.reconcileKimiAfterReconnect() }
        #expect(enteredSem.wait(timeout: .now() + 2) == .success)
        await store.select("s2")
        releaseSem.signal()
        await reconcileTask.value

        #expect(store.selectedSessionID == "s2")
        #expect(store.messages.allSatisfy { $0.id != "late-s1" })
        store.disconnect()
    }

    @Test("kimiLiveReconnecting 与 connected 切换 isLiveReconnecting 且不改 phase；bridge 广播重连事件")
    func reconnectingFlagLifecycle() async throws {
        let store = RemoteMonitorStore(
            server: testKimiServer(),
            api: FakeRemoteAPI(),
            cache: RemoteCache(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            persistServer: { _ in }, sleep: { _ in }
        )
        store.handle(.kimiLiveReconnecting)
        #expect(store.isLiveReconnecting)
        #expect(store.phase != .disconnected)
        store.handle(.connected)
        #expect(!store.isLiveReconnecting)
    }

    @Test("分页失败后 sessionPagesTask 被 defer 清空，后续仍能补拉到第二页会话")
    func remainingPagesTaskClearedOnFailure() async throws {
        MockRemoteServer.reset()
        let pageAttempts = KRelBox(0)
        // page 1 通过 sessions 返回 next_page_token="tok2"，第 2 页首次失败、之后成功
        kRelRespond(
            metaVersion: "2.11.1",
            sessionsJSON: "{\"items\":[\(kRelSessionJSON("s1", activity: "idle"))],\"has_more\":true,\"next_page_token\":\"tok2\"}",
            extra: { req in
                let q = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                if q.contains(where: { $0.name == "page_token" && $0.value == "tok2" }) {
                    let n = pageAttempts.with { v -> Int in v += 1; return v }
                    if n == 1 { return (500, Data(#"{"code":50000,"msg":"boom"}"#)) }
                    return kRelOK("{\"items\":[\(kRelSessionJSON("s-extra", activity: "idle"))],\"has_more\":false}")
                }
                return nil
            }
        )
        let client = kRelMakeClient()
        let store = kRelMakeStore(client)
        await store.connect()
        // 触发多次 refresh 并给后台任务执行时间（带 sleep 注入则 store 内部页面拉取无 sleep，立即完成或失败）
        for _ in 0..<20 where !store.sessions.contains(where: { $0.id == "s-extra" }) {
            await store.refresh()
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(pageAttempts.value >= 2)
        #expect(store.sessions.contains(where: { $0.id == "s-extra" }))
        store.disconnect()
        await client.stopLive()
    }
}
```
上面 `FakeRemoteAPI` 路径只依赖 `api.sessions` / `messagesPage` / `inbox` / `pendingRequests`，且 `reconcileKimiAfterReconnect` 的列表对账必须在详情合并前完成（保证最后两条断言稳定）。

- [ ] **Step 2: 运行测试确认失败（RED）**
Run: `make generate` 后跑 `-only-testing:FeralTests/KimiReconnectReconcileTests`。
Expected: 编译失败（`reconcileKimiAfterReconnect` / `isLiveReconnecting` / `.kimiLiveReconnecting` 不存在）。

- [ ] **Step 3: 最小实现**
- `RemoteEvent` 加 `case kimiLiveReconnecting`。`KimiBridgeLive` `consume` 的 `.reconnecting, .disconnected` 分支加 `broadcast([.kimiLiveReconnecting])`。
- Store（写在 `RemoteMonitorStore.swift` 类内）：
  - 加 `private(set) var isLiveReconnecting = false` 与 `private var kimiLiveConnectedOnce = false`（在 `connect()` 开头与 `clearKimiState()` 里把两者重置为 false）。
  - `handle` 加 `case .kimiLiveReconnecting:`：`guard server.provider == .kimiCode else { return }`; `isLiveReconnecting = true`。
  - `.connected` 分支末尾加 `if server.provider == .kimiCode { let isRe = kimiLiveConnectedOnce; kimiLiveConnectedOnce = true; isLiveReconnecting = false; if isRe { Task { [weak self] in await self?.reconcileKimiAfterReconnect() } } }`。
  - `func reconcileKimiAfterReconnect() async`（internal）：
    1. `guard server.provider == .kimiCode, phase == .connected else { return }`。
    2. 捕获 `let selAtStart = selectedSessionID`；`guard let loaded = try? await api.sessions(server: server), phase == .connected else { return }`。
    3. 更新本地 `sessions` 对应项的服务端字段（`activity`、`pendingInteraction`、`lastTurnOutcome`、`lastPrompt`、`title`、`updatedAt`），新出现的 id 追加进 `sessions`（不动 `mergedSession` 函数本身），然后调用 `applyKimiSessionActivity(from: loaded)`；再手动对主会话 active 集合做精确校正：把 `activeSessionIDs` 中不属于子会话的项（`parentIDs[$0] == nil && $0` 不在已知子会话集合且 `KimiSubagentKey.parse($0) == nil`）移除后插入 `loaded.filter { $0.activity == "turn" }.map(\.id)`；`backgroundSessionIDs = Set(loaded.filter { $0.activity == "background" }.map(\.id))`。
    4. 若 `let sel = selAtStart, selectedSessionID == sel`：拉取 `try? await api.messagesPage(server: server, sessionID: sel, cursor: nil)` 后再次检查 `selectedSessionID == sel` 才 `mergeDetail(page.messages)` 并 `adoptCursorFromLatestPage(page.nextCursor)`、`cache.saveMessages`；之后调用 `await refreshInbox(sel, generation: generation)` 与 `await refreshPending(generation: generation)`（这 3 个私有方法都在类内直接可用，签名与现有 `refreshInbox(_:generation:)` / `refreshPending(generation:)` 完全一致）。
  - `startRemainingSessionPages` 的 `Task` 闭包内开头（在 `guard let self` 之后或改为捕获 `[weak self]` 并 guard 的现有结构内）加 `defer { self.sessionPagesTask = nil }` 并删除末尾单独的 `sessionPagesTask = nil` —— 注意 `defer` 捕获 weak/self 写法按闭包内现有引用方式确保引用的是 store 实例属性。
- 视图：`RemoteSessionListView` 顶部 `RemoteConnectionBanner` 附近加私有子 View 或内联 `LiveReconnectBannerContent`，`@State private var showHint = false`，`.task(id: store.isLiveReconnecting)`（false 立即 `showHint = false`，true 时 `try? await Task.sleep(for: .seconds(3))` 后若未取消 `showHint = true`），显示条件 `store.isLiveReconnecting && showHint` 时渲染 `Label("实时连接重连中，状态稍后自动同步", systemImage: "arrow.triangle.2.circlepath")`。不改 `phase` 或 `presentedBannerPhase`。

- [ ] **Step 4: 运行测试确认通过（GREEN）并回归**
Run: `-only-testing:FeralTests/KimiReconnectReconcileTests` 以及现有 `KimiLiveTests`、grep 到的 store Kimi 测试 Suite（如 `RemoteMonitorStoreKimiK9Tests` 文件里的 struct 名）。
Expected: 退出码 0。

- [ ] **Step 5: Commit**
```bash
git add Feral/Core/Remote/Kimi/KimiBridgeLive.swift Feral/Core/Remote/RemoteEvent.swift Feral/Core/Remote/RemoteMonitorStore.swift Feral/Features/Remote/RemoteSessionListView.swift FeralTests/KimiReconnectReconcileTests.swift
git commit -m "fix(remote): reconcile Kimi session states after WS reconnect"
```

---

### Task 6: Kimi 上下文透视分页与详情内容修复（B7 第 2 项）

**Files:**
- Modify: `Feral/Core/Remote/KimiFeatureAPI.swift`（`RemoteContextItemsResult`、新 `contextItemsPageResult` requirement + 默认 extension）
- Modify: `Feral/Core/Remote/Kimi/KimiBridgeClient+Features.swift:462-491`（`contextItemsPage`、`contextItemsPageResult`、`contextItemDetailText`）
- Modify: `Feral/Features/Remote/RemoteKimiContextSheet.swift:225-365`
- Test: `FeralTests/KimiContextReliabilityTests.swift`（新建）

**Interfaces:**
- Consumes: `rest.contextItems`、`rest.contextItemDetail`（KimiKit 已封装）。
- Produces:
  - `struct RemoteContextItemsResult: Equatable, Sendable { var items: [KimiContextItemSummary]; var tools: [KimiContextItemSummary] = []; var total: Int = 0; var hasMore: Bool = false }`（`items` 在前，其余带默认值）。
  - `KimiFeatureAPI.contextItemsPageResult(server:sessionID:agentID:roles:offset:limit:) async throws -> RemoteContextItemsResult`（默认 extension 转发旧 `contextItemsPage` 并填 `tools: []`）。

- [ ] **Step 1: 写失败测试**

新建 `FeralTests/KimiContextReliabilityTests.swift`：

```swift
import Foundation
import Testing
@testable import Feral

@Suite("Kimi 上下文透视契约", .serialized)
struct KimiContextReliabilityTests {
    @Test("分页 items 与 tools 分离，total/hasMore 对应非工具集合")
    func contextItemsSeparatesTools() async throws {
        MockRemoteServer.reset()
        kRelRespond(extra: { req in
            if req.url?.path.hasSuffix("/context/items") == true {
                return kRelOK(#"{"summary":null,"tools":[{"id":"tool-0","role":"tool","segment":"definition","name":"bash","preview":"tool def","tokens":100}],"items":[{"id":"i0","role":"user","preview":"msg0","tokens":10},{"id":"i1","role":"assistant","preview":"msg1","tokens":20}],"total":55,"has_more":true}"#)
            }
            return nil
        })
        let bridge = kRelMakeClient()
        let page = try await bridge.contextItemsPageResult(
            server: testKimiServer(), sessionID: "s1", agentID: nil, roles: nil, offset: 0, limit: 50
        )
        #expect(page.items.map(\.id) == ["i0", "i1"])
        #expect(page.tools.map(\.id) == ["tool-0"])
        #expect(page.total == 55)
        #expect(page.hasMore == true)
    }

    @Test("definition/function 详情用 part.data 渲染 JSON，name 为 nil 也非空（Review Focus #5）")
    func contextDetailDataWithoutName() async throws {
        MockRemoteServer.reset()
        kRelRespond(extra: { req in
            if req.url?.path.contains("/context/items/tool-0") == true {
                return kRelOK(#"{"id":"tool-0","role":"tool","parts":[{"kind":"definition","data":{"description":"runs shell","parameters":{"type":"object"}}}]}"#)
            }
            return nil
        })
        let text = try await kRelMakeClient().contextItemDetailText(
            server: testKimiServer(), sessionID: "s1", itemID: "tool-0", agentID: nil
        )
        #expect(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(text.contains("runs shell") && text.contains("parameters"))
    }

    @Test("空 parts 详情兜底 raw JSON 或占位文案，绝不返回空串")
    func contextDetailEmptyFallback() async throws {
        MockRemoteServer.reset()
        kRelRespond(extra: { req in
            if req.url?.path.contains("/context/items/raw-1") == true {
                return kRelOK(#"{"parts":[],"raw":{"key":"val-123"}}"#)
            }
            return nil
        })
        let text = try await kRelMakeClient().contextItemDetailText(
            server: testKimiServer(), sessionID: "s1", itemID: "raw-1", agentID: nil
        )
        #expect(text.contains("val-123"))
    }
}
```
- [ ] **Step 2: 运行测试确认失败（RED）**
Run: `make generate` 后跑 `-only-testing:FeralTests/KimiContextReliabilityTests`。
Expected: 编译失败或断言失败（`contextItemsPageResult` 不存在、详情为空字符串）。

- [ ] **Step 3: 最小实现**
- `KimiFeatureAPI` 添加 `RemoteContextItemsResult` 与 `contextItemsPageResult` requirement + 默认 extension（`let r = try await contextItemsPage(...); return RemoteContextItemsResult(items: r.items, tools: [], total: r.total, hasMore: r.hasMore)`）。
- Bridge `contextItemsPage` 改为返回 `(page.items, page.hasMore, page.total)`（不用 `page.dedupedItems`）；实现 `contextItemsPageResult` 返回 `RemoteContextItemsResult(items: page.items, tools: page.tools, total: page.total, hasMore: page.hasMore)`。
- Bridge `contextItemDetailText`：遍历 `detail.parts`，`text`/`think` 取 `part.text`（非空时）；`definition`/`function` 把 `part.name`（非空时单独一行）与 `part.data` 经 `JSONEncoder`（`.prettyPrinted`, `.sortedKeys`）编码后的 UTF-8 字符串拼接；`media` 输出 `"[媒体块] \(part.name ?? "内容")"`；其余 kind 优先 `text` 其次 `data` JSON。非空段用 `\n\n` 连接；结果 trim 为空时尝试 `detail.raw` 的 JSON 编码字符串；仍为空返回 `"（无可展示文本内容）"`。
- `RemoteKimiContextSheet.swift`：
  - 增加状态：`@State private var tools: [KimiContextItemSummary] = []`、`@State private var hasMoreItems = false`、`@State private var rawOffset = 0`、`@State private var isLoadingMore = false`。
  - `load()` 改调 `contextItemsPageResult`，`rawOffset = page.items.count`、`hasMoreItems = page.hasMore`、`totalItems = page.total`、`tools = page.tools`、`items = RemoteContextFormatting.dedupeItems(page.items)`。
  - 主列表底部加 `if hasMoreItems { Button("加载更多") { Task { await loadMore() } }.disabled(isLoadingMore) }`；`loadMore()` 拉 `offset: rawOffset, limit: 50`，`rawOffset += page.items.count`（**用原始返回数累加 offset**），`items = RemoteContextFormatting.dedupeItems(items + page.items)`、`hasMoreItems = page.hasMore`，`isLoadingMore` 正确复位。
  - 加 `DisclosureGroup("工具定义（\(tools.count)）")`（非空时显示），`ForEach(tools)` 每行用 `Button` 展示 `tool.name ?? tool.id`（附 `preview` 摘要一行）并触发与列表 item 相同的详情 sheet 打开方式（读 `RemoteKimiContextSheet` 顶部 `selectedItem` / `.sheet` 写法，复用同一状态变量赋值为 `tool`）。

- [ ] **Step 4: 运行测试确认通过（GREEN）并构建**
Run: `-only-testing:FeralTests/KimiContextReliabilityTests` + `make build SIM_NAME="iPhone 17"`。
Expected: 退出码 0。

- [ ] **Step 5: Commit**
```bash
git add Feral/Core/Remote/KimiFeatureAPI.swift Feral/Core/Remote/Kimi/KimiBridgeClient+Features.swift Feral/Features/Remote/RemoteKimiContextSheet.swift FeralTests/KimiContextReliabilityTests.swift
git commit -m "fix(remote): render Kimi context tool data and paginate context items"
```

---

### Task 7: Kimi `:continue` 历史播种（CAS）、未读水位与子目录 `workspace_id` 归属（B7 第 3–5 项）

**Files:**
- Modify: `Feral/Core/Remote/KimiFeatureAPI.swift`（`lastTurnOutcomeSnapshot` requirement + 默认 extension）
- Modify: `Feral/Core/Remote/Kimi/KimiBridgeClient+Features.swift`（`lastTurnOutcomeSnapshot` 实现、`createSessionInWorkspace` 子目录自组 body）
- Modify: `Feral/Core/Remote/Kimi/KimiBridgeClient.swift:849-852`（`markViewed` 纯服务端水位）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`（`refreshLastTurnOutcomeSeed`、`loadDetail` 触发、`.turnsRemoved` 清理）
- Test: `FeralTests/KimiOutcomeAndWorkspaceTests.swift`（新建）

**Interfaces:**
- Consumes: `rest.turns(sessionID:agentID:beforeOrdinal:pageSize:)`（KimiKit `KimiRESTClient+Sessions.swift:467`，返回 `(turns: [KimiTurn], hasMore: Bool)`，`turns` 已按 `ordinal` 升序）、`unreadStore`。
- Produces:
  - `KimiFeatureAPI.lastTurnOutcomeSnapshot(server: RemoteServer, sessionID: String) async throws -> KimiTurnOutcomeState?`（默认 extension 返回 `nil`）。
  - Store `func refreshLastTurnOutcomeSeed(for sessionID: String) async`（internal，定义在 `RemoteMonitorStore.swift` 类内）。

- [ ] **Step 1: 写失败测试**

新建 `FeralTests/KimiOutcomeAndWorkspaceTests.swift`：

```swift
import Foundation
import Testing
import KimiKit
@testable import Feral

@Suite("Kimi 继续/未读/子目录契约", .serialized)
@MainActor
struct KimiOutcomeAndWorkspaceTests {
    @Test("lastTurnOutcomeSnapshot：blocked 不可继续；turns 拉不到不合成无 endReason 的 failed")
    func lastTurnSnapshotRules() async throws {
        MockRemoteServer.reset()
        kRelRespond(
            turnsJSON: #"{"turns":[{"turn_id":"t9","ordinal":9,"kind":"agent","status":"ended","outcome":"failed","end_reason":"blocked","error":{"message":"policy"}}],"has_more":false}"#
        )
        let s1 = try await kRelMakeClient().lastTurnOutcomeSnapshot(server: testKimiServer(), sessionID: "s1")
        #expect(s1 != nil)
        #expect(s1?.endReason == "blocked")
        #expect(s1?.isContinuable == false)

        MockRemoteServer.reset()
        kRelRespond(
            turnsJSON: #"{"turns":[{"turn_id":"t8","ordinal":8,"kind":"agent","status":"ended","outcome":"failed","end_reason":"error","error":{"message":"boom"}}],"has_more":false}"#,
            extra: { req in
                if req.url?.path.hasSuffix("/turns") == true {
                    return (500, Data(#"{"code":50000,"msg":"down"}"#))
                }
                return nil
            }
        )
        let s2 = try await kRelMakeClient().lastTurnOutcomeSnapshot(server: testKimiServer(), sessionID: "s1")
        #expect(s2 == nil)

        // outcome failed 但 end_reason 缺失（旧数据）：返回 nil 不冒险判可继续
        MockRemoteServer.reset()
        kRelRespond(turnsJSON: #"{"turns":[{"turn_id":"t7","ordinal":7,"kind":"agent","status":"ended","outcome":"failed"}],"has_more":false}"#)
        let s3 = try await kRelMakeClient().lastTurnOutcomeSnapshot(server: testKimiServer(), sessionID: "s1")
        #expect(s3 == nil)
    }

    @Test("store 用 CAS 播种：期间本地收到新 turnOutcome 不被旧 REST 覆盖；正常能播种历史失败")
    func storeSeedCASAndLoad() async throws {
        MockRemoteServer.reset()
        let enteredSem = DispatchSemaphore(value: 0)
        let releaseSem = DispatchSemaphore(value: 0)
        let holdNext = KRelBox(true)
        let turnPayload = #"{"turns":[{"turn_id":"t20","ordinal":20,"kind":"agent","status":"ended","outcome":"interrupted","end_reason":"user_cancelled","continuation":"none"}],"has_more":false}"#
        kRelRespond(
            metaVersion: "2.11.1",
            sessionsJSON: "{\"items\":[\(kRelSessionJSON("s1", activity: "idle", lastOutcome: "interrupted"))],\"has_more\":false}",
            extra: { req in
                let path = req.url?.path ?? ""
                if path.contains("/sessions/s1/") && path.hasSuffix("/turns") {
                    if holdNext.with({ val -> Bool in if val { val = false; return true } else { return false } }) {
                        enteredSem.signal()
                        _ = releaseSem.wait(timeout: .now() + 2)
                    }
                    return kRelOK(turnPayload)
                }
                return nil
            }
        )
        let (store, client) = try await kRelReady()
        await store.select("s1")
        // 关掉选中会话时的 active 状态干扰：s1 当前不在 activeSessionIDs 中
        #expect(!store.activeSessionIDs.contains("s1"))

        // CAS 场景：起一个 refreshLastTurnOutcomeSeed，它将在 turns 请求里挂起
        holdNext.set(true)
        let seedTask = Task { await store.refreshLastTurnOutcomeSeed(for: "s1") }
        #expect(enteredSem.wait(timeout: .now() + 2) == .success)
        // 挂起期间本地收到更新的实时 WS outcome（turnID t99）
        store.handle(.turnOutcome(
            sessionID: "s1", turnID: "t99", outcome: "failed", endReason: "error",
            errorMessage: "新实时错误", continuation: nil, kind: "agent"
        ))
        releaseSem.signal()
        await seedTask.value
        #expect(store.lastTurnOutcomeBySession["s1"]?.turnID == "t99")

        // 无并发干扰时能正常播种新快照（覆盖旧 turnID）：先确认当前非 active
        await store.refreshLastTurnOutcomeSeed(for: "s1")
        #expect(store.lastTurnOutcomeBySession["s1"]?.turnID == "t20")
        store.disconnect()
        await client.stopLive()
    }

    @Test("loadDetail 自动播种历史失败 turn 的 Continue 状态")
    func loadDetailSeedsContinue() async throws {
        MockRemoteServer.reset()
        kRelRespond(
            metaVersion: "2.11.1",
            sessionsJSON: "{\"items\":[\(kRelSessionJSON("s1", activity: "idle", lastOutcome: "failed"))],\"has_more\":false}",
            turnsJSON: #"{"turns":[{"turn_id":"t3","ordinal":3,"kind":"agent","status":"ended","outcome":"failed","end_reason":"max_steps","continuation":"turn"}],"has_more":false}"#
        )
        let (store, client) = try await kRelReady()
        // loadDetail 末尾异步发起播种 Task，轮询等待最多 1s
        for _ in 0..<50 where store.lastTurnOutcomeBySession["s1"]?.turnID != "t3" {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(store.lastTurnOutcomeBySession["s1"]?.isContinuable == true)
        store.disconnect()
        await client.stopLive()
    }

    @Test("markViewed 只写服务端 idle 水位不混手机时钟")
    func markViewedServerWatermark() async throws {
        MockRemoteServer.reset()
        kRelRespond()
        let bridge = kRelMakeClient()
        try await bridge.markViewed(server: testKimiServer(), sessionID: "s-unread", idle: 1_000_000)
        #expect(bridge.unreadStore.viewedMilliseconds(for: "s-unread") == 1_000_000)
        // 更小的旧 idle 不会把水位往回调
        try await bridge.markViewed(server: testKimiServer(), sessionID: "s-unread", idle: 500_000)
        #expect(bridge.unreadStore.viewedMilliseconds(for: "s-unread") == 1_000_000)
        try await bridge.markViewed(server: testKimiServer(), sessionID: "s-unread", idle: 1_000_500)
        #expect(bridge.unreadStore.viewedMilliseconds(for: "s-unread") == 1_000_500)
    }

    @Test("子目录建会话同时带 workspace_id 与 workspace_root；40001 时去掉 workspace_id 重试一次")
    func subdirCreateSendsBothWorkspaceFields() async throws {
        MockRemoteServer.reset()
        let bodies = KRelBox<[[String: Any]]>([])
        kRelRespond(metaVersion: "2.11.1", extra: { req in
            if req.url?.path.hasSuffix("/api/v1/sessions") == true && req.httpMethod == "POST" {
                let body = kRelBody(req) ?? [:]
                let count = bodies.with { arr -> Int in
                    arr.append(body)
                    return arr.count
                }
                if count == 1 {
                    // 服务端模拟子目录/仓库外目录不被 acceptsWorkDir 接受：code 40001 且尚未建会话
                    return kRelEnvelope(code: 40001, message: "workspace_root must equal workspace root")
                }
                return kRelOK(#"{"id":"sess-child","workspace_id":null,"cwd":"/repo/sub","title":"子目录会话","activity":"idle"}"#)
            }
            return nil
        })
        let bridge = kRelMakeClient()
        let created = try await bridge.createSessionInWorkspace(
            server: testKimiServer(), workspaceID: "ws-1", directory: "/repo/sub",
            title: "子目录会话", model: "kimi-k2", thinking: "high", planMode: true, swarmMode: nil, worktree: nil
        )
        #expect(created.id == "sess-child")
        #expect(created.directory == "/repo/sub")
        let allBodies = bodies.value
        #expect(allBodies.count == 2)
        #expect(allBodies[0]["workspace_id"] as? String == "ws-1")
        #expect(allBodies[0]["workspace_root"] as? String == "/repo/sub")
        let cfg = allBodies[0]["agent_config"] as? [String: Any]
        #expect(cfg?["plan_mode"] as? Bool == true)
        #expect(cfg?["tower_mode"] == nil)
        #expect(allBodies[1]["workspace_id"] == nil)
        #expect(allBodies[1]["workspace_root"] as? String == "/repo/sub")
    }

    @Test("子目录首次即成功时直接带齐两个字段只发一次 POST")
    func subdirCreateFirstTrySuccess() async throws {
        MockRemoteServer.reset()
        let bodies = KRelBox<[[String: Any]]>([])
        kRelRespond(metaVersion: "2.11.1", extra: { req in
            if req.url?.path.hasSuffix("/api/v1/sessions") == true && req.httpMethod == "POST" {
                let body = kRelBody(req) ?? [:]
                bodies.with { $0.append(body) }
                return kRelOK(#"{"id":"sess-ok","cwd":"/repo/sub","title":"t","activity":"idle"}"#)
            }
            return nil
        })
        let created = try await kRelMakeClient().createSessionInWorkspace(
            server: testKimiServer(), workspaceID: "ws-1", directory: "/repo/sub",
            title: nil, model: nil, thinking: nil, planMode: nil, swarmMode: nil, worktree: nil
        )
        #expect(created.id == "sess-ok")
        #expect(bodies.value.count == 1)
        #expect(bodies.value[0]["workspace_id"] as? String == "ws-1")
        #expect(bodies.value[0]["workspace_root"] as? String == "/repo/sub")
    }
}
```

- [ ] **Step 2: 运行测试确认失败（RED）**
Run: `make generate` 后跑 `-only-testing:FeralTests/KimiOutcomeAndWorkspaceTests`。
Expected: 编译失败（`lastTurnOutcomeSnapshot` / `refreshLastTurnOutcomeSeed` 不存在）或子目录/未读行为断言失败。

- [ ] **Step 3: 最小实现**
1. **`:continue` 播种**：
   - `KimiFeatureAPI` 加 `lastTurnOutcomeSnapshot` requirement（返回 `KimiTurnOutcomeState?`）与默认 extension（返回 `nil`）。
   - Bridge 实现：
     - `let rootID = KimiScope.root(sessionID)`；`guard let page = try? await rest.turns(sessionID: rootID, agentID: "main", beforeOrdinal: nil, pageSize: 10)` else { return nil }（拉不到 turns 返回 nil，不合成）。
     - 从 `page.turns`（已升序）找最后一个 `t.kind == "agent" && t.status == "ended" && !(t.outcome ?? "").isEmpty` 的 `t`：若 `t.outcome == "failed" && t.endReason == nil` 返回 `nil`；否则返回 `KimiTurnOutcomeState(turnID: t.turnId.isEmpty ? nil : t.turnId, outcome: t.outcome ?? "", endReason: t.endReason, errorMessage: t.error?.message, continuation: t.continuation, kind: t.kind)`。找不到返回 `nil`。
   - Store `func refreshLastTurnOutcomeSeed(for sessionID: String) async`（写在 `RemoteMonitorStore.swift` 类内，internal）：
     - guard `server.provider == .kimiCode, selectedSessionID == sessionID, !activeSessionIDs.contains(sessionID), let kimi = api.kimiFeature`。
     - `let before = lastTurnOutcomeBySession[sessionID]`；`let gen = generation`。
     - `guard let snapshot = try? await kimi.lastTurnOutcomeSnapshot(server: server, sessionID: sessionID)` else { return }。
     - `await` 后 guard `generation == gen, selectedSessionID == sessionID, !activeSessionIDs.contains(sessionID), lastTurnOutcomeBySession[sessionID] == before` 才写入 `lastTurnOutcomeBySession[sessionID] = snapshot` 并更新 `sessions[index].lastTurnOutcome = snapshot.outcome`（index 找到时）。
     - `loadDetail` 成功末尾的 `if server.provider == .kimiCode` 块里加 `Task { [weak self] in await self?.refreshLastTurnOutcomeSeed(for: sessionID) }`。
     - `.turnsRemoved` 分支：若 `turnID` 非 nil 且包含在 `turnIDs` 中则 `lastTurnOutcomeBySession.removeValue(forKey: sessionID)`，且 `sessionID == selectedSessionID` 时 `Task { await self?.refreshLastTurnOutcomeSeed(for: sessionID) }`。
2. **未读纯服务端水位**：`KimiBridgeClient.markViewed` 改为 `let rootID = KimiScope.root(sessionID); let current = unreadStore.viewedMilliseconds(for: rootID) ?? 0; unreadStore.markViewed(sessionID: rootID, atMillis: max(current, max(idle, 0)))`（若 `KimiLocalUnreadStore.viewedMilliseconds(for:)` 方法名有细微差别按 `RemoteKimiK15Support.swift:131` 实际方法签名调用）。
3. **子目录 `createSessionInWorkspace` 自组 body**：
   - 仅对 `worktree == nil` 且 `workspaceID` trim 后非空白 `cleanWS` 的分支走新自组逻辑；其它分支（`worktree != nil` 或 `workspaceID` 为空）保持原 `rest.createSession` 调用完全不动。
   - 新分支先 `let gates = await rest.gates`，`let canRoot = gates.canUseWorkspaceRoot`（≥2.8）；构造 `[String: Any]` body：
     - `body["workspace_id"] = cleanWS`；`if canRoot { body["workspace_root"] = directory } else { body["cwd"] = directory }`。
     - `title` trim 非空写 `body["title"]`。
     - `agent_config`：复用方法前面已组装的 `agentConfig: [String: String]`，转成 `body["agent_config"] = [String: Any]`：跳过 `"tower_mode"`；`"plan_mode"`/`"swarm_mode"` 把字符串转 Bool（`$0 == "true"`）；其余原样字符串。
   - 发请求封装为私有 `sendCreate(bodyDict) async throws -> KimiSession`：`try await rest.httpClient.envelope(KimiSession.self, "/api/v1/sessions", method: "POST", body: try JSONSerialization.data(withJSONObject: bodyDict), timeout: 25)`。
   - 调用与 40001 降级：
     - `do { created = try await sendCreate(body) } catch { if (提取业务 code == 40001), body["workspace_id"] != nil { var b2 = body; b2.removeValue(forKey: "workspace_id"); created = try await sendCreate(b2) } else { throw error } }`（用 `do/catch` 写干净避免变量未初始化错误）。
   - 返回：沿用原方法末尾的 `mapSession(created)` 和任何缓存/刷新后处理代码（先读原方法 `try await rest.createSession(...)` 之后到函数结束的代码，把那部分保持原样接在 `created` 之后）。

- [ ] **Step 4: 运行测试确认通过（GREEN）并执行全计划全量回归**
先跑本任务测试与 Kimi 既有相关套件（`-only-testing:FeralTests/KimiOutcomeAndWorkspaceTests` 加现有 session/prompt 测试 Suite），然后跑**无 `-only-testing` 过滤的全量 `FeralTests` 回归**：
```bash
bash -c 'xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug -destination "platform=iOS Simulator,name=iPhone 17" -derivedDataPath .build/DerivedData > .build/full-regression-kimi.log 2>&1; s=$?; tail -n 60 .build/full-regression-kimi.log; exit $s'
```
Expected: 退出码 0（仅允许动手前基线已记录且数量未增加的既有失败，新增失败必须为 0），`make build SIM_NAME="iPhone 17"` 通过。

- [ ] **Step 5: Commit**
```bash
git add Feral/Core/Remote/KimiFeatureAPI.swift Feral/Core/Remote/Kimi/KimiBridgeClient+Features.swift Feral/Core/Remote/Kimi/KimiBridgeClient.swift Feral/Core/Remote/RemoteMonitorStore.swift FeralTests/KimiOutcomeAndWorkspaceTests.swift
git commit -m "fix(remote): seed Kimi continue state, fix unread watermark and workspace cwd"
```
