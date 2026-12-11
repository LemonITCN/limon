/// 应用状态：登录、连接、会话列表、worker、模型、未读数、事件分发、导航（docs/api.md、docs/ui.md）。
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

import '../core/client.dart';
import '../core/server_addr.dart';
import '../models/models.dart';
import '../platform/ohos.dart';
import '../ui/widgets/feedback.dart' show ToastController;
import 'session_controller.dart';
import 'storage.dart';

/// 应用处在哪一步
enum AppPhase { launching, login, changePassword, locked, offline, main }

/// 主区显示的栏目（手机为底部标签）
enum Destination { chat, workers, tasks, notifications, settings }

/// 登录第一步的结果
sealed class LoginStep {
  const LoginStep();
}

class LoginDone extends LoginStep {
  const LoginDone();
}

class LoginNeedTotp extends LoginStep {
  final String ticket;
  const LoginNeedTotp(this.ticket);
}

class AppState extends ChangeNotifier {
  final Storage storage;
  final Prefs prefs;
  final String appVersion;
  final ToastController toast = ToastController();

  AppState({required this.storage, this.appVersion = '0.0.0'}) : prefs = Prefs(storage) {
    _theme = prefs.theme;
    _sendKey = prefs.sendKey;
  }

  // ---------------- 基本状态 ----------------

  AppPhase phase = AppPhase.launching;
  String offlineMessage = '';
  LimonClient? client;
  Credentials? creds;
  Me? me;
  ServerInfo? serverInfo;
  EventState eventState = EventState.disconnected;

  /// 登录时输入的密码（要求改密码时作为旧密码，免得再输一次）
  String? pendingPassword;

  List<Session> sessions = [];
  bool sessionsLoading = false;
  bool sessionsMore = false;
  bool sessionsLoaded = false;
  List<WorkerInfo> workers = [];
  List<ModelInfo> models = [];
  int unread = 0;

  ThemePref _theme = ThemePref.system;
  ThemePref get theme => _theme;
  set theme(ThemePref v) {
    _theme = v;
    prefs.theme = v;
    notifyListeners();
  }

  SendKey _sendKey = SendKey.enter;
  SendKey get sendKey => _sendKey;
  set sendKey(SendKey v) {
    _sendKey = v;
    prefs.sendKey = v;
    notifyListeners();
  }

  /// App 是否在前台
  bool foreground = true;
  bool _everConnected = false;

  /// 事件流的代数：登出 / 重连后旧连接的回调作废
  int _gen = 0;

  void showToast(String s) => toast.show(s);

  String get clientName {
    return '$platformOsName/$appVersion';
  }

  // ---------------- 导航 ----------------

  Destination destination = Destination.chat;

  /// 主区（宽屏）或当前打开（手机）的会话：会话 ID 或 `new:<n>`
  String? currentKey;
  int _newSeq = 0;
  final Map<String, SessionController> _cache = {};
  final List<String> _cacheOrder = [];

  /// 当前在屏幕上的会话页（收到通知时判断要不要弹系统通知）
  SessionController? active;

  void go(Destination d) {
    destination = d;
    notifyListeners();
  }

  String newKey() => 'new:${++_newSeq}';

  /// 开新会话：返回它的 key
  String newSession() {
    final k = newKey();
    destination = Destination.chat;
    currentKey = k;
    notifyListeners();
    return k;
  }

  void openSession(String id) {
    destination = Destination.chat;
    currentKey = id;
    notifyListeners();
  }

  /// 取（或建）会话控制器；最多缓存 8 个，旧的释放。
  SessionController controller(String key) {
    var c = _cache[key];
    if (c == null) {
      final s = key.startsWith('new:') ? null : sessions.where((e) => e.id == key).firstOrNull;
      c = SessionController(this, session: s, sessionId: key.startsWith('new:') ? null : key);
      _cache[key] = c;
    }
    _touch(key);
    return c;
  }

  void _touch(String key) {
    _cacheOrder.remove(key);
    _cacheOrder.add(key);
    while (_cacheOrder.length > 8) {
      final k = _cacheOrder.removeAt(0);
      final c = _cache.remove(k);
      if (c != null && !_cache.containsValue(c) && c != active && c.views == 0) {
        c.dispose();
      }
    }
  }

  /// 新会话建好了：控制器也能用会话 ID 找到
  void sessionCreated(SessionController c, String id) {
    final old = _cache.entries.where((e) => e.value == c).map((e) => e.key).toList();
    _cache[id] = c;
    _touch(id);
    if (old.contains(currentKey)) currentKey = id;
    notifyListeners();
  }

  // ---------------- 启动与登录 ----------------

  /// 冷启动：读凭证，有就恢复
  Future<void> start() async {
    final c = await storage.loadCredentials();
    if (c == null) {
      phase = AppPhase.login;
      notifyListeners();
      return;
    }
    try {
      client = _newClient(ServerAddr.parse(c.server))..token = c.token;
      creds = c;
    } catch (_) {
      phase = AppPhase.login;
      notifyListeners();
      return;
    }
    await resume(cold: true);
  }

  LimonClient _newClient(ServerAddr addr) => LimonClient(addr, clientName: clientName, version: appVersion);

  /// 冷启动或回到前台：查 /api/me，按 docs/security.md 2.3 决定解锁 / 改密码 / 进主界面。
  Future<void> resume({required bool cold}) async {
    final c = client;
    if (c == null) return;
    try {
      final m = Me.fromJson(jMap(await c.get('/api/me')));
      me = m;
      if (m.mustChangePassword) {
        _setPhase(AppPhase.changePassword);
        return;
      }
      if (cold && m.security.twofaMode == 'launch') {
        try {
          await c.post('/api/auth/lock');
        } catch (_) {}
        c.disconnectEvents();
        _setPhase(AppPhase.locked);
        return;
      }
      if (m.locked) {
        c.disconnectEvents();
        _setPhase(AppPhase.locked);
        return;
      }
      _enterMain();
    } on LimonError catch (e) {
      switch (e.code) {
        case 'unauthorized':
          signOutLocal(message: '登录已失效，请重新登录');
        case 'password_change_required':
          _setPhase(AppPhase.changePassword);
        case 'locked':
          _setPhase(AppPhase.locked);
        default:
          if (phase != AppPhase.main) {
            offlineMessage = e.message;
            _setPhase(AppPhase.offline);
          } else {
            showToast(e.message);
          }
      }
    }
  }

  void retryLaunch() {
    _setPhase(AppPhase.launching);
    resume(cold: true);
  }

  void _setPhase(AppPhase p) {
    phase = p;
    notifyListeners();
  }

  /// 登录第一步：地址、用户名、密码。出错抛 [LimonError] / [FormatException]（message 直接显示）。
  Future<LoginStep> login(String server, String username, String password) async {
    final addr = ServerAddr.parse(server);
    final c = _newClient(addr);
    final r = LoginResult.fromJson(jMap(await c.post('/api/auth/login', {
      'username': username,
      'password': password,
      'device_name': _deviceName(),
      'platform': platformOsName,
    })));
    _loginClient = c;
    prefs.rememberServer(addr.full);
    prefs.lastUsername = username;
    if (r.needTotp && r.ticket != null) return LoginNeedTotp(r.ticket!);
    await _complete(c, r, username, password);
    return const LoginDone();
  }

  LimonClient? _loginClient;

  /// 扫码登录第一步（电脑端）：向服务器要一张二维码。返回 {id, code, poll_key, expires_at}。
  Future<Map<String, dynamic>> qrLoginCreate(String server) async {
    final addr = ServerAddr.parse(server);
    final c = _newClient(addr);
    final r = jMap(await c.post('/api/auth/qr', {'device_name': _deviceName(), 'platform': platformOsName}));
    _loginClient?.close();
    _loginClient = c;
    prefs.rememberServer(addr.full);
    return r;
  }

  /// 扫码登录轮询：返回状态（pending / scanned / denied / expired / approved）。
  /// approved 时已登录完成返回 [LoginDone]；要两步验证返回 [LoginNeedTotp]（接着走 [loginTotp]）。
  Future<(String, LoginStep?, Map<String, dynamic>)> qrLoginPoll(String id, String key) async {
    final c = _loginClient;
    if (c == null) throw const LimonError(0, 'invalid', '请重新获取二维码');
    final j = jMap(await c.get('/api/auth/qr/${Uri.encodeComponent(id)}?key=${Uri.encodeQueryComponent(key)}'));
    final status = jStr(j['status']);
    if (status != 'approved') return (status, null, j);
    final r = LoginResult.fromJson(j);
    final username = r.user?.username ?? '';
    if (username.isNotEmpty) prefs.lastUsername = username;
    if (r.needTotp && r.ticket != null) return (status, LoginNeedTotp(r.ticket!), j);
    await _complete(c, r, username, '');
    return (status, const LoginDone(), j);
  }

  /// 登录第二步：验证码或恢复码
  Future<void> loginTotp(String ticket, String code, String username, String password) async {
    final c = _loginClient;
    if (c == null) throw const LimonError(0, 'invalid', '请重新登录');
    final r = LoginResult.fromJson(jMap(await c.post('/api/auth/login/totp', {'ticket': ticket, 'code': code})));
    await _complete(c, r, username, password);
  }

  Future<void> _complete(LimonClient c, LoginResult r, String username, String password) async {
    final token = r.token;
    if (token == null) throw const LimonError(0, 'invalid', '服务器没有返回令牌');
    c.token = token;
    client?.close();
    client = c;
    _loginClient = null;
    creds = Credentials(server: c.addr.full, token: token, username: username);
    await storage.saveCredentials(creds);
    if (r.mustChangePassword) {
      pendingPassword = password;
      _setPhase(AppPhase.changePassword);
      return;
    }
    await resume(cold: false);
  }

  String _deviceName() {
    if (kIsWeb) return 'Web';
    try {
      final h = Platform.localHostname;
      if (h.isNotEmpty) return h;
    } catch (_) {}
    return platformOsName;
  }

  /// 改密码（登录后被要求改，或设置里改）
  Future<void> changePassword(String oldPassword, String newPassword) async {
    final c = client;
    if (c == null) return;
    await c.post('/api/me/password', {'old_password': oldPassword, 'new_password': newPassword});
    pendingPassword = null;
    // 改密码会注销全部令牌（docs/security.md 2.3）：要重新登录的服务器会回 401，交给 resume 处理
    await resume(cold: false);
  }

  /// 验证码解锁
  Future<void> unlock(String code) async {
    final c = client;
    if (c == null) return;
    await c.post('/api/auth/unlock', {'code': code});
    await resume(cold: false);
  }

  void logout() {
    final c = client;
    if (c != null) {
      unawaited(c.post('/api/auth/logout').then((_) {}, onError: (_) {}).whenComplete(c.close));
    }
    client = null;
    signOutLocal(message: null, closeClient: false);
  }

  void signOutLocal({String? message, bool closeClient = true}) {
    _gen++;
    if (closeClient) client?.close();
    client = null;
    storage.saveCredentials(null);
    creds = null;
    me = null;
    sessions = [];
    sessionsLoaded = false;
    workers = [];
    models = [];
    agents = [];
    agentsLoaded = false;
    unread = 0;
    currentKey = null;
    destination = Destination.chat;
    for (final c in _cache.values.toSet()) {
      c.dispose();
    }
    _cache.clear();
    _cacheOrder.clear();
    active = null;
    _everConnected = false;
    eventState = EventState.disconnected;
    phase = AppPhase.login;
    notifyListeners();
    if (message != null) showToast(message);
  }

  void _enterMain() {
    final wasMain = phase == AppPhase.main;
    phase = AppPhase.main;
    notifyListeners();
    connect();
    if (!wasMain) {
      unawaited(refreshAll());
      unawaited(_ensureTokenId());
    }
  }

  Future<void> refreshAll() async {
    await Future.wait([loadSessions(reset: true), loadWorkers(), loadModels(), loadUnread(), loadServerInfo(), loadAgents()]);
  }

  Future<void> _ensureTokenId() async {
    final m = me, c = creds;
    if (m == null || c == null || m.tokenId.isEmpty || m.tokenId == c.tokenId) return;
    creds = c.withTokenId(m.tokenId);
    await storage.saveCredentials(creds);
  }

  // ---------------- 前后台 ----------------

  void enteredBackground() {
    foreground = false;
    // 手机进后台系统不让常驻连接：主动断开，回前台再连
    if (isMobileOs && phase == AppPhase.main) {
      _gen++;
      client?.disconnectEvents();
      eventState = EventState.disconnected;
    }
  }

  void enteredForeground() {
    final was = foreground;
    foreground = true;
    if (!was && isMobileOs && (phase == AppPhase.main || phase == AppPhase.locked)) {
      resume(cold: false);
    }
  }

  // ---------------- 事件流 ----------------

  void connect() {
    final c = client;
    if (c == null) return;
    final g = ++_gen;
    c.connectEvents(
      onEvent: (e) {
        if (g == _gen) handleEvent(e);
      },
      onState: (s) {
        if (g == _gen) _onState(s);
      },
    );
    final a = active;
    if (a?.sessionId != null) c.subscribe(a!.sessionId!);
  }

  void _onState(EventState s) {
    eventState = s;
    switch (s) {
      case EventState.connected:
        if (_everConnected) {
          // 断线重连：列表与打开的会话可能漏了事件
          loadSessions(reset: true);
          loadWorkers();
          active?.reload();
        }
        _everConnected = true;
        unawaited(reportLocation());
        for (final f in List.of(connectedTaps)) {
          f();
        }
      case EventState.locked:
        if (phase == AppPhase.main) phase = AppPhase.locked;
      case EventState.unauthorized:
        signOutLocal(message: '登录已失效，请重新登录');
        return;
      default:
        break;
    }
    notifyListeners();
  }

  /// 每次事件流连上时调（内置浏览器在这里上报开关 PUT /api/me/browser）
  final List<VoidCallback> connectedTaps = [];

  /// 平台能力（lib/platform）要看的事件流消息：系统通知、定位请求等，在下面的分发之前调用
  final List<void Function(Json event)> eventTaps = [];

  /// 处理一条事件流消息（docs/api.md 7）
  void handleEvent(Json o) {
    for (final f in List.of(eventTaps)) {
      f(o);
    }
    switch (jStr(o['type'])) {
      case 'hello':
        unread = jInt(o['unread'], unread);
        notifyListeners();
      case 'event':
        final sid = jStr(o['session_id']);
        final ev = SessionEvent.parse(jMap(o['event']));
        if (ev == null) return;
        final c = _cache[sid];
        c?.handle(ev);
      case 'session':
        final m = jMapOrNull(o['session']);
        if (m != null) upsertSession(Session.fromJson(m));
      case 'session_deleted':
        removeSession(jStr(o['session_id']));
      case 'worker':
        final m = jMapOrNull(o['worker']);
        if (m == null) return;
        final w = WorkerInfo.fromJson(m);
        final i = workers.indexWhere((e) => e.id == w.id);
        if (i >= 0) {
          workers[i] = w;
        } else {
          workers.add(w);
        }
        _sortWorkers();
        notifyListeners();
      case 'notification':
        unread++;
        notifyListeners();
      case 'locked':
        if (phase == AppPhase.main) _setPhase(AppPhase.locked);
    }
  }

  // ---------------- 数据 ----------------

  static const pageSize = 50;

  Future<void> loadSessions({required bool reset}) async {
    final c = client;
    if (c == null || (sessionsLoading && !reset)) return;
    sessionsLoading = true;
    notifyListeners();
    try {
      var path = '/api/sessions?limit=$pageSize';
      if (!reset) {
        final unpinned = sessions.where((s) => !s.pinned).map((s) => s.updatedAt);
        if (unpinned.isNotEmpty) path += '&before=${unpinned.reduce((a, b) => a < b ? a : b)}';
      }
      final raw = await c.get(path);
      final list = raw is List ? [for (final e in raw) if (e is Map) Session.fromJson(e.cast<String, dynamic>())] : <Session>[];
      if (reset) {
        sessions = list;
      } else {
        final ids = sessions.map((s) => s.id).toSet();
        sessions = [...sessions, ...list.where((s) => !ids.contains(s.id))];
      }
      sessionsMore = list.where((s) => !s.pinned).length >= pageSize;
      sessionsLoaded = true;
      _sortSessions();
    } on LimonError catch (e) {
      if (reset) showToast(e.message);
    } finally {
      sessionsLoading = false;
      notifyListeners();
    }
  }

  void _sortSessions() {
    sessions.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });
  }

  void upsertSession(Session s) {
    final i = sessions.indexWhere((e) => e.id == s.id);
    if (i >= 0) {
      sessions[i] = s;
    } else {
      sessions.insert(0, s);
    }
    _sortSessions();
    _cache[s.id]?.sessionUpdated(s);
    notifyListeners();
  }

  void removeSession(String id) {
    sessions.removeWhere((s) => s.id == id);
    final c = _cache[id];
    if (c != null) {
      final keys = _cache.entries.where((e) => e.value == c).map((e) => e.key).toList();
      for (final k in keys) {
        _cache.remove(k);
        _cacheOrder.remove(k);
        if (currentKey == k) currentKey = null;
      }
      if (active == c) active = null;
      c.deleted = true;
      c.notifyAll();
    }
    if (currentKey == id) currentKey = null;
    notifyListeners();
  }

  Session? session(String id) => sessions.where((s) => s.id == id).firstOrNull;

  Future<void> loadWorkers() async {
    final c = client;
    if (c == null) return;
    try {
      final raw = await c.get('/api/workers');
      workers = raw is List ? [for (final e in raw) if (e is Map) WorkerInfo.fromJson(e.cast<String, dynamic>())] : [];
      _sortWorkers();
      notifyListeners();
    } on LimonError catch (_) {}
  }

  void _sortWorkers() {
    workers.sort((a, b) {
      if (a.online != b.online) return a.online ? -1 : 1;
      return a.name.compareTo(b.name);
    });
  }

  WorkerInfo? worker(String id) => workers.where((w) => w.id == id).firstOrNull;

  Future<void> loadModels() async {
    final c = client;
    if (c == null) return;
    try {
      final raw = await c.get('/api/models');
      models = raw is List ? [for (final e in raw) if (e is Map) ModelInfo.fromJson(e.cast<String, dynamic>())] : [];
      notifyListeners();
    } on LimonError catch (_) {}
  }

  /// 能用来对话的模型（画图模型不列）
  List<ModelInfo> get chatModels => models.where((m) => !m.isImage).toList();

  ModelInfo? model(ModelRef? r) => r == null ? null : models.where((m) => m.ref == r).firstOrNull;

  Future<void> loadUnread() async {
    final c = client;
    if (c == null) return;
    try {
      final n = NotificationList.fromJson(jMap(await c.get('/api/notifications?limit=1')));
      unread = n.unread;
      notifyListeners();
    } on LimonError catch (_) {}
  }

  Future<void> loadServerInfo() async {
    final c = client;
    if (c == null) return;
    try {
      serverInfo = ServerInfo.fromJson(jMap(await c.get('/api/info')));
      notifyListeners();
    } on LimonError catch (_) {}
  }

  // ---------------- 会话操作 ----------------

  Future<void> patchSession(String id, Json body) async {
    final c = client;
    if (c == null) return;
    try {
      upsertSession(Session.fromJson(jMap(await c.patch('/api/sessions/$id', body))));
    } on LimonError catch (e) {
      showToast(e.message);
    }
  }

  Future<void> renameSession(Session s, String title) => patchSession(s.id, {'title': title});

  Future<void> togglePin(Session s) => patchSession(s.id, {'pinned': !s.pinned});

  Future<void> deleteSession(Session s) async {
    final c = client;
    if (c == null) return;
    try {
      await c.delete('/api/sessions/${s.id}');
      removeSession(s.id);
    } on LimonError catch (e) {
      showToast(e.message);
    }
  }

  // ---------------- 智能体、账号、设备开关（第 3 阶段） ----------------

  /// 我能用的智能体（系统的 + 我的）
  List<AgentDef> agents = [];
  bool agentsLoaded = false;

  Future<void> loadAgents() async {
    final c = client;
    if (c == null) return;
    try {
      final raw = await c.get('/api/agents');
      agents = raw is List ? [for (final e in raw) if (e is Map) AgentDef.fromJson(e.cast<String, dynamic>())] : [];
      agentsLoaded = true;
      notifyListeners();
    } on LimonError catch (_) {}
  }

  AgentDef? agent(String? id) => id == null || id.isEmpty ? null : agents.where((a) => a.id == id).firstOrNull;

  /// 通知页读到的未读数、标为已读之后
  void setUnread(int n) {
    unread = n < 0 ? 0 : n;
    notifyListeners();
  }

  /// 更新一台 worker（详情页取到最新信息时）
  void upsertWorker(WorkerInfo w) {
    final i = workers.indexWhere((e) => e.id == w.id);
    if (i >= 0) {
      workers[i] = w;
    } else {
      workers.add(w);
    }
    _sortWorkers();
    notifyListeners();
  }

  /// 重新取 /api/me（设置页改了账号、两步验证之后）
  Future<void> refreshMe() async {
    final c = client;
    if (c == null) return;
    try {
      me = Me.fromJson(jMap(await c.get('/api/me')));
      notifyListeners();
    } on LimonError catch (_) {}
  }

  /// 「允许 AI 获取位置」：每台设备一个开关，存本地并报给服务器（docs/location.md 2.1）
  bool get locationEnabled => prefs.locationEnabled;

  Future<void> setLocationEnabled(bool v) async {
    prefs.locationEnabled = v;
    notifyListeners();
    await reportLocation();
  }

  /// 登录后、每次事件流连上、改开关时上报
  Future<void> reportLocation() async {
    final c = client;
    if (c == null) return;
    try {
      await c.put('/api/me/location', {'enabled': prefs.locationEnabled});
    } on LimonError catch (_) {}
  }

  // ---------------- 附件图片缓存 ----------------

  final Map<String, Future<Uint8List>> _images = {};

  /// 附件图片（`thumb` 取长边 512 的缩略图），同一张只下一次
  Future<Uint8List> attachmentBytes(String id, {bool thumb = true}) {
    final k = thumb ? '$id#t' : id;
    final have = _images[k];
    if (have != null) return have;
    final c = client;
    if (c == null) return Future.error(const LimonError(0, 'network', '未连接服务器'));
    if (_images.length > 200) _images.clear();
    final f = c.download('/api/attachments/$id${thumb ? '?thumb=1' : ''}');
    _images[k] = f;
    f.catchError((_) {
      _images.remove(k);
      return Uint8List(0);
    });
    return f;
  }

  @override
  void dispose() {
    client?.close();
    toast.dispose();
    super.dispose();
  }
}
