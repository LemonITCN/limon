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
| `scripts/build-renderer.sh` | 对话渲染器 `renderer.html` |
| `scripts/build-ffi-apple.sh` | `LimonCore.xcframework` + Swift 绑定 |
| `scripts/build-apple.sh` | Limon.app、Limon Worker.app、Limon Server.app、iOS IPA |
| `scripts/build-android.sh` | APK |
| `scripts/build-windows.sh` | Windows 三个应用 |
| `scripts/build-linux-gui.sh` | Linux 三个 GTK 应用的 deb |
| `control/harmony/scripts/build.sh` | 鸿蒙 HAP（本机，需华为签名） |
