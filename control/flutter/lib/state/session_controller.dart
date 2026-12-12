/// 一个会话页的状态：消息、流式增量、发送、停止、排队、确认、重试、加载更早消息、输入区的选择。
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../core/client.dart';
import '../models/models.dart';
import 'app_state.dart';

/// 输入区里待发送的附件
class PendingAttachment {
  static int _seq = 0;
  final int key = ++_seq;
  final String name;
  final String mime;
  final int size;

  /// 图片的原始字节（缩略图条预览用）
  final Uint8List? preview;
  double progress = 0;
  Attachment? done;
  String? error;

  PendingAttachment({required this.name, required this.mime, required this.size, this.preview});

  bool get uploading => done == null && error == null;
  bool get isImage => mime.startsWith('image/');
}

/// 流式中的这一轮（只有它在每个增量时变化，单独通知，免得整个消息流重建）
class LiveRun extends ChangeNotifier {
  String runId = '';
  String text = '';
  String reasoning = '';

  bool get isEmpty => text.isEmpty && reasoning.isEmpty;

  void reset([String id = '']) {
    runId = id;
    text = '';
    reasoning = '';
    notifyListeners();
  }

  void addText(String t) {
    text += t;
    notifyListeners();
  }

  void addReasoning(String t) {
    reasoning += t;
    notifyListeners();
  }
}

/// 确认卡片：请求 + 处理结果
class ConfirmEntry {
  final ConfirmInfo info;

  /// 卡片出现时最后一条消息的 ID：处理过的卡片画在这条消息之后，AI 接着输出的内容出现在卡片下面
  final String? anchor;
  bool? approved;
  String by = '';
  bool sending = false;
  ConfirmEntry(this.info, {this.anchor});
  bool get resolved => approved != null;
}

/// 工具调用的实时状态
enum StepStatus { running, ok, fail }

class SessionController extends ChangeNotifier {
  final AppState app;
  Session? session;
  String? _sessionId;

  SessionController(this.app, {this.session, String? sessionId}) : _sessionId = sessionId ?? session?.id {
    final s = session;
    if (s != null) {
      _apply(s);
    } else if (_sessionId == null) {
      // 新会话：模型、worker、档位沿用上次
      model = app.prefs.lastModel;
      final known = app.workers.map((w) => w.id).toSet();
      workers = app.prefs.lastWorkers.where((id) => known.isEmpty || known.contains(id)).toList();
      permission = app.prefs.lastPermission;
      loaded = true;
    }
  }

  String? get sessionId => _sessionId;
  bool get isNew => _sessionId == null;
  bool deleted = false;

  String get title => session?.displayTitle ?? '新会话';

  // ---------------- 消息 ----------------

  List<Message> messages = [];
  bool hasMore = false;
  bool loaded = false;
  bool loading = false;
  bool loadingMore = false;

  /// 正在跑（含等确认）
  bool busy = false;

  /// 排队中的消息数
  int queued = 0;
  final LiveRun live = LiveRun();
  final Map<String, StepStatus> running = {};
  final List<ConfirmEntry> confirms = [];

  /// 界面上展开了的步骤组（`g:<块 id>`）与步骤（调用 ID）
  final Set<String> expanded = {};

  void toggleExpanded(String k) {
    if (!expanded.remove(k)) expanded.add(k);
    notifyListeners();
  }

  /// 这一轮出错（红条 + 重试）
  String error = '';
  (String, List<String>)? _lastUser;

  // ---------------- 输入区 ----------------

  final TextEditingController input = TextEditingController();
  final List<PendingAttachment> attachments = [];

  /// 引用的 worker 文件 / 文件夹（随下一条消息发出）
  final List<FileRef> refs = [];

  void addRefs(List<FileRef> list) {
    for (final r in list) {
      if (!refs.any((x) => x.workerId == r.workerId && x.path == r.path)) refs.add(r);
      if (!workers.contains(r.workerId)) workers = [...workers, r.workerId];
    }
    notifyListeners();
  }

  void removeRef(FileRef r) {
    refs.remove(r);
    notifyListeners();
  }
  List<String> workers = [];
  ModelRef? model;
  Permission permission = Permission.full;
  List<String> disabledMcp = [];
  bool sending = false;

  /// 挂在屏幕上的视图数（同一个控制器可能被两个视图同时持有：切换时新视图先出现、旧视图后消失）
  int views = 0;

  void notifyAll() => notifyListeners();

  void _apply(Session s) {
    workers = List.of(s.workers);
    model = s.model;
    permission = s.permission;
    disabledMcp = List.of(s.disabledMcp);
    busy = s.status.busy;
    agentId = s.agentId;
    useMemory = s.useMemory;
    contributeMemory = s.contributeMemory;
    reasoningEffort = s.reasoningEffort;
    webSearch = s.webSearch;
  }

  void sessionUpdated(Session s) {
    session = s;
    _apply(s);
    notifyListeners();
  }

  // ---------------- 生命周期 ----------------

  void activate() {
    views++;
    app.active = this;
    final sid = _sessionId;
    // 已经在屏幕上（换了外层视图，如新会话建好后主区换 key）：不用重取
    if (views > 1) return;
    if (sid != null) {
      app.client?.subscribe(sid);
      reload();
    }
  }

  void deactivate() {
    views = views > 0 ? views - 1 : 0;
    if (views > 0) return;
    if (app.active == this) app.active = null;
    final sid = _sessionId;
    if (sid != null) app.client?.unsubscribe(sid);
  }

  static const page = 200;

  /// 重新取最近的消息（打开会话、重连后），更早的用 before_seq 往前翻。
  Future<void> reload() async {
    final c = app.client, sid = _sessionId;
    if (c == null || sid == null || loading) return;
    loading = true;
    notifyListeners();
    try {
      final raw = await c.get('/api/sessions/$sid/messages?before_seq=9007199254740991&limit=$page');
      final list = _parseList(raw);
      messages = list;
      _sort();
      hasMore = list.length >= page;
      loaded = true;
      live.reset();
      error = '';
      // 处理过的卡片留在原位（锚点消息还在时），没处理的以服务器的 pending_confirm 为准
      final ids = {for (final m in list) m.id};
      confirms.removeWhere((e) => !e.resolved || e.anchor == null || !ids.contains(e.anchor));
      _scanLastUser();
      try {
        final s = Session.fromJson(jMap(await c.get('/api/sessions/$sid')));
        session = s;
        _apply(s);
        final p = s.pendingConfirm;
        if (p != null && !confirms.any((e) => e.info.id == p.id)) confirms.add(ConfirmEntry(p, anchor: messages.lastOrNull?.id));
        app.upsertSession(s);
      } on LimonError catch (_) {}
    } on LimonError catch (e) {
      app.showToast(e.message);
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  Future<void> loadMore() async {
    final c = app.client, sid = _sessionId;
    if (c == null || sid == null || !hasMore || loadingMore) return;
    loadingMore = true;
    notifyListeners();
    try {
      final first = messages.isEmpty ? 9007199254740991 : messages.first.seq;
      final chunk = _parseList(await c.get('/api/sessions/$sid/messages?before_seq=$first&limit=$page'));
      hasMore = chunk.length >= page;
      final ids = messages.map((m) => m.id).toSet();
      messages = [...chunk.where((m) => !ids.contains(m.id)), ...messages];
      _sort();
    } on LimonError catch (e) {
      app.showToast(e.message);
    } finally {
      loadingMore = false;
      notifyListeners();
    }
  }

  static List<Message> _parseList(Object? raw) => raw is List ? [for (final e in raw) if (e is Map) Message.fromJson(e.cast<String, dynamic>())] : [];

  void _sort() {
    messages.sort((a, b) {
      final sa = a.seq == 0 ? 1 << 53 : a.seq, sb = b.seq == 0 ? 1 << 53 : b.seq;
      final r = sa.compareTo(sb);
      return r != 0 ? r : a.createdAt.compareTo(b.createdAt);
    });
  }

  void _scanLastUser() {
    for (var i = messages.length - 1; i >= 0; i--) {
      final m = messages[i];
      if (m.role == MsgRole.user) {
        _lastUser = (m.text, m.attachments.map((a) => a.id).toList());
        return;
      }
    }
  }

  void upsertMessage(Message m) {
    final i = messages.lastIndexWhere((x) => x.id == m.id);
    if (i >= 0) {
      messages[i] = m;
    } else {
      messages.add(m);
    }
    _sort();
    if (m.role == MsgRole.assistant) live.reset(live.runId);
    if (m.role == MsgRole.tool) running.remove(m.toolCallId);
    if (m.role == MsgRole.user) {
      error = '';
      _lastUser = (m.text, m.attachments.map((a) => a.id).toList());
    }
    notifyListeners();
  }

  // ---------------- 事件 ----------------

  void handle(SessionEvent e) {
    switch (e) {
      case RunStarted(:final runId):
        busy = true;
        error = '';
        if (queued > 0) queued--;
        live.reset(runId);
      case TextDelta(:final text):
        if (!busy) {
          busy = true;
          notifyListeners();
        }
        live.addText(text);
        return;
      case ReasoningDelta(:final text):
        if (!busy) {
          busy = true;
          notifyListeners();
        }
        live.addReasoning(text);
        return;
      case ToolCallEvent(:final call):
        running[call.id] = StepStatus.running;
      case ToolResultEvent(:final callId, :final ok):
        running[callId] = ok ? StepStatus.ok : StepStatus.fail;
      case MessageEvent(:final message):
        upsertMessage(message);
        return;
      case ConfirmEvent(:final confirm):
        if (!confirms.any((c) => c.info.id == confirm.id)) confirms.add(ConfirmEntry(confirm, anchor: messages.lastOrNull?.id));
      case ConfirmResolved(:final confirmId, :final approved, :final by):
        for (final c in confirms) {
          if (c.info.id == confirmId) {
            c.approved = approved;
            c.by = by;
            c.sending = false;
          }
        }
      case RunFinished(:final status, error: final err):
        busy = false;
        live.reset();
        running.clear();
        confirms.removeWhere((e) => !e.resolved);
        if (status == 'error' && err.isNotEmpty) error = err;
        if (status == 'cancelled') {
          // 停止时服务器清掉了插话与排队：本地的也去掉
          queued = 0;
          messages.removeWhere((m) => m.queued);
        }
    }
    notifyListeners();
  }

  // ---------------- 发送 ----------------

  bool get uploading => attachments.any((a) => a.uploading);

  bool get canSend {
    final hasText = input.text.trim().isNotEmpty;
    final hasAtt = attachments.any((a) => a.done != null) || refs.isNotEmpty;
    return (hasText || hasAtt) && !uploading && !sending;
  }

  /// 发送。AI 正在工作时默认插话（这一轮下一步就读到），[queue] 为 true 时排队到这一轮结束后再发。
  Future<void> send({bool queue = false}) async {
    if (!canSend) return;
    final t = input.text;
    final ids = [for (final a in attachments) if (a.done != null) a.done!.id];
    final ok = await _send(t, ids, clear: true, mode: busy ? (queue ? 'queue' : 'steer') : null);
    if (!ok && input.text.isEmpty) input.text = t;
  }

  /// 重发上一条用户消息
  Future<void> retry() async {
    final l = _lastUser;
    if (l == null) return;
    error = '';
    notifyListeners();
    await _send(l.$1, l.$2, clear: false);
  }

  Future<bool> _send(String text, List<String> attachmentIds, {required bool clear, String? mode}) async {
    final c = app.client;
    if (c == null) return false;
    sending = true;
    notifyListeners();
    try {
      if (_sessionId == null) {
        // 上次用的模型可能不在这台服务器 / 已被停用：换成第一个可用的
        var m = model;
        if (m != null && app.models.isNotEmpty && app.model(m) == null) m = null;
        m ??= app.chatModels.firstOrNull?.ref ?? app.models.firstOrNull?.ref;
        if (m == null) {
          app.showToast('没有可用的模型，请联系管理员');
          return false;
        }
        model = m;
        final body = <String, dynamic>{'model': m.toJson(), 'permission': permission.name, 'workers': workers};
        if (disabledMcp.isNotEmpty) body['disabled_mcp'] = disabledMcp;
        body.addAll(newSessionExtras());
        final s = Session.fromJson(jMap(await c.post('/api/sessions', body)));
        session = s;
        _sessionId = s.id;
        loaded = true;
        messages = [];
        hasMore = false;
        app.upsertSession(s);
        app.sessionCreated(this, s.id);
        c.subscribe(s.id);
      }
      final sid = _sessionId!;
      final sendRefs = clear ? [for (final r in refs) r.toJson()] : const <Json>[];
      if (clear) {
        input.clear();
        attachments.clear();
        refs.clear();
      }
      final m = Message.fromJson(jMap(await c.post('/api/sessions/$sid/messages', {'text': text, 'attachments': attachmentIds, if (sendRefs.isNotEmpty) 'refs': sendRefs, 'mode': ?mode})));
      upsertMessage(m);
      if (m.queued) {
        if (!m.steer) queued++;
      } else if (!busy) {
        busy = true;
      }
      app.prefs.lastModel = model;
      app.prefs.lastWorkers = workers;
      app.prefs.lastPermission = permission;
      return true;
    } on LimonError catch (e) {
      app.showToast(e.message);
      return false;
    } finally {
      sending = false;
      notifyListeners();
    }
  }

  Future<void> stop() async {
    final c = app.client, sid = _sessionId;
    if (c == null || sid == null) return;
    try {
      await c.post('/api/sessions/$sid/cancel');
      queued = 0;
      messages.removeWhere((m) => m.queued);
      notifyListeners();
    } on LimonError catch (e) {
      app.showToast(e.message);
    }
  }

  /// 处理确认卡片：允许 / 拒绝；有选项时带 choice
  Future<void> confirm(ConfirmEntry e, {required bool approve, String? choice}) async {
    final c = app.client, sid = _sessionId;
    if (c == null || sid == null || e.sending) return;
    e.sending = true;
    notifyListeners();
    try {
      await c.post('/api/sessions/$sid/confirm', {'confirm_id': e.info.id, 'approve': approve, 'choice': ?choice});
    } on LimonError catch (err) {
      e.sending = false;
      app.showToast(err.message);
      notifyListeners();
    }
  }

  // ---------------- 附件 ----------------

  /// 加一个文件并开始上传（显示进度）
  void addFile(String name, String mime, Uint8List data) {
    final limitMb = app.me?.maxUploadMb ?? 100;
    if (data.length > limitMb * 1024 * 1024) {
      app.showToast('单个文件最大 $limitMb MB');
      return;
    }
    final a = PendingAttachment(name: name, mime: mime, size: data.length, preview: mime.startsWith('image/') && data.length < 20 << 20 ? data : null);
    attachments.add(a);
    notifyListeners();
    final c = app.client;
    if (c == null) {
      a.error = '未连接服务器';
      return;
    }
    unawaited(() async {
      try {
        final r = await c.upload(name, mime, data, progress: (sent, total) {
          a.progress = total == 0 ? 1 : sent / total;
          notifyListeners();
        });
        a.done = Attachment.fromJson(r);
      } on LimonError catch (e) {
        a.error = e.message;
        app.showToast(e.message);
      }
      notifyListeners();
    }());
  }

  void removeAttachment(PendingAttachment a) {
    attachments.remove(a);
    notifyListeners();
  }

  // ---------------- 会话设置（已有会话立即保存） ----------------

  Future<void> _patch(Json body) async {
    final sid = _sessionId;
    if (sid == null) return;
    await app.patchSession(sid, body);
  }

  void setWorkers(List<String> ids) {
    workers = ids;
    notifyListeners();
    if (isNew) {
      app.prefs.lastWorkers = ids;
    } else {
      _patch({'workers': ids});
    }
  }

  void toggleWorker(String id) => setWorkers(workers.contains(id) ? workers.where((w) => w != id).toList() : [...workers, id]);

  void setModel(ModelRef m) {
    model = m;
    // 新模型没有当前这一档思考等级就回到模型默认（已有会话由服务器清，推送回来再刷新）
    if (isNew && !(app.model(m)?.efforts.contains(reasoningEffort) ?? false)) reasoningEffort = '';
    notifyListeners();
    app.prefs.lastModel = m;
    _patch({'model': m.toJson()});
  }

  void setPermission(Permission p) {
    permission = p;
    notifyListeners();
    if (isNew) app.prefs.lastPermission = p;
    _patch({'permission': p.name});
  }

  // ---------------- 智能体、记忆、思考等级、联网、MCP 开关（第 3 阶段，docs/ui.md 6.1） ----------------

  /// 所属智能体（空 = 默认智能体 Limon）
  String? agentId;
  bool useMemory = true;
  bool contributeMemory = true;

  /// 思考等级（空 = 模型默认）
  String reasoningEffort = '';
  bool webSearch = true;

  AgentDef? get agent => app.agent(agentId);

  /// 关了「操作电脑」的智能体不引用 worker
  bool get computerAllowed => agent?.input.capabilities.computer ?? true;

  /// 当前模型可调的思考等级（空 = 不能调）
  List<String> get efforts => app.model(model)?.efforts ?? const [];

  /// 无痕：不用也不写记忆
  bool get incognito => !useMemory && !contributeMemory;

  /// 新会话选智能体：模型、引用的 worker、档位换成它的默认值（没设的沿用上次）
  void selectAgent(AgentDef? a) {
    if (!isNew) return;
    agentId = a?.id;
    final i = a?.input;
    final lastModel = app.prefs.lastModel;
    model = i?.model != null && app.model(i!.model) != null ? i.model : lastModel;
    permission = i?.permission ?? app.prefs.lastPermission;
    final known = app.workers.map((w) => w.id).toSet();
    if (i != null && !i.capabilities.computer) {
      workers = [];
    } else {
      final w = (i != null && i.workers.isNotEmpty) ? i.workers : app.prefs.lastWorkers;
      workers = w.where((id) => known.isEmpty || known.contains(id)).toList();
    }
    if (!(app.model(model)?.efforts.contains(reasoningEffort) ?? false)) reasoningEffort = '';
    notifyListeners();
  }

  void setIncognito(bool on) {
    useMemory = !on;
    contributeMemory = !on;
    notifyListeners();
    _patch({'use_memory': useMemory, 'contribute_memory': contributeMemory});
  }

  void setUseMemory(bool v) {
    useMemory = v;
    notifyListeners();
    _patch({'use_memory': v});
  }

  void setContributeMemory(bool v) {
    contributeMemory = v;
    notifyListeners();
    _patch({'contribute_memory': v});
  }

  void setReasoningEffort(String e) {
    reasoningEffort = e;
    notifyListeners();
    _patch({'reasoning_effort': e});
  }

  void setWebSearch(bool v) {
    webSearch = v;
    notifyListeners();
    _patch({'web_search': v});
  }

  /// 会话里打开 / 关闭一个 MCP
  void setMcpEnabled(String id, bool on) {
    final d = {...disabledMcp};
    on ? d.remove(id) : d.add(id);
    disabledMcp = d.toList();
    notifyListeners();
    _patch({'disabled_mcp': disabledMcp});
  }

  /// 新建会话时多带的字段（POST /api/sessions）
  Json newSessionExtras() => {
        'agent_id': ?agentId,
        'use_memory': useMemory,
        'contribute_memory': contributeMemory,
        if (!webSearch) 'web_search': false,
        if (reasoningEffort.isNotEmpty && efforts.contains(reasoningEffort)) 'reasoning_effort': reasoningEffort,
      };

  @override
  void dispose() {
    input.dispose();
    live.dispose();
    super.dispose();
  }
}
