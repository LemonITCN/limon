/// Limon 内置浏览器的 Linux WebView：WebKitGTK 4.1 的 WebView 叠在 Flutter 窗口上（GtkOverlay），
/// 位置由 Dart 按页面里占位区域的位置给出（[LimonWebViewLinux.frame]）。原生代码见 linux/limon_webview_linux_plugin.cc。
library;

import 'dart:async';

import 'package:flutter/services.dart';

/// 一个 WebView 的原生事件（type：state、started、finished、failed、decide、scheme、window、close、dialog、crashed、
/// download、fileChooser、external）。`decide` 的返回值（bool）决定放行还是拦下。
typedef LinuxWebViewHandler = FutureOr<Object?> Function(String type, Map<String, Object?> args);

class LimonWebViewLinux {
  LimonWebViewLinux._() {
    _ch.setMethodCallHandler(_onCall);
  }

  static final LimonWebViewLinux instance = LimonWebViewLinux._();

  final MethodChannel _ch = const MethodChannel('limon_webview_linux');
  final Map<int, LinuxWebViewHandler> _handlers = {};

  /// 不属于任何已登记 WebView 的事件（下载、文件选择等也会先找对应 WebView）
  LinuxWebViewHandler? fallback;

  Future<Object?> _onCall(MethodCall call) async {
    if (call.method != 'event') return null;
    final args = Map<String, Object?>.from(call.arguments as Map);
    final type = args['type'] as String? ?? '';
    final id = args['id'] as int? ?? 0;
    final h = _handlers[id] ?? fallback;
    if (h == null) return type == 'decide' ? true : null;
    return h(type, args);
  }

  void listen(int id, LinuxWebViewHandler h) => _handlers[id] = h;
  void unlisten(int id) => _handlers.remove(id);

  Future<void>? _init;

  /// 建浏览器的配置（独立数据目录、注入脚本）；只做一次。原生不可用时抛错。
  Future<void> init({required String dataDir, required String cacheDir, required String script, bool devtools = false}) =>
      _init ??= _ch.invokeMethod<void>('init', {'dataDir': dataDir, 'cacheDir': cacheDir, 'script': script, 'devtools': devtools});

  /// 新建 WebView（[preview]：HTML 预览，临时配置，加载 [html]），返回编号
  Future<int> create({bool preview = false, String html = ''}) async =>
      (await _ch.invokeMethod<int>('create', {'preview': preview, 'html': html}))!;

  Future<void> destroy(int id) {
    _handlers.remove(id);
    return _ch.invokeMethod<void>('destroy', {'id': id});
  }

  /// 摆到窗口里的 [r]（逻辑像素，相对 Flutter 视图左上角；可以在窗口外面）
  Future<void> frame(int id, Rect r) =>
      _ch.invokeMethod<void>('frame', {'id': id, 'x': r.left, 'y': r.top, 'w': r.width, 'h': r.height});

  Future<void> load(int id, String url) => _ch.invokeMethod<void>('load', {'id': id, 'url': url});
  Future<void> back(int id) => _ch.invokeMethod<void>('back', {'id': id});
  Future<void> forward(int id) => _ch.invokeMethod<void>('forward', {'id': id});
  Future<void> reload(int id) => _ch.invokeMethod<void>('reload', {'id': id});
  Future<void> stop(int id) => _ch.invokeMethod<void>('stop', {'id': id});
  Future<void> focus(int id) => _ch.invokeMethod<void>('focus', {'id': id});

  /// 后退（-1）/ 前进（1）会到的地址
  Future<String?> history(int id, int delta) => _ch.invokeMethod<String>('history', {'id': id, 'delta': delta});

  /// 在页面里执行脚本（不受页面 CSP 限制），结果：字符串原样，其它 JSON 化，undefined / null 为 null
  Future<String?> evaluate(int id, String script) => _ch.invokeMethod<String>('evaluate', {'id': id, 'script': script});

  /// 执行异步函数体（可以 await，[args] 是函数的参数），结果同 [evaluate]
  Future<String?> call(int id, String body, Map<String, String> args) =>
      _ch.invokeMethod<String>('call', {'id': id, 'body': body, 'args': args});

  /// 可见区域截图（PNG）
  Future<Uint8List?> snapshot(int id) => _ch.invokeMethod<Uint8List>('snapshot', {'id': id});

  /// 回答挂起的 JS 弹窗
  Future<void> answerDialog(int dialogId, bool accept, String? text) =>
      _ch.invokeMethod<void>('dialog', {'dialogId': dialogId, 'accept': accept, 'text': ?text});

  /// 清除 Cookie、网站存储、缓存
  Future<void> clearData() => _ch.invokeMethod<void>('clearData');

  /// AI 正在操作（文件选择要拦、主框架跳转要问 Dart 授权）
  Future<void> setAiDriving(bool on) => _ch.invokeMethod<void>('aiDriving', {'on': on});
}
