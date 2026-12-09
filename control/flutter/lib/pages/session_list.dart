/// 会话列表（docs/ui.md 3.5）：置顶在前、按时间分组、状态标识；手机左滑 / 桌面右键：置顶、重命名、删除。
library;

import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../ui/widgets.dart';

class SessionList extends StatefulWidget {
  /// 当前选中的会话（宽屏高亮）
  final String? selectedId;
  final void Function(String id) onOpen;

  /// 侧边栏里（更紧凑，不带下拉刷新的额外留白）
  final bool inSidebar;

  /// 固定的「现在」（golden 测试用）
  final DateTime? now;

  const SessionList({super.key, this.selectedId, required this.onOpen, this.inSidebar = false, this.now});

  @override
  State<SessionList> createState() => _SessionListState();
}

class _SessionListState extends State<SessionList> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      final p = _scroll.position;
      final app = Scope.read<AppState>(context);
      if (p.pixels > p.maxScrollExtent - 300 && app.sessionsMore && !app.sessionsLoading) app.loadSessions(reset: false);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    if (!app.sessionsLoaded && app.sessionsLoading) return const LoadingView();
    if (app.sessions.isEmpty) {
      return RefreshIndicator(
        onRefresh: () => app.loadSessions(reset: true),
        child: ListView(children: const [SizedBox(height: 120), EmptyView(icon: LIcons.chat, title: '还没有会话')]),
      );
    }
    // 置顶的一组，其余按时间分组
    final items = <Widget>[];
    final pinned = app.sessions.where((s) => s.pinned).toList();
    if (pinned.isNotEmpty) {
      items.add(_GroupHeader('置顶', first: true));
      items.addAll(pinned.map(_row));
    }
    TimeGroup? g;
    for (final s in app.sessions.where((s) => !s.pinned)) {
      final ng = TimeGroup.of(s.updatedAt, now: widget.now);
      if (ng != g) {
        g = ng;
        items.add(_GroupHeader(ng.label, first: items.isEmpty));
      }
      items.add(_row(s));
    }
    if (app.sessionsMore) {
      items.add(const Padding(padding: EdgeInsets.all(12), child: Center(child: LSpinner())));
    }
    return RefreshIndicator(
      color: c.accent,
      backgroundColor: c.bg2,
      onRefresh: () => app.loadSessions(reset: true),
      child: ListView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.symmetric(horizontal: widget.inSidebar ? 8 : 0, vertical: 4),
        children: items,
      ),
    );
  }

  Widget _row(Session s) => SessionRow(
        key: ValueKey(s.id),
        s: s,
        selected: s.id == widget.selectedId,
        inSidebar: widget.inSidebar,
        now: widget.now,
        onTap: () => widget.onOpen(s.id),
      );
}

class _GroupHeader extends StatelessWidget {
  final String text;
  final bool first;
  const _GroupHeader(this.text, {this.first = false});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Padding(
      padding: EdgeInsets.fromLTRB(12, first ? 6 : 14, 12, 4),
      child: Text(text, style: TextStyle(fontSize: c.small, color: c.text2, fontWeight: FontWeight.w500)),
    );
  }
}

/// 会话的「置顶 / 重命名 / 删除」
Future<void> sessionAction(BuildContext context, Session s, String action) async {
  final app = Scope.read<AppState>(context);
  switch (action) {
    case 'pin':
      await app.togglePin(s);
    case 'rename':
      final t = await promptDialog(context, title: '重命名', initial: s.title, placeholder: '会话标题');
      if (t != null && t.isNotEmpty && t != s.title) await app.renameSession(s, t);
    case 'delete':
      final ok = await confirmDialog(context, title: '删除会话', message: '删除「${s.displayTitle}」以及其中的消息和附件，删除后不能恢复。', confirmLabel: '删除', danger: true);
      if (ok) await app.deleteSession(s);
  }
}

List<LMenuItem<String>> sessionMenuItems(Session s) => [
      LMenuItem('pin', s.pinned ? '取消置顶' : '置顶', icon: s.pinned ? LIcons.unpin : LIcons.pin),
      const LMenuItem('rename', '重命名', icon: LIcons.rename),
      const LMenuItem('delete', '删除', icon: LIcons.delete, danger: true),
    ];

class SessionRow extends StatelessWidget {
  final Session s;
  final bool selected;
  final bool inSidebar;
  final VoidCallback onTap;
  final DateTime? now;
  const SessionRow({super.key, required this.s, required this.onTap, this.selected = false, this.inSidebar = false, this.now});

  Future<void> _menu(BuildContext context, Offset pos) async {
    final a = await showLimonMenu<String>(context, pos, sessionMenuItems(s));
    if (a != null && context.mounted) await sessionAction(context, s, a);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final app = Scope.of<AppState>(context);
    final ws = [for (final id in s.workers) app.worker(id)?.name ?? 'Worker'];
    final row = Pressable(
      onTap: onTap,
      onSecondaryTap: (p) => _menu(context, p),
      onLongPress: isDesktopPlatform
          ? null
          : () {
              final box = context.findRenderObject() as RenderBox?;
              final p = box == null ? Offset.zero : box.localToGlobal(Offset(box.size.width / 2, box.size.height / 2));
              _menu(context, p);
            },
      builder: (context, hovered, pressed) => Container(
        margin: inSidebar ? const EdgeInsets.symmetric(vertical: 1) : EdgeInsets.zero,
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: c.desktop ? 7 : 10),
        decoration: BoxDecoration(
          color: selected ? (c.dark ? c.hover : const Color(0xFFE9EBEE)) : (hovered || pressed ? c.hover.withValues(alpha: 0.7) : Colors.transparent),
          borderRadius: BorderRadius.circular(inSidebar ? 8 : 0),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            if (s.agentId != null) ...[Icon(LIcons.bot, size: 14, color: c.text2), const SizedBox(width: 5)],
            if (s.fromTask) ...[Icon(LIcons.clock, size: 13, color: c.text2), const SizedBox(width: 5)],
            Expanded(
              child: Text(s.displayTitle,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body, color: c.text, fontWeight: selected ? FontWeight.w500 : FontWeight.w400)),
            ),
            const SizedBox(width: 8),
            _StatusMark(s),
            Text(fmtTime(s.updatedAt, now: now), style: TextStyle(fontSize: c.small, color: c.text2)),
          ]),
          if (ws.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Row(children: [
                for (final n in ws.take(2)) ...[
                  Icon(LIcons.laptop, size: 11, color: c.text2),
                  const SizedBox(width: 3),
                  ConstrainedBox(constraints: const BoxConstraints(maxWidth: 90), child: Text(n, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small - 1, color: c.text2))),
                  const SizedBox(width: 8),
                ],
                if (ws.length > 2) Text('+${ws.length - 2}', style: TextStyle(fontSize: c.small - 1, color: c.text2)),
              ]),
            ),
        ]),
      ),
    );
    if (isDesktopPlatform || inSidebar) return row;
    return SwipeActions(
      actions: [
        SwipeAction(s.pinned ? '取消置顶' : '置顶', s.pinned ? LIcons.unpin : LIcons.pin, c.text2, () => sessionAction(context, s, 'pin')),
        SwipeAction('重命名', LIcons.rename, const Color(0xFF3B82F6), () => sessionAction(context, s, 'rename')),
        SwipeAction('删除', LIcons.delete, c.danger, () => sessionAction(context, s, 'delete')),
      ],
      child: row,
    );
  }
}

class _StatusMark extends StatelessWidget {
  final Session s;
  const _StatusMark(this.s);

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final Widget? w = switch (s.status) {
      SessionStatus.running => LSpinner(size: 12, color: c.text2, stroke: 1.6),
      SessionStatus.waitingConfirm => StatusDot(c.warning),
      SessionStatus.error => StatusDot(c.danger),
      SessionStatus.idle => s.pinned ? Icon(LIcons.pin, size: 12, color: c.text2) : null,
    };
    if (w == null) return const SizedBox.shrink();
    return Padding(padding: const EdgeInsets.only(right: 6), child: w);
  }
}

/// 左滑露出的操作
class SwipeAction {
  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;
  const SwipeAction(this.label, this.icon, this.color, this.onTap);
}

/// 手机列表行左滑露出操作按钮
class SwipeActions extends StatefulWidget {
  final List<SwipeAction> actions;
  final Widget child;
  const SwipeActions({super.key, required this.actions, required this.child});

  @override
  State<SwipeActions> createState() => _SwipeActionsState();
}

class _SwipeActionsState extends State<SwipeActions> with SingleTickerProviderStateMixin {
  static const _w = 72.0;
  late final AnimationController _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 180));
  double get _max => _w * widget.actions.length;

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  void _close() => _a.animateTo(0);

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onHorizontalDragUpdate: (d) => _a.value = (_a.value - d.primaryDelta! / _max).clamp(0.0, 1.0),
      onHorizontalDragEnd: (d) {
        final v = d.primaryVelocity ?? 0;
        if (v < -300 || (v <= 300 && _a.value > 0.4)) {
          _a.animateTo(1);
        } else {
          _a.animateTo(0);
        }
      },
      child: AnimatedBuilder(
        animation: _a,
        builder: (context, child) => Stack(children: [
          if (_a.value > 0)
            Positioned.fill(
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                for (final a in widget.actions)
                  GestureDetector(
                    onTap: () {
                      _close();
                      a.onTap();
                    },
                    child: Container(
                      width: _w * _a.value,
                      color: a.color,
                      alignment: Alignment.center,
                      child: _a.value < 0.5
                          ? null
                          : Column(mainAxisSize: MainAxisSize.min, children: [
                              Icon(a.icon, size: 18, color: Colors.white),
                              const SizedBox(height: 3),
                              Text(a.label, maxLines: 1, style: const TextStyle(fontSize: 11, color: Colors.white)),
                            ]),
                    ),
                  ),
              ]),
            ),
          Transform.translate(
            offset: Offset(-_max * _a.value, 0),
            child: GestureDetector(
              onTap: _a.value > 0 ? _close : null,
              child: AbsorbPointer(absorbing: _a.value > 0, child: ColoredBox(color: context.lc.bg, child: child)),
            ),
          ),
        ]),
        child: widget.child,
      ),
    );
  }
}
