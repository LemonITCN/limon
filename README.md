# Limon

可以私有部署的电脑 AI 管家。在手机、平板或电脑上对话，大模型在你自己的服务器上运行；需要时它通过你引用的电脑（worker）执行命令、读写文件、截屏看屏幕、操作鼠标键盘、调用那台电脑上的 MCP 工具；服务器自己也能挂 MCP 插件（搜索等）。不引用任何电脑时就是普通的 AI 对话。

[下载最新版](https://github.com/LemonITCN/limon/releases/latest)

- **三类端**：Server（中心，大模型与 agent loop 都在这里，自带网页聊天与管理后台）、Worker（工作节点，装在要被操作的电脑上）、Limon 客户端（macOS、Windows、Linux、安卓、iOS、鸿蒙，手机与平板都适配；也可以直接用浏览器打开服务器地址网页聊天）。
- **一个会话可以引用多台电脑**，随时增减；模型想用没引用的电脑会先问你。
- **MCP**：服务器的全局插件（管理员配，可按用户授权）、你自己的私有插件、每台 worker 上的插件，每个会话可以分别开关。
- **模型**：OpenCode Go、火山引擎方舟（可添加多个供应商、逐个启用模型），支持看图模型与画图模型。Key 只在服务器上，加密存储。
- **权限档位**：完全信任 / 危险操作需确认 / 只读；格式化磁盘、删系统目录这类操作任何档位都拒绝，关机、删除大量文件、改系统设置即使完全信任也要你确认。
- **定时任务**：服务器统一调度，到点派给引用的电脑执行，结果推送通知与邮件。
- **安全**：自签证书 + 客户端固定指纹（也可用正规证书）；管理后台强制两步验证；客户端可选「登录时」或「每次进入 App」验证（验证码或生物识别）；发布文件三把 Ed25519 签名，自升级验签。

## 快速开始

### 1. 服务器

Linux：

```bash
tar -xzf limon-server-*-linux-x86_64.tar.gz
```

```bash
sudo ./limon-server install-service --public-host <你的域名或公网 IP>
```

装好后会打印**初始化网址**与**客户端填写的服务器地址**（形如 `limon.example.com:8443#sha256-…`），之后随时用 `limon-server status` 再看。云服务器的安全组放行 TCP 8443。

- 已有 Nginx 等反向代理、证书挂在代理上（比如 Let's Encrypt 每 3 个月续期）：加 `--behind-proxy`，服务器明文只听本机，见 [docs/reverse-proxy.md](docs/reverse-proxy.md)。
- 在终端里不带参数运行 `limon-server` 进交互菜单：前台运行、装成服务、改端口与对外地址、创建管理员、检查更新等。
- macOS、Windows 同样有命令行版，也有带窗口的 **Limon Server**（托盘 / 菜单栏）。
- 升级：`sudo limon-server self-update`（验发布签名，装了服务会自动重启）。

打开初始化网址：创建管理员并绑定两步验证（身份验证器 App 扫码）。然后在后台：

1. **模型供应商**：添加 OpenCode Go 或火山引擎的 Key，启用要用的模型；
2. **用户**：创建账号（首次登录要改密码）；
3. **Worker → 添加**：生成注册码。

### 2. Worker（要被操作的电脑）

有桌面的电脑装 **Limon Worker**（macOS 菜单栏 / Windows 托盘 / Linux 托盘），粘贴注册码即可。macOS 按提示授予「屏幕录制」「辅助功能」。

服务器或命令行：

```bash
./limon-worker join 'limon-join:…'
```

```bash
./limon-worker install-service
```

默认在当前用户登录后运行（能截屏、操作鼠标键盘）；没有桌面的服务器用 `sudo ./limon-worker install-service --system`（无头），或下载 `linux_headless` 版（静态链接，任意发行版）。带图形功能的 Linux worker 需要 Ubuntu 24.04、Debian 13、Fedora 40 或更新的系统。本机 MCP：`limon-worker mcp add <名字> -- <命令> <参数…>`；本机最高权限：`limon-worker permission readonly|confirm|full`。

### 3. 客户端

装 Limon（各平台见发布页），填服务器地址、账号密码登录，新建会话、在输入框上方「+ Worker」引用电脑，开始对话。

## 签名与系统提示

macOS 与 Windows 的程序用固定的自签证书签名（docs/signing.md）：macOS 首次打开在「系统设置 → 隐私与安全性」点「仍要打开」；Windows SmartScreen 选「仍要运行」。安卓 APK 用固定的正式签名，可以覆盖升级。iOS 包未签名，需要自行签名安装；鸿蒙版需要华为签名，由维护者单独提供。

## 目录与文档

| 文档 | 内容 |
|---|---|
| [docs/spec.md](docs/spec.md) | 总体方案 |
| [docs/security.md](docs/security.md) | 安全设计 |
| [docs/api.md](docs/api.md) | 服务器接口 |
| [docs/ui.md](docs/ui.md) | 客户端界面规范 |
| [docs/renderer.md](docs/renderer.md) | 对话渲染器与桥接协议 |
| [docs/client-dev.md](docs/client-dev.md) | 客户端开发说明 |
| [docs/release.md](docs/release.md) | 发布文件与构建 |
| [docs/signing.md](docs/signing.md) | 签名登记 |

## 开发

```bash
cargo test --workspace
```

```bash
cargo build -p limon-server -p limon-worker && python3 scripts/e2e.py target/debug
```

端到端测试在本机起服务器、worker 与一个假的大模型服务，走完初始化（含两步验证）、供应商、注册 worker、登录、对话与工具调用、只读档拒绝、画图、用量统计。

## 许可

MIT
