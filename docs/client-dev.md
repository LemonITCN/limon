# 客户端开发说明（control / Worker 有头版 / Server 有头版）

## 三类桌面 / 手机应用

| 应用 | 平台 | 作用 | 怎么和内核打交道 |
|---|---|---|---|
| **Limon**（control） | macOS、Windows、Linux、安卓、iOS、鸿蒙 | 对话、worker、定时任务、通知、设置（docs/ui.md） | 一套 Flutter 工程 `control/flutter`（docs/flutter.md），连接层用 Dart 直接调服务器接口（docs/api.md），不经 Rust FFI |
| **Limon Worker**（有头版） | macOS（菜单栏）、Windows（托盘）、Linux（托盘 + GTK4 小窗口） | 加入服务器、显示连接状态、本机 MCP 列表与增删改、本机权限上限、装成登录自启、查看日志、macOS 引导「屏幕录制 / 辅助功能」授权 | 应用包里带 `limon-worker` 程序，界面调用它的命令行：`status --json`、`join <码>`、`leave`、`install-service`、`uninstall-service`、`restart-service`、`mcp list --json`、`mcp add …`、`mcp rm`、`mcp enable/disable`、`permission <级别>`、`logs`、`self-update`（见 worker/cli/src/main.rs）。服务运行时这些命令经本机控制接口生效 |
| **Limon Server**（有头版） | macOS（菜单栏）、Windows（托盘）、Linux（托盘 + GTK4 小窗口） | 显示运行状态、启动 / 停止、后台运行（关窗口留托盘）、装成系统服务 / 卸载、设端口与对外地址、显示客户端地址（可复制）与初始化网址、打开管理网页 | 应用包里带 `limon-server` 程序：前台运行时由界面启动子进程 `limon-server run --stop-on-stdin-close --data-dir <用户目录> --port <端口> --public-host <地址>`，标准输入接管道，要停止时关掉管道（界面崩了服务器也跟着停），并读它的输出；`status --json`（服务状态、地址、初始化网址、版本；系统服务的数据目录普通用户读不了时，地址取自安装目录里不含初始化网址的 `run-info.public.json`）、`install-service`（需管理员，macOS 用 osascript 提权、Windows 用 UAC runas、Linux 用 pkexec）、`uninstall-service`、`start-service`、`stop-service`；运行信息在数据目录 `run-info.json`（见 server/src/service/mod.rs 的 RunInfo：pid、version、address、setup_url） |

## 客户端 Limon（Flutter）

工程结构、阶段与口径见 docs/flutter.md。开发：

```bash
export PATH=~/development/flutter/bin:$PATH PUB_HOSTED_URL=https://pub.flutter-io.cn FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
cd control/flutter
flutter run -d macos                    # 或 windows / linux / 手机
flutter analyze && flutter test         # golden 截图：flutter test --update-goldens
```

- 错误是 `LimonError{status, code, message}`（lib/core/client.dart），`message` 直接给用户看。`code` 为 `unauthorized` → 回登录页；`locked` → 显示解锁页；`password_change_required` → 改密码页。
- 打包：`scripts/build-control-flutter.sh macos|ios|windows|linux|android`（docs/release.md）。本机多个会话同时编这个工程时 `flutter build` 要串行；安卓的 Gradle 也不要和别的 Gradle 构建并行。
- 版本号来自 `flutter build --build-name`（应用里用 package_info_plus 读），本机 `flutter run` 时是 pubspec.yaml 的 `0.1.0`。

## 共同要求

- 界面规范 docs/ui.md：手机布局与平板 / 宽屏布局；中文；专业克制，无 emoji，图标用 SVG 线条（Lucide 形状，可从 control/shared/renderer/src/icons.ts 取路径），不堆说明小字。
- 图标：assets/brand/（limon*.svg、各尺寸 png、.ico、macOS 用 *-macos-1024.png、iOS 用 limon-ios-1024.png、托盘用 tray-template*.png）。改图标只改 scripts/brand/gen-brand.py；Flutter 各端工程里的应用图标（macos / ios 的 AppIcon、windows 的 app_icon.ico、安卓的 mipmap 与自适应图标）是从这些文件复制 / 缩放过去的，改了要同步。
- 令牌存系统安全存储（Keychain、Android Keystore 加密的 SharedPreferences / DataStore、DPAPI、libsecret、HUKS / Preferences 加密）。
- 两步验证三种模式都要做（docs/security.md 2.3）：`launch` 模式冷启动先调 `POST /api/auth/lock`；解锁支持 TOTP 与生物识别（P-256 密钥在安全硬件、需生物识别才能用，签 `unlockMessage(tokenId, nonce)`；没有生物识别的平台只给 TOTP）。令牌 ID 从 `GET /api/me/tokens` 里 `current: true` 那条取。
- 收到 `notification` 事件且不在对应会话页时弹系统通知。
- 客户端检查更新（lib/platform/updater.dart、update_core.dart、update_install.dart）：经服务器镜像查 `GET /api/update/latest?component=control&os=..&arch=..`（服务器两边查官网与 GitHub、验签后镜像，客户端不直接连外网），进入主界面 10 秒后与每 6 小时查一次，「设置 → 关于 → 检查更新」手动查。有新版本弹「有新版本」（跳过这个版本 / 稍后 / 下载并安装）；下载后先验 `SHA256SUMS.txt.control.sig`（Ed25519，公钥同 crates/limon-update/keys/control.pub，编在 update_core.dart）再核对 SHA-256，然后：macOS 整包替换 Limon.app 后重开；Windows 逐个换程序目录里的文件（旧文件改名 *.old，下次启动删掉）后重开；Linux deb 用 pkexec 交给 apt-get / dpkg 装，免安装压缩包整个文件夹替换；安卓交给系统安装器；iOS 只提示。程序目录不可写时放进「下载」文件夹让用户手动替换。
- 所有字符串中文；时间格式见 docs/ui.md 5。

## 本机测试环境

- `cargo build -p limon-server -p limon-worker`，`python3 scripts/fake_llm.py 18999` 起假模型；`scripts/e2e.py target/debug` 是完整的接口流程示例（初始化、TOTP、加供应商、注册 worker、建用户、对话）。照它的写法写一个准备脚本，起好服务器后用客户端连 `127.0.0.1:<端口>#sha256-<指纹>`（指纹：`limon-server --data-dir … info`）。
- 测完把自己起的进程停掉、临时目录删掉。

## 协作边界

- 多个任务在同一个工作区并行：**只改分配给你的目录**（以及 `scripts/` 下以你平台命名的新脚本）。`crates/`、`server/`、`worker/cli/`、`control/shared/`、`docs/` 需要改的，写进最终报告（具体文件、函数、要改成什么），由主任务统一改。
- 不要 git commit / push。
- Cargo 编译会和别的任务抢 target 目录的锁，慢一点是正常的。
- 产物命名见 docs/release.md。
