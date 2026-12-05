# 签名登记（永不更换）

CI 构建时核对下面的指纹，不一致就失败。私钥只在 GitHub Secrets 与维护者本机 `.secrets/`（不入库）。

| 用途 | Secrets | 指纹 / 公钥 |
|---|---|---|
| server 发布签名（Ed25519） | `LIMON_SERVER_RELEASE_KEY` | 公钥 `otxOXgLuRpHVdrj5fUBxUpF7xWurO1lIp14i+zpfjZ8=` |
| worker 发布签名（Ed25519） | `LIMON_WORKER_RELEASE_KEY` | 公钥 `m9tm1iyj/0PiNh2YojRueSRsHMGxyU8ON0H9feqO3U4=` |
| control 发布签名（Ed25519） | `LIMON_CONTROL_RELEASE_KEY` | 公钥 `DAbPoTkCDBvnIDWaf7vFu5pWUD/ozKg9LQsSANfme2Q=` |
| 安卓 APK（RSA 4096，到 2056 年） | `LIMON_ANDROID_KEYSTORE_BASE64`、`LIMON_ANDROID_KEYSTORE_PASSWORD`、`LIMON_ANDROID_KEY_ALIAS`、`LIMON_ANDROID_KEY_PASSWORD`（CI 用 `LIMON_ANDROID_CERT_SHA256` 核对下面的指纹） | 证书 SHA-256 `5A:CE:B1:33:70:EF:0E:A7:F4:EF:1A:0D:D3:18:85:1D:0E:2C:17:4F:7B:A2:61:A4:F6:EB:23:66:68:C5:EA:7D` |
| macOS 代码签名（自签，到 2056 年） | `LIMON_MACOS_CERT_P12`、`LIMON_MACOS_CERT_PASSWORD`、`LIMON_MACOS_SIGN_IDENTITY` | 身份「Limon Code Signing (LemonIT)」，证书 SHA-256 `07:0B:47:A1:F9:7F:F7:56:E8:EC:E4:1C:64:F0:D8:BA:DD:46:76:88:A7:DC:45:5D:15:15:2C:A2:04:2F:C1:22` |
| Windows 代码签名（自签，到 2056 年） | `LIMON_WINDOWS_CERT_PFX`、`LIMON_WINDOWS_CERT_PASSWORD` | 「LemonIT Limon」，证书 SHA-256 `D0:B0:F6:A2:F5:6B:70:36:6F:3E:8E:F7:99:E8:3A:EC:3C:63:94:6C:18:98:70:1B:1E:56:DE:0D:1A:1C:EF:5F` |

- 自签证书在别人的电脑上不被系统信任：macOS 首次打开要在「系统设置 → 隐私与安全性」点「仍要打开」（或下载后 `xattr -d com.apple.quarantine`），Windows SmartScreen 会提示「未知发布者」。好处是签名身份固定：macOS 的屏幕录制、辅助功能授权在升级后保留。
- 换成苹果 Developer ID 或商业代码签名证书时，同名替换 Secrets 并更新本表。
- iOS 出未签名 IPA；鸿蒙 HAP 用华为 AppGallery Connect 颁发的证书在本机签名（control/harmony/README.md）。
