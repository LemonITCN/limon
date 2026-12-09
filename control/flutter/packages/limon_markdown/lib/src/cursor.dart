import 'package:flutter/widgets.dart';

import 'style.dart';

/// 正文末尾的闪烁光标（生成中）。
InlineSpan cursorSpan(LimonMarkdownStyle style, double fontSize) {
  return WidgetSpan(
    alignment: PlaceholderAlignment.middle,
    child: Padding(
      padding: const EdgeInsets.only(left: 2),
      child: BlinkCursor(color: style.cursorColor, height: fontSize * 1.1),
    ),
  );
}

class BlinkCursor extends StatefulWidget {
  const BlinkCursor({super.key, required this.color, required this.height});

  final Color color;
  final double height;

  @override
  State<BlinkCursor> createState() => _BlinkCursorState();
}

class _BlinkCursorState extends State<BlinkCursor> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 1))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) => Opacity(opacity: _c.value < 0.5 ? 1 : 0, child: child),
      child: SizedBox(
        width: 7,
        height: widget.height,
        child: ColoredBox(color: widget.color),
      ),
    );
  }
}
