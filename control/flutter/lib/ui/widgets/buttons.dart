import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../icons.dart';
import '../theme.dart';
import 'feedback.dart';

/// 可点击区域的基础：悬停底色、按下变暗、鼠标手形、键盘回车 / 空格触发。
class Pressable extends StatefulWidget {
  final Widget Function(BuildContext context, bool hovered, bool pressed) builder;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final void Function(Offset globalPosition)? onSecondaryTap;
  final String? tooltip;
  final bool focusable;
  final String? semanticLabel;

  const Pressable({super.key, required this.builder, this.onTap, this.onLongPress, this.onSecondaryTap, this.tooltip, this.focusable = true, this.semanticLabel});

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _hover = false;
  bool _down = false;
  bool _focus = false;

  bool get _enabled => widget.onTap != null || widget.onLongPress != null || widget.onSecondaryTap != null;

  @override
  Widget build(BuildContext context) {
    Widget child = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      onSecondaryTapUp: widget.onSecondaryTap == null ? null : (d) => widget.onSecondaryTap!(d.globalPosition),
      onTapDown: widget.onTap == null ? null : (_) => setState(() => _down = true),
      onTapUp: widget.onTap == null ? null : (_) => setState(() => _down = false),
      onTapCancel: widget.onTap == null ? null : () => setState(() => _down = false),
      child: widget.builder(context, (_hover || _focus) && _enabled, _down),
    );
    child = FocusableActionDetector(
      enabled: _enabled && widget.focusable,
      mouseCursor: widget.onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
      onShowHoverHighlight: (v) => setState(() => _hover = v),
      onShowFocusHighlight: (v) => setState(() => _focus = v),
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      },
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
          widget.onTap?.call();
          return null;
        }),
      },
      child: child,
    );
    if (widget.semanticLabel != null) {
      child = Semantics(button: true, label: widget.semanticLabel, child: child);
    }
    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      child = Tooltip(message: widget.tooltip!, child: child);
    }
    return child;
  }
}

enum LButtonKind { primary, secondary, danger, ghost }

/// 文字按钮（主按钮柠檬黄底，次按钮次级背景，危险红字，幽灵无底）。
class LButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final LButtonKind kind;
  final IconData? icon;
  final bool loading;
  final bool expand;

  /// 大号（登录页等主要操作）
  final bool large;

  const LButton(this.label, {super.key, this.onPressed, this.kind = LButtonKind.secondary, this.icon, this.loading = false, this.expand = false, this.large = false});

  const LButton.primary(this.label, {super.key, this.onPressed, this.icon, this.loading = false, this.expand = false, this.large = false}) : kind = LButtonKind.primary;

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final enabled = onPressed != null && !loading;
    final (Color bg, Color fg, Color hoverBg) = switch (kind) {
      LButtonKind.primary => (c.primary, c.onPrimary, Color.alphaBlend(Colors.black.withValues(alpha: 0.06), c.primary)),
      LButtonKind.secondary => (c.bg2, c.text, c.hover),
      LButtonKind.danger => (c.danger.withValues(alpha: 0.1), c.danger, c.danger.withValues(alpha: 0.16)),
      LButtonKind.ghost => (Colors.transparent, c.text, c.hover),
    };
    final h = large ? (c.desktop ? 38.0 : 48.0) : c.controlHeight;
    return Opacity(
      opacity: enabled || loading ? 1 : 0.45,
      child: Pressable(
        onTap: enabled ? onPressed : null,
        builder: (context, hovered, pressed) => AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          height: h,
          padding: EdgeInsets.symmetric(horizontal: large ? 20 : 14),
          decoration: BoxDecoration(
            color: pressed ? Color.alphaBlend(Colors.black.withValues(alpha: 0.08), hoverBg) : (hovered ? hoverBg : bg),
            borderRadius: BorderRadius.circular(LimonRadius.control),
            border: kind == LButtonKind.secondary ? Border.all(color: c.divider) : null,
          ),
          child: Row(
            mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (loading) ...[
                LSpinner(size: 16, color: fg),
                const SizedBox(width: 8),
              ] else if (icon != null) ...[
                Icon(icon, size: c.desktop ? 15 : 17, color: fg),
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: fg, fontSize: large ? c.body + 1 : c.body, fontWeight: kind == LButtonKind.primary ? FontWeight.w600 : FontWeight.w500)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 图标按钮（工具栏、顶栏）
class LIconButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final double? size;
  final Color? color;
  final bool selected;

  /// 点击区域边长
  final double? box;
  final void Function(Offset globalPosition)? onSecondaryTap;

  const LIconButton(this.icon, {super.key, this.onPressed, this.tooltip, this.size, this.color, this.selected = false, this.box, this.onSecondaryTap});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final b = box ?? (c.desktop ? 30.0 : 40.0);
    final s = size ?? (c.desktop ? 17.0 : 20.0);
    return Opacity(
      opacity: onPressed == null ? 0.4 : 1,
      child: Pressable(
        onTap: onPressed,
        tooltip: tooltip,
        semanticLabel: tooltip,
        onSecondaryTap: onSecondaryTap,
        builder: (context, hovered, pressed) => Container(
          width: b,
          height: b,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? c.hover : (pressed ? c.hover : (hovered ? c.hover.withValues(alpha: 0.8) : Colors.transparent)),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, size: s, color: color ?? (selected ? c.text : c.text2)),
        ),
      ),
    );
  }
}

/// 链接样式的文字按钮（「使用恢复码」「改用验证码」）
class LLink extends StatelessWidget {
  final String text;
  final VoidCallback? onTap;
  final Color? color;
  const LLink(this.text, {super.key, this.onTap, this.color});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Text(text,
            style: TextStyle(
              color: color ?? c.accent,
              fontSize: c.body,
              decoration: hovered ? TextDecoration.underline : TextDecoration.none,
              decorationColor: color ?? c.accent,
            )),
      ),
    );
  }
}

/// 胶囊小按钮（输入区下方的模型、档位选择）
class LChipButton extends StatelessWidget {
  final IconData? icon;
  final String label;
  final VoidCallback? onTap;
  final bool trailingChevron;
  final Color? color;
  final String? tooltip;

  const LChipButton({super.key, this.icon, required this.label, this.onTap, this.trailingChevron = true, this.color, this.tooltip});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final fg = color ?? c.text2;
    return Pressable(
      onTap: onTap,
      tooltip: tooltip,
      builder: (context, hovered, pressed) => Container(
        height: c.desktop ? 26 : 30,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(color: hovered || pressed ? c.hover : Colors.transparent, borderRadius: BorderRadius.circular(8)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 14, color: fg), const SizedBox(width: 5)],
          Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.small + 1, color: fg))),
          if (trailingChevron) ...[const SizedBox(width: 3), Icon(LIcons.chevronDown, size: 13, color: fg)],
        ]),
      ),
    );
  }
}
