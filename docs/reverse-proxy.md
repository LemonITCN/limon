# 放在 Nginx 等反向代理后面

默认情况下服务器自己提供 HTTPS（自签证书，或用 `--tls-cert` / `--tls-key` 指定正规证书）。如果你已经有 Nginx、Caddy 之类的反向代理并在上面挂证书，可以打开**反向代理模式**：

- 服务器不加载、也不生成证书，用明文 HTTP 监听，默认只监听 `127.0.0.1`；
- HTTPS 完全由代理提供，**证书续期（比如 Let's Encrypt 每 3 个月）只在代理上换，服务器不用动、不用重启**；
- 客户端地址不带指纹（形如 `ai.example.com:443`），客户端和 worker 按系统根证书校验，证书换了照样能连；
- 真实客户端 IP 取自 `X-Forwarded-For`，但只采信可信代理（默认本机 `127.0.0.1`、`::1`）发来的，登录限流、审计记录看到的是真实 IP。

## 打开

交互菜单：`limon-server` →「系统服务 → 安装 / 修改服务参数」→ 到「TLS 证书」这一步选「反向代理模式（不用证书）」。

命令行：

```bash
sudo limon-server install-service --public-host ai.example.com --behind-proxy
```

| 参数 | 环境变量 | 说明 |
|---|---|---|
| `--behind-proxy` / `--behind-proxy=false` | `LIMON_BEHIND_PROXY` | 打开 / 关闭反向代理模式 |
| `--port` | `LIMON_PORT` | 服务器明文监听的端口，默认 8443 |
| `--bind` | `LIMON_BIND` | 监听地址，反向代理模式默认 `127.0.0.1`；代理在别的机器时才改成本机网卡地址 |
| `--public-port` | `LIMON_PUBLIC_PORT` | 客户端连代理的端口，写进客户端地址与初始化网址，默认 443 |
| `--trusted-proxy` | `LIMON_TRUSTED_PROXY` | 可信代理的 IP 或网段，逗号分隔，默认 `127.0.0.1,::1` |

`install-service` 再运行时没写的参数沿用上次；`--trusted-proxy ""`、`--public-port 0` 表示清除。切到反向代理模式时，之前配的 `--tls-cert` / `--tls-key` 会自动清掉。

## Nginx 示例

```nginx
server {
    listen 443 ssl;
    listen [::]:443 ssl;
    http2 on;
    server_name ai.example.com;

    ssl_certificate     /etc/letsencrypt/live/ai.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/ai.example.com/privkey.pem;

    # 附件最大约 1 GB（后台可调），上传不在 Nginx 落盘
    client_max_body_size 1100m;
    proxy_request_buffering off;

    location / {
        proxy_pass http://127.0.0.1:8443;
        proxy_http_version 1.1;

        # 原样转发 Host（含非 443 端口）：网页聊天的 WebSocket 会核对 Origin 与 Host 一致
        proxy_set_header Host $http_host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;

        # 客户端事件流 /api/ws 与 worker 长连接 /api/worker/ws
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_read_timeout 300s;
        proxy_send_timeout 300s;

        # 模型回复是流式推送的，别攒
        proxy_buffering off;
    }
}

server {
    listen 80;
    listen [::]:80;
    server_name ai.example.com;
    return 301 https://$host$request_uri;
}
```

`$connection_upgrade` 要在 `http { }` 里定义一次：

```nginx
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}
```

要点：

- 必须对外提供 **HTTPS**。浏览器登录用的 Cookie 带 `Secure`，明文 HTTP 访问登录不上。
- `Host` 用 `$http_host`（对外端口不是 443 时带端口），不要改成别的域名。
- 服务器每 25～30 秒发一次心跳，`proxy_read_timeout` 大于 60 秒即可。
- Nginx 和服务器不在同一台机器时：服务器 `--bind` 填本机网卡地址，`--trusted-proxy` 填 Nginx 的 IP，防火墙只让 Nginx 那台机器访问明文端口。

## 证书续期

证书只在 Nginx 上。用 certbot 等工具续期后让 Nginx 重新加载即可（certbot 的 Nginx 插件会自己做）：

```bash
sudo certbot renew --deploy-hook "systemctl reload nginx"
```

服务器、客户端、worker 都不用做任何事：地址里不带指纹，客户端按根证书校验，只要新证书由公共 CA 签发、域名不变就能连。

## 从自签证书切过来

自签证书时代的地址末尾带 `#sha256-…` 指纹，客户端会只认那张旧证书。切到反向代理模式后：

- 客户端：退出登录，服务器地址改成新的（`limon-server status` 或后台「服务器信息」里给出，形如 `ai.example.com:443`）；
- worker：把 `worker.json` 里的 `server` 改成新地址后重启 worker，或在后台重新生成注册码再 `limon-worker join` 一次。
