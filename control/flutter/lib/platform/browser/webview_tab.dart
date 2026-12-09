/// 内置浏览器的 WebView 实现：flutter_inappwebview（iOS / 安卓 / macOS / Windows；鸿蒙用社区的 ArkWeb 实现 flutter_inappwebview_ohos）。
/// 每个页面 document-start 注入共享脚本 agent.js（所有 frame），用 callAsyncJavaScript 等 Promise 结果；
/// 拦截导航做逐站授权，接管 JS 弹窗、新窗口、下载。Linux 上插件没有实现，用自写的 limon_webview_linux（linux_tab.dart）。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' show Directory, Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path_provider/path_provider.dart';

import '../ohos.dart';
import 'browser_controller.dart';

/// 这台设备能不能用 WebView（内置浏览器、HTML 预览；Linux 走 linux_tab.dart）
bool get webViewSupported =>
    !kIsWeb && (Platform.isMacOS || Platform.isIOS || Platform.isAndroid || Platform.isWindows || Platform.isLinux || LimonOhos.isOhos);

/// 注入脚本（assets/browser/agent.js，control/shared/browser/agent.js 的副本）
final Future<String> agentScript = rootBundle.loadString('assets/browser/agent.js');

/// Windows：WebView2 的用户数据目录放在 App 数据目录下（默认放在 exe 旁边，装在 Program Files 时写不了），
/// 也让内置浏览器的登录态与 Edge 隔离。其他平台返回 null（用系统默认的 App 独立数据）。
final Future<WebViewEnvironment?> webViewEnvironment = () async {
  if (kIsWeb || !Platform.isWindows) return null;
  try {
    final dir = await getApplicationSupportDirectory();
    final d = Directory('${dir.path}${Platform.pathSeparator}browser');
    await d.create(recursive: true);
    return await WebViewEnvironment.create(settings: WebViewEnvironmentSettings(userDataFolder: d.path));
  } catch (_) {
    return null;
  }
}();

/// 清除内置浏览器数据：Cookie、网站存储、缓存
Future<void> clearWebViewData() async {
  try {
    await CookieManager.instance(webViewEnvironment: await webViewEnvironment).deleteAllCookies();
  } catch (_) {}
  try {
    await WebStorageManager.instance().deleteAllData();
  } catch (_) {}
  try {
    await InAppWebViewController.clearAllCache();
  } catch (_) {}
}

/// 一个标签页：WebView 由 [WebTabView] 建（BrowserHost 里常驻），建好后才能加载、执行脚本。
class WebTab extends BrowserTab {
  final BrowserController owner;

  /// 页面 window.open 开出来的新窗口
  final int? windowId;

  WebTab(this.owner, {this.windowId});

  InAppWebViewController? _ctl;
  final Completer<InAppWebViewController> _ready = Completer<InAppWebViewController>();
  bool _disposed = false;

  /// WebView 万一被重建，用最新的控制器
  Future<InAppWebViewController> get _c async => _ctl ?? await _ready.future;

  void _created(InAppWebViewController c) {
    _ctl = c;
    if (!_ready.isCompleted) _ready.complete(c);
  }

  @override
  Future<void> load(String url) async {
    final c = await _c;
    url = url.trim();
    // 立刻标成加载中：调用方据此等加载完成
    this.url = url;
    loading = true;
    navGen++;
    changed();
    await c.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
  }

  @override
  Future<void> goBack() async => (await _c).goBack();

  @override
  Future<void> goForward() async => (await _c).goForward();

  @override
  Future<void> reload() async => (await _c).reload();

  @override
  Future<void> stopLoading() async {
    final c = _ctl;
    if (c != null) await c.stopLoading();
  }

  @override
  Future<String?> historyUrl(int delta) async {
    final c = await _c;
    final h = await c.getCopyBackForwardList();
    if (h == null) return null;
    final i = (h.currentIndex ?? -1) + delta;
    final list = h.list ?? const [];
    if (i < 0 || i >= list.length) return null;
    return list[i].url?.toString();
  }

  @override
  Future<String> exec(String json) async {
    final c = await _c;
    final has = await c.evaluateJavascript(source: "typeof window.__limonAgent === 'object'");
    if (has != true && has != 'true') {
      await c.evaluateJavascript(source: '${await agentScript}\n;true');
    }
    final r = await c.callAsyncJavaScript(functionBody: 'return await window.__limonAgent.exec(json);', arguments: {'json': json});
    if (r == null) throw StateError('页面没有返回结果');
    if (r.error != null) throw StateError(r.error!);
    final v = r.value;
    return v is String ? v : jsonEncode(v);
  }

  @override
  Future<Uint8List?> screenshot() async {
    final c = await _c;
    return c.takeScreenshot(screenshotConfiguration: ScreenshotConfiguration(compressFormat: CompressFormat.PNG));
  }

  Future<void> _refreshNav() async {
    final c = _ctl;
    if (c == null || _disposed) return;
    try {
      canBack = await c.canGoBack();
      canForward = await c.canGoForward();
      final t = await c.getTitle();
      if (t != null) title = t;
      final u = await c.getUrl();
      if (u != null) url = u.toString();
    } catch (_) {}
    if (!_disposed) changed();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// 标签页的 WebView（BrowserHost 里每个标签一个，切换时只是不显示）
class WebTabView extends StatefulWidget {
  final WebTab tab;
  final String script;
  final WebViewEnvironment? environment;
  const WebTabView({super.key, required this.tab, required this.script, this.environment});

  @override
  State<WebTabView> createState() => _WebTabViewState();
}

class _WebTabViewState extends State<WebTabView> {
  WebTab get tab => widget.tab;
  BrowserController get owner => tab.owner;

  late final _scripts = UnmodifiableListView<UserScript>([
    UserScript(source: widget.script, injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START, forMainFrameOnly: false),
  ]);

  static final _settings = InAppWebViewSettings(
    javaScriptEnabled: true,
    javaScriptCanOpenWindowsAutomatically: true,
    supportMultipleWindows: true,
    useShouldOverrideUrlLoading: true,
    useOnDownloadStart: true,
    useOnLoadResource: false,
    mediaPlaybackRequiresUserGesture: true,
    allowFileAccess: false,
    allowContentAccess: false,
    allowFileAccessFromFileURLs: false,
    allowUniversalAccessFromFileURLs: false,
    mixedContentMode: MixedContentMode.MIXED_CONTENT_COMPATIBILITY_MODE,
    useWideViewPort: true,
    loadWithOverviewMode: true,
    builtInZoomControls: true,
    displayZoomControls: false,
    supportZoom: true,
    isInspectable: kDebugMode,
    allowsBackForwardNavigationGestures: true,
    useHybridComposition: true,
  );

  @override
  Widget build(BuildContext context) {
    return InAppWebView(
      key: ValueKey('limon-browser-tab-${tab.id}'),
      windowId: tab.windowId,
      webViewEnvironment: widget.environment,
      initialSettings: _settings,
      initialUserScripts: _scripts,
      onWebViewCreated: tab._created,
      shouldOverrideUrlLoading: (c, action) async {
        final u = action.request.url?.toString() ?? '';
        final post = (action.request.method ?? 'GET').toUpperCase() == 'POST';
        final ok = owner.allowNavigation(tab, u, mainFrame: action.isForMainFrame, post: post);
        return ok ? NavigationActionPolicy.ALLOW : NavigationActionPolicy.CANCEL;
      },
      onLoadStart: (c, u) => owner.loadStarted(tab, u?.toString() ?? ''),
      onLoadStop: (c, u) {
        tab.loading = false;
        tab.progress = 1;
        if (u != null) tab.url = u.toString();
        tab.changed();
        unawaited(tab._refreshNav());
      },
      onReceivedError: (c, req, err) {
        if (req.isForMainFrame ?? true) {
          tab.loading = false;
          tab.changed();
        }
      },
      onProgressChanged: (c, p) {
        tab.progress = p / 100;
        tab.changed();
      },
      onTitleChanged: (c, t) {
        tab.title = t ?? '';
        tab.changed();
      },
      onUpdateVisitedHistory: (c, u, reload) {
        if (u != null) tab.url = u.toString();
        unawaited(tab._refreshNav());
      },
      onCreateWindow: (c, action) async => owner.openWindow(action.windowId) != null,
      onCloseWindow: (c) => owner.closeTabOf(tab),
      onJsAlert: (c, req) async {
        await owner.showDialog('alert', req.message ?? '', '');
        return JsAlertResponse(handledByClient: true, action: JsAlertResponseAction.CONFIRM);
      },
      onJsConfirm: (c, req) async {
        final (ok, _) = await owner.showDialog('confirm', req.message ?? '', '');
        return JsConfirmResponse(handledByClient: true, action: ok ? JsConfirmResponseAction.CONFIRM : JsConfirmResponseAction.CANCEL);
      },
      onJsPrompt: (c, req) async {
        final (ok, text) = await owner.showDialog('prompt', req.message ?? '', req.defaultValue ?? '');
        return JsPromptResponse(handledByClient: true, action: ok ? JsPromptResponseAction.CONFIRM : JsPromptResponseAction.CANCEL, value: text);
      },
      onDownloadStartRequest: (c, req) => owner.downloadRequested(req.url.toString(), req.suggestedFilename ?? req.url.pathSegments.lastOrNull ?? '文件'),
      onWebContentProcessDidTerminate: (c) => owner.tabCrashed(tab),
      onRenderProcessGone: (c, d) => owner.tabCrashed(tab),
    );
  }
}
