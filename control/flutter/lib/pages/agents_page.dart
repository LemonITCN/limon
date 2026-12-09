/// 智能体（docs/ui.md 6.1、6.3）：设置里的列表与编辑页；新会话顶部的智能体选择与「无痕」开关（交给会话页接入）。
library;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../state/session_controller.dart';
import '../ui/adaptive_shell.dart';
import '../ui/widgets.dart';
import 'kit.dart';
import 'tasks_page.dart' show modelOptions;

/// 用某个智能体开新会话
void newSessionWithAgent(BuildContext context, AgentDef? a) {
  final app = Scope.read<AppState>(context);
  final k = app.newKey();
  app.controller(k).selectAgent(a);
  openSessionUi(context, k);
}

class AgentsView extends StatefulWidget {
  const AgentsView({super.key});

  @override
  State<AgentsView> createState() => _AgentsViewState();
}

class _AgentsViewState extends State<AgentsView> {
  @override
  void initState() {
    super.initState();
    final app = Scope.read<AppState>(context);
    if (app.client != null) app.loadAgents();
  }

  Future<void> _edit(AgentDef? a) async {
    final r = await openEditor<bool>(context, (_) => AgentEditView(agent: a), width: 680);
    if (r == true && mounted) await Scope.read<AppState>(context).loadAgents();
  }

  Widget _row(BuildContext context, AgentDef a) {
    final c = context.lc;
    return Pressable(
      onTap: a.editable ? () => _edit(a) : null,
      focusable: a.editable,
      builder: (context, hovered, pressed) => Container(
        color: a.editable && (hovered || pressed) ? c.hover : Colors.transparent,
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(children: [
          AgentBadge.of(a, size: 32),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(child: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body, fontWeight: FontWeight.w500, color: c.text))),
                if (a.isSystem) ...[const SizedBox(width: 6), const LTag('系统')],
              ]),
              if (a.input.description.isNotEmpty) Text(a.input.description, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: c.text2)),
            ]),
          ),
          const SizedBox(width: 8),
          LButton('开新会话', kind: LButtonKind.ghost, onPressed: () => newSessionWithAgent(context, a)),
          if (a.editable) LIconButton(LIcons.rename, tooltip: '编辑', onPressed: () => _edit(a)),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final sys = app.agents.where((a) => a.isSystem).toList();
    final mine = app.agents.where((a) => !a.isSystem).toList();
    return SubPage(
      title: '智能体',
      onRefresh: app.loadAgents,
      children: [
        if (sys.isNotEmpty) LGroup(title: '系统', children: [for (final a in sys) _row(context, a)]),
        TitledGroup(
          title: '我的',
          actions: [GroupAction(LIcons.plus, '新建', onTap: () => _edit(null))],
          children: [
            if (mine.isEmpty) MutedRow(app.agentsLoaded ? '还没有自己的智能体' : '正在加载…'),
            for (final a in mine) _row(context, a),
          ],
        ),
      ],
    );
  }
}

class AgentEditView extends StatefulWidget {
  final AgentDef? agent;

  /// 测试用：MCP 与 Skills 列表直接给，不联网
  final List<McpServer>? initialMcp;
  final List<Skill>? initialSkills;
  const AgentEditView({super.key, this.agent, this.initialMcp, this.initialSkills});

  @override
  State<AgentEditView> createState() => _AgentEditViewState();
}

class _AgentEditViewState extends State<AgentEditView> {
  late final AgentInput a = widget.agent?.input.copy() ?? AgentInput();
  late final _name = TextEditingController(text: a.name);
  late final _desc = TextEditingController(text: a.description);
  late final _prompt = TextEditingController(text: a.prompt);
  late final _greeting = TextEditingController(text: a.greeting);
  late final List<TextEditingController> _examples = [for (final e in a.examples) TextEditingController(text: e)];
  late List<McpServer> _mcp = widget.initialMcp ?? [];
  late List<Skill> _skills = widget.initialSkills ?? [];
  bool _mono = false;
  bool _busy = false;
  String? _error;

  AppState get app => Scope.read<AppState>(context);

  @override
  void initState() {
    super.initState();
    if (widget.initialMcp == null) _loadLists();
  }

  @override
  void dispose() {
    for (final t in [_name, _desc, _prompt, _greeting, ..._examples]) {
      t.dispose();
    }
    super.dispose();
  }

  Future<void> _loadLists() async {
    final c = app.client;
    if (c == null) return;
    try {
      final m = await c.get('/api/mcp');
      final s = await c.get('/api/skills');
      if (!mounted) return;
      setState(() {
        _mcp = m is List ? [for (final e in m) if (e is Map) McpServer.fromJson(e.cast<String, dynamic>())] : [];
        _skills = s is List ? [for (final e in s) if (e is Map) Skill.fromJson(e.cast<String, dynamic>())] : [];
      });
    } catch (_) {}
  }

  Future<void> _save() async {
    a.name = _name.text.trim();
    a.description = _desc.text.trim();
    a.prompt = _prompt.text;
    a.greeting = _greeting.text.trim();
    a.examples = [for (final e in _examples) if (e.text.trim().isNotEmpty) e.text.trim()];
    if (a.name.isEmpty) {
      setState(() => _error = '请填写名字');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final c = app.client!;
      if (widget.agent != null) {
        await c.put('/api/agents/${widget.agent!.id}', a.toJson());
      } else {
        await c.post('/api/agents', a.toJson());
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = errText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final ok = await confirmDialog(context, title: '删除智能体', message: '已有的会话照常可用，按默认智能体处理。', confirmLabel: '删除', danger: true);
    if (!ok) return;
    try {
      await app.client!.delete('/api/agents/${widget.agent!.id}');
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() => _error = errText(e));
    }
  }

  /// 「全部」或指定多选（null = 全部）
  Widget _pickAll(String title, String allLabel, List<String>? sel, List<(String, String)> items, ValueChanged<List<String>?> set) {
    final c = context.lc;
    return Field(title,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          LSegmented<bool>(items: [(true, allLabel, null), (false, '指定', null)], value: sel == null, onChanged: (v) => setState(() => set(v ? null : <String>[]))),
          if (sel != null) ...[
            const SizedBox(height: 10),
            items.isEmpty
                ? Text('没有可选的', style: TextStyle(fontSize: c.small, color: c.text2))
                : Flow0([
                    for (final it in items)
                      ToggleChip(it.$2, selected: sel.contains(it.$1), onTap: () => setState(() => sel.contains(it.$1) ? sel.remove(it.$1) : sel.add(it.$1))),
                  ]),
          ],
        ]));
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    final isSystem = widget.agent?.isSystem ?? false;
    final caps = a.capabilities;
    return EditorFrame(
      title: widget.agent == null ? '新建智能体' : '编辑智能体',
      saving: _busy,
      onSave: _save,
      children: [
        Row(children: [
          AgentBadge(icon: a.icon, color: a.color, size: 44),
          const SizedBox(width: 12),
          Expanded(child: LTextField(controller: _name, placeholder: '名字')),
        ]),
        Field('图标',
            child: Wrap(spacing: 6, runSpacing: 6, children: [
              for (final n in agentIcons.keys)
                Pressable(
                  onTap: () => setState(() => a.icon = n),
                  tooltip: n,
                  builder: (context, hovered, pressed) => Container(
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(11), border: Border.all(color: a.icon == n ? c.accent : Colors.transparent, width: 2)),
                    child: a.icon == n
                        ? AgentBadge(icon: n, color: a.color, size: 32)
                        : Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(color: hovered ? c.hover : c.bg2, borderRadius: BorderRadius.circular(9)),
                            child: Icon(agentIcon(n), size: 18, color: c.text),
                          ),
                  ),
                ),
            ])),
        Field('颜色',
            child: Wrap(spacing: 10, runSpacing: 8, children: [
              for (final col in agentColors)
                Pressable(
                  onTap: () => setState(() => a.color = col.$1),
                  tooltip: col.$2,
                  builder: (context, hovered, pressed) => Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: a.color == col.$1 ? c.text : Colors.transparent, width: 2)),
                    child: Container(width: 22, height: 22, decoration: BoxDecoration(color: col.$3, shape: BoxShape.circle)),
                  ),
                ),
            ])),
        Field('简介', child: LTextField(controller: _desc, placeholder: '一行话说明它做什么')),
        Field('提示词',
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              Text('等宽', style: TextStyle(fontSize: c.small, color: c.text2)),
              const SizedBox(width: 6),
              LSwitch(value: _mono, onChanged: (v) => setState(() => _mono = v)),
            ]),
            child: BigEditor(controller: _prompt, mono: _mono, minLines: 8)),
        Field('默认模型',
            child: LSelect<ModelRef?>(
              title: '默认模型',
              width: 340,
              expand: true,
              items: modelOptions(app, noneLabel: '沿用上次', chatOnly: true),
              value: a.model,
              onChanged: (v) => setState(() => a.model = v),
            )),
        Field('默认档位',
            child: Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: LSegmented<Permission?>(
                  items: [(null, '沿用上次', null), for (final p in Permission.values) (p, p.short, LIcons.permission(p.name))],
                  value: a.permission,
                  onChanged: (v) => setState(() => a.permission = v),
                ),
              ),
            )),
        LGroup(title: '能力', children: [
          LSwitchRow(title: '操作电脑', subtitle: 'Worker 工具与 Worker 上的 MCP', value: caps.computer, onChanged: (v) => setState(() => a.capabilities = caps.copyWith(computer: v))),
          LSwitchRow(title: '联网', subtitle: '搜索与抓取网页', value: caps.web, onChanged: (v) => setState(() => a.capabilities = caps.copyWith(web: v))),
          LSwitchRow(title: '画图', subtitle: '生成图片', value: caps.draw, onChanged: (v) => setState(() => a.capabilities = caps.copyWith(draw: v))),
          LSwitchRow(title: '记忆', subtitle: '读写记忆', value: caps.memory, onChanged: (v) => setState(() => a.capabilities = caps.copyWith(memory: v))),
        ]),
        _pickAll('MCP', '我能用的全部', a.mcp, [for (final m in _mcp) (m.id, m.name)], (v) => a.mcp = v),
        _pickAll('Skills', '我启用的全部', a.skills, [for (final s in _skills.where((s) => s.enabled)) (s.id, s.displayName)], (v) => a.skills = v),
        if (!isSystem && caps.computer)
          Field('默认引用的 Worker',
              child: app.workers.isEmpty
                  ? Text('没有分配给你的 Worker', style: TextStyle(fontSize: c.small, color: c.text2))
                  : Flow0([
                      for (final w in app.workers)
                        ToggleChip(w.name, icon: osIcon(w.os), selected: a.workers.contains(w.id), onTap: () => setState(() => a.workers.contains(w.id) ? a.workers.remove(w.id) : a.workers.add(w.id))),
                    ])),
        Field('开场白', child: LTextField(controller: _greeting, placeholder: '新会话空白页显示')),
        Field('示例问题（最多 6 条）',
            trailing: _examples.length < 6 ? GroupAction(LIcons.plus, '添加', onTap: () => setState(() => _examples.add(TextEditingController()))) : null,
            child: Column(children: [
              if (_examples.isEmpty) Align(alignment: Alignment.centerLeft, child: Text('没有示例问题', style: TextStyle(fontSize: c.small, color: c.text2))),
              for (final e in _examples)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(children: [
                    Expanded(child: LTextField(controller: e, placeholder: '示例问题')),
                    LIconButton(LIcons.close, tooltip: '删除', onPressed: () => setState(() {
                      _examples.remove(e);
                      e.dispose();
                    })),
                  ]),
                ),
            ])),
        if (_error != null) ErrorBar(_error!),
        if (widget.agent != null)
          Align(alignment: Alignment.centerLeft, child: LButton('删除智能体', icon: LIcons.delete, kind: LButtonKind.danger, onPressed: _delete)),
      ],
    );
  }
}

// ---------------- 新会话：智能体选择与无痕（交给会话页接入） ----------------

/// 新会话空白页顶部的智能体选择：默认「Limon」+ 我能用的智能体（横向滚动）。选中后套用它的默认值。
class AgentPickerRow extends StatefulWidget {
  final SessionController ctl;
  const AgentPickerRow({super.key, required this.ctl});

  @override
  State<AgentPickerRow> createState() => _AgentPickerRowState();
}

class _AgentPickerRowState extends State<AgentPickerRow> {
  @override
  void initState() {
    super.initState();
    final app = Scope.read<AppState>(context);
    if (!app.agentsLoaded && app.client != null) app.loadAgents();
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    // 没有自定义智能体时不显示（只剩默认的 Limon，和下方吉祥物重复）
    if (app.agents.isEmpty) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: widget.ctl,
      builder: (context, _) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
        child: Row(children: [
          _AgentCard(agent: null, selected: widget.ctl.agentId == null, onTap: () => widget.ctl.selectAgent(null)),
          for (final a in app.agents) ...[
            const SizedBox(width: 8),
            _AgentCard(agent: a, selected: widget.ctl.agentId == a.id, onTap: () => widget.ctl.selectAgent(a)),
          ],
        ]),
      ),
    );
  }
}

class _AgentCard extends StatelessWidget {
  final AgentDef? agent;
  final bool selected;
  final VoidCallback onTap;
  const _AgentCard({required this.agent, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final a = agent;
    final desc = a == null ? '默认智能体' : a.input.description;
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => Container(
        width: 172,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? c.primary.withValues(alpha: 0.16) : (hovered || pressed ? c.hover : c.bg2),
          borderRadius: BorderRadius.circular(LimonRadius.card),
          border: Border.all(color: selected ? c.accent : c.divider, width: selected ? 1.5 : 1),
        ),
        child: Row(children: [
          AgentBadge.of(a, size: 30),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(child: Text(a?.name ?? 'Limon', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small + 1, fontWeight: FontWeight.w600, color: c.text))),
                if (a?.isSystem ?? false) ...[const SizedBox(width: 4), const LTag('系统')],
              ]),
              Text(desc.isEmpty ? ' ' : desc, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: c.text2)),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// 新会话的「无痕」开关：不用记忆也不写记忆
class IncognitoSwitch extends StatelessWidget {
  final SessionController ctl;
  const IncognitoSwitch({super.key, required this.ctl});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return ListenableBuilder(
      listenable: ctl,
      builder: (context, _) => Pressable(
        onTap: () => ctl.setIncognito(!ctl.incognito),
        builder: (context, hovered, pressed) => Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(ctl.incognito ? LucideIcons.eyeOff : LIcons.eye, size: 14, color: ctl.incognito ? c.text : c.text2),
          const SizedBox(width: 6),
          Text('无痕', style: TextStyle(fontSize: c.small + 1, color: ctl.incognito ? c.text : c.text2)),
          const SizedBox(width: 8),
          LSwitch(value: ctl.incognito, onChanged: ctl.setIncognito),
          const InfoTip('无痕会话不读取也不写入记忆。', size: 14),
        ]),
      ),
    );
  }
}

/// 智能体的开场白与示例问题（新会话空白页用；没有时返回 null，用默认的）
(String?, List<String>) agentGreeting(SessionController ctl) {
  final a = ctl.agent;
  if (a == null) return (null, const []);
  return (a.input.greeting.isEmpty ? null : a.input.greeting, a.input.examples);
}
