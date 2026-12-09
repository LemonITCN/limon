# 对话渲染器与桥接协议

服务器网页聊天（server/web）的对话区用这个网页渲染器（`control/shared/renderer`，构建成单个文件 `renderer.html`）。Limon 客户端已改为 Flutter 原生绘制（docs/flutter.md），不再使用它；下文「宿主」指嵌入它的网页。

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
| `mediaChunk(id, b64, done)` | 附件 ID、这一块的 base64（不带 `data:` 前缀）、是否最后一块 | 回应 `needMedia`：按顺序分块送（每块原始数据 1 MB 左右，base64 后约 1.4 MB），最后一块 `done = true`（可以是空字符串） |
| `mediaFailed(id, reason)` | 附件 ID、中文原因 | `needMedia` 下载失败 |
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
| `needMedia` | `id` | 查看器要播放视频附件（不超过 50 MB）：用 `GET /api/attachments/{id}` 下载完整文件，用 `mediaChunk` 分块送回，失败调 `mediaFailed`。不要缓存在内存里 |
| `saveImage` | `name`、`mime`、`data`（base64） | 查看器里保存网页生成的图片（SVG、流程图转成的 PNG）：桌面弹保存对话框（默认文件名用 `name`），手机存到相册（没有相册权限时走系统分享）。附件图片的保存仍发 `download` |
| `confirm` | `id`、`approve` | `POST /api/sessions/{sid}/confirm` |
| `retry` | | 重发最后一条用户消息 |
| `loadMore` | | 加载更早的消息，再 `prependMessages` |
| `copy` | `text` | 写系统剪贴板并提示「已复制」 |
| `openLink` | `url` | 用系统浏览器打开（只会是 http / https） |
| `download` | `id`、`name` | 下载附件保存到本地（桌面弹保存对话框，手机走系统分享） |
| `scrolled` | `atBottom` | 用于显示原生的「回到底部」按钮（可选，网页自己也有） |
| `uiAnswer` | `id`、`value` | 用户在交互组件上作答：`id` 是组件 ID（`ui_` 开头），`value` 是作答内容（结构见 docs/ui-components.md 3）。宿主调 `POST /api/sessions/{sid}/ui/{id}/answer`，请求体 `{value}`；成功后服务器推来的组件消息更新与用户消息照常 `upsertMessage`，失败时调 `uiAnswerFailed(id, 原因)`。渲染器点了之后显示「提交中」，直到收到带 `answer` 的组件消息或 `uiAnswerFailed` |

## 查看器

对话里的图片（附件、工具截图、Markdown 里的 `data:` 图片）、`svg` 代码块、流程图、不超过 50 MB 的视频附件，点了都在渲染器自己的全屏查看器里打开（`src/viewer.ts`），各端不需要原生看图界面：

- 同一条消息（或同一个工具步骤）里的图片、视频按顺序排成一组，左右滑动 / 方向键 / 两侧箭头切换，顶部显示「名字 2 / 4」。
- 双指捏合、滚轮（触控板捏合）、双击放大（最多 8 倍），放大后可拖动；手机上下滑或点一下关闭，电脑点图片外面或按 Esc 关闭。
- 附件图片先显示缩略图，同时 `needImage {thumb: false}` 要原图。视频用 `needMedia` 分块拿到后在查看器里播放；超过 50 MB 的视频仍是文件条，点了 `download`。
- 保存：附件发 `download`；SVG、流程图按长边至少 2048 像素转成 PNG（透明底按当前主题背景色填充）发 `saveImage`。
- 测试：`python3 scripts/test_renderer_viewer.py`（先 `scripts/build-renderer.sh`）。

## 安全

- 网页内容安全策略：`default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; media-src blob:; font-src data:; frame-src about: blob:`，不能联网。
- Markdown 里的原始 HTML 经 DOMPurify 清理；`html` 代码块在 `sandbox="allow-scripts"` 的 iframe（`srcdoc`）里预览，iframe 内同样禁止联网、不能访问宿主与存储；`svg` 代码块作为 `<img>` 显示（不执行脚本）。
- 宿主要拦截网页里所有导航（只允许加载 renderer 自己），链接一律走 `openLink`。
