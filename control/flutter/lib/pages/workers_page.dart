/// Worker 列表与详情（docs/ui.md 3.3、3.4）、MCP 行与编辑表单、设置里的「MCP 插件」页。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../ui/adaptive_shell.dart';
import '../ui/widgets.dart';
import 'kit.dart';

/// Worker 栏目（手机标签 / 宽屏主区）
class WorkersPage extends StatelessWidget {
  const WorkersPage({super.key});

  @override
  Widget build(BuildContext context) => SubNavigator(root: (_) => const WorkerListView());
}

/// 「用它开新会话」：新会话预先引用这台 worker
void newSessionWithWorkers(BuildContext context, List<String> workers) {
  final app = Scope.read<AppState>(context);
  final k = app.newKey();
  final c = app.controller(k);
  c.workers = List.of(workers);
  openSessionUi(context, k);
}

class WorkerListView extends StatefulWidget {
  const WorkerListView({super.key});

  @override
  State<WorkerListView> createState() => _WorkerListViewState();
}

class _WorkerListViewState extends State<WorkerListView> {
  @override
  void initState() {
    super.initState();
    final app = Scope.read<AppState>(context);
    if (app.client != null) unawaited(app.loadWorkers());
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final list = app.workers;
    return SubPage(
      title: 'Worker',
      body: list.isEmpty
          ? const EmptyView(icon: LIcons.worker, title: '管理员还没有给你分配 Worker')
          : RefreshIndicator(
              onRefresh: app.loadWorkers,
              color: context.lc.accent,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: list.length,
                separatorBuilder: (_, _) => Padding(padding: const EdgeInsets.only(left: 60), child: Divider(height: 1, color: context.lc.divider)),
                itemBuilder: (ctx, i) => WorkerRow(w: list[i], onTap: () => pushSub(ctx, (_) => WorkerDetailView(id: list[i].id))),
              ),
            ),
    );
  }
}

/// 列表行：系统图标、名字、在线点与「在线 / 离线 · 最后在线」、系统与主机名、MCP 数
class WorkerRow extends StatelessWidget {
  final WorkerInfo w;
  final VoidCallback onTap;
  const WorkerRow({super.key, required this.w, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => Container(
        color: hovered || pressed ? c.hover : Colors.transparent,
        padding: EdgeInsets.symmetric(horizontal: 16, vertical: c.desktop ? 9 : 11),
        child: Row(children: [
          SizedBox(width: 32, child: Icon(osIcon(w.os), size: 24, color: c.text2)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(w.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body, fontWeight: FontWeight.w500, color: c.text)),
              const SizedBox(height: 2),
              Row(children: [
                StatusDot(w.online ? c.success : c.text2.withValues(alpha: 0.5)),
                const SizedBox(width: 5),
                Flexible(child: Text(w.online ? '在线' : '离线 · ${lastSeenText(w.lastSeen)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: c.text2))),
              ]),
              Text([osLabel(w.os), w.hostname].where((e) => e.isNotEmpty).join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: c.text2)),
            ]),
          ),
          if (w.mcpCount > 0) ...[
            Icon(LIcons.puzzle, size: 13, color: c.text2),
            const SizedBox(width: 3),
            Text('${w.mcpCount}', style: TextStyle(fontSize: c.small, color: c.text2)),
            const SizedBox(width: 6),
          ],
          Icon(LIcons.chevronRight, size: 16, color: c.text2),
        ]),
      ),
    );
  }
}

class WorkerDetailView extends StatefulWidget {
  final String id;

  /// 测试用：直接给 MCP 列表，不联网
  final List<McpServer>? initialMcp;
  const WorkerDetailView({super.key, required this.id, this.initialMcp});

  @override
  State<WorkerDetailView> createState() => _WorkerDetailViewState();
}

class _WorkerDetailViewState extends State<WorkerDetailView> {
  late List<McpServer> _mcp = widget.initialMcp ?? [];
  late bool _loading = widget.initialMcp == null;

  AppState get app => Scope.read<AppState>(context);

  @override
  void initState() {
    super.initState();
    if (widget.initialMcp == null) _load();
  }

  Future<void> _load() async {
    final c = app.client;
    if (c == null) return;
    setState(() => _loading = true);
    try {
      app.upsertWorker(WorkerInfo.fromJson(jMap(await c.get('/api/workers/${widget.id}'))));
    } catch (_) {}
    try {
      final raw = await c.get('/api/workers/${widget.id}/mcp');
      _mcp = raw is List ? [for (final e in raw) if (e is Map) McpServer.fromJson(e.cast<String, dynamic>())] : [];
    } catch (e) {
      app.showToast(errText(e));
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _save(McpServer? s, Json input) async {
    final c = app.client!;
    if (s == null) {
      await c.post('/api/workers/${widget.id}/mcp', input);
    } else {
      await c.put('/api/workers/${widget.id}/mcp/${s.id}', input);
    }
    await _load();
  }

  Future<void> _edit(McpServer? s) async {
    await openEditor<void>(context, (_) => McpForm(title: s == null ? '添加 MCP' : '编辑 MCP', httpOnly: false, initial: s, onSave: (input) => _save(s, input)));
  }

  Future<void> _toggle(McpServer s, bool on) async {
    try {
      await _save(s, mcpInputOf(s)..['enabled'] = on);
    } catch (e) {
      app.showToast(errText(e));
    }
  }

  Future<void> _delete(McpServer s) async {
    final ok = await confirmDialog(context, title: '删除 MCP', message: '删除「${s.name}」？', confirmLabel: '删除', danger: true);
    if (!ok) return;
    try {
      await app.client!.delete('/api/workers/${widget.id}/mcp/${s.id}');
      await _load();
    } catch (e) {
      app.showToast(errText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    final w = app.worker(widget.id);
    if (w == null) return const SubPage(title: 'Worker', body: EmptyView(icon: LIcons.server, title: '找不到这台 Worker'));
    return SubPage(
      title: w.name,
      onRefresh: _load,
      children: [
        Row(children: [
          Icon(osIcon(w.os), size: 36, color: c.text2),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(w.name, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: c.text)),
              const SizedBox(height: 2),
              Row(children: [
                StatusDot(w.online ? c.success : c.text2.withValues(alpha: 0.5)),
                const SizedBox(width: 6),
                Text(w.online ? '在线' : '离线 · ${lastSeenText(w.lastSeen)}', style: TextStyle(fontSize: c.body, color: c.text2)),
              ]),
            ]),
          ),
          if (!ShellScope.of(context).phone) LButton.primary('用它开新会话', icon: LIcons.newChat, onPressed: () => newSessionWithWorkers(context, [w.id])),
        ]),
        if (ShellScope.of(context).phone) LButton.primary('用它开新会话', icon: LIcons.newChat, expand: true, onPressed: () => newSessionWithWorkers(context, [w.id])),
        LGroup(title: '信息', children: [
          InfoRow('主机名', w.hostname),
          InfoRow('系统 / 架构', '${osLabel(w.os)} / ${w.arch}'),
          InfoRow('版本', w.version + (w.updateVersion != null ? '（可升级到 ${w.updateVersion}）' : '')),
          InfoRow('图形界面', w.hasGui ? '有' : '没有（不能截屏和操作鼠标键盘）'),
          InfoRow('权限上限', w.maxPermission.label),
        ]),
        TitledGroup(
          title: 'MCP 服务器',
          actions: [GroupAction(LIcons.plus, '添加', onTap: () => _edit(null))],
          children: [
            if (_mcp.isEmpty) MutedRow(_loading ? '正在加载…' : '还没有 MCP'),
            for (final s in _mcp) McpRow(s: s, editable: true, onToggle: (on) => _toggle(s, on), onEdit: () => _edit(s), onDelete: () => _delete(s)),
          ],
        ),
      ],
    );
  }
}

/// MCP 的输入（编辑表单与开关共用）
Json mcpInputOf(McpServer s) => {
      'name': s.name,
      'enabled': s.enabled,
      'trusted': s.trusted,
      'transport': s.transport,
      'command': s.command,
      'args': s.args,
      'env': [for (final e in s.env) e.toJson()],
      'cwd': s.cwd,
      'url': s.url,
      'headers': [for (final e in s.headers) e.toJson()],
    };

Color mcpStateColor(LimonColors c, String state) => switch (state) {
      'connected' => c.success,
      'connecting' => c.warning,
      'error' => c.danger,
      _ => c.text2.withValues(alpha: 0.5),
    };

String mcpStateText(McpServer s) {
  if (!s.enabled) return '已停用';
  final n = s.status.tools.length;
  return switch (s.status.state) {
    'connected' => '已连接 · $n 个工具',
    'connecting' => '正在连接',
    'error' => s.status.error.isEmpty ? '连接失败' : s.status.error,
    'offline' => 'Worker 离线',
    _ => '已停用',
  };
}

/// MCP 行：状态点、名字、传输方式、信任、状态（出错显示错误原文）；可编辑时有开关与「…」菜单
class McpRow extends StatelessWidget {
  final McpServer s;
  final bool editable;
  final ValueChanged<bool>? onToggle;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  const McpRow({super.key, required this.s, required this.editable, this.onToggle, this.onEdit, this.onDelete});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final err = s.enabled && s.status.state == 'error';
    return Pressable(
      onTap: editable ? onEdit : null,
      focusable: editable,
      builder: (context, hovered, pressed) => Container(
        color: editable && (hovered || pressed) ? c.hover : Colors.transparent,
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(top: 7), child: StatusDot(s.enabled ? mcpStateColor(c, s.status.state) : c.text2.withValues(alpha: 0.4))),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text(s.name, style: TextStyle(fontSize: c.body, fontWeight: FontWeight.w500, color: c.text)),
                LTag(s.transport == 'http' ? 'HTTP' : 'stdio'),
                if (s.trusted) const LTag('信任'),
              ]),
              const SizedBox(height: 2),
              SelectableText(mcpStateText(s), style: TextStyle(fontSize: c.small, color: err ? c.danger : c.text2)),
            ]),
          ),
          const SizedBox(width: 8),
          if (editable) ...[
            Padding(padding: const EdgeInsets.only(top: 2), child: LSwitch(value: s.enabled, onChanged: onToggle)),
            Builder(
              builder: (bctx) => LIconButton(LIcons.more, tooltip: '更多', onPressed: () async {
                final a = await showMenuBelow<String>(bctx, const [LMenuItem('edit', '编辑', icon: LIcons.rename), LMenuItem('delete', '删除', icon: LIcons.delete, danger: true)]);
                if (a == 'edit') onEdit?.call();
                if (a == 'delete') onDelete?.call();
              }),
            ),
          ] else
            Padding(padding: const EdgeInsets.only(top: 2, right: 6), child: Text('${s.status.tools.length} 个工具', style: TextStyle(fontSize: c.small, color: c.text2))),
        ]),
      ),
    );
  }
}

/// MCP 编辑表单：名字、传输（stdio / HTTP）；stdio：命令、参数（每行一个）、环境变量、工作目录；HTTP：URL、请求头；信任开关
class McpForm extends StatefulWidget {
  final String title;

  /// 私有 MCP 只能 HTTP
  final bool httpOnly;
  final McpServer? initial;
  final Future<void> Function(Json input) onSave;
  const McpForm({super.key, required this.title, required this.httpOnly, this.initial, required this.onSave});

  @override
  State<McpForm> createState() => _McpFormState();
}

class _McpFormState extends State<McpForm> {
  late final McpServer? s0 = widget.initial;
  late final _name = TextEditingController(text: s0?.name ?? '');
  late final _command = TextEditingController(text: s0?.command ?? '');
  late final _args = TextEditingController(text: (s0?.args ?? const []).join('\n'));
  late final _cwd = TextEditingController(text: s0?.cwd ?? '');
  late final _url = TextEditingController(text: s0?.url ?? '');
  late String _transport = widget.httpOnly ? 'http' : (s0?.transport ?? 'stdio');
  late List<KeyValue> _env = List.of(s0?.env ?? const []);
  late List<KeyValue> _headers = List.of(s0?.headers ?? const []);
  late bool _trusted = s0?.trusted ?? false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    for (final t in [_name, _command, _args, _cwd, _url]) {
      t.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _name.text.trim();
    String? err;
    if (name.isEmpty) {
      err = '请填写名字';
    } else if (_transport == 'http' && _url.text.trim().isEmpty) {
      err = '请填写 URL';
    } else if (_transport != 'http' && _command.text.trim().isEmpty) {
      err = '请填写命令';
    }
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    final input = <String, dynamic>{
      'name': name,
      'enabled': s0?.enabled ?? true,
      'trusted': _trusted,
      'transport': _transport,
      'command': _command.text.trim(),
      'args': _args.text.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(),
      'env': [for (final e in _env) if (e.key.isNotEmpty) e.toJson()],
      'cwd': _cwd.text.trim(),
      'url': _url.text.trim(),
      'headers': [for (final e in _headers) if (e.key.isNotEmpty) e.toJson()],
    };
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onSave(input);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => _error = errText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return EditorFrame(
      title: widget.title,
      saving: _busy,
      onSave: _submit,
      children: [
        Field('名字', child: LTextField(controller: _name, placeholder: '例如 files', autofocus: s0 == null)),
        if (!widget.httpOnly)
          Field('传输方式',
              child: Align(
                alignment: Alignment.centerLeft,
                child: LSegmented<String>(items: const [('stdio', 'stdio', null), ('http', 'HTTP', null)], value: _transport, onChanged: (v) => setState(() => _transport = v)),
              )),
        if (_transport == 'http') ...[
          Field('URL', child: LTextField(controller: _url, placeholder: 'https://…', keyboardType: TextInputType.url)),
          Field('请求头', child: KvEditor(initial: _headers, onChanged: (v) => _headers = v)),
        ] else ...[
          Field('命令', child: LTextField(controller: _command, placeholder: '例如 npx', monospace: true)),
          Field('参数（每行一个）', child: BigEditor(controller: _args, mono: true, minLines: 3)),
          Field('环境变量', child: KvEditor(initial: _env, onChanged: (v) => _env = v)),
          Field('工作目录', child: LTextField(controller: _cwd, placeholder: '可不填', monospace: true)),
        ],
        LGroup(children: [
          LSwitchRow(
            title: '信任，不用确认',
            value: _trusted,
            info: '权限档位为「危险操作需确认」时，调用 MCP 工具默认每次都要确认；打开后这个 MCP 的工具直接执行。',
            onChanged: (v) => setState(() => _trusted = v),
          ),
        ]),
        if (_error != null) ErrorBar(_error!),
      ],
    );
  }
}

/// 设置 → MCP 插件：上「服务器提供」只读，下「我的」私有 MCP（只能 HTTP）
class MyMcpView extends StatefulWidget {
  /// 嵌在设置的宽屏右栏里（没有自己的顶栏）
  final bool embedded;
  final List<McpServer>? initial;
  const MyMcpView({super.key, this.embedded = false, this.initial});

  @override
  State<MyMcpView> createState() => _MyMcpViewState();
}

class _MyMcpViewState extends State<MyMcpView> {
  late List<McpServer> _list = widget.initial ?? [];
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
      final raw = await c.get('/api/mcp');
      _list = raw is List ? [for (final e in raw) if (e is Map) McpServer.fromJson(e.cast<String, dynamic>())] : [];
    } catch (e) {
      app.showToast(errText(e));
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _save(McpServer? s, Json input) async {
    final c = app.client!;
    if (s == null) {
      await c.post('/api/mcp', input);
    } else {
      await c.put('/api/mcp/${s.id}', input);
    }
    await _load();
  }

  Future<void> _edit(McpServer? s) => openEditor<void>(context, (_) => McpForm(title: s == null ? '添加 MCP' : '编辑 MCP', httpOnly: true, initial: s, onSave: (i) => _save(s, i)));

  Future<void> _toggle(McpServer s, bool on) async {
    try {
      await _save(s, mcpInputOf(s)..['enabled'] = on);
    } catch (e) {
      app.showToast(errText(e));
    }
  }

  Future<void> _delete(McpServer s) async {
    final ok = await confirmDialog(context, title: '删除 MCP', message: '删除「${s.name}」？', confirmLabel: '删除', danger: true);
    if (!ok) return;
    try {
      await app.client!.delete('/api/mcp/${s.id}');
      await _load();
    } catch (e) {
      app.showToast(errText(e));
    }
  }

  List<Widget> _content(BuildContext context) {
    final c = context.lc;
    final global = _list.where((s) => s.scope != 'user').toList();
    final mine = _list.where((s) => s.scope == 'user').toList();
    return [
      LGroup(title: '服务器提供', children: [
        if (global.isEmpty) MutedRow(_loading ? '正在加载…' : '管理员没有配置'),
        for (final s in global) McpRow(s: s, editable: false),
      ]),
      TitledGroup(
        title: '我的',
        actions: [GroupAction(LIcons.plus, '添加', onTap: () => _edit(null))],
        footer: Row(children: [
          Flexible(child: Text('私有 MCP 由服务器发起连接，只支持 HTTP。', style: TextStyle(fontSize: c.small, color: c.text2))),
          const InfoTip('为了安全，服务器不会替你连接本机回环、内网或链路本地地址。要用内网的 MCP，请加在能访问它的 Worker 上。', size: 14),
        ]),
        children: [
          if (mine.isEmpty) const MutedRow('还没有私有 MCP'),
          for (final s in mine) McpRow(s: s, editable: true, onToggle: (on) => _toggle(s, on), onEdit: () => _edit(s), onDelete: () => _delete(s)),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (widget.embedded) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: spaced(_content(context)));
    return SubPage(title: 'MCP 插件', onRefresh: _load, children: _content(context));
  }
}
