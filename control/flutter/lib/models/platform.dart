/// 第 3 阶段用到的数据结构：智能体、Skills、记忆、定时任务输入、登录设备、文件浏览、网站账号、邮件通知
///（docs/api.md 2、5、11、12；权威定义 crates/limon-proto/src/api.rs）。
library;

import 'json.dart';
import 'notification.dart';
import 'session.dart';

// ---------------- 智能体 ----------------

class AgentCapabilities {
  final bool computer;
  final bool web;
  final bool draw;
  final bool memory;

  const AgentCapabilities({this.computer = true, this.web = true, this.draw = true, this.memory = true});

  factory AgentCapabilities.fromJson(Json j) =>
      AgentCapabilities(computer: jBool(j['computer'], true), web: jBool(j['web'], true), draw: jBool(j['draw'], true), memory: jBool(j['memory'], true));

  Json toJson() => {'computer': computer, 'web': web, 'draw': draw, 'memory': memory};

  AgentCapabilities copyWith({bool? computer, bool? web, bool? draw, bool? memory}) =>
      AgentCapabilities(computer: computer ?? this.computer, web: web ?? this.web, draw: draw ?? this.draw, memory: memory ?? this.memory);
}

/// AgentInput（可编辑字段；编辑页直接改它）
class AgentInput {
  String name;
  String icon;
  String color;
  String description;
  String prompt;
  ModelRef? model;
  Permission? permission;
  AgentCapabilities capabilities;

  /// null = 我能用的全部
  List<String>? mcp;

  /// null = 我启用的全部
  List<String>? skills;
  List<String> workers;
  String greeting;
  List<String> examples;
  bool allUsers;
  List<String> users;

  AgentInput({
    this.name = '',
    this.icon = 'bot',
    this.color = 'lemon',
    this.description = '',
    this.prompt = '',
    this.model,
    this.permission,
    this.capabilities = const AgentCapabilities(),
    this.mcp,
    this.skills,
    List<String>? workers,
    this.greeting = '',
    List<String>? examples,
    this.allUsers = true,
    List<String>? users,
  })  : workers = workers ?? [],
        examples = examples ?? [],
        users = users ?? [];

  factory AgentInput.fromJson(Json j) => AgentInput(
        name: jStr(j['name']),
        icon: jStr(j['icon'], 'bot'),
        color: jStr(j['color'], 'lemon'),
        description: jStr(j['description']),
        prompt: jStr(j['prompt']),
        model: ModelRef.tryParse(j['model']),
        permission: j['permission'] is String ? Permission.parse(j['permission']) : null,
        capabilities: AgentCapabilities.fromJson(jMap(j['capabilities'])),
        mcp: j['mcp'] is List ? jStrList(j['mcp']) : null,
        skills: j['skills'] is List ? jStrList(j['skills']) : null,
        workers: jStrList(j['workers']).toList(),
        greeting: jStr(j['greeting']),
        examples: jStrList(j['examples']).toList(),
        allUsers: jBool(j['all_users'], true),
        users: jStrList(j['users']).toList(),
      );

  Json toJson() => {
        'name': name,
        'icon': icon,
        'color': color,
        'description': description,
        'prompt': prompt,
        'model': model?.toJson(),
        'permission': permission?.name,
        'capabilities': capabilities.toJson(),
        'mcp': mcp,
        'skills': skills,
        'workers': workers,
        'greeting': greeting,
        'examples': examples,
        'all_users': allUsers,
        'users': users,
      };

  AgentInput copy() => AgentInput.fromJson(toJson());
}

/// AgentDef：id、scope（global / user）、可编辑、AgentInput 的字段
class AgentDef {
  final String id;
  final String scope;
  final AgentInput input;
  final bool editable;
  final int createdAt;
  final int updatedAt;

  const AgentDef({required this.id, this.scope = 'user', required this.input, this.editable = false, this.createdAt = 0, this.updatedAt = 0});

  factory AgentDef.fromJson(Json j) => AgentDef(
        id: jStr(j['id']),
        scope: jStr(j['scope'], 'user'),
        input: AgentInput.fromJson(j),
        editable: jBool(j['editable']),
        createdAt: jInt(j['created_at']),
        updatedAt: jInt(j['updated_at']),
      );

  bool get isSystem => scope == 'global';
  String get name => input.name;
}

// ---------------- Skills ----------------

class SkillFile {
  final String path;
  final int size;
  const SkillFile(this.path, this.size);
  factory SkillFile.fromJson(Json j) => SkillFile(jStr(j['path']), jInt(j['size']));
}

class Skill {
  final String id;
  final String scope;
  final String name;
  final String title;
  final String description;
  final String body;
  final List<SkillFile> files;
  final bool enabled;
  final bool editable;
  final int updatedAt;

  const Skill({
    required this.id,
    this.scope = 'user',
    required this.name,
    this.title = '',
    this.description = '',
    this.body = '',
    this.files = const [],
    this.enabled = true,
    this.editable = false,
    this.updatedAt = 0,
  });

  factory Skill.fromJson(Json j) => Skill(
        id: jStr(j['id']),
        scope: jStr(j['scope'], 'user'),
        name: jStr(j['name']),
        title: jStr(j['title']),
        description: jStr(j['description']),
        body: jStr(j['body']),
        files: jList(j['files'], SkillFile.fromJson),
        enabled: jBool(j['enabled'], true),
        editable: jBool(j['editable']),
        updatedAt: jInt(j['updated_at']),
      );

  bool get isSystem => scope == 'global';
  String get displayName => title.isEmpty ? name : title;

  /// 名字：小写字母、数字、-，最长 64
  static bool validName(String s) => s.isNotEmpty && s.length <= 64 && RegExp(r'^[a-z0-9-]+$').hasMatch(s);
}

// ---------------- 记忆 ----------------

/// 记忆类型（docs/ui.md 6.3）
const memoryKinds = [('user', '关于我'), ('feedback', '做法与纠正'), ('project', '进行中的事'), ('reference', '资料位置')];

String memoryKindLabel(String t) => memoryKinds.where((e) => e.$1 == t).firstOrNull?.$2 ?? t;

String memorySourceLabel(String s) => switch (s) {
      'user' => '你让它记的',
      'model' => '模型记的',
      'background' => '后台整理',
      _ => '手动添加',
    };

class MemoryItem {
  final String id;
  final String type;
  final String title;
  final String content;
  final String? agentId;
  final bool pinned;
  final String source;
  final String? sessionId;
  final int createdAt;
  final int updatedAt;
  final int lastUsedAt;

  const MemoryItem({
    required this.id,
    this.type = 'user',
    this.title = '',
    this.content = '',
    this.agentId,
    this.pinned = false,
    this.source = 'manual',
    this.sessionId,
    this.createdAt = 0,
    this.updatedAt = 0,
    this.lastUsedAt = 0,
  });

  factory MemoryItem.fromJson(Json j) => MemoryItem(
        id: jStr(j['id']),
        type: jStr(j['type'], 'user'),
        title: jStr(j['title']),
        content: jStr(j['content']),
        agentId: jStrOrNull(j['agent_id']),
        pinned: jBool(j['pinned']),
        source: jStr(j['source'], 'manual'),
        sessionId: jStrOrNull(j['session_id']),
        createdAt: jInt(j['created_at']),
        updatedAt: jInt(j['updated_at']),
        lastUsedAt: jInt(j['last_used_at']),
      );
}

/// GET /api/me/memory-settings
class MemorySettingsInfo {
  final bool auto;
  final bool background;
  final bool serverEnabled;
  final bool serverBackground;

  const MemorySettingsInfo({this.auto = true, this.background = true, this.serverEnabled = true, this.serverBackground = true});

  factory MemorySettingsInfo.fromJson(Json j) => MemorySettingsInfo(
        auto: jBool(j['auto'], true),
        background: jBool(j['background'], true),
        serverEnabled: jBool(j['server_enabled'], true),
        serverBackground: jBool(j['server_background'], true),
      );

  MemorySettingsInfo copyWith({bool? auto, bool? background}) =>
      MemorySettingsInfo(auto: auto ?? this.auto, background: background ?? this.background, serverEnabled: serverEnabled, serverBackground: serverBackground);
}

// ---------------- 定时任务 ----------------

/// 计划：cron / interval / once
class TaskSchedule {
  final String kind;
  final String expr;
  final String tz;
  final int minutes;
  final int at;

  const TaskSchedule.cron(this.expr, {this.tz = ''})
      : kind = 'cron',
        minutes = 0,
        at = 0;
  const TaskSchedule.interval(this.minutes)
      : kind = 'interval',
        expr = '',
        tz = '',
        at = 0;
  const TaskSchedule.once(this.at)
      : kind = 'once',
        expr = '',
        tz = '',
        minutes = 0;

  factory TaskSchedule.fromJson(Json j) => switch (jStr(j['kind'])) {
        'interval' => TaskSchedule.interval(jInt(j['minutes'], 30)),
        'once' => TaskSchedule.once(jInt(j['at'])),
        _ => TaskSchedule.cron(jStr(j['expr']), tz: jStr(j['tz'])),
      };

  Json toJson() => switch (kind) {
        'interval' => {'kind': 'interval', 'minutes': minutes},
        'once' => {'kind': 'once', 'at': at},
        _ => {'kind': 'cron', 'expr': expr, 'tz': tz},
      };
}

/// TaskInput（编辑页的全部字段）
class TaskInput {
  String name;
  List<String> workers;
  ModelRef? model;
  String prompt;
  Permission permission;
  List<String> disabledMcp;
  TaskSchedule schedule;

  /// catch_up / skip
  String missed;
  bool reuseSession;
  bool notifySuccess;
  bool notifyFailure;
  bool enabled;

  TaskInput({
    this.name = '',
    List<String>? workers,
    this.model,
    this.prompt = '',
    this.permission = Permission.full,
    List<String>? disabledMcp,
    this.schedule = const TaskSchedule.cron('0 9 * * *'),
    this.missed = 'catch_up',
    this.reuseSession = false,
    this.notifySuccess = false,
    this.notifyFailure = true,
    this.enabled = true,
  })  : workers = workers ?? [],
        disabledMcp = disabledMcp ?? [];

  factory TaskInput.fromJson(Json j) {
    final n = jMap(j['notify']);
    return TaskInput(
      name: jStr(j['name']),
      workers: jStrList(j['workers']).toList(),
      model: ModelRef.tryParse(j['model']),
      prompt: jStr(j['prompt']),
      permission: Permission.parse(j['permission']),
      disabledMcp: jStrList(j['disabled_mcp']).toList(),
      schedule: TaskSchedule.fromJson(jMap(j['schedule'])),
      missed: jStr(j['missed'], 'catch_up'),
      reuseSession: jBool(j['reuse_session']),
      notifySuccess: jBool(n['on_success']),
      notifyFailure: jBool(n['on_failure'], true),
      enabled: jBool(j['enabled'], true),
    );
  }

  factory TaskInput.fromTask(LimonTask t) => TaskInput.fromJson(t.raw);

  Json toJson() => {
        'name': name,
        'workers': workers,
        'model': model?.toJson(),
        'prompt': prompt,
        'permission': permission.name,
        'disabled_mcp': disabledMcp,
        'schedule': schedule.toJson(),
        'missed': missed,
        'reuse_session': reuseSession,
        'notify': {'on_success': notifySuccess, 'on_failure': notifyFailure},
        'enabled': enabled,
      };
}

// ---------------- 账号 ----------------

/// 登录的设备（GET /api/me/tokens）
class TokenInfo {
  final String id;
  final String deviceName;
  final String platform;
  final String lastIp;
  final int lastSeen;
  final int createdAt;
  final bool current;

  const TokenInfo({required this.id, this.deviceName = '', this.platform = '', this.lastIp = '', this.lastSeen = 0, this.createdAt = 0, this.current = false});

  factory TokenInfo.fromJson(Json j) => TokenInfo(
        id: jStr(j['id']),
        deviceName: jStr(j['device_name']),
        platform: jStr(j['platform']),
        lastIp: jStr(j['last_ip']),
        lastSeen: jInt(j['last_seen']),
        createdAt: jInt(j['created_at']),
        current: jBool(j['current']),
      );

  bool get mobile => const ['ios', 'android', 'harmony', 'ohos'].contains(platform.toLowerCase());
}

/// 邮件通知（GET / PUT /api/me/notify-prefs 的 email）
class EmailPrefs {
  final bool taskDone;
  final bool taskFailed;
  final bool confirm;
  final bool sessionError;

  const EmailPrefs({this.taskDone = false, this.taskFailed = false, this.confirm = false, this.sessionError = false});

  factory EmailPrefs.fromJson(Json j) =>
      EmailPrefs(taskDone: jBool(j['task_done']), taskFailed: jBool(j['task_failed']), confirm: jBool(j['confirm']), sessionError: jBool(j['session_error']));

  Json toJson() => {'task_done': taskDone, 'task_failed': taskFailed, 'confirm': confirm, 'session_error': sessionError};

  EmailPrefs copyWith({bool? taskDone, bool? taskFailed, bool? confirm, bool? sessionError}) => EmailPrefs(
        taskDone: taskDone ?? this.taskDone,
        taskFailed: taskFailed ?? this.taskFailed,
        confirm: confirm ?? this.confirm,
        sessionError: sessionError ?? this.sessionError,
      );
}

/// 保存的网站账号（GET /api/me/credentials；不含密码）
class SavedCredential {
  final String id;
  final String origin;
  final String username;
  final int createdAt;
  final int lastUsedAt;

  const SavedCredential({required this.id, this.origin = '', this.username = '', this.createdAt = 0, this.lastUsedAt = 0});

  factory SavedCredential.fromJson(Json j) =>
      SavedCredential(id: jStr(j['id']), origin: jStr(j['origin']), username: jStr(j['username']), createdAt: jInt(j['created_at']), lastUsedAt: jInt(j['last_used_at']));
}

// ---------------- worker 文件 ----------------

class FsEntry {
  final String name;
  final String path;
  final bool isDir;
  final int size;
  final int modified;
  final bool isDrive;

  const FsEntry({required this.name, required this.path, this.isDir = false, this.size = 0, this.modified = 0, this.isDrive = false});

  factory FsEntry.fromJson(Json j) => FsEntry(
        name: jStr(j['name']),
        path: jStr(j['path']),
        isDir: jBool(j['is_dir']),
        size: jInt(j['size']),
        modified: jInt(j['modified']),
        isDrive: jBool(j['is_drive']),
      );
}

class FsListing {
  /// 空 = 列出的是驱动器
  final String path;
  final String? parent;
  final List<FsEntry> entries;
  final bool truncated;
  final String home;

  const FsListing({this.path = '', this.parent, this.entries = const [], this.truncated = false, this.home = ''});

  factory FsListing.fromJson(Json j) => FsListing(
        path: jStr(j['path']),
        parent: j['parent'] is String ? j['parent'] as String : null,
        entries: jList(j['entries'], FsEntry.fromJson),
        truncated: jBool(j['truncated']),
        home: jStr(j['home']),
      );
}
