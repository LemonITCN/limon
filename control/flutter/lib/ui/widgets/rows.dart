import 'package:material_ui/material_ui.dart';

import '../icons.dart';
import '../theme.dart';
import 'buttons.dart';
import 'feedback.dart';

/// 分组卡片：标题 + 圆角卡片里一列行，行之间有分隔线。
class LGroup extends StatelessWidget {
  final String? title;
  final List<Widget> children;
  final Widget? footer;
  const LGroup({super.key, this.title, required this.children, this.footer});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) rows.add(Padding(padding: const EdgeInsets.only(left: 14), child: Divider(height: 1, color: c.divider)));
      rows.add(children[i]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      if (title != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
          child: Text(title!, style: TextStyle(fontSize: c.small, color: c.text2, fontWeight: FontWeight.w500)),
        ),
      Container(
        decoration: BoxDecoration(
          color: c.dark ? c.bg2 : c.bg,
          borderRadius: BorderRadius.circular(LimonRadius.card),
          border: Border.all(color: c.divider),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(mainAxisSize: MainAxisSize.min, children: rows),
      ),
      if (footer != null) Padding(padding: const EdgeInsets.fromLTRB(14, 6, 14, 0), child: footer!),
    ]);
  }
}

/// 列表行：图标、标题、副标题、右侧内容、可点击（右箭头）
class LRow extends StatelessWidget {
  final IconData? icon;
  final Color? iconColor;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final String? value;
  final VoidCallback? onTap;
  final bool chevron;
  final bool danger;
  final Widget? info;

  /// 图标画成彩色圆角方块（设置首页的入口行）
  final Color? tile;

  /// 右侧小红点（有新版本等）
  final bool dot;

  const LRow({super.key, this.icon, this.iconColor, required this.title, this.subtitle, this.trailing, this.value, this.onTap, this.chevron = false, this.danger = false, this.info, this.tile, this.dot = false});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final fg = danger ? c.danger : c.text;
    return Pressable(
      onTap: onTap,
      focusable: onTap != null,
      builder: (context, hovered, pressed) => Container(
        constraints: BoxConstraints(minHeight: c.rowHeight + 4),
        color: onTap != null && (hovered || pressed) ? c.hover : Colors.transparent,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Row(children: [
          if (icon != null && tile != null) ...[
            Container(
              width: c.desktop ? 24 : 30,
              height: c.desktop ? 24 : 30,
              decoration: BoxDecoration(color: tile, borderRadius: BorderRadius.circular(c.desktop ? 6 : 8)),
              child: Icon(icon, size: c.desktop ? 14 : 17, color: Colors.white),
            ),
            const SizedBox(width: 12),
          ] else if (icon != null) ...[Icon(icon, size: c.desktop ? 16 : 19, color: iconColor ?? (danger ? c.danger : c.text2)), const SizedBox(width: 12)],
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                Flexible(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body, color: fg))),
                if (info != null) ...[const SizedBox(width: 2), info!],
              ]),
              if (subtitle != null && subtitle!.isNotEmpty)
                Text(subtitle!, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small, color: c.text2)),
            ]),
          ),
          if (value != null) ...[
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 160),
              child: Text(value!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body - 0.5, color: c.text2)),
            ),
          ],
          if (dot) ...[const SizedBox(width: 8), Container(width: 8, height: 8, decoration: BoxDecoration(color: c.danger, shape: BoxShape.circle))],
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
          if (chevron) ...[const SizedBox(width: 4), Icon(LIcons.chevronRight, size: 16, color: c.text2)],
        ]),
      ),
    );
  }
}

/// 开关
class LSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;
  const LSwitch({super.key, required this.value, this.onChanged});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final w = c.desktop ? 34.0 : 44.0;
    final h = c.desktop ? 20.0 : 26.0;
    return Opacity(
      opacity: onChanged == null ? 0.45 : 1,
      child: Pressable(
        onTap: onChanged == null ? null : () => onChanged!(!value),
        builder: (context, hovered, pressed) => AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: w,
          height: h,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(color: value ? c.primary : c.divider, borderRadius: BorderRadius.circular(h / 2)),
          child: AnimatedAlign(
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: h - 4,
              height: h - 4,
              decoration: BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.2), blurRadius: 2, offset: const Offset(0, 1))],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 开关行
class LSwitchRow extends StatelessWidget {
  final IconData? icon;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? info;
  const LSwitchRow({super.key, this.icon, required this.title, this.subtitle, required this.value, this.onChanged, this.info});

  @override
  Widget build(BuildContext context) => LRow(
        icon: icon,
        title: title,
        subtitle: subtitle,
        info: info == null ? null : InfoTip(info!),
        onTap: onChanged == null ? null : () => onChanged!(!value),
        trailing: LSwitch(value: value, onChanged: onChanged),
      );
}

/// 分段选择（外观：跟随系统 / 浅色 / 深色）
class LSegmented<T> extends StatelessWidget {
  final List<(T, String, IconData?)> items;
  final T value;
  final ValueChanged<T> onChanged;
  const LSegmented({super.key, required this.items, required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: c.dark ? c.bg : c.bg2, borderRadius: BorderRadius.circular(LimonRadius.control), border: Border.all(color: c.divider)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (final it in items)
          Pressable(
            onTap: () => onChanged(it.$1),
            builder: (context, hovered, pressed) {
              final sel = it.$1 == value;
              return AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                height: c.desktop ? 26 : 32,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: sel ? (c.dark ? c.hover : c.bg) : (hovered ? c.hover.withValues(alpha: 0.6) : Colors.transparent),
                  borderRadius: BorderRadius.circular(8),
                  boxShadow: sel && !c.dark ? [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 3, offset: const Offset(0, 1))] : null,
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (it.$3 != null) ...[Icon(it.$3, size: 14, color: sel ? c.text : c.text2), const SizedBox(width: 5)],
                  Text(it.$2, style: TextStyle(fontSize: c.small + 1, color: sel ? c.text : c.text2, fontWeight: sel ? FontWeight.w600 : FontWeight.w400)),
                ]),
              );
            },
          ),
      ]),
    );
  }
}

/// 勾选框（多选列表）
class LCheck extends StatelessWidget {
  final bool value;
  const LCheck(this.value, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Container(
      width: 18,
      height: 18,
      decoration: BoxDecoration(
        color: value ? c.primary : Colors.transparent,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: value ? c.primary : c.text2.withValues(alpha: 0.6), width: 1.5),
      ),
      child: value ? Icon(LIcons.check, size: 13, color: c.onPrimary) : null,
    );
  }
}
