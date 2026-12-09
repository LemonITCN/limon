/// 记忆与指令（docs/ui.md 6.3）。
/// 记忆：两个开关（服务器关闭时置灰并说明）、按类型与归属筛选、搜索、列表、编辑（全部字段、置顶、改归属、删除）、新增、清空。
/// 指令：大文本框、字数统计（上限 20 KB）、保存。
library;

import 'dart:async';
import 'dart:convert';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../ui/widgets.dart';
import 'kit.dart';

class MemoriesView extends StatefulWidget {
  /// 测试用：直接给数据，不联网
  final List<MemoryItem>? initial;
  final MemorySettingsInfo? initialSettings;
  const MemoriesView({super.key, this.initial, this.initialSettings});

  @override
  State<MemoriesView> createState() => _MemoriesViewState();
}

class _MemoriesViewState extends State<MemoriesView> {
  late List<MemoryItem> _list = widget.initial ?? [];
  late MemorySettingsInfo? _settings = widget.initialSettings;
  late bool _loading = widget.initial == null;
  final _q = TextEditingController();
  String _kind = '';
  String _owner = '';
  Timer? _debounce;

  AppState get app => Scope.read<AppState>(context);

  @override
  void initState() {
    super.initState();
    if (widget.initial == null) {
      _loadSettings();
      _load();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _q.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    try {
      final s = MemorySettingsInfo.fromJson(jMap(await app.client?.get('/api/me/memory-settings')));
      if (mounted) setState(() => _settings = s);
    } catch (_) {}
  }

  Future<void> _load() async {
    final c = app.client;
    if (c == null) return;
    final qp = <String, String>{
      if (_q.text.trim().isNotEmpty) 'q': _q.text.trim(),
      if (_kind.isNotEmpty) 'type': _kind,
      if (_owner.isNotEmpty) 'agent_id': _owner,
    };
    final qs = qp.isEmpty ? '' : '?${Uri(queryParameters: qp).query}';
    try {
      final raw = await c.get('/api/memories$qs');
      _list = raw is List ? [for (final e in raw) if (e is Map) MemoryItem.fromJson(e.cast<String, dynamic>())] : [];
    } catch (e) {
      app.showToast(errText(e));
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _put({bool? auto, bool? background}) async {
    final s = _settings;
    if (s == null) return;
    final n = s.copyWith(auto: auto, background: background);
    setState(() => _settings = n);
    try {
      await app.client!.put('/api/me/memory-settings', {'auto': n.auto, 'background': n.background});
    } catch (e) {
      app.showToast(errText(e));
      if (mounted) setState(() => _settings = s);
    }
  }

  Future<void> _edit(MemoryItem? m) async {
    final r = await openEditor<bool>(context, (_) => MemoryEditView(item: m), width: 560);
    if (r == true) await _load();
  }

  Future<void> _clear() async {
    final ok = await confirmDialog(context, title: '清空全部记忆', message: '所有记忆都会删除，不能恢复。', confirmLabel: '清空', danger: true);
    if (!ok) return;
    try {
      await app.client!.post('/api/memories/clear');
      await _load();
    } catch (e) {
      app.showToast(errText(e));
    }
  }

  Widget _row(BuildContext context, MemoryItem m) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    final owner = app.agent(m.agentId)?.name ?? (m.agentId == null ? '共享' : '已删除的智能体');
    return Pressable(
      onTap: () => _edit(m),
      builder: (context, hovered, pressed) => Container(
        color: hovered || pressed ? c.hover : Colors.transparent,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            LTag(memoryKindLabel(m.type), color: c.accent),
            if (m.pinned) ...[const SizedBox(width: 6), Icon(LIcons.pin, size: 12, color: c.text2)],
            const SizedBox(width: 6),
            Expanded(child: Text(m.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body, fontWeight: FontWeight.w500, color: c.text))),
          ]),
          if (m.content.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(m.content, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small + 1, color: c.text2)),
          ],
          const SizedBox(height: 3),
          Text([memorySourceLabel(m.source), owner, fmtDateTime(m.updatedAt)].where((e) => e.isNotEmpty).join(' · '), style: TextStyle(fontSize: c.small, color: c.text2)),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    final s = _settings;
    final filtered = _q.text.isNotEmpty || _kind.isNotEmpty || _owner.isNotEmpty;
    return SubPage(
      title: '记忆',
      onRefresh: _load,
      children: [
        if (s != null)
          LGroup(
            footer: !s.serverEnabled
                ? Text('管理员已关闭记忆功能', style: TextStyle(fontSize: c.small, color: c.warning))
                : (!s.serverBackground ? Text('管理员已关闭后台整理', style: TextStyle(fontSize: c.small, color: c.text2)) : null),
            children: [
              LSwitchRow(title: '对话中自动记忆', subtitle: '模型发现值得长期记住的事时自己记下', value: s.auto, onChanged: s.serverEnabled ? (v) => _put(auto: v) : null),
              LSwitchRow(
                title: '后台整理',
                subtitle: '会话闲置后整理出值得记住的内容',
                value: s.background,
                onChanged: s.serverEnabled && s.serverBackground ? (v) => _put(background: v) : null,
              ),
            ],
          ),
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: LTextField(
                controller: _q,
                placeholder: '搜索记忆',
                prefix: Padding(padding: const EdgeInsets.only(left: 6, right: 4), child: Icon(LucideIcons.search, size: 15, color: c.text2)),
                onChanged: (_) {
                  _debounce?.cancel();
                  _debounce = Timer(const Duration(milliseconds: 350), _load);
                },
                onSubmitted: (_) => _load(),
              ),
            ),
            const SizedBox(width: 8),
            LSelect<String>(
              title: '归属',
              items: [('', '全部归属'), ('shared', '共享'), for (final a in app.agents) (a.id, a.name)],
              value: _owner,
              onChanged: (v) {
                setState(() => _owner = v);
                _load();
              },
            ),
          ]),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: LSegmented<String>(
              items: [('', '全部', null), for (final k in memoryKinds) (k.$1, k.$2, null)],
              value: _kind,
              onChanged: (v) {
                setState(() => _kind = v);
                _load();
              },
            ),
          ),
        ]),
        TitledGroup(
          actions: [GroupAction(LIcons.plus, '新增', onTap: () => _edit(null))],
          children: [
            if (_list.isEmpty) MutedRow(_loading ? '正在加载…' : (filtered ? '没有符合条件的记忆' : '没有记忆')),
            for (final m in _list) _row(context, m),
          ],
        ),
        if (_list.isNotEmpty || filtered)
          Align(alignment: Alignment.centerLeft, child: LButton('清空全部记忆', icon: LIcons.delete, kind: LButtonKind.danger, onPressed: _clear)),
      ],
    );
  }
}

class MemoryEditView extends StatefulWidget {
  final MemoryItem? item;
  const MemoryEditView({super.key, this.item});

  @override
  State<MemoryEditView> createState() => _MemoryEditViewState();
}

class _MemoryEditViewState extends State<MemoryEditView> {
  late String _type = widget.item?.type ?? 'user';
  late final _title = TextEditingController(text: widget.item?.title ?? '');
  late final _content = TextEditingController(text: widget.item?.content ?? '');
  late bool _pinned = widget.item?.pinned ?? false;
  late String _agent = widget.item?.agentId ?? '';
  bool _busy = false;
  String? _error;

  AppState get app => Scope.read<AppState>(context);

  @override
  void dispose() {
    _title.dispose();
    _content.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_title.text.trim().isEmpty) {
      setState(() => _error = '请填写标题');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final c = app.client!;
      final m = widget.item;
      if (m != null) {
        await c.put('/api/memories/${m.id}', {'type': _type, 'title': _title.text.trim(), 'content': _content.text, 'pinned': _pinned, 'agent_id': _agent});
      } else {
        await c.post('/api/memories', {'type': _type, 'title': _title.text.trim(), 'content': _content.text, 'pinned': _pinned, if (_agent.isNotEmpty) 'agent_id': _agent});
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = errText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final ok = await confirmDialog(context, title: '删除记忆', message: '删除「${widget.item!.title}」？', confirmLabel: '删除', danger: true);
    if (!ok) return;
    try {
      await app.client!.delete('/api/memories/${widget.item!.id}');
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() => _error = errText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    final m = widget.item;
    return EditorFrame(
      title: m == null ? '新增记忆' : '编辑记忆',
      saving: _busy,
      onSave: _save,
      maxWidth: 560,
      children: [
        Field('类型',
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: LSegmented<String>(items: [for (final k in memoryKinds) (k.$1, k.$2, null)], value: _type, onChanged: (v) => setState(() => _type = v)),
            )),
        Field('标题', child: LTextField(controller: _title, placeholder: '一行摘要')),
        Field('正文', child: BigEditor(controller: _content, minLines: 6)),
        Field('归属',
            child: LSelect<String>(
              title: '归属',
              expand: true,
              items: [('', '共享（所有智能体）'), for (final a in app.agents) (a.id, a.name)],
              value: _agent,
              onChanged: (v) => setState(() => _agent = v),
            )),
        LGroup(children: [LSwitchRow(icon: LIcons.pin, title: '置顶', value: _pinned, onChanged: (v) => setState(() => _pinned = v))]),
        if (m != null)
          Text('来源：${memorySourceLabel(m.source)} · 创建于 ${fmtDateTime(m.createdAt)} · 更新于 ${fmtDateTime(m.updatedAt)}', style: TextStyle(fontSize: c.small, color: c.text2)),
        if (_error != null) ErrorBar(_error!),
        if (m != null) Align(alignment: Alignment.centerLeft, child: LButton('删除这条记忆', icon: LIcons.delete, kind: LButtonKind.danger, onPressed: _delete)),
      ],
    );
  }
}

/// 个人指令（≤ 20 KB）
class InstructionsView extends StatefulWidget {
  /// 测试用：直接给内容，不联网
  final String? initial;
  const InstructionsView({super.key, this.initial});

  static const limit = 20 * 1024;

  @override
  State<InstructionsView> createState() => _InstructionsViewState();
}

class _InstructionsViewState extends State<InstructionsView> {
  late final _text = TextEditingController(text: widget.initial ?? '');
  late String _saved = widget.initial ?? '';
  bool _busy = false;

  AppState get app => Scope.read<AppState>(context);

  @override
  void initState() {
    super.initState();
    if (widget.initial == null) _load();
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = jMap(await app.client?.get('/api/me/instructions'));
      if (!mounted) return;
      setState(() {
        _text.text = jStr(r['instructions']);
        _saved = _text.text;
      });
    } catch (_) {}
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      await app.client!.put('/api/me/instructions', {'instructions': _text.text});
      _saved = _text.text;
      app.showToast('已保存');
    } catch (e) {
      app.showToast(errText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final n = utf8.encode(_text.text).length;
    final over = n > InstructionsView.limit;
    return SubPage(
      title: '指令',
      children: [
        Row(children: [
          Flexible(child: Text('每次对话都会带上，模型不会改它', style: TextStyle(fontSize: c.body, color: c.text2))),
          const InfoTip('比如「回答尽量简短」「我在北京，用公制单位」。和记忆不同，指令由你自己写，模型只读不改。'),
        ]),
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          BigEditor(controller: _text, minLines: 14, placeholder: '写给模型的长期要求', onChanged: (_) => setState(() {})),
          const SizedBox(height: 10),
          Row(children: [
            Text('$n / ${InstructionsView.limit} 字节', style: TextStyle(fontSize: c.small, color: over ? c.danger : c.text2)),
            const Spacer(),
            LButton.primary(_busy ? '保存中…' : '保存', loading: _busy, onPressed: _busy || over || _text.text == _saved ? null : _save),
          ]),
        ]),
      ],
    );
  }
}
