import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'buttons.dart';
import 'feedback.dart';
import 'inputs.dart';

/// 对话框外壳（整个窗口范围的遮罩，内容居中）
class LDialog extends StatelessWidget {
  final String title;
  final Widget? content;
  final List<Widget> actions;
  final double width;
  const LDialog({super.key, required this.title, this.content, this.actions = const [], this.width = 380});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Dialog(
      backgroundColor: c.dark ? c.bg2 : c.bg,
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(title, style: TextStyle(fontSize: c.title, fontWeight: FontWeight.w600, color: c.text)),
            // 内容可滚动：键盘弹出后可用高度变小，长内容（带输入框的表单）在标题和按钮之间滚动，不会溢出
            if (content != null) ...[
              const SizedBox(height: 10),
              Flexible(child: SingleChildScrollView(child: DefaultTextStyle.merge(style: TextStyle(color: c.text2, fontSize: c.body), child: content!))),
            ],
            const SizedBox(height: 18),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              for (var i = 0; i < actions.length; i++) ...[if (i > 0) const SizedBox(width: 8), actions[i]],
            ]),
          ]),
        ),
      ),
    );
  }
}

/// 确认对话框；返回是否确认。
Future<bool> confirmDialog(BuildContext context, {required String title, String? message, String confirmLabel = '确定', bool danger = false}) async {
  final r = await showDialog<bool>(
    context: context,
    useRootNavigator: true,
    builder: (ctx) => LDialog(
      title: title,
      content: message == null ? null : Text(message),
      actions: [
        LButton('取消', onPressed: () => Navigator.pop(ctx, false)),
        LButton(confirmLabel, kind: danger ? LButtonKind.danger : LButtonKind.primary, onPressed: () => Navigator.pop(ctx, true)),
      ],
    ),
  );
  return r ?? false;
}

/// 输入一行文字（重命名等）；取消返回 null。
Future<String?> promptDialog(BuildContext context, {required String title, String initial = '', String? placeholder, String confirmLabel = '确定'}) {
  final ctl = TextEditingController(text: initial)..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
  return showDialog<String>(
    context: context,
    useRootNavigator: true,
    builder: (ctx) => LDialog(
      title: title,
      content: LTextField(controller: ctl, autofocus: true, placeholder: placeholder, onSubmitted: (v) => Navigator.pop(ctx, v.trim())),
      actions: [
        LButton('取消', onPressed: () => Navigator.pop(ctx)),
        LButton.primary(confirmLabel, onPressed: () => Navigator.pop(ctx, ctl.text.trim())),
      ],
    ),
  );
}

/// 底部弹出页：手机从底部弹出（整个窗口范围的遮罩），宽屏在窗口中间显示为面板。
Future<T?> showLimonSheet<T>(BuildContext context, {required WidgetBuilder builder, String? title, double maxWidth = 520}) {
  final wide = MediaQuery.sizeOf(context).width >= 600;
  Widget frame(BuildContext ctx) {
    final c = ctx.lc;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (!wide)
        Center(
          child: Container(
            margin: const EdgeInsets.only(top: 8, bottom: 4),
            width: 36,
            height: 4,
            decoration: BoxDecoration(color: c.divider, borderRadius: BorderRadius.circular(2)),
          ),
        ),
      if (title != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 8),
          child: Text(title, style: TextStyle(fontSize: c.title, fontWeight: FontWeight.w600, color: c.text)),
        ),
      Flexible(child: builder(ctx)),
    ]);
  }

  if (wide) {
    return showDialog<T>(
      context: context,
      useRootNavigator: true,
      builder: (ctx) {
        final c = ctx.lc;
        return Dialog(
          backgroundColor: c.dark ? c.bg2 : c.bg,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: MediaQuery.sizeOf(ctx).height * 0.8),
            child: Padding(padding: const EdgeInsets.only(bottom: 8), child: frame(ctx)),
          ),
        );
      },
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: false,
    backgroundColor: context.lc.dark ? context.lc.bg2 : context.lc.bg,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
    builder: (ctx) => SafeArea(top: false, child: frame(ctx)),
  );
}

/// 菜单项
class LMenuItem<T> {
  final T value;
  final String label;
  final IconData? icon;
  final bool danger;
  const LMenuItem(this.value, this.label, {this.icon, this.danger = false});
}

/// 右键菜单 / 「…」菜单：在 [position]（全局坐标）弹出。
Future<T?> showLimonMenu<T>(BuildContext context, Offset position, List<LMenuItem<T>> items) {
  return showAnchored<T>(
    context,
    anchor: Rect.fromLTWH(position.dx, position.dy, 0, 0),
    width: 200,
    builder: (ctx) {
      final c = ctx.lc;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final it in items)
            Pressable(
              onTap: () => Navigator.pop(ctx, it.value),
              builder: (context, hovered, pressed) => Container(
                margin: const EdgeInsets.symmetric(horizontal: 4),
                height: c.desktop ? 30 : 42,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(color: hovered || pressed ? c.hover : Colors.transparent, borderRadius: BorderRadius.circular(6)),
                child: Row(children: [
                  if (it.icon != null) ...[Icon(it.icon, size: 15, color: it.danger ? c.danger : c.text2), const SizedBox(width: 10)],
                  Expanded(child: Text(it.label, style: TextStyle(fontSize: c.body, color: it.danger ? c.danger : c.text))),
                ]),
              ),
            ),
        ]),
      );
    },
  );
}

/// 菜单在控件下方弹出
Future<T?> showMenuBelow<T>(BuildContext context, List<LMenuItem<T>> items) {
  final box = context.findRenderObject() as RenderBox?;
  final p = box == null ? Offset.zero : box.localToGlobal(Offset(0, box.size.height));
  final screenW = MediaQuery.sizeOf(context).width;
  return showLimonMenu<T>(context, Offset(p.dx + 200 > screenW ? screenW - 208 : p.dx, p.dy), items);
}
