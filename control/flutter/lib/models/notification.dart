import 'json.dart';

/// 通知（docs/api.md 6）
class LimonNotification {
  final String id;

  /// task_done / task_failed / confirm / session_error
  final String kind;
  final String title;
  final String body;
  final String? sessionId;
  final String? taskId;
  final bool read;
  final int createdAt;

  const LimonNotification({
    required this.id,
    this.kind = '',
    this.title = '',
    this.body = '',
    this.sessionId,
    this.taskId,
    this.read = false,
    this.createdAt = 0,
  });

  factory LimonNotification.fromJson(Json j) => LimonNotification(
        id: jStr(j['id']),
        kind: jStr(j['kind']),
        title: jStr(j['title']),
        body: jStr(j['body']),
        sessionId: jStrOrNull(j['session_id']),
        taskId: jStrOrNull(j['task_id']),
        read: jBool(j['read']),
        createdAt: jInt(j['created_at']),
      );
}

class NotificationList {
  final List<LimonNotification> items;
  final int unread;
  const NotificationList(this.items, this.unread);
  factory NotificationList.fromJson(Json j) => NotificationList(jList(j['items'], LimonNotification.fromJson), jInt(j['unread']));
}

/// 定时任务（列表与详情在第 3 阶段做，这里先放数据结构）
class TaskRun {
  final String id;
  final String taskId;
  final String? sessionId;
  final int startedAt;
  final int? finishedAt;

  /// running / success / failed / skipped / cancelled
  final String status;
  final String summary;
  final String error;

  const TaskRun({required this.id, this.taskId = '', this.sessionId, this.startedAt = 0, this.finishedAt, this.status = '', this.summary = '', this.error = ''});

  factory TaskRun.fromJson(Json j) => TaskRun(
        id: jStr(j['id']),
        taskId: jStr(j['task_id']),
        sessionId: jStrOrNull(j['session_id']),
        startedAt: jInt(j['started_at']),
        finishedAt: j['finished_at'] == null ? null : jInt(j['finished_at']),
        status: jStr(j['status']),
        summary: jStr(j['summary']),
        error: jStr(j['error']),
      );
}

class LimonTask {
  final String id;
  final String name;
  final List<String> workers;
  final String prompt;
  final bool enabled;
  final Json schedule;
  final int? nextRunAt;
  final TaskRun? lastRun;
  final int createdAt;
  final Json raw;

  const LimonTask({required this.id, this.name = '', this.workers = const [], this.prompt = '', this.enabled = true, this.schedule = const {}, this.nextRunAt, this.lastRun, this.createdAt = 0, this.raw = const {}});

  factory LimonTask.fromJson(Json j) => LimonTask(
        id: jStr(j['id']),
        name: jStr(j['name']),
        workers: jStrList(j['workers']),
        prompt: jStr(j['prompt']),
        enabled: jBool(j['enabled'], true),
        schedule: jMap(j['schedule']),
        nextRunAt: j['next_run_at'] == null ? null : jInt(j['next_run_at']),
        lastRun: jMapOrNull(j['last_run']) == null ? null : TaskRun.fromJson(jMap(j['last_run'])),
        createdAt: jInt(j['created_at']),
        raw: j,
      );

  /// 任务笔记（docs/spec.md 8.2）
  String get notes => jStr(raw['notes']);

  /// 数据表概况：（表名, 行数）
  List<(String, int)> get tables => [
        for (final t in (raw['tables'] is List ? raw['tables'] as List : const []))
          if (t is Map) (jStr(t['name']), jInt(t['rows'])),
      ];
}
