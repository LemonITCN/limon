import 'json.dart';
import 'session.dart';

class Attachment {
  final String id;
  final String name;
  final String mime;
  final int size;

  const Attachment({required this.id, this.name = '', this.mime = '', this.size = 0});

  factory Attachment.fromJson(Json j) => Attachment(id: jStr(j['id']), name: jStr(j['name']), mime: jStr(j['mime']), size: jInt(j['size']));

  bool get isImage => mime.startsWith('image/');
  bool get isVideo => mime.startsWith('video/');
}

class ToolCall {
  final String id;
  final String name;

  /// JSON 字符串
  final String arguments;
  final String summary;
  final String? workerId;

  const ToolCall({required this.id, required this.name, this.arguments = '', this.summary = '', this.workerId});

  factory ToolCall.fromJson(Json j) => ToolCall(
        id: jStr(j['id']),
        name: jStr(j['name']),
        arguments: j['arguments'] is String ? j['arguments'] as String : (j['arguments'] == null ? '' : j['arguments'].toString()),
        summary: jStr(j['summary']),
        workerId: jStrOrNull(j['worker_id']),
      );
}

/// 引用 worker 上的文件 / 文件夹
class FileRef {
  final String workerId;
  final String path;
  final bool isDir;

  const FileRef({required this.workerId, required this.path, this.isDir = false});

  factory FileRef.fromJson(Json j) => FileRef(workerId: jStr(j['worker_id']), path: jStr(j['path']), isDir: jBool(j['is_dir']));

  Json toJson() => {'worker_id': workerId, 'path': path, 'is_dir': isDir};
}

class Delivered {
  final String attachmentId;
  final String workerId;
  final String path;
  final bool ok;
  final String error;

  const Delivered({required this.attachmentId, required this.workerId, this.path = '', this.ok = false, this.error = ''});

  factory Delivered.fromJson(Json j) =>
      Delivered(attachmentId: jStr(j['attachment_id']), workerId: jStr(j['worker_id']), path: jStr(j['path']), ok: jBool(j['ok']), error: jStr(j['error']));
}

enum MsgRole {
  user,
  assistant,
  tool,
  compaction,
  notice,
  unknown;

  static MsgRole parse(Object? v) => switch (v) {
        'user' => MsgRole.user,
        'assistant' => MsgRole.assistant,
        'tool' => MsgRole.tool,
        'compaction' => MsgRole.compaction,
        'notice' => MsgRole.notice,
        _ => MsgRole.unknown,
      };
}

/// 消息（docs/api.md 4）。`raw` 保留原始 JSON，交互组件等下阶段的字段从这里取。
class Message {
  final String id;
  final String sessionId;
  final int seq;
  final MsgRole role;
  final String text;
  final String reasoning;
  final List<ToolCall> toolCalls;
  final String toolCallId;
  final String toolName;
  final String? workerId;
  final bool ok;
  final List<Attachment> attachments;
  final ModelRef? model;
  final int createdAt;
  final bool queued;

  /// 插话（[queued] 时）：这一轮下一步就读到；否则是排队，这一轮结束后才发
  final bool steer;
  final List<FileRef> refs;
  final List<Delivered> delivered;
  final Json raw;

  const Message({
    required this.id,
    this.sessionId = '',
    this.seq = 0,
    required this.role,
    this.text = '',
    this.reasoning = '',
    this.toolCalls = const [],
    this.toolCallId = '',
    this.toolName = '',
    this.workerId,
    this.ok = false,
    this.attachments = const [],
    this.model,
    this.createdAt = 0,
    this.queued = false,
    this.steer = false,
    this.refs = const [],
    this.delivered = const [],
    this.raw = const {},
  });

  factory Message.fromJson(Json j) => Message(
        id: jStr(j['id']),
        sessionId: jStr(j['session_id']),
        seq: jInt(j['seq']),
        role: MsgRole.parse(j['role']),
        text: jStr(j['text']),
        reasoning: jStr(j['reasoning']),
        toolCalls: jList(j['tool_calls'], ToolCall.fromJson),
        toolCallId: jStr(j['tool_call_id']),
        toolName: jStr(j['tool_name']),
        workerId: jStrOrNull(j['worker_id']),
        ok: jBool(j['ok']),
        attachments: jList(j['attachments'], Attachment.fromJson),
        model: ModelRef.tryParse(j['model']),
        createdAt: jInt(j['created_at']),
        queued: jBool(j['queued']),
        steer: jBool(j['steer']),
        refs: jList(j['refs'], FileRef.fromJson),
        delivered: jList(j['delivered'], Delivered.fromJson),
        raw: j,
      );

  /// show_ui 交互组件（下阶段渲染）
  Json? get ui => jMapOrNull(raw['ui']);

  /// 定时任务执行结果（notice 消息上，docs/spec.md 8.3）
  TaskReport? get taskReport {
    final r = jMapOrNull(raw['task_report']);
    return r == null ? null : TaskReport.fromJson(r);
  }
}

class TaskReport {
  final String taskId;
  final String taskName;
  final String runId;

  /// success / failed / cancelled
  final String status;
  final String? sessionId;
  final String summary;
  final String error;
  final int startedAt;
  const TaskReport({required this.taskId, required this.taskName, required this.runId, required this.status, this.sessionId, this.summary = '', this.error = '', this.startedAt = 0});
  factory TaskReport.fromJson(Json j) => TaskReport(
        taskId: jStr(j['task_id']),
        taskName: jStr(j['task_name']),
        runId: jStr(j['run_id']),
        status: jStr(j['status']),
        sessionId: jStrOrNull(j['session_id']),
        summary: jStr(j['summary']),
        error: jStr(j['error']),
        startedAt: jInt(j['started_at']),
      );
}

/// 会话事件（docs/api.md 7 SessionEvent），按 kind 区分。
sealed class SessionEvent {
  const SessionEvent();

  static SessionEvent? parse(Json j) {
    final run = jStr(j['run_id']);
    switch (jStr(j['kind'])) {
      case 'run_started':
        return RunStarted(run);
      case 'text_delta':
        return TextDelta(run, jStr(j['text']));
      case 'reasoning_delta':
        return ReasoningDelta(run, jStr(j['text']));
      case 'tool_call':
        return ToolCallEvent(run, ToolCall.fromJson(jMap(j['call'])));
      case 'tool_result':
        return ToolResultEvent(run, jStr(j['call_id']), jBool(j['ok']), jStr(j['summary']));
      case 'message':
        return MessageEvent(Message.fromJson(jMap(j['message'])));
      case 'confirm':
        final c = ConfirmInfo.tryParse(j['confirm']);
        return c == null ? null : ConfirmEvent(run, c);
      case 'confirm_resolved':
        return ConfirmResolved(jStr(j['confirm_id']), jBool(j['approved']), jStr(j['by']));
      case 'run_finished':
        return RunFinished(run, jStr(j['status'], 'done'), jStr(j['error']));
    }
    return null;
  }
}

class RunStarted extends SessionEvent {
  final String runId;
  const RunStarted(this.runId);
}

class TextDelta extends SessionEvent {
  final String runId;
  final String text;
  const TextDelta(this.runId, this.text);
}

class ReasoningDelta extends SessionEvent {
  final String runId;
  final String text;
  const ReasoningDelta(this.runId, this.text);
}

class ToolCallEvent extends SessionEvent {
  final String runId;
  final ToolCall call;
  const ToolCallEvent(this.runId, this.call);
}

class ToolResultEvent extends SessionEvent {
  final String runId;
  final String callId;
  final bool ok;
  final String summary;
  const ToolResultEvent(this.runId, this.callId, this.ok, this.summary);
}

class MessageEvent extends SessionEvent {
  final Message message;
  const MessageEvent(this.message);
}

class ConfirmEvent extends SessionEvent {
  final String runId;
  final ConfirmInfo confirm;
  const ConfirmEvent(this.runId, this.confirm);
}

class ConfirmResolved extends SessionEvent {
  final String confirmId;
  final bool approved;
  final String by;
  const ConfirmResolved(this.confirmId, this.approved, this.by);
}

class RunFinished extends SessionEvent {
  final String runId;

  /// done / cancelled / error
  final String status;
  final String error;
  const RunFinished(this.runId, this.status, this.error);
}
