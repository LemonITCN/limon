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
| POST | `/api/auth/login` | `{username, password, device_name, platform}` → `LoginResult`。网页聊天加请求头 `X-Limon-Web: 1`：令牌改放 Cookie，`LoginResult` 里是 `csrf` 而没有 `token`（docs/security.md 2.5） |
| POST | `/api/auth/login/totp` | `{ticket, code}`（`code` 也可以是恢复码）→ `LoginResult` |
| POST | `/api/auth/logout` | 注销当前令牌 |
| POST | `/api/auth/lock` | 当前令牌进入锁定态（`launch` 模式冷启动时调；其他模式无效果） |
| POST | `/api/auth/unlock` | `{code}` |
| POST | `/api/auth/unlock/challenge` | → `{nonce, token_id}` |
| POST | `/api/auth/unlock/biometric` | `{key_id, nonce, signature}`（base64；P-256 密钥为 DER 或 r‖s 的 ECDSA，RSA 密钥为 PKCS#1 v1.5 SHA-256） |
| GET | `/api/me` | → `Me`（锁定时也能调） |
| PATCH | `/api/me` | `{display_name?, email?}` |
| POST | `/api/me/password` | `{old_password, new_password}` |
| POST | `/api/me/totp/setup` | → `{secret, otpauth_url}` |
| POST | `/api/me/totp/enable` | `{code}` → `{recovery_codes}` |
| POST | `/api/me/totp/disable` | `{password, code}` |
| PUT | `/api/me/security` | `{twofa_mode: off/login/launch, launch_method: totp/biometric, lock_after_s}`（`login`/`launch` 要先启用 TOTP） |
| POST | `/api/me/biometric-keys` | `{public_key, label}`（base64：P-256 未压缩点 65 字节或 SPKI DER；Windows Hello 为 RSA 2048–4096 位的 SPKI DER）→ `{key_id}` |
| DELETE | `/api/me/biometric-keys/{id}` | |
| GET | `/api/me/tokens` | 登录的设备列表（`current` 标出本机） |
| DELETE | `/api/me/tokens/{id}` | |
| GET / PUT | `/api/me/notify-prefs` | `{email: {task_done, task_failed, confirm, session_error}}` |
| PUT | `/api/me/browser` | `{enabled}` → `{}`：这台设备（当前令牌）的内置浏览器开关（docs/browser.md 3.1）。各端登录后、每次连上事件流、改开关时上报；没上报过的令牌（网页聊天）算关 |
| GET | `/api/me/credentials` | → `[{id, origin, username, created_at, last_used_at}]`：保存的网站账号（worker 内置浏览器「填写登录信息」时保存，docs/worker-browser.md 3.5）。`origin` 是 `主机名:端口`（默认端口不写）；不返回密码 |
| DELETE | `/api/me/credentials/{id}` | → `{}`：删除一个保存的网站账号 |
| POST | `/api/browser/calls/{call_id}/result` | `{ok, text, image?, image_mime?, url?, title?}`（`image` 为 base64，请求体上限 24 MB）→ `{}`：回报 `browser_call` 的结果。只认收到那一步的设备；已超时或取消的静默忽略 |

`LoginResult`：`{token, user: User, must_change_password}` 或 `{need_totp: true, ticket}`。

### 2.1 扫码登录（电脑端客户端、网页聊天；管理后台不用）

二维码只存在服务器内存里，服务器重启后旧二维码失效，电脑端刷新即可。

| 方法 | 路径 | 请求 → 响应 |
|---|---|---|
| POST | `/api/auth/qr` | 免登录，按 IP 限流（每分钟 10 次）。`{device_name, platform}` → `{id, code, poll_key, expires_at}`，有效期 2 分钟。二维码内容 `limon://login?id=<id>&c=<code>` |
| GET | `/api/auth/qr/{id}?key=<poll_key>` | 电脑端每 1.5 秒轮询 → `{status}`：`pending` 还没人扫；`scanned` 已扫码等手机确认，附 `user: {username, display_name}`；`denied` 手机上取消了；`expired` 过期或不存在；`approved` 已确认，同时带上与 `POST /api/auth/login` 完全相同的字段（没开两步验证时 `{token, user, must_change_password}`，网页带 `X-Limon-Web: 1` 时令牌放 Cookie、只回 `csrf`；开了两步验证时 `{need_totp: true, ticket}`，接着走 `POST /api/auth/login/totp`）。`approved` / `denied` 只能取一次，取过后再查是 `expired` |
| POST | `/api/auth/qr/scan` | 手机端（已登录）：`{id, code}` → `{device_name, platform, ip, kind: "login"}`，状态改成 `scanned`。id、code 不对或过期：400「二维码已过期，请在电脑上刷新」；已被别人扫过：400 |
| POST | `/api/auth/qr/approve` | 手机端（已登录，须是扫码的同一个人）：`{id, code, approve}` → `{ok: true}`。`approve: true` 时为扫码者本人签发登录，设备名、平台取电脑端提交的值，审计记 `login_qr` |

`Me`：`{user: User, security: {totp_enabled, twofa_mode, launch_method, lock_after_s, biometric_keys: [...]}, locked, must_change_password, token_id, max_upload_mb, web_search_available, browser}`（`browser`：当前令牌记的内置浏览器开关）。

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
| POST | `/api/sessions` | `{title?, model: {provider_id, model_id}, permission?, workers?: [id], disabled_mcp?: [id], web_search?: bool}` → `Session` |
| GET | `/api/sessions/{sid}` | `Session` |
| PATCH | `/api/sessions/{sid}` | `{title?, model?, permission?, pinned?, workers?, disabled_mcp?, web_search?}` |
| DELETE | `/api/sessions/{sid}` | 删除会话与消息、附件 |
| GET | `/api/sessions/{sid}/mcp` | 这个会话可选的全部 MCP（服务器的 + 引用的每台 worker 的），每项带 `enabled_in_session` |
| GET | `/api/sessions/{sid}/messages?after_seq=0&limit=200` | `[Message]` 按 seq 正序；`before_seq=<seq>` 取这条之前最近的 limit 条（先用很大的 before_seq 取最新一页，再往前翻） |
| POST | `/api/sessions/{sid}/messages` | `{text, attachments: [attachment_id], model?, mode?}` → `Message`。正在跑时：`mode: "steer"` 插话（返回 `queued: true, steer: true`，这一轮下一步就读到）；`"queue"` 或不填排队（返回 `queued: true`，本轮结束后再发）。落库时会再推一次同 id 的消息（有 seq、不再 queued） |
| POST | `/api/sessions/{sid}/cancel` | 停止当前一轮并清空排队 |
| POST | `/api/sessions/{sid}/confirm` | `{confirm_id, approve, choice?}`：确认卡片有 `choices` 时带上选了哪个 `value`（拒绝类选项发 `approve: false`）；不带 `choice` 的同意按第一个选项算。`browser_secret` 卡片不能用它同意，只能用它取消（`approve: false`） |
| POST | `/api/sessions/{sid}/secret` | `{confirm_id, credential_id?, username?, password?, save, values: {字段序号: 值}}` → `{}`：提交「填写登录信息」卡片（docs/worker-browser.md 3.4）。选保存过的账号时只带 `credential_id`；新填时带 `username`、`password`，`save` 为保存这个账号；验证码等其他字段按 `secret.fields` 里的序号（从 0 起）放进 `values`。内容只经内存送到 worker 浏览器，不进对话记录 |
| POST | `/api/sessions/{id}/ui/{ui_id}/answer` | `{value}` 作答交互组件（docs/ui-components.md）→ 生成的用户消息 `Message`；组件消息随后以 `message` 事件推送更新（带 `ui.answer`） |
| POST | `/api/attachments` | multipart `file` → `{id, name, mime, size}` |
| GET | `/api/attachments/{id}` | 文件内容（只有会话所有者与管理员能取）；`?thumb=1` 长边 512 的缩略图 |

`Session`：`{id, title, model: {provider_id, model_id}, permission, workers: [id], disabled_mcp: [id], web_search, status, source: "chat"|"task", task_id, pinned, created_at, updated_at, last_message_preview, pending_confirm}`。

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
| GET | `/api/tasks/{id}/data[?table=&q=&limit=&offset=]` | 任务数据表（docs/spec.md 8.2）：不带 table 返回 `{tables:[{name,rows}]}`；带 table 返回 `{rows:[{key,data,updated_at}],total}`，按更新时间倒序，q 过滤 key 或内容 |
| PUT | `/api/tasks/{id}/notes` | `{notes}` → `{ok: true}`：手动改任务笔记（最多 2 万字，规则同 AI 写笔记） |
| PUT | `/api/tasks/{id}/data` | `{table, rows: [{key, data}]}` → `{written}`：按 key 新增或整行替换。`data` 必须是 JSON 对象；表名最长 40 字、单行 ≤ 16 KB、一次 ≤ 100 行、表数与总行数上限同 AI 的 `task_data_put` |
| POST | `/api/tasks/{id}/data/delete` | `{table, keys?: [..], all?: bool}` → `{deleted}`：按 key 删行；`all: true` 删掉整张表 |
| POST | `/api/tasks/{id}/data/rename` | `{table, to}` → `{ok: true}`：表改名，目标表名已存在时报错 |

`TaskInput`：`{name, workers: [id], model: {provider_id, model_id}, prompt, permission, disabled_mcp: [id], schedule: {kind: "cron", expr, tz} | {kind: "interval", minutes} | {kind: "once", at}, missed: "catch_up"|"skip", reuse_session, notify: {on_success, on_failure}, enabled}`。`reuse_session` 不传按 `true`（沿用同一个会话，会话被删后下次自动新建；`false` 是每次新建会话，见 docs/spec.md 8）。

`Task` 在 `TaskInput` 的字段之外还有：`id, next_run_at, last_run, created_at, notes`（任务笔记）、`origin_session_id`（管理会话，执行结果发回这里，可能为空）、`tables: [{name, rows}]`（数据表概况）。笔记、管理会话、数据表不属于 `TaskInput`，表单保存不会改动它们（docs/spec.md 8.1–8.3）。

确认卡片 `ConfirmInfo` 的 `kind = "task"`（定时任务）、`kind = "skill"`（个人 Skill）或 `kind = "mcp"`（在对话里增改删 worker 的 MCP）时多一个 `details: [{label, value, old?}]`（逐项列出要写入的内容，`old` 是修改前的值）；`reason` 里也有同样内容的纯文字版，给不认识 `details` 的旧客户端。按钮是「确认 / 不要」。

`role = notice` 的消息可能带 `task_report: {task_id, task_name, run_id, status, session_id, summary, error, started_at}`：定时任务执行结果卡片，显示成卡片并提供「查看这次执行」（打开 `session_id`）。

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
- `{"type": "browser_call", "call_id", "session_id", "tool", "args", "timeout_ms"}`：让这台设备的内置浏览器执行一步，只发给这个会话最后发消息的设备（docs/browser.md 3.2）。`timeout_ms` 是这一步的总时限（含等用户授权网站），超过后服务器按失败处理。
- `{"type": "browser_cancel", "call_id"}`：用户停止了这一轮，或这一步超时，设备尽快放弃。

`SessionEvent`（`kind` 区分）：

| kind | 字段 |
|---|---|
| `run_started` | `run_id` |
| `text_delta` | `run_id, text` |
| `reasoning_delta` | `run_id, text` |
| `tool_call` | `run_id, call: {id, name, arguments, summary, worker_id}` |
| `tool_result` | `run_id, call_id, ok, summary` |
| `message` | `message: Message`（落库后的完整消息，客户端用它替换流式拼出来的临时内容） |
| `confirm` | `run_id, confirm: {id, kind: "danger"|"use_worker"|"browser_site"|"browser_secret", tool, worker_id, summary, reason, expires_at, choices?, secret?}`。`choices: [{value, label, primary, danger}]`：有时按它画按钮（如网站授权的「仅这次 / 本会话 / 一直允许 / 拒绝」），没有时画「拒绝 / 允许」。`secret: {origin, fields: [{kind: "username"|"password"|"code"|"text", label}], saved: [{id, username, last_used_at}]}`：填写登录信息卡片，提交走 `/secret` |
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

### 9.1 扫码加入（不需要两步验证）

worker（未加入，命令行 `limon-worker join --qr [服务器地址]`）：

- `POST /api/worker/qr-join {name, platform, hostname}`：免登录，按 IP 限流（每分钟 10 次）→ `{id, code, poll_key, expires_at}`，有效期 5 分钟。二维码内容 `limon://worker?id=<id>&c=<code>`。
- `GET /api/worker/qr-join/{id}?key=<poll_key>` 轮询 → `{status}`：`pending` / `scanned`（附 `user: {username, display_name}`）/ `denied` / `expired` / `approved`。`approved` 时带 `enroll_token`：一次性注册令牌（与管理员注册码里的令牌同一种，只分配给扫码确认的用户，10 分钟内有效），worker 拿它走 `POST /api/worker/enroll`（`name` 留空，用手机上确认的名字）。`approved` / `denied` 只能取一次。

手机端（已登录）：

- `POST /api/worker/qr-join/scan {id, code}` → `{name, platform, hostname, ip, kind: "worker"}`，状态改成 `scanned`。
- `POST /api/worker/qr-join/approve {id, code, approve, name?}` → `{ok: true}`：`name` 可改 worker 名字。确认时为扫码人新建一次性注册令牌（`created_by` 记扫码人用户名），审计记 `worker_qr_join`。

## 10. 管理后台 `/api/admin/*`

Cookie 会话 + `X-Limon-CSRF`。

- 初始化：`GET /api/setup/state`、`POST /api/setup/admin {setup_token, username, password}` → `{ticket, secret, otpauth_url}`、`POST /api/setup/totp {ticket, code}` → `{recovery_codes}` 并登录。
- 登录：`POST /api/admin/login {username, password}` → `{ticket}`；`POST /api/admin/login/totp {ticket, code}` → `{csrf, user}`；`POST /api/admin/logout`；`GET /api/admin/me`。
- 用户：`GET/POST /api/admin/users`，`PUT/DELETE /api/admin/users/{id}`（`{display_name, email, role, disabled, workers: [id], models: {all, list: [{provider_id, model_id}]}}`），`POST /api/admin/users/{id}/reset-password {password}`，`POST /api/admin/users/{id}/reset-2fa`，`POST /api/admin/users/{id}/revoke-tokens`。
- Worker：`GET /api/admin/workers`，`PUT /api/admin/workers/{id} {name, max_permission, users}`，`DELETE /api/admin/workers/{id}`，`POST /api/admin/workers/{id}/upgrade`，worker 的 MCP：`/api/admin/workers/{id}/mcp`（同第 3 节）。注册码：`GET/POST /api/admin/enrollments`（`{name, users, ttl_hours}` → `{id, code, expires_at}`），`DELETE /api/admin/enrollments/{id}`。
- 服务器 MCP：`GET/POST /api/admin/mcp`，`PUT/DELETE /api/admin/mcp/{id}`（`McpServerInput` 加 `{all_users, users: [id]}`）；`GET /api/admin/mcp?scope=user` 查看用户私有的。
- 供应商：`GET/POST /api/admin/providers`（`{name, kind: "opencode_go", api_key}`），`PUT/DELETE /api/admin/providers/{id}`，`POST /api/admin/providers/{id}/refresh`，`PUT /api/admin/providers/{id}/models/{model_id} {enabled}`。
- 联网搜索服务：`GET /api/admin/search` → `{providers: [{id, name, kind, kind_label, key_hint, base_url, enabled, sort, last_ok_at, last_error, last_error_at}], kinds: [{kind, label}]}`；`POST /api/admin/search {kind: "volc_custom"|"volc_global"|"bocha"|"searxng", name?, api_key, base_url?}`（`searxng` 是自建的 SearXNG：`base_url` 必填、`api_key` 选填，填了就以 `Authorization: Bearer <Key>` 发给它，一般由它前面的反向代理校验；实例要在 settings.yml 的 `search.formats` 加 `json`）；`PUT /api/admin/search/{id} {name?, api_key?, enabled?, base_url?}`；`DELETE /api/admin/search/{id}`；`PUT /api/admin/search/order {ids}`（按顺序主备）；`POST /api/admin/search/{id}/test {query}` → `{ok, ms, results | error}`。
- 定时任务：`GET /api/admin/tasks`（全部用户的任务）；`GET /api/admin/tasks/{id}`（同用户端 `GET /api/tasks/{id}`，含 `notes`）；`GET /api/admin/tasks/{id}/data`、`PUT /api/admin/tasks/{id}/notes`、`PUT /api/admin/tasks/{id}/data`、`POST /api/admin/tasks/{id}/data/delete`、`POST /api/admin/tasks/{id}/data/rename` 同第 5 节，对任意用户的任务可用；改动记审计 `task_notes_edit` / `task_data_edit`。
- 审计与统计：`GET /api/admin/sessions?user_id=`，`GET /api/admin/sessions/{id}/messages`，`GET /api/admin/usage?group=user|model|day&from=&to=`，`GET /api/admin/audit?before=&limit=`。
- 设置：`GET/PUT /api/admin/settings {public_host, smtp: {host, port, security: "starttls"|"tls"|"none", username, password, from}}`，`POST /api/admin/settings/smtp-test {to}`。
- 服务器：`GET /api/admin/server`（版本、证书指纹、客户端地址、数据目录、最新版本），`POST /api/admin/server/update`，`POST /api/admin/me/recovery-codes`（重新生成）。

## 11. 智能体、Skills、指令、记忆（docs/platform.md）

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/agents` | 我能用的智能体（分给我的系统智能体 + 我的）`[AgentDef]`，`editable` 表示能不能改 |
| POST | `/api/agents` | 新建个人智能体 `AgentInput` → `AgentDef` |
| GET / PUT / DELETE | `/api/agents/{id}` | 只能改删自己的 |
| GET | `/api/skills` | 我能看到的 Skills `[Skill]`（系统的 + 我的），`enabled` 是我是否启用 |
| POST | `/api/skills` | 新建个人 Skill `SkillInput` |
| GET / PUT / DELETE | `/api/skills/{id}` | 只能改删自己的 |
| PUT | `/api/skills/{id}/enabled` | `{enabled}`：启用 / 停用（系统 Skill 也能对自己停用） |
| GET / PUT / DELETE | `/api/skills/{id}/files/{路径}` | 附件：PUT 的请求体就是文件内容（单个 ≤ 5 MB，合计 ≤ 20 MB） |
| POST | `/api/skills/import` | 请求体为 zip（Claude Code 格式：含 `SKILL.md`，frontmatter 有 `name`、`description`）→ `{id}` |
| GET | `/api/skills/{id}/export` | 导出为同样格式的 zip |
| GET | `/api/memories?q=&type=&agent_id=` | 我的全部记忆（`agent_id=shared` 只看共享的） |
| POST | `/api/memories` | 手工添加 `MemoryInput` |
| PUT | `/api/memories/{id}` | `{type?, title?, content?, pinned?, agent_id?}`（`agent_id: ""` 改为共享） |
| DELETE | `/api/memories/{id}` | |
| POST | `/api/memories/clear` | 清空全部 |
| GET / PUT | `/api/me/memory-settings` | `{auto, background}`；GET 还返回 `server_enabled`、`server_background` |
| GET / PUT | `/api/me/instructions` | `{instructions}` 个人指令（≤ 20 KB） |

- `AgentInput`：`{name, icon, color, description, prompt, model?, permission?, capabilities: {computer, web, draw, memory}, mcp: [id]|null, skills: [id]|null, workers: [id], greeting, examples: [..], all_users, users}`。
- `SkillInput`：`{name, title, description, body, all_users, users}`；`Skill` 另有 `{id, scope, files: [{path, size}], enabled, editable}`。
- `MemoryInput`：`{type: user|feedback|project|reference, title, content, agent_id?, pinned}`；`Memory` 另有 `{id, source: user|model|background|manual, session_id, created_at, updated_at, last_used_at}`。
- 新建会话 `POST /api/sessions` 可带 `agent_id`（创建这个智能体的实例，套用它的默认 worker、档位与能力）、`use_memory`、`contribute_memory`；`PATCH` 可改后两个。
- 管理后台：`/api/admin/agents`、`/api/admin/skills`（含 `/import`、`/{id}/files/{路径}`）同上，多了 `all_users` 与 `users`。Skill 分全局与个人两类，都能增删改查：
  - `GET /api/admin/skills?scope=global`（默认）列全局 Skill；`?scope=user` 列所有用户的个人 Skill，每项多 `owner: {id, username, display_name}`；
  - `POST /api/admin/skills` 请求体加 `scope: "user", owner_id` 时为该用户建个人 Skill（`all_users`、`users` 忽略）；
  - `GET/PUT/DELETE /api/admin/skills/{id}`、`/export`、`/files/{路径}` 对个人 Skill 同样可用（个人 Skill 的 `GET` 多 `owner`）；
  - `POST /api/admin/skills/import?owner_id=<uid>` 导入为该用户的个人 Skill，不带 `owner_id` 导入为全局 Skill。
- 管理后台设置里多了 `global_instructions`、`memory: {enabled, background, idle_minutes, model}`、`max_upload_mb`。

## 12. 引用 worker 上的文件、附件转发

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/workers/{id}/fs?path=` | 浏览那台电脑：`path` 为空列出驱动器（Windows 盘符、macOS / Linux 的 `/` 与挂载点、主目录），否则列目录 → `FsListing {path, parent, entries: [{name, path, is_dir, size, modified, is_drive}], truncated, home}` |

- 发消息 `POST /api/sessions/{sid}/messages` 可带：
  - `refs: [{worker_id, path, is_dir}]`：引用那台电脑上的文件 / 文件夹（那台电脑自动加入会话引用，模型用工具去读）；
  - `deliver_worker: "<worker_id>"`：把这条消息的全部附件（包括图片，原文件）先存到那台电脑的「下载/Limon」目录，结果写在消息的 `delivered: [{attachment_id, worker_id, path, ok, error}]`。
- 附件任何类型都能上传，单个上限默认 100 MB（管理员可调）。大文件由 worker 凭一次性下载令牌从 `/api/worker/download/{token}` 自己下载（带 worker 签名请求头，15 分钟有效，下完核对 SHA-256）。
