# worker 自动升级（含有头版）

命令行版和三端有头版（macOS `Limon Worker.app`、Windows `Limon Worker\`、Linux `Limon-Worker-App-*.deb`）都由后台运行的 `limon-worker`（登录时启动的服务）自己升级，经服务器镜像取新版本、验 worker 发布签名（docs/spec.md 10）。

## 1. 用户口径（已拍板）

- **开关**：「自动升级」默认打开，存在 worker 配置 `auto_update`。命令行 `limon-worker auto-update on|off`；有头版在设置里放一个开关。关掉后照样每小时检查、显示「有新版本」，只是不自动换，要用户点「立即升级」（或管理员在后台点「立即升级」）。
- **什么时候换**：服务每小时检查一次（启动 10 分钟后第一次），有新版本先下载、验签、试跑放好（状态 `ready`）。
  - 空闲（没有正在执行的工具调用，且最近一次调用开始或结束已超过 1 分钟）且开关打开：自动换上并重启。
  - 正在工作：不自动换，界面显示「有新版本 x，空闲后自动升级」和「立即升级」按钮；用户点了就马上换。工作结束空闲满 1 分钟后自动换。
  - 管理员后台「立即升级」、界面「立即升级」：不看是否空闲，马上换。
- **换完提示**：有头版换完后界面如果原来开着，会被关掉并在后台重新打开（不弹主窗口），界面启动时读到数据目录里的 `update-done.json` 就发一条系统通知「Limon Worker 已升级到 x」，然后删掉这个文件。
- **Linux 有头版**：deb 装在 /usr/bin，要管理员密码。服务只下载验签，界面看到 `ready` 后（满足上面的自动条件，或用户点了「立即升级」，或 `install_requested` 为 true）用 `pkexec apt-get install -y <deb>`（没有 apt-get 用 `pkexec dpkg -i <deb>`）弹系统密码框安装，装好后 `limon-worker restart-service` 并重新启动界面自己。用户在密码框点取消就不再自动弹，直到下一个新版本或用户点「立即升级」。界面没开着时不会装。

## 2. 安装形式（`limon-worker status --json` 的 `install_kind`，`live.update.kind` 同）

| kind | 判断 | 怎么换 |
|---|---|---|
| `cli` | 单个 limon-worker | 换程序文件，退出让服务重启 |
| `macos_app` | 程序在 `*.app/Contents/` 里 | 下 `Limon-Worker-App-<v>-macos.zip`，`ditto` 解开，复制到同目录临时名后两次改名整包替换；界面在运行就关掉，用 `open -g <app> --args --hidden` 重开；退出让 launchd 重启 |
| `windows_app` | 程序目录里有 LimonWorker.exe | 下 `Limon-Worker-App-<v>-windows-x86_64.zip`，目录里的文件逐个换（已有的先改名 `*.old`，下次启动删掉）；先 `taskkill` 关界面，换完用 `LimonWorker.exe --hidden` 重开；起新的 `limon-worker run --supervised` 后退出。程序目录没有写权限（如 Program Files）时报错 |
| `linux_deb` | /usr/bin/limon-worker 且有 /usr/bin/limon-worker-gui | 服务只下载验签（`package` 是 deb 路径），界面用 pkexec 装 |
| `managed` | 其他包管理器装的 | 不自己升级 |

服务器把 `Limon-Worker-App-*`（macOS / Windows / Linux）一并镜像，`GET /api/update/latest?component=worker` 的 `files` 里带着；服务器版本太老没镜像时，状态是 `failed`，`error` 说明要先升级服务器。

## 3. 界面怎么读、怎么点

- 状态：`limon-worker status --json`（或本机控制接口 `GET /status`）。顶层 `auto_update`（bool）、`install_kind`；运行中时 `live.update`：

  ```json
  {"state": "ready", "latest": "0.1.8", "notes": "…", "error": "", "kind": "windows_app",
   "package": "", "install_requested": false, "checked_at": 1765180800000}
  ```

  `state`：`""`（已是最新或还没查）/ `checking` / `downloading` / `ready` / `installing` / `failed`（`error` 是中文原因）。`live.idle_secs`：空闲了多少秒，正在执行工具调用时为 null。`live.status.running_tools`：正在执行的调用数。
- 检查更新：`limon-worker self-update --check`（控制接口 `POST /update {"check": true}`），只检查下载，按自动规则换。
- 命令行 `limon-worker self-update [--check]` 交给后台服务升级后，会读控制接口 `/status`（`version`，`update` 里的 `state`、`file`、`done`、`total`）跟着显示：检查 → 下载进度条 → 安装 → 服务重启后报新版本，和 `limon-server self-update` 一样不用再去 status 看。
- 立即升级：`limon-worker self-update`（`POST /update`），马上换（Linux 有头版把 `install_requested` 设为 true，交给界面装）。
- 开关：`limon-worker auto-update on|off`（改配置文件，服务下次判断时生效）。
- worker 没在运行（没开「登录时启动」）时不会升级，「检查更新」报「worker 没有在运行」。

## 4. 界面显示（三端一致）

设置 / 关于区域：
- 一行「版本 0.1.7」，右边按钮「检查更新」（`checking` / `downloading` 时显示进行中、不能点）。
- 有新版本（`latest` 不为空且 `state` 是 `ready` / `downloading`）：显示「有新版本 0.1.8」，以及：
  - 正在下载：「正在下载…」；
  - 已下载、开关打开、正在工作：「空闲后自动升级」；
  - 已下载、开关关着：不加说明；
  - 按钮「立即升级」（`ready` 时可点）。
- `installing`：「正在升级…」。`failed`：显示「检查更新失败：<error>」或「升级失败：<error>」。
- 开关行「自动升级」，说明「空闲超过 1 分钟时自动换上新版本」（放 i 图标说明，不堆小字），默认打开。

## 从哪取新版本

- 服务器镜像（`/api/update/latest?component=worker`）、官网（`product.lemonit.cn/limon/releases/`，环境变量 `LIMON_UPDATE_PORTAL` 可改或设 off）、GitHub 三处同时查，取最新的版本。
- 下载顺序：服务器有这一版先从服务器下；失败或服务器还没同步到，就从官网下，官网文件不行自动换 GitHub 同一标签下的同名文件。
- 不管从哪下，都要验 worker 发布签名（公钥编在程序里）。服务器连不上外网、worker 也连不上时，只靠服务器镜像照样能升级。
