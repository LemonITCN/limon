/// 消息里 HTML 代码块的「预览」：整个窗口的只读网页页（不参与 AI 操作、不留登录态）。
/// 页面里点到 http / https 链接交给系统浏览器打开；Linux 用 limon_webview_linux（[LinuxHtmlView]）；
/// 不支持 WebView 的平台由调用方退回系统浏览器。
library;

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../ui/widgets.dart';
import 'linux_tab.dart';
import 'webview_tab.dart';

class HtmlPreviewPage extends StatefulWidget {
  final String html;
  const HtmlPreviewPage({super.key, required this.html});

  static bool get supported => webViewSupported;

  static Future<void> open(BuildContext context, String html) => Navigator.of(context, rootNavigator: true).push(
        PageRouteBuilder<void>(
          pageBuilder: (_, _, _) => HtmlPreviewPage(html: html),
          transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
        ),
      );

  @override
  State<HtmlPreviewPage> createState() => _HtmlPreviewPageState();
}

class _HtmlPreviewPageState extends State<HtmlPreviewPage> {
  WebViewEnvironment? _env;
  bool _ready = false;
  String _title = '';

  @override
  void initState() {
    super.initState();
    webViewEnvironment.then((e) {
      if (!mounted) return;
      setState(() {
        _env = e;
        _ready = true;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Material(
      color: c.bg,
      child: SafeArea(
        bottom: false,
        child: Column(children: [
          LTopBar(
            titleText: _title.trim().isEmpty ? 'HTML 预览' : _title,
            leading: [LIconButton(LIcons.close, tooltip: '关闭', onPressed: () => Navigator.of(context).maybePop())],
            divider: true,
          ),
          Expanded(
            child: !_ready
                ? const LoadingView()
                : !kIsWeb && Platform.isLinux
                ? LinuxHtmlView(
                    html: widget.html,
                    onTitle: (t) {
                      if (t != _title) setState(() => _title = t);
                    },
                  )
                : InAppWebView(
                    webViewEnvironment: _env,
                    initialData: InAppWebViewInitialData(data: widget.html, mimeType: 'text/html', encoding: 'utf-8'),
                    initialSettings: InAppWebViewSettings(
                      incognito: true,
                      javaScriptEnabled: true,
                      useShouldOverrideUrlLoading: true,
                      allowFileAccess: false,
                      allowContentAccess: false,
                      transparentBackground: false,
                      isInspectable: false,
                    ),
                    shouldOverrideUrlLoading: (ctl, action) async {
                      final u = action.request.url;
                      if (!action.isForMainFrame || u == null) return NavigationActionPolicy.ALLOW;
                      final s = u.scheme;
                      if (s == 'http' || s == 'https') {
                        await launchUrl(u, mode: LaunchMode.externalApplication);
                        return NavigationActionPolicy.CANCEL;
                      }
                      if (s == 'about' || s == 'data' || s == 'blob') return NavigationActionPolicy.ALLOW;
                      return NavigationActionPolicy.CANCEL;
                    },
                    onTitleChanged: (ctl, t) {
                      final v = t ?? '';
                      setState(() => _title = v.startsWith('about:') || v.startsWith('data:') ? '' : v);
                    },
                  ),
          ),
        ]),
      ),
    );
  }
}
