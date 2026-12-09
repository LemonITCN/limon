/// 输入区用的选择列表：worker 多选、模型（按供应商分组）、权限档位。
library;

import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../state/session_controller.dart';
import '../ui/widgets.dart';

/// 宽屏在按钮旁弹出，手机从底部弹出
Future<T?> _pick<T>(BuildContext context, {required String title, required WidgetBuilder builder, double width = 300}) {
  if (MediaQuery.sizeOf(context).width >= 600) {
    return showAnchored<T>(context, width: width, above: true, builder: builder);
  }
  return showLimonSheet<T>(context, title: title, builder: builder);
}

class _Header extends StatelessWidget {
  final String text;
  const _Header(this.text);

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
      child: Text(text, style: TextStyle(fontSize: c.small, color: c.text2, fontWeight: FontWeight.w500)),
    );
  }
}

class _Item extends StatelessWidget {
  final Widget? leading;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final bool selected;
  final VoidCallback onTap;
  const _Item({this.leading, required this.title, this.subtitle, this.trailing, this.selected = false, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => Container(
        margin: const EdgeInsets.symmetric(horizontal: 4),
        constraints: BoxConstraints(minHeight: c.desktop ? 32 : 46),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(color: hovered || pressed ? c.hover : Colors.transparent, borderRadius: BorderRadius.circular(6)),
        child: Row(children: [
          if (leading != null) ...[leading!, const SizedBox(width: 10)],
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body, color: c.text, fontWeight: selected ? FontWeight.w600 : FontWeight.w400)),
              if (subtitle != null) Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: c.text2)),
            ]),
          ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
        ]),
      ),
    );
  }
}

/// 「+ Worker」：多选（显示在线状态），选完即生效
Future<void> pickWorkers(BuildContext context, SessionController ctl) {
  return _pick<void>(context, title: '引用 Worker', builder: (ctx) {
    final app = Scope.of<AppState>(ctx);
    return ListenableBuilder(
      listenable: ctl,
      builder: (ctx, _) {
        final c = ctx.lc;
        if (app.workers.isEmpty) {
          return const Padding(padding: EdgeInsets.all(8), child: EmptyView(icon: LIcons.worker, title: '没有分配给你的 Worker'));
        }
        return ListView(shrinkWrap: true, padding: const EdgeInsets.symmetric(vertical: 4), children: [
          for (final w in app.workers)
            _Item(
              leading: Icon(LIcons.laptop, size: 17, color: w.online ? c.text : c.text2),
              title: w.name,
              subtitle: w.online ? '在线' : '离线',
              trailing: LCheck(ctl.workers.contains(w.id)),
              onTap: () => ctl.toggleWorker(w.id),
            ),
        ]);
      },
    );
  });
}

/// 模型选择：按供应商分组，带「看图」标记
Future<void> pickModel(BuildContext context, SessionController ctl) {
  return _pick<void>(context, title: '模型', width: 320, builder: (ctx) {
    final app = Scope.of<AppState>(ctx);
    final c = ctx.lc;
    final groups = <String, List<ModelInfo>>{};
    for (final m in app.chatModels) {
      groups.putIfAbsent(m.providerName.isEmpty ? m.providerId : m.providerName, () => []).add(m);
    }
    if (groups.isEmpty) {
      return const Padding(padding: EdgeInsets.all(8), child: EmptyView(icon: LIcons.cpu, title: '没有可用的模型，请联系管理员'));
    }
    return ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 6), children: [
      for (final g in groups.entries) ...[
        _Header(g.key),
        for (final m in g.value)
          _Item(
            title: m.displayName,
            selected: m.ref == ctl.model,
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              if (m.vision) VisionTag(color: c.text2),
              if (m.ref == ctl.model) ...[const SizedBox(width: 6), Icon(LIcons.check, size: 15, color: c.accent)],
            ]),
            onTap: () {
              ctl.setModel(m.ref);
              Navigator.pop(ctx);
            },
          ),
      ],
    ]);
  });
}

/// 「看图」标记
class VisionTag extends StatelessWidget {
  final Color color;
  const VisionTag({super.key, required this.color});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(4), border: Border.all(color: color.withValues(alpha: 0.5))),
        child: Text('看图', style: TextStyle(fontSize: 10.5, color: color)),
      );
}

/// 权限档位
Future<void> pickPermission(BuildContext context, SessionController ctl) {
  return _pick<void>(context, title: '权限档位', width: 240, builder: (ctx) {
    final c = ctx.lc;
    return ListView(shrinkWrap: true, padding: const EdgeInsets.symmetric(vertical: 4), children: [
      for (final p in Permission.values)
        _Item(
          leading: Icon(LIcons.permission(p.name), size: 16, color: c.text2),
          title: p.label,
          selected: p == ctl.permission,
          trailing: p == ctl.permission ? Icon(LIcons.check, size: 15, color: c.accent) : null,
          onTap: () {
            ctl.setPermission(p);
            Navigator.pop(ctx);
          },
        ),
    ]);
  });
}
