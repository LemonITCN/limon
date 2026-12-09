# Limon 客户端（Flutter，六端一套）

2026-12-09 起 control 六端（iOS、安卓、macOS、Windows、Linux、鸿蒙）统一用 Flutter 重写，旧的原生客户端（SwiftUI / Compose / WPF / GTK4 / ArkUI）与共用 WebView 渲染器全部删除。Worker、Server 有头版不在范围内，仍是原生小程序。

## 1. 口径（用户拍板）

- 全部界面都是 Flutter 控件，**聊天内容不用 WebView**；Markdown、代码高亮、表格、公式、SVG、流程图（mermaid）、交互组件、图片 / 视频查看器都用 Flutter 画。现成库没有的（流程图等）自己写 Dart 引擎画。
- 桌面端是桌面布局（侧边栏 + 主区 + 右侧面板、窗口菜单、快捷键、右键菜单、拖放），不是放大的手机界面；手机、平板按 docs/ui.md 的断点自适应。
- 查看器、底部弹出页、对话框都是真全屏 / 整个窗口范围，像微信那样。
- 鸿蒙用 OpenHarmony 社区的 Flutter 分支；缺的插件自己写鸿蒙侧实现。
- 包名 `cn.lemonit.limon` 不变；安卓沿用原 keystore，Mac / Windows 沿用原代码签名证书，用户直接覆盖升级。
- 界面规范仍以 docs/ui.md 为准（颜色、字号、文案、交互）；图标只用 Lucide 线条图标（不用 emoji、不用 Material 图标）。

## 2. 结构

```
control/flutter/                 Flutter 工程（应用名 Limon）
  lib/core/                      连接服务器：地址解析与证书指纹固定、JSON 请求、上传下载、带重连的事件流（替代 crates/limon-client）
  lib/models/                    数据模型（docs/api.md）
  lib/state/                     应用状态（ChangeNotifier）
  lib/ui/                        主题、Lucide 图标、通用控件、自适应布局
  lib/pages/                     登录、解锁、会话列表、会话页、Worker、定时任务、通知、设置…
  lib/chat/                      消息流与消息渲染（Markdown、代码、公式、工具卡片、确认卡片、交互组件 show_ui、查看器）
  lib/platform/                  定位、系统通知、安全存储、生物识别、更新、内置浏览器、文件
  packages/limon_markdown/       Markdown → 控件（基于 dart-lang/markdown 解析）
  packages/limon_diagram/        流程图引擎：mermaid 语法解析、布局、绘制（可导出 PNG / SVG）
  ohos/                          鸿蒙工程（社区 Flutter 分支生成）
```

连接层用 Dart 写（dart:io `HttpClient` / `WebSocket`，有指纹时不信任系统根证书、所有证书走回调核对 SHA-256），不再经 Rust FFI，这样六端都不用编原生库。`crates/limon-client` 与各端适配层一起删除。

## 3. 阶段

1. 工程骨架：主题、图标、自适应外壳（手机标签栏 / 宽屏侧边栏）、连接层、登录 / 改密码 / 解锁、会话列表、会话页（消息流基础渲染、输入区、流式、停止、排队）。macOS 先跑通。
2. 消息渲染：Markdown 全量（标题、列表、引用、表格、代码块复制与语言标签、行内代码、链接）、代码高亮、公式、SVG、流程图引擎、思考过程、工具卡片与分组、确认卡片、notice、出错重试、附件与查看器（缩放、左右滑、视频、保存）、交互组件 show_ui 全部 15 种。
3. 其余页面：Worker 列表 / 详情 / MCP、定时任务、通知、设置全部栏目（账号、安全与两步验证、MCP、智能体、Skills、记忆、指令、通知、外观、定位开关、浏览器、关于与检查更新）、会话设置面板、文件浏览器、思考等级。
4. 平台能力：系统通知、定位、安全存储、生物识别解锁、内置浏览器（逐站授权、登录卡片）、桌面自动更新、拖放与粘贴、相册保存、分享。
5. 鸿蒙：社区分支工程、插件补齐、HAP 打包。
6. 构建发布：CI 用 Flutter 出 iOS / 安卓 / macOS / Windows / Linux 包，文件名与签名沿用 docs/release.md；删除旧客户端、旧脚本与文档。

## 4. 开发

- Flutter SDK：`~/development/flutter`（国内镜像：`PUB_HOSTED_URL=https://pub.flutter-io.cn`、`FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn`）。
- 依赖尽量用纯 Dart 包；用到带原生代码的插件时，先确认它支持六端（鸿蒙看社区有没有 ohos 版），没有就自己写平台代码。
- 本机测试环境同 docs/client-dev.md：`scripts/e2e.py` 起服务器与假模型，客户端连 `127.0.0.1:<端口>#sha256-<指纹>`。
