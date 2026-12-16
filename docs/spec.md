# Limon 总体方案

Limon 是可以私有部署的 AI 管家：在手机、平板或电脑上对话；大模型在服务器上运行，需要时通过你引用的电脑（worker）执行命令、读写文件、截屏看屏幕、操作鼠标键盘、调用那台电脑上的 MCP 工具；服务器自己也能挂 MCP（搜索等插件），不引用任何电脑时就是纯聊天。

本文是各端共同遵守的契约。接口细节见 [api.md](api.md)，安全设计见 [security.md](security.md)，界面规范见 [ui.md](ui.md)。

## 1. 三类端

| 端 | 作用 | 平台 | 形态 |
|---|---|---|---|
| Server（`limon-server`） | 用户、worker、会话、定时任务、大模型供应商、MCP 的中心；**agent loop 与大模型调用都在这里**；自带网页：根路径 `/` 是网页聊天（所有用户），`/admin` 是管理后台（只给管理员） | Linux、macOS、Windows | 单文件可执行程序：无参数在终端里运行进交互菜单，`run` 前台运行，`install-service` 装成系统服务，`self-update` 自升级。另有有头版 **Limon Server**（Mac 菜单栏 / Windows 托盘 / Linux GTK4 托盘小窗口），只管启停、后台运行、装成服务、打开管理网页 |
| Worker（`limon-worker`） | 工作节点：受服务器指挥控制本机（命令、文件、截屏、鼠标键盘…），以本机身份调用本机配置的 MCP | macOS、Windows、Linux（有头 + 无头） | 单文件可执行程序（无头，命令行 + 服务）；有头版 **Limon Worker**（Mac 菜单栏 / Windows 托盘 / Linux GTK4 托盘），内部调用同一个 `limon-worker` |
| Control（**Limon**） | 对话界面：会话、引用 worker、选模型与 MCP、确认危险操作、定时任务、通知 | macOS、Windows、Linux、安卓、iOS、鸿蒙 | 原生应用，手机与平板两种布局 |

同一台电脑可以同时装 Limon（control）与 Limon Worker，就能用自己的电脑指挥自己。

## 2. 目录

| 目录 | 内容 |
|---|---|
| `crates/limon-proto` | 各端共用的数据结构：HTTP 接口 JSON、WebSocket 消息、server↔worker 协议、发布清单 |
| `crates/limon-crypto` | Ed25519 身份、P-256 校验、主密钥加密、发布签名校验 |
| `crates/limon-net` | 服务器地址解析（`host:port#sha256-<指纹>`）、固定指纹的 TLS、HTTP 与 WebSocket 客户端 |
| `crates/limon-update` | 自升级：查版本、断点下载、验签、替换 |
| `crates/limon-llm` | OpenAI 兼容流式对话客户端（首期 OpenCode Go），服务器用 |
| `crates/limon-mcp` | MCP 客户端（stdio、Streamable HTTP），服务器与 worker 共用 |
| `crates/limon-tools` | 电脑控制工具：命令、文件、截屏、鼠标键盘、剪贴板、进程，worker 用 |
| `server/` | `limon-server`（Rust + axum + SQLite），含 agent loop（`server/src/agent/`）；`server/web` 网页聊天与管理后台（Vue 3 + Vite，打进可执行文件；聊天对话区复用共用渲染器） |
| `worker/` | `worker/cli`（`limon-worker`），`worker/macos`、`worker/windows`、`worker/linux`（有头版界面） |
| `control/` | `flutter`：Limon 客户端六端一套（iOS、安卓、macOS、Windows、Linux、鸿蒙，docs/flutter.md）；`apple/LimonUI`、`windows/Shared`、`linux`：Worker / Server 有头版共用的界面代码；`shared/renderer`：服务器网页聊天的对话渲染器；`shared/browser`：内置浏览器注入脚本 |
| `server-gui/` | `macos`、`windows`、`linux`：Limon Server 有头版 |
| `scripts/` | 构建、打包、图标生成、端到端测试 |

## 3. 连接拓扑

```
Limon（control）──HTTPS + WSS──┐                     ┌──HTTPS──> OpenCode Go（大模型）
                               ├── limon-server ─────┼── stdio / HTTP ──> 服务器的 MCP（搜索等）
管理员浏览器 ──HTTPS（Web 后台）─┘        │            └──HTTP──> 用户私有的 MCP
                                         └──WSS── limon-worker ── stdio / HTTP ──> worker 本机的 MCP
```

- 所有连接都由客户端（control、worker、浏览器）主动连服务器，worker 不用开端口。
- 服务器只监听一个端口（默认 8443，TCP），TLS 1.3。默认自签证书 + 客户端固定指纹，也可以配正规证书（见 security.md），或打开反向代理模式由 Nginx 等提供 HTTPS（见 reverse-proxy.md）。
- 会话内容存在服务器数据库（服务器是自己的）；传输全程 TLS。
- 大模型 Key 只在服务器（加密存库），worker 和客户端永远拿不到。
- 数据库默认 SQLite（单文件，这类负载绰绰有余）；数据库访问集中在 `server/src/db.rs` 一层、SQL 保持可移植，以后可加 MySQL（含初始化向导），首版不做。

## 4. 用户与权限

- 角色：`admin`、`user`。账号只能由管理员在 Web 后台创建，没有注册。第一个管理员在服务器初始化网址里创建（见 security.md 2.1）。
- 管理后台（`/admin`）只给管理员登录，且强制两步验证（TOTP）。所有用户都可以用 Limon 客户端，或用浏览器打开服务器地址使用网页聊天（`/`，功能与客户端一致，安全见 security.md 2.5）。
- 管理员把 worker 分配给用户（多对多）。同一台 worker 可以分给多个用户同时使用；会话属于用户，各看各的；管理员在后台能查看全部会话（审计）。
- 管理员给每个用户设可用模型（全部启用的模型，或指定若干）与可用的服务器 MCP（全局 MCP 各自设「所有用户」或指定用户）。
- 用户自己的两步验证（客户端「设置 → 安全」）：
  - `off`：不用；
  - `login`：登录时要输动态验证码；
  - `launch`：登录时要输，且每次进入 App（冷启动或离开超过设定时间，默认 5 分钟）都要验证，方式用户自选 TOTP 或生物识别（生物识别不可用的设备自动退回 TOTP）。服务器强制执行，见 security.md 2.3。

## 5. Worker

### 5.1 加入服务器

1. 管理员在后台「Worker → 添加」生成一次性注册码（默认 24 小时有效，可设名字、预先分配的用户），形如 `limon-join:<base64url>`，内含服务器地址（带指纹）与一次性令牌。
2. Worker 端：`limon-worker join <注册码> [--name 名字]`，或有头版界面粘贴注册码。worker 生成 Ed25519 身份密钥，连同主机名、系统、架构报给服务器，得到 `worker_id`。
   也可以扫码加入（不用管理员先建注册码）：`limon-worker join --qr [服务器地址]`（不带注册码运行 `limon-worker join` 也一样；没写地址会提示输入，格式同注册码里的地址，可带 `#sha256-` 证书指纹），终端显示二维码，用手机 Limon 首页右上角 + → 扫一扫，在手机上确认（可改名字）后，服务器为扫码人签发 10 分钟有效的一次性注册令牌，worker 自动用它加入，这台 worker 分配给扫码人。二维码 5 分钟过期，过期自动刷新，最多 3 次（docs/api.md 9.1）。交互菜单里有「扫码加入」。
3. 之后 worker 用身份密钥签名服务器给的挑战登录（`/api/worker/ws`），断线自动重连（1 s 起指数退避到 30 s）。
4. 管理员可在后台删除（吊销）worker；吊销后服务器拒绝它的签名，worker 清掉本地凭据回到未加入状态。

### 5.2 运行方式

- 有头（默认）：在用户登录的图形会话里运行，才能截屏、操作鼠标键盘、打开应用。macOS 是 LaunchAgent（程序在 Limon Worker.app 内，系统授权跟着 App 走），Windows 是登录时启动的计划任务（只在当前用户登录时触发、普通权限运行，不用管理员权限就能设置；`--system` 是开机时以 SYSTEM 运行），Linux 桌面是 `systemd --user` 服务（没有 systemd 用 XDG 自启动）。
- 无头（`--system`）：Linux 服务器上的 systemd 系统服务（root），Windows 服务（SYSTEM），macOS LaunchDaemon。没有图形界面的工具（截屏、鼠标键盘）会如实报「本机没有图形会话」。
- 命令：`join [注册码] [--qr] [--name 名字]`、`leave`、`run`、`status [--json]`、`install-service [--system]`、`uninstall-service`、`start-service` / `stop-service` / `restart-service`、`mcp list|add|edit|rm|enable|disable [--json]`、`permission <full|confirm|readonly>`、`logs`、`self-update`、`version`。无参数在终端里运行进交互菜单。
- 本机控制接口：服务运行时在本机回环地址上开控制接口（端口随机，地址和令牌写进数据目录 `control.json`，只有本机同一用户 / root 可读），命令行和有头版界面经它查询状态、改 MCP、改权限；服务没运行时命令行直接改本地配置（下次连上服务器时同步）。

### 5.3 权限档位

| 档位 | 行为 |
|---|---|
| `full`（默认） | 完全信任，不弹确认 |
| `confirm` | 危险操作（删除 / 覆盖文件、结束进程、停服务、关机重启、改系统设置、看不懂的命令、点击「删除 / 发送 / 支付」类按钮）先在 control 端弹确认卡片，所有能看到这个会话的在线客户端都能确认；10 分钟没人确认算拒绝 |
| `readonly` | 只能读：读文件、列目录、搜索、截屏、查系统信息、只读命令（白名单判定） |

- 每台 worker 有**上限档位**（管理员在后台设、worker 本机设，二者取更严）；会话的档位不能高于所用 worker 的上限（按每台 worker 分别取更严）。定时任务同理。
- 风险判定在服务器做；worker 收到工具调用时再按本机上限与**绝对禁止**清单检查一遍（最后一道闸，服务器被攻破也绕不过去）。
- **绝对禁止**（任何档位都拒绝）：格式化或抹掉磁盘、删除系统盘根目录 / 系统目录 / 用户主目录整体、删除或读取 Limon 自己的数据目录与密钥、关闭 Limon Worker 自己。

### 5.4 工具

模型看到的 worker 工具都带 `worker` 参数（worker 名字，会话里引用了哪几台由系统提示告诉模型）：

| 工具 | 说明 |
|---|---|
| `run_command` | 执行命令（macOS / Linux 用 `$SHELL -lc`，Windows 默认 PowerShell，可选 cmd），参数 `command`、`cwd`、`timeout_s`（默认 120，最长 1800）、`shell`；输出超过 64 KB 截取首尾 |
| `read_file` / `write_file` / `edit_file` | 读（`offset`/`limit` 行号，图片文件返回给看图模型）、写、按原文替换；写和改之前把旧文件备份到 worker 数据目录 `backups/`（保留 7 天） |
| `list_dir` / `search_files` | 列目录；按 glob 找文件、按正则搜内容 |
| `move_path` / `delete_path` | 移动 / 改名；删除（进回收站 / 废纸篓，不可用时备份后删除） |
| `list_displays` / `screenshot` | 列显示器；截屏（长边缩到不超过 1568 像素，返回图片给看图模型，返回缩放比例） |
| `mouse` | `move` / `click` / `double_click` / `right_click` / `drag` / `scroll`，坐标是最近一张截图上的像素 |
| `keyboard` | 输入文字或按组合键（如 `cmd+c`、`ctrl+shift+esc`、`enter`） |
| `open` | 用系统默认方式打开网址、文件或应用 |
| `clipboard_read` / `clipboard_write` | 剪贴板文字 |
| `system_info` / `list_processes` / `kill_process` | 系统信息；进程列表；结束进程 |
| `wait` | 等待若干秒（最长 60），用于等界面加载 |
| worker 的 MCP 工具 | 名字 `wmcp__<序号>__<工具名>`（序号对应系统提示里列出的「某台 worker 的某个 MCP」），参数 schema 原样转给模型 |

服务器自带的工具（不需要 worker）：

| 工具 | 说明 |
|---|---|
| `web_search` | 联网搜索（见 7.1）。会话开着「联网搜索」、后台配了搜索服务、智能体允许联网时才有；一轮最多 15 次 |
| `web_fetch` | 服务器自己打开网页：按 Content-Type / meta 识别编码（GBK 等），正文提取（readability）后转 Markdown、去图片，列表页取整页；也读 PDF 与纯文本。每次 2 万字，用 `start` 分段续读，10 分钟内重复读走缓存。只能打开对话里出现过的网址（用户消息、web_search / web_fetch 结果），防止模型被网页注入诱导把资料拼进网址；只连公网地址（解析一次固定 IP，每跳重定向都重查）。不受会话联网搜索开关影响 |
| `browser_*`（17 个） | 内置浏览器：在会话最后发消息的那台设备的 Limon 内置浏览器里打开网页、看快照、点击、输入、填表、截图等（docs/browser.md）。设备开着内置浏览器且在线、智能体允许联网、不是定时任务才有；付款、发送、删除这类操作与执行脚本要用户确认，只读档位只能看不能点 |
| `list_workers` | 列出我能用的 worker（在线状态、系统、是否已引用） |
| `use_worker` | 请求引用一台还没引用的 worker：弹确认，同意后加入本会话引用 |
| 服务器 / 用户私有 MCP 工具 | 名字 `mcp__<序号>__<工具名>` |

截屏、鼠标键盘在 macOS 需要「屏幕录制」与「辅助功能」授权，Limon Worker 有头版首次启动时引导授权。

### 5.5 MCP

三类 MCP 服务器：

| 类别 | 谁配 | 在哪运行 | 谁能用 |
|---|---|---|---|
| 服务器全局 MCP | 管理员在 Web 后台 | 服务器（stdio 在服务器机器上起进程；或 HTTP） | 「所有用户」或指定用户 |
| 用户私有 MCP | 用户在客户端 | 服务器发起 HTTP 连接（只允许 HTTP，不能在服务器上起进程） | 只有自己 |
| worker 的 MCP | worker 本机命令行 / 有头版、Web 后台、被分配了这台 worker 的用户在客户端或在对话里让模型添加 | worker（stdio 在 worker 机器上起进程；或从 worker 发 HTTP） | 能用这台 worker 的用户 |

- 传输：`stdio`（`command`、`args`、`env`、`cwd`）和 `http`（Streamable HTTP，兼容老的 SSE；`url`、`headers`）。
- 配置里的 `env` 与 `headers` 可能含密钥，服务器加密存储，后台和客户端里只显示前 4 位。
- worker 的 MCP 由服务器数据库保存（真源），改动下发给 worker；worker 连上后报告每个 MCP 的状态与工具列表。服务器的 MCP 由服务器自己连接维护。
- **每个会话可以分别设置启用哪些 MCP**：服务器全局 / 私有 MCP 各自开关；引用的每台 worker 的每个 MCP 各自开关。默认全部启用，用户关掉的记在会话里（`disabled_mcp`）。
- MCP 工具调用的风险档：只读档下一律拒绝，确认档下一律确认（除非该 MCP 勾选了「信任，不用确认」）。
- **在对话里管理 worker 的 MCP**：用户在某台 worker 上启动了提供 MCP 的程序后，可以直接让模型接上。普通会话（智能体开了「电脑」能力）里有 `worker_mcp_list`、`worker_mcp_add`、`worker_mcp_update`、`worker_mcp_delete`，改的是和后台同一份配置。地址或命令不清楚时，模型先问用户或在那台电脑上用命令查。
  - 写入前弹确认卡片（`kind = mcp`，逐项列出电脑、名字、方式、地址或命令、请求头 / 环境变量（只显示前 4 位）、是否信任、启用），确认了才保存；只读档（会话或电脑上限）下拒绝。「信任，不用确认」默认不勾，用户明确要求时模型才会勾。
  - 添加或修改后最多等 30 秒 worker 回报连接结果，把状态和提供的工具交给模型；连上的话这一轮下一步就能调用（每一步都重读 MCP 列表）。
  - 操作记审计日志（`worker_mcp_add` / `worker_mcp_update` / `worker_mcp_delete`）。定时任务自己的执行里没有这些工具。

## 6. 会话与 agent loop

- 会话属于用户。字段：标题（第一轮回复结束后由模型看用户的话和回复起名，6–16 字、说清楚在做什么；还看不出主题时先用用户原话并标成待定，第 2、3 轮结束后再起；用户手动改过的不再自动改）、模型（供应商 + 模型，可中途切换）、权限档位、**引用的 worker 列表**（可空，随时增减）、**关掉的 MCP 列表**、状态（`idle` / `running` / `waiting_confirm` / `error`）、来源（`chat` / `task`）。
- agent loop 在服务器运行：用户发消息 → 服务器落库 → 调用模型（流式）→ 解析工具调用 → 判定风险（必要时请求确认）→ 执行（服务器工具 / 服务器 MCP 在本机执行；worker 工具发给对应 worker 执行并等结果）→ 结果交回模型，直到模型不再调用工具，或达到单轮上限（默认 200 步），或被取消。
- 流式事件（文字增量、推理增量、工具调用、工具结果、确认请求、完成、错误）实时推给订阅了这个会话的客户端；完整消息（用户、助手、工具结果）落库。客户端断开不影响运行，回来接着看。
- 一个会话同时只能有一轮在跑；跑的时候用户可以「停止」，也可以继续发消息，分两种（`POST /sessions/{id}/messages` 的 `mode`）：
  - 插话（`steer`，电脑回车 / 手机点发送）：放进这一轮，上一步的工具执行完、下一次调用模型前进入对话，模型按「用户插话」处理；AI 正在收尾回答时收到插话，会接着回应而不结束这一轮。这一轮没来得及读到（如停在等作答的组件上）就和排队一样接着开下一轮。
  - 排队（`queue` 或不填，电脑 Cmd/Ctrl+回车 / 手机长按发送选「完成后再发」）：本轮结束后接着跑。
  - 停止时插话和排队都清掉。
- 引用的 worker 不在线：模型调用它的工具时得到「worker 不在线」的结果，loop 继续；系统提示里标出各 worker 在线状态。
- 模型要用一台分配给用户但本会话没引用的 worker：调 `use_worker` 或直接调它的工具 → 弹确认卡片「引用 worker xxx？」，同意后加入引用并继续执行。
- 上下文压缩：历史估算超过模型上下文窗口的 75% 时，先让模型把较早的部分总结成一段，作为 `compaction` 消息落库，之后只用压缩点之后的历史。
- 图片：用户可以附图（每张最多 10 MB），工具也会产生截图，都存在服务器数据目录；模型不支持看图时，图片以「[图片：文件名，模型不支持看图]」占位；只把最近的 6 张图片发给模型。
- 服务器重启时正在跑的轮次按出错结束（「服务器重启」）。

## 7. 大模型供应商

- 管理员在后台添加供应商，首期类型 `opencode_go`（OpenCode Go）与 `volcengine`（火山引擎方舟），可以添加多个，各自命名（比如「Go 主账号」「方舟」）。
- 添加时填 Key，服务器调 `GET https://opencode.ai/zen/go/v1/models` 拉模型列表；每个模型可单独启用 / 禁用，新拉到的模型默认禁用。可随时「刷新模型」。
- 推理地址取模型的 `api.chat-completions.base_url`（Go 套餐为 `https://opencode.ai/inference/go/openai/v1`）；只有 responses / messages 接口的模型暂不支持，列表里标「暂不支持」且不能启用。
- 请求必须带 `x-opencode-session`（用会话 ID，ASCII）和 `User-Agent: Limon/<版本>`。
- 模型属性：`vision`（`modalities.input` 含图片）、`context`（上下文窗口）、推理开关参数（`reasoning: {enabled}` 与 `thinking: {type}` 都带上）。
- Key 只在服务器（主密钥加密存库），大模型请求都由服务器发出。
- 用量：每次调用记 usage（prompt / completion tokens），后台按用户 / 模型 / 日期汇总。

### 7.1 联网搜索

- 服务商：火山引擎联网搜索 Custom 版（`open.feedcoopapi.com/search_api/web_search`，国内内容，支持时间范围、站点限定、权威度）、Global 版（`…/global_search`，全球站点，只能用按量后付费 Key，不支持时间与站点限定）、博查 Web Search（`api.bocha.cn/v1/web-search`）。都用 `Authorization: Bearer <Key>`。
- 管理员在后台「联网搜索」添加多个并排顺序；搜索时按顺序主备，欠费、限流、超时、报错自动换下一个，失败原因记在服务商上（后台显示），全部失败时把中文原因交给模型。Key 加密存储（`search:<id>`）。
- 会话设置「联网搜索」开关，新会话默认打开；`/api/me` 的 `web_search_available` 告诉客户端服务器有没有可用的搜索服务（没有就不显示开关）。
- 模型拿到带编号的结果（标题、网址、站点、发布时间、权威度、摘要），系统提示要求用到搜索内容时用 Markdown 链接注明来源、不编造网址。

## 8. 定时任务

- 用户在客户端「定时任务」里创建（管理员在后台能看全部）：名字、引用的 worker（可多台，也可一台不选）、模型、提示词、档位、计划、错过时的处理、通知方式、启用开关。
- 计划三种：cron（5 段，带时区，默认服务器时区）、每隔 N 分钟（最少 5）、指定时间执行一次。界面给常用预设（每天几点、每周几几点、每小时）。
- 到点由服务器调度，在一个来源为 `task` 的会话里把提示词作为一条用户消息开跑。会话有两种用法（任务的「会话」设置）：
  - **沿用同一个会话**（新建任务的默认值，表单和聊天里建的都一样）：第一次执行新建一个会话（标题就是任务名，引用任务的 worker），以后每次都接着这个会话执行，能看到之前的对话；这个会话被删掉了，下一次执行自动新建一个，之后沿用新的。每次执行前把会话的模型、引用的 worker、档位、MCP 开关对齐到任务现在的设置。到点时这个会话正在跑（比如用户正在里面聊），本次跳过并记录。
  - **每次新开**：每次新建一个会话（标题「任务名 · 时间」）。
  - 已有任务从「每次新开」改成「沿用」时：接着最近一次执行留下的那个会话（还在的话），并把它的标题从「任务名 · 时间」改成任务名（用户自己改过标题的不动）；最近那次的会话已经删了，就等下一次执行新建。更早的会话不动。
- 引用的 worker 有不在线的：`catch_up`（等都上线后补跑一次，默认）或 `skip`（跳过，记一条「已跳过」）。没有引用 worker 的任务总能执行。同一任务上一次还没跑完时本次跳过并记录。
- 每次执行记在任务的执行记录里：开始 / 结束时间、结果（成功 / 失败 / 跳过 / 取消）、会话链接、最后一条助手回复的摘要。
- 客户端可以「立即执行一次」。

### 8.1 在聊天里建和管定时任务

定时任务每次执行都是一轮完整的 agent（大模型思考、调服务器 / worker 的 MCP、在 worker 上跑脚本），适合要判断的活（比如每天去影视库搜片、挑对的、存到网盘指定位置）。除了「定时任务」页的表单，用户可以直接跟 AI 聊：

- 普通会话（不是定时任务自己的会话）里有这些服务器工具：`task_list`（列出我的定时任务）、`task_get`（看一个任务的全部设置、笔记、数据表、最近几次执行）、`task_create`、`task_update`、`task_delete`、`task_run`（立即执行一次，只在用户要求时调用）、`task_runs`（执行记录）。任务用 id 或名字指定。
- `task_create` / `task_update` / `task_delete` 不直接生效：先在聊天里弹确认卡片（`kind = task`，逐项列出名字、计划、电脑、档位、模型、提示词等，修改时标出改前改后），用户点确认才写入；拒绝时 AI 收到「用户拒绝了」，接着跟用户聊。新建后不自动试跑，用户要试再让 AI 调 `task_run`。
- 新建时：模型默认用当前会话的模型，档位默认用当前会话的档位，电脑写 worker 的名字；计划三种写法同上（一次性时间写服务器时区的本地时间）。
- 任务记下「管理会话」：在哪个会话里建的就是哪个；它被删了以后，下次在别的会话里改这个任务，就换成那个会话。
- 表单和聊天改的是同一份任务，两边随时都能改。
- 和 Skill 一起用（docs/platform.md 2）：用户可以先让 AI 用 `skill_create` 把做法存成个人 Skill，再 `task_create`。prompt 里写「先调用 use_skill，名字是 …」，并带上用过的电脑。会随时间增减的清单（还在连载的剧之类）用 `task_data_put` 放进这个任务的数据表，不要写进 prompt；某一项不用了就 `task_data_delete`。执行时这轮 AI 看得到已启用的 Skill，也能调用任务所引用电脑上的 MCP。没人看着时要调用插件或写文件，档位用 `full`（确认卡片上能看到）。

### 8.2 任务笔记与数据表

每个任务有自己独立的存储，只有这个任务能用（执行时）和它的主人能看能改（聊天里或任务页）：

- **笔记**：一段文字（最多 2 万字），记跨次要记住的事（比如「用户不要某部剧了」「上次搜到第几集」）。每次执行时放进系统提示词。
- **数据表**：像数据库表一样存结构化数据。一个任务最多 50 张表，共 1 万行；每行有一个 `key`（同表内唯一，用来更新同一行）和一个 JSON 对象，单行不超过 16 KB。比如「剧集」表存每部剧的名字、状态、已存到第几集、网盘路径。
- 执行时的工具（只对本任务）：`task_notes_write`（整段改写笔记）、`task_data_query`（按表查，可按关键词过滤、分页）、`task_data_put`（按 key 新增或整行替换，一次最多 100 行）、`task_data_delete`（按 key 删）。系统提示词里列出有哪些表、各多少行。
- 聊天里用同样的工具加 `task` 参数，能看、能改某个任务的笔记和数据（「后天那部剧不要了」），不弹卡片。
- 任务页显示笔记和各表内容，主人也能手动编辑：改笔记，按表新增、编辑（内容必须是 JSON 对象）、删除行，删除整表，重命名表（docs/api.md 5）。管理员在管理后台对任意用户的任务同样可以查看和编辑（记审计）。删任务连带删掉笔记和数据。
- 定时任务自己的会话里没有 `task_create` 这类管理工具，也没有 `skill_create` 这类改 Skill 的工具，防止任务改自己、改别的任务或改 Skill。执行时若系统提示里有用得上的 Skill，先 `use_skill` 再做；数据表中的行就是待处理清单，删掉的行以后不再处理。

### 8.3 结果发回管理会话

每次执行结束（成功、失败），除了按设置发通知，还在任务的管理会话里插一条结果卡片：任务名、时间、结果、最后一条回复的摘要、「查看这次执行」（打开执行会话）。用户在那里接着跟 AI 聊、接着改任务；AI 在下一轮能看到这些结果（作为系统消息给模型）。

- 管理会话已删除、不存在、或就是这次执行用的会话时不发，也不报错；顺手清掉记录的管理会话，执行和通知照常。
- 管理会话正在跑一轮时照样插入，不打断它。

## 9. 通知

- 种类：定时任务完成、定时任务失败、需要确认（危险操作或引用新 worker）、会话出错。
- 渠道：
  - 客户端在线：服务器经事件流推送，客户端弹系统通知（App 在前台且正看着那个会话时不弹），列表显示未读角标；
  - 邮件：管理员在后台配 SMTP（主机、端口、TLS 方式、账号、密码、发件人），给用户填邮箱；用户在客户端「设置 → 通知」按种类勾选是否发邮件（默认只有任务失败和需要确认发邮件）。
- 不接苹果、谷歌、华为推送。

## 10. 自升级与发布

- 版本号 `0.1.<n>`，同一次构建所有组件版本相同。
- 发布在 GitHub Releases（`LemonITCN/limon`），官网镜像同步一份。每个发布带 `SHA256SUMS.txt` 与三份签名：`SHA256SUMS.txt.server.sig`、`.worker.sig`、`.control.sig`，分别由 server、worker、control 三把 Ed25519 发布密钥签（各组件只认自己那把公钥，公钥编进程序）。
- 官网镜像 `https://product.lemonit.cn/limon/releases/`：官网的启动器定时同步 GitHub Release（`v*` 标签）的全部文件，最新版本的文件到齐后才写 `current.json`（`{"schema":1,"product":"Limon","version":"0.1.0","tag":"v0.1.0","publishedAt":"…","dir":"0.1.0/","notes":"…","files":[{"name":"SHA256SUMS.txt","size":1234},…]}`），文件地址为 `<镜像地址><dir><URL 编码的文件名>`。官网 404 表示还没有，不算出错。
- 查新版本（`crates/limon-update/src/source.rs`）：每次同时查官网 `current.json` 与 GitHub 发布列表，只认正式版（`v` 开头、没有 `-` 预发布后缀），取版本号大的；一样新时用官网（国内快）；一边查失败用另一边，两边都失败（或官网没有而 GitHub 查不了）才报错。用官网版本时每个文件（含 `SHA256SUMS.txt` 与 `.sig`）都带备用地址 = GitHub 同一标签下的同名文件，官网下载失败或校验 / 验签不对就改从 GitHub 重下。两边都用编进程序的同一把公钥验签，镜像改不了内容。
- 官网地址默认如上，服务器设置 `update_portal` 可改（空串不查官网，暂无后台界面），环境变量 `LIMON_UPDATE_PORTAL` 优先（`off` 关闭）。只允许 https，本机 127.0.0.1 / localhost 可用 http 便于测试。
- 服务器每小时按上面的规则查一次，验签后把 worker 与桌面 control 的安装包镜像到数据目录，供 worker 和客户端经服务器下载（`/api/update/*`），所在网络连不上外网也能升级。worker 和 control 客户端（Mac、Windows、Linux、安卓；iOS、鸿蒙只提示有新版本）另外自己也查官网与 GitHub：三处取最新版本，同一版本按服务器 → 官网 → GitHub 的顺序下载，前一处失败换下一处（服务器还没同步到新版时直接从官网升），都要验各自的发布签名。服务器本身没有更上一级，`self-update` 查官网与 GitHub。网页端由服务器提供，随服务器升级。服务器自己 `self-update` 或后台「升级服务器」同样按上面的规则取版本与下载。
- Limon Server 有头版不自动升级，「检查更新」同样两边都查取新的，提示新版本时打开官网下载页 `https://product.lemonit.cn/limon/`（官网查不到、用的是 GitHub 版本时打开 GitHub 发布页）。
- worker（命令行版和三端 Limon Worker 有头版）默认自动升级：每小时经服务器查一次，有新版本先下载、验签、试跑 `version` 放好，空闲（没有正在执行的工具调用且超过 1 分钟）时替换并重启；正在工作时等空闲，或由用户在界面点「立即升级」、管理员在后台对单台 worker 点「立即升级」马上换。有头版整包替换（Linux deb 由界面弹系统密码框安装）。可以在设置里关掉自动升级。详见 [worker-update.md](worker-update.md)。
- 桌面 control 启动时与每 6 小时查一次，提示「有新版本」，点了下载验签后替换重启。安卓下载 APK 交给系统安装器；iOS、鸿蒙只提示。

## 11. 签名（永不更换）

| 用途 | 形式 | 存放 |
|---|---|---|
| server / worker / control 发布签名 | 三把 Ed25519 | `LIMON_SERVER_RELEASE_KEY` / `LIMON_WORKER_RELEASE_KEY` / `LIMON_CONTROL_RELEASE_KEY` |
| 安卓 APK | keystore（RSA 4096，有效期 30 年） | `LIMON_ANDROID_KEYSTORE_BASE64` / `_PASSWORD` / `LIMON_ANDROID_KEY_ALIAS` / `LIMON_ANDROID_KEY_PASSWORD` |
| macOS 代码签名 | 自签代码签名证书（30 年），三个 App 同一身份，系统授权升级后保留 | `LIMON_MACOS_CERT_P12` / `_PASSWORD` / `LIMON_MACOS_SIGN_IDENTITY` |
| Windows 代码签名 | 自签代码签名证书（30 年） | `LIMON_WINDOWS_CERT_PFX` / `_PASSWORD` |

- 全部在 GitHub Secrets；维护者本机备份在仓库 `.secrets/`（已 gitignore，绝不提交）。
- CI 缺任何一把密钥时构建失败，不退回调试签名；安卓构建后核对证书 SHA-256 与 `docs/signing.md` 登记的指纹一致，发布签名的公钥与编进程序的公钥一致。
- iOS 出未签名 IPA；鸿蒙 HAP 要华为颁发的证书，在本机用 `scripts/build-control-flutter.sh ohos` 打包（docs/release.md）。

## 12. 数据存储时长

管理员在后台「设置 → 数据存储」选一种，对所有用户生效（按每个用户各自计算，从最老的会话开始删）：

| 方案 | 说明 |
|---|---|
| 永久保存（默认） | 不自动删除 |
| 保留 N 天 | 最后更新时间早于 N 天前的会话删除 |
| 每人最多 N 个会话 | 超过时删这个用户最老的会话 |
| 每人最多 N GB | 这个用户的会话数据（消息 + 图片附件）超过时，从最老的会话删起 |

- 每小时检查一次；正在运行的会话、置顶的会话不删；定时任务沿用的会话按普通会话处理。
- 删除会话连带删除消息、附件文件；定时任务的执行记录保留，链接显示「会话已删除」。

## 13. 数据库

- 默认单个 SQLite 文件（WAL 模式），所有写入经一条串行写队列，读并发。这个系统每秒只有个位数写入（消息、事件落库），单库不会有写冲突；不拆多库，以免破坏跨表事务和以后的迁移。
- 表结构只用 SQLite 与 MySQL 都支持的类型与写法（TEXT / INTEGER / BLOB，ID 用 UUID 字符串，时间用毫秒整数，JSON 存 TEXT）。
- 以后支持 MySQL 时提供批量迁移：`limon-server db migrate --to "mysql://用户:密码@主机/库"`（或后台向导填连接信息），停服务后按表成批复制、核对行数，成功后改配置指向 MySQL。

## 14. 多模态、画图与渲染

- 上传：输入区可加图片和其他文件。图片直接给看图模型（不支持看图的模型给占位说明）；PDF、Word（docx）、表格（xlsx / csv）、文本与代码文件由服务器提取文字后放进消息（最多 200 KB 文字）；其他格式只附文件名与大小，模型可在引用的 worker 上处理时由服务器转存（`upload_to_worker` 工具）。
- 画图两种方式：
  1. 聊天中模型调用服务器工具 `generate_image`（提示词、尺寸、可选参考图），用管理员在后台设的默认画图模型出图，图片作为工具结果显示在对话里；
  2. 在模型选择里直接选画图模型（模型标记为「画图」），发出的文字即提示词，附带的图片作参考图，回复就是生成的图片。
- 渲染：六个客户端共用一套 HTML/JS 消息渲染器（`control/shared/renderer`，打进各客户端，在内嵌网页视图里显示消息内容，外围界面仍是原生）。支持 Markdown（表格、任务列表、代码高亮与复制）、LaTeX 公式、Mermaid 图、SVG、HTML（在隔离沙箱 iframe 中运行：禁止网络、禁止访问父页面与存储，可切换「预览 / 源码」）。

## 15. 高危操作（三层）

1. **绝对禁止**（worker 强制，任何档位都拒绝）：格式化 / 抹掉磁盘、改分区表、删系统盘根目录、系统目录、整个用户主目录、Limon 自己的数据目录与密钥。
2. **强制确认**（即使「完全信任」也弹确认）：关机 / 重启 / 注销、一次删除大量文件（目录内超过 100 个文件或 1 GB）、修改系统设置与注册表、结束系统进程、修改系统账号与密码、修改防火墙与网络配置、安装或卸载系统软件包。
3. **提示词劝阻**：系统提示词要求模型遇到这类请求先说明后果、提醒风险、确认用户真的需要，再执行。
