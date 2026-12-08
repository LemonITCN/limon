# worker 内置浏览器

control 的内置浏览器（docs/browser.md）跑在用户手上的设备里；worker 内置浏览器跑在 worker 那台电脑上。用途：人在公司，通过 control 和 AI 对话，让家里的 worker 以家里的网络身份打开路由器后台、米家自动化极客版、NAS 页面，帮你操作、截图。

## 1. 用户口径（已拍板）

- **内核**：worker 先找电脑上已装的 Chrome / Edge / Chromium，用 Chrome 调试协议（CDP）控制；都没有就自动下载一份 Chrome for Testing（国内镜像 npmmirror 优先），放在 worker 数据目录。
- **窗口**：默认后台运行（无窗口，不打扰家里用电脑的人）；worker 设置里可以改成「显示浏览器窗口」。没有图形界面的 worker（系统服务、Linux 服务器）只能后台运行。
- **独立配置**：worker 数据目录下的 `browser/profile`，与电脑上日常用的浏览器隔离，登录态长期保留；worker 设置里「清除浏览器数据」。
- **逐站授权弹到 control**：AI 第一次在 worker 上访问某个网站（主机名去掉 www.，带端口时带端口，如 `192.168.1.1`、`nas.local:5000`），control 对话里弹确认卡片〔仅这次〕〔本会话〕〔一直允许〕〔拒绝〕。「一直允许」记在 worker 上，worker 设置里可以查看、删除。
- **只看截图 + 安全填密码**：control 上看 AI 每一步的截图（工具结果里的图片）。需要账号密码、验证码时，模型调用 `browser_fill_secret`，control 弹「填写登录信息」卡片：
  - 有密码框时：列出这个网站（`主机名:端口`）保存过的账号，选一个；或「新建」填用户名、密码，默认勾选「保存」。
  - 只有验证码 / 短信码这类：一个输入框，不保存。
  - 填的内容经服务器直接送进 worker 浏览器的输入框，**不进对话记录，模型看不到**。
- **保存的账号密码存在服务器**：按用户 + `主机名:端口` 保存，用服务器主密钥加密。control 设置「已保存的网站密码」可以查看（网站、用户名）、删除；密码不回显。
- 敏感操作确认、只读档位、不执行网页里的指令等规则与 control 内置浏览器相同（docs/browser.md 4.3）。

## 2. 模型怎么用

浏览器工具还是那 17 个 `browser_*` 加 `browser_fill_secret`，多一个 `worker` 参数：

- 会话引用了开着浏览器的 worker 时，`browser_*` 工具带 `worker` 参数（枚举：引用的、在线的、开着浏览器的 worker 标签，再加「本机」表示 control 设备，如果它的内置浏览器可用）。不填 = 本机；本机不可用时必填。
- `browser_fill_secret {worker?, fields: [{ref, kind: username|password|code|text, label?}], summary}`：请用户填写。只有 worker 浏览器有这个工具（control 本机浏览器用户自己在面板里填）。

## 3. 协议

### 3.1 worker 上报

`WorkerHello` 加 `browser: {enabled, engine, headed, can_show, running}`（`engine`：已装浏览器的路径，或「第一次使用时自动下载 Chrome」；`can_show`：有图形界面，能显示窗口；`running`：浏览器进程正在运行）。设置改动、浏览器启动或关闭时发 `BrowserStatus {browser}`。`WorkerInfo` 加 `browser: bool`（在线且开着）。

### 3.2 执行

服务器 → worker：`ToolCall { tool: "browser", args: {tool, args, session_sites: [..], add_always?: "site", secret_fields?: [...]}, permission }`。

- `tool`：同 control（navigate、click…），外加内部命令 `fill_secret`（只由服务器在用户填写卡片后发出）。
- `session_sites`：本会话已授权的网站（服务器内存里记，按会话 + worker）。
- `add_always`：用户刚点了「一直允许」，worker 先把它记进本机列表。

worker → 服务器：`ToolResult { ok, text, images: [截图], meta }`。

- 要访问没授权的网站：worker 不打开，回 `ok: false, meta: {need_site: "site", url: "完整网址"}`（点击 / 回车导致的跨站跳转同样拦下并中止）。服务器弹授权卡片，用户允许后服务器把 `site` 加进授权，再发一步 `navigate {url}` 打开它（POST 表单无法重放，模型会被告知「已打开，表单需要重新提交」），拒绝则把「用户没有允许访问 site」交给模型。
- `meta.url`、`meta.title`：当前页面。
- `fill_secret`：`args.secret_fields: [{ref, value}]`，worker 填完回「已填写：用户名、密码」（不带值），结果文字里快照的密码框只显示 `••••`。

### 3.3 确认卡片加选项

`ConfirmInfo` 加 `choices: [{value, label, primary?, danger?}]`（为空就是老的同意 / 拒绝）；`POST /api/sessions/{id}/confirm` 加 `choice`。网站授权卡片：`kind: "browser_site"`，choices `once` / `session` / `always` / `deny`。客户端按 choices 画按钮；老客户端点同意按 `once`。

### 3.4 填写登录信息卡片

`ConfirmInfo` 再加 `secret: {origin, fields: [{kind, label}], saved: [{id, username}]}`，`kind: "browser_secret"`。客户端画：网站名、字段；有密码字段时账号单选列表 + 「新建」（用户名、密码输入框、「保存这个账号」勾选，默认勾选）；其余字段一个个输入框。提交 `POST /api/sessions/{id}/secret {confirm_id, credential_id?, username?, password?, save?, values?: {字段序号: 值}}`；取消走原来的 `confirm {approve: false}`。

### 3.5 保存的密码

- `GET /api/me/credentials` → `[{id, origin, username, created_at, last_used_at}]`
- `DELETE /api/me/credentials/{id}`

## 4. worker 端

- 设置（`worker.json` 的 `browser`）：`enabled`（默认 true）、`headed`（默认 false）、`always_sites: []`。
- 命令行：`limon-worker browser status|enable|disable|show-window on|off|sites|remove-site <site>|clear-data`；本机控制接口 `GET /browser`、`PUT /browser {enabled?, headed?}`、`DELETE /browser/sites/{site}`、`POST /browser/clear`，三端界面外壳调它们。
- 内核：`browser::Engine` 懒启动，第一次调用时找 / 下载内核并启动（`--remote-debugging-port=0 --user-data-dir=<profile>`，后台时 `--headless=new`，窗口 1280×800），读 `DevToolsActivePort` 连浏览器级 CDP WebSocket，用 `Target.attachToTarget {flatten:true}` 管理标签页（最多 8 个）。
- 每个标签页：`Page.addScriptToEvaluateOnNewDocument`（共享 agent.js）、`Runtime.evaluate {awaitPromise: true}` 调 `__limonAgent.exec`、`Page.captureScreenshot {format: jpeg}`、`Page.javascriptDialogOpening` 挂起弹窗、`Fetch.enable {patterns: [{resourceType: Document}]}` 拦主文档请求做授权检查、`Browser.setDownloadBehavior {deny}` 禁止下载、`Target.targetCreated` 接管新窗口为新标签。
- 启动参数另有 `--disable-popup-blocking`：AI 的点击是脚本合成的，不关弹出窗口拦截的话 `target=_blank` 链接打不开。新窗口靠浏览器级 `Target.setAutoAttach {waitForDebuggerOnStart: true, flatten: true}` 接管：先发 `Page.enable`、注入脚本、`Fetch.enable`，再一起发 `Runtime.runIfWaitingForDebugger`（必须一起发，挂起的新窗口在放行前不回应前面的命令）。新窗口成为当前标签页，结果里说明「页面打开了新标签页 [n]」；已有 8 个时关掉新窗口并说明。
- 授权拦截用 `Fetch.failRequest {errorReason: "Aborted"}`：被拦的跳转不提交，页面留在原处（不会变成错误页）。
- 标签页的标题、网址在每一步结束时用 `Target.getTargets` 刷新（标签页事件里的标题常常还是网址）。
- 闲置 10 分钟关掉浏览器进程（登录态在配置目录里），下次调用再启动。设置里关闭「允许 AI 使用浏览器」或切换窗口模式时立刻关掉浏览器。
- 本机实测：`cargo test -p limon-worker live_chrome -- --ignored --nocapture`（用电脑上的 Chrome，起两个本地网页当两个网站，走一遍授权拦截、密码框拒绝、填写登录信息、弹窗、截图、新窗口、跨站拦截、只读档位、一直允许）。
