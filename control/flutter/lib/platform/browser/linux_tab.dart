/// 内置浏览器的 Linux 实现：自写插件 limon_webview_linux（WebKitGTK 4.1）。
/// Flutter 的 Linux 端没有平台视图，WebView 是叠在 Flutter 窗口上的 GTK 控件（GtkOverlay）：
/// 浏览器面板 / 页面里的占位 [BrowserSlot] 报告位置，[LinuxWebLayer] 把当前标签页的 WebView 摆过去，
/// 其余标签页与没有占位时停在窗口左边外面（大小不变，照常运行、执行脚本、截图）。
/// 注入 agent.js 到所有 frame（document-start）；主框架跳转的逐站授权在原生的响应决定里问 [BrowserController.allowNavigation]。
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:limon_webview_linux/limon_webview_linux.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'browser_controller.dart';
import 'webview_tab.dart' show agentScript;

LimonWebViewLinux get _p => LimonWebViewLinux.instance;

/// 初始化原生浏览器配置：数据 ~/.local/share/cn.lemonit.limon/browser，缓存 ~/.cache/cn.lemonit.limon/browser
final Future<void> linuxWebReady = () async {
  final data = await getApplicationSupportDirectory();
  final cache = await getApplicationCacheDirectory();
  await _p.init(
    dataDir: '${data.path}/browser',
    cacheDir: '${cache.path}/browser',
    script: await agentScript,
    devtools: Platform.environment.containsKey('LIMON_DEVTOOLS'),
  );
}();

/// 清除内置浏览器数据：Cookie、网站存储、缓存
Future<void> clearLinuxWebData() async {
  try {
    await linuxWebReady;
    await _p.clearData();
  } catch (_) {}
}

/// 下载的文件名（地址最后一段）
String _fileName(String url) {
  final segs = Uri.tryParse(url)?.pathSegments.where((s) => s.isNotEmpty).toList() ?? const [];
  return segs.isEmpty ? '文件' : segs.last;
}

class LinuxWebTab extends BrowserTab {
  final BrowserController owner;

  /// 页面 window.open 开出来的新窗口（原生已经建好的 WebView 编号）
  final int? windowId;

  late final Future<int> _vid;
  int? _id;
  bool _disposed = false;

  LinuxWebTab(this.owner, {this.windowId}) {
    final w = windowId;
    if (w != null) {
      _id = w;
      _p.listen(w, _onEvent);
      _vid = Future.value(w);
    } else {
      _vid = linuxWebReady.then((_) => _p.create()).then((id) {
        if (_disposed) {
          unawaited(_p.destroy(id));
          throw StateError('标签页已关闭');
        }
        _id = id;
        _p.listen(id, _onEvent);
        LinuxWebLayer.current?.sync();
        return id;
      });
      _vid.ignore();
    }
  }

  /// 原生 WebView 编号（还没建好时为 null）
  int? get viewId => _id;

  @override
  Future<void> load(String url) async {
    final id = await _vid;
    url = url.trim();
    // 立刻标成加载中：调用方据此等加载完成
    this.url = url;
    loading = true;
    navGen++;
    changed();
    await _p.load(id, url);
  }

  @override
  Future<void> goBack() async => _p.back(await _vid);

  @override
  Future<void> goForward() async => _p.forward(await _vid);

  @override
  Future<void> reload() async => _p.reload(await _vid);

  @override
  Future<void> stopLoading() async {
    final id = _id;
    if (id != null) await _p.stop(id);
  }

  @override
  Future<String?> historyUrl(int delta) async => _p.history(await _vid, delta);

  @override
  Future<String> exec(String json) async {
    final id = await _vid;
    final has = await _p.evaluate(id, "typeof window.__limonAgent === 'object'");
    if (has != 'true') await _p.evaluate(id, '${await agentScript}\n;true');
    final r = await _p.call(id, 'return await window.__limonAgent.exec(json);', {'json': json});
    if (r == null) throw StateError('页面没有返回结果');
    return r;
  }

  @override
  Future<Uint8List?> screenshot() async => _p.snapshot(await _vid);

  void _apply(Map<String, Object?> a) {
    final u = a['url'];
    if (u is String && u.isNotEmpty) url = u;
    final t = a['title'];
    if (t is String) title = t;
    canBack = a['canBack'] == true;
    canForward = a['canForward'] == true;
    final p = a['progress'];
    if (p is num) progress = p.toDouble();
  }

  FutureOr<Object?> _onEvent(String type, Map<String, Object?> a) {
    if (_disposed) return type == 'decide' ? true : null;
    switch (type) {
      case 'state':
        _apply(a);
        changed();
      case 'started':
        _apply(a);
        loading = true;
        navGen++;
        changed();
      case 'finished' || 'failed':
        _apply(a);
        loading = false;
        if (type == 'finished') progress = 1;
        changed();
      case 'decide':
        // AI 操作时主框架要跳到还没授权的网站：拦下，记在 blockedNav，由控制器问授权后再打开
        return owner.allowNavigation(this, a['url'] as String? ?? '', post: a['post'] == true);
      case 'scheme':
        owner.allowNavigation(this, a['url'] as String? ?? '');
      case 'window':
        final child = a['child'] as int?;
        if (child != null && owner.openWindow(child) == null) unawaited(_p.destroy(child));
      case 'close':
        owner.closeTabOf(this);
      case 'dialog':
        final did = a['dialogId'] as int? ?? 0;
        owner
            .showDialog(a['kind'] as String? ?? 'alert', a['message'] as String? ?? '', a['defaultValue'] as String? ?? '')
            .then((r) => _p.answerDialog(did, r.$1, r.$2));
      case 'crashed':
        owner.tabCrashed(this);
      case 'download':
        final u = a['url'] as String? ?? '';
        owner.downloadRequested(u, _fileName(u));
      case 'fileChooser':
        owner.fileChooserAllowed();
    }
    return null;
  }

  @override
  void dispose() {
    _disposed = true;
    final id = _id;
    if (id != null) unawaited(_p.destroy(id).catchError((_) {}));
    super.dispose();
  }
}

/// 把各标签页的 WebView 摆到占位处（当前标签页）或窗口外面（其余），并告诉原生 AI 是否在操作
class LinuxWebLayer {
  final BrowserController ctl;
  final Map<int, Rect> _sent = {};
  bool _ai = false;

  static LinuxWebLayer? current;

  LinuxWebLayer(this.ctl) {
    current = this;
    ctl.addListener(sync);
    _p.fallback = (type, a) {
      if (type == 'download') {
        final u = a['url'] as String? ?? '';
        ctl.downloadRequested(u, _fileName(u));
      }
      return type == 'decide' ? true : null;
    };
  }

  void sync() {
    final r = ctl.slotRect;
    final size = r?.size ?? ctl.parkedSize;
    final parked = Rect.fromLTWH(-size.width - 64, 0, size.width, size.height);
    final live = <int>{};
    for (var i = 0; i < ctl.tabs.length; i++) {
      final t = ctl.tabs[i];
      final id = t is LinuxWebTab ? t.viewId : null;
      if (id == null) continue;
      live.add(id);
      final rect = i == ctl.current && r != null ? r : parked;
      if (_sent[id] == rect) continue;
      _sent[id] = rect;
      unawaited(_p.frame(id, rect).catchError((_) {}));
    }
    _sent.removeWhere((id, _) => !live.contains(id));
    final ai = ctl.aiDriving;
    if (ai != _ai) {
      _ai = ai;
      unawaited(_p.setAiDriving(ai).catchError((_) {}));
    }
  }

  void dispose() {
    ctl.removeListener(sync);
    if (identical(current, this)) current = null;
    _p.fallback = null;
  }
}

/// HTML 预览的网页区（Linux）：临时配置的 WebView 摆在这里；点到的 http / https 链接交给系统浏览器
class LinuxHtmlView extends StatefulWidget {
  final String html;
  final ValueChanged<String> onTitle;
  const LinuxHtmlView({super.key, required this.html, required this.onTitle});

  @override
  State<LinuxHtmlView> createState() => _LinuxHtmlViewState();
}

class _LinuxHtmlViewState extends State<LinuxHtmlView> {
  int? _id;
  Rect? _rect;
  bool _gone = false;

  @override
  void initState() {
    super.initState();
    linuxWebReady.then((_) => _p.create(preview: true, html: widget.html)).then((id) {
      if (_gone) {
        unawaited(_p.destroy(id));
        return;
      }
      _id = id;
      _p.listen(id, _onEvent);
      _place(_rect);
    }, onError: (_) {});
  }

  Object? _onEvent(String type, Map<String, Object?> a) {
    switch (type) {
      case 'state' || 'finished':
        final t = a['title'] as String? ?? '';
        if (mounted) widget.onTitle(t.startsWith('about:') || t.startsWith('data:') ? '' : t);
      case 'external':
        final u = Uri.tryParse(a['url'] as String? ?? '');
        if (u != null) unawaited(launchUrl(u, mode: LaunchMode.externalApplication));
    }
    return type == 'decide' ? true : null;
  }

  void _place(Rect? r) {
    _rect = r;
    final id = _id;
    if (id == null) return;
    final size = r?.size ?? const Size(800, 600);
    unawaited(_p.frame(id, r ?? Rect.fromLTWH(-size.width - 64, 0, size.width, size.height)).catchError((_) {}));
  }

  @override
  void dispose() {
    _gone = true;
    final id = _id;
    if (id != null) unawaited(_p.destroy(id).catchError((_) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    final visible = (route?.isCurrent ?? true) && TickerMode.valuesOf(context).enabled;
    return _RectReporter(visible: visible, onRect: (r) {
      if (r != _rect) _place(r);
    });
  }
}

/// 每帧画完后报告自己在窗口里的位置（不显示时报 null）
class _RectReporter extends LeafRenderObjectWidget {
  final bool visible;
  final ValueChanged<Rect?> onRect;
  const _RectReporter({required this.visible, required this.onRect});

  @override
  RenderObject createRenderObject(BuildContext context) => _RectBox(visible, onRect);

  @override
  void updateRenderObject(BuildContext context, _RectBox r) {
    r.visible = visible;
    r.onRect = onRect;
  }
}

class _RectBox extends RenderBox {
  bool visible;
  ValueChanged<Rect?> onRect;
  _RectBox(this.visible, this.onRect);

  bool _watching = false;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _watching = true;
    _tick();
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// 每一帧画完后核对一次位置（祖先平移不会让这里重画）
  void _tick() {
    if (!_watching) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!_watching) return;
      if (attached && hasSize) onRect(visible && !size.isEmpty ? localToGlobal(Offset.zero) & size : null);
      _tick();
    });
  }

  @override
  void detach() {
    _watching = false;
    onRect(null);
    super.detach();
  }

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void paint(PaintingContext context, Offset offset) {}

  @override
  bool hitTestSelf(Offset position) => true;
}
