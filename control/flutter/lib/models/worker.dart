import 'json.dart';
import 'session.dart';

/// WorkerInfo（docs/api.md 3）
class WorkerInfo {
  final String id;
  final String name;
  final bool online;
  final String hostname;
  final String os;
  final String arch;
  final String version;
  final bool hasGui;
  final Permission maxPermission;
  final int lastSeen;
  final int mcpCount;
  final String? updateVersion;

  const WorkerInfo({
    required this.id,
    required this.name,
    this.online = false,
    this.hostname = '',
    this.os = '',
    this.arch = '',
    this.version = '',
    this.hasGui = false,
    this.maxPermission = Permission.full,
    this.lastSeen = 0,
    this.mcpCount = 0,
    this.updateVersion,
  });

  factory WorkerInfo.fromJson(Json j) => WorkerInfo(
        id: jStr(j['id']),
        name: jStr(j['name']),
        online: jBool(j['online']),
        hostname: jStr(j['hostname']),
        os: jStr(j['os']),
        arch: jStr(j['arch']),
        version: jStr(j['version']),
        hasGui: jBool(j['has_gui']),
        maxPermission: Permission.parse(j['max_permission']),
        lastSeen: jInt(j['last_seen']),
        mcpCount: jInt(j['mcp_count']),
        updateVersion: jStrOrNull(j['update_version']),
      );
}

class KeyValue {
  final String key;
  final String value;
  const KeyValue(this.key, this.value);
  factory KeyValue.fromJson(Json j) => KeyValue(jStr(j['key']), jStr(j['value']));
  Json toJson() => {'key': key, 'value': value};
}

class McpTool {
  final String name;
  final String description;
  const McpTool(this.name, this.description);
  factory McpTool.fromJson(Json j) => McpTool(jStr(j['name']), jStr(j['description']));
}

class McpStatus {
  /// connected / connecting / error / disabled / offline
  final String state;
  final String error;
  final List<McpTool> tools;
  const McpStatus({this.state = 'disabled', this.error = '', this.tools = const []});
  factory McpStatus.fromJson(Json j) => McpStatus(state: jStr(j['state'], 'disabled'), error: jStr(j['error']), tools: jList(j['tools'], McpTool.fromJson));
}

/// MCP 服务器（服务器的 / worker 的）；会话 MCP 列表另带 enabled_in_session。
class McpServer {
  final String id;

  /// global / user / worker
  final String scope;
  final String? workerId;
  final String name;
  final bool enabled;
  final bool trusted;

  /// stdio / http
  final String transport;
  final String command;
  final List<String> args;
  final List<KeyValue> env;
  final String cwd;
  final String url;
  final List<KeyValue> headers;
  final McpStatus status;
  final bool? enabledInSession;

  const McpServer({
    required this.id,
    this.scope = 'user',
    this.workerId,
    required this.name,
    this.enabled = true,
    this.trusted = false,
    this.transport = 'stdio',
    this.command = '',
    this.args = const [],
    this.env = const [],
    this.cwd = '',
    this.url = '',
    this.headers = const [],
    this.status = const McpStatus(),
    this.enabledInSession,
  });

  factory McpServer.fromJson(Json j) => McpServer(
        id: jStr(j['id']),
        scope: jStr(j['scope'], 'user'),
        workerId: jStrOrNull(j['worker_id']),
        name: jStr(j['name']),
        enabled: jBool(j['enabled'], true),
        trusted: jBool(j['trusted']),
        transport: jStr(j['transport'], 'stdio'),
        command: jStr(j['command']),
        args: jStrList(j['args']),
        env: jList(j['env'], KeyValue.fromJson),
        cwd: jStr(j['cwd']),
        url: jStr(j['url']),
        headers: jList(j['headers'], KeyValue.fromJson),
        status: McpStatus.fromJson(jMap(j['status'])),
        enabledInSession: j['enabled_in_session'] is bool ? j['enabled_in_session'] as bool : null,
      );
}

/// GET /api/models 的一项
class ModelInfo {
  final String providerId;
  final String providerName;
  final String modelId;
  final String name;
  final bool vision;
  final int context;
  final bool reasoning;
  final List<String> efforts;

  /// chat / image
  final String kind;

  const ModelInfo({
    required this.providerId,
    this.providerName = '',
    required this.modelId,
    this.name = '',
    this.vision = false,
    this.context = 0,
    this.reasoning = false,
    this.efforts = const [],
    this.kind = 'chat',
  });

  factory ModelInfo.fromJson(Json j) => ModelInfo(
        providerId: jStr(j['provider_id']),
        providerName: jStr(j['provider_name']),
        modelId: jStr(j['model_id']),
        name: jStr(j['name']),
        vision: jBool(j['vision']),
        context: jInt(j['context']),
        reasoning: jBool(j['reasoning']),
        efforts: jStrList(j['efforts']),
        kind: jStr(j['kind'], 'chat'),
      );

  ModelRef get ref => ModelRef(providerId, modelId);
  String get displayName => name.isEmpty ? modelId : name;
  bool get isImage => kind == 'image';
}
