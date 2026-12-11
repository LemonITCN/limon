/// 通知（docs/ui.md 3.8）：图标（按种类）、标题、正文、时间；未读加粗 + 左侧主色竖条；点进入对应会话并标为已读；「全部已读」。
library;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../ui/adaptive_shell.dart';
import '../ui/widgets.dart';
import 'kit.dart';

class NotificationsPage extends StatelessWidget {
  const NotificationsPage({super.key});

  @override
  Widget build(BuildContext context) => SubNavigator(root: (_) => const NotificationListView());
}

class NotificationListView extends StatefulWidget {
  /// 测试用：直接给列表，不联网
  final List<LimonNotification>? initial;
  const NotificationListView({super.key, this.initial});

  @override
  State<NotificationListView> createState() => _NotificationListViewState();
}

class _NotificationListViewState extends State<NotificationListView> {
  late List<LimonNotification> _items = widget.initial ?? [];
  late bool _loading = widget.initial == null;
  bool _more = false;
  late AppState _app;
  int _seenUnread = 0;

  @override
  void initState() {
    super.initState();
    _app = Scope.read<AppState>(context);
    _seenUnread = _app.unread;
    _app.addListener(_onApp);
    if (widget.initial == null) _load(reset: true);
  }

  @override
  void dispose() {
    _app.removeListener(_onApp);
    super.dispose();
  }

  /// 收到新通知（未读数变多）时重新取
  void _onApp() {
    if (_app.unread > _seenUnread && !_loading && widget.initial == null) _load(reset: true);
    _seenUnread = _app.unread;
  }

  Future<void> _load({required bool reset}) async {
    final c = _app.client;
    if (c == null) return;
    setState(() => _loading = true);
    try {
      var p = '/api/notifications?limit=50';
      if (!reset && _items.isNotEmpty) p += '&before=${_items.last.createdAt}';
      final l = NotificationList.fromJson(jMap(await c.get(p)));
      if (reset) {
        _items = l.items;
      } else {
        final ids = _items.map((e) => e.id).toSet();
        _items = [..._items, ...l.items.where((e) => !ids.contains(e.id))];
      }
      _more = l.items.length >= 50;
      _seenUnread = l.unread;
      _app.setUnread(l.unread);
    } catch (e) {
      _app.showToast(errText(e));
    }
    if (mounted) setState(() => _loading = false);
  }

  void _open(LimonNotification n) {
    if (!n.read) {
      final i = _items.indexWhere((e) => e.id == n.id);
      if (i >= 0) setState(() => _items[i] = _read(n));
      _seenUnread = _app.unread - 1;
      _app.setUnread(_app.unread - 1);
      _app.client?.post('/api/notifications/read', {
        'ids': [n.id],
      }).then((_) {}, onError: (_) {});
    }
    final sid = n.sessionId;
    if (sid != null) openSessionUi(context, sid);
  }

  Future<void> _readAll() async {
    try {
      await _app.client?.post('/api/notifications/read', {'all': true});
      setState(() => _items = [for (final n in _items) _read(n)]);
      _seenUnread = 0;
      _app.setUnread(0);
    } catch (e) {
      _app.showToast(errText(e));
    }
  }

  static LimonNotification _read(LimonNotification n) =>
      LimonNotification(id: n.id, kind: n.kind, title: n.title, body: n.body, sessionId: n.sessionId, taskId: n.taskId, read: true, createdAt: n.createdAt);

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    final anyUnread = app.unread > 0 || _items.any((n) => !n.read);
    return SubPage(
      title: '通知',
      actions: [
        LButton('全部已读', kind: LButtonKind.ghost, icon: LucideIcons.checkCheck, onPressed: anyUnread ? _readAll : null),
      ],
      body: _items.isEmpty
          ? (_loading ? const LoadingView() : const EmptyView(icon: LIcons.bell, title: '没有通知'))
          : RefreshIndicator(
              onRefresh: () => _load(reset: true),
              color: c.accent,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: _items.length + (_more ? 1 : 0),
                separatorBuilder: (_, _) => Padding(padding: const EdgeInsets.only(left: 48), child: Divider(height: 1, color: c.divider)),
                itemBuilder: (ctx, i) {
                  if (i >= _items.length) {
                    if (!_loading) WidgetsBinding.instance.addPostFrameCallback((_) => _load(reset: false));
                    return const Padding(padding: EdgeInsets.all(14), child: Center(child: LSpinner()));
                  }
                  final n = _items[i];
                  return NotificationRow(n: n, onTap: () => _open(n));
                },
              ),
            ),
    );
  }
}

class NotificationRow extends StatelessWidget {
  final LimonNotification n;
  final VoidCallback onTap;
  const NotificationRow({super.key, required this.n, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final (IconData icon, Color color) = switch (n.kind) {
      'task_done' => (LucideIcons.circleCheck, c.success),
      'task_failed' => (LucideIcons.circleX, c.danger),
      'confirm' => (LIcons.shield, c.warning),
      'session_error' => (LIcons.alert, c.danger),
      _ => (LIcons.bell, c.text2),
    };
    // 标题与正文可能是 Markdown（任务结果摘要），列表里只显示纯文本
    final title = stripMarkdown(n.title).replaceAll('\n', ' ');
    final body = stripMarkdown(n.body);
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOutCubic,
        color: hovered || pressed ? c.hover : c.bg.withValues(alpha: 0),
        child: IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            AnimatedContainer(duration: const Duration(milliseconds: 200), curve: Curves.easeOutCubic, width: 3, color: n.read ? c.primary.withValues(alpha: 0) : c.primary),
            const SizedBox(width: 13),
            Padding(padding: const EdgeInsets.only(top: 12), child: Align(alignment: Alignment.topCenter, child: Icon(icon, size: 18, color: color))),
            const SizedBox(width: 12),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(0, 10, 16, 10),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(
                      child: Text(title,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body, color: c.text, fontWeight: n.read ? FontWeight.w400 : FontWeight.w600)),
                    ),
                    const SizedBox(width: 8),
                    Text(fmtTime(n.createdAt), style: TextStyle(fontSize: c.small, color: c.text2)),
                  ]),
                  if (body.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(body, maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small + 1, color: c.text2, height: 1.4)),
                  ],
                ]),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
