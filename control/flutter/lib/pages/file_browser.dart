/// 浏览 Worker 上的文件（docs/ui.md 3.5「引用电脑上的文件」）：选电脑 → 驱动器 → 进目录，面包屑，多选，「选择当前文件夹」。
/// 返回 FileRef 列表，交给输入框的引用（会话页「+」菜单接入）。
library;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../ui/widgets.dart';
import 'kit.dart';

/// 打开文件浏览器；[preferred] 是会话已引用的 worker（排在前面、默认选第一台）
Future<List<FileRef>?> openWorkerFileBrowser(BuildContext context, {List<String> preferred = const []}) =>
    openEditor<List<FileRef>>(context, (_) => WorkerFileBrowser(preferred: preferred), width: 720);

/// 路径拆成面包屑：(显示名, 完整路径)。同时认 / 和 \（Windows）。
List<(String, String)> breadcrumbOf(String path) {
  if (path.isEmpty) return const [];
  final win = path.contains('\\') || RegExp(r'^[A-Za-z]:').hasMatch(path);
  final sep = win ? '\\' : '/';
  final parts = path.split(RegExp(r'[\\/]')).where((e) => e.isNotEmpty).toList();
  final out = <(String, String)>[];
  var acc = '';
  if (!win) {
    out.add(('/', '/'));
  }
  for (var i = 0; i < parts.length; i++) {
    if (win && i == 0) {
      acc = '${parts[0]}$sep';
    } else {
      acc = acc.endsWith(sep) ? '$acc${parts[i]}' : '$acc$sep${parts[i]}';
    }
    out.add((parts[i], acc));
  }
  return out;
}

class WorkerFileBrowser extends StatefulWidget {
  final List<String> preferred;

  /// 测试用：直接给当前电脑与目录内容，不联网
  final String? initialWorker;
  final FsListing? initialListing;
  const WorkerFileBrowser({super.key, this.preferred = const [], this.initialWorker, this.initialListing});

  @override
  State<WorkerFileBrowser> createState() => _WorkerFileBrowserState();
}

class _WorkerFileBrowserState extends State<WorkerFileBrowser> {
  String? _worker;
  FsListing? _listing;
  bool _loading = false;
  String? _error;
  final Set<String> _selected = {};
  final Map<String, bool> _isDir = {};

  AppState get app => Scope.read<AppState>(context);

  List<WorkerInfo> get _workers {
    final online = app.workers.where((w) => w.online).toList();
    online.sort((a, b) {
      final ia = widget.preferred.indexOf(a.id), ib = widget.preferred.indexOf(b.id);
      return (ia < 0 ? 999 : ia).compareTo(ib < 0 ? 999 : ib);
    });
    return online;
  }

  @override
  void initState() {
    super.initState();
    if (widget.initialListing != null) {
      _worker = widget.initialWorker;
      _listing = widget.initialListing;
    } else {
      final ws = _workers;
      if (ws.isNotEmpty) _open(ws.first.id, '');
    }
  }

  Future<void> _open(String worker, String path) async {
    setState(() {
      if (worker != _worker) _selected.clear();
      _worker = worker;
      _loading = true;
      _error = null;
    });
    try {
      final r = FsListing.fromJson(jMap(await app.client!.get('/api/workers/$worker/fs?path=${Uri.encodeQueryComponent(path)}')));
      if (!mounted || _worker != worker) return;
      setState(() => _listing = r);
    } catch (e) {
      if (mounted) setState(() => _error = errText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _done(List<FileRef> refs) => Navigator.pop(context, refs);

  void _toggle(FsEntry e) => setState(() {
        if (!_selected.remove(e.path)) {
          _selected.add(e.path);
          _isDir[e.path] = e.isDir;
        }
      });

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    final ws = _workers;
    final l = _listing;
    final w = _worker;
    final path = l?.path ?? '';
    final crumbs = breadcrumbOf(path);
    final entries = [...?l?.entries]..sort((a, b) => a.isDir != b.isDir ? (a.isDir ? -1 : 1) : a.name.toLowerCase().compareTo(b.name.toLowerCase()));

    final top = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (ws.length > 1)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Flow0([
            for (final x in ws) ToggleChip(x.name, icon: osIcon(x.os), selected: x.id == w, onTap: () => _open(x.id, '')),
          ]),
        ),
      if (w != null)
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            _Crumb(label: '此电脑', icon: LIcons.laptop, onTap: () => _open(w, '')),
            for (final cr in crumbs) ...[
              Icon(LIcons.chevronRight, size: 13, color: c.text2),
              _Crumb(label: cr.$1, onTap: () => _open(w, cr.$2)),
            ],
            const SizedBox(width: 12),
            if ((l?.home ?? '').isNotEmpty) LChipButton(label: '主目录', icon: LucideIcons.house, trailingChevron: false, onTap: () => _open(w, l!.home)),
          ]),
        ),
    ]);

    Widget list;
    if (app.workers.where((x) => x.online).isEmpty) {
      list = const EmptyView(icon: LIcons.laptop, title: '没有在线的 Worker');
    } else if (_loading && l == null) {
      list = const LoadingView();
    } else if (_error != null) {
      list = Center(child: ErrorBar(_error!));
    } else {
      list = ListView(children: [
        if (l?.parent != null)
          LRow(icon: LucideIcons.cornerLeftUp, title: '上一级', onTap: () => _open(w!, l!.parent!)),
        if (entries.isEmpty) const MutedRow('空文件夹'),
        for (final e in entries)
          LRow(
            icon: e.isDrive ? LucideIcons.hardDrive : (e.isDir ? LIcons.folder : LIcons.file),
            title: e.name.isEmpty ? e.path : e.name,
            subtitle: e.isDrive ? null : [if (!e.isDir) fmtSize(e.size), if (e.modified > 0) fmtDateTime(e.modified)].join(' · '),
            trailing: e.isDrive
                ? null
                : Pressable(
                    onTap: () => _toggle(e),
                    builder: (context, hovered, pressed) => Padding(padding: const EdgeInsets.all(6), child: LCheck(_selected.contains(e.path))),
                  ),
            chevron: e.isDrive,
            onTap: () => e.isDir || e.isDrive ? _open(w!, e.path) : _toggle(e),
          ),
        if (l?.truncated ?? false) const MutedRow('文件太多，只列出了前一部分'),
      ]);
    }

    final n = _selected.length;
    final bottom = Row(children: [
      if (path.isNotEmpty && w != null)
        LButton('选择当前文件夹', icon: LIcons.folder, onPressed: () => _done([FileRef(workerId: w, path: path, isDir: true)])),
      const Spacer(),
      LButton.primary(n == 0 ? '引用' : '引用 $n 项',
          onPressed: n == 0 || w == null ? null : () => _done([for (final p in _selected) FileRef(workerId: w, path: p, isDir: _isDir[p] ?? false)])),
    ]);

    return Column(children: [
      LTopBar(
        titleText: '引用电脑上的文件',
        leading: [LButton('取消', kind: LButtonKind.ghost, onPressed: () => Navigator.maybePop(context))],
        divider: true,
      ),
      Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 8), child: top),
      Expanded(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: list)),
      Container(
        decoration: BoxDecoration(border: Border(top: BorderSide(color: c.divider))),
        padding: EdgeInsets.fromLTRB(16, 10, 16, 10 + MediaQuery.paddingOf(context).bottom),
        child: bottom,
      ),
    ]);
  }
}

class _Crumb extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback onTap;
  const _Crumb({required this.label, this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        decoration: BoxDecoration(color: hovered || pressed ? c.hover : Colors.transparent, borderRadius: BorderRadius.circular(6)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 14, color: c.text2), const SizedBox(width: 4)],
          Text(label, style: TextStyle(fontSize: c.small + 1, color: c.text)),
        ]),
      ),
    );
  }
}
