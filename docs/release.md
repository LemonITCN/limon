# 发布文件与构建

GitHub Actions（`.github/workflows/release.yml`）在推送 `v*` 标签或手动触发时构建全部端，发布到 GitHub Releases。版本号 `0.1.<n>`。官网 `https://product.lemonit.cn/limon/` 由官网仓库的启动器定时把 Release 的全部文件同步过去（到齐后写 `releases/current.json`），服务器自升级与有头版「检查更新」两边都查、取较新的版本，规则见 [spec.md 10](spec.md)。

## 文件命名

自升级只认 `limon-<组件>-<版本>-<平台>-<架构>.<后缀>`（`crates/limon-proto/src/release.rs`）。

| 文件 | 内容 |
|---|---|
| `limon-server-<v>-linux-x86_64.tar.gz` / `-linux-aarch64.tar.gz` | 服务器（静态链接 musl） |
| `limon-server-<v>-macos-universal.tar.gz` | 服务器（Apple 芯片 + Intel） |
| `limon-server-<v>-windows-x86_64.zip` | 服务器 |
| `limon-worker-<v>-linux-x86_64.tar.gz` / `-linux-aarch64.tar.gz` | worker 命令行（有图形功能，需要 X11 / Wayland 库，glibc 2.39 起：Ubuntu 24.04、Debian 13、Fedora 40 起） |
| `limon-worker-<v>-linux_headless-x86_64.tar.gz` / `-linux_headless-aarch64.tar.gz` | worker 命令行无头版（静态链接，任意发行版） |
| `limon-worker-<v>-macos-universal.tar.gz` | worker 命令行 |
| `limon-worker-<v>-windows-x86_64.zip` | worker 命令行 |
| `limon-control-<v>-macos-universal.zip` | Limon.app（control） |
| `limon-control-<v>-windows-x86_64.zip` | Limon（control）Windows 版 |
| `limon-control-<v>-linux-x86_64.deb` / `.tar.gz` | Limon（control）Linux 版 |
| `limon-control-<v>-android.apk` | 安卓 |
| `limon-control-<v>-ios.ipa` | iOS（未签名） |
| `Limon-Worker-App-<v>-macos.zip` / `-windows-x86_64.zip` / `-linux-x86_64.deb` | Limon Worker 有头版（内含 limon-worker） |
| `Limon-Server-App-<v>-macos.zip` / `-windows-x86_64.zip` / `-linux-x86_64.deb` | Limon Server 有头版（内含 limon-server） |
| `SHA256SUMS.txt` 与 `SHA256SUMS.txt.{server,worker,control}.sig` | 签名清单 |

有头版的 Worker / Server 不参与自动升级的文件匹配（名字以大写 `Limon-` 开头），由用户从官网下载页（或 GitHub 发布页）下载新版覆盖；它们内含的命令行程序版本与发布一致。

## 各端构建脚本

| 脚本 | 产物 |
|---|---|
| `scripts/build-control-flutter.sh macos` | `limon-control-<v>-macos-universal.zip`（Limon.app，arm64 + x86_64，固定身份代码签名） |
| `scripts/build-control-flutter.sh ios` | `limon-control-<v>-ios.ipa`（未签名） |
| `scripts/build-control-flutter.sh windows` | `limon-control-<v>-windows-x86_64.zip`（`Limon\Limon.exe` 与 Flutter 运行库，有证书时代码签名） |
| `scripts/build-control-flutter.sh linux` | `limon-control-<v>-linux-<arch>.deb` 与 `.tar.gz` |
| `scripts/build-control-flutter.sh android` | `limon-control-<v>-android.apk`（正式签名） |
| `scripts/build-control-flutter.sh ohos [debug\|release]` | `limon-control-<v>-harmony.hap`（鸿蒙，只在本机构建；没有签名文件时文件名带 `-unsigned`，调试包带 `-debug`） |
| `scripts/build-apple.sh` | Limon Worker.app、Limon Server.app |
| `scripts/build-windows.sh` | Windows 的 Limon Worker、Limon Server |
| `scripts/build-linux-gui.sh` | Linux 的 Limon Worker、Limon Server 两个 GTK 应用的 deb（工作区 control/linux） |
| `scripts/build-renderer.sh` | 对话渲染器 `renderer.html`（只给网页聊天用） |

### 客户端（Flutter，control/flutter）

- 版本号：`LIMON_VERSION`（`0.1.<n>`）写进 `flutter build --build-name`（预发布后缀去掉），`LIMON_BUILD_NUMBER` 写进 `--build-number`：安卓 versionCode、Apple CFBundleVersion、Windows 文件版本第四段。CI 用工作流运行序号（与旧原生客户端的 versionCode 同一序列，只增不减，旧版可以直接覆盖升级）；本机不设时取版本号最后一段。
- macOS：`flutter build macos` 出通用二进制，脚本再用 `LIMON_MACOS_SIGN_IDENTITY` 由里到外重新签名（hardened runtime，权限 `control/flutter/macos/Runner/Release.entitlements`：不开沙盒，自动更新要整包替换 /Applications/Limon.app）。没有身份时临时签名，只能本机试用。证书是自签的，不能公证。
- Windows：可执行文件名 `Limon.exe`（`control/flutter/windows/CMakeLists.txt` 的 BINARY_NAME），压缩包里是 `Limon` 文件夹；旧客户端的自动更新也能接上。
- Linux：deb 包名 `limon`，整个 Flutter bundle 装在 `/usr/lib/limon`，`/usr/bin/limon` 链接过去；桌面文件与图标 ID `cn.lemonit.limon`（`control/flutter/linux/packaging/`）；依赖由 dpkg-shlibdeps 算出，另加 `libmpv2 | libmpv1`（视频播放）。压缩包解开是 `limon/` 文件夹，直接运行 `limon/limon`。
- 安卓：签名配置在 `control/flutter/android/app/build.gradle.kts`，只从环境变量读 keystore（docs/signing.md），缺任何一项发布构建失败，绝不退回调试签名、绝不生成新密钥；脚本出包后用 apksigner 核对证书指纹。
- 鸿蒙：HAP 只在本机构建，不进 CI 与 GitHub 发布（CI 没有华为签名材料，也没有 DevEco Studio）。用 OpenHarmony 社区的 Flutter 分支（`~/development/flutter_ohos`，不进全局 PATH）与本机 DevEco Studio 的 SDK；工程在 `control/flutter/ohos`（bundleName `cn.lemonit.limon`）。脚本把工程复制到 `target/control-ohos` 再构建：合并 `control/flutter/ohos/pubspec_overlay.yaml`（官方插件的鸿蒙实现、自写的 `packages/limon_ohos`、社区 fork 的 material_ui / cupertino_ui / pigeon / flutter_inappwebview），主工程的 pubspec.lock 与构建目录不动；社区仓库浅克隆到 `~/development/flutter_ohos_packages`、`~/development/flutter_ohos_inappwebview`。本机 DevEco 的 SDK 是 API 22，社区引擎与 video_player_ohos 用到了 API 24 / 26 的符号，脚本用 `control/flutter/ohos/patch_embedding.py` 与复制后打补丁绕开（换成 API 26 的 SDK 后可去掉）。签名读 `control/flutter/ohos/signing.local.json`（或环境变量 `LIMON_OHOS_SIGNING` 指的文件，格式同 hvigor 的 signingConfigs[].material，不进 git）；没有就出未签名包，不生成新证书。
- CI 安装 Flutter 3.50.2（`subosito/flutter-action`）。Linux runner 另装 `libgtk-3-dev libsecret-1-dev libjsoncpp-dev libmpv-dev clang cmake ninja-build`。
- 应用内检查更新：`control/flutter/lib/platform/updater.dart`，规则见 [spec.md 10](spec.md)。
