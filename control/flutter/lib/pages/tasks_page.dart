/// 定时任务（docs/ui.md 3.7）：列表、编辑页（计划分段控件、Cron 下 3 次预览、错过时、通知…）、立即执行、删除、执行记录。
library;

import 'dart:async';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../ui/adaptive_shell.dart';
import '../ui/widgets.dart';
import 'kit.dart';
import 'schedule.dart';
import 'task_data.dart';
import 'task_text.dart';

class TasksPage extends StatelessWidget {
  const TasksPage({super.key});

  @override
  Widget build(BuildContext context) => SubNavigator(root: (_) => const TaskListView());
}

class TaskListView extends StatefulWidget {
  /// 测试用：直接给列表，不联网
  final List<LimonTask>? initial;
  const TaskListView({super.key, this.initial});

  @override
  State<TaskListView> createState() => _TaskListViewState();
}

class _TaskListViewState extends State<TaskListView> {
  late List<LimonTask> _tasks = widget.initial ?? [];
  late bool _loading = widget.initial == null;

  AppState get app => Scope.read<AppState>(context);

  @override
  void initState() {
    super.initState();
    if (widget.initial == null) _load();
  }

  Future<void> _load() async {
    final c = app.client;
    if (c == null) return;
    try {
      final raw = await c.get('/api/tasks');
      _tasks = raw is List ? [for (final e in raw) if (e is Map) LimonTask.fromJson(e.cast<String, dynamic>())] : [];
    } catch (e) {
      app.showToast(errText(e));
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _toggle(LimonTask t, bool on) async {
    final input = TaskInput.fromTask(t)..enabled = on;
    try {
      final n = LimonTask.fromJson(jMap(await app.client!.put('/api/tasks/${t.id}', input.toJson())));
      setState(() {
        final i = _tasks.indexWhere((e) => e.id == t.id);
        if (i >= 0) _tasks[i] = n;
      });
    } catch (e) {
      app.showToast(errText(e));
    }
  }

  Future<void> _edit(LimonTask? t) async {
    final r = await openEditor<String>(context, (_) => TaskEditView(task: t));
    if (!mounted) return;
    if (r != null && r.startsWith('open:')) {
      openSessionUi(context, r.substring(5));
    }
    if (r != null) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return SubPage(
      title: '定时任务',
      actions: [LIconButton(LIcons.plus, tooltip: '新建', onPressed: () => _edit(null))],
      body: _tasks.isEmpty
          ? (_loading ? const LoadingView() : EmptyView(icon: LIcons.task, title: '还没有定时任务', action: LButton.primary('新建任务', icon: LIcons.plus, onPressed: () => _edit(null))))
          : RefreshIndicator(
              onRefresh: _load,
              color: c.accent,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: _tasks.length,
                separatorBuilder: (_, _) => Padding(padding: const EdgeInsets.only(left: 16), child: Divider(height: 1, color: c.divider)),
                itemBuilder: (ctx, i) => TaskRow(t: _tasks[i], onTap: () => _edit(_tasks[i]), onToggle: (v) => _toggle(_tasks[i], v)),
              ),
            ),
    );
  }
}

/// 上次结果图标：成功勾 / 失败叉 / 跳过 / 已取消 / 运行中
class RunStatusIcon extends StatelessWidget {
  final String status;
  const RunStatusIcon(this.status, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return switch (status) {
      'success' => Tooltip(message: '成功', child: Icon(LIcons.check, size: 14, color: c.success)),
      'failed' => Tooltip(message: '失败', child: Icon(LIcons.close, size: 14, color: c.danger)),
      'skipped' => Tooltip(message: '跳过', child: Icon(LucideIcons.skipForward, size: 13, color: c.text2)),
      'cancelled' => Tooltip(message: '已取消', child: Icon(LucideIcons.ban, size: 13, color: c.text2)),
      'running' => const LSpinner(size: 12),
      _ => const SizedBox.shrink(),
    };
  }
}

/// 列表行：名字 + 上次结果、计划描述 · 下次执行、引用的 worker、启用开关
class TaskRow extends StatelessWidget {
  final LimonTask t;
  final VoidCallback onTap;
  final ValueChanged<bool> onToggle;
  const TaskRow({super.key, required this.t, required this.onTap, required this.onToggle});

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    final sched = describeSchedule(TaskSchedule.fromJson(t.schedule), now: limonNow());
    final next = t.enabled && t.nextRunAt != null ? ' · 下次 ${fmtDateTime(t.nextRunAt!)}' : '';
    final ws = [for (final id in t.workers) ?app.worker(id)?.name];
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => Container(
        color: hovered || pressed ? c.hover : Colors.transparent,
        padding: EdgeInsets.fromLTRB(16, c.desktop ? 9 : 11, 12, c.desktop ? 9 : 11),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(child: Text(t.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body, fontWeight: FontWeight.w500, color: c.text))),
                if (t.lastRun != null) ...[const SizedBox(width: 6), RunStatusIcon(t.lastRun!.status)],
              ]),
              const SizedBox(height: 2),
              Text('$sched$next', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: c.text2)),
              if (ws.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Row(children: [
                    Icon(LIcons.worker, size: 11, color: c.text2),
                    const SizedBox(width: 4),
                    Flexible(child: Text(ws.join('、'), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: c.text2))),
                  ]),
                ),
            ]),
          ),
          const SizedBox(width: 10),
          LSwitch(value: t.enabled, onChanged: onToggle),
        ]),
      ),
    );
  }
}

/// MCP 开关的一项（编辑页、会话设置共用）
class McpChoice {
  final String id;
  final String name;
  final String? workerId;
  final bool enabled;
  const McpChoice(this.id, this.name, this.workerId, this.enabled);
}

/// 服务器的 MCP + 每台 worker 的 MCP（新会话、任务编辑页用）
Future<List<McpChoice>> loadMcpChoices(AppState app, List<String> workers) async {
  final c = app.client;
  if (c == null) return [];
  final out = <McpChoice>[];
  try {
    final raw = await c.get('/api/mcp');
    if (raw is List) {
      for (final e in raw) {
        if (e is Map) {
          final s = McpServer.fromJson(e.cast<String, dynamic>());
          out.add(McpChoice(s.id, s.name, null, s.enabled));
        }
      }
    }
  } catch (_) {}
  for (final w in workers) {
    try {
      final raw = await c.get('/api/workers/$w/mcp');
      if (raw is List) {
        for (final e in raw) {
          if (e is Map) {
            final s = McpServer.fromJson(e.cast<String, dynamic>());
            out.add(McpChoice(s.id, s.name, w, s.enabled));
          }
        }
      }
    } catch (_) {}
  }
  return out;
}

/// 模型下拉的选项（按供应商 · 名字；看图 / 画图标注）
List<(ModelRef?, String)> modelOptions(AppState app, {String? noneLabel, bool chatOnly = false}) => [
      if (noneLabel != null) (null, noneLabel),
      for (final m in chatOnly ? app.chatModels : app.models)
        (m.ref, '${m.providerName.isEmpty ? m.providerId : m.providerName} · ${m.displayName}${m.vision ? '（看图）' : ''}${m.isImage ? '（画图）' : ''}'),
    ];

class TaskEditView extends StatefulWidget {
  final LimonTask? task;

  /// 测试用：执行记录与 MCP 列表直接给，不联网
  final List<TaskRun>? initialRuns;
  final List<McpChoice>? initialMcp;
  const TaskEditView({super.key, this.task, this.initialRuns, this.initialMcp});

  /// 编辑页里最多直接列出的执行记录条数，更多的进「全部执行记录」
  static const runsShown = 5;

  @override
  State<TaskEditView> createState() => _TaskEditViewState();
}

class _TaskEditViewState extends State<TaskEditView> {
  late final TaskInput _in;
  late final PlanState _plan;
  late final _name = TextEditingController(text: _in.name);
  late final _prompt = TextEditingController(text: _in.prompt);
  late final _interval = TextEditingController(text: _plan.intervalText);
  late final _cron = TextEditingController(text: _plan.cron);
  late List<TaskRun> _runs = widget.initialRuns ?? [];
  late List<McpChoice> _mcp = widget.initialMcp ?? [];
  late String _notes = task?.notes ?? '';
  late List<TaskTable> _tables = task?.tables ?? [];
  bool _busy = false;
  String? _error;

  AppState get app => Scope.read<AppState>(context);
  LimonTask? get task => widget.task;

  @override
  void initState() {
    super.initState();
    final a = Scope.read<AppState>(context);
    final t = task;
    if (t != null) {
      _in = TaskInput.fromTask(t);
      _plan = PlanState.from(_in.schedule, now: limonNow());
    } else {
      final last = a.prefs.lastModel;
      _in = TaskInput(model: last != null && a.model(last) != null ? last : a.chatModels.firstOrNull?.ref);
      _plan = PlanState(now: limonNow());
    }
    if (widget.initialMcp == null) _loadMcp();
    if (t != null && widget.initialRuns == null) _loadRuns(t.id);
  }

  @override
  void dispose() {
    for (final c in [_name, _prompt, _interval, _cron]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadMcp() async {
    final l = await loadMcpChoices(app, _in.workers);
    if (mounted) setState(() => _mcp = l);
  }

  Future<void> _loadRuns(String id) async {
    try {
      final raw = await app.client?.get('/api/tasks/$id/runs?limit=50');
      final l = raw is List ? [for (final e in raw) if (e is Map) TaskRun.fromJson(e.cast<String, dynamic>())] : <TaskRun>[];
      if (mounted) setState(() => _runs = l);
    } catch (_) {}
  }

  /// 服务器按 IANA 时区名执行 cron：已有任务沿用原来的；新建时按本机时区推一个
  String get _tz => _in.schedule.tz.isNotEmpty ? _in.schedule.tz : localTzName(DateTime.now());

  Future<void> _save() async {
    _in.name = _name.text.trim();
    _in.prompt = _prompt.text;
    _plan.intervalText = _interval.text;
    _plan.cron = _cron.text;
    String? err;
    if (_in.name.isEmpty) {
      err = '请填写名字';
    } else if (_in.model == null) {
      err = '请选择模型';
    } else if (_in.prompt.trim().isEmpty) {
      err = '请填写提示词';
    }
    final (sched, serr) = _plan.build(tz: _tz);
    err ??= serr;
    if (err != null || sched == null) {
      setState(() => _error = err);
      return;
    }
    _in.schedule = sched;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final c = app.client!;
      if (task == null) {
        await c.post('/api/tasks', _in.toJson());
      } else {
        await c.put('/api/tasks/${task!.id}', _in.toJson());
      }
      if (mounted) Navigator.pop(context, 'saved');
    } catch (e) {
      if (mounted) setState(() => _error = errText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runNow() async {
    try {
      final r = jMap(await app.client!.post('/api/tasks/${task!.id}/run'));
      await app.loadSessions(reset: true);
      if (mounted) Navigator.pop(context, 'open:${jStr(r['session_id'])}');
    } catch (e) {
      setState(() => _error = errText(e));
    }
  }

  Future<void> _delete() async {
    final ok = await confirmDialog(context, title: '删除任务', message: '执行记录会保留，任务不再执行。', confirmLabel: '删除', danger: true);
    if (!ok) return;
    try {
      await app.client!.delete('/api/tasks/${task!.id}');
      if (mounted) Navigator.pop(context, 'deleted');
    } catch (e) {
      setState(() => _error = errText(e));
    }
  }

  Future<void> _editPrompt() async {
    final v = await openTaskTextEditor(context, title: '提示词', initial: _prompt.text, placeholder: '每次执行时发给模型的内容');
    if (v != null && mounted) setState(() => _prompt.text = v);
  }

  /// 笔记单独保存（不随任务的「保存」）：编辑页里点保存就写到服务器
  Future<void> _editNotes() async {
    final id = task!.id;
    final v = await openTaskTextEditor(
      context,
      title: '任务笔记',
      initial: _notes,
      placeholder: '还没有笔记',
      maxLength: 20000,
      onSave: (text) => app.client!.put('/api/tasks/$id/notes', {'notes': text}),
    );
    if (v != null && mounted) setState(() => _notes = v);
  }

  Future<void> _openData() async {
    final base = '/api/tasks/${task!.id}';
    await openEditor<void>(context, (_) => TaskDataStoreView(base: base), width: 680);
    if (!mounted) return;
    try {
      final l = await TaskDataApi(app, base).tables();
      if (mounted) setState(() => _tables = l);
    } catch (_) {}
  }

  Future<void> _openRuns() async {
    final r = await openEditor<String>(context, (_) => TaskRunsView(runs: _runs), width: 600);
    if (r != null && mounted) Navigator.pop(context, r);
  }

  void _toggleWorker(String id) {
    setState(() => _in.workers.contains(id) ? _in.workers.remove(id) : _in.workers.add(id));
    unawaited(_loadMcp());
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    return EditorFrame(
      title: task == null ? '新建任务' : '编辑任务',
      saving: _busy,
      onSave: _save,
      children: [
        Field('名字', child: LTextField(controller: _name, placeholder: '例如 每日巡检')),
        Field('引用的 Worker',
            child: app.workers.isEmpty
                ? Text('不引用 Worker（纯聊天）', style: TextStyle(fontSize: c.body, color: c.text2))
                : Flow0([
                    for (final w in app.workers)
                      ToggleChip(w.name, icon: osIcon(w.os), dot: w.online ? c.success : c.text2.withValues(alpha: 0.4), selected: _in.workers.contains(w.id), onTap: () => _toggleWorker(w.id)),
                  ])),
        Field('模型',
            child: LSelect<ModelRef?>(
              title: '模型',
              width: 340,
              expand: true,
              items: modelOptions(app, noneLabel: _in.model == null ? '选择模型' : null),
              value: _in.model,
              onChanged: (v) => setState(() => _in.model = v),
            )),
        Field('MCP',
            child: LGroup(children: [
              if (_mcp.isEmpty) const MutedRow('没有可用的 MCP'),
              for (final m in _mcp)
                LRow(
                  title: m.name,
                  subtitle: m.workerId == null ? '服务器' : (app.worker(m.workerId!)?.name ?? 'Worker'),
                  onTap: () => setState(() => _in.disabledMcp.contains(m.id) ? _in.disabledMcp.remove(m.id) : _in.disabledMcp.add(m.id)),
                  trailing: LSwitch(
                    value: !_in.disabledMcp.contains(m.id),
                    onChanged: (v) => setState(() => v ? _in.disabledMcp.remove(m.id) : _in.disabledMcp.add(m.id)),
                  ),
                ),
            ])),
        TaskLongTextField('提示词', text: _prompt.text, placeholder: '每次执行时发给模型的内容', onEdit: _editPrompt),
        Field('权限档位',
            child: Align(
              alignment: Alignment.centerLeft,
              child: LSegmented<Permission>(items: [for (final p in Permission.values) (p, p.label, LIcons.permission(p.name))], value: _in.permission, onChanged: (v) => setState(() => _in.permission = v)),
            )),
        Field('计划', child: _scheduleEditor(context)),
        Field('错过时',
            info: '电脑睡眠或服务器停机错过了执行时间：上线后补跑一次，或者跳过这一次。',
            child: Align(
              alignment: Alignment.centerLeft,
              child: LSegmented<String>(items: const [('catch_up', '上线后补跑', null), ('skip', '跳过', null)], value: _in.missed, onChanged: (v) => setState(() => _in.missed = v)),
            )),
        LGroup(children: [
          LSwitchRow(title: '每次沿用同一个会话', value: _in.reuseSession, info: '关闭时每次执行都新开一个会话。', onChanged: (v) => setState(() => _in.reuseSession = v)),
          LSwitchRow(title: '成功时通知', value: _in.notifySuccess, onChanged: (v) => setState(() => _in.notifySuccess = v)),
          LSwitchRow(title: '失败时通知', value: _in.notifyFailure, onChanged: (v) => setState(() => _in.notifyFailure = v)),
          LSwitchRow(title: '启用', value: _in.enabled, onChanged: (v) => setState(() => _in.enabled = v)),
        ]),
        if (_error != null) ErrorBar(_error!),
        if (task != null) ...[
          // 任务笔记与数据存储（AI 执行时读写，docs/spec.md 8.2）：这里也能看能改
          TaskLongTextField('任务笔记', info: 'AI 每次执行时读取，并按需更新。', text: _notes, markdown: true, placeholder: '还没有笔记', onEdit: _editNotes),
          LGroup(children: [
            LRow(icon: LucideIcons.database, title: '数据存储', value: describeTables(_tables), chevron: true, onTap: _openData),
          ]),
          Wrap(spacing: 10, runSpacing: 8, children: [
            LButton('立即执行一次', icon: LucideIcons.play, onPressed: _runNow),
            LButton('删除', icon: LIcons.delete, kind: LButtonKind.danger, onPressed: _delete),
          ]),
          if (_runs.isNotEmpty)
            LGroup(title: '执行记录', children: [
              for (final r in _runs.take(TaskEditView.runsShown)) _RunRow(r: r),
              if (_runs.length > TaskEditView.runsShown) LRow(title: '全部执行记录', value: '${_runs.length} 条', chevron: true, onTap: _openRuns),
            ]),
        ],
      ],
    );
  }

  Widget _scheduleEditor(BuildContext context) {
    final c = context.lc;
    final p = _plan;
    Widget body;
    switch (p.kind) {
      case PlanKind.daily:
        body = TimeSelect(hour: p.hour, minute: p.minute, onChanged: (h, m) => setState(() => p
          ..hour = h
          ..minute = m));
      case PlanKind.weekly:
        body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final d in weekOrder)
              _DayChip(label: weekdayShort(d), selected: p.weekdays.contains(d), onTap: () => setState(() => p.weekdays.contains(d) ? p.weekdays.remove(d) : p.weekdays.add(d))),
          ]),
          const SizedBox(height: 10),
          TimeSelect(hour: p.hour, minute: p.minute, onChanged: (h, m) => setState(() => p
            ..hour = h
            ..minute = m)),
        ]);
      case PlanKind.hourly:
        body = Row(children: [
          Text('每小时第 ', style: TextStyle(fontSize: c.body, color: c.text)),
          LSelect<int>(title: '分钟', width: 120, items: [for (var m = 0; m < 60; m++) (m, '$m')], value: p.hourlyMinute, onChanged: (v) => setState(() => p.hourlyMinute = v)),
          Text(' 分', style: TextStyle(fontSize: c.body, color: c.text)),
        ]);
      case PlanKind.interval:
        body = Row(children: [
          Text('每 ', style: TextStyle(fontSize: c.body, color: c.text)),
          SizedBox(width: 96, child: LTextField(controller: _interval, keyboardType: TextInputType.number, inputFormatters: digitsOnly, textAlign: TextAlign.center)),
          Text(' 分钟', style: TextStyle(fontSize: c.body, color: c.text)),
          const SizedBox(width: 8),
          Text('最少 5', style: TextStyle(fontSize: c.small, color: c.text2)),
        ]);
      case PlanKind.cron:
        final expr = CronExpr.parse(_cron.text);
        final next = expr?.next(limonNow(), 3) ?? const <DateTime>[];
        body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: LTextField(controller: _cron, placeholder: '分 时 日 月 周', monospace: true, onChanged: (_) => setState(() {}))),
            const InfoTip('5 段：分 时 日 月 周，例如 0 9 * * 1-5 表示工作日 9 点。按本机时区执行。'),
          ]),
          const SizedBox(height: 8),
          if (expr == null && _cron.text.trim().isNotEmpty)
            Text('表达式不对', style: TextStyle(fontSize: c.small, color: c.danger))
          else if (next.isNotEmpty)
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('接下来', style: TextStyle(fontSize: c.small, color: c.text2)),
              for (final d in next) Text(fmtDateTime(d.millisecondsSinceEpoch), style: TextStyle(fontSize: c.small, color: c.text2)),
            ]),
        ]);
      case PlanKind.once:
        body = DateTimeSelect(value: p.onceAt, onChanged: (v) => setState(() => p.onceAt = v));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: LSegmented<PlanKind>(items: [for (final k in PlanKind.values) (k, k.label, null)], value: p.kind, onChanged: (v) => setState(() => p.kind = v)),
      ),
      const SizedBox(height: 12),
      body,
    ]);
  }
}

class _DayChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _DayChip({required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => Container(
        width: 38,
        height: c.desktop ? 30 : 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? c.primary : (hovered ? c.hover : c.bg2),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: selected ? c.primary : c.divider),
        ),
        child: Text(label, style: TextStyle(fontSize: c.small + 1, fontWeight: FontWeight.w500, color: selected ? c.onPrimary : c.text)),
      ),
    );
  }
}

/// 执行记录一行：时间、结果、摘要；点进入对应会话
class _RunRow extends StatelessWidget {
  final TaskRun r;
  const _RunRow({required this.r});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    // 摘要可能是 Markdown，列表里只显示纯文本
    final sum = stripMarkdown(r.error.isNotEmpty ? r.error : r.summary);
    final sid = r.sessionId;
    return Pressable(
      onTap: sid == null ? null : () => Navigator.pop(context, 'open:$sid'),
      focusable: sid != null,
      builder: (context, hovered, pressed) => AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        curve: taskCurve,
        color: sid != null && (hovered || pressed) ? c.hover : c.bg.withValues(alpha: 0),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 18, child: Padding(padding: const EdgeInsets.only(top: 3), child: RunStatusIcon(r.status))),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(fmtDateTime(r.startedAt), style: TextStyle(fontSize: c.body, color: c.text)),
              if (sum.isNotEmpty) Text(sum, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: r.status == 'failed' ? c.danger : c.text2)),
              if (sid == null) Text('会话已删除', style: TextStyle(fontSize: c.small, color: c.text2)),
            ]),
          ),
          if (sid != null) Icon(LIcons.chevronRight, size: 16, color: c.text2),
        ]),
      ),
    );
  }
}

/// 全部执行记录；点一条关闭并把「open:会话 id」交给编辑页
class TaskRunsView extends StatelessWidget {
  final List<TaskRun> runs;
  const TaskRunsView({super.key, required this.runs});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return TaskPageFrame(
      title: '执行记录',
      leading: [frameBack(context)],
      body: ListView(
        padding: EdgeInsets.fromLTRB(c.desktop ? 20 : 16, 16, c.desktop ? 20 : 16, 32),
        children: [
          LGroup(children: [for (final r in runs) _RunRow(r: r)]),
        ],
      ),
    );
  }
}
