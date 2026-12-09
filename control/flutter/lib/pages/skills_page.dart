/// Skills（docs/ui.md 6.3）：列表分「系统」「我的」，启用开关；新建 / 编辑（Markdown 正文带预览）、附件上传下载删除、导入 zip、导出。
library;

import 'package:limon_markdown/limon_markdown.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../ui/widgets.dart';
import 'kit.dart';

class SkillsView extends StatefulWidget {
  /// 测试用：直接给列表，不联网
  final List<Skill>? initial;
  const SkillsView({super.key, this.initial});

  @override
  State<SkillsView> createState() => _SkillsViewState();
}

class _SkillsViewState extends State<SkillsView> {
  late List<Skill> _list = widget.initial ?? [];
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
      final raw = await c.get('/api/skills');
      _list = raw is List ? [for (final e in raw) if (e is Map) Skill.fromJson(e.cast<String, dynamic>())] : [];
    } catch (e) {
      app.showToast(errText(e));
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _setEnabled(Skill s, bool on) async {
    try {
      await app.client!.put('/api/skills/${s.id}/enabled', {'enabled': on});
      await _load();
    } catch (e) {
      app.showToast(errText(e));
    }
  }

  Future<void> _edit(Skill? s) async {
    await openEditor<void>(context, (_) => SkillEditView(skill: s, onChange: _load), width: 720);
  }

  Future<void> _import() async {
    final files = await pickFiles(extensions: const ['zip'], multiple: false);
    if (files.isEmpty) return;
    try {
      await app.client!.requestBytes('POST', '/api/skills/import', files.first.$2, contentType: 'application/zip');
      app.showToast('已导入');
      await _load();
    } catch (e) {
      app.showToast(errText(e));
    }
  }

  Widget _row(BuildContext context, Skill s) {
    final c = context.lc;
    return Pressable(
      onTap: () => _edit(s),
      builder: (context, hovered, pressed) => Container(
        color: hovered || pressed ? c.hover : Colors.transparent,
        padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text(s.displayName, style: TextStyle(fontSize: c.body, fontWeight: FontWeight.w500, color: c.text)),
                Text('/${s.name}', style: TextStyle(fontSize: c.small, color: c.text2, fontFamily: monoFont, fontFamilyFallback: c.monoFallback)),
                if (s.files.isNotEmpty)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(LIcons.attach, size: 11, color: c.text2),
                    const SizedBox(width: 2),
                    Text('${s.files.length}', style: TextStyle(fontSize: c.small, color: c.text2)),
                  ]),
              ]),
              if (s.description.isNotEmpty) Text(s.description, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: c.text2)),
            ]),
          ),
          const SizedBox(width: 10),
          LSwitch(value: s.enabled, onChanged: (v) => _setEnabled(s, v)),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final sys = _list.where((s) => s.isSystem).toList();
    final mine = _list.where((s) => !s.isSystem).toList();
    return SubPage(
      title: 'Skills',
      onRefresh: _load,
      children: [
        if (sys.isNotEmpty) LGroup(title: '系统', children: [for (final s in sys) _row(context, s)]),
        TitledGroup(
          title: '我的',
          actions: [
            GroupAction(LucideIcons.upload, '导入', onTap: _import),
            GroupAction(LIcons.plus, '新建', onTap: () => _edit(null)),
          ],
          footer: Row(children: [
            Flexible(child: Text('在消息开头写 /名字 直接调用', style: TextStyle(fontSize: c.small, color: c.text2))),
            const InfoTip('模型会按描述自己判断要不要用某个 Skill；在消息开头写 /名字 则直接把它的说明交给模型。导入支持 Claude Code 格式的 zip（含 SKILL.md）。', size: 14),
          ]),
          children: [
            if (mine.isEmpty) MutedRow(_loading ? '正在加载…' : '还没有自己的 Skill'),
            for (final s in mine) _row(context, s),
          ],
        ),
      ],
    );
  }
}

/// Markdown 预览的样式（跟随主题）
LimonMarkdownStyle previewMarkdownStyle(BuildContext context) {
  final c = context.lc;
  final base = Theme.of(context).textTheme.bodyMedium;
  return c.dark
      ? LimonMarkdownStyle.dark(fontSize: c.body, fontFamily: base?.fontFamily, fontFamilyFallback: base?.fontFamilyFallback, monoFontFamily: monoFont, monoFontFamilyFallback: c.monoFallback)
      : LimonMarkdownStyle.light(fontSize: c.body, fontFamily: base?.fontFamily, fontFamilyFallback: base?.fontFamilyFallback, monoFontFamily: monoFont, monoFontFamilyFallback: c.monoFallback);
}

class SkillEditView extends StatefulWidget {
  final Skill? skill;
  final Future<void> Function()? onChange;

  /// 一开始显示预览（测试用）
  final bool preview;
  const SkillEditView({super.key, this.skill, this.onChange, this.preview = false});

  @override
  State<SkillEditView> createState() => _SkillEditViewState();
}

class _SkillEditViewState extends State<SkillEditView> {
  late String? _id = widget.skill?.id;
  late final _name = TextEditingController(text: widget.skill?.name ?? '');
  late final _title = TextEditingController(text: widget.skill?.title ?? '');
  late final _desc = TextEditingController(text: widget.skill?.description ?? '');
  late final _body = TextEditingController(text: widget.skill?.body ?? '');
  late List<SkillFile> _files = widget.skill?.files ?? [];
  late bool _preview = widget.preview;
  bool _busy = false;
  String? _error;

  AppState get app => Scope.read<AppState>(context);
  bool get editable => widget.skill?.editable ?? true;

  @override
  void initState() {
    super.initState();
    if (_id != null && app.client != null) _reload();
  }

  @override
  void dispose() {
    for (final t in [_name, _title, _desc, _body]) {
      t.dispose();
    }
    super.dispose();
  }

  Future<void> _reload() async {
    try {
      final s = Skill.fromJson(jMap(await app.client!.get('/api/skills/$_id')));
      if (!mounted) return;
      setState(() {
        if (s.body.isNotEmpty) _body.text = s.body;
        _files = s.files;
      });
    } catch (_) {}
  }

  Future<void> _save() async {
    final n = _name.text.trim();
    if (!Skill.validName(n)) {
      setState(() => _error = '名字只能用小写字母、数字和 -');
      return;
    }
    final input = {'name': n, 'title': _title.text.trim(), 'description': _desc.text.trim(), 'body': _body.text, 'all_users': true, 'users': <String>[]};
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final c = app.client!;
      if (_id != null) {
        await c.put('/api/skills/$_id', input);
        await widget.onChange?.call();
        if (mounted) Navigator.pop(context);
      } else {
        final s = Skill.fromJson(jMap(await c.post('/api/skills', input)));
        _id = s.id;
        await widget.onChange?.call();
        app.showToast('已保存，可以上传附件');
      }
    } catch (e) {
      if (mounted) setState(() => _error = errText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _upload() async {
    final files = await pickFiles();
    for (final f in files) {
      try {
        await app.client!.requestBytes('PUT', '/api/skills/$_id/files/${encodePath(f.$1)}', f.$2);
      } catch (e) {
        if (mounted) setState(() => _error = errText(e));
      }
    }
    await _reload();
  }

  Future<void> _download(SkillFile f) async {
    try {
      final d = await app.client!.download('/api/skills/$_id/files/${encodePath(f.path)}');
      if (mounted) await saveBytes(context, d, f.path.split('/').last);
    } catch (e) {
      setState(() => _error = errText(e));
    }
  }

  Future<void> _deleteFile(SkillFile f) async {
    final ok = await confirmDialog(context, title: '删除附件', message: '删除「${f.path}」？', confirmLabel: '删除', danger: true);
    if (!ok) return;
    try {
      await app.client!.delete('/api/skills/$_id/files/${encodePath(f.path)}');
      await _reload();
    } catch (e) {
      setState(() => _error = errText(e));
    }
  }

  Future<void> _export() async {
    try {
      final d = await app.client!.download('/api/skills/$_id/export');
      if (mounted) await saveBytes(context, d, '${_name.text.trim()}.zip');
    } catch (e) {
      setState(() => _error = errText(e));
    }
  }

  Future<void> _delete() async {
    final ok = await confirmDialog(context, title: '删除 Skill', message: '附件会一起删除。', confirmLabel: '删除', danger: true);
    if (!ok) return;
    try {
      await app.client!.delete('/api/skills/$_id');
      await widget.onChange?.call();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      setState(() => _error = errText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final id = _id;
    return EditorFrame(
      title: widget.skill == null ? (id == null ? '新建 Skill' : '编辑 Skill') : (editable ? '编辑 Skill' : 'Skill'),
      cancelLabel: editable ? '取消' : '关闭',
      saving: _busy,
      onSave: editable ? _save : null,
      maxWidth: 720,
      children: [
        Field('名字', info: '小写字母、数字和 -，也是 /名字 的调用名。', child: LTextField(controller: _name, placeholder: '例如 weekly-report', monospace: true, enabled: editable)),
        Field('显示名', child: LTextField(controller: _title, placeholder: '显示名', enabled: editable)),
        Field('描述', info: '写清做什么、什么时候用，模型靠它判断要不要用。', child: LTextField(controller: _desc, placeholder: '写清做什么、什么时候用', minLines: 2, maxLines: 4, enabled: editable)),
        Field('正文（Markdown）',
            trailing: LSegmented<bool>(items: const [(false, '编辑', null), (true, '预览', null)], value: _preview, onChanged: (v) => setState(() => _preview = v)),
            child: _preview
                ? Container(
                    constraints: const BoxConstraints(minHeight: 220),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: c.bg2, borderRadius: BorderRadius.circular(LimonRadius.control), border: Border.all(color: c.divider)),
                    child: _body.text.trim().isEmpty
                        ? Text('没有内容', style: TextStyle(fontSize: c.body, color: c.text2))
                        : SelectionArea(child: LimonMarkdown(text: _body.text, style: previewMarkdownStyle(context))),
                  )
                : BigEditor(controller: _body, mono: true, minLines: 12, enabled: editable)),
        TitledGroup(
          title: '附件',
          actions: [if (id != null && editable) GroupAction(LucideIcons.upload, '上传', onTap: _upload)],
          children: [
            if (id == null)
              const MutedRow('保存后可以上传附件')
            else if (_files.isEmpty)
              const MutedRow('没有附件'),
            for (final f in _files)
              LRow(
                icon: LIcons.file,
                title: f.path,
                subtitle: fmtSize(f.size),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  LIconButton(LucideIcons.download, tooltip: '下载', onPressed: () => _download(f)),
                  if (editable) LIconButton(LIcons.delete, tooltip: '删除', onPressed: () => _deleteFile(f)),
                ]),
              ),
          ],
        ),
        if (_error != null) ErrorBar(_error!),
        if (id != null)
          Wrap(spacing: 10, runSpacing: 8, children: [
            LButton('导出 zip', icon: LucideIcons.download, onPressed: _export),
            if (editable) LButton('删除', icon: LIcons.delete, kind: LButtonKind.danger, onPressed: _delete),
          ]),
      ],
    );
  }
}
