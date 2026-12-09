import 'json.dart';

/// 模型引用
class ModelRef {
  final String providerId;
  final String modelId;

  const ModelRef(this.providerId, this.modelId);

  factory ModelRef.fromJson(Json j) => ModelRef(jStr(j['provider_id']), jStr(j['model_id']));

  static ModelRef? tryParse(Object? v) {
    final m = jMapOrNull(v);
    if (m == null) return null;
    final r = ModelRef.fromJson(m);
    return r.modelId.isEmpty ? null : r;
  }

  Json toJson() => {'provider_id': providerId, 'model_id': modelId};

  String get key => '$providerId/$modelId';

  @override
  bool operator ==(Object other) => other is ModelRef && other.providerId == providerId && other.modelId == modelId;

  @override
  int get hashCode => Object.hash(providerId, modelId);
}

/// 权限档位
enum Permission {
  full('完全信任', '完全信任'),
  confirm('危险操作需确认', '需确认'),
  readonly('只读', '只读');

  final String label;
  final String short;
  const Permission(this.label, this.short);

  static Permission parse(Object? v) => switch (v) {
        'confirm' => Permission.confirm,
        'readonly' => Permission.readonly,
        _ => Permission.full,
      };

  int get rank => switch (this) { Permission.readonly => 0, Permission.confirm => 1, Permission.full => 2 };
}

/// 会话状态
enum SessionStatus {
  idle,
  running,
  waitingConfirm,
  error;

  static SessionStatus parse(Object? v) => switch (v) {
        'running' => SessionStatus.running,
        'waiting_confirm' => SessionStatus.waitingConfirm,
        'error' => SessionStatus.error,
        _ => SessionStatus.idle,
      };

  bool get busy => this == SessionStatus.running || this == SessionStatus.waitingConfirm;
}

class ConfirmChoice {
  final String value;
  final String label;
  final bool primary;
  final bool danger;

  const ConfirmChoice({required this.value, required this.label, this.primary = false, this.danger = false});

  factory ConfirmChoice.fromJson(Json j) => ConfirmChoice(value: jStr(j['value']), label: jStr(j['label']), primary: jBool(j['primary']), danger: jBool(j['danger']));
}

/// 确认请求（docs/api.md 7 confirm）。`secret` 原样保留（填写登录信息卡片下阶段做）。
/// 确认卡片上的一项（改前 [old] 为空表示没改或新建）
class ConfirmDetail {
  final String label;
  final String value;
  final String? old;
  const ConfirmDetail({required this.label, required this.value, this.old});
  factory ConfirmDetail.fromJson(Json j) => ConfirmDetail(label: jStr(j['label']), value: jStr(j['value']), old: jStrOrNull(j['old']));
}

class ConfirmInfo {
  final String id;

  /// danger / use_worker / browser_site / browser_secret
  final String kind;
  final String tool;
  final String? workerId;
  final String summary;
  final String reason;
  final int expiresAt;
  final List<ConfirmChoice> choices;
  final Json? secret;

  /// kind = task：要写入的定时任务设置，逐项（docs/spec.md 8.1）
  final List<ConfirmDetail> details;

  const ConfirmInfo({
    required this.id,
    this.kind = 'danger',
    this.tool = '',
    this.workerId,
    this.summary = '',
    this.reason = '',
    this.expiresAt = 0,
    this.choices = const [],
    this.secret,
    this.details = const [],
  });

  factory ConfirmInfo.fromJson(Json j) => ConfirmInfo(
        id: jStr(j['id']),
        kind: jStr(j['kind'], 'danger'),
        tool: jStr(j['tool']),
        workerId: jStrOrNull(j['worker_id']),
        summary: jStr(j['summary']),
        reason: jStr(j['reason']),
        expiresAt: jInt(j['expires_at']),
        choices: jList(j['choices'], ConfirmChoice.fromJson),
        secret: jMapOrNull(j['secret']),
        details: jList(j['details'], ConfirmDetail.fromJson),
      );

  static ConfirmInfo? tryParse(Object? v) {
    final m = jMapOrNull(v);
    if (m == null) return null;
    final c = ConfirmInfo.fromJson(m);
    return c.id.isEmpty ? null : c;
  }
}

/// 会话（docs/api.md 4）
class Session {
  final String id;
  final String title;
  final ModelRef model;
  final Permission permission;
  final List<String> workers;
  final List<String> disabledMcp;
  final bool webSearch;
  final SessionStatus status;

  /// chat / task
  final String source;
  final String? taskId;
  final bool pinned;
  final int createdAt;
  final int updatedAt;
  final String lastMessagePreview;
  final ConfirmInfo? pendingConfirm;
  final String? agentId;
  final bool useMemory;
  final bool contributeMemory;
  final String reasoningEffort;

  const Session({
    required this.id,
    this.title = '',
    this.model = const ModelRef('', ''),
    this.permission = Permission.full,
    this.workers = const [],
    this.disabledMcp = const [],
    this.webSearch = true,
    this.status = SessionStatus.idle,
    this.source = 'chat',
    this.taskId,
    this.pinned = false,
    this.createdAt = 0,
    this.updatedAt = 0,
    this.lastMessagePreview = '',
    this.pendingConfirm,
    this.agentId,
    this.useMemory = true,
    this.contributeMemory = true,
    this.reasoningEffort = '',
  });

  factory Session.fromJson(Json j) => Session(
        id: jStr(j['id']),
        title: jStr(j['title']),
        model: ModelRef.fromJson(jMap(j['model'])),
        permission: Permission.parse(j['permission']),
        workers: jStrList(j['workers']),
        disabledMcp: jStrList(j['disabled_mcp']),
        webSearch: jBool(j['web_search'], true),
        status: SessionStatus.parse(j['status']),
        source: jStr(j['source'], 'chat'),
        taskId: jStrOrNull(j['task_id']),
        pinned: jBool(j['pinned']),
        createdAt: jInt(j['created_at']),
        updatedAt: jInt(j['updated_at']),
        lastMessagePreview: jStr(j['last_message_preview']),
        pendingConfirm: ConfirmInfo.tryParse(j['pending_confirm']),
        agentId: jStrOrNull(j['agent_id']),
        useMemory: jBool(j['use_memory'], true),
        contributeMemory: jBool(j['contribute_memory'], true),
        reasoningEffort: jStr(j['reasoning_effort']),
      );

  String get displayTitle => title.trim().isEmpty ? '新会话' : title;

  bool get fromTask => source == 'task';

  Session copyWith({String? title, bool? pinned}) => Session(
        id: id,
        title: title ?? this.title,
        model: model,
        permission: permission,
        workers: workers,
        disabledMcp: disabledMcp,
        webSearch: webSearch,
        status: status,
        source: source,
        taskId: taskId,
        pinned: pinned ?? this.pinned,
        createdAt: createdAt,
        updatedAt: updatedAt,
        lastMessagePreview: lastMessagePreview,
        pendingConfirm: pendingConfirm,
        agentId: agentId,
        useMemory: useMemory,
        contributeMemory: contributeMemory,
        reasoningEffort: reasoningEffort,
      );
}
