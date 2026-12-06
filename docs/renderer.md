# 对话渲染器与桥接协议

六个客户端的**会话页对话区**都用同一个网页渲染器（`control/shared/renderer`，构建成单个文件 `renderer.html`，打进各客户端的资源里，离线可用）。外围的会话列表、顶栏、输入区、设置等是原生界面。

构建：`scripts/build-renderer.sh`（需要 Node 20+），产物复制到各端资源目录（见脚本），不入库。

## 宿主（原生）→ 网页

宿主在网页加载完、收到 `ready` 后，调用全局函数 `window.limon.<方法>(参数)`（参数是 JSON 可序列化对象；各平台用 evaluateJavaScript / ExecuteScriptAsync / runJavaScript，参数用 `JSON.stringify` 后拼进去）：

| 方法 | 参数 | 说明 |
|---|---|---|
| `setTheme(t)` | `{dark: bool, platform: "macos"|"windows"|"linux"|"android"|"ios"|"harmony", fontSize: number, compact: bool}` | 主题与平台（字体、圆角按平台微调）；`compact` 为手机布局 |
| `setWorkers(map)` | `{<worker_id>: "名字"}` | 工具卡片上显示在哪台电脑 |
| `setMessages(list, hasMore)` | `[Message]`、`bool` | 整体替换（打开会话、重连后）；`hasMore` 表示上面还有更早的 |
| `prependMessages(list, hasMore)` | 同上 | 加载更早的消息 |
| `upsertMessage(m)` | `Message` | 新消息或替换同 id 的（收到 `message` 事件时调用；会自动清掉对应的流式临时内容） |
| `event(e)` | `SessionEvent` | 直接把事件流里的 `event` 交给它：`run_started`、`text_delta`、`reasoning_delta`、`tool_call`、`tool_result`、`confirm`、`confirm_resolved`、`run_finished` |
| `setImage(id, dataUrl)` | 附件 ID、`data:` URL | 回应 `needImage` |
| `setPendingConfirm(c)` | `ConfirmInfo` 或 `null` | 打开会话时已有的待确认项 |
| `setBusy(b)` | `bool` | 会话是否在运行（显示末尾的「正在思考」） |
| `setAssistant(a)` | `{name, color?}` | 回复者：每轮回复开头显示头像与名字，运行中头像会跳动。默认智能体传 `{name: "Limon"}`（显示柠檬宝宝，不调用时也是它）；自定义智能体传名字与颜色名（docs/platform.md 1.1，显示首字色块） |
| `uiAnswerFailed(id, reason)` | 组件 ID、原因文字 | 交互组件作答失败（作答接口报错、网络断开）：组件恢复可操作，下方显示原因；成功时不用调，宿主照常 `upsertMessage` 推来带 `answer` 的组件消息即可（docs/ui-components.md） |
| `scrollToBottom()` | | |
| `clear()` | | 新会话的空白态 |

`Message`、`SessionEvent`、`ConfirmInfo` 的结构见 docs/api.md。

## 网页 → 宿主

网页调用 `post(obj)`，按平台自动选择通道：

| 平台 | 通道 |
|---|---|
| macOS、iOS（WKWebView）、Linux（WebKitGTK） | `window.webkit.messageHandlers.limon.postMessage(JSON 字符串)` |
| Windows（WebView2） | `window.chrome.webview.postMessage(JSON 字符串)` |
| 安卓（WebView） | `window.LimonAndroid.postMessage(JSON 字符串)`（`addJavascriptInterface`） |
| 鸿蒙（ArkWeb） | `window.limonHarmony.postMessage(JSON 字符串)`（`javaScriptProxy`） |
| 网页聊天（服务器自带的网页） | 渲染器以同源 iframe 嵌入（`/renderer.html`），`window.parent.postMessage({limonRenderer: JSON 字符串}, 本站源)`；宿主监听 `message` 并核对 `event.origin` 与 `event.source`，调用方法用 `iframe.contentWindow.limon.<方法>()` |

消息（都是 JSON 字符串）：

| type | 字段 | 宿主要做的 |
|---|---|---|
| `ready` | | 网页就绪，可以调用上面的方法 |
| `needImage` | `id`、`thumb` | 用 `GET /api/attachments/{id}`（`thumb` 为真时加 `?thumb=1`）下载，再 `setImage` |
| `openImage` | `id`、`name` | 原生全屏看图（可缩放、保存） |
| `confirm` | `id`、`approve` | `POST /api/sessions/{sid}/confirm` |
| `retry` | | 重发最后一条用户消息 |
| `loadMore` | | 加载更早的消息，再 `prependMessages` |
| `copy` | `text` | 写系统剪贴板并提示「已复制」 |
| `openLink` | `url` | 用系统浏览器打开（只会是 http / https） |
| `download` | `id`、`name` | 下载附件保存到本地（桌面弹保存对话框，手机走系统分享） |
| `scrolled` | `atBottom` | 用于显示原生的「回到底部」按钮（可选，网页自己也有） |
| `uiAnswer` | `id`、`value` | 用户在交互组件上作答：`id` 是组件 ID（`ui_` 开头），`value` 是作答内容（结构见 docs/ui-components.md 3）。宿主调 `POST /api/sessions/{sid}/ui/{id}/answer`，请求体 `{value}`；成功后服务器推来的组件消息更新与用户消息照常 `upsertMessage`，失败时调 `uiAnswerFailed(id, 原因)`。渲染器点了之后显示「提交中」，直到收到带 `answer` 的组件消息或 `uiAnswerFailed` |

## 安全

- 网页内容安全策略：`default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; frame-src about: blob:`，不能联网。
- Markdown 里的原始 HTML 经 DOMPurify 清理；`html` 代码块在 `sandbox="allow-scripts"` 的 iframe（`srcdoc`）里预览，iframe 内同样禁止联网、不能访问宿主与存储；`svg` 代码块作为 `<img>` 显示（不执行脚本）。
- 宿主要拦截网页里所有导航（只允许加载 renderer 自己），链接一律走 `openLink`。
