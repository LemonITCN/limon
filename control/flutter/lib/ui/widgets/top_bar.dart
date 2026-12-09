import 'package:material_ui/material_ui.dart';

import '../../platform/window.dart';
import '../theme.dart';

/// 页面顶栏：左侧按钮、标题（可点）、右侧按钮。桌面上空白处可拖动窗口（macOS 透明标题栏）。
class LTopBar extends StatelessWidget {
  final Widget? title;
  final String? titleText;
  final List<Widget> leading;
  final List<Widget> actions;
  final VoidCallback? onTitleTap;

  /// 左侧留给 macOS 红绿灯的宽度
  final double leftInset;
  final bool divider;
  final bool centerTitle;

  const LTopBar({super.key, this.title, this.titleText, this.leading = const [], this.actions = const [], this.onTitleTap, this.leftInset = 0, this.divider = false, this.centerTitle = false});

  static double heightOf(LimonColors c) => c.desktop ? 52 : 52;

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final top = MediaQuery.paddingOf(context).top;
    Widget? t = title;
    if (t == null && titleText != null) {
      t = Text(titleText!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.desktop ? 15 : c.title, fontWeight: FontWeight.w600, color: c.text));
    }
    if (t != null && onTitleTap != null) {
      t = MouseRegion(cursor: SystemMouseCursors.click, child: GestureDetector(onTap: onTitleTap, child: t));
    }
    return WindowDragArea(
      child: Container(
        padding: EdgeInsets.only(top: top, left: 8 + leftInset, right: 8),
        height: heightOf(c) + top,
        decoration: BoxDecoration(
          color: c.bg,
          border: divider ? Border(bottom: BorderSide(color: c.divider)) : null,
        ),
        child: Row(children: [
          ...leading,
          if (leading.isNotEmpty) const SizedBox(width: 4) else const SizedBox(width: 8),
          Expanded(child: centerTitle ? Center(child: t) : Align(alignment: Alignment.centerLeft, child: t)),
          ...actions,
        ]),
      ),
    );
  }
}
