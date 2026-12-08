# 客户端开发说明（control / Worker 有头版 / Server 有头版）

## 三类桌面 / 手机应用

| 应用 | 平台 | 作用 | 怎么和内核打交道 |
|---|---|---|---|
| **Limon**（control） | macOS、Windows、Linux、安卓、iOS、鸿蒙 | 对话、worker、定时任务、通知、设置（docs/ui.md） | `crates/limon-client`（uniffi 导出；鸿蒙经 napi 适配层） |
| **Limon Worker**（有头版） | macOS（菜单栏）、Windows（托盘）、Linux（托盘 + GTK4 小窗口） | 加入服务器、显示连接状态、本机 MCP 列表与增删改、本机权限上限、装成登录自启、查看日志、macOS 引导「屏幕录制 / 辅助功能」授权 | 应用包里带 `limon-worker` 程序，界面调用它的命令行：`status --json`、`join <码>`、`leave`、`install-service`、`uninstall-service`、`restart-service`、`mcp list --json`、`mcp add …`、`mcp rm`、`mcp enable/disable`、`permission <级别>`、`logs`、`self-update`（见 worker/cli/src/main.rs）。服务运行时这些命令经本机控制接口生效 |
| **Limon Server**（有头版） | macOS（菜单栏）、Windows（托盘）、Linux（托盘 + GTK4 小窗口） | 显示运行状态、启动 / 停止、后台运行（关窗口留托盘）、装成系统服务 / 卸载、设端口与对外地址、显示客户端地址（可复制）与初始化网址、打开管理网页 | 应用包里带 `limon-server` 程序：前台运行时由界面启动子进程 `limon-server run --stop-on-stdin-close --data-dir <用户目录> --port <端口> --public-host <地址>`，标准输入接管道，要停止时关掉管道（界面崩了服务器也跟着停），并读它的输出；`status --json`（服务状态、地址、初始化网址、版本；系统服务的数据目录普通用户读不了时，地址取自安装目录里不含初始化网址的 `run-info.public.json`）、`install-service`（需管理员，macOS 用 osascript 提权、Windows 用 UAC runas、Linux 用 pkexec）、`uninstall-service`、`start-service`、`stop-service`；运行信息在数据目录 `run-info.json`（见 server/src/service/mod.rs 的 RunInfo：pid、version、address、setup_url） |

## 内核 limon-client 用法（docs/api.md 是接口说明）

```
client = LimonClient(server: "host:8443#sha256-…", clientName: "<平台>/<版本>")
client.setToken(token)                          // 登录后保存的令牌（存系统钥匙串）
json = await client.request("POST", "/api/auth/login", body)   // body、返回都是 JSON 文本
json = await client.upload(fileName, mime, bytes)              // → {id,name,mime,size}
bytes = await client.download("/api/attachments/<id>?thumb=1")
client.connectEvents(listener)                  // listener.onEvent(json) / onState("connecting|connected|disconnected|locked|unauthorized")
client.subscribe(sessionId) / unsubscribe(sessionId)
normalizeServerAddress(s)、unlockMessage(tokenId, nonce)、coreVersion()
```
错误是 `LimonError.Api{status, code, reason}` / `Network{reason}` / `Invalid{reason}`，`reason` 直接给用户看。`code` 为 `unauthorized` → 回登录页；`locked` → 显示解锁页；`password_change_required` → 改密码页。

生成绑定：`cargo build -p limon-client --features bindgen --bin uniffi-bindgen`，再 `target/<profile>/uniffi-bindgen generate --library <liblimon_client 动态库> --language swift|kotlin --out-dir …`。C# 用 uniffi-bindgen-cs（lemon-galaxy 仓库 tools/uniffi-bindgen-cs 有现成的，版本要和 uniffi 0.32 对应，可以复制到本仓库 tools/）。

## 对话区

会话页的消息区一律用 `control/shared/renderer`（docs/renderer.md 的桥接协议），`scripts/build-renderer.sh` 生成 `control/shared/renderer/dist/renderer.html`，各端构建脚本复制进资源。宿主要：等 `ready` 再调 `limon.*`；按协议处理 `needImage`（下载附件给 data URL）、`needMedia`（视频分块）、`saveImage`、`confirm`、`copy`、`openLink`、`download`、`retry`、`loadMore`；拦截一切导航；跟随深浅色调 `setTheme`。

## 共同要求

- 界面规范 docs/ui.md：手机布局与平板 / 宽屏布局；中文；专业克制，无 emoji，图标用 SVG 线条（Lucide 形状，可从 control/shared/renderer/src/icons.ts 取路径），不堆说明小字。
- 图标：assets/brand/（limon*.svg、各尺寸 png、.ico、macOS 用 *-macos-1024.png、托盘用 tray-template*.png）。改图标只改 scripts/brand/gen-brand.py。
- 令牌存系统安全存储（Keychain、Android Keystore 加密的 SharedPreferences / DataStore、DPAPI、libsecret、HUKS / Preferences 加密）。
- 两步验证三种模式都要做（docs/security.md 2.3）：`launch` 模式冷启动先调 `POST /api/auth/lock`；解锁支持 TOTP 与生物识别（P-256 密钥在安全硬件、需生物识别才能用，签 `unlockMessage(tokenId, nonce)`；没有生物识别的平台只给 TOTP）。令牌 ID 从 `GET /api/me/tokens` 里 `current: true` 那条取。
- 收到 `notification` 事件且不在对应会话页时弹系统通知。
- 桌面 control 检查更新：`GET /api/update/latest?component=control&os=..&arch=..`，有新版本时提示并引导下载（手动替换即可；能做自动替换更好，需验 `SHA256SUMS.txt.control.sig`，公钥在 crates/limon-update/keys/control.pub）。
- 所有字符串中文；时间格式见 docs/ui.md 5。

## 本机测试环境

- `cargo build -p limon-server -p limon-worker`，`python3 scripts/fake_llm.py 18999` 起假模型；`scripts/e2e.py target/debug` 是完整的接口流程示例（初始化、TOTP、加供应商、注册 worker、建用户、对话）。照它的写法写一个准备脚本，起好服务器后用客户端连 `127.0.0.1:<端口>#sha256-<指纹>`（指纹：`limon-server --data-dir … info`）。
- 测完把自己起的进程停掉、临时目录删掉。

## 协作边界

- 多个任务在同一个工作区并行：**只改分配给你的目录**（以及 `scripts/` 下以你平台命名的新脚本）。`crates/`、`server/`、`worker/cli/`、`control/shared/`、`docs/` 需要改的，写进最终报告（具体文件、函数、要改成什么），由主任务统一改。
- 不要 git commit / push。
- Cargo 编译会和别的任务抢 target 目录的锁，慢一点是正常的。
- 产物命名见 docs/release.md。
