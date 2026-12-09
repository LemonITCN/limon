/// 整个 App 唯一的内置浏览器（docs/browser.md）：多个会话共用，最多 8 个标签页。
/// 收事件流里的 browser_call，串行执行，结果 POST 回服务器；逐站授权、JS 弹窗、新窗口、接管 / 停止。
/// 这里不碰具体 WebView：标签页由 [BrowserTab] 的实现类提供（webview_tab.dart），单元测试用假标签页。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../../core/client.dart' show LimonError;
import '../../models/json.dart';
import '../../state/app_state.dart';
import '../ohos.dart';
import 'browser_logic.dart';
import 'shot.dart';

/// 一个标签页。状态字段由实现类在 WebView 回调里更新，再调 [changed]。
abstract class BrowserTab extends ChangeNotifier {
  static int _seq = 0;
  final int id = ++_seq;

  String title = '';
  String url = '';
  double progress = 0;
  bool loading = false;
  bool canBack = false;
  bool canForward = false;

  /// 每开始一次主框架导航 +1
  int navGen = 0;

  /// AI 操作时被拦下、等用户授权的导航
  String? blockedNav;
  bool blockedPost = false;

  String get displayTitle {
    if (title.trim().isNotEmpty) return title.trim();
    if (url.isEmpty || url == 'about:blank') return '新标签页';
    return url;
  }

  void changed() => notifyListeners();

  Future<void> load(String url);
  Future<void> goBack();
  Future<void> goForward();
  Future<void> reload();
  Future<void> stopLoading();

  /// 后退（-1）/ 前进（1）会到的地址；没有返回 null
  Future<String?> historyUrl(int delta);

  /// 调注入脚本 `__limonAgent.exec(json)`，返回结果 JSON 字符串；脚本不在就先注入
  Future<String> exec(String json);

  /// 可见区域截图（PNG 或 JPEG）
  Future<Uint8List?> screenshot();
}

/// 正在执行的一步
class ActiveCall {
  final String callId;
  final String sessionId;
  final String label;
  const ActiveCall(this.callId, this.sessionId, this.label);
}

/// 顶部授权条「Limon 想访问 example.com」
class PermissionPrompt {
  final String site;
  final String sessionId;
  final Completer<Grant> answer = Completer<Grant>();
  PermissionPrompt(this.site, this.sessionId);
}

/// 挂起的 alert / confirm / prompt
class PendingDialog {
  static int _seq = 0;
  final int id = ++_seq;
  final String kind;
  final String message;
  final String defaultValue;
  final Completer<(bool, String?)> result = Completer<(bool, String?)>();
  Timer? timeout;

  PendingDialog(this.kind, this.message, this.defaultValue);

  String get kindLabel => switch (kind) {
        'confirm' => '确认框',
        'prompt' => '输入框',
        _ => '提示框',
      };

  String describe() => '$kindLabel「${message.length > 200 ? message.substring(0, 200) : message}」';
}

class CallResult {
  final bool ok;
  final String text;
  final String? image;
  final String? url;
  final String? title;
  const CallResult(this.ok, this.text, {this.image, this.url, this.title});

  Json toJson() => {
        'ok': ok,
        'text': text,
        if (image != null) 'image': image,
        if (image != null) 'image_mime': 'image/jpeg',
        if (url != null) 'url': url,
        if (title != null) 'title': title,
      };
}

CallResult _fail(String text) => CallResult(false, text);

/// 最近一张截图：截图像素 → 原图像素 → CSS 像素
class _Shot {
  final double scale;
  final double offX;
  final double offY;
  final double pxPerCss;
  const _Shot(this.scale, this.offX, this.offY, this.pxPerCss);
}

/// 这一步被停止 / 超时 / 接管
class _Abort implements Exception {
  final String reason;
  const _Abort(this.reason);
}

/// 一步的上下文：放在 Zone 里，停止后还在跑的异步代码（Dart 没法真的取消）走到下一个等待点就退出。
class _Call {
  final String id;
  final Completer<void> abort = Completer<void>();
  String reason = '已停止';
  _Call(this.id);

  bool get aborted => abort.isCompleted;

  void cancel(String r) {
    if (abort.isCompleted) return;
    reason = r;
    abort.complete();
  }
}

const _zoneKey = #limonBrowserCall;

/// 发请求：默认走 app.client，测试里换成假的
typedef BrowserSend = Future<dynamic> Function(String method, String path, Json body);

class BrowserController extends ChangeNotifier {
  final AppState app;

  /// 建一个标签页（[windowId]：页面 window.open 开的新窗口）
  final BrowserTab Function(BrowserController c, {int? windowId}) createTab;

  /// 这台设备能不能用内置浏览器
  final bool supported;

  /// 清除 WebView 的 Cookie、存储、缓存
  final Future<void> Function()? clearPlatformData;

  /// 用户在浏览器里点了下载：交给系统浏览器
  final void Function(String url)? openExternal;

  /// 手机：App 在后台时 WebView 可能被挂起
  final bool mobile;

  late final BrowserSend _send;

  BrowserController({
    required this.app,
    required this.createTab,
    this.supported = true,
    this.clearPlatformData,
    this.openExternal,
    bool? mobile,
    BrowserSend? send,
  }) : mobile = mobile ?? isMobileOs {
    _send = send ?? _clientSend;
  }

  Future<dynamic> _clientSend(String method, String path, Json body) async {
    final c = app.client;
    if (c == null) throw const LimonError(0, 'network', '未连接服务器');
    return method == 'PUT' ? c.put(path, body) : c.post(path, body);
  }

  /// App 里唯一的实例（BrowserHost 建）；没有时（测试、未接上）为 null
  static BrowserController? instance;

  final List<BrowserTab> tabs = [];
  int current = 0;

  /// 宽屏：会话右侧的浏览器面板开着
  bool panelOpen = false;

  /// 手机：全屏浏览器页正在显示
  bool pageOpen = false;

  ActiveCall? active;
  bool takeover = false;
  PermissionPrompt? prompt;
  PendingDialog? dialog;

  late final SiteGrants grants = SiteGrants(() => app.prefs.browserAlwaysSites);

  bool get enabled => supported && app.prefs.browserEnabled;
  BrowserTab? get currentTab => current >= 0 && current < tabs.length ? tabs[current] : null;
  bool get aiDriving => active != null && !takeover;

  /// 有要用户看的东西（手机对话页顶部提示）
  bool get needsAttention => active != null || prompt != null || dialog != null;

  final List<Json> _queue = [];
  bool _running = false;
  final Set<String> _cancelled = {};
  _Call? _call;
  final List<String> _notes = [];
  _Shot? _lastShot;

  // ---------------- 设置 ----------------

  /// PUT /api/me/browser：登录后、每次连上事件流、改开关时
  Future<void> report() async {
    try {
      await _send('PUT', '/api/me/browser', {'enabled': enabled});
    } catch (_) {}
  }

  void setEnabled(bool on) {
    app.prefs.browserEnabled = on;
    if (!on) {
      panelOpen = false;
      _call?.cancel('当前设备的内置浏览器已关闭');
    }
    notifyListeners();
    unawaited(report());
  }

  void removeAlwaysSite(String site) {
    app.prefs.browserAlwaysSites = app.prefs.browserAlwaysSites.where((e) => e != site).toList();
    notifyListeners();
  }

  /// 清除内置浏览器数据：关掉全部标签页，删掉 Cookie、存储、缓存（登录态一起没了）
  Future<void> clearData() async {
    while (tabs.isNotEmpty) {
      closeTab(tabs.length - 1);
    }
    grants.clear();
    notifyListeners();
    await clearPlatformData?.call();
  }

  // ---------------- 标签页 ----------------

  BrowserTab? newTab({String? url, int? windowId}) {
    if (tabs.length >= BrowserLogic.maxTabs) return null;
    final t = createTab(this, windowId: windowId);
    tabs.add(t);
    current = tabs.length - 1;
    notifyListeners();
    if (url != null) unawaited(t.load(url));
    return t;
  }

  /// 打开浏览器时至少有一个标签页
  void ensureTab() {
    if (tabs.isEmpty && enabled) newTab();
  }

  void selectTab(int i) {
    if (i < 0 || i >= tabs.length) return;
    current = i;
    notifyListeners();
  }

  void closeTab(int i) {
    if (i < 0 || i >= tabs.length) return;
    final t = tabs.removeAt(i);
    if (current > i) current--;
    if (current >= tabs.length) current = tabs.length - 1;
    if (current < 0) current = 0;
    notifyListeners();
    // 先让界面把它的 WebView 拿掉，再释放
    SchedulerBinding.instance.addPostFrameCallback((_) => t.dispose());
  }

  void closeTabOf(BrowserTab t) => closeTab(tabs.indexOf(t));

  String _tabsText() => BrowserLogic.tabsText([for (final t in tabs) (t.title, t.url)], current);

  // ---------------- 用户操作 ----------------

  void openPanel() {
    ensureTab();
    panelOpen = true;
    notifyListeners();
  }

  void closePanel() {
    panelOpen = false;
    notifyListeners();
  }

  void setPageOpen(bool v) {
    if (pageOpen == v) return;
    pageOpen = v;
    if (v) ensureTab();
    notifyListeners();
  }

  /// 地址栏：用户自己打开的网站在本次运行期间对所有会话都算已授权。返回出错文字。
  String? userOpen(String input) {
    final url = BrowserLogic.fromAddressBar(input);
    if (url == null) return '只能打开 http:// 或 https:// 网址';
    grants.grantUser(BrowserLogic.site(url));
    final t = currentTab ?? newTab();
    if (t == null) return '打不开标签页';
    unawaited(t.load(url));
    return null;
  }

  void answerPrompt(Grant g) {
    final p = prompt;
    if (p != null && !p.answer.isCompleted) p.answer.complete(g);
  }

  void answerDialog(bool accept, [String? text]) => _resolveDialog(accept, text);

  /// 〔停止〕：取消这一轮
  Future<void> stopAi() async {
    final a = active;
    if (a == null) return;
    _call?.cancel('已停止');
    try {
      await _send('POST', '/api/sessions/${a.sessionId}/cancel', const {});
    } catch (_) {}
  }

  /// 〔接管〕：暂停 AI 直到用户点〔交还〕
  void takeOver() {
    takeover = true;
    _call?.cancel('用户接管了浏览器，请等用户交还后再操作');
    notifyListeners();
  }

  void handBack() {
    takeover = false;
    notifyListeners();
  }

  // ---------------- 事件流 ----------------

  /// 事件流的每条消息（AppState.eventTaps）
  void handleEvent(Json o) {
    switch (jStr(o['type'])) {
      case 'browser_call':
        _queue.add(o);
        unawaited(_drain());
      case 'browser_cancel':
        _cancel(jStr(o['call_id']));
    }
  }

  void _cancel(String callId) {
    final c = _call;
    if (c != null && c.id == callId) {
      c.cancel('已停止');
    } else if (_queue.any((e) => jStr(e['call_id']) == callId)) {
      _cancelled.add(callId);
    }
  }

  Future<void> _drain() async {
    if (_running) return;
    _running = true;
    try {
      while (_queue.isNotEmpty) {
        await runCall(_queue.removeAt(0));
      }
    } finally {
      _running = false;
    }
  }

  /// 执行一步并回报（测试直接调）
  Future<CallResult?> runCall(Json o) async {
    final id = jStr(o['call_id']);
    if (id.isEmpty) return null;
    if (_cancelled.remove(id)) {
      const r = CallResult(false, '已停止');
      await _post(id, r);
      return r;
    }
    final sid = jStr(o['session_id']);
    final tool = jStr(o['tool']);
    final args = jMap(o['args']);
    var timeout = jInt(o['timeout_ms'], 30000);
    if (timeout < 5000) timeout = 5000;
    CallResult r;
    if (!supported) {
      r = _fail('当前设备的内置浏览器不可用');
    } else if (!enabled) {
      r = _fail('当前设备的内置浏览器已关闭（在设置里可以打开）');
    } else if (takeover) {
      r = _fail('用户正在接管浏览器，请等用户交还后再操作');
    } else if (mobile && !app.foreground) {
      r = _fail('设备上的 Limon 在后台，请打开 App');
    } else {
      final summary = jStr(args['summary']);
      active = ActiveCall(id, sid, summary.isNotEmpty ? summary : (BrowserLogic.titles[tool] ?? '浏览器操作'));
      panelOpen = true;
      _notes.clear();
      final call = _Call(id);
      _call = call;
      final timer = Timer(Duration(milliseconds: timeout - 1000), () => call.cancel('这一步超时了（可能在等用户授权，或页面太慢）'));
      notifyListeners();
      try {
        final res = await runZoned(() => _guard(_perform(tool, args, sid)), zoneValues: {_zoneKey: call});
        r = _withNotes(res);
      } on _Abort catch (e) {
        r = _fail(e.reason);
      } catch (e) {
        final s = e is LimonError ? e.message : e.toString();
        r = _fail(s.trim().isEmpty ? '浏览器执行出错' : s);
      } finally {
        timer.cancel();
        call.cancel('已结束');
        active = null;
        _call = null;
        grants.endCall();
        final p = prompt;
        if (p != null && !p.answer.isCompleted) p.answer.complete(Grant.deny);
        prompt = null;
        notifyListeners();
      }
    }
    lastCall = (tool, r);
    await _post(id, r);
    return r;
  }

  /// 最近一步的工具与结果（真窗口测试核对用）
  @visibleForTesting
  (String, CallResult)? lastCall;

  CallResult _withNotes(CallResult r) {
    final extra = [..._notes];
    final d = dialog;
    if (d != null) extra.add('页面有一个弹窗：${d.describe()}，用 browser_dialog 处理');
    final t = currentTab;
    return CallResult(r.ok, extra.isEmpty ? r.text : '${r.text}\n\n${extra.join('\n')}', image: r.image, url: r.url ?? t?.url, title: r.title ?? t?.title);
  }

  Future<void> _post(String callId, CallResult r) async {
    try {
      await _send('POST', '/api/browser/calls/${Uri.encodeComponent(callId)}/result', r.toJson());
    } catch (_) {}
  }

  // ---------------- 等待点 ----------------

  /// 当前这一步（Zone 里取）；停止后再走到等待点就抛 [_Abort]
  _Call? get _zoneCall => Zone.current[_zoneKey] as _Call?;

  Future<T> _guard<T>(Future<T> f) {
    final c = _zoneCall;
    if (c == null) return f;
    if (c.aborted) return Future.error(_Abort(c.reason));
    return Future.any<T>([f, c.abort.future.then<T>((_) => throw _Abort(c.reason))]);
  }

  Future<void> _sleep(int ms) => _guard(Future<void>.delayed(Duration(milliseconds: ms)));

  void _check() {
    final c = _zoneCall;
    if (c != null && c.aborted) throw _Abort(c.reason);
  }

  // ---------------- 各工具 ----------------

  Future<CallResult> _perform(String tool, Json a, String sid) async {
    switch (tool) {
      case 'navigate':
        return _navigate(a, sid);
      case 'tabs':
        return _tabsTool(a, sid);
      case 'screenshot':
        return _screenshot(a);
      case 'wait_for':
        return _waitFor(a);
      case 'dialog':
        return _dialogTool(a, sid);
    }
    if (BrowserLogic.readTools.contains(tool)) {
      final t = _needTab();
      final r = await _exec(t, BrowserLogic.agentCmd(tool), a);
      return CallResult(jBool(r['ok']), jStr(r['text']));
    }
    if (BrowserLogic.writeTools.contains(tool)) return _write(tool, a, sid);
    return _fail('不支持的浏览器工具 $tool');
  }

  BrowserTab _needTab() {
    final t = currentTab ?? newTab();
    if (t == null) throw const _Abort('打不开标签页');
    return t;
  }

  Future<CallResult> _navigate(Json a, String sid) async {
    final raw = jStr(a['url']).trim();
    final n = a['tab'] == null ? null : jInt(a['tab']);
    if (n != null) {
      if (n < 1 || n > tabs.length) return _fail('没有第 $n 个标签页');
      selectTab(n - 1);
    }
    final BrowserTab tab;
    if (jBool(a['new_tab'])) {
      final t = newTab();
      if (t == null) return _fail('最多只能开 ${BrowserLogic.maxTabs} 个标签页，请先关掉一些');
      tab = t;
    } else {
      tab = _needTab();
    }
    final gen = tab.navGen;
    switch (raw) {
      case 'back' || 'forward':
        final delta = raw == 'back' ? -1 : 1;
        final u = await _guard(tab.historyUrl(delta));
        if (u == null) return _fail(raw == 'back' ? '没有可以后退的页面' : '没有可以前进的页面');
        // 历史记录里的页面不再问授权
        grants.grantCall(BrowserLogic.site(u));
        await (delta < 0 ? tab.goBack() : tab.goForward());
      case 'reload':
        grants.grantCall(BrowserLogic.site(tab.url));
        await tab.reload();
      default:
        if (!BrowserLogic.allowedUrl(raw)) return _fail('只能打开 http:// 或 https:// 网址');
        final site = BrowserLogic.site(raw);
        if (!await _ensureAllowed(sid, site)) return _fail('用户没有允许访问 $site');
        await tab.load(raw);
    }
    await _afterAction(tab, sid, gen, startWait: 2000);
    final t2 = currentTab ?? tab;
    if (dialog != null) return CallResult(true, '已打开 ${t2.url}');
    return CallResult(true, await _snapshotText(t2));
  }

  Future<CallResult> _tabsTool(Json a, String sid) async {
    switch (jStr(a['action'], 'list')) {
      case 'list':
        break;
      case 'new':
        final url = jStr(a['url']).trim();
        if (url.isNotEmpty) {
          if (!BrowserLogic.allowedUrl(url)) return _fail('只能打开 http:// 或 https:// 网址');
          final site = BrowserLogic.site(url);
          if (!await _ensureAllowed(sid, site)) return _fail('用户没有允许访问 $site');
        }
        final t = newTab();
        if (t == null) return _fail('最多只能开 ${BrowserLogic.maxTabs} 个标签页，请先关掉一些');
        if (url.isNotEmpty) {
          final g = t.navGen;
          await t.load(url);
          await _afterAction(t, sid, g, startWait: 2000);
        }
      case 'select':
        if (a['tab'] == null) return _fail('缺少 tab（标签页编号）');
        final n = jInt(a['tab']);
        if (n < 1 || n > tabs.length) return _fail('没有第 $n 个标签页');
        selectTab(n - 1);
      case 'close':
        final n = a['tab'] == null ? current + 1 : jInt(a['tab']);
        if (n < 1 || n > tabs.length) return _fail('没有第 $n 个标签页');
        closeTab(n - 1);
      default:
        return _fail('action 只能是 list / new / select / close');
    }
    return CallResult(true, _tabsText());
  }

  Future<CallResult> _write(String tool, Json a, String sid) async {
    final tab = _needTab();
    var args = a;
    if ((tool == 'click' || tool == 'hover') && jStr(a['ref']).isEmpty) {
      final x = a['x'], y = a['y'];
      if (x is! num || y is! num) return _fail('需要 ref，或坐标 x、y');
      final shot = _lastShot ?? await _currentShot(tab);
      args = {
        ...a,
        'x': (x / shot.scale + shot.offX) / shot.pxPerCss,
        'y': (y / shot.scale + shot.offY) / shot.pxPerCss,
      };
    }
    final url0 = tab.url;
    final gen = tab.navGen;
    final r = await _exec(tab, BrowserLogic.agentCmd(tool), args);
    if (!jBool(r['ok']) && dialog == null && tab.navGen == gen) return CallResult(false, jStr(r['text']));
    await _afterAction(tab, sid, gen);
    final t2 = currentTab ?? tab;
    if (dialog != null) return CallResult(true, jStr(r['text']));
    final snap = await _snapshotText(t2);
    final prefix = !identical(t2, tab)
        ? '已在新标签页打开 ${t2.url}\n'
        : (t2.url != url0 ? '页面已跳转到 ${t2.url}\n' : '');
    return CallResult(true, '$prefix${jStr(r['text'])}\n$snap');
  }

  Future<CallResult> _waitFor(Json a) async {
    final text = jStr(a['text']);
    final gone = jStr(a['text_gone']);
    final secs = a['seconds'] is num ? (a['seconds'] as num).toDouble() : null;
    if (text.isEmpty && gone.isEmpty) {
      final s = (secs ?? 1.0).clamp(0.0, 30.0);
      await _sleep((s * 1000).round());
      return CallResult(true, '已等待 ${BrowserLogic.fmtSeconds(s)} 秒');
    }
    final limit = (secs ?? 10.0).clamp(1.0, 30.0);
    final tab = _needTab();
    final sw = Stopwatch()..start();
    while (sw.elapsedMilliseconds < limit * 1000) {
      if (!tab.loading) {
        final r = await _exec(tab, 'has_text', {'text': text, 'text_gone': gone}, timeoutMs: 5000);
        if (dialog != null) return const CallResult(true, '等待时页面弹出了弹窗');
        final okText = text.isEmpty || jBool(r['found']);
        final okGone = gone.isEmpty || jBool(r['gone']);
        if (okText && okGone) {
          return CallResult(true, [if (text.isNotEmpty) '「$text」已出现', if (gone.isNotEmpty) '「$gone」已消失'].join('，'));
        }
      }
      await _sleep(300);
    }
    return _fail('等了 ${BrowserLogic.fmtSeconds(limit)} 秒，${[if (text.isNotEmpty) '还没出现「$text」', if (gone.isNotEmpty) '「$gone」还在'].join('，')}');
  }

  Future<CallResult> _dialogTool(Json a, String sid) async {
    final d = dialog;
    if (d == null) return _fail('现在没有弹窗');
    final accept = jBool(a['accept']);
    final tab = _needTab();
    final gen = tab.navGen;
    _resolveDialog(accept, a['prompt_text'] is String ? a['prompt_text'] as String : null);
    final head = '${accept ? '已确定' : '已取消'}${d.describe()}';
    await _afterAction(tab, sid, gen);
    if (dialog != null) return CallResult(true, head);
    return CallResult(true, '$head\n${await _snapshotText(currentTab ?? tab)}');
  }

  Future<CallResult> _screenshot(Json a) async {
    final tab = _needTab();
    final d = dialog;
    if (d != null) return _fail('页面有一个弹窗还没处理：${d.describe()}，请先用 browser_dialog 处理');
    final st = await _exec(tab, 'state', const {}, timeoutMs: 5000);
    final vw = _num(jMap(st['viewport'])['width']);
    final ref = jStr(a['ref']);
    Rect? css;
    if (ref.isNotEmpty) {
      final r = await _exec(tab, 'rect', {'ref': ref});
      if (!jBool(r['ok'])) return CallResult(false, jStr(r['text']));
      final rc = jMapOrNull(r['rect']);
      if (rc == null) return _fail('取不到元素位置');
      css = Rect.fromLTWH(_num(rc['left']), _num(rc['top']), _num(rc['width']), _num(rc['height']));
      await _sleep(150);
    }
    final png = await _guard(tab.screenshot());
    if (png == null || png.isEmpty) return _fail('浏览器还没显示出来，截不了图');
    final s = await _guard(processShot(png, cssRect: css, viewportCssWidth: vw));
    _lastShot = _Shot(s.scale, s.offX, s.offY, s.pxPerCss);
    final what = ref.isNotEmpty ? '元素 $ref 的截图' : '可见区域截图';
    return CallResult(
      true,
      '$what，${s.width}×${s.height} 像素（${tab.title.trim().isEmpty ? '无标题' : tab.title} — ${tab.url}）。click / hover 的 x、y 坐标按这张图的像素给。',
      image: base64Encode(s.jpeg),
    );
  }

  /// 还没截过图时按当前可见区域算（截一张不回给模型）
  Future<_Shot> _currentShot(BrowserTab tab) async {
    final st = await _exec(tab, 'state', const {}, timeoutMs: 5000);
    final vw = _num(jMap(st['viewport'])['width']);
    final png = await _guard(tab.screenshot());
    if (png == null || png.isEmpty) return const _Shot(1, 0, 0, 1);
    final s = await _guard(processShot(png, viewportCssWidth: vw, encode: false));
    return _Shot(s.scale, 0, 0, s.pxPerCss);
  }

  static double _num(Object? v) => v is num ? v.toDouble() : 0;

  // ---------------- 授权、等待、注入脚本 ----------------

  Future<bool> _ensureAllowed(String sid, String site) async {
    if (grants.allowed(sid, site)) return true;
    final p = PermissionPrompt(site, sid);
    prompt = p;
    notifyListeners();
    Grant g;
    try {
      g = await _guard(p.answer.future.timeout(BrowserLogic.permissionWait, onTimeout: () => Grant.deny));
    } finally {
      if (identical(prompt, p)) {
        prompt = null;
        notifyListeners();
      }
    }
    switch (g) {
      case Grant.once:
        grants.grantCall(site);
      case Grant.session:
        grants.grantSession(sid, site);
      case Grant.always:
        final list = app.prefs.browserAlwaysSites;
        if (!list.contains(site)) app.prefs.browserAlwaysSites = [...list, site];
      case Grant.deny:
        return false;
    }
    return true;
  }

  /// 动作之后：等导航（若有）加载完、处理被拦下的跨站跳转、等页面稳定
  Future<void> _afterAction(BrowserTab tab, String sid, int gen, {int startWait = 400}) async {
    await _awaitLoad(tab, gen, startWait);
    for (var i = 0; i < 5; i++) {
      // 点击可能开了新标签页：被拦下的导航在原标签或新标签上
      final bt = [tab, ?currentTab].where((t) => t.blockedNav != null).firstOrNull;
      if (bt == null) break;
      final u = bt.blockedNav!;
      final post = bt.blockedPost;
      bt.blockedNav = null;
      final s = BrowserLogic.site(u);
      if (await _ensureAllowed(sid, s)) {
        if (post) {
          _notes.add('用户已允许访问 $s，但刚才提交的表单已被拦下，请重新操作一次');
        } else {
          final g = bt.navGen;
          await bt.load(u);
          await _awaitLoad(bt, g, 2000);
        }
      } else {
        _notes.add('页面要跳转到 $s，用户没有允许，已停在原页面');
      }
    }
    final t = currentTab ?? tab;
    if (dialog == null) await _exec(t, 'settle', {'max': 3000}, timeoutMs: 5000);
  }

  Future<void> _awaitLoad(BrowserTab tab, int gen, int startWait) async {
    final s0 = Stopwatch()..start();
    while (tab.navGen == gen && !tab.loading && s0.elapsedMilliseconds < startWait) {
      await _sleep(50);
    }
    if (tab.navGen == gen && !tab.loading) return;
    final s1 = Stopwatch()..start();
    while (tab.loading && dialog == null) {
      if (s1.elapsed > BrowserLogic.loadWait) {
        _notes.add('页面 30 秒还没加载完，下面是目前的内容');
        return;
      }
      await _sleep(100);
    }
  }

  Future<String> _snapshotText(BrowserTab tab) async => jStr((await _exec(tab, 'snapshot', {'max_chars': 8000}))['text']);

  /// 调注入脚本的一个命令，拿 JSON 结果；弹窗、跳转、超时都提前返回
  Future<Json> _exec(BrowserTab tab, String cmd, Json args, {int timeoutMs = 25000}) async {
    _check();
    final d0 = dialog;
    if (d0 != null) return _err('页面有一个弹窗还没处理：${d0.describe()}，请先用 browser_dialog 处理');
    final gen = tab.navGen;
    String? res;
    Object? error;
    var done = false;
    tab.exec(jsonEncode({'cmd': cmd, 'args': args})).then((v) {
      res = v;
      done = true;
    }, onError: (Object e) {
      error = e;
      done = true;
    });
    final sw = Stopwatch()..start();
    while (!done) {
      final d = dialog;
      if (d != null) return _ok('页面弹出了${d.describe()}');
      if (tab.navGen != gen) return _ok('已执行，页面开始跳转');
      if (sw.elapsedMilliseconds > timeoutMs) return _err('页面没有响应（${timeoutMs ~/ 1000} 秒）');
      await _sleep(40);
    }
    if (error != null) {
      // 执行中页面跳走了，脚本的 Promise 会被丢掉
      if (tab.navGen != gen) return _ok('已执行，页面开始跳转');
      return _err('页面还没准备好，请稍后重试（$error）');
    }
    try {
      return jMap(jsonDecode(res ?? ''));
    } catch (_) {
      return _err('页面返回的结果格式不对');
    }
  }

  static Json _err(String text) => {'ok': false, 'text': text};
  static Json _ok(String text) => {'ok': true, 'text': text};

  // ---------------- WebView 回调（实现类调） ----------------

  /// 主框架要导航到 [url]：返回 false 就拦下
  bool allowNavigation(BrowserTab tab, String url, {bool mainFrame = true, bool post = false}) {
    if (!mainFrame) return true;
    if (!BrowserLogic.allowedUrl(url)) {
      if (url.startsWith('about:') || url.startsWith('data:') || url.startsWith('blob:')) return true;
      final i = url.indexOf(':');
      if (aiDriving) _notes.add('页面要打开不支持的地址（${i > 0 ? url.substring(0, i) : url}:），已拒绝');
      return false;
    }
    final a = active;
    if (a != null && !takeover && !grants.allowed(a.sessionId, BrowserLogic.site(url))) {
      tab.blockedNav = url;
      tab.blockedPost = post;
      return false;
    }
    return true;
  }

  /// 开始加载（兜底：表单 POST 之类没经过 [allowNavigation] 的跨站跳转在这里拦）。返回 false 表示已拦下。
  bool loadStarted(BrowserTab tab, String url) {
    tab.loading = true;
    tab.navGen++;
    if (url.isNotEmpty) tab.url = url;
    final a = active;
    if (a != null && !takeover && BrowserLogic.allowedUrl(url) && !grants.allowed(a.sessionId, BrowserLogic.site(url))) {
      unawaited(tab.stopLoading());
      tab.blockedNav = url;
      tab.blockedPost = true;
      tab.loading = false;
      tab.changed();
      return false;
    }
    tab.changed();
    return true;
  }

  /// 页面要开新窗口：在内置浏览器里开新标签页；满了返回 null
  BrowserTab? openWindow(int? windowId) {
    final t = newTab(windowId: windowId);
    if (t == null && aiDriving) _notes.add('页面要打开新窗口，但标签页已满 ${BrowserLogic.maxTabs} 个');
    return t;
  }

  /// 网页进程崩溃：关掉这个标签页
  void tabCrashed(BrowserTab t) {
    closeTabOf(t);
    if (aiDriving) _notes.add('网页的渲染进程崩溃了，这个标签页已关闭');
  }

  /// 下载：模型触发的取消；用户自己点的交给系统浏览器
  void downloadRequested(String url, String name) {
    if (aiDriving) {
      _notes.add('页面触发了下载「$name」，已取消：模型不能下载文件，需要的话请用户自己下载');
      return;
    }
    if (url.startsWith('http://') || url.startsWith('https://')) {
      openExternal?.call(url);
    } else {
      app.showToast('这个文件不能在内置浏览器里下载');
    }
  }

  /// 文件选择：模型不能上传文件
  bool fileChooserAllowed() {
    if (aiDriving) {
      _notes.add('页面要选择文件上传：只能由用户自己在浏览器里操作，请让用户来选');
      return false;
    }
    return true;
  }

  /// JS 弹窗：挂起在面板顶部，模型用 dialog 处理或用户直接点；60 秒没人管自动取消
  Future<(bool, String?)> showDialog(String kind, String message, String defaultValue) {
    if (dialog != null) return Future.value((false, null));
    final d = PendingDialog(kind, message, defaultValue);
    dialog = d;
    d.timeout = Timer(BrowserLogic.dialogWait, () {
      if (identical(dialog, d)) _resolveDialog(false, null);
    });
    notifyListeners();
    return d.result.future;
  }

  void _resolveDialog(bool accept, String? text) {
    final d = dialog;
    if (d == null) return;
    d.timeout?.cancel();
    dialog = null;
    if (!d.result.isCompleted) d.result.complete((accept, accept ? (text ?? d.defaultValue) : null));
    notifyListeners();
  }

  // ---------------- 显示位置（BrowserSlot 报告，BrowserHost 读） ----------------

  Object? _slotOwner;
  Rect? slotRect;
  Rect? _pendingRect;
  Object? _pendingOwner;
  bool _slotScheduled = false;

  /// 最近一次显示时的大小：停放时 WebView 保持这个尺寸
  Size parkedSize = const Size(1024, 768);

  void reportSlot(Object owner, Rect? rect) {
    if (_disposed) return;
    if (rect == null && !identical(owner, _pendingOwner ?? _slotOwner)) return;
    final cur = _slotScheduled ? _pendingRect : slotRect;
    final curOwner = _slotScheduled ? _pendingOwner : _slotOwner;
    if (rect == cur && (rect == null || identical(owner, curOwner))) return;
    _pendingOwner = rect == null ? null : owner;
    _pendingRect = rect;
    if (_slotScheduled) return;
    _slotScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _slotScheduled = false;
      if (_disposed) return;
      final r = _pendingRect;
      _slotOwner = _pendingOwner;
      if (r == slotRect) return;
      slotRect = r;
      if (r != null && r.width > 50 && r.height > 50) parkedSize = r.size;
      notifyListeners();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  bool _disposed = false;

  /// 释放后还在跑的异步收尾（一步的 finally、弹窗计时）不再通知
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _call?.cancel('已停止');
    for (final t in tabs) {
      t.dispose();
    }
    tabs.clear();
    dialog?.timeout?.cancel();
    if (identical(instance, this)) instance = null;
    super.dispose();
  }
}
