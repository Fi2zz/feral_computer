# Kimi Code / OpenCode 本体源码挖掘（面向 Feral 远程接管）

- 日期：2026-12-31
- 对象：**agent / server 本体源码仓库**（区别于 12-22 已调研过的 `anomalyco/opencode-mobile` iOS 客户端）：
  - `MoonshotAI/kimi-code`（TypeScript 版 Kimi Code CLI / KAP / remote-control / desktop / vscode / TUI）
  - `anomalyco/opencode`（原 `sst/opencode`，OpenCode V2 server / protocol / schema / core / desktop / TUI）
- Feral 基线：`master` `31e1a00`（Computer-only），Kimi 协议包 `Fi2zz/KimiKit` 固定 `exactVersion: 0.1.0`（commit `36c247f`）。
- 用户本机已装版本：**OpenCode `v2.6.7`**、**Kimi Code `2.11.1`**。门控设计同时考虑用户电脑升级到更新版本。
- 核实方法：3 路并行只读源码研究（OC server/protocol 契约、Kimi KAP/WS/relay 契约、两端第一方 UI 工作流）+ 主会话亲自对精确 release commit 与 Feral/KimiKit Swift 源码逐条抽查。**本文所有版本门均按精确 release commit 源码树全树检索核实，不依赖 main 分支 back-sync `merge-base`，也不拿 Desktop `1.9.0` 外壳版本号当 `server_version`。** 子代理初稿中经抽查证伪的说法已在下文修正并注明。

---

## 0. 研究基线与上游不可绕过的物理约束

### 0.1 精确版本锚点（已实测 commit 树）

**Kimi Code（`MoonshotAI/kimi-code`）**
- HEAD：`82bb2eab`（2026-12-31，`apps/kimi-code/package.json` 版本 `2.12.0`）。
- 关键 tag commit 与目录结构陷阱：
  - `2.7.0` = `dc94b1ad`、`2.8.0` = `81a9bb8b`、`2.9.0` = `f85aaa96`、`2.10.0` = `f5ad0a31`、`2.10.1` = `3675e571`
  - `2.11.1` = `bb7aaadb`：**KAP Zod schema 位于 `packages/kap-server/src/protocol/`**（尚无 `packages/agent-core-v2/src/kap/protocol/` 目录）。
  - `2.12.0` = `e5169a94`：schema 已迁至 `packages/agent-core-v2/src/kap/protocol/`。
  - 教训：跨版本 `git grep` 必须搜全树或 `packages/kap-server/src` 路由路径，不能固定搜 `agent-core-v2/src/kap/protocol/` 下的符号名（初稿子代理因此误判 2.11.1 无 `:takeover`，见 M1 修正）。
- `server_version` 口径：CLI `kimi web`/`kimi rc` 取 CLI 版本；Desktop 内嵌 KAP 取 `KIMI_CORE_VERSION`（读 `apps/kimi-code/package.json`，**不是 Desktop `1.8/1.9` 外壳版本**）。`product` 为 `'kimi-code-cli'` 或 `'kimi-code-desktop'`（VS Code KAP 是 `'kimi-code-vscode'`，会被现有门控拒绝）。`kapVersion` 恒 `"1.0.0"`，不能用于特性门控。
- **HEAD-only 陷阱**：HEAD 与正式 `2.12.0` 同报 `server_version: "2.12.0"`。例如 `GET /worktrees` 的 `size_status`/`refresh=sizes`（`06f5f2b3d` 12-29）只在 HEAD，不在 2.12.0 tag（两 tag 全树 `size_status` 均为 0）。**凡 HEAD 后补特性必须按响应字段存在性探测，不能只门 `server_version >= 2.12.0`。**
- `meta.capabilities` 只发字面量 `true`（不支持则省略键，从不发 `false`）：
  - 2.7 起：`websocket`, `file_upload`, `fs_query`, `mcp`, `tasks`, `interactions_list`, `session_wait`
  - 2.8.0 起：`feedback`, `agent_close`, `session_continue`
  - 2.11.0 起：`prompt_submit_ack`（PUT 即时 admission ack）
  - **不在 `capabilities` 里的**：worktree、queue WS 帧、MCP entries、skills entries/开关、`:takeover`、`session_access`、`fs:diff` scope → 必须靠 `server_version` 或字段探测。

**OpenCode（`anomalyco/opencode`）**
- HEAD：`2b34d467`（2026-12-30，`packages/*/package.json` 版本 `2.7.0`）。
- 最新 release：`v2.7.0`（commit `12b55fa5d`，2026-12-29）；用户本机 `v2.6.7`（commit `6ad66a71a`，2026-12-22）。tag 已 fetch 验证。
- V2 HTTP 只有 `/api/...`（无 `/api` 前缀的旧 `/session`、`/event` REST 已不存在；`V1Migration` 是后台 SQLite 数据迁移，不是 HTTP 兼容层）。`GET /openapi.json` 可用，但 `info.version` 硬编码 `"0.0.1"` 不能当版本门；版本看 `GET /api/info` 的 `version`。
- 路由总量：OpenAPI 219 个 operation（非 experimental `/api` **115** 个、`/api/experimental/...` **103** 个、`GET /auth/connect/{code}` **1** 个）。
- 已用 tag `v2.6.7` / `v2.7.0` OpenAPI 实测的版本分界：
  - `revert/stage`、`revert`、`revert/commit`、`compact`、`command`、`session.background`、`session.generate`（仅 `prompt`）、`inbox.update`（PATCH）、`fork.before`、`prompt.skills/agents/resume`、`worktree`、`vcs/*`、`permission/saved`、`skill.list`、`location/reload`、`session.wait`、`!shell`（`/session/:id/shell`）：**`v2.4.4`（12-03）已存在**，v2.6.7 全部具备。路径在非 `/experimental` 稳定段（即便描述文字含 "Experimental"）。
  - `context/usage` 与 `context/raw`：≥ **`v2.4.6`**（`e1ab2c8e9` 12-08）。
  - `session.tool.durable` 事件：≥ **`v2.4.5`**（`c46c0624b` 12-03，内部接管标记，UI 可忽略）。
  - `job.cancel` 的 `quiet` query、SSE gzip：≥ **`v2.6.4`**（12-17 / 12-18）。
  - `session.generate` 的 `files/skills` 参数、`session.asset`、`generate/transcription`、`generate/speech`：≥ **`v2.6.0`**。
  - **`/api/experimental/session/:id/side`（持久 `/btw` side threads）：仅 ≥ `v2.7.0`**（`7fafc0bef` 12-28；已在 `v2.6.7` tag 确认 0 匹配、`v2.7.0` tag 确认存在）。HTTP handler 本身**不检查 `side_threads` flag**，只门 `serverInfo.version >= 2.7.0` + 404 容错即可（`side_threads` flag 只决定官方桌面/TUI 是否显示入口）。
  - `full_codemode` 默认开启：**不在 `v2.7.0` 正式版**（`v2.7.0` tag `flag.ts` 无 `defaultOn`，描述还是 `"Enable the full Code Mode work in progress."`）。**HEAD `2b34d467`（12-30，未发正式版）才设 `defaultOn = ["full_codemode"]` 并加模型族 allowlist**。local/dev build 一向默认开。→ 属于即将到来的升级地雷，现在按自适应渲染提前防黑盒最划算。

### 0.2 Kimi 官方 relay 与 WS 的硬约束（决定哪些接口能在手机上做）

- 官方托管 relay 服务端代码**不在开源仓库**。以下结论来自电脑端隧道客户端源码 `packages/remote-control/src/remote-control.ts`，边缘转发规则需真机实测。
- **30 秒本地 HTTP 超时**：`HTTP_REQUEST_TIMEOUT_MS = 30_000`（`remote-control.ts:74`、`:1220-1253`）。超时后隧道直接 `request.destroy()` 本地连接，**服务端任务往往仍在继续跑**：
  - `:wait` 上限 60s → 客户端最多 clamp 到 10–15s（KimiKit 现状安全）。
  - 2.11.0+ legacy `POST /prompts` 与 `POST /steer`：走 `waitForLegacyPromptStatus`，等到模型 step 开始 / steer 注入 / turn 结束才响应 → 长 Bash、慢 hook、重试退避时极易超 30s，**出现“看似失败实际已执行”**。主线 PUT 在 2.11.0+ 走 `projectSubmissionAck` 立即返回（无 `turn_id`），安全。
  - 2.10.1–2.10.2 的 PUT：仍 `waitPrompt('launched-or-completed')` 阻塞（带 `turn_id`）→ 客户端超时后必须先对账再允许重发。
  - MCP `entries:test`（`npx` 冷启动可能 >25s）：HTTP 断开触发服务端 `withClientDisconnectSignal` **取消探测并杀掉子进程** → 测试超时设 22–25s 并明确告知。
  - MCP `auth:complete`：默认等 15 分钟，且断开 `finally` 删除 flow（不能分次短轮询复用同一 `flow_id`）→ **relay 上无法做 MCP OAuth `complete` 闭环**。
  - 大会话 `:export`：Feral 设 `timeout: 55` 在官方 relay 下无效（30s 即断），UI 应提示大会话走直连/局域网导出。
- 字节/header 契约：请求上限 104 MiB；单帧响应阈值 10 MiB（超过自动按 5 MiB `response_chunk` 分块，不是 10 MiB 硬截断）；总驻留缓冲 208 MiB（超出回 **HTTP 503 空体**）。隧道剥 `Authorization`/`Cookie`/`Origin`/`Host`/`Accept-Encoding` 注入本地 token 与 `x-kimi-access-channel: rc`，`isRemoteControlApiRequestPath` 跳过 HTML/JS 改写，JSON/ZIP/Range/ETag 原样透传。
- **无 WoL 远程唤醒**：电脑休眠/断网/退出 `kimi rc` 即离线，靠电脑端隧道 1s→30s 退避自动重连。`code-rc.kimi.com`（大陆）/ `code-rc.kimi.ai`（全球）Feral 配对已选对。
- **KAP WS 无 replay/cursor**：
  - `subscribe` 参数只有 `{type, request_id, session_id, agent_ids?}`，没有 `last_event_id`。
  - 每次 `subscribe` 后服务端发 `task.list` + agent/context/goal/todo/queue 快照 + 最新 **10** 个 turn 的 `turns` 帧 + 重发所有 pending `interaction`（`CONVERSATION_PAGE_TURNS = 10`）。
  - `subscribe` 的 `agent_ids` 是**增量并集**（不替换已有订阅）；`notice` 帧**不重放**；全局 `session` 列表变化帧只在变化时推给当时在线的连接，**重连后不补快照** → 重连后必须自己拉 REST `GET /sessions` 对账。
  - 心跳：服务端每 10s 发 JSON `ping`，20s 无客户端帧 `close(1001)`（KimiKit 已回 `pong`，25s stale 断线阈值匹配）。
- KAP 业务信封与错误：
  - 很多业务错误是 **HTTP 200 + `{code: 非0}`**（如 `41307` 请求体过大、`40001` 参数校验、interaction 过期码等）；`KimiClient`/`KimiKit` 必须始终校验信封 `code`。
  - 幂等账本 `beginPromptAttempt` 是**进程内存 Map**（每 session LRU 256 条 settled）：同 `prompt_id` 同 canonical `{route, body}` hash 重放原结果；不同 body 报 `40927`。**PUT body 与 legacy POST body 结构不同（legacy 多内嵌 `prompt_id`），在途 outbox 重试绝不能在 PUT/POST 间切换。** 服务重启/超 256 条后内存账本失效，不能当永久幂等承诺。
- 路径冒号：源码 `defineRoute` 里的 `'/sessions::archive'`、`'/mcp/entries::set-enabled'` 经 Fastify 解析后**真实 wire 路径全是单冒号**（如 `POST /api/v1/sessions:archive`、`POST .../prompts:steer`）。KimiKit 用单冒号是对的。

### 0.3 OpenCode `/api/event` SSE 硬约束

- 首帧 `server.connected`（`data.stream` 是 space 订阅用的），之后单行 `data: {JSON}\n\n`，每 **15s** 发 `: heartbeat\n\n` 注释（Feral `activity.note()` 在 `data:` 判断之前执行，看门狗 45s，心跳刷新正常）。
- **易失流、无 `Last-Event-ID`、溢出 4096 队列即断流**。断线窗口事件丢失，靠重连全量 REST 补偿（Feral 重连补偿骨架已在）。
- v2.6.4 起支持 gzip（显式 `Accept-Encoding: gzip` 且 q>0 才启用，`Z_SYNC_FLUSH`）。建议 Feral SSE 请求显式 `Accept-Encoding: identity`（服务端保留纯文本流）或改 `\n\n` 事件块解析，消除代理/解压缓冲不确定性；识别 `event: effect/http-api/stream/failure` 主动重连。
- durable 事件可按 session 从 `GET /api/experimental/session/:id/log?after=<seq>&follow=true` 补放（只含该 session aggregate），一般重连全量 REST 已够。
- 公共 `/api/event` **不存在** `session.message.created/updated`；`session.message.content.updated` 是 replay-only 不在公共 manifest；`session.status` 与 `session.idle` 在 core TS **无发布点**（`session.idle` 已 deprecated）→ 忙闲只用 `session.execution.*` + `/api/session/active`，重试用 `session.retry.scheduled`。
- `tui.*`（`tui.prompt.append` / `tui.command.execute` / `tui.session.select` 等）是给本机 TUI 的指令，**手机必须继续忽略**（Feral 当前忽略，保持）。
- 不要发送 `X-OpenCode-Capabilities: experimental-media-uri`（会把内联 base64 图片换成 `media:` 引用，Feral 未实现 `media:` 下载）。

---

## 1. P0-A：OpenCode 现存 Bug 与契约地雷（在 v2.6.7 / 当前 HEAD 均发生）

> 以下行号相对上游 `packages/` 或 Feral 仓库根。均已由主会话或两路独立报告交叉核实。

### OC-B1. `MCPPayload.status` 类型错配 + `try await` 元组级联，拖死 OC 命令与 Agent 目录【P0，小】
- 上游：`GET /api/mcp` 返回 `Mcp.Server`，`status` 是对象 `{status: "connected"|"pending"|"disabled"}` 或 `{status:"failed"|"needs_auth", error: string}`（`schema/src/mcp.ts:80-99,122`）。v2.4.4 起即如此。
- Feral：`MCPPayload.status: String?`（`Feral/Core/Remote/RemoteClient.swift:1350-1352`，已抽查确认）→ `decodeIfPresent(String)` 遇对象抛 `typeMismatch`。
- `refreshCommandCatalog`（`RemoteMonitorStore.swift:1377-1396`，已抽查）把 `commands`、`agents`、`mcpServers` 放进同一个 `try await (...)`，全部成功后才赋值 → MCP 一炸，`self.commands` 与 `self.agents` 永远保持 `[]`。`controlError` 只在无实例化的死视图 `RemoteFilesView.swift:68` 显示，静默失败。
- 另：`commands`/`agents`/`mcpServers`/`setMCPConnected` 都不传 `location[directory]`（`RemoteClient.swift:428,452,483,487-493`），落到 server `process.cwd()`，拿不到当前项目的命令/agent/MCP；`setMCPConnected` 用 `.urlPathAllowed` 编码 path 段不转义 `/`。
- 修法：`MCPStatusPayload` 解 `{status, error}`；三路各自独立 `do/catch` 容错赋值；全部补 `directory`（取当前会话 `directory`）传 `location[directory]`；`setMCPConnected` 对含 `/` 的名称显式报错防路径层级错乱；订阅 `mcp.status.changed` / `command.updated` / `agent.updated` 失效刷新；把 `controlError` 在 `moreMenu` 控制目录区可见化并提供重试入口。

### OC-B2. Agent 与模型切换发错 ID + 人为禁运行中切换 + 不监听跨端 selected 事件【P0，小】
- Agent：
  - 上游 `Agent.Info` 有 `id`（`"build"`/`"plan"`）、`name`（显示名 `"Build"`/`"Plan"`）、`mode: "subagent"|"primary"|"all"`、`hidden: Bool`（`schema/src/agent.ts:23-41`、`core/src/plugin/agent.ts:55-110`）。
  - Feral `AgentPayload` 只解 `name/description`，`RemoteAgentInfo.id` 用 `name`，`store.switchAgent` 发 `agent.name`（`RemoteMonitorStore.swift:1504`，已抽查）。
  - 服务端 `POST /api/session/:id/agent` **不校验存在性直接写库**（`core/src/session/session.ts:109-119`），下一轮 `agents.select` 抛 `AgentNotFoundError`（`core/src/session/context.ts:207-210`）。L1 修好后若不同时修这个，用户一切 `"Build"` 会话下一轮就炸。
  - 过滤规则（官方 TUI `tui/src/context/local.tsx:88-90`）：`!hidden && mode != "subagent"`。
  - **OpenCode 没有 `ExitPlanMode` / `plan_review` 审批**：Plan 模式就是 `plan` agent（`plugin/plan.ts:16-38`：edit deny、`~/.opencode/plan/*` allow、提示用户切 agent）。进出 Plan 就是 `/agent` 切 `"plan"` ↔ `"build"`。`PlanReviewCard` 只属于 Kimi。
  - 当前 UI 只在 `moreMenu` 只读显示 `session.agent`（`RemoteSessionView.swift:1245-1247`），无 `switchAgent` 调用方 → 接线时用 `id` 做值、`name` 做标题，并把 Plan/Build 切换放到显眼位置，且读 `currentSession?.agent` 保证 `@Observable` 刷新。
- Model：
  - 上游 `Model.Ref` 匹配按 `model.id === ref.id`（`Model.Info.id` 是目录键，`modelID` 是 provider API 覆盖名，`core/src/session/runner/model.ts:106-109`、`core/src/model.ts:197,205`）。
  - Feral `RemoteClient.switchModel` 发 `id: model.modelID`（`RemoteClient.swift:467`，已抽查），而 `RemoteModelInfo.catalogID` 注释已写明「目录键；消息里的 model ref 用的是它」（`RemoteModels.swift:435-436`，已抽查）。改为 `model.catalogID ?? model.modelID`。
  - `session.model` 统一格式为 `"providerID/\(catalogID)"`（与 REST `session(from:)` 的 `ModelRefPayload.display` 一致），并补 `RemoteModelInfo.matches` 支持 `"providerID/\(catalogID)"`，避免切换后模型按钮/思考档失效。
  - 上游切模型/agent 是 **“from its next model call on”**（`session.ts:121-135`），不拒绝 busy。Feral `selectModel`/`selectVariant` 运行中硬拦截 toast「请先停止当前会话」（`RemoteSessionView.swift:946-948,965-968`）→ 去掉拦截，提示「将从下一次模型调用起生效」。
  - 补 SSE：`session.model.selected {sessionID, model:{id,providerID,variant?}}`、`session.agent.selected {sessionID, agent}`（`schema/src/session-event.ts:60-78`），实时同步会话模型/agent 标签与选择器。
  - 模型目录 `GET /api/model` 可能早于插件初始化完成返回空（group 描述明示），空目录不要永久缓存，重试；`model.updated` 事件触发刷新（store `scheduleModelsRefresh` 已支持 OC）。

### OC-B3. `interrupt` 硬编码 `resume=true`：点停止可能立刻恢复执行【P0，小】
- 上游：`POST /api/session/:id/interrupt?resume=<boolStr>` 返回**裸 JSON** `{interrupted: Bool}`（`server/src/handlers/session.ts:746-750`）。
  - `resume=true`：若存在 control 边界（待消费 steer、手动 compaction、move），打断后**立即 ring doorbell 启动后继执行**（`core/src/session/execution.ts:359-378`）。官方 `interrupt`（停止）不传 `resume`，`stop`（打断并继续处理 steer）才传 `resume=true`（`desktop/crates/opencode-kit/src/client.rs:605-615`）。revert 前置停止也是不传 `resume` 再 `/wait`（`tui/src/routes/session/index.tsx:1505-1508`）。
- Feral：`RemoteClient.interrupt` 无条件 `resume=true`（`RemoteClient.swift:809-815`），忽略 `{interrupted}` 返回值。
- 修法：默认不传 `resume`（或 `resume=false`）；steer 语义需要时才显式传 `true`；解析 `{interrupted}`。注意 `session.execution.interrupted` 的 `reason` 实际只有 `"user"`/`"shutdown"`。

### OC-B4. SSE 字段读错、Inbox 映射不一致与投递落库不补拉【P0，小中】
- `permission.replied`：上游 `data: {sessionID, requestID, reply}`（`schema/src/permission.ts:46-53`），Feral 读 `payload?.id`（`RemoteEvent.swift:168`）→ 恒 nil（已抽查）。
- `session.inbox.delivery.changed`：上游 `data: {sessionID, inboxID, delivery}`（`schema/src/session-event.ts:237-243`），Feral 读 `payload?.item?.delivery`（`RemoteEvent.swift:195`）→ 恒 nil 返回 `.ignored`（已抽查）。
- `session.inbox.enqueued`：`item` 是 `{type, payload, delivery}`（**无 `id`**，Feral `item.id ?? inboxID` 兜底对了），`type` 有 4 种：`user`/`synthetic`/`compaction`（`payload:{}` 无 text）/`move`（`payload:{location, projectID...}` 无 text）。Feral SSE 塞空文本普通行，REST `inboxItem` 却只收 `user/synthetic` 过滤掉 compaction/move（`RemoteClient.swift:1211-1215`）→ 统一映射或统一显式标注（如「压缩历史」「迁移目录」）。
- `session.inbox.delivered`：上游投递落库的 user message **`id == inboxID`**（`core/src/session/projector.ts:1163-1171`）。Feral 只从 `inbox` 删行（`RemoteMonitorStore.swift:4125-4128`）不拉新消息，电脑端发来的 steer 要等整轮结束 refresh 才出现在正文 → 投递时用 `GET /message/:inboxID`（已有 `message(server:sessionID:messageID:)`）幂等插入。
- `POST /prompt` 响应是 `{data: SessionInbox.User}`（`{id, ..., delivery}`，**没有 `status` 字段**），Feral `promptReceipt` 找 `status` 恒 nil 写死 `.running`（`RemoteClient.swift:798-806`），导致 queue 发送若遇 SSE 时序边缘本地 inbox 不及时显示。改为从 `data` 构造 receipt（`promptID = data.id`，按请求 `delivery` 置 queued/running）。

### OC-B5. 提问 / MCP Elicitation 表单多处必卡死或 400【P0，中】
- **global 表单丢 Location（必 404）**：MCP elicitation 临时用 `sessionID = "global"`（`core/src/mcp/index.ts:846,877`），`formLocationLayer` 靠 `location[directory]` query 或 `x-opencode-directory` header 找表单缓存（`server/src/middleware/form-location.ts:27-35`、`server/src/location.ts:73-85`）。Feral `replyForm`/`cancelForm`（`RemoteClient.swift:858-873`）不带 location，非 server cwd 目录必 404 `FormNotFoundError`。
  - Location 来源：`form.created` SSE **顶层信封 `location.directory`**（Feral `Envelope` 未解 `location`）或 `GET /api/form` 响应顶层 `location.directory`（`form.list` 是 `{location, data:[...]}`，`Form.Info` 本身不含 location）。
  - 做法：`RemoteFormRequest` 存 `locationDirectory`（来自 `GET /api/form` 外层 `location.directory` 或请求目录）；global reply/cancel 传 `location[directory]` query（`URLComponents.queryItems` 编码一次）或 `x-opencode-directory` header（值需 `encodeURIComponent` 编码一次）。
- **已处理/失效错误码判定错**：Feral `expiredInteraction` 只认 409/410（`RemoteMonitorStore.swift:5700-5705`）。上游 12-28 `26d46dfbf` 起权限先 claim 再发布，重复回复/桌面已处理返回 **404 `PermissionNotFoundError`**；表单重复回复 **409 `FormAlreadySettledError`**、被清理/不存在 **404 `FormNotFoundError`**。在 `replyPermission`/`replyForm`/`cancelForm` 三处局部识别 OC 404 为失效：先本地删卡+记墓碑，再刷新并提示「已在别处处理或已过期。」。
- **字段契约缺失**（`FormFieldPayload` 在 `RemoteClient.swift:1555-1569`，UI 在 `RemoteRequestCards.swift` / `RemoteRequestPresentation.swift`）：
  - `metadata.message`：MCP elicitation 把真正的请求说明放在 `form.metadata.message`（`core/src/mcp/index.ts:843`），Feral 不展示 → 补上（保留现有 `[String: StringOrNumber]` 也能取字符串 `message`）。
  - `external` 字段：`{key, type:"external", url, title?, description?}`（无 `required`）。服务端要求值严格为布尔 `true`（`core/src/form.ts:251-254`）。Feral 只画静态文案「这一步需要在电脑上完成。」且不写 `answers[key]`，而提交校验要求 `answers[key] != nil` → **提交按钮永远禁用，必卡死**。
    - 修法：解 `url`；渲染「打开链接 / 复制链接」+「我已完成（确认）」按钮（点击写 `.boolean(true)`），提示部分 OAuth 在电脑完成后服务端会自动 reply。注意若授权 URL 回跳 `127.0.0.1`（电脑回环），手机 Safari 打开最后一步会跳手机自身 `127.0.0.1` → 文案提示「若最后跳 127.0.0.1 请在电脑浏览器完成，或复制链接到电脑打开」。
  - `when` 条件与 `hidden`：schema 有 `when?: [{key, op:"eq"|"neq", value}]` 与 `hidden?`。条件不满足时字段 inactive：inactive 不校验 required，**但 answer 带了它的值就报 `Form field is not active`**（`core/src/form.ts:256-283`）。`when` 只能引用更早字段，客户端按 `form.fields` 顺序做单遍 active-only 投影（只把 active 且有值的字段写入投影字典）即可与上游级联语义完全一致。UI 按投影过滤渲染，`formSubmissionAnswers` 与 OC wire encoder 基于投影剔除 inactive 字段。
  - 多选 custom 只填「其他」：Feral 在 `ids.isEmpty` 时把值编成裸字符串（`RemoteModels.swift:1238-1247`），多选字段要求 `[String]` → `RemoteClient` 内 OC 专用 wire 编码器对 `multiselect` 始终编码数组（`[other]`）。
  - `hidden` 字段：UI 不渲染 `hidden == true` 的字段（保留其 `defaultValue` 供提交使用）。

### OC-B6. 权限卡信息不全与 Deny 语义文案【P1，小】
- 上游 `Permission.Request` 含 `message`（人类可读说明）、`metadata`（MCP 参数摘要在 `metadata.input`，`core/src/tool/mcp.ts:106-111`）、`source: {type:"tool", messageID, id}`（`schema/src/permission.ts:20-42`）。Feral `PermissionPayload` 只取 `metadata.files` 第一个 patch 当 diff，丢失 `message`/`input`/`source` → 补展示 `message`（`detailMessage`）与 `metadata.input`（填 `originalToolInput`）。
- Deny 真实语义（12-30 `35d00b0cd` 之后已修复跨批误拒）：
  - `decision:"reject"` **不带 `message`** → `DeclinedError` → 本轮干净结束，并拒绝同一 assistant `messageID` 的其它待批权限。
  - **带非空 `message`** → `CorrectedError({feedback})` → 变成失败工具结果交还模型，**模型会带着你的替代指令继续本轮**。
  - UI 文案可对应区分「拒绝并结束本轮」与「拒绝并告诉助手怎么改（继续本轮）」，与用户对 Deny 附言的心智一致。

### OC-B7. 转录丢 3/11 种重要消息、错误/重试不可见、revert 后幽灵尾部消息【P0/P1，中】
- 消息类型：上游 `Session.Message` 共 **11 种** `type`（`protocol/src/groups/message.ts:8-20,44-56`）。Feral `message(from:)` 只处理 `user/assistant/shell`，其余 `return nil`（`RemoteClient.swift:1089-1188`）。
  - `compaction`：带 `status: running|completed|failed`、`reason: auto|manual`、`summary`、`error` → **服务端并不删除历史行，只插入/更新压缩行**（`message-updater.ts:432-468`），因此映射为 `kindHint: "compaction"` 的 `CompactionCardView` 卡片展示状态与摘要即可，历史消息与服务端保持一致全量展示。
  - `synthetic`：后台子代理完成通知、转后台提示等（带 `text`、`description?`）→ 用 `role: .system` 展示（项目已有 `.system` 渲染分支）。
  - `skill`：技能激活（`name`、`text`）→ `role: .assistant` + `skillBadge` 展示。
  - `idle` 与 `*-switched`、`system`：内部元消息，返回 nil 不显示。
- 错误与重试：assistant `error` 一律拼成 `"工具失败：\(error)"`（`RemoteClient.swift:1159-1162`）→ 用真实 `error.type`/`message` 并设 `status: .failed(errText)`；`session.execution.failed` 的 `data.error` 当前被合并进裸 `.executionEnded` 丢弃 → 新增 `.executionFailed(sessionID:message:)` 保留并在选中会话展示。
  - `session.retry.scheduled`（durable，`schema/src/session-event.ts:600-610`，`data: {sessionID, assistantMessageID, attempt, at, error}`）：Feral `retryBySession` 只有 Kimi 写入 → 映射为现有 `.turnRetryUpdated` case 写入 `retryBySession`（现有清除逻辑会在 text/tool/execution 终态时清除），显示「模型请求失败，第 N 次重试中」。
- 工具输入兼容：`ToolStateStreaming.input` 在上游是 **String**（`session-message.ts:138`），而 `ToolInputPayload` 是 struct 合成解码，遇到字符串会抛错导致**整页 `message.list` 解析失败** → 自定义非抛出 `init(from:)` 同时支持 `[String: JSONValue]` 与 `String`。
- 尾部消息合并与 revert 同步：
  - `Session.Info` 有 `revert` 字段；revert 事件里只有 **`session.revert.committed`** 真正删除 DB 行（`projector.ts:1207`），`staged`/`cleared` 不删行。因此只对 `revert.committed` 触发消息强对齐（staged/cleared 不触发尾部清删刷新）。
  - 覆盖点：`mergeDetail`（OC）与 `loadSubagentTranscript`（`RemoteMonitorStore.swift:3616`）使用 OC 专用合并函数 `mergeOpenCodeMessages`（不动 Kimi 的 `mergeMessages` 分支，也不改 Kimi 专用的 `mergeSubagentSnapshot`）；主会话 revert 对齐提供带 `detailRevision` 有限重试的专用路径，保证 `revert.committed` 后幽灵尾部一定被清掉。
- 会话列表分页缺口：`GET /api/session` 返回 `{data, cursor:{next?}}`，Feral `SessionsPayload` 不解 `cursor`、`fetchSessions` 固定 `limit=50` → 超过 50 个根会话看不到更早的，在 client 内循环游标拉全（10 页安全阀）。

### OC-B8. `full_codemode` 推进使 `execute` 成为黑盒（下一版 OC 默认开）【P0 预防，中】
- 上游现状：`v2.7.0` 正式版默认关；HEAD `2b34d467`（12-30）设 `defaultOn = ["full_codemode"]` 且对模型族 allowlist（claude / gpt 新代 / kimi k3+ / glm-5+ / deepseek 新版 / minimax m3+ 等，`core/src/flag/resolve.ts:80-139`）默认开，配置支持 `boolean | Record<string, boolean>`。
- 工具可见性：开启后 `edit, patch, read, shell, websearch, write` 收进 Code Mode；`subagent, question, skill` 声明 `codemode: false` **仍是顶层直接工具**（子代理卡安全）。`webfetch` 独立工具在 `v2.7.0` 已删除改走 Code Mode `fetch()`。
- 契约：外层只有一个 `execute` 工具调用；内部调用聚成 `ExecuteCall[]`（`core/src/codemode/tool.ts:71-77,1269-1285`）：
  - 键名是 **`tool`**（不是 `name`）：`{tool: string, status: "running"|"completed"|"error"|"interrupted", input?: object, metadata?: object}`（含 `fetch` / `agent` / `agent.start` 等特殊行）。
  - 运行中通过外层 `execute` call id 的 `session.tool.progress` 下发 `metadata = {toolCalls: [...], files?: FileDiff.Info[]}`（约 100ms 节流，live 替换语义，`schema/src/session-event.ts:550-557`）；REST `message.list` 对 running 工具也会叠加 `LiveToolMetadata`。
  - 结束时 `session.tool.success` 的 `metadata = {toolCalls, error?: true, files?: FileDiff.Info[]}`，`content` 除 `text` 外还有 `{type:"file", uri:"data:...", mime, name?}`。
- Feral 缺口：不解析 `metadata.toolCalls` / `metadata.files` / `input`，长 `execute` 运行期间完全看不到在改哪些文件、跑什么命令；结束后只显示截断文本和第一个文件 patch。
- 修法：**按 `metadata.toolCalls` / `metadata.files` 是否存在自适应渲染**（不要用 `GET /api/experimental/flag` 的全局 `full_codemode` 布尔判断具体会话，它不分模型 allowlist）；`toolCalls` 渲染子步骤行（`tool` + `input` 关键参数摘要 + `status`），`metadata.files` 合并进工具 `files`/`changedFiles` 刷新。

### OC-B9. 网络层杂项加固【P1/P2，小】
- SSE：显式 `Accept-Encoding: identity`（推荐，零解析改动）。
- 反代子路径：`makeRequest` 在 `components.path` 前保留 `server.url` 原有 path 前缀。
- 错误消息：Effect `TaggedError` 常把文案放在 `body.data.message`（如 `WorktreeError`：`protocol/src/groups/worktree.ts:9-20`），Feral `serverMessage` 只看 `error.message` 和顶层 `message`（`RemoteClient.swift:1039-1051`）→ 补 `data.message` 并在 `RemoteError` 保存 `_tag` 为 `tag`。

---

## 2. P0-B：Kimi Code 现存 Bug 与契约地雷（KimiKit 0.1.0 + Feral 当前代码）

### K-M1（修正版）`:takeover` 的 2.11.1 与 2.12.0 双契约、KimiKit 丢响应导致 2.12.0 拒绝后盲重发【P0，小中】
> **主会话对精确 commit 全树抽查后的修正结论**（推翻子代理初稿「2.11.1 调 `:takeover` 必返 40001」的说法）：
- **2.11.1（`bb7aaadb`）确实存在 `:takeover`**：`packages/kap-server/src/routes/sessions.ts:673` `takeover: { handle: takeoverSessionAction }`、`:1181-1191` 实现为同步调用 `ISessionLockService.takeover(id)`（底层仅 `evict` 删锁文件 `fs.unlinkSync(lockPath)`，本进程 acquire 在紧接的 prompt 提交时才发生，见 `sessionLockService.ts:100-109`），成功信封 `data = {"taken_over": true}`（`z.literal(true)`，`packages/kap-server/src/protocol/rest-session.ts:495-498`）。所以 Feral 现在在你本机 2.11.1 上点「接管并重发」**确实抢到了锁**（但需要注意接管后若插入 `reloadSession` 会释放/重开会话扩大空窗，故本批改为接管后立即重发、重发后再刷新）。
- **2.12.0（`e5169a94`）把同名路由升级为协作式协商接管**：`takeoverSessionRequestSchema` body `{ mode?: "graceful"|"kill_background"|"cancel", request_id?: string }`（默认 `graceful`），响应 `data`：
  `{ taken_over: Bool, status: "accepted"|"already_writable"|"declined"|"timeout"|"cancelled", reason?: "busy"|"background_tasks"|"compacting"|"awaiting_interaction"|"flush_failed"|"quiescence_timeout", background_tasks?: [...], holder?: {...} }`
  （`packages/agent-core-v2/src/kap/protocol/rest-session.ts:496-532`）。**`declined` / `timeout` 时 `taken_over == false` 但 HTTP 200 且信封 `code == 0`。** 协商最坏超时约 15s，低于 relay 30s。
- **2.12.0+ 新增只读状态**：session `session_access?: { writable: Bool, holder?: {...} }` 与 WS 全局平铺帧 `type: "event.session.access_changed"`。两者在 **2.11.1 全树 0 匹配（已实测确认）**，必须 `server_version >= 2.12.0` 门控（本批不做只读横幅 UI，只把 `:takeover` 调用改对）。
- Feral/KimiKit 真实缺口：
  - KimiKit `takeoverSession` 用 `KimiEmptyResponse` 解码（`init(from:) throws {}` **永远成功并丢弃全部字段**）且发空 `{}` → 2.12.0 上 `declined`/`timeout` 也被当成功。
  - Feral `takeoverAndRetryOutbox`（`RemoteMonitorStore.swift:2323-2335`）无条件 `await retryOutbox(id)` → 2.12.0 上即使对方拒绝接管也会盲重发，再次撞 40931。且 `retryOutbox` 内部 `attemptOutbox` 前置 `reconcileIfDelivered` 若返回 `.inconclusive`，对 `.conflict` 项会静默 `return nil` 不重发，却可能把 `sendError` 清成 nil（用户看到“没报错但也没发出去”）。
  - 40931 错误 `details.holder`（`details` 内 camelCase：`clientDisplayName` / `clientIdentity` / `pid`）未解析展示；`KimiError` 与 `RemoteError` 均已有 `detailsJSON` 字段可直接解析。

### K-M2. WS 无 replay、断线被吞且重连不做 REST 对账 → 会话「运行中」卡死与假绿态【P0，小中】
- 上游机制（已核实）：`subscribe` 无 cursor/replay；重连只补当前订阅 agent 的快照/最近 10 turn/pending interaction/task.list，**不补全局 `session` 列表快照、不补 `notice`**；非订阅期间错过的 `turn.ended` 只能靠 REST 对账。
- Feral/KimiKit：
  - `KimiBridgeLive.consume`（`Feral/Core/Remote/Kimi/KimiBridgeLive.swift:463-466`）对 `.reconnecting/.disconnected` 只置内部 `isConnected = false`，不通知 store，store `phase` 一直 `.connected`。
  - `KimiLiveClient` 重连后只自动重订阅与重发 `task.watch`，store 的 `.connected` 只 `focusSession`（同 session 时早退），不做 REST 对账 → `activeSessionIDs` 保留断线窗口内已结束的主会话（`activity` 残留 `"turn"`）。
  - 现有 `performRefresh` 也不能直接当成可靠对账用（见设计 §B7 裁决）：
    - `mergeAdditionalSessions` 走 `mergedSession`，当本地 `updatedAt`（被 `touch` 写成手机 `Date()`）大于服务端 `incoming.updatedAt` 时保留旧 `activity == "turn"`；
    - `sessionPagesTask` 在剩余页拉取失败时未执行到末尾 `sessionPagesTask = nil` 就提前 `return`，导致永久非 nil、后续不再补拉；
    - `applyActiveSessionIDs` 在 Kimi 下保留全部子代理 scope ID；
    - `loadDetail` 遇同 session 正在加载会立即 `return` 而不等待在飞任务，inbox/pending 刷新无法保证完成。

### K-M3. 带参 Skill 激活：参数送两遍 + 运行中变排队而非插话【P1，小】
- 上游两条路径差异：
  - `POST /api/v1/sessions/{id}/skills/{name}:activate`（2.7.0 起）：body `{path?, args?, prompt_id?, metadata?, attachments?}`。服务端 `skillService.ts:98-140` 把 `args` 渲染进技能 slash prompt 一次，运行中直接 `loop.sendNow`（**steer 进当前回合**），否则 `loop.submit`。返回 `{activated: true, skill_name, prompt_id?}` 或 worktree 暂存 `{..., held: true}`。
  - 随 prompt 提交 `skills: [...]`（`skillService.ts:180-183` + `kap-server/src/routes/prompts.ts:851`）：组装 content 为 `[...技能展开内容(已含 args), ...请求 content 块]`，且只有 `body.delivery == "steer"` 才 `sendNow`，否则排队。
- Feral 现状：`KimiCommandRouter.skillInvocationPlan`（`KimiCommandRouter.swift:311-315`）args 非空返回 `.prompt(skill, args: trimmed, text: trimmed)` → store `RemoteMonitorStore.swift:2236-2241` 同时设 `skills[0].args = argsText` 和 `draft.text = argsText`，且未指定 `delivery: "steer"` → **参数重复一遍、且排队不插话**；`activateSkillResult` 该分支还写死 `held: false`。而 KimiKit `activateSkill` 本身早已支持 `args` 却没用。
- 修法：单技能激活统一走原生 `:activate`（`rest.activateSkill`），正确透传 `held`，store 与 bridge 收敛为同一调用。

### K-M4. 批量 `prompts:steer` 把 `40402` 当幂等成功吞掉【P1，小】
- 上游：`POST /api/v1/sessions/{id}/prompts:steer` body `{prompt_ids: [String]}`（**2.7.0 起就有**，KimiKit 门在 `canUseQueueFrames` 2.10.1 过严）。引擎 `steerPending`（`loopService.ts:1119-1157`）**先原子校验再改任何状态**：无运行中 turn、数组有重复 ID、任一 ID 已不在队列，任一命中都抛 `40402` —— 即**返回 `40402` 时这批一条都没插话**。
- Feral/KimiKit：KimiKit `steerQueuedPrompts(..., ignoreMissing: Bool = true)` 默认吞掉 `40402` 直接 `return` → UI 显示无错，消息实际还在队列。
- 修法：Feral bridge `steerQueuedPrompts` 改用 `rest.httpClient.envelope` 直发（版本 `>=2.7`，`prompt_ids` 去重，不吞 `40402`）；store catch `40402` 时刷新队列并提示「当前无运行中回合或部分消息已离队，消息仍保留在队列中」。

### K-M5. 上下文透视：definition/function 详情空白 + `tools` 污染分页【P1，小中】
- 上游：`GET .../context/items` 返回 `{summary, tools, items, total, has_more}`，不传 `role` 时 `items` 是不含工具定义的项并分页，`tools` 是**全量工具定义且不分页**附在顶层（`contextItems.ts:3-18`、`context.ts:581-593`）；传 `role=definition` 时工具定义才会放进 `items` 分页。
  - 详情 `GET .../context/items/{item_id}` 的 `parts` 元素 `kind ∈ {text, think, definition, function, media}`：`definition` 和 `function` 的内容在 **`part.data`** 和 `part.name` 里，**没有 `part.text`**；`media` 也在 `part.data`（`context.ts:184,292-295,483-497`）。
- Feral：`KimiContextItemsPage.dedupedItems` 把 `items + tools` 合并，bridge 直接返回它（`KimiBridgeClient+Features.swift:475`），`RemoteKimiContextSheet` 只请求固定 `offset: 0, limit: 50` → 工具定义挤在第 1 页末尾、`total` 对不上、第 2 页永远看不到。详情 `contextItemDetailText` 只 `compactMap(\.text)` → **点开工具定义/调用详情是空白框**。
- 修法：用 `page.items` 分页（按 `offset` 加载更多），`page.tools` 单独作为「工具定义」分组展示（点击同样可查详情）；详情 `definition`/`function` 把 `part.data` 格式化为 pretty JSON 展示。

### K-M6. `TurnContinueBar`（`:continue`）只靠实时 WS 事件播种，打开历史失败会话不出现【P1，小】
- 上游：`:continue` 要求最新 `kind == "agent"` 且 `status == "ended"` 的 turn 满足 `interrupted` 或 `failed` 且 `end_reason !== "blocked"`（否则 `40940`，store `:2306` 已有处理，本批补测试确认）。`session.last_turn_outcome` 是 `'completed'|'interrupted'|'failed'`（**`blocked` 也归为 `"failed"`**，且无 `end_reason`）。
- Feral：`lastTurnOutcomeBySession` 唯一写入点是实时 WS `.turnOutcome`（`RemoteMonitorStore.swift:4305`），`loadDetail`/`refresh` 从不播种，切会话也不清 → 电脑上失败的回合手机稍后打开看不到「继续」，或残留旧 turn 的 Continue 条。
- 修法：从历史 turns 接口（`rest.turns`）取最新 `kind == "agent"` 且已结束（`status == "ended"`）的 turn，读取其真实 `outcome`/`endReason` 播种；`failed` 但无 `endReason` 时不播种为可继续（不用 `session.last_turn_outcome` 合成 `endReason: nil`）；用请求前后 CAS 比较保护不被过期 REST 结果覆盖较新的实时 WS outcome。

### K-M7. 本地未读混比手机与电脑时钟【P1，小】
- 未读：`KimiLocalUnreadStore` 在 Feral `RemoteKimiK15Support.swift:131`。`markViewedIfNeeded` 传的是服务端 `idle`（`session.idleMilliseconds`），但 `KimiBridgeClient.markViewed`（`:849-851`）写 `max(手机Date毫秒, idle)` 存入 `unreadStore`（`:410` 又读回作为 `viewedMilliseconds`）→ 跨设备时钟偏差导致 `idleMilliseconds > viewedMilliseconds` 判断失灵。改为纯服务端 `idle` 水位（与当前已存值取 max，不混入手机 `Date()`）。

### K-M8. 后台任务 / Shell 生命周期【P0/P1，第二批 F3 做 UI 中心；本批只做契约对齐备注，不重复展开】
- 上游 `task.watch`/`task.output`/`task.stop`/`task.background`/`include_background` 契约详见调研文档；因第二批 F3「后台终端中心」整体实现，本批只在 K-M2 重连对账中保证会话级 `activity` 状态准确，不提前搬动后台面板 UI。

### K-M10. Kimi 其他契约偏差（中小项）
- **Worktree `40943` 文案一刀切**（`KimiCommandRouter.swift:406`）：把全部 `40943`（`WORKTREE_STATE_INVALID`）显示为「工作树尚未就绪，暂时无法分叉」，但它还包括「已有一个暂存 prompt 在等 worktree 就绪，第二个 prompt 被拒」（发生在普通发消息时）与非 halted 状态调 `use_local`/`recreate` 等 → 改为中性准确文案「工作树当前状态不允许此操作（可能仍在准备、或已有请求在排队等待工作树），请查看工作树状态或稍后重试。」
- **子目录建会话丢目录归属（已用 KimiKit 源码核实精确原因）**：KimiKit 0.1.0 `rest.createSession`（`KimiRESTClient+Sessions.swift:147-156`）在传了 `workspace_id` 时**仅当 `isWorkspaceRoot` 为 true（即 `directory == ws.root`）才写 `workspace_root`**，子目录时只发 `workspace_id` → 服务端 `workDir = requestedRoot?.value ?? workspace.root` 直接落 `workspace.root` 返回成功，静默把会话建到项目根目录！因此必须在 Feral 桥接用 `rest.httpClient.envelope` 自组 body 显式同时带 `workspace_id` 与 `workspace_root: directory`（见设计 B7 第 5 条）。
- **MCP 开关成功文案过时**（`RemoteKimiK15Support.swift:279`）：写死「重载会话或新开会话后生效」，但上游 2.10.1 起配置修改自动生效 → 改「已更新配置，将自动生效」。
- **`PUT /fs:content`（保存全局 AGENTS.md）**：已实测 2.7.0 无 `PUT`、**2.8.0 起有 `PUT`** → 给 `saveGlobalAgentsMD` 加 `serverVersion >= 2.8.0` 门。
- **提示「为什么有些会话列表里看不到」**：自 2.10.0 起 KAP 按 `visibility` 过滤：VS Code / ACP 客户端创建的会话在 CLI RC 的 `GET /sessions` 和全局事件里默认隐藏。属上游设计，不用做导入 UI（Feral 12-27 已明确移除导入与多选）。

---

## 3. 后续批次候选概览（第二、三批的 backlog，详见调研文档，不在本批实现）

- **第二批（监督四件套 + 核心闭环）**：
  - F1 注意力分级会话列表（审批/提问/运行/失败/未读分色，副标题 `lastPrompt`，项目组折叠角标，Catch Up 修复 `readReceipts || localUnread` 门控，Kimi 列表 `include=git` 分支/PR 胶囊 —— KimiKit `includeGit` 已支持，只需把 `KimiBridgeClient.swift:415,425,434,517` 的 `false` 改 `true` 并在 mapper 映射）。
  - F2 多范围变更审查：OC `/api/session/:id/diff`（`from`/`to` 必须 user message id，解 `patch/additions/deletions` 并保留 `deleted` 文件）+ `/api/vcs/status`、`/api/vcs/diff`（`mode=working|branch`），开放 `RemoteTurnFilesSummaryView` 给 OC；Kimi Git 面板入口外置（2.12.0+ 另加 commit/branch scope）。
  - F3 后台 Shell/任务实时中心：`RemoteShellsView` 改造挂载，OC `/api/shell/:id/output` 用字节 `cursor` 增量轮询 + `shell.created/exited/deleted`/`experimental.job.updated` 刷新；Kimi `task.watch`/`task.output` 增量流与 `unwatch` 生命周期，支持「转后台」（OC `POST /session/:id/background`、Kimi `task.background`）与 `include_background` 连带停止。
  - F4 Composer 闭环：OC `/command` 真执行（`{name, text, delivery?}`，内建动作如 `/compact` 分流专用路由）、OC `@` 用 `/api/fs/find`（文件+目录）+ 非图片文件写 `files` uri（本批已修 `files`）、OC `skills`（`GET /api/skill` + `prompt.skills`）、Kimi `@` 用 `suggestFiles`（`stream: false`）、steer/queue 一键直发。
  - 其余核心闭环（可排第二批后段）：OC Revert stage/clear/commit（注意 `files` 默认 `true` 会回滚代码，需显式 `files:false` 区分）、OC `/compact`、Inbox `PATCH` 改 `delivery`、按轮 fork `before`（超时 ≥60s）、上下文压力环与压缩外置（OC `context/usage` ≥2.4.6）、Kimi `TodoProgressCapsule` 接线、Kimi MCP 管理一期（开关+信任+`auth-statuses`，`entries` ≥2.10.1）与 Skills 全量启停（≥2.10.1）、Kimi 2.12+ `session_access` 只读横幅。
- **第三批（增强与版本联动）**：
  - Review → Comment 闭环：OC 普通 `/prompt` 带 `metadata.comments` + `file://...?start=N&end=M`（对齐 `opencode-kit/src/quote.rs` 格式）；Kimi 普通 prompt text 用 `[label](kimi-code-composer://quote/<encode(text)>?source=<encode(source)>&comment=<encode(comment)>)` 或 `from: <source>\n\n> ...` 格式。
  - OC `/btw` 持久 side threads（≥v2.7.0，`/api/experimental/session/:id/side`，当前 v2.6.7 可先用稳定的 `POST /session/:id/generate` 做一次性速问并拦截输入 `/btw` 防误发主线）；OC `/goal`（`POST /api/rpc/opencode.goal/get`、SSE `rpc.opencode.goal.changed`、`/command` `{name:"goal", text}` 控制，RPC 失败视为无 goal）；OC `!` shell（`POST /session/:id/shell` v2.4.4 已可用，超时 ≥120s）。
  - Kimi Prompt Prediction 胶囊（绕过 KimiKit 过期 `canPredictPrompt` gate：2.12+ 看 `GET /config` 的 `prompt_prediction.enabled` 并调用时**省略 `expected_turn_id`**，2.8–2.11 看 `experimental_flags["prompt_prediction"]`，只填入草稿不发送）。
  - Kimi MCP 二期（`:parse`/`:save`/`:test`，测试超时 22–25s）与 2.12+ 文件预览；Kimi 全局 worktree 盘点清理（`GET /worktrees` ≥2.9 + `:inspect` + `:remove`；HEAD-only 的 `size_status` 按字段存在性探测）；OC Saved Permissions（`/api/permission/saved`）与 `session.step.failed` 限额（`provider.free-limit|go-limit|go-access|go-active`）草稿回填；OC worktree 管理（`GET/POST/DELETE /api/worktree` 裸数组/裸对象，错误在 `data.message`/`data.forceRequired`）；`GET /config` `warnings` 告警；Kimi 动态 `feedback_form` 与 `kind:"global"` 反馈（`client` 传 `"web"`）。

---

## 4. 已核实「看好但不建议搬 / 不能这么实现」清单

1. **全交互 PTY 终端 / WebSocket stdin**（OC `/api/pty/:id/connect`、persistent-pty connect；Kimi 桌面 Ghostty 终端）：手机上做完整 ANSI 终端 + 特殊键条属于远程桌面/IDE，违反 Feral 边界。用只读实时 shell 输出 + 转后台 + `!` shell 即可。
2. **diff 逐行手工编辑写盘 / git stage/commit 写操作**：违反「不搬 IDE 编辑器」边界，手机上易误触。只读 diff + 行评论反馈给 agent 改即可（Kimi `scope:"staged"` 只读查看保留，不提供写 index 按钮）。
3. **MCP Apps 内嵌 WebView 小程序 / 插件 GUI bundle（`remote_gui_plugins`）**：沙箱与宽屏鼠标交互成本高、12 月接口还在改（`24cb32523` 12-30 改为 opt-in `remote_gui_plugins` tar bundle），不做。
4. **Client MCP / 浏览器控制 / 屏幕共享给 agent**：项目边界明确排除（`client-mcp`、`features/browser`、`browser tunnel`、Kimi `browserReference`）。
5. **APNs/推送（OC `/api/experimental/push*`）、Share Extension、Live Activity、全双工语音（`/api/experimental/voice/session`）**：继续排除。（OC `generate/transcription` ≥v2.6.0 与 `generate/speech` ≥v2.6.0 只是按住说话 ASR / TTS 的服务端备选后端，不属于实时语音通话；当前 DeepSeek ASR/本机 TTS 已工作，仅作可选 P2 后端，不优先。）
6. **跨机 `machine*` / SSH 远端 `/hosts` / 跨电脑同时在线列表**：与 Feral 12-26 拍板的「一次只连一台电脑、切换前断开」冲突。
7. **外接键盘快捷键体系、双击 Esc 停止**：项目已明确不做。
8. **Kimi 会话跨项目「移动」**：KAP **没有 session `:move` 路由**（`sessionActions` 全集：`fork, compact, undo, cancel, wait, continue, btw, predict-prompt, cancel-prompt-prediction, restore, archive, delete, reload, takeover`）。`PATCH /workspaces/{id}` 与 `POST /workspaces/{id}/primary` 是改工作区信息/主目录（隐式主目录 `40941`），不是移动会话。`RemoteMoveSessionSheet` 保持 OC 专用。
9. **Kimi 全局正文搜索 `/search`**：上游 2.10.0 已移除，只有 `GET /sessions?query=`（标题/last prompt/精确 ID），Feral 现状正确。
10. **恢复 Kimi 隐藏会话导入 / 多选 UI / 配额重置卡塞进会话区**：Feral 12-27 刚主动删掉导入与多选；配额重置卡上游也只放账户/设置页，Feral `QuotaResetCardsView` 已在设置里，不回聊天区。
11. **OC 服务端全文搜索 REST 路由（误以为有）**：OC 的 SQLite FTS `session_search` 是 opt-in flag（`optInOnly`）给 agent 工具 `opencode.session.search` 用的；**官方桌面 switcher 的全文搜索是在客户端本地 WASM 里自己建索引**（`desktop/features/switcher/src/search_index.rs` worker），`GET /api/session?search=` 只做标题 GLOB。不要给 Feral 立项「调 OC 服务端正文搜索接口」。
12. **OC `session.asset` 媒体画廊作为核心入口**：`GET /api/experimental/session/:id/asset` 在 `session_asset` flag 关闭时直接返回 **503**，而该 flag **不在 `/api/experimental/flag` 返回里**（flag 接口只返回 5 个 `ui` key）→ 只能试调探测 503，且索引含工具读过的所有文件噪声大。现有图片查看器与 turn 媒体导出已够用。
13. **客户端草稿 stash 栈（OC `draft-stash`）**：纯本地客户端状态无服务端契约，Feral 已有 `RemoteDraftStore` 与 `PromptHistorySheet`。
14. **Kimi 会话满意度问卷 `/rating`**：与已有 `/feedback` 赞踩独立的一套官方调查弹窗系统，手机端非必要，不做。
15. **Kimi 反馈默认自动上传会话归档/日志附件**：隐私与 relay 流量开销大，赞踩详情只保留文字即可（动态 `feedback_form` 原因标签与 `kind:"global"` 反馈可放 P2 小项，需 `capabilities.feedback` + managed auth 门控，`client` 传 `"web"` 不能传 `"ios"`）。
