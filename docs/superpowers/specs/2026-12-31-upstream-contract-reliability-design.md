# 方案 A 第一批：上游契约与状态一致性「修错止损包」设计

- 日期：2026-12-31
- 状态：**已批准**（2026-12-31 用户批准，已据此编写实施计划）
- 背景调研：`docs/upstream-source-mining-2026-12-31.md`
- 已包含独立 builder-check reviewer 的审查：提出的 **10 个代码级问题均已核实源码并裁决写进本文**（裁决汇总见附录 A）。没有需要用户额外拍板的开放问题。
- 上游核实基线：
  - OpenCode：用户本机 `v2.6.7`（commit `6ad66a71a`），最新 release `v2.7.0`（commit `12b55fa5d`），源码 HEAD `2b34d467`（2026-12-30）。本批所有 OC 修复接口与事件契约在 **`v2.6.7` 已全部具备**（其中 `full_codemode` 默认开是 HEAD 未发布行为，本批提前做自适应渲染预防）。
  - Kimi Code：用户本机 `2.11.1`（commit `bb7aaadb`），最新 tag `2.12.0`（commit `e5169a94`），源码 HEAD `82bb2eab`。注意 **2.11.1 的 KAP Zod schema 在 `packages/kap-server/src/protocol/`**，2.12.0 迁到 `packages/agent-core-v2/src/kap/protocol/`。
- Feral 基线：`master` `31e1a00`（Computer-only），KimiKit 外部 SPM 固定 `exactVersion: "0.1.0"`（commit `36c247f`）。Feral `KimiBridgeClient.rest` 是 `let rest: KimiRESTClient`（`KimiBridgeClient.swift:92`），`rest.httpClient` 为 `public nonisolated let`（KimiKit `KimiRESTClient.swift:5`）。

---

## 1. 意图与为什么

Feral 连接 OpenCode 和 Kimi Code 时，有一批高频痛点并非上游不支持，而是 **Feral 把已返回的数据解错/丢掉、把请求发到错误通道、把字段名传错、被旧版本门控锁死，或底层桥接已写好但状态机断链**：

- OpenCode 上 `/command`、`/agent`、MCP 三个目录因 `MCPPayload.status` 类型错配 + `try await` 元组级联而**全部恒为空**且静默失败；即使修了解码，切 Agent 传显示名 `"Build"` 会让下一轮直接 `AgentNotFoundError`，切模型传 `modelID` 会在目录键与 API 覆盖名不同时失败（且字符串格式与 `matches` 不一致会导致模型按钮/思考档失效）。
- OC 的非图片服务器文件附件没写进结构化 `files`、只拼文本并塞进模型看不到的 `metadata`；`interrupt` 硬编码 `resume=true`（有待处理 steer/压缩时点停止反而立刻恢复执行）；SSE 两个字段名读错；表单（尤其 MCP elicitation 的 global location、`external` URL 授权、`when` 条件字段级联、多选自定义文本）必卡死或 400；`revert.committed` 删除的行因 `preserveTrailing: true` 在手机端永远残留。
- Kimi 上 `:takeover` 在即将到来的 2.12.0 从「强制锁接管」变为「协商式接管」，会返回 `code:0` 但 `status: declined/timeout, taken_over:false`，而 KimiKit 用空响应类型吞掉它导致 Feral 被拒后盲重发；WS 无重放而重连不做可靠 REST 对账导致「运行中」假死；带参 Skill 激活参数送两遍且不插话；批量插话把「整批失败」的 `40402` 当成功吞掉；上下文详情工具块全空白；`:continue` 条只在实时收到 WS 事件时出现，稍后打开失败会话看不到；未读混比手机与电脑时钟导致角标失灵。

修掉这些之后，用户现有的「审批、提问、停止、队列、技能、上下文查看、弱网追会话」才具备可信地基；方案 A 的第二批「监督四件套」也直接依赖本批修好的目录、`location`、Inbox 与 `RemoteClient` 模型层。

## 2. 目标、非目标与反目标

### 2.1 目标（Goals）

在**不要求用户升级电脑端 OpenCode（v2.6.7）和 Kimi Code（2.11.1）**的前提下，修复本文件列出的 OC 与 Kimi 现存契约 bug、状态机断链和已确认的版本演进地雷（OC HEAD `full_codemode`、Kimi `2.12.0` takeover 协商语义）。所有逻辑修复必须有可确定性复现的单元测试（先 RED 后 GREEN）。

### 2.2 非目标（Non-goals）

本批**不做**第二批/第三批新功能大项（明确推迟，避免范围蔓延）：

- OC 变更审查面板（`patch` 全量汇总、`vcs/*` 面板）、OC Revert/Redo 三件套操作按钮与 `/compact` 按钮、OC `PATCH /inbox` steer↔queue UI（本批只修 inbox 显示与事件同步 bug，以及 revert.committed 后的消息对齐）。**本批也不做「折叠压缩前历史」的客户端截断**（手机与 `GET /message` 保持一致展示完整历史 + 压缩卡，符合「电脑是真相源」原则）。
- OC `/command` 真命令发送通道与内联 `@`/`/` 补全浮层、OC Skills 列表/激活（本批只修好 `store.commands`/`store.agents` 目录加载，让目录数据真正非空；Agent 切换补最小可用入口）。
- 后台 Shell 实时流中心与「转后台」（`POST /background` / `task.background`）、`include_background` 停止选项、Kimi `.tasks` 结束任务保留、注意力分级会话列表改版与 Catch Up 开关外置。
- Kimi `session_access` 只读横幅与 `event.session.access_changed` 订阅（属 2.12.0+ 新 UI；本批只保证 `:takeover` 响应结果被正确处理）。
- Kimi Prompt Prediction 建议胶囊 UI、MCP 管理面板 UI、Skills 全量启停 UI、`queue.inputs[].steer` hook 角标、diff 行评论/引用卡、`/config` warnings 告警横幅。
- OC 会话权限 Saved Rules 管理、OC `/btw` side threads、`/goal`、`!` shell、OC Worktree 管理面板。

### 2.3 反目标（Anti-goals，写代码与 review 时逐条对照）

1. **绝不改外部 `KimiKit` 仓库或升级 SPM 版本**（本批所有 Kimi 侧改动都在 Feral 仓库内完成：桥接层用 `rest.httpClient` 自调接口，或在 Feral 自有 `RemoteMonitorStore` / `KimiCommandRouter` / `KimiBridgeLive` / `RemoteKimiK15Support` 实现）。
2. **绝不破坏 Kimi 已正确工作的表单/审批链路**：不改共享 `RemoteFormValue.encode(to:)` 的编码分支行为；不改 `formSubmissionAnswers` 输出的 `.selection` case 形态喂给 Kimi `KimiAnswers`（Kimi 靠 `.selection` 区分 `multi_with_other` 等 kind）。OC 特有的 wire 编码与 location query 放在 `RemoteClient` 内部做。
3. **协议（`RemoteAPI` / `KimiFeatureAPI`）新增或改签名不得让现有 `FakeRemoteAPI` / 测试替身失去 witness**：一律用「新增带完整参数的 requirement + 在 protocol extension 提供默认实现转发旧方法」模式，旧 requirement 保留。禁止直接改旧 requirement 签名参数个数导致 Fake 编译失败。
4. **URL 不做双重百分号编码**：`makeRequest` 继续用 `components.path = ...` 让 `URLComponents` 编码一次非 ASCII/空格；禁止手动 `addingPercentEncoding` 后又赋给 `components.path`（会把 `%` 编成 `%25`）。服务端目录文件路径如 `fs.read/\(path)` 保持现有约定（中文/空格正常，`/` 作为层级保留）。
5. **不动业务 `phase` 语义做重连提示**：Kimi WS 内部重连时 `KimiLiveClient` 自己恢复订阅，不能把 store `phase` 打成 `.disconnected` 触发断线重连风暴或打断 Outbox 调度；重连提示用独立的轻量 UI 状态（`isLiveReconnecting`）。
6. **404 判「已在别处处理」只允许出现在权限/表单回复与取消路径**：不得把共享 `expiredInteraction` 或全局 `RemoteError.isInteractionGone` 改成「任何 404 都算交互过期」。只在这三个方法的 catch 条件里局部增加 `server.provider == .opencode && error.statusCode == 404`。Kimi 原有业务 `code`（`40902/40404/41001/41002`）和 409/410 判定行为保持不变。
7. **绝不响应 OC `tui.*` SSE 事件**；**绝不给 `/api/event` 加 `X-OpenCode-Capabilities: experimental-media-uri`**。
8. **遵守产品边界**：不引入 APNs、Share Extension、Live Activity、全双工语音、外接键盘快捷键、跨电脑同时连接；不改 12-27 已删掉的 Kimi 多选/隐藏会话导入；不改 12-26 一次只连一台电脑的策略。
9. 文件规模与职责：新纯逻辑（表单 active 投影、OC 表单 answer 编码、OC 专用 merge 函数、Code Mode `toolCalls` 模型与解析）放在独立小文件或现有 presentation/logic 文件中，延续项目现有命名与注释风格。

## 3. 约束与环境事实（设计已内建这些已核实的契约细节）

### 3.1 Kimi KAP / WS / HTTP 客户端（`KimiKit` 0.1.0 公开签名均已核对）

- **版本比较公开 API**：`await ensureMetaLoaded()` 后，`let gates = await rest.gates`（`KimiRESTClient.gates` 为 public 异步属性，`KimiRESTClient.swift:46`），`gates.serverVersion` 类型为 `KimiVersion?`（`Comparable`，`public init(major: Int, minor: Int, patch: Int = 0)`）。统一版本判断写法：
  `(gates.serverVersion ?? KimiVersion(major: 0, minor: 0)) >= KimiVersion(major: 2, minor: 12)`（其余版本同理）。
- **`rest.httpClient` 公开方法签名**：
  - `envelope<T: Decodable>(_ type: T.Type = T.self, _ path: String, method: String = "GET", query: [URLQueryItem] = [], body: Data? = nil, timeout: TimeInterval? = nil, headers: [String: String] = [:]) async throws -> T`
  - `send(_ path: String, method: String = "GET", query: [URLQueryItem] = [], headers: [String: String] = [:], body: Data? = nil, timeout: TimeInterval? = nil) async throws`（非 2xx 或业务信封错误抛 `KimiError`）
  - 构造 body `Data` 用 `try JSONSerialization.data(withJSONObject: dict, options: [])`（Feral 侧不引用 KimiKit 内部私有 `Self.jsonData`）。
- **`KimiError` 公开字段**（`KimiKit/Core/KimiError.swift:34-42`）：`code: Int?`、`message: String`、`httpStatus: Int`、`detailsJSON: String?`、`dataJSON: String?`、`kind: Kind`。`bridgeCall` 抛出的 `RemoteError` 同样带 `code` 与 `detailsJSON`/`errorDataJSON`。
- **`KimiWorktreeRequest.bodyObject` 是 `public var bodyObject: [String: Any]`**（`KimiRESTSessionModels.swift:58`）。

#### K-M1：`:takeover` 双版本精确契约与 2.11.1 锁机制（重点修正）

- **2.11.1（`bb7aaadb`）确实存在 `:takeover`**：`packages/kap-server/src/routes/sessions.ts:673` 注册，`:1181-1191` 实现为同步调用 `ISessionLockService.takeover(id)`。
  - **2.11.1 锁内部机制（builder-check 核实 `sessionLock.ts:111-114` 与 `sessionLockService.ts:100-109`）**：`takeover(id)` 只调 `evict`（本进程已持锁则 no-op，否则仅 `fs.unlinkSync(lockPath)` 删锁文件），**并不在本地 acquire 锁**；真正的锁 lease 获取发生在紧接着的 `POST /prompts/{prompt_id}` 请求时！
  - 因此 2.11.1 下接管后**绝不能先 `reloadSession`**：`reloadSession`（`sessions.ts:1224-1238`）在 running/queue 非空/有 pending 时直接 `40901`（被 `try?` 吞掉等于没执行）；能执行时会 `closeSessionById` + `resumeSessionById`，锁 lease 释放可能 unpublish 锁，拉长空窗让原占用方或其它客户端把锁抢回去。正确做法是**接管成功后立即 `retryOutbox`（内部原 `prompt_id` + 原 `contentData` 幂等 PUT 重发即抢锁），重发完成后再后台刷新会话状态**。
  - 2.11.1 成功响应 `data = {"taken_over": true}`（`z.literal(true)`）。
- **2.12.0（`e5169a94`）把同名路由升级为协作式协商接管**：body `{mode: "graceful"}`（`mode` 枚举 `graceful`/`kill_background`/`cancel`，默认 `graceful`），成功信封 `code == 0` 时 `data` 为：
  `{taken_over: Bool, status: "accepted"|"already_writable"|"declined"|"timeout"|"cancelled", reason?: "busy"|"background_tasks"|"compacting"|"awaiting_interaction"|"flush_failed"|"quiescence_timeout", background_tasks?: [{task_id, tool_name?, description?, started_at?}], holder?: {pid, hostname, client_identity, client_display_name?}}`。
  **`declined`/`timeout` 时 `taken_over == false` 且 `code == 0`。** 协商最坏超时约 15s（客户端 `timeout: 25` 秒足够，低于 relay 30s）。
- **2.12.0+ 新增只读状态**：session `session_access` 与 WS `event.session.access_changed`（2.11.1 全树 0 匹配）本批不做 UI 订阅。
- KimiKit `takeoverSession` 用 `KimiEmptyResponse`（`init(from:) throws {}` 永远成功并丢弃全部字段）丢响应；Feral `takeoverAndRetryOutbox` 无条件 `await retryOutbox(id)`，且 `retryOutbox` 里的 `attemptOutbox` 前置对账若 `.inconclusive` 会对 `.conflict` 项静默 `return nil`（见 B6 详细改法）。

#### 其他已核实的 Kimi 契约

- **KAP WS 无 replay/cursor**：`subscribe` 无 cursor；重连只补订阅 agent 快照/最近 10 turn/pending interaction/`task.list`，不补全局 `session` 列表帧与 `notice` 帧，且每次 `subscribe` 服务端重发所有 pending `interaction`。`KimiLiveClient` 首次和每次重连成功都 `emit(.connected)`（`KimiLiveClient.swift:415`），重连前 `emit(.disconnected)` / `emit(.reconnecting)`。
- **`KimiBridgeLive` 的 interaction 事件现状（已核实）**：
  - 同一 interaction 帧在 `KimiBridgeLive.swift:855-868` 的 `case let .interaction(interaction)` 中：若 `status == "ended"` 发 `.formReplied`/`.permissionReplied`，否则无条件 append `.formCreated`/`.permissionAsked`（store 收到后者直接 `markAttention`）。
  - 另有 reducer effect `case let .interactionsChanged(removedIDs, hasNewPending)` 在 `KimiBridgeLive.swift:706-708` 发 `.interactionsChanged`。
  - Store 的 `performRefreshPending` 末尾在选中会话还有 pending 卡时本来就 `attentionSessionIDs.insert(targetID)`（`:5438-5442`）。因此 `attentionSessionIDs` 的语义应是「**当前存在未处理审批/问题**」而不是「未读新提醒」；只要卡还在，亮 attention 就是正确行为。据此**放弃 bridge 端 `announcedPendingIDsByScope` 过滤方案**，采用统一的「快照派生为主 + 本地即时修正」规则（见 B3/B7）。
- **批量插话 `40402` 是整批原子失败**：`steerPending` 先校验（无运行中 turn、重复 ID、任一 ID 不在队列）再改状态，任一失败抛 `40402`，一条都没插话。`POST .../prompts:steer` 路由 2.7.0 起就有。
- **Skill 原生 `:activate`**：`rest.activateSkill(sessionID:name:path:args:promptID:attachments:)`（`KimiRESTClient+Skills.swift:36-71`）body 发 `args` 一次，服务端运行中直接 `sendNow`（steer），返回 `KimiSkillActivation`（含 `promptID`、`held`）。2.7.0 起可用。
- **`context/items` 与详情**：`page.items` 已按 `offset/limit` 分页，`page.total`/`page.has_more` 对应非工具定义项；`page.tools` 是不分页全量工具定义数组。详情 `detail.parts` 的 `KimiContextPart` 有 `kind`（`text`/`think`/`definition`/`function`/`media`）、`text`、`name`、`data: JSONValue?`（`KimiKit.JSONValue` 为原生 JSON 单值 `Codable`，`encode` 输出标准 JSON），`definition`/`function`/`media` 的数据在 `data` 不在 `text`。
- **未读本地存储**：`KimiLocalUnreadStore` 在 Feral 仓库 `RemoteKimiK15Support.swift:131`，有 `viewedMilliseconds(for:) -> Int64?` 与 `markViewed(sessionID:atMillis:)`。`markViewedIfNeeded` 传给 `api.markViewed` 的 `idle` 已是服务端 `updated_at` 毫秒。
- **子目录 `workspace_id` 校验（上游 2.11.1 `sessions.ts:228-268` 已核实）**：传 `workspace_id` + `workspace_root` 时，服务端调 `registry.acceptsWorkDir(workspace, requestedRoot.value)`（允许等于 root、在 root 内、或同 git 仓库另一 checkout 对应目录）；校验失败在 `touch`/创建会话**之前**返回 `code: 40001` 校验信封，不会建出半个会话。
  - **KimiKit 陷阱（builder-check 核实 `KimiRESTClient+Sessions.swift:147-156`）**：KimiKit `createSession` 在传了 `workspace_id` 且 `directory != ws.root` 时**只发 `workspace_id`、不发 `workspace_root`**，服务端 `requestedRoot == nil` 直接用 `workspace.root` 当 `workDir` 成功建到根目录（不会报 40001）！所以不能用 `rest.createSession` 做子目录传参，必须由桥接自组 JSON body 同时带 `workspace_id` 和 `workspace_root` 发 `POST /api/v1/sessions`。

### 3.2 OpenCode HTTP / SSE 契约

- **版本**：`/api/...` 均存在于 v2.6.7（本批用到的 `revert`、`compact`、`command`、`inbox.update`、`fs/*` 等自 v2.4.4 就有；`context/usage` ≥2.4.6 本批不做 UI）。`POST /api/info` 不适用，版本看 `GET /api/info` 的 `version`。
- **MCP 状态**：`status` 是 `{status: "connected"|"pending"|"disabled"}` 或 `{status:"failed"|"needs_auth", error: string}`（`schema/src/mcp.ts:80-99,122`）。
- **`location` 目录参数**：`GET /api/command`、`/api/agent`、`/api/mcp` 及 `/api/experimental/mcp/:server/connect|disconnect` 均需 `location[directory]`（缺省落 `process.cwd()`）。`GET /api/form?location[directory]=D` 返回 `{location:{directory:...}, data:[Form.Info]}`。
- **Agent / Model**：`Agent.Info` 有 `id`（`"build"`/`"plan"`）、`name`（`"Build"`/`"Plan"`）、`mode`（`primary`/`subagent`/`all`）、`hidden`。`POST /agent` 不校验存在性。切换模型 `model.id` 传 `Model.Info.id`（Feral `catalogID`）。两者都是「next model call on」语义，不拒绝 busy。SSE `session.model.selected` 的 `data.model` 是 `{id, providerID, variant?}` 对象，`session.agent.selected` 的 `data.agent` 是字符串。
- **`ModelRef` 字符串一致性**：`RemoteClient` REST `session(from:)` 写 `session.model = payload.model.display = "providerID/\(payload.model.id)"`（即 `providerID/catalogID`），但 `store.switchModel` 本地回写（`RemoteMonitorStore.swift:1420`）写的是 `model.explicitID ?? model.id`（`providerID/modelID`），且 `RemoteModelInfo.matches`（`RemoteModels.swift:448`）只比 `modelID / id / catalogID / explicitID`，不含 `"providerID/\(catalogID)"`。三者必须统一（见 B2）。
- **`POST /prompt` 响应**：`{data: {id, sessionID, time, type:"user", payload:{...}, delivery}}`（无 `status`），`data.id` 即 inboxID，投递后 user message `id == inboxID`。
- **`interrupt`**：返回裸 JSON `{interrupted: Bool}`（不在 `{data:...}` 内），`resume` 省略为 false。
- **消息删除与压缩**：**只有 `RevertEvent.Committed` 删除 `seq >= boundary.seq` 的消息行**（`projector.ts:1207`）；`revert.staged`/`cleared` 只改 `session.revert` 字段不删行；`compaction` 只插入/更新 compaction 消息行（`message-updater.ts:432-468`），**不删除历史行**，`message.list` 不做压缩截断过滤（`store.ts:141-174`）。因此 `mergeOpenCodeMessages` 权威对齐用于清理 revert 删除的尾部消息，压缩后旧消息保留并与压缩卡一起展示。
- **消息类型**：11 种 `type` 中 Feral 当前只映射 `user/assistant/shell`，本批补 `compaction`/`synthetic`/`skill`（映射到现有 `kindHint: "compaction"` → `CompactionCardView`、`role: .system` 系统行、`.assistant` + `skillBadge`），其余 `idle`/`*-switched`/`system` 保持忽略（正常轮次边界不制造噪音气泡）。
- **表单 `when` 级联（上游 `form.ts:245-295` 精确核实）**：
  - `validateAnswer` 第一步拒绝 `answer` 中 schema 不存在的 key。
  - `external` 字段最先判断 `value !== true` 报错并 `continue`（不检查 `isActive`，所以 UI 必须把它渲染出来并要求提交 `true`）。
  - 非 `external` 字段 `isActive = (when ?? []).every { matches($0, answer[$0.key]) }`；`matches` 在引用字段值为 nil 时对 `eq`/`neq` **都返回 false**；数组值用 `contains`（元素严格相等）判断，标量用 `===` 判断；`op == "neq"` 对 `!hit` 为真。
  - 服务端 `validateAnswer` 的 `isActive(field, answer)` 读的是**提交的 answer 字典**（其中不含 inactive 字段），上游注释明确「inactive fields being unanswerable」形成级联：B 变 inactive → 提交字典不含 B → 引用 B 的 C 也判 `value === undefined` 变 inactive。因此客户端必须用「按 `form.fields` 顺序单遍构造 active-only 投影字典」来判断 active（`when.key` 只可能引用更早字段，单遍遍历无环且与服务端结果完全一致）。
  - 非 question 的 OC 表单 `form.isQuestion == false`；OC `question` 工具 `metadata.kind == "question"` 且服务端 `question.ts:100-105` 允许跳过单题（未答 key 记 `"Unanswered"`），因此保留 `form.isQuestion` 的跳过/作答规则不变，仅在输出编码时剔除 inactive 非 external 字段。
- **SSE 工具事件真实字段（已核实 `schema/src/session-event.ts:486-557`）**：`ToolBase` 只有 `{sessionID, assistantMessageID, id}`；**只有 `session.tool.input.started` 有 `name`**，`called` 有 `input` 无 `name`，`progress` 只有 `metadata` 无 `input` 无 `name`，`success`/`failed` 有 `content`/`metadata` 无 `name`/`input`。因此**不能靠 SSE 的 `p.name == "execute"` 分流**，只按 `metadata.toolCalls` / `metadata.files` 是否存在分流。
- **`ToolStateStreaming.input` 是字符串**：上游 `session-message.ts:138-141` 中 streaming 状态工具的 `input` 是 `Schema.String`（running/completed/error 才是 Record）。Feral 当前 `ToolStatePayload.input: ToolInputPayload?` 是合成 struct 解码，遇到字符串 `input` 会抛 `DecodingError` 导致**整页 `MessagesPayload` 解析失败**！必须自定义非抛出解码。
- **SSE 通用**：`data: {JSON}\n\n`、15s `: heartbeat` 注释（`activity.note()` 在 `data:` 判断前执行，45s 看门狗正常）；易失无重放；`tui.*` 必须忽略；不加 `experimental-media-uri` header。v2.6.4 起支持 gzip，显式 `Accept-Encoding: identity` 可强制纯文本流。
- **错误体**：`TaggedError` 文案可能在 `body.data.message`（如 `WorktreeError`），`_tag` 在顶层或 `error._tag`。

## 4. 方案权衡（Approaches）与已选决策

### 4.1 总体推进路线（用户已拍板）

- **方案 A（已选）**：先修错止损（本文档，第一批，7 个子批次），再上「监督四件套」（第二批：注意力分级列表、代码变更审查、后台终端中心、真命令与内联补全）。
- 方案 B（未选）：跳过集中修错直接做新功能。代价是目录为空、Agent 切换 id 错、`takeover` declined 盲重发等地雷会直接污染新功能，地基还要返工。
- 方案 C（未选）：修错与全部 P1 新功能一次性写超大设计再并行铺开。单批 diff 过大、跨端回归难定位。

### 4.2 Kimi 侧新增/修正 KAP 调用的落点

- **K-甲（已选）**：Feral 桥接层用 `rest.httpClient` 直接发 `body: Data` 请求（版本判断用 `let gates = await rest.gates` 后比较 `gates.serverVersion`），不改 `KimiKit` 包。单仓库闭环，复用 auth/401/信封 `code != 0` 抛 `KimiError` 逻辑，可用拦截器测真实 HTTP body。
- K-乙（未选）：改 `~/REPO/KimiKit` 发新版本再 bump Feral `exactVersion`。跨仓库发布链长，且改变其它使用方默认行为。
- `KimiFeatureAPI` 内部接口需要返回值或附加参数时，优先**新增带完整参数的新 requirement + protocol extension 默认转发旧方法**（避免改动任何现有测试 Fake 的 witness），或在已有默认扩展方法的协议上更新默认扩展与唯一实现/相关 Fake。凡可能改动 `KimiFeatureAPI` 签名的地方（`takeoverSession`、skill、context），都采用「**新增 requirement + 默认实现转发旧方法**」模式，保留旧 requirement 原样（见各批次具体写法）。

### 4.3 OC 表单回复的协议演进方式

- **O-甲（已选）**：新增以 `form: RemoteFormRequest` 为参数的协议重载 + protocol extension 默认转发旧签名：
  ```swift
  // protocol RemoteAPI 内新增 requirement：
  func replyForm(server: RemoteServer, form: RemoteFormRequest, answer: [String: RemoteFormValue]) async throws
  func cancelForm(server: RemoteServer, form: RemoteFormRequest) async throws
  // extension RemoteAPI 默认实现：
  // replyForm(server:form:answer:) -> try await replyForm(server: server, sessionID: form.sessionID, formID: form.id, answer: answer)
  // cancelForm(server:form:) -> try await cancelForm(server: server, sessionID: form.sessionID, formID: form.id)
  ```
  `RemoteClient` 实现新 requirement（用 `form.fields` 算 active 投影并按 `field.type` 编码 OC wire answer、带 `form.locationDirectory`）；`KimiBridgeClient` 不实现新 requirement → 默认 extension 动态调用它已有的旧 4 参 `replyForm`（Kimi 编码 100% 不变）；`FakeRemoteAPI` 旧 4 参继续满足旧 requirement（如需断言新签名，测试在 `FakeRemoteAPI` 新增 5 参 override 属性/方法即可，因为新方法是 protocol requirement，经 `any RemoteAPI` 调用时走动态 witness 分派）。
- O-乙（未选）：直接改 `RemoteFormValue.encode` 的 `.selection` 编码或让 `formSubmissionAnswers` 对多选输出 `.strings`。会破坏 Kimi `multi_with_other` 的 `.selection` 语义。

### 4.4 OC 尾部消息合并策略（修正版）

- **M-甲（修正版，已选）：OC 专用合并纯函数，不改 Kimi `mergeMessages` 分支，覆盖主会话与子会话真实加载路径**。
  - 新增纯函数 `mergeOpenCodeMessages(_ fresh: [RemoteMessage], into existing: [RemoteMessage]) -> [RemoteMessage]`（仅 OC 使用）。
  - 接入点：`mergeDetail` 中 `server.provider == .opencode` 时调用它；`loadSubagentTranscript`（`RemoteMonitorStore.swift:3616`，OC 子会话真实加载路径）中 OC 分支调用它。**不修改 `mergeSubagentSnapshot`**（它只被 Kimi `.snapshot` 事件调用），**不修改 Kimi 的 `!preserveTrailing` 分支逻辑**。
  - `user` 消息 `message(from:)` 补传 `createdMilliseconds: payload.time?.created`（使 OC 消息都有可比较的创建时间）。
  - 规则：以 `fresh` 为权威列表；从 `existing` 中只保留「`id` 不在 `freshIDs` 中，且 `createdMilliseconds` 非空并 `< minFreshCreated`（`minFreshCreated` 为 `fresh` 中最小非空 `createdMilliseconds`，不存在时则不保留）」的更早分页历史（保持原顺序，按 id 去重），然后拼接 `fresh`。不在 `fresh` 内的其余尾部消息一律清除（revert commit 删掉的行由此清除；compaction 不删 DB 行，保留全部历史与压缩卡一致展示）。
  - 竞态处理：只对 `session.revert.committed` 映射 `RemoteEvent.sessionRevertCommitted(sessionID:)`（`staged`/`cleared` 返回 `.ignored`，不清尾部），store 收到后用带有限重试（最多 3 次，间隔 50ms）的私有方法在 `detailRevision` 未变化且无 `isLoadingDetail` 冲突时落盘 `messages = mergeOpenCodeMessages(page.messages, into: messages)` 并 `cache.saveMessages`；`generation` 或 `selectedSessionID` 改变立即放弃。

## 5. 分批实施顺序与详细设计（7 个子批次 B1–B7，按 B1→B7 顺序逐个独立 commit）

> 执行纪律：每批先写/改测试跑出 **RED**，再实现到 **GREEN**；每批跑该批相关测试 + 模拟器构建，批末跑 `FeralTests` 回归（基线既有失败需事先记录）。按 B1→B7 顺序提交，不交叉混改。

### 子批次 B1：OC 网络传输与错误模型基础

**涉及文件**：`Feral/Core/Remote/RemoteClient.swift`、`Feral/Core/Remote/RemoteModels.swift`（`RemoteError`）、新建 `FeralTests/RemoteClientTransportTests.swift`（或并入现有 `RemoteClient` 测试文件）。

1. **反代 base path 保留**（`makeRequest`）：
   - `let trimmedBase = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path`；`components.path = trimmedBase + (path.hasPrefix("/") ? path : "/" + path)`。`path` 仍为原始字符串，由 `URLComponents` 统一编码一次。
2. **`RemoteError` 增加 `var tag: String?`（init 末尾默认参数 `tag: String? = nil`）**：
   - `send` 非 2xx 分支解析 `_tag`（顶层 `object["_tag"]` 或 `object["error"]["_tag"]`）传入 `tag`。
   - `serverMessage(from:)` 依次查找 `object["error"]["message"]`、`object["data"]["message"]`、`object["message"]`，再非 JSON 短文本兜底。
3. **SSE gzip 防御**：`events(server:)` 设 `request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")`。
   - 测试：SSE 请求头 `Accept-Encoding == "identity"`；base path 为空/非空及中文路径编码正确（不出现 `%25` 双编码）；非 2xx 带 `{"_tag":"FormNotFoundError","data":{"message":"gone"}}` 时 `error.tag == "FormNotFoundError"` 且 `message == "gone"`。

### 子批次 B2：OC 目录加载、Agent/模型切换与列表分页

**涉及文件**：`RemoteClient.swift`、`RemoteModels.swift`、`RemoteEvent.swift`、`RemoteMonitorStore.swift`、`RemoteSessionView.swift`、`FakeRemoteAPI.swift` 及相关测试。

1. **MCP 状态解码**：
   - `MCPPayload` 自定义 `init(from:)`：`status` 优先解嵌套对象 `{status: String, error: String?}`（`try?`），失败则尝试解 `String`，再失败用 `"unknown"`，不抛错。同时保留 `mcpErrorMessage` 计算属性。
   - `RemoteMCPServer` 增加 `var errorMessage: String? = nil`。`mcpServers` 映射传入 `errorMessage`。
2. **`location[directory]` 目录参数（witness 安全重载）**：
   - `protocol RemoteAPI` 新增 requirements（`directory: String?` 不带默认值）：
     `commands(server: RemoteServer, directory: String?)`、`agents(server: RemoteServer, directory: String?)`、`mcpServers(server: RemoteServer, directory: String?)`、`setMCPConnected(server: RemoteServer, name: String, connected: Bool, directory: String?)`。
     `extension RemoteAPI` 默认实现分别调用旧签名（`directory` 忽略）转发，保证 `FakeRemoteAPI` 与 `KimiBridgeClient` 自动满足新 requirement。
   - `RemoteClient` 实现新 4 方法：`directory` 非空时 query 附 `[URLQueryItem(name: "location[directory]", value: directory!)]`；`setMCPConnected` 用 `name` 原样拼接 path（若含 `/` 则 `throw RemoteError("MCP 名称包含路径分隔符，请在电脑端管理该服务。")`），不用 `.urlPathAllowed` 预编码。
   - Store `refreshCommandCatalog` 改为：
     - `let catalogDirectory = currentSession?.directory ?? sessions.first?.directory`（`currentSession` 若 store 已有该计算属性则直接用；`RemoteSessionView` 中已有 `currentSession` 用法可参照）。
     - 三路分别 `do/catch`（或各自包装 `Result` 后并发 `async let`）拉取，**各自独立赋值**：成功就更新 `self.commands` / `self.agents` / `mcpServers`，失败保留原值；三路都成功 `controlError = nil`，任一失败把可读错误拼入 `controlError` 但保留已成功项。
     - Kimi `kimiGates` 更新逻辑独立保持原样。
     - grep 并更新所有其它 `commands/agents/mcpServers/setMCPConnected` 调用点传当前会话目录。
   - `controlError` 可见性：`RemoteSessionView` `moreMenu` 中若 `store.controlError != nil` 显示一个 `Button(store.controlError ?? "加载失败，点按重试")`（action 触发 `refreshCommandCatalog` 对应的 store 公开方法 `reloadCommandCatalog()`，内部 `Task { await refreshCommandCatalog() }` 或直接在 View `.task` 调用；注意 `refreshCommandCatalog` 若为 private 则在 store 加一个薄的 internal 方法供 UI 调用，不在 View 跨文件访问 private 成员）。
3. **Agent ID、过滤与切换入口**：
   - `AgentPayload` 解 `id: String?`、`name: String`、`description: String?`、`mode: String?`、`hidden: Bool?`。
   - `RemoteAgentInfo` 增加 `var agentID: String? = nil`、`var mode: String? = nil`、`var hidden: Bool = false`；`id` 改为 `{ agentID ?? name }`。`agents` 映射填 `agentID: $0.id, mode: $0.mode, hidden: $0.hidden ?? false`。
   - Store 增加 `var selectableAgents: [RemoteAgentInfo] { agents.filter { !$0.hidden && $0.mode != "subagent" } }`。
   - `store.switchAgent(_ agent:)` 改为 `api.switchAgent(server: server, sessionID: sessionID, agent: agent.id)`，本地成功 `sessions[index].agent = agent.id`。
   - `RemoteSessionView` 在 `moreMenu` 里把只读 `Label(session.agent)`（`:1245`）改为：`if server.provider != .kimiCode && !store.selectableAgents.isEmpty` 显示 `Menu`（label 显示 `currentSession?.agent ?? session.agent ?? "Agent"`，内部列出 `store.selectableAgents`，标题 `agent.name`，当前 `(currentSession?.agent ?? session.agent) == agent.id` 打勾，点选调 `store.switchAgent(agent)`）；否则保留原只读 `Label`。menu label 与勾选一律读 `currentSession?.agent ?? session.agent`（由 `@Observable` 的 `store.sessions` 驱动刷新）。
4. **模型切换 `catalogID`、放开运行中切换、`matches` 补全与跨端 SSE**：
   - `RemoteClient.switchModel` 的 `Ref.id` 改为 `model.catalogID ?? model.modelID`。
   - `store.switchModel` 成功后本地 `sessions[index].model` 统一写 `model.explicitID ?? "\(model.providerID)/\(model.catalogID ?? model.modelID)"`（与 `RemoteClient.session(from:)` 的 `"providerID/\(Model.Info.id)"` 格式一致；注意当 `model.explicitID` 为 nil 且 `providerID` 非空时保持 `providerID/catalogID`）。
   - `RemoteModelInfo.matches(_ ref: String)`（`RemoteModels.swift:448` 附近）增加条件 `ref == "\(providerID)/\(catalogID)"`（`catalogID` 非 nil 时）——保留原有全部比较分支。
   - `RemoteSessionView` 中 `currentModelRef`、模型标签、variant 选择器统一优先读 `currentSession?.model ?? session.model` / `currentSession?.modelVariant ?? session.modelVariant`（确保读 `store.sessions` 触发 `@Observable` 更新）。
   - `RemoteSessionView.selectModel` 与 `selectVariant` 删除 `activeSessionIDs` 非空时调用 `blockModelSwitch()` 的拦截，直接执行切换；`blockModelSwitch` 若无引用则删除。
   - `RemoteEvent` 新增：
     - `case sessionModelSelected(sessionID: String, model: String?, variant: String?)`
     - `case sessionAgentSelected(sessionID: String, agent: String?)`
     - `case controlCatalogInvalidated`
     - `RemoteEvent.swift` 内定义 `private struct ModelRef: Decodable { var id: String?; var providerID: String?; var variant: String? }` 放进 `Envelope.Payload` 的 `var model: ModelRef?`，并给 `Payload` 增加 `var agent: String?`（不引用 `RemoteClient.swift` 的 private 类型）。
     - 解码 `session.model.selected`（`model` 非 nil 时拼 `"providerID/\(id)"` 或 `id`；`variant == "default"` 转 nil）与 `session.agent.selected`。
     - Store `handle` 对应分支直接更新 `sessions[index].model`/`modelVariant` 与 `sessions[index].agent`（UI 读 `store.sessions` 即可响应式更新，不依赖 `listRevision`）。
   - 目录失效：`model.updated` → 已有 `.modelsInvalidated`（其 `scheduleModelsRefresh` 已支持 OC）；`agent.updated`/`command.updated` → 新 `.controlCatalogInvalidated`，store 收到后防抖（300ms）调 `reloadCommandCatalog()`。
5. **OC 会话列表分页**：
   - `SessionsPayload` 增加 `struct Cursor: Decodable { var next: String? }; var cursor: Cursor?`。
   - `RemoteClient.sessionsPage(server:cursor:pageSize:)` 实现：首页 query `[limit=pageSize, parentID="null", archived="false", order="desc"]`；翻页 query 仅 `[limit=pageSize, cursor=cursor]`；返回过滤 `parentID == nil` 后的 `RemoteSession` 与 `payload.cursor?.next`（空串转 nil）。
   - `fetchSessions(server:archived:search:)`（`sessions`/`archivedSessions` 共用）改为循环拉页（`limit=100`，首页带完整过滤条件，后续页只带 `limit` 与 `cursor`，按 id 去重，最多 10 页）。store `performRefresh` 不改。

### 子批次 B3：OC Prompt 附件、停止、Inbox、转录一致性与统一 Attention 维护

**涉及文件**：`RemoteClient.swift`、`RemoteEvent.swift`、`RemoteMonitorStore.swift`（含新增 OC 专用合并私有静态函数）、`RemoteModels.swift`（如需）、`FakeRemoteAPI.swift`、相关测试。

1. **OC 非图片服务器文件附件写结构化 `files`**（`RemoteClient.prompt`）：
   - `fileItems` 由 `files` 中 `path` 非空项构造 `Body.File(uri: URL(fileURLWithPath: file.path).absoluteString, name: file.name)`。
   - `Body.files` 为 `imageFiles + fileItems`（空则 nil）；`Body.text` 用原始 `text`（去掉 `modelText` 拼接的 `"Attached file: ..."` 行）；`metadata.attachments` 继续传 `files`（供 UI 气泡 chip 展示，上游不展示给模型）。
   - `message(from:)` user 分支保留 `strippingReferenceLines` 并补传 `createdMilliseconds: payload.time?.created`。
2. **`promptReceipt` 对齐真实响应**：
   - `Payload` 解 `{id: String?, delivery: String?, status: String?}`（支持 `{data:...}` 与裸对象两种信封尝试）。
   - 传 `requestedDelivery`：`pid = payload.id 非空 ?? messageID`；`receiptDelivery = payload.delivery 解出 RemoteDelivery ?? requestedDelivery`；`status` 若 `payload.status` 为 `"blocked"` 或 `"failed"` 则取对应值，否则 `receiptDelivery == .queue ? .queued : .running`；`userMessageID = payload.id`。
3. **`interrupt` 去掉 `resume=true`**：
   - `RemoteClient.interrupt` query 传 `[]`，忽略返回体。协议签名不变。测试断言 query 无 `resume` 且 200 `{"interrupted":false}` 不抛错。
4. **SSE 字段名修正**：
   - `Envelope.Payload` 增加 `var requestID: String?` 与 `var delivery: String?`。
   - `permission.replied` 读 `payload?.requestID`；`session.inbox.delivery.changed` 读 `payload?.delivery`（可 `?? payload?.item?.delivery` 兜底）。
5. **Inbox 四种类型一致映射与投递补消息**：
   - 抽出静态纯映射 `Self.inboxItem(from type: String, text: String?, delivery: String?, id: String, sessionID: String) -> RemoteInboxItem?` 供 REST `inbox` 与 SSE `inbox.enqueued` 共用：
     - `compaction` → `text = "压缩会话上下文"`，`isCompaction = true`；
     - `move` → `text = "迁移会话目录"`，`isCompaction = false`；
     - `user`/`synthetic` → `text` 原值；
     - 统一填 `sessionID` 与 `delivery`（默认 `.steer`）。
     - 在 `inbox(server:sessionID:)` 用 `payload.data.compactMap { ... 传 sessionID }`，`inbox.enqueued` 传 `id: p.inboxID ?? item.id ?? ...`。
   - Store `.inboxCancelled` 保持只删 `inbox`；`.inboxDelivered(sessionID, inputID)` 先 `inbox.removeAll { $0.id == inputID }`，若 `sessionID == selectedSessionID` 启动 `Task { @MainActor [weak self] ... }` 调 `try? await api.message(server:sessionID:messageID: inputID)`，非 nil 且 `generation`/`selectedSessionID` 未变时调用 `Self.upsertDeliveredMessage(current: messages, fetched: fetched)`（静态纯函数，抽出来便于直接单测）：
     - 已有同 `id` 且（`!$0.text.isEmpty || !$0.tools.isEmpty`）则保持不变（或仅合并缺失字段）；
     - 否则移除该 id 旧空占位后按 `createdMilliseconds`（nil 视为 `Double.infinity`）有序插入 `messages` 的正确位置（简单实现：append 后若都有时间按时间稳定排序插入；写纯函数单测覆盖两种到达顺序最终恰好 1 条且位置正确），并 `cache.saveMessages`。
6. **Attention 统一维护规则（B3 与 B7 合并定死，废弃 `announcedPendingIDsByScope`）**：
   - 原则：`attentionSessionIDs` 表示「**当前存在未处理审批/提问**」，由快照（`performRefreshPending` 与新增的非选中会话快照检查）为主、本地即时修正为辅；**不在 bridge 做跨重连 `hasPendingHint` 过滤**（因为 bridge `:855-868` 对非 ended interaction 还会无条件发 `.permissionAsked`/`.formCreated`，且 store `performRefreshPending` 在有 pending 时也会 insert）。
   - 修改 `.permissionReplied` / `.formReplied` / `.formCancelled` 处理：
     - 本地按 `requestID`/`formID` 从 `pendingPermissions`/`pendingForms` 移除并 `markResolvedRequest`。
     - 立即做一次「本地已知剩余卡」判断：用内存中已有的 `parentIDs` / `subagentSessions` / `KimiSubagentKey` 映射解析该卡的 `rootID`（**优先同步查内存字典，不为了判断 attention 触发 `api.session` 网络请求**；可用 `rootSessionIDCached(for:)` 小 helper 只读 `parentIDs` 缓存，找不到则回落 `sessionID`），若 `pendingPermissions` 与 `pendingForms` 中属于该 `rootID` 的卡均已空，则从 `attentionSessionIDs` 移除 `rootID`（注意如果本来就没在 `attentionSessionIDs` 里，无需动作）。
     - 随后照常 `scheduleRefreshPending()`（150ms 单飞去抖，由 `performRefreshPending` 用服务端真实列表最终校准 `targetID` 的 attention，保留 pending 时不误清）。
     - 删除原先无条件的 `Task { await self?.clearAttention(sessionID) }`。
   - **OC 非选中会话（电脑端回掉卡）清理**：`scheduleRefreshPending` 只刷 `selectedSessionID`，因此为 OC 增加轻量防抖 `scheduleAttentionCheck(sessionID: String, directory: String)`（300ms 合并，内部 `Task` 调 `api.pendingRequests(server: server, sessionID: rootID, directory: directory)`，`try?` 失败时**保留**原 `attentionSessionIDs` 不动；成功时若该 root 的 permissions/forms 为空则从 `attentionSessionIDs` 移除该 root，非空则确保该 root 在 `attentionSessionIDs` 中；用递增 `attentionCheckSeq` token 保证旧异步结果不覆盖新结果）。
     - 触发点：OC 收到 `.permissionReplied` / `.formReplied` / `.formCancelled`（以及 `.permissionAsked` / `.formCreated` 时，保证电脑端只发 SSE 尚未刷新 pending 时也会拉到真实列表）时，按 `sessionID` 找到对应 `RemoteSession.directory`（在 `sessions` 中查找；找不到则用当前选中会话 directory）调用该方法。这样跨端/非选中会话的 attention 也能由快照自动清理。
   - 测试覆盖：同会话 2 张权限卡回掉 1 张 → 卡片减少但 `attentionSessionIDs` 仍保留该会话；回掉全部或电脑端回掉最后一张（非选中会话）→ 防抖快照确认后移除 attention；快照接口失败时保留旧 attention。

7. **消息类型、真实错误与重试、OC 专用 revert 对齐与 `ToolInputPayload` 防炸解码**：
   - Payload 字段补充：`ErrorPayload` 加 `var type: String?`；`MessagePayload` 加 `var finish: String?`、`var summary: String?`、`var status: String?`、`var skill: String?`（复用已有 `name`/`text`）。
   - `message(from:)` 新增分支（均传入 `createdMilliseconds: payload.time?.created`）：
     - `compaction`：`kindHint: "compaction"`。若 `payload.status == "failed"`：标题 `text = "上下文压缩失败"`（若 `error?.message` 短于 80 字可拼为 `"上下文压缩失败：\(msg)"`），`severity = "error"`，`badges = ["压缩失败"]`，`summaryMarkdown = payload.error?.message`。若 `payload.status == "running"`：`text = "正在压缩上下文…"`，`summaryMarkdown = payload.summary`。否则（completed）：`text = payload.reason == "auto" ? "上下文已自动压缩" : "上下文已压缩"`（`MessagePayload` 补 `var reason: String?`），`summaryMarkdown = payload.summary`。
     - `synthetic`：`role: .system`，`text` 为 `description`（`payload.description` 非空时）与 `text` 非空拼接（都有则 `"description\ntext"`），不空白。
     - `skill`：`role: .assistant`，`skillBadge: payload.name ?? payload.skill`，`text: payload.text ?? ""`。
     - `idle` 与 `agent-switched`/`model-switched`/`location-switched`/`system`：返回 `nil`。
     - `assistant` 错误：用真实 `error.type`/`message` 构造 `errText = type 非空 ? "\(type): \(message)" : message`，`text` 拼入并设 `status: .failed(errText)`（不设 `kindHint: "error"`）。`finish == "length"` 时末尾加 `\n\n（输出达到长度上限，内容可能未完整）`。
   - `ToolInputPayload` 自定义非抛出 `init(from:)`：
     - `let single = try decoder.singleValueContainer()`；
     - `if let dict = try? single.decode([String: JSONValue].self)`：逐个 `try?` 解出 `description`（取 string）、`agent`（string）、`subagentType`（string），并生成 `jsonText`（`JSONEncoder` compact 序列化 `dict`，截断 4000 字）；
     - `else if let raw = try? single.decode(String.self)`：`jsonText = raw`（原样字符串，兼容 streaming `input`），`description/agent/subagentType` 为 nil；
     - `else`：全 nil，`jsonText = nil`。init 绝不抛错。
     - SSE `Envelope.Payload.ToolInput` 同样实现非抛出 `jsonText`（或 `typealias ToolInput = ...` 共用 Feral 内部同一个 struct `RemoteToolInputPayload` 放非 private 文件供 REST 和 SSE 两处使用 —— 推荐共用一个非 private struct `ToolInputPayload` 放到 `RemoteClient.swift` 非 private 区或新模型文件，避免两处重复实现）。检查 `RemoteClient.swift` 里 `ToolInputPayload` 是 `private` 还是内部：`RemoteEvent.swift` 目前自己定义了嵌套 `ToolInput`，为互不干扰，直接定义一个非 private `struct RemoteToolInputPayload: Decodable { var description: String?; var agent: String?; var subagentType: String?; var jsonText: String? }` 在共享文件，`RemoteClient` 与 `RemoteEvent` 的 `input` 类型都用它（字段名保持一致 `CodingKeys` 映射 `subagent_type`）。这样干净无重复。
   - **OC 重试可见**：SSE `session.retry.scheduled` 直接映射为已有 `RemoteEvent.turnRetryUpdated(sessionID: sessionID, attempt: attempt, maxAttempts: nil, delayMs: delayMs, message: errorMessage)`（上游 `at` 是 epoch ms，若有当前时间可算 delayMs，算不出传 `nil`；store 已有分支直接写 `retryBySession[sessionID]` 并在 text/tool/终态时清除）。测试直接断言 decoder 产出 `.turnRetryUpdated` 且 store `retryBySession` 被写入与清除。
   - **`session.execution.failed` 保留错误**：`RemoteEvent` 新增 `case executionFailed(sessionID: String, message: String?)`；store 抽私有 `handleExecutionEnded(sessionID:)` 承载原 `.executionEnded` 的收尾逻辑（或在该分支内 `await` 完成后处理 `message`），`.executionEnded` 分支调 `handleExecutionEnded(sessionID, errorMessage: nil)`，`.executionFailed` 调 `handleExecutionEnded(sessionID, errorMessage: message)`：内部在选中会话 `await refresh()` 之后再设置 `sendError = errorMessage`（防止 refresh 内部重置 `sendError`）。
   - **Revert 事件与 OC 专用权威合并**：
     - `RemoteEvent` 新增 `case sessionRevertCommitted(sessionID: String)`；decoder **仅把 `session.revert.committed` 映射为它**（`session.revert.staged`/`cleared` 返回 `.ignored`，不触发任何尾部清删或刷新）。
     - Store `.sessionRevertCommitted(sessionID)`：若 `sessionID == selectedSessionID` 调私有 `reconcileMainTranscriptAfterRevert(sessionID:)`；若是子会话则触发 `reloadSubagentTranscript`（或 `loadSubagentTranscript(..., createIfNeeded: false)`），对 OC 走权威合并即可自然清除子会话中被删的尾部。
     - `reconcileMainTranscriptAfterRevert(sessionID:)`（internal 供测试直接调用）逻辑：
       - 最多循环 3 次（`for _ in 0..<3`）：guard `selectedSessionID == sessionID` 且 generation 未变；若 `isLoadingDetail && detailLoadingSessionID == sessionID`，`try? await Task.sleep(for: .milliseconds(50))` 后 `continue`；否则捕获 `let rev = detailRevision` 拉取 `let page = try await api.messagesPage(server: server, sessionID: sessionID, cursor: nil)`；若 `detailRevision == rev`（期间没有新的流式 delta 写入），执行 `messages = Self.mergeOpenCodeMessages(page.messages, into: messages); cache.saveMessages(messages, sessionID: sessionID); adoptCursorFromLatestPage(page.nextCursor); contextUsage = page.contextUsage` 并 `break` 返回；若 `detailRevision != rev` 则 `Task.sleep(50ms)` 后进入下一次循环。若 3 次都被并发 delta 打断（极端活跃流中），最后一次仍用 `mergeOpenCodeMessages` 合并一次保证清理（记录 `detailRevision` 守卫已尽力）。测试中 Fake `messagesPage` 第一次触发本地模拟 delta 改 `detailRevision`，第二次正常，断言第二次后幽灵被清除。
     - 新建纯函数 `static func mergeOpenCodeMessages(_ fresh: [RemoteMessage], into existing: [RemoteMessage]) -> [RemoteMessage]`（放在 store 非 private 静态或独立小 struct `RemoteMessageMerger` 中，供 `mergeDetail` 与 `loadSubagentTranscript` 共用）：
       - `fresh` 非空：`freshIDs = Set(fresh.map(\.id))`；`minFreshCreated = fresh.compactMap(\.createdMilliseconds).min()`；`older = existing.filter { m in guard !freshIDs.contains(m.id), let c = m.createdMilliseconds else { return false }; guard let minC = minFreshCreated else { return false }; return c < minC - 1 }`（容差 1ms 防同毫秒同轮残留，且保证是更早分页历史）；返回 `older + fresh`。
       - `fresh` 为空：返回 `[]`（服务端该页确实无消息）。
     - 接入点：
       - `mergeDetail`：`messages = server.provider == .opencode ? Self.mergeOpenCodeMessages(fresh, into: messages) : Self.mergeMessages(fresh, into: messages, preserveTrailing: false)`（Kimi 走原 `mergeMessages` 分支代码不变）。
       - `loadSubagentTranscript`（`:3616`）：OC 时 `transcript.messages = Self.mergeOpenCodeMessages(page.messages, into: transcript.messages)`；Kimi 时保持 `Self.mergeMessages(page.messages, into: transcript.messages, preserveTrailing: false)`（原逻辑 `preserveTrailing: server.provider != .kimiCode` 对 Kimi 为 false、OC 为 true，拆开 provider 分支即可保持 Kimi 逐字不变）。
       - `mergeSubagentSnapshot` 不改（仅 Kimi `.snapshot` 用）。

### 子批次 B4：OC Code Mode `execute` 内部步骤与实时 `metadata`（防下一版黑盒）

**涉及文件**：新文件 `Feral/Core/Remote/RemoteCodeModeModels.swift`（`RemoteCodeModeCall`、`RemoteRichToolUpdate`、纯解析函数）、`RemoteEvent.swift`、`RemoteModels.swift`（`RemoteTool`）、`RemoteClient.swift`、`RemoteMonitorStore.swift`、`RemoteToolDetailViews.swift`（或工具卡展开区）、测试。

1. **模型**：
   - `nonisolated struct RemoteCodeModeCall: Equatable, Sendable { var tool: String; var status: String; var inputSummary: String? }`。
   - `RemoteTool` 增加 `var codeModeCalls: [RemoteCodeModeCall] = []`（带默认值，不破坏现有 `RemoteTool(...)` 初始化调用）。
   - `nonisolated struct RemoteRichToolUpdate: Equatable, Sendable` 包含：`sessionID: String`、`messageID: String`、`toolID: String`、`name: String?`、`status: RemoteTool.Status`、`output: String?`、`input: String?`、`subagent: RemoteSubagentToolInfo?`、`codeModeCalls: [RemoteCodeModeCall]?`、`changedFiles: [String]?`、`diff: String?`（带默认值的全参数 init）。
2. **SSE 分派契约（唯一定死，消除歧义）**：
   - `RemoteEvent` **只新增一个工具相关 case**：`case richTool(RemoteRichToolUpdate)`（**删除此前草稿里出现的 `toolMetadata` case 名字，全文和测试统一用 `richTool`**）。
   - SSE 工具事件处理（`input.started` / `called` / `progress` / `success` / `failed`）先按原逻辑算出 `status`、`output`、`name: p.name`、`subagent` 以及 `inputStr = p.input?.jsonText`：
     - 解析 `metadata.toolCalls`（`[CodeModeCallPayload]?`，元素 `tool`/`status` 非空才收，`input` 转 compact JSON 截断 300 字）为 `calls: [RemoteCodeModeCall]`（注意 `nil` 表示无此键；只有 key 存在且数组非空或需要清空时视为「有 toolCalls 更新」：**规则定死为 `codeModeCalls` 非空，或 `metadata.files` 非空时走 `.richTool`**）。
     - **分流条件**：`!calls.isEmpty || !(filePatches.isEmpty)` → 发 `.richTool(update)`（其中 `codeModeCalls` 传 `calls` 或 nil 当无 toolCalls 但有 files 时，传 `nil` 表示不改 `codeModeCalls`，避免空数组把之前的 `calls` 清掉；`changedFiles` 传解析出的文件名数组，无 files 时传 `nil`；`diff` 传首个非空 patch 截断 50_000 字，无则 `nil`）。否则发原 `.tool(..., input: inputStr, ...)`。
     - 不依赖 `p.name == "execute"`（SSE 大多数工具帧无 `name`）。
   - `Envelope.Payload.ToolMetadata` 补齐 `files`（定义本文件内的 `FilePatch` struct 解 `file`/`patch`）与 `toolCalls: [CodeModeCallPayload]?`（`CodeModeCallPayload` 解 `tool: String?`、`status: String?`、`input: JSONValue?`）。
   - REST `ToolMetadataPayload` 补 `var toolCalls: [CodeModeCallPayload-like]`（`RemoteClient.swift` 与 `RemoteEvent.swift` 各定义自己的 Decodable payload struct，用共享纯函数 `RemoteCodeModeParser.makeCall(tool:status:inputValue:) -> RemoteCodeModeCall?` 统一转换 `input` → `inputSummary` compact JSON 截断 300 字）。
   - REST `message(from:)` 工具构造 `RemoteTool` 时：填 `input: part.state?.input?.jsonText`（截断 4000 字），`files` 为所有非空 `patch.file` 去重排序，`changedFiles` 同 `files`（不再滤 deleted），`diff` 为第一个非空 `patch` 截断 20_000 字，`codeModeCalls` 从 `metadata.toolCalls` 解析。
   - `ToolInputPayload` 按 B3 第 7 条使用共享非抛出 `RemoteToolInputPayload`（兼容字典和字符串，绝不抛错）。
3. **Store 与 UI**：
   - Store 把原 `.tool` 分支改为构造 `RemoteRichToolUpdate`（`codeModeCalls: nil, changedFiles: nil, diff: nil`）后调用统一的私有 `applyToolUpdate(sessionID:messageID:update:)`；`.richTool(update)` 直接调它。
   - `applyToolUpdate` 内部复用并扩展现有 `applyToolEvent`（`:3900`）：无论是「找到已有 tool」还是「新建 tool」都走同一赋值函数：
     - `name` 非 nil 才更新 `tool.name`；
     - `input` 非 nil 才更新 `tool.input`；
     - `output` 非 nil 才更新 `tool.output`；
     - `subagent` 非 nil 沿用 `mergeSubagent`；
     - `codeModeCalls` 非 nil 时更新 `tool.codeModeCalls`；
     - `changedFiles` 非 nil 时更新 `tool.files` 与 `tool.changedFiles`；
     - `diff` 非 nil 时更新 `tool.diff`；
     - 原 `applyToolEvent` 中的 `diff`/`files` 参数若存在（实现时读 `:3895-3915` 签名确认）保持传入 nil 时不覆盖的语义。
   - UI：在工具详情/展开内容视图（`RemoteToolDetailViews.swift` 中渲染 `tool.input`/`output` 的公共区块）当 `!tool.codeModeCalls.isEmpty` 时显示子步骤列表：每行 `statusIcon` + `tool.tool` + `inputSummary`（`lineLimit(1)`），点击切换展开显示完整 `inputSummary`（多行 `.textSelection(.enabled)`），默认展开状态可用 `@State private var expandCodeCalls = false`（仅点击「查看 N 个子步骤」按钮后展开，避免刷屏，并保持视觉克制）。提供 accessibility identifier `remote.tool.codemode.<tool.id>`。

### 子批次 B5：OC 表单完整闭环与权限卡参数展示

**涉及文件**：`RemoteModels.swift`、`RemoteClient.swift`、`RemoteRequestPresentation.swift`、`RemoteRequestCards.swift`、`RemoteMonitorStore.swift`、`FakeRemoteAPI.swift`、表单测试文件。

1. **模型补齐（全部带默认值）**：
   - `RemoteFormCondition: Equatable, Sendable, Codable { var key: String; var op: String; var value: RemoteFormValue }`。
   - `RemoteFormField` 增加 `var url: String? = nil`、`var when: [RemoteFormCondition]? = nil`、`var hidden: Bool? = nil`。
   - `RemoteFormRequest` 增加 `var locationDirectory: String? = nil`；计算属性 `var promptMessage: String? { metadata?["message"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? metadata?["message"] : nil }`。
2. **`FormFieldPayload` 解码补齐**：解 `url: String?`、`when: [FormWhenPayload]?`（`FormWhenPayload` 用自定义 `init` 把 `value` 解为 `RemoteFormValue`，key/op/value 缺失时不抛整表失败，`try?` 过滤无效条件）、`hidden: Bool?`，映射到 `RemoteFormField`。
3. **单遍 active-only 投影（UI 显隐与提交清洗共用同一个纯函数，`.selection` 输出形态不变）**：
   - 在 `RemoteRequestPresentation` 提供唯一公开 static 纯函数 `activeFormFieldKeys(form: RemoteFormRequest, answers: [String: RemoteFormValue]) -> Set<String>`，以及其内部复用的私有纯函数 `projectFormFieldValues(form:answers:) -> [String: RemoteFormValue]`：
     - 按 `form.fields` **原顺序**单遍遍历（上游 `when` 只能引用更早字段，单遍无环）：
       - `field.type == .external`：`activeKeys.insert(field.key)`；若 `answers[field.key] != nil` 则在投影字典中写入 `.boolean(true)`。
       - 非 `external`：先用当前已累计的**投影字典** `projected` 计算该字段 `when`（每个条件在 `projected[when.key]` 上求值：nil 时 eq/neq 都 false；`multiselect` 在投影字典中存 `.strings([...])` 数组并做包含判断；字符串存 `.string(text)` 做严格相等判断）。若为 active：当 `answers[field.key]` 非空白有效时，把规范化后的值写入 `projected`（多选存 `.strings(去重且合并非空白 other 后的字符串数组)`，单选/字符串存 `.string(text)`，数字/布尔原值写入）并 `activeKeys.insert(field.key)`；`field.hidden == true` 且 `answers` 无值但有 `defaultValue` 时用 `defaultValue` 写入；非 active 则完全跳过（不写进 `projected`，级联自动传播到后续引用字段）。
     - 外部只使用 `activeFormFieldKeys(...)` 得到 `activeKeys`（不再需要把原始字典当 active 依据）。
   - `formSubmissionAnswers`（输出给 store → `api.replyForm`，Kimi 会读 `.selection`）：**只过滤 key，保留原 value 形态** —— 遍历 `form.fields`，只保留在 `activeFormFieldKeys` 中的 key，且非 external 字段取原 `answers[field.key]`（含原 `.selection(ids, other)` 原样），`external` 字段输出 `.boolean(true)`；**绝不把 `.selection` 转成 `.strings`**，因此 Kimi `KimiAnswers` 行为不变，OC `question` 表单的跳过语义也不变。
   - OC 特有的多选数组/单选字符串 wire 编码只在 `RemoteClient.replyForm` 内部（拿到 `form` 后按 `form.fields` 的 `field.type` 把传入的 `.selection(ids, other)` 编码为 JSON 数组或 JSON 字符串）完成。
4. **协议重载与 OC wire 编码（O-甲模式）**：
   - `protocol RemoteAPI` 新增 `replyForm(server: RemoteServer, form: RemoteFormRequest, answer: [String: RemoteFormValue]) async throws` 与 `cancelForm(server: RemoteServer, form: RemoteFormRequest) async throws`，`extension RemoteAPI` 默认转发旧 `replyForm(server:sessionID:formID:answer:)` 与 `cancelForm(server:sessionID:formID:)`。
   - `RemoteClient` 实现新 2 方法：
     - `query`：当 `form.isGlobal` 且 `form.locationDirectory` 非空时带 `[URLQueryItem(name: "location[directory]", value: form.locationDirectory!)]`，否则 `[]`。
     - `replyForm` body：先调 `formSubmissionAnswers`（已按 active 投影过滤 key、保留 `.selection` 值形态），再按 `form.fields` 的 `field.type` 转成 `[String: JSONValue]`（`multiselect` → `.array(去空白字符串数组)`、`external` → `.bool(true)`、单选 `.selection` → `.string(...)`、其余按类型映射为 `JSONValue`），用 `JSONEncoder` 编码 `struct Body: Encodable { var answer: [String: JSONValue] }`。完全不碰 `RemoteFormValue.encode`。
   - Store `replyForm` 调 `api.replyForm(server: server, form: form, answer: answer)`；`cancelForm` 调 `api.cancelForm(server: server, form: form)`。Kimi 桥走默认 extension 动态调它自己的旧 `replyForm`/`cancelForm`（收到保留 `.selection` 形状的字典），完全不受影响。
5. **404 失效判定（局部在三处 reply/cancel 方法）**：
   - `replyPermission`/`replyForm`/`cancelForm` 的 catch 判断写为：
     `catch let error as RemoteError where Self.expiredInteraction(error) || (server.provider == .opencode && error.statusCode == 404) { ... }`
     不改 `Self.expiredInteraction` 静态函数本体（不影响其它调用方），不触发 Kimi 分支。测试覆盖权限 404（`PermissionNotFoundError` 或无 `_tag`）、表单 404（`FormNotFoundError`）和 409（`FormAlreadySettledError`）在 OC 下均删卡+记墓碑+提示，Kimi 行为不变。
6. **表单 UI（`RemoteRequestCards.swift`）**：
   - 渲染字段：`ForEach` 遍历 `form.fields.filter { field in field.type == .external || (field.hidden != true && activeKeys.contains(field.key)) }`（`activeKeys = RemoteRequestPresentation.activeFormFieldKeys(form: form, answers: answers)`）。`external` 始终显示（因上游对 `external` 强制要求 `true`），非 external 按 active 集合显示。
   - 标题下方显示 `form.promptMessage`（非空时）。
   - `.external` 分支 UI：显示 `field.url`（如有）、「打开链接」按钮（`openURL` 仅 http/https，点击同时设置 `answers[field.key] = .boolean(true)` —— 用户点了打开就视为已确认动作，且随后点提交立即可用；另保留「我已完成」勾选切换按钮和「复制」按钮），提示 loopback 说明文字。
   - `formSubmissionAnswers`：直接复用第 3 条同一 `activeFormFieldKeys` 过滤 key，value 原样保留（含 `.selection`）返回；OC 多选转数组只在第 4 条 `RemoteClient` 的 OC wire encoder 中完成。
   - `formSubmissionAllowed`：非 question 分支用 `projected` 判断 active 与必填（`external` 恒要求 `answers[key] == .boolean(true)`，非 external inactive/hidden 字段不强制 required），question 分支保持 `canSubmitQuestion` 原逻辑。
7. **权限卡补参数摘要**（按已核实的 `RemotePermissionCard` 布局）：
   - `PermissionPayload` 增加 `var message: String?`，`PermissionMetadataPayload` 增加 `var input: JSONValue?`。
   - `RemotePermissionRequest` 增加 `var detailMessage: String? = nil`。
   - `permission(from:)` 填 `detailMessage`（`payload.message` 非空白时）与 `originalToolInput`（`metadata.input` 用 `JSONEncoder` `.prettyPrinted` 编码成字符串，截断 20_000 字）。
   - `RemotePermissionCard` 在 `Text(request.action)` 下方加 `detailMessage` 的 caption Text；在 `else` 分支当 `originalToolInput` 非空时显示等宽 `Text`（`.lineLimit(8)`，`.textSelection(.enabled)`）。

### 子批次 B6：Kimi outbox 接管、Skill 激活、批量插话与错误文案

**涉及文件**：`KimiFeatureAPI.swift`、`KimiBridgeClient+Features.swift`、`RemoteMonitorStore.swift`、`RemoteMonitorStore+Outbox.swift`（极小范围参数扩展，默认行为不变）、`RemoteInboxRows.swift`（接管按钮区）、`KimiCommandRouter.swift`、`RemoteKimiK15Support.swift`、测试 Fake 与测试。

1. **`:takeover` 桥接自调 + 立即重发 + 不静默假成功（修正 reviewer #2）**：
   - 新增 `nonisolated struct KimiTakeoverOutcome: Equatable, Sendable { var takenOver: Bool; var status: String; var reason: String?; var backgroundTaskCount: Int; var holderLabel: String? }`。
   - `KimiFeatureAPI` 新增 requirement `takeoverSessionResult(server: RemoteServer, sessionID: String, mode: String) async throws -> KimiTakeoverOutcome`；`extension KimiFeatureAPI` 提供默认实现（若旧 `takeoverSession` 返回 Void，默认实现先 `try await self.takeoverSession(server:sessionID:)` 再返回 `KimiTakeoverOutcome(takenOver: true, status: "accepted", ...)`）—— **旧 `takeoverSession` requirement 保留不动**，因此所有只实现了旧方法的测试 Fake 都能编译；`KimiBridgeClient` 实现新 `takeoverSessionResult`（旧 `takeoverSession` 实现保留或改为内部调用 `try await takeoverSessionResult(..., mode: "graceful")` 丢弃结果，保持旧签名）。
   - Bridge `takeoverSessionResult` 实现（用 `rest.httpClient.envelope`）：
     - `await ensureMetaLoaded()`，`let gates = await rest.gates`。
     - `>= 2.12.0`：body `try JSONSerialization.data(withJSONObject: ["mode": mode])`，`try await rest.httpClient.envelope(TakeoverWireResponse.self, "/api/v1/sessions/\(encodedRoot):takeover", method: "POST", body: bodyData, timeout: 25)`；解 `{taken_over, status, reason, background_tasks, holder}` 映射为 `KimiTakeoverOutcome`（`holderLabel` 由 `client_display_name ?? client_identity` 和 `pid` 拼成如 `"Desktop (PID 1234)"`）。
     - `< 2.12.0`：body `{}`，解 `{taken_over: Bool?}`，`status = (taken_over == false) ? "declined" : "accepted"`，返回 `KimiTakeoverOutcome(takenOver: taken_over ?? true, status: status, ...)`。
   - `attemptOutbox`（`RemoteMonitorStore+Outbox.swift:29`）增加默认参数 `allowInconclusiveConflictSend: Bool = false`（函数签名默认参数不影响 protocol/witness，因为 `attemptOutbox` 是具体类内部方法而非协议方法，改默认参数完全安全）：
     - 在 `case .inconclusive:` 分支：`if allowInconclusiveConflictSend && item.state == .conflict && item.submissionMode != .post && server.provider == .kimiCode { break } else { handleInconclusiveReconcile(item); return nil }` —— **仅对 PUT 模式（`submissionMode != .post`）且处于 `.conflict`（如 40931）的项允许跳过前置 `.inconclusive` 直接重发**，因为 KAP PUT 服务端对同 `prompt_id` + 同 body 有内存幂等去重，且这是用户明确点击「接管并重发」；对 `.post`（legacy）项禁止盲发，走下面的未发出反馈。
   - Store `takeoverAndRetryOutbox(_ id: String, mode: String = "graceful")` 改为：
     - `let outcome = try await kimi.takeoverSessionResult(server: server, sessionID: item.sessionID, mode: mode)`（包在 `try/catch` 中，catch 时调 `Self.visibleMessage` 写 `sendError` 并 `return`）。
     - 判断 `isSuccess = (outcome.status == "accepted" || outcome.status == "already_writable") && outcome.takenOver`（兼容 `already_writable` 即使 `takenOver` 字段为 false 的场景：`status` 为 accepted/already_writable 即算成功）。
     - **非成功**：不调用重发；设置 `sendError` 为分级中文原因（`background_tasks` 拼数量 `outcome.backgroundTaskCount`；`compacting` / `awaiting_interaction` / `busy` / `timeout` 各自明确文案；其余 `declined`/`cancelled` 写「对方未接受接管，消息未重发」）。
     - **成功**：**立即执行重发（不调用 `reloadSession`，不先 `refresh()`，避免 2.11.1 锁窗口扩大）**：通过 `let receipt = await outboxCoordinator.run { [weak self] in await self?.attemptOutbox(id, manual: true, allowInconclusiveConflictSend: true) }`（或在 store 加个小 internal helper `runManualConflictRetry` 封装，避免跨文件访问 `outboxCoordinator` 时权限问题 —— `outboxCoordinator` 在 store 里若是 private，则在 `RemoteMonitorStore+Outbox.swift` 里新增方法 `performTakeoverRetry(_ id: String)`，直接在同 extension 里访问私有属性调用 `outboxCoordinator.run`！**采用这个写法**，把 `attemptOutbox` 的调用封装在 `+Outbox.swift` 的 `performManualTakeoverRetry(_ id: String) async -> Bool` 中返回是否已清出 outbox，`takeoverAndRetryOutbox` 只调它）。
     - 重发结束后判断：`if outbox.contains(where: { $0.id == id })`（项还在 = 未送达/未确认）→ `sendError = (当前项的 lastError) ?? "接管后仍未确认重发成功，消息保留在待发列表，请稍后重试。"`（若是 `allowInconclusiveConflictSend` 对 `.post` 项未触发重发，把 `lastError` 设为「暂无法核对原消息是否送达，为避免重发已保留原消息，请稍后手动重试。」并赋给 `sendError`）；若项已被移除（成功送达）→ `sendError = nil`。之后再后台 `Task { await self.refresh() }` 对账界面状态。
     - `RemoteInboxRows` 的 40931 按钮区：保留「接管并重发」调 `takeoverAndRetryOutbox(id, mode: "graceful")`；当会话为 Kimi 且版本 `>=2.12.0`（store 通过 `kimiGates` 缓存或简单版本属性暴露 `supportsCooperativeTakeover: Bool`）额外提供次级按钮「结束后台任务并接管」，用 `.confirmationDialog` 二次确认后调 `takeoverAndRetryOutbox(id, mode: "kill_background")`（store 给该按钮单独传 item 对应 sessionID，现有 `takeoverAndRetryOutbox` 内部已按 `id` 找 `item.sessionID`）。若不想改 store 版本属性，简单起见该按钮对所有版本显示也无害（<2.12 忽略 mode 字段执行普通接管），但提示文案只在确认框里说明；设计推荐：仅在 `store.supportsKimiTakeoverModes`（从 `kimiGates` 或 info 版本判断）为 true 时显示。
2. **40931 holder 解析显示**：
   - 纯函数 `KimiOccupancyHelper.holderText(detailsJSON: String?) -> String?`：用 `JSONSerialization` 解析 `detailsJSON` 为 `[String: Any]`，取 `obj["holder"] as? [String: Any]`，名字取 `clientDisplayName`（或 `client_identity` 兜底，兼容两种 key 写法）或 `clientIdentity`，`pid` 为数字则拼 `"名称 (PID xxx)"`，只有名字拼名字。
   - 在 outbox 失败更新（`+Outbox.swift` 的 `handlePromptFailure` 的 `case 40931`）处，若解析出 holder 文本，将 `message` 设为 `"会话正被 \(holderText) 占用，请重试或接管。"`（连同 code 存入 `lastError` 与 UI 展示，测试断言 40931 带 details.holder 时错误提示包含 holder 名与 PID）。

3. **Skill 带参激活统一走原生 `:activate`**：
   - Bridge `activateSkillResult` 删除分支，统一 `rest.activateSkill(sessionID: rootID, name: skill.name, path: path, args: trimmedArgs.isEmpty ? nil : trimmedArgs, promptID: promptID)`，返回 `KimiSkillActivationOutcome(promptID: ..., held: result.held == true)`。
   - Store `activateSkill`（`RemoteMonitorStore.swift:2219`）删除 `switch KimiCommandRouter.skillInvocationPlan` 分支，改为统一调用 `kimi.activateSkillResult(server: server, sessionID: sessionID, skill: skill, args: args, promptID: nil)`，按 `outcome.held` 设 `commandNotice`，返回 `outcome.promptID`。同时 grep `KimiFeatureAPI` 的旧 `activateSkill(...)`（协议第 132 行）实现位置（`KimiBridgeClient` 或 bridge extension）一并改为走 `activateSkillResult` 逻辑（不再构造重复 text 的 prompt）。
   - `KimiCommandRouter.skillInvocationPlan` 与 `KimiSkillInvocationPlan` 若不再被使用则删除，更新 `KimiRouterTests` 中原先断言 `.prompt` 的用例改为断言「统一原生激活计划（只含 skill 与 args，无重复 text）」。
   - Wire 测试断言：`POST` 打到 `/api/v1/sessions/<id>/skills/<name>:activate` 且 body 含 `"args": "<用户参数>"`、不再出现 `skills` 数组 + 重复 `content` 文本块。

4. **批量 `prompts:steer` 不吞 `40402`、门降到 2.7**：
   - Bridge `steerQueuedPrompts`（`KimiBridgeClient+Features.swift:146`）改为：
     - `await ensureMetaLoaded()`，`let gates = await rest.gates`，guard `(gates.serverVersion ?? KimiVersion(major:0, minor:0)) >= KimiVersion(major: 2, minor: 7)` 否则抛 `RemoteError("当前 Kimi Code 版本不支持队列插话。")`。
     - `ids` 保序去重；空则 return。
     - 调 `let _: SteerAck = try await rest.httpClient.envelope("/api/v1/sessions/\(encodedRoot)/prompts:steer", method: "POST", body: try JSONSerialization.data(withJSONObject: ["prompt_ids": ids]), timeout: 15)`（`SteerAck` 解 `steered: Bool?`，用桥内私有 struct 定义）。不捕获 40402。
   - Store `steerQueuedPrompts(_ promptIDs:)` catch 中：先判断错误业务 `code == 40402`（兼容 `KimiError` 与 `RemoteError` 两种类型），若是则先刷新队列（`await refreshInbox` 或现有 inbox 刷新方法，以及 `refreshPending` 不需），`sendError = "当前没有正在运行的回合，或部分消息已离开队列；消息已保留在队列中。"`，不删除本地 inbox 队列项。其它错误保持原提示。

5. **Kimi 文案与版本门小项**：
   - **不修改 `40943` 文案**（Self-Review 复核 `forkErrorMessage(forCode:)` 仅在 `RemoteMonitorStore.swift:2513,2688` 两个 fork 路径调用，「无法分叉」文案在 fork 场景本身正确，此前子代理误报；该项从本批范围剔除）。
   - `RemoteKimiK15Support.swift:279` 的 MCP 开关成功文案改为：「已更新配置，将自动生效（如未生效可重载会话或新开会话）。」
   - `KimiBridgeClient+Features.swift:651` `saveGlobalAgentsMD` 在调用 `rest.saveAgentsMD` 前检查 `let gates = await rest.gates` 的 `serverVersion >= KimiVersion(major: 2, minor: 8)`，否则抛 `RemoteError("电脑端 Kimi Code 版本低于 2.8.0，不支持在线保存 AGENTS.md，请升级后重试。")`（不发网络请求）。检查 `saveAgentsMD` 会话级入口若共用该桥接方法则自动受保护；若有单独调用点一并加同样检查。

### 子批次 B7：Kimi 重连对账、上下文透视、`:continue` 播种、未读水位与 workspace 归属

**涉及文件**：`KimiBridgeLive.swift`、`RemoteEvent.swift`、`RemoteMonitorStore.swift`（含新增专用对账与投影 helper）、`KimiFeatureAPI.swift`、`KimiBridgeClient+Features.swift`、`RemoteKimiContextSheet.swift`、banner 显示视图、测试。

1. **Kimi WS 重连可靠对账（不用现有 `performRefresh` 的 `mergedSession` 对账，修正 reviewer #1）**：
   - 原因（已核实代码）：`mergedSession`（`:5738`）在 `existing.updatedAt > incoming.updatedAt` 时保留旧 `activity`，而 `touch()`（`:5897`）把 `updatedAt` 写成手机 `Date()` 并在 `executionStarted`/`executionEnded` 调用 → 手机时钟稍快时旧 `"turn"` 会被保留，`performRefresh` 再调 `applyKimiSessionActivity(from: sessions)` 会把已结束会话重新塞回 `activeSessionIDs`。且 `applyActiveSessionIDs` 对 Kimi 保留旧子代理 scope ID，`loadDetail` 遇 `isLoadingDetail` 早退不等待。
   - 因此在 Store 增加专用的 `reconcileKimiAfterReconnect()`（internal 供测试直接调用）：
     1. `guard server.provider == .kimiCode, phase == .connected else { return }`。
     2. 拉取完整会话列表：直接调用 `api.sessionsPage` 循环拉全页（最多 10 页，合并 `page.items` 按 id 去重），或 `let loaded = try await api.sessions(server: server)`（`KimiBridgeClient.sessions` 返回全部非归档会话，不带 `mergedSession` 旧 activity）—— **用 `api.sessions(server: server)` 最简单且拿到的是纯服务端 `activity` 数组**（另可 `try? await api.activeSessionIDs(server: server)` 作为辅助，但 Kimi `activity` 字段已足够）。若列表拉取失败则放弃本次对账（下次 WS 帧或手动刷新再试），不清空本地。
     3. 用拉到的 `loaded` 更新本地 `sessions` 中对应项的 `activity`、`pendingInteraction`、`lastTurnOutcome`、`lastPrompt`（以及 `updatedAt` 更新为 `incoming.updatedAt` 和 `title`）—— **只做针对性字段更新，不改通用 `mergedSession`**（避免影响 `.sessionUpserted` 等其它调用点）；然后对 `loaded` 调用 `applyKimiSessionActivity(from: loaded)`，但注意 `applyKimiSessionActivity` 内调用的 `applyActiveSessionIDs` 在 Kimi 分支会保留旧的子代理 scope ID（`:5217-5226`）：本批**对子代理 scope ID 也做一次保守清理**：移除 `activeSessionIDs` 中所有属于 `rootID` 的 scope ID？—— 更稳妥明确规则（设计定死）：主会话 ID 的 active 状态**完全由本次 `loaded` 中 `activity == "turn"` 决定**（把 `activeSessionIDs` 中所有 `KimiSubagentKey.parse($0) == nil` 且不在子会话集合中的普通会话 ID 直接替换为 `loaded.filter { $0.activity == "turn" }.map(\.id)` 集合；子代理 scope ID 保持不动，由它们自己的 WS `agent ended` 事件维护，并在文档写明子代理 active 状态不在本次 REST 对账范围内）。同时 `backgroundSessionIDs` 用 `loaded.filter { $0.activity == "background" }.map(\.id)` 替换。这样主会话「运行中假死」必然治愈，且子代理 scope 不被误清。
     4. 若当前 `selectedSessionID` 非空（记为 `sel`）：**显式 `await` 完成** `messagesPage`（按现有 `detailRevision` 检查后 `mergeDetail`）以及 `refreshInbox` / `refreshPending`（直接调用 store 已有的 `refreshInbox(sel, generation: generation)` 与 `refreshPending(generation: generation)` —— 先确认 `refreshPending(generation:)` 与 `refreshInbox(_:generation:)` 的可见性/签名，它们在同一类内可直接调用；为避开 `loadDetail` 的 `isLoadingDetail` 早退，本方法直接调用 `api.messagesPage` + 上述刷新方法，不走 `loadDetail`），让 `await reconcileKimiAfterReconnect()` 返回时列表、`activeSessionIDs`、消息、inbox、pending 全部对账完毕（单测 `await` 后立即断言，零随机性）。若需要走公开入口测试，可写一个注入式方法或 async task 引用；`internal` 方法加测试断言最确定。
   - 触发时机：Store 增加 `private var kimiLiveConnectedOnce = false`（在 `connect()` 开始时与 `clearKimiState()` 中重置为 `false`）。`handle(.connected)` 中保留现有逻辑，并在 `server.provider == .kimiCode` 时判断：若 `kimiLiveConnectedOnce` 为 true 则 `Task { [weak self] in await self?.reconcileKimiAfterReconnect() }`，随后置 `kimiLiveConnectedOnce = true` 并 `isLiveReconnecting = false`。
   - 轻提示：Store 加 `private(set) var isLiveReconnecting = false`；`RemoteEvent` 加 `case kimiLiveReconnecting`；`KimiBridgeLive` 在 `.reconnecting`/`.disconnected` 分支 `broadcast([.kimiLiveReconnecting])`（store 置 `isLiveReconnecting = true`）。View 在列表顶部 `RemoteConnectionBanner` 附近加 `@State private var showLiveReconnect = false` + `.task(id: store.isLiveReconnecting)`（true 延时 3s 后设 true，false 立即清 false），仅当 `store.isLiveReconnecting && showLiveReconnect` 时显示小胶囊「实时连接重连中，状态稍后自动同步」。不动 `phase` 与 `presentedBannerPhase`（尊重现有抗闪烁策略）。
   - **顺带修复 `sessionPagesTask` 失败后永久非 nil**（`RemoteMonitorStore.swift:5844-5850`）：在 `startRemainingSessionPages` 的 `Task` 闭包开头加 `defer { self.sessionPagesTask = nil }`（并移除末尾单独的 `sessionPagesTask = nil`，或在所有 return 路径统一走 defer —— 注意 `guard !Task.isCancelled ... else { return }` 在 Task 闭包里触发 `defer` 会执行，而 `self.sessionPagesTask` 此时指向当前任务自身，在 defer 里置 nil 正确）。加测试：模拟中途分页 `throw` 失败后，任务结束 `sessionPagesTask` 被清回 nil，后续 `performRefresh` 能再次发起剩余分页。

2. **上下文透视分页与详情（用 `page.items` 分页、`page.tools` 独立分组）**：
   - `KimiFeatureAPI` 新增 `RemoteContextItemsResult`（`items`, `tools`, `total`, `hasMore`）requirement `contextItemsPageResult(server:sessionID:agentID:roles:offset:limit:) -> RemoteContextItemsResult`，默认 extension 转发旧 `contextItemsPage` 并填 `tools: []`。旧 `contextItemsPage` 也改为返回 `(page.items, page.hasMore, page.total)`（不再返回 `dedupedItems`）。
   - Bridge 实现新方法返回 `RemoteContextItemsResult(items: page.items, tools: page.tools, total: page.total, hasMore: page.hasMore)`。
   - `contextItemDetailText` 返回非空可读文本：`text`/`think` 取 `part.text`；`definition`/`function` 取 `[part.name]` + `JSONEncoder(.prettyPrinted)` 序列化的 `part.data` 字符串；`media` 输出 `"[媒体块] \(part.name ?? part.kind)"`；所有 part 拼完 trim 为空时兜底 `detail.raw` 的 JSON 字符串；仍为空返回 `"（无可展示文本内容）"`。UI `ContextItemDetailSheet` 无需改类型，直接把 `monospaced` 参数在含 JSON 时设为 `true`（或保持 false 也能正常显示）。
   - `RemoteKimiContextSheet`：`load()` 调新方法 `roles: nil`，保存 `rawItems = pageResult.items`（展示用 `dedupe` 但 `rawOffset += pageResult.items.count`）、`toolDefinitions = pageResult.tools`、`totalItems = pageResult.total`、`hasMoreItems = pageResult.hasMore`；底部当 `hasMoreItems` 时显示「加载更多」按钮（调 `offset: rawOffset, limit: 50` 追加，更新 `rawOffset` 与 `hasMoreItems`，`isLoadingMore` 防重入）；增加 `DisclosureGroup("工具定义（\(toolDefinitions.count)）")` 列出 `toolDefinitions` 供点进 `ContextItemDetailSheet` 查看详情（detail 方法用 `item.id` 即可取到 `tool-0` 等详情）。

3. **`:continue` 历史播种（CAS 保护 + 真实 `endReason`，修正 reviewer #9）**：
   - `KimiFeatureAPI` 新增 `lastTurnOutcomeSnapshot(server:sessionID:) async throws -> KimiTurnOutcomeState?`，默认 extension 返回 `nil`。
   - Bridge 实现：`let session = try await rest.session(id: rootID)`（KimiKit `KimiRESTClient+Sessions.swift:78` 有 `public func session(id: String) async throws -> KimiSession`）；`guard let page = try? await rest.turns(sessionID: rootID, agentID: "main", beforeOrdinal: nil, pageSize: 10)`（拉不到返回 `nil`）→ 在 `page.turns`（已按 ordinal 升序）找最后一个 `t.kind == "agent" && t.status == "ended" && (t.outcome ?? "").isEmpty == false` 的 turn `t`：
     - 若 `t.outcome == "failed"` 且 `t.endReason == nil` → 返回 `nil`（不播种，绝不把可能 `blocked` 的 failed 当可继续）。
     - 否则返回 `KimiTurnOutcomeState(turnID: t.turnId.isEmpty ? nil : t.turnId, outcome: t.outcome!, endReason: t.endReason, errorMessage: t.error?.message, continuation: t.continuation, kind: t.kind)`。
     - 若一个 turn 都没找到（如全是 system turn 或空列表）→ 返回 `nil`（**不使用 `session.lastTurnOutcome` 合成 `failed`**）。
   - Store 增加 `func refreshLastTurnOutcomeSeed(for sessionID: String) async`（internal）：
     - guard `server.provider == .kimiCode`、`selectedSessionID == sessionID`、`!activeSessionIDs.contains(sessionID)`、`let kimi = api.kimiFeature`。
     - **CAS 快照**：`let before = lastTurnOutcomeBySession[sessionID]`（`KimiTurnOutcomeState` 是 `Equatable`），`let gen = generation`。
     - `let snapshot = try? await kimi.lastTurnOutcomeSnapshot(server: server, sessionID: sessionID)`；`await` 返回后 guard `lastTurnOutcomeBySession[sessionID] == before` 且 `selectedSessionID == sessionID`、`!activeSessionIDs.contains(sessionID)`、`generation == gen` 才写入：
       - `snapshot` 非 nil → 写 `lastTurnOutcomeBySession[sessionID] = snapshot` 并同步 `sessions[index].lastTurnOutcome = snapshot.outcome`。
       - `snapshot == nil` 且 `before == nil` → 清掉 `lastTurnOutcomeBySession` 该项（若本来有则保持 —— 统一：仅当 `before == nil` 时 `lastTurnOutcomeBySession.removeValue(forKey: sessionID)` 无影响，保留不变即可）。
     - 触发：`loadDetail` 成功末尾的 `if server.provider == .kimiCode` 块里加 `Task { [weak self] in await self?.refreshLastTurnOutcomeSeed(for: sessionID) }`（不阻塞首屏）。测试直接 `await store.refreshLastTurnOutcomeSeed(for: sid)` 断言结果（覆盖：历史失败非 blocked 显示 `isContinuable` true；`blocked` 不显示；重进会话本地残留旧 turnID 而 REST 返回新 turn 时 CAS 无并发干扰能正确覆盖为新 turnID；await 期间注入本地 WS `.turnOutcome` 更新时 CAS 拦截不覆盖）。
   - `.turnsRemoved` 分支补：若 `removeSet` 包含 `lastTurnOutcomeBySession[sessionID]?.turnID`（非 nil），移除 `lastTurnOutcomeBySession[sessionID]`（并在选中时触发一次 `Task` 调 `refreshLastTurnOutcomeSeed`）。
   - `40940` 兜底：已核实 store `:2306` 与 `KimiCommandRouter.swift:332` 已有 `40940` 处理，本批不重复改，只补一个回归测试确认 `:continue` 返回 `40940` 时显示友好提示且不卡死。

4. **未读纯服务端水位**：
   - `KimiBridgeClient.markViewed` 改为：
     ```swift
     let rootID = KimiScope.root(sessionID)
     let current = unreadStore.viewedMilliseconds(for: rootID) ?? 0
     unreadStore.markViewed(sessionID: rootID, atMillis: max(current, max(idle, 0)))
     ```
     不混 `Date()`。测试模拟时钟偏移时 `isUnread` 仅随服务端 `idle` 水位增长变化。

5. **子目录建会话 `workspace_id` 归属（桥接自组 body 同发 `workspace_id` 与 `workspace_root`，修正 reviewer #3）**：
   - 原因已核实：KimiKit `rest.createSession`（`KimiRESTClient+Sessions.swift:147-156`）在 `workspaceID` 非空且 `directory != ws.root` 时**只发 `workspace_id` 不发 `workspace_root`**，服务端 `workDir = requestedRoot?.value ?? workspace.root` 会直接成功建在根目录，不会触发 `40001`！
   - 因此 `createSessionInWorkspace` 改为**用 `rest.httpClient.envelope` 自组 body 发 `POST /api/v1/sessions`**（body 结构与 KimiKit `createSession` 完全对齐，仅 `workspace_root` 规则修正）：
     - 保留 `agentConfig` 构造（`model`、`thinking`（已用 `normalizedThinkingValue`）、`plan_mode`、`swarm_mode`）与 `tower_mode` 剥离、`plan_mode`/`swarm_mode` 转 JSON 布尔；
     - `workspaceID` 非空：`body["workspace_id"] = workspaceID` 且若 `directory` 非空 `body["workspace_root"] = directory`（当 `gates.canUseWorkspaceRoot`（≥2.8.0）为 true；否则用 `body["cwd"] = directory` 兼容 2.7）；`workspaceID` 为空且 `directory` 非空：保持原有逻辑调用 `rest.createSession(workspaceID: nil, ...)`（不动原有自动归组分支）。
     - `worktree != nil` 时保持调用原有 `rest.createSession(...)`（worktree 分支不动，`worktree` 校验 `canUseWorktree` 门保留）。
     - 非 worktree 分支自组 body：`title`（`nonBlank`）、`agent_config`（如上转换）、`workspace_id`（非空白）、`workspace_root: directory`（`canUseWorkspaceRoot` 时），用 `try JSONSerialization.data(withJSONObject: body)` 发 `rest.httpClient.envelope(KimiSession.self, "/api/v1/sessions", method: "POST", body: bodyData)`（超时用默认或 25s）。
     - 捕获 `KimiError` 当 `code == 40001` 且本次带了非空 `workspace_id` 时：去掉 `workspace_id` 保留 `workspace_root: directory` 用同样剩余字段重试一次（首次失败发生在服务端参数校验 return 之前，未建会话，安全）；第二次成功返回 `mapSession(created)`（并保持原方法的缓存/session 写回逻辑）。测试覆盖：子目录请求 body 同时含 `workspace_id` 与 `workspace_root: 子目录`；模拟首次回 `code:40001` 信封时第二次请求不含 `workspace_id` 而含 `workspace_root`，且共发出 2 次 `POST /api/v1/sessions`（wire 测试不统计内部 `workspaces()` 调用）。

---

## 6. 测试策略与验收标准

### 6.1 测试分层（全部先 RED 后 GREEN）

1. **Wire 编解码层（mock `URLSession` / URLProtocol 与 Kimi HTTP 拦截器）**：
   - 直接对 `RemoteClient`（OC）与 `KimiBridgeClient`（Kimi）断言发出的 HTTP method、path、query items、headers、JSON body 字典内容，以及真实响应 JSON 样例的解码结果。
   - OC 必测 wire 样本：`/api/mcp` 五种 `status` 对象（含 `failed`/`needs_auth` 的 `error`）；`/api/agent` `Build`/`build`/`hidden`/`subagent` 字段；`/api/session` 分页游标循环（含 >100 会话跨页去重）；`POST /prompt` 含非图片文件 `file://` uri 且 `text` 为原文不含 `Attached file:` 重复行、`delivery:"queue"` 响应 `{data:{id:"msg_1",delivery:"queue"}}` 解析为 `.queued`；`interrupt` query 无 `resume` 且 200 `{"interrupted":false}` 不抛错；`replyForm` global 带 `location[directory]` 且 `multiselect` 只填 custom 时 JSON body 为字符串数组、`external` 为布尔 `true`、`when` 不激活字段 key 不出现在 JSON 中；`/api/form` 响应外层 `location.directory` 存入 `RemoteFormRequest.locationDirectory`；**`ToolInputPayload` 遇到字符串 `input`（streaming 状态）正常解码为原字符串而不抛错，整页 `MessagesPayload` 不因 streaming 工具行解析失败**；普通 `session.tool.called` 产出原 `.tool` 且 `input` 非 nil，带非空 `metadata.toolCalls` 或 `metadata.files` 的工具事件产出唯一新 case `.richTool`（不出现第三个工具 case 名）。
   - Kimi 必测 wire 样本：`:takeover` 2.11.1 `{taken_over:true}` 与 2.12.0 `{taken_over:false,status:"declined",reason:"background_tasks",background_tasks:[...]}` 两种响应解码，且 `timeout` 参数传 25；`:activate` 带 `args` 走 `/skills/<name>:activate` 且 body 含 `args` 而无重复 `text`；`prompts:steer` 遇 `40402` 信封抛 `KimiError(code:40402)` 且 `prompt_ids` 已去重；`saveAgentsMD` 模拟版本 2.7 时不发请求直接报版本错；`:takeover` 请求 body 在 `>=2.12` 含 `"mode":"graceful"` 且 `<2.12` 不含 `mode`；`POST /api/v1/sessions` 子目录自组 body 同时含 `"workspace_id"` 与 `"workspace_root": directory`（且 `plan_mode` 已转布尔、`tower_mode` 已剥离），首次回 `40001` 信封时第二次 body 不含 `workspace_id` 但含 `workspace_root`（`POST /api/v1/sessions` 请求恰好 2 次）。
2. **纯函数层**：表单单遍 active 投影（A 改变使 B 变 inactive → B 从提交字典剔除 → 引用 B 的 C 也判 inactive、UI 隐藏 C 且提交字典不含 C；引用字段 nil 对 `neq` 为 false；数组包含匹配）、`external` 必填 `.boolean(true)`（包括非 required 字段）、OC 专用 wire 编码对 multiselect 输出数组且不改 `RemoteFormValue.encode`、`mergeOpenCodeMessages`（保留更早分页、清 revert 尾部幽灵、无时间戳旧缓存尾部被清，Kimi `mergeMessages` 输入输出与改动前完全一致）、`upsertDeliveredMessage` 双时序去重、`JSONValue` 序列化字符串、holder JSON 解析。
3. **Store 状态机层（Fake/Spy `RemoteAPI` 或 `KimiFeatureAPI`）**：
   - 目录三路独立容错（MCP 抛错时 `commands`/`agents` 仍赋值、`controlError` 非空且 UI 有重试入口）；`switchAgent` 传 `agent.id` 且 `selectableAgents` 过滤 subagent/hidden；运行中 `selectModel`/`selectVariant` 不被拦截。
   - `switchModel` 后 `sessions[index].model` 与 SSE `session.model.selected` 后的格式一致（`"providerID/\(catalogID)"`），且 `model.matches(...)` 对该串返回 true（模型按钮与思考档不失效）；`moreMenu` Agent 标签/勾选读 `currentSession`（切换 `store.sessions[index].agent` 后立即反映）。
   - SSE `permission.replied`（带 `requestID`）与 `delivery.changed`（带 `delivery`）正确驱动删卡/改 delivery；回掉 1/2 张权限卡后不提前清 attention；非选中 OC 会话在电脑端回掉最后一张卡时经 `pendingRequests` 快照防抖后从 `attentionSessionIDs` 移除（快照失败则保留），且不存在 bridge 的 `announcedPendingIDsByScope` 字典。
   - OC `session.retry.scheduled` 写入 `retryBySession` 并在 `textDelta` 后清除；`session.execution.failed` 收尾并在 `refresh()` 之后设置 `sendError`；`session.revert.committed` 触发保证对齐（含模拟第一次 `isLoadingDetail` 或 `detailRevision` 变化时重试成功清除幽灵，3 次有界不无限循环），`revert.staged`/`cleared` 不触发尾部清删；OC 子会话 `loadSubagentTranscript` 走 `mergeOpenCodeMessages` 清除幽灵。
   - `.richTool` 对已有或新建工具都能更新 `codeModeCalls`/`changedFiles`/`diff`，已有工具非空 `name` 不被后续无 `name` 事件覆盖为 `"工具"`。
   - Kimi `takeoverAndRetryOutbox`：`declined`/`timeout` 时 `attemptOutbox` 未发送（Fake prompt 次数 0）且 `sendError` 非空说明原因；`accepted` 时**立即重发（不先调 `reloadSession`、不先 `await refresh()`）**，且当重发因 `.post` 或不可绕过原因未实际发出且项仍在 outbox 时，`sendError` 被明确设为提示文案（不为 nil）；PUT 项在 reconcile `.inconclusive` 时允许按原 `prompt_id`+`contentData` 重发，`post` 项遇 `.inconclusive` 不盲发并报提示。
   - Kimi 批量 steer `40402` 时显示指定文案、inbox 保留、不自动重试。
   - Kimi 重连专用 `reconcileKimiAfterReconnect()`：即使 `mergedSession` 场景本地因 `touch` 有较大 `updatedAt`（手机时间快）且旧 `activity == "turn"`，对账后 REST 返回 `activity == "idle"` 的主会话也正确移出 `activeSessionIDs`、`activity == "background"` 进入 `backgroundSessionIDs`；即使 `loadDetail` 有在飞加载，`await reconcileKimiAfterReconnect()` 返回时 inbox/pending 已刷新完成；`startRemainingSessionPages` 模拟失败后 `sessionPagesTask` 被清回 nil；`isLiveReconnecting` 状态正确切换。
   - Kimi `:continue` 播种（CAS：`await` 期间本地收到新 outcome 不覆盖；`turns` 返回 `endReason:"blocked"` 的 failed turn 时 `isContinuable == false`；`turns` 拉取失败时返回 nil 不合成假 `failed`；重进会话本地旧 turnID 在无并发时能被更新的 REST 播种覆盖；`turnsRemoved` 移除对应 outcome）。
4. **UI 冒烟**：`.external` 卡出现「打开链接」与确认按钮；`RemoteKimiContextSheet` 显示工具定义分组与详情非空 JSON，且「加载更多」能翻第二页；工具详情展示 `codeModeCalls` 子步骤；`moreMenu` Agent 菜单选择后标签立即更新。

### 6.2 验证命令与完成定义（DoD）

- 每个子批次实现后运行：
  1. 项目 `Makefile` 指定的模拟器构建命令（新增 Swift 文件若 `project.yml` 按目录包含则按 Makefile 规则先重新生成工程）。
  2. 对应 `xcodebuild test` 跑新增/受影响测试类，全绿；每个子批次结束跑全量 `FeralTests`（开始前先在未改动基线跑一次或记录既有失败项，新增失败必须修复，不允许用「基线失败」掩盖回归）。

---

## 附录 A：Builder-check 10 条问题的裁决汇总（均为我的技术裁决，供审批时核对）

> 这 10 条全部属于「代码契约正确性」与「项目既有原则（电脑是真相源、Kimi 行为不变）」能确定的范畴，**没有留给用户拍板的开放取舍**。逐条落点如下：

1. **Kimi 重连对账**：不复用 `performRefresh`/`mergedSession`（因 `touch` 用本地 `Date()` 导致 `mergedSession` 保留旧 `activity`，且 `sessionPagesTask` 失败后卡非 nil、`loadDetail` 单飞早退不等在飞任务）。改为独立 `reconcileKimiAfterReconnect()`：直接拉服务端会话列表强制用 REST `activity` 更新主会话 active/background 集合并更新 `sessions` 字段（不动 `mergedSession`），对选中会话显式 `await` 完成 `messagesPage` 合并与 `refreshInbox`/`refreshPending`（不经过 `loadDetail` 早退）；子代理 scope active ID 不在此对账范围（由其自身 WS ended 维护）。顺带用 `defer` 修 `sessionPagesTask` 失败不清空的 bug。→ 已写入 B7 第 1 条。
2. **Takeover 后立即重发、不先 `reloadSession`/`refresh`**：2.11.1 `takeover` 仅 unlink 锁文件，`reloadSession` 会放锁并增大抢占窗口；改为 `accepted` 后立即在 `outboxCoordinator` 内执行手动重发（PUT 项允许原 `prompt_id`+`contentData` 跳过 `.inconclusive` 冲突对账重发，`.post` 项遇 `.inconclusive` 不盲发并明确提示）。重发后检查项是否仍在 outbox，在则把 `sendError` 置为具体失败/`lastError` 文案，绝不静默 `sendError = nil`。→ 已写入 B6 第 1 条。
3. **子目录建会话改桥接自发 body**：确认 KimiKit `createSession` 在子目录时丢弃 `workspace_root` 只发 `workspace_id`（服务端静默建到根目录，不触发 40001）。改为 Feral 桥接 `httpClient.envelope` 自组 body 同时带 `workspace_id` 与 `workspace_root: directory`（保留 `agent_config`/`title`/布尔转换/`tower_mode` 剥离，worktree 与非空白 workspaceID 为空分支保持原路径），非 worktree 遇 `40001` 去掉 `workspace_id` 重试一次。→ 已写入 B7 第 5 条。
4. **OC compaction 不删服务端消息行**：已核实上游只有 `RevertEvent.Committed` 删 `seq >= boundary.seq` 行，compaction 只插入/更新 compaction 行，`message.list` 不做压缩截断。按「电脑是真相源」原则，本批产品效果定为：**修复 revert commit 后手机幽灵消息残留 + 正常展示压缩卡状态/摘要，压缩后保留完整历史（与 `GET /message` 一致）**，不做客户端折叠压缩前历史（避免引入分页游标偏移问题）。→ 已修正非目标、4.4、B3 规则与测试口径。
5. **`when` 单遍 active-only 投影**：按 `form.fields` 顺序在累计的 `projectedValues`（只含已激活且有值的字段）上判断后续字段 active，UI 显隐、`activeFormFieldKeys`、提交清洗与 OC wire 编码全部共用同一投影结果，杜绝「B 已隐藏但残留旧值使 C 误判 active」和「提交带 inactive 值触发 400」。→ 已写入 B5 第 3 条。
6. **统一 Attention 职责，删除 B7 的 `announcedPendingIDsByScope`**：确认 bridge 同一帧会双发 `.interactionsChanged` 与 `.permissionAsked`/`.formCreated` 且 `performRefreshPending` 在有 pending 时会重插 attention，因此 `announced` 字典无净收益且与 reducer 生命周期不一致，**整条删除**。改为：`attentionSessionIDs` 语义统一为「当前存在未处理审批/提问」；事件到达先本地删卡/墓碑 + 本地已知卡为空则立即本地移除 attention（同步读内存 parent 映射，不发网络请求）+ `scheduleRefreshPending()`；对 OC 非选中会话增加 300ms 防抖的 `pendingRequests` 快照检查（带递增 seq 防旧结果覆盖，失败时保留 attention），覆盖电脑端在非选中会话回掉卡的情况。→ 已写入 B3 第 6 条。
7. **OC 权威合并限定 OC、覆盖 `loadSubagentTranscript`、处理 `loadDetail` 守卫竞态**：新建独立 `mergeOpenCodeMessages`，不动 Kimi 的 `mergeMessages` 分支和 `mergeSubagentSnapshot`（后者只被 Kimi `.snapshot` 调）；OC 接入 `mergeDetail` 与 `loadSubagentTranscript`（`:3616`）；仅 `revert.committed` 触发带 `detailRevision` 守卫有限重试（最多 3 次，遇在飞 `loadDetail` 等待 50ms 重试）的消息对齐，staged/cleared 不清尾部。→ 已写入 B3 第 7 条与 4.4。
8. **统一 `session.model` 字符串格式并修 `matches`、Agent 标签读 `currentSession`**：三处（REST `session(from:)`、`switchModel` 本地回写、SSE `sessionModelSelected`）统一 `providerID/\(catalogID)` 格式；`RemoteModelInfo.matches` 增加 `"providerID/\(catalogID)"` 分支；`RemoteSessionView` 的模型 ref/variant 与 Agent 标签/勾选统一读 `currentSession`（`store.sessions`），不依赖 private 的 `listRevision`。→ 已写入 B2 第 3、4 条。
9. **`:continue` 播种用 CAS 且不合成无 `endReason` 的 failed**：请求前快照 `before`，返回后仅当 `lastTurnOutcomeBySession[id] == before`（且仍选中、非 active）才写入；只从 `turns` 找到 `kind == "agent"`、`status == "ended"` 的 turn 播种真实 `outcome`/`endReason`，`failed && endReason == nil` 或拉取失败返回 `nil`，不用 `session.last_turn_outcome` 合成。→ 已写入 B7 第 3 条。
10. **B4 工具事件契约唯一化 + 防字符串 `input` 解码崩溃**：只新增唯一 case `.richTool(RemoteRichToolUpdate)`（删光 `toolMetadata` 字样）；普通工具走原 `.tool` 且 `input` 填 `p.input?.jsonText`；仅当 `metadata.toolCalls` 非空或 `metadata.files` 非空时走 `.richTool`（不靠 `p.name` 判断）；共用 `applyToolUpdate` 同时处理已存在和新建工具且 `name` 非 nil 才覆盖；SSE `Envelope.Payload.ToolMetadata` 补 `files` 与 `toolCalls`（本文件内自定义 Decodable 不引 private 类型）；`RemoteToolInputPayload` 自定义非抛出 `init` 兼容 `[String: JSONValue]` 与 `String`。→ 已写入 B3 第 7 条与 B4 第 2、3 条。
