# 服务器接口

数据结构的权威定义在 `crates/limon-proto/src`（Rust，serde 序列化）；本文列出接口与要点。

通用约定：

- JSON，字段名 snake_case；时间是 Unix 毫秒整数；ID 是 UUID 字符串。
- 客户端鉴权：`Authorization: Bearer lmn_...`。
- 出错：HTTP 状态码 + `{"error": {"code": "invalid", "message": "请填写名字"}}`。`message` 是给人看的中文，客户端直接显示。常见 code：`unauthorized`（401，令牌无效，回登录页）、`locked`（423，要解锁）、`forbidden`、`not_found`、`invalid`、`rate_limited`（429）、`worker_offline`、`busy`、`totp_required`、`password_change_required`。
- 客户端请求头 `X-Limon-Client: <平台>/<版本>`。

## 1. 公共

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/info` | 免登录：`{product: "limon", version, time}` |

## 2. 登录与账号（control 客户端）

| 方法 | 路径 | 请求 → 响应 |
|---|---|---|
| POST | `/api/auth/login` | `{username, password, device_name, platform}` → `LoginResult` |
| POST | `/api/auth/login/totp` | `{ticket, code}`（`code` 也可以是恢复码）→ `LoginResult` |
| POST | `/api/auth/logout` | 注销当前令牌 |
| POST | `/api/auth/lock` | 当前令牌进入锁定态（`launch` 模式冷启动时调；其他模式无效果） |
| POST | `/api/auth/unlock` | `{code}` |
| POST | `/api/auth/unlock/challenge` | → `{nonce, token_id}` |
| POST | `/api/auth/unlock/biometric` | `{key_id, nonce, signature}`（signature 为 DER 编码的 ECDSA，base64） |
| GET | `/api/me` | → `Me`（锁定时也能调） |
| PATCH | `/api/me` | `{display_name?, email?}` |
| POST | `/api/me/password` | `{old_password, new_password}` |
| POST | `/api/me/totp/setup` | → `{secret, otpauth_url}` |
| POST | `/api/me/totp/enable` | `{code}` → `{recovery_codes}` |
| POST | `/api/me/totp/disable` | `{password, code}` |
| PUT | `/api/me/security` | `{twofa_mode: off/login/launch, launch_method: totp/biometric, lock_after_s}`（`login`/`launch` 要先启用 TOTP） |
| POST | `/api/me/biometric-keys` | `{public_key, label}`（P-256 未压缩点 65 字节或 SPKI DER，base64）→ `{key_id}` |
| DELETE | `/api/me/biometric-keys/{id}` | |
| GET | `/api/me/tokens` | 登录的设备列表（`current` 标出本机） |
| DELETE | `/api/me/tokens/{id}` | |
| GET / PUT | `/api/me/notify-prefs` | `{email: {task_done, task_failed, confirm, session_error}}` |

`LoginResult`：`{token, user: User, must_change_password}` 或 `{need_totp: true, ticket}`。

`Me`：`{user: User, security: {totp_enabled, twofa_mode, launch_method, lock_after_s, biometric_keys: [...]}, locked, must_change_password, token_id}`。

## 3. 模型、worker、MCP

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/models` | 我能用的模型 `[{provider_id, provider_name, model_id, name, vision, context, reasoning}]` |
| GET | `/api/workers` | 分配给我的 worker `[WorkerInfo]` |
| GET | `/api/workers/{id}` | `WorkerInfo` |
| GET | `/api/workers/{id}/mcp` | 这台 worker 的 MCP `[McpServer]` |
| POST | `/api/workers/{id}/mcp` | `McpServerInput` → `McpServer` |
| PUT | `/api/workers/{id}/mcp/{mid}` | `McpServerInput`（值仍是遮蔽形式的字段保持原值） |
| DELETE | `/api/workers/{id}/mcp/{mid}` | |
| GET | `/api/mcp` | 我能用的服务器 MCP：全局的（只读）+ 我私有的 `[McpServer]`（`scope` 为 `global` / `user`） |
| POST | `/api/mcp` | 添加私有 MCP（只能 `http`）→ `McpServer` |
| PUT / DELETE | `/api/mcp/{mid}` | 只能改删自己私有的 |

`WorkerInfo`：`{id, name, online, hostname, os, arch, version, has_gui, max_permission, last_seen, mcp_count, update_version}`。

`McpServer`：`{id, scope: "global"|"user"|"worker", worker_id, name, enabled, trusted, transport: "stdio"|"http", command, args, env: [{key, value}], cwd, url, headers: [{key, value}], status: {state: "connected"|"connecting"|"error"|"disabled"|"offline", error, tools: [{name, description}]}}`（密钥只显示前 4 位加 `••••`）。

## 4. 会话

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/sessions?before=<updated_at>&limit=50` | 我的会话，按更新时间倒序（置顶的在最前） |
| POST | `/api/sessions` | `{title?, model: {provider_id, model_id}, permission?, workers?: [id], disabled_mcp?: [id]}` → `Session` |
| GET | `/api/sessions/{sid}` | `Session` |
| PATCH | `/api/sessions/{sid}` | `{title?, model?, permission?, pinned?, workers?, disabled_mcp?}` |
| DELETE | `/api/sessions/{sid}` | 删除会话与消息、附件 |
| GET | `/api/sessions/{sid}/mcp` | 这个会话可选的全部 MCP（服务器的 + 引用的每台 worker 的），每项带 `enabled_in_session` |
| GET | `/api/sessions/{sid}/messages?after_seq=0&limit=200` | `[Message]` 按 seq 正序；`before_seq=<seq>` 取这条之前最近的 limit 条（先用很大的 before_seq 取最新一页，再往前翻） |
| POST | `/api/sessions/{sid}/messages` | `{text, attachments: [attachment_id], model?}` → `Message`（正在跑时排队，返回的消息 `queued: true`） |
| POST | `/api/sessions/{sid}/cancel` | 停止当前一轮并清空排队 |
| POST | `/api/sessions/{sid}/confirm` | `{confirm_id, approve}` |
| POST | `/api/attachments` | multipart `file` → `{id, name, mime, size}` |
| GET | `/api/attachments/{id}` | 文件内容（只有会话所有者与管理员能取）；`?thumb=1` 长边 512 的缩略图 |

`Session`：`{id, title, model: {provider_id, model_id}, permission, workers: [id], disabled_mcp: [id], status, source: "chat"|"task", task_id, pinned, created_at, updated_at, last_message_preview, pending_confirm}`。

`Message`：`{id, session_id, seq, role: "user"|"assistant"|"tool"|"compaction"|"notice", text, reasoning, tool_calls: [{id, name, arguments, summary, worker_id}], tool_call_id, tool_name, worker_id, ok, attachments: [{id, name, mime, size}], model, usage: {prompt, completion}, created_at}`。
- `tool` 消息的 `text` 是工具结果（已截断与遮蔽），`attachments` 是截图等图片，`worker_id` 是在哪台 worker 上执行的（服务器工具为空）。
- `notice` 是系统提示（「已切换模型为 x」「已引用 worker x」「已停止」）。

## 5. 定时任务

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/tasks` | 我的任务 |
| POST | `/api/tasks` | `TaskInput` → `Task` |
| GET / PUT / DELETE | `/api/tasks/{id}` | |
| POST | `/api/tasks/{id}/run` | 立即执行一次 → `{session_id}` |
| GET | `/api/tasks/{id}/runs?limit=50` | 执行记录 |

`TaskInput`：`{name, workers: [id], model: {provider_id, model_id}, prompt, permission, disabled_mcp: [id], schedule: {kind: "cron", expr, tz} | {kind: "interval", minutes} | {kind: "once", at}, missed: "catch_up"|"skip", reuse_session, notify: {on_success, on_failure}, enabled}`。

`Task` 另加 `{id, next_run_at, last_run: TaskRun?, created_at}`；`TaskRun`：`{id, task_id, session_id, started_at, finished_at, status: "running"|"success"|"failed"|"skipped"|"cancelled", summary, error}`。

## 6. 通知

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/notifications?before=&limit=50` | `{items: [Notification], unread}` |
| POST | `/api/notifications/read` | `{ids: [...]}` 或 `{all: true}` |

`Notification`：`{id, kind: "task_done"|"task_failed"|"confirm"|"session_error", title, body, session_id, task_id, read, created_at}`。

## 7. 事件流 `GET /api/ws`（WebSocket）

握手带 `Authorization` 头。连上后服务器先发 `{"type": "hello", "unread": n}`。

客户端发：

- `{"type": "subscribe", "session_id": "..."}` / `{"type": "unsubscribe", ...}`：订阅某会话的流式事件（打开会话页时订阅）。
- `{"type": "ping"}`：每 30 秒一次，服务器回 `pong`，同时算令牌活跃。

服务器发：

- `{"type": "event", "session_id", "event": SessionEvent}`：订阅了的会话的事件。
- `{"type": "session", "session": Session}`：我的任何会话状态、标题、预览、引用变化（列表实时刷新）。
- `{"type": "session_deleted", "session_id"}`。
- `{"type": "worker", "worker": WorkerInfo}`：分配给我的 worker 上下线、改名。
- `{"type": "notification", "notification": Notification}`。
- `{"type": "locked"}`：令牌被锁，随后断开。

`SessionEvent`（`kind` 区分）：

| kind | 字段 |
|---|---|
| `run_started` | `run_id` |
| `text_delta` | `run_id, text` |
| `reasoning_delta` | `run_id, text` |
| `tool_call` | `run_id, call: {id, name, arguments, summary, worker_id}` |
| `tool_result` | `run_id, call_id, ok, summary` |
| `message` | `message: Message`（落库后的完整消息，客户端用它替换流式拼出来的临时内容） |
| `confirm` | `run_id, confirm: {id, kind: "danger"|"use_worker", tool, worker_id, summary, reason, expires_at}` |
| `confirm_resolved` | `confirm_id, approved, by` |
| `run_finished` | `run_id, status: "done"|"cancelled"|"error", error` |

## 8. 升级

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/update/latest?component=worker|control&os=&arch=&format=` | 服务器镜像的最新版本 `{version, notes, files: [{name, size, sha256, url}], sums_url, sig_url}`，没有就 `{version: null}` |
| GET | `/api/update/files/{version}/{name}` | 镜像的文件（支持 Range） |

worker 访问时用请求头 `X-Limon-Worker: <worker_id>.<毫秒时间>.<对 "limon-worker-http-v1|<worker_id>|<时间>" 的签名>`。

## 9. Worker 连接 `GET /api/worker/ws`

| 方向 | 消息 |
|---|---|
| 服 → worker | `challenge {nonce}`、`welcome {worker: {id, name, max_permission}, server_version}`、`mcp_config {servers: [McpServerFull]}`、`tool_call {call_id, tool, args, permission}`（`tool` 为内置工具名，或 `mcp` 加 `mcp_id`、`mcp_tool`）、`cancel {call_id}`、`upgrade {}`、`revoked {}`、`ping` |
| worker → 服 | `auth {worker_id, signature, version, os, arch, hostname, has_gui, local_max_permission}`、`tool_result {call_id, ok, text, images: [{name, mime, data}], meta}`、`mcp_status {servers: [{id, state, error, tools: [{name, description, input_schema}]}]}`、`mcp_upsert {id?, server}`、`mcp_delete {id}`、`set_local_permission {permission}`、`pong` |

注册：`POST /api/worker/enroll {token, name, hostname, os, arch, sign_pub}` → `{worker_id, name}`。

## 10. 管理后台 `/api/admin/*`

Cookie 会话 + `X-Limon-CSRF`。

- 初始化：`GET /api/setup/state`、`POST /api/setup/admin {setup_token, username, password}` → `{ticket, secret, otpauth_url}`、`POST /api/setup/totp {ticket, code}` → `{recovery_codes}` 并登录。
- 登录：`POST /api/admin/login {username, password}` → `{ticket}`；`POST /api/admin/login/totp {ticket, code}` → `{csrf, user}`；`POST /api/admin/logout`；`GET /api/admin/me`。
- 用户：`GET/POST /api/admin/users`，`PUT/DELETE /api/admin/users/{id}`（`{display_name, email, role, disabled, workers: [id], models: {all, list: [{provider_id, model_id}]}}`），`POST /api/admin/users/{id}/reset-password {password}`，`POST /api/admin/users/{id}/reset-2fa`，`POST /api/admin/users/{id}/revoke-tokens`。
- Worker：`GET /api/admin/workers`，`PUT /api/admin/workers/{id} {name, max_permission, users}`，`DELETE /api/admin/workers/{id}`，`POST /api/admin/workers/{id}/upgrade`，worker 的 MCP：`/api/admin/workers/{id}/mcp`（同第 3 节）。注册码：`GET/POST /api/admin/enrollments`（`{name, users, ttl_hours}` → `{id, code, expires_at}`），`DELETE /api/admin/enrollments/{id}`。
- 服务器 MCP：`GET/POST /api/admin/mcp`，`PUT/DELETE /api/admin/mcp/{id}`（`McpServerInput` 加 `{all_users, users: [id]}`）；`GET /api/admin/mcp?scope=user` 查看用户私有的。
- 供应商：`GET/POST /api/admin/providers`（`{name, kind: "opencode_go", api_key}`），`PUT/DELETE /api/admin/providers/{id}`，`POST /api/admin/providers/{id}/refresh`，`PUT /api/admin/providers/{id}/models/{model_id} {enabled}`。
- 审计与统计：`GET /api/admin/sessions?user_id=`，`GET /api/admin/sessions/{id}/messages`，`GET /api/admin/tasks`，`GET /api/admin/usage?group=user|model|day&from=&to=`，`GET /api/admin/audit?before=&limit=`。
- 设置：`GET/PUT /api/admin/settings {public_host, smtp: {host, port, security: "starttls"|"tls"|"none", username, password, from}}`，`POST /api/admin/settings/smtp-test {to}`。
- 服务器：`GET /api/admin/server`（版本、证书指纹、客户端地址、数据目录、最新版本），`POST /api/admin/server/update`，`POST /api/admin/me/recovery-codes`（重新生成）。
