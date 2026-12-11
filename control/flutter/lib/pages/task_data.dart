/// 定时任务的数据存储（docs/spec.md 8.2，AI 执行时用 task_data 读写）：表列表 → 表里的行（筛选、滚动加载更多）
/// → 行的新增、编辑（JSON 对象）、删除；表可重命名、整表删除。
/// 接口都在 [base] 下（用户自己的任务是 `/api/tasks/{id}`，管理员看别人的任务是 `/api/admin/tasks/{id}`）。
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
import 'task_text.dart';

/// 数据表概况：（表名, 行数）
typedef TaskTable = (String, int);

/// 一行数据
class TaskDataRow {
  final String key;
  final Map<String, dynamic> data;
  final int updatedAt;
  const TaskDataRow(this.key, this.data, this.updatedAt);

  /// 列表里的摘要：「字段：值」用「 · 」连起来，值里的 Markdown 记号去掉
  String get summary => [
        for (final e in data.entries) '${e.key}：${e.value is String ? stripMarkdown(e.value as String).replaceAll('\n', ' ') : jsonEncode(e.value)}',
      ].join(' · ');
}

/// 数据存储接口
class TaskDataApi {
  final AppState app;
  final String base;
  const TaskDataApi(this.app, this.base);

  Future<List<TaskTable>> tables() async {
    final m = jMap(await app.client!.get('$base/data'));
    return [
      for (final t in (m['tables'] is List ? m['tables'] as List : const []))
        if (t is Map) (jStr(t['name']), jInt(t['rows'])),
    ];
  }

  Future<(List<TaskDataRow>, int)> rows(String table, {String q = '', int offset = 0, int limit = 50}) async {
    var p = '$base/data?table=${Uri.encodeQueryComponent(table)}&limit=$limit&offset=$offset';
    if (q.isNotEmpty) p += '&q=${Uri.encodeQueryComponent(q)}';
    final m = jMap(await app.client!.get(p));
    final list = m['rows'] is List ? m['rows'] as List : const [];
    return (
      [
        for (final r in list)
          if (r is Map) TaskDataRow(jStr(r['key']), r['data'] is Map ? (r['data'] as Map).cast<String, dynamic>() : <String, dynamic>{}, jInt(r['updated_at'])),
      ],
      jInt(m['total']),
    );
  }

  Future<void> put(String table, String key, Map<String, dynamic> data) => app.client!.put('$base/data', {
        'table': table,
        'rows': [
          {'key': key, 'data': data},
        ],
      });

  Future<void> deleteRows(String table, List<String> keys) => app.client!.post('$base/data/delete', {'table': table, 'keys': keys});

  Future<void> deleteTable(String table) => app.client!.post('$base/data/delete', {'table': table, 'all': true});

  Future<void> rename(String table, String to) => app.client!.post('$base/data/rename', {'table': table, 'to': to});
}

/// 「n 张表 · m 行」
String describeTables(List<TaskTable> tables) {
  if (tables.isEmpty) return '无';
  final rows = tables.fold<int>(0, (s, t) => s + t.$2);
  return '${tables.length} 张表 · $rows 行';
}

// ---------------- 表列表 ----------------

class TaskDataStoreView extends StatefulWidget {
  final String base;

  /// 测试用：直接给表，不联网
  final List<TaskTable>? initial;
  const TaskDataStoreView({super.key, required this.base, this.initial});

  @override
  State<TaskDataStoreView> createState() => _TaskDataStoreViewState();
}

class _TaskDataStoreViewState extends State<TaskDataStoreView> {
  late List<TaskTable> _tables = widget.initial ?? [];
  late bool _loading = widget.initial == null;
  String? _error;

  late final TaskDataApi _api = TaskDataApi(Scope.read<AppState>(context), widget.base);

  @override
  void initState() {
    super.initState();
    if (widget.initial == null) _load();
  }

  Future<void> _load() async {
    try {
      final l = await _api.tables();
      if (mounted) {
        setState(() {
          _tables = l;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = errText(e));
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _open(String table) async {
    await openEditor<void>(context, (_) => TaskDataTableView(api: _api, table: table), width: 720);
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final Widget body;
    if (_tables.isEmpty && _loading) {
      body = const LoadingView(key: ValueKey('loading'));
    } else if (_tables.isEmpty && _error == null) {
      body = const EmptyView(key: ValueKey('empty'), icon: LucideIcons.database, title: '没有数据表');
    } else {
      body = ListView(
        key: const ValueKey('list'),
        padding: EdgeInsets.fromLTRB(c.desktop ? 20 : 16, 16, c.desktop ? 20 : 16, 32),
        children: [
          TaskReveal(child: _error == null ? null : Padding(padding: const EdgeInsets.only(bottom: 12), child: ErrorBar(_error!))),
          if (_tables.isNotEmpty)
            LGroup(children: [
              for (final (name, rows) in _tables) LRow(icon: LucideIcons.table2, title: name, value: '$rows 行', chevron: true, onTap: () => _open(name)),
            ]),
        ],
      );
    }
    return TaskPageFrame(
      title: '数据存储',
      leading: [frameClose(context, '关闭')],
      actions: [LIconButton(LIcons.refresh, tooltip: '刷新', onPressed: _loading ? null : _load)],
      body: AnimatedSwitcher(duration: taskAnim, switchInCurve: taskCurve, switchOutCurve: taskCurve, child: body),
    );
  }
}

// ---------------- 一张表 ----------------

class TaskDataTableView extends StatefulWidget {
  final TaskDataApi api;
  final String table;
  const TaskDataTableView({super.key, required this.api, required this.table});

  @override
  State<TaskDataTableView> createState() => _TaskDataTableViewState();
}

class _TaskDataTableViewState extends State<TaskDataTableView> {
  static const _page = 50;
  late String _table = widget.table;
  final _rows = <TaskDataRow>[];
  int _total = 0;
  bool _loading = false;
  bool _loaded = false;
  String? _error;
  final _search = TextEditingController();
  final _scroll = ScrollController();
  Timer? _debounce;

  /// 每次重新查询加一，丢掉过时的结果
  int _gen = 0;

  TaskDataApi get api => widget.api;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _reload();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.position.extentAfter < 300) _more();
  }

  void _onSearch(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), _reload);
  }

  Future<void> _reload() => _fetch(reset: true);

  Future<void> _more() => _fetch();

  /// 重新查询（筛选变了、刷新）时旧结果先留着，新结果到了再替换，列表不闪
  Future<void> _fetch({bool reset = false}) async {
    if (!reset && (_loading || _rows.length >= _total)) return;
    final gen = reset ? ++_gen : _gen;
    setState(() => _loading = true);
    try {
      final (l, total) = await api.rows(_table, q: _search.text.trim(), offset: reset ? 0 : _rows.length, limit: _page);
      if (!mounted || gen != _gen) return;
      setState(() {
        if (reset) _rows.clear();
        _rows.addAll(l);
        _total = total;
        _error = null;
      });
    } catch (e) {
      if (mounted && gen == _gen) setState(() => _error = errText(e));
    } finally {
      if (mounted && gen == _gen) {
        setState(() {
          _loading = false;
          _loaded = true;
        });
      }
    }
  }

  Future<void> _edit(TaskDataRow? row) async {
    final changed = await openEditor<bool>(context, (_) => TaskDataRowEditor(api: api, table: _table, row: row), width: 680);
    if (changed == true && mounted) await _reload();
  }

  Future<void> _menu(BuildContext anchor) async {
    final v = await showMenuBelow<String>(anchor, const [
      LMenuItem('rename', '重命名表', icon: LIcons.rename),
      LMenuItem('delete', '删除整张表', icon: LIcons.delete, danger: true),
    ]);
    if (!mounted) return;
    if (v == 'rename') await _rename();
    if (v == 'delete') await _deleteTable();
  }

  Future<void> _rename() async {
    final to = await promptDialog(context, title: '重命名表', initial: _table, placeholder: '表名', confirmLabel: '重命名');
    if (to == null || to.isEmpty || to == _table || !mounted) return;
    try {
      await api.rename(_table, to);
      if (mounted) setState(() => _table = to);
    } catch (e) {
      if (mounted) setState(() => _error = errText(e));
    }
  }

  Future<void> _deleteTable() async {
    final ok = await confirmDialog(context, title: '删除整张表', message: '「$_table」里的 $_total 行都会删除，无法恢复。', confirmLabel: '删除', danger: true);
    if (!ok || !mounted) return;
    try {
      await api.deleteTable(_table);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => _error = errText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final pad = c.desktop ? 20.0 : 16.0;
    final Widget list;
    if (_rows.isEmpty && (_loading || !_loaded)) {
      list = const LoadingView(key: ValueKey('loading'));
    } else if (_rows.isEmpty) {
      list = EmptyView(key: const ValueKey('empty'), icon: LucideIcons.table2, title: _search.text.trim().isEmpty ? '这张表没有数据' : '没有匹配的行');
    } else {
      final more = _rows.length < _total;
      list = RefreshIndicator(
        key: const ValueKey('list'),
        onRefresh: _reload,
        color: c.accent,
        child: ListView.separated(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 24),
          itemCount: _rows.length + (more ? 1 : 0),
          separatorBuilder: (_, _) => Padding(padding: EdgeInsets.only(left: pad), child: Divider(height: 1, color: c.divider)),
          itemBuilder: (ctx, i) {
            if (i >= _rows.length) {
              if (!_loading) WidgetsBinding.instance.addPostFrameCallback((_) => _more());
              return const Padding(padding: EdgeInsets.all(14), child: Center(child: LSpinner()));
            }
            final r = _rows[i];
            return _DataRowTile(row: r, pad: pad, onTap: () => _edit(r));
          },
        ),
      );
    }
    return TaskPageFrame(
      title: _table,
      leading: [frameBack(context)],
      actions: [
        LIconButton(LIcons.plus, tooltip: '新增一行', onPressed: () => _edit(null)),
        Builder(builder: (b) => LIconButton(LIcons.more, tooltip: '更多', onPressed: () => _menu(b))),
      ],
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: EdgeInsets.fromLTRB(pad, 12, pad, 8),
          child: LTextField(
            controller: _search,
            placeholder: '筛选 key 或内容',
            onChanged: _onSearch,
            textInputAction: TextInputAction.search,
            prefix: Padding(padding: const EdgeInsets.only(left: 8, right: 4), child: Icon(LucideIcons.search, size: 15, color: c.text2)),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(pad + 2, 0, pad, 6),
          child: AnimatedOpacity(
            duration: taskAnim,
            opacity: _loaded ? 1 : 0,
            child: Text('共 $_total 行', style: TextStyle(fontSize: c.small, color: c.text2)),
          ),
        ),
        TaskReveal(child: _error == null ? null : Padding(padding: EdgeInsets.fromLTRB(pad, 0, pad, 8), child: ErrorBar(_error!))),
        Divider(height: 1, color: c.divider),
        Expanded(child: AnimatedSwitcher(duration: taskAnim, switchInCurve: taskCurve, switchOutCurve: taskCurve, child: list)),
      ]),
    );
  }
}

class _DataRowTile extends StatelessWidget {
  final TaskDataRow row;
  final double pad;
  final VoidCallback onTap;
  const _DataRowTile({required this.row, required this.pad, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final sum = row.summary;
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        curve: taskCurve,
        color: hovered || pressed ? c.hover : c.bg.withValues(alpha: 0),
        padding: EdgeInsets.fromLTRB(pad, 10, pad - 4, 10),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  child: Text(row.key,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: c.body, fontWeight: FontWeight.w600, color: c.text, fontFamily: monoFont, fontFamilyFallback: c.monoFallback)),
                ),
                const SizedBox(width: 8),
                Text(fmtDateTime(row.updatedAt), style: TextStyle(fontSize: c.small, color: c.text2)),
              ]),
              if (sum.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(sum, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small + 1, color: c.text2, height: 1.4)),
              ],
            ]),
          ),
          const SizedBox(width: 6),
          Icon(LIcons.chevronRight, size: 16, color: c.text2),
        ]),
      ),
    );
  }
}

// ---------------- 一行 ----------------

/// 新增或编辑一行：key（新增时填）+ 内容（JSON 对象）。保存、删除成功后返回 true。
class TaskDataRowEditor extends StatefulWidget {
  final TaskDataApi api;
  final String table;
  final TaskDataRow? row;
  const TaskDataRowEditor({super.key, required this.api, required this.table, this.row});

  @override
  State<TaskDataRowEditor> createState() => _TaskDataRowEditorState();
}

class _TaskDataRowEditorState extends State<TaskDataRowEditor> {
  late final _key = TextEditingController(text: widget.row?.key ?? '');
  late final _json = TextEditingController(text: const JsonEncoder.withIndent('  ').convert(widget.row?.data ?? const <String, dynamic>{}));
  bool _busy = false;
  String? _error;

  bool get _isNew => widget.row == null;

  @override
  void dispose() {
    _key.dispose();
    _json.dispose();
    super.dispose();
  }

  /// 解析内容：必须是 JSON 对象
  (Map<String, dynamic>?, String?) _parse() {
    final s = _json.text.trim();
    if (s.isEmpty) return (null, '请填写内容');
    try {
      final v = jsonDecode(s);
      if (v is! Map) return (null, '内容必须是 JSON 对象（以 { 开头）');
      return (v.cast<String, dynamic>(), null);
    } on FormatException catch (e) {
      return (null, 'JSON 格式不对：${e.message}');
    }
  }

  Future<void> _save() async {
    final key = _key.text.trim();
    final (data, err) = _parse();
    if (key.isEmpty) {
      setState(() => _error = '请填写 key');
      return;
    }
    if (data == null) {
      setState(() => _error = err);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.put(widget.table, key, data);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = errText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final ok = await confirmDialog(context, title: '删除这一行', message: '「${widget.row!.key}」会从「${widget.table}」里删除，无法恢复。', confirmLabel: '删除', danger: true);
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.api.deleteRows(widget.table, [widget.row!.key]);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = errText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final pad = c.desktop ? 20.0 : 12.0;
    return TaskPageFrame(
      title: _isNew ? '新增一行' : '编辑行',
      leading: [frameClose(context)],
      actions: [LButton.primary(_busy ? '保存中…' : '保存', loading: _busy, onPressed: _busy ? null : _save)],
      body: Padding(
        padding: EdgeInsets.fromLTRB(pad, 12, pad, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Field('Key', child: LTextField(controller: _key, enabled: _isNew, autofocus: _isNew, monospace: true, placeholder: '这一行的唯一标识')),
          const SizedBox(height: 14),
          Expanded(
            child: Field(
              '内容（JSON 对象）',
              child: Expanded(child: TaskExpandingField(controller: _json, mono: true)),
            ),
          ),
          TaskReveal(child: _error == null ? null : Padding(padding: const EdgeInsets.only(top: 10), child: ErrorBar(_error!))),
          if (!_isNew)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(children: [
                LButton('删除这一行', icon: LIcons.delete, kind: LButtonKind.danger, onPressed: _busy ? null : _delete),
                const Spacer(),
                Text('更新于 ${fmtDateTime(widget.row!.updatedAt)}', style: TextStyle(fontSize: c.small, color: c.text2)),
              ]),
            ),
        ]),
      ),
    );
  }
}
