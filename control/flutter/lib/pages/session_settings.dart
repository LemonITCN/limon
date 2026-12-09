/// 会话设置（docs/ui.md 3.4）：引用的 Worker、模型、思考等级、档位、MCP 开关（按服务器 / 各 Worker 分组）、联网搜索、记忆。
/// 宽屏放在会话右侧面板，手机用底部弹层；由会话页接入（替换 session_page.dart 里的 SessionSettingsBody 占位）。
library;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../state/session_controller.dart';
import '../ui/widgets.dart';
import 'kit.dart';
import 'tasks_page.dart' show modelOptions;

/// 手机：底部弹层打开会话设置
Future<void> openSessionSettingsSheet(BuildContext context, SessionController ctl) =>
    showLimonSheet<void>(context, title: '会话设置', builder: (_) => SessionSettingsPanel(ctl: ctl, inSheet: true));

class SessionSettingsPanel extends StatefulWidget {
  final SessionController ctl;

  /// 在弹层里（内容自己不滚动，交给弹层）
  final bool inSheet;

  /// 测试用：MCP 列表直接给，不联网
  final List<McpServer>? initialMcp;
  const SessionSettingsPanel({super.key, required this.ctl, this.inSheet = false, this.initialMcp});

  @override
  State<SessionSettingsPanel> createState() => _SessionSettingsPanelState();
}

class _SessionSettingsPanelState extends State<SessionSettingsPanel> {
  late List<McpServer> _mcp = widget.initialMcp ?? [];
  late bool _mcpLoading = widget.initialMcp == null;
  String _loadedFor = '';

  SessionController get ctl => widget.ctl;
  AppState get app => Scope.read<AppState>(context);

  @override
  void initState() {
    super.initState();
    ctl.addListener(_changed);
    if (widget.initialMcp == null) _loadMcp();
  }

  @override
  void didUpdateWidget(SessionSettingsPanel old) {
    super.didUpdateWidget(old);
    if (old.ctl != ctl) {
      old.ctl.removeListener(_changed);
      ctl.addListener(_changed);
      if (widget.initialMcp == null) _loadMcp();
    }
  }

  @override
  void dispose() {
    ctl.removeListener(_changed);
    super.dispose();
  }

  String get _key => '${ctl.sessionId}|${ctl.workers.join(',')}';

  void _changed() {
    // 引用的 worker 变了，可选的 MCP 跟着变
    if (widget.initialMcp == null && _key != _loadedFor) _loadMcp();
    if (mounted) setState(() {});
  }

  Future<void> _loadMcp() async {
    final c = app.client;
    if (c == null) return;
    _loadedFor = _key;
    final out = <McpServer>[];
    final sid = ctl.sessionId;
    try {
      if (sid != null) {
        final raw = await c.get('/api/sessions/$sid/mcp');
        if (raw is List) out.addAll([for (final e in raw) if (e is Map) McpServer.fromJson(e.cast<String, dynamic>())]);
      } else {
        final raw = await c.get('/api/mcp');
        if (raw is List) out.addAll([for (final e in raw) if (e is Map) McpServer.fromJson(e.cast<String, dynamic>())]);
        for (final w in ctl.workers) {
          final r = await c.get('/api/workers/$w/mcp');
          if (r is List) out.addAll([for (final e in r) if (e is Map) McpServer.fromJson(e.cast<String, dynamic>())]);
        }
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _mcp = out.where((m) => m.enabled).toList();
      _mcpLoading = false;
    });
  }

  void _toggleWorker(String id) {
    final w = [...ctl.workers];
    w.contains(id) ? w.remove(id) : w.add(id);
    ctl.setWorkers(w);
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    final efforts = ctl.efforts;
    final webOk = app.me?.webSearchAvailable ?? false;
    final agentWeb = ctl.agent?.input.capabilities.web ?? true;
    final agentMemory = ctl.agent?.input.capabilities.memory ?? true;
    final disabled = ctl.disabledMcp.toSet();

    // MCP 按来源分组：服务器、各 worker
    final groups = <String?, List<McpServer>>{};
    for (final m in _mcp) {
      groups.putIfAbsent(m.workerId, () => []).add(m);
    }
    String groupTitle(String? wid) => wid == null ? '服务器' : (app.workers.where((w) => w.id == wid).firstOrNull?.name ?? 'Worker');

    final children = <Widget>[
      if (ctl.computerAllowed)
        Field('引用的 Worker',
            info: '模型可以操作这些电脑。一个会话可以同时引用多台。',
            child: app.workers.isEmpty
                ? Text('没有分配给你的 Worker', style: TextStyle(fontSize: c.small, color: c.text2))
                : Flow0([
                    for (final w in app.workers)
                      ToggleChip(w.name, icon: osIcon(w.os), dot: w.online ? c.success : c.text2, selected: ctl.workers.contains(w.id), onTap: () => _toggleWorker(w.id)),
                  ])),
      Field('模型',
          child: LSelect<ModelRef?>(
            title: '模型',
            expand: true,
            width: 340,
            items: modelOptions(app, chatOnly: true),
            value: ctl.model,
            onChanged: (v) {
              if (v != null) ctl.setModel(v);
            },
          )),
      if (efforts.isNotEmpty)
        Field('思考等级',
            child: LSelect<String>(
              title: '思考等级',
              expand: true,
              items: [('', effortLabel('')), for (final e in efforts) (e, effortLabel(e))],
              value: efforts.contains(ctl.reasoningEffort) ? ctl.reasoningEffort : '',
              onChanged: ctl.setReasoningEffort,
            )),
      Field('档位',
          info: '模型操作电脑时能做到哪一步。超出档位的操作会先问你。',
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final p in Permission.values)
              _PermissionRow(p: p, selected: ctl.permission == p, onTap: () => ctl.setPermission(p)),
          ])),
      LGroup(title: '开关', children: [
        if (webOk && agentWeb) LSwitchRow(icon: LIcons.globe, title: '联网搜索', value: ctl.webSearch, onChanged: ctl.setWebSearch),
        LSwitchRow(icon: LIcons.brain, title: '使用记忆', info: '回答时参考你的记忆。', value: agentMemory && ctl.useMemory, onChanged: agentMemory ? ctl.setUseMemory : null),
        LSwitchRow(
          icon: LucideIcons.brainCog,
          title: '写入记忆',
          info: '这次对话里值得记住的内容会写进记忆。',
          value: agentMemory && ctl.contributeMemory,
          onChanged: agentMemory ? ctl.setContributeMemory : null,
        ),
      ]),
      if (_mcpLoading)
        const LGroup(title: 'MCP', children: [MutedRow('正在加载…')])
      else if (_mcp.isEmpty)
        const LGroup(title: 'MCP', children: [MutedRow('没有可用的 MCP')])
      else
        for (final g in groups.entries)
          LGroup(title: 'MCP · ${groupTitle(g.key)}', children: [
            for (final m in g.value)
              LSwitchRow(
                title: m.name,
                subtitle: m.status.tools.isEmpty ? null : '${m.status.tools.length} 个工具',
                value: !disabled.contains(m.id),
                onChanged: (v) => ctl.setMcpEnabled(m.id, v),
              ),
          ]),
    ];

    final body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: spaced(children, 18));
    if (widget.inSheet) return Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 16), child: body);
    return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [body]);
  }
}

class _PermissionRow extends StatelessWidget {
  final Permission p;
  final bool selected;
  final VoidCallback onTap;
  const _PermissionRow({required this.p, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => Container(
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? c.primary.withValues(alpha: 0.14) : (hovered || pressed ? c.hover : Colors.transparent),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: selected ? c.accent : Colors.transparent),
        ),
        child: Row(children: [
          Icon(LIcons.permission(p.name), size: 16, color: selected ? c.text : c.text2),
          const SizedBox(width: 10),
          Expanded(child: Text(p.label, style: TextStyle(fontSize: c.body, color: c.text, fontWeight: selected ? FontWeight.w500 : FontWeight.w400))),
          if (selected) Icon(LIcons.check, size: 15, color: c.accent),
        ]),
      ),
    );
  }
}
