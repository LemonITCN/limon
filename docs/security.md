# 安全设计

服务器要暴露在公网上。原则：密钥不进仓库、不进日志；默认拒绝；能在服务器强制的不靠客户端自觉。

## 1. 密钥一览

| 密钥 | 算法 | 生成 | 存放 | 用途 |
|---|---|---|---|---|
| 服务器 TLS | ECDSA P-256 自签，30 年 | 首次启动 | `<数据目录>/keys/tls.{crt,key}` 0600 | 客户端固定指纹；也可换成正规证书 |
| 服务器主密钥 | 32 字节随机 | 首次启动 | `<数据目录>/keys/master.key` 0600 | 加密库里的供应商 Key、MCP 配置、TOTP 密钥、SMTP 密码（ChaCha20-Poly1305，AAD = `表名:行ID`） |
| Worker 身份 | Ed25519 | `join` 时 | worker 数据目录 `worker.json` 0600（Windows 只给 SYSTEM、管理员与安装用户） | 登录服务器（签挑战） |
| 用户令牌 | 32 字节随机，`lmn_` 前缀 | 登录 | 客户端系统钥匙串（Keychain / Android Keystore 加密 / DPAPI / libsecret / HUKS），服务器只存 SHA-256 | 客户端访问接口 |
| 生物识别解锁密钥 | ECDSA P-256 | 用户开启生物识别解锁时 | 设备安全硬件（Secure Enclave、Android Keystore、HUKS、Windows Hello），必须生物识别后才能用 | 每次进入 App 的解锁签名 |
| 发布签名 | 三把 Ed25519 | 一次性 | GitHub Secrets + 维护者本机 `.secrets/` | 安装包完整性 |

## 2. 用户认证

### 2.1 初始化

- 首次启动时数据库里没有管理员，服务器生成一次性初始化令牌，打印初始化网址 `https://<对外地址>:<端口>/admin/setup#<令牌>`（`limon-server status` 随时再看；令牌只存在数据目录 `keys/setup.token`，用完即删）。
- 初始化页：创建管理员用户名和密码（至少 10 位），**必须绑定 TOTP** 并输入一次验证码通过后才算完成；同时给出 10 个一次性恢复码。
- 没有初始化令牌就无法创建第一个管理员；初始化完成后接口永久关闭。

### 2.2 密码与登录

- 密码 Argon2id（m=19 MiB, t=2, p=1）。最少 10 位，管理员重置密码后用户首次登录必须改密码。
- 限速：同一 IP 每分钟 10 次登录尝试；同一账号连续失败 5 次锁 15 分钟，再失败翻倍，最长 24 小时。失败原因一律「用户名或密码错误」，不区分账号是否存在（不存在时也跑一次 Argon2 防计时）。
- TOTP：SHA-1、6 位、30 秒，允许前后各一个时间片；同一时间片的码只能用一次（防重放）。恢复码一次性，Argon2 哈希保存。验证码同样限速（每个登录票据最多 5 次）。
- 登录票据（密码对了、等验证码时）5 分钟有效、只能用一次。

### 2.3 用户令牌与「每次进入 App 都验证」

- 令牌闲置 30 天或签发满 180 天失效。每个令牌记设备名、平台、最近 IP、最近使用时间；用户可在客户端「设置 → 登录的设备」里注销任意一个，管理员可注销某用户全部令牌。改密码、重置两步验证、禁用账号会注销该用户全部令牌。
- 两步验证模式 `launch`：
  - 服务器给每个令牌记「最近活跃时间」（每个请求、事件流连接期间每 30 秒的心跳都算）。超过用户设定的锁定时间（默认 5 分钟，可选 1 / 5 / 15 / 60 分钟）没有活动，令牌进入锁定态。
  - 客户端冷启动时先调 `POST /api/auth/lock`，所以每次打开 App 都要解锁。
  - 锁定的令牌除了解锁、注销、`GET /api/me` 之外的接口一律返回 423 `locked`，事件流收到 `locked` 后断开。
  - 解锁：TOTP（`/api/auth/unlock`），或生物识别：服务器给一次性挑战（60 秒），客户端用安全硬件里的密钥（P-256；Windows Hello 为 RSA-2048，PKCS#1 v1.5 SHA-256）签 `limon-unlock-v1|<令牌ID>|<挑战>`，密钥只能在生物识别通过后使用（iOS / macOS `biometryCurrentSet`，Android `setUserAuthenticationRequired(true)` + `BIOMETRIC_STRONG`，鸿蒙 HUKS 用户认证，Windows Hello `KeyCredentialManager`）。生物识别密钥绑定令牌（一台设备一把），令牌注销时一起作废。设备没有可用的生物识别时只能用 TOTP。
- 两步验证模式 `login`：只在登录时要验证码。

### 2.4 Web 管理后台

- 只有管理员能登录，必须 TOTP。会话 Cookie `limon_admin`：`HttpOnly; Secure; SameSite=Strict; Path=/`，闲置 30 分钟、最长 12 小时。
- 所有写操作要请求头 `X-Limon-CSRF` 等于登录时返回的 CSRF 令牌。
- 响应头：`Content-Security-Policy: default-src 'self'; img-src 'self' data: blob:; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'`、`X-Content-Type-Options: nosniff`、`Referrer-Policy: no-referrer`、`Strict-Transport-Security`。不开 CORS。
- 管理员敏感操作（删用户、删 worker、改供应商 Key、改 SMTP、升级服务器）记审计日志。

### 2.5 网页聊天

服务器自带的网页根路径 `/` 是网页聊天，所有用户都能用自己的账号登录；管理后台在 `/admin`，两边登录互不相通。

- 用普通用户的登录接口，请求头带 `X-Limon-Web: 1`：令牌放进 Cookie `limon_web`（`HttpOnly; Secure; SameSite=Strict; Path=/`，30 天），响应里不出现令牌，只给 CSRF 值。两步验证、锁定、「每次进入都验证」与客户端完全一样（同一套令牌，设置里「登录设备」能看到并注销）。
- 用 Cookie 认证时，所有非 GET 请求必须带 `X-Limon-CSRF`。CSRF 值由令牌派生（`sha256("limon-web-csrf|" + 令牌)` 前 32 位），刷新页面后 `GET /api/me` 返回 `csrf` 字段取回。
- WebSocket `/api/ws` 用 Cookie 时必须带本站的 `Origin`，否则拒绝（防跨站 WebSocket 劫持）。
- 对话区用共用渲染器 `/renderer.html` 以同源 iframe 嵌入。这一页单独的安全头：脚本只允许内联（单文件页面）、`connect-src 'none'` 不能联网、`frame-ancestors 'self'`、`X-Frame-Options: SAMEORIGIN`；模型生成的 HTML 在它里面的 `sandbox="allow-scripts"` 框架里预览，是不透明源，拿不到本站的 Cookie 与接口。其余页面仍是 2.4 的那套（`frame-ancestors 'none'`）。
- 退出登录时清除 Cookie 并作废令牌。

## 3. 传输

- 默认自签证书。客户端填写的服务器地址形如 `limon.example.com:8443#sha256-<64 位十六进制指纹>`（指纹是证书 DER 的 SHA-256），后台「服务器信息」和 `limon-server status` 直接给出。客户端固定这个指纹：只认这张证书，不看 CA 与主机名。
- 配了正规证书（`--tls-cert` / `--tls-key`）时地址不带指纹，客户端按系统 CA 校验。
- 浏览器访问自签证书的 Web 后台会有警告，后台登录页提示核对指纹；建议正式使用时配正规证书。
- 只开 TLS 1.3（rustls）。HTTP 明文端口不开。
- 反向代理模式（`--behind-proxy`，见 reverse-proxy.md）：服务器不加载证书，明文 HTTP 默认只监听 127.0.0.1，HTTPS 由前面的代理提供；客户端地址不带指纹、按系统 CA 校验，代理续期证书不影响连接。`X-Forwarded-For` 只采信可信代理（`--trusted-proxy`，默认本机）发来的，从右往左跳过可信代理取第一个地址，客户端伪造的条目无效。指定了监听地址时监听失败不会退回 0.0.0.0。
- 请求体上限：附件 10 MB，其他 1 MB；WebSocket 单条消息 16 MB（worker 上传截图）。

## 4. Worker 与大模型 Key

- 注册码一次性，服务器只存哈希，默认 24 小时过期，用过即失效。
- 登录：服务器发 32 字节随机挑战，worker 用 Ed25519 签 `limon-worker-auth-v1|<worker_id>|<挑战 base64>`。同一 worker 新连接上来时踢掉旧连接。
- 大模型 Key 只在服务器：主密钥加密存库，只在发请求时解开放进请求头；不出现在日志、接口响应（后台只显示前 4 位）、worker 与客户端。
- worker 只接受服务器发来的工具调用（来自已登录、有这台 worker 权限的用户的会话或其定时任务，服务器已做过权限与风险判定）。worker 收到后再按本机上限档位与绝对禁止清单检查一遍；本机设成只读的 worker，服务器怎么要求都只能读。
- 工具输出遮蔽：发给模型和存库之前，遮蔽私钥（PEM）、常见令牌格式（`sk-`、`ghp_`、`AKIA` 等）。
- worker 自己的数据目录对工具不可读写。
- 用户私有 MCP 只允许 HTTP，且服务器拒绝连回环、内网、链路本地地址（防止借服务器访问内网，SSRF）；管理员配的全局 MCP 不限制。

## 5. 发布签名

- `SHA256SUMS.txt` 列出发布的所有文件；三把发布密钥各签一份。组件只认编进自己的那把公钥：服务器升级验 server 签名，worker 验 worker 签名，客户端验 control 签名。
- 升级时：先验签名清单，再核对下载文件的 SHA-256，文件名必须带新版本号。
- 私钥只在 GitHub Secrets 与维护者本机 `.secrets/`。

## 6. 仓库与 CI

- `.gitignore` 包含 `.secrets/`、`*.jks`、`*.keystore`、`*.p12`、`*.pfx`、`*.key`、`signing.local.json`、`.env*`。
- 提交前 `scripts/check-secrets.sh` 扫描（CI 也跑）：私钥 PEM、`sk-` 开头的长串、keystore 文件，发现就失败。
- CI 里密钥只经环境变量使用，用完删除临时文件；不在日志里打印。
