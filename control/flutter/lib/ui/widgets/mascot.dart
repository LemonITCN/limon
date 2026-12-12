import 'package:material_ui/material_ui.dart';

/// 柠檬宝宝（Limon 的形象）。[float] 时轻轻上下浮动（空状态、新会话这类安静的页面用）。
class Mascot extends StatefulWidget {
  final double size;
  final bool float;
  const Mascot({super.key, this.size = 24, this.float = false});

  @override
  State<Mascot> createState() => _MascotState();
}

class _MascotState extends State<Mascot> with SingleTickerProviderStateMixin {
  AnimationController? _a;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(Mascot old) {
    super.didUpdateWidget(old);
    if (old.float != widget.float) _sync();
  }

  void _sync() {
    if (widget.float && _a == null) {
      _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 2600))..repeat(reverse: true);
    } else if (!widget.float && _a != null) {
      _a!.dispose();
      _a = null;
    }
  }

  @override
  void dispose() {
    _a?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final img = Image.asset('assets/brand/limon-mascot.png', width: widget.size, height: widget.size, filterQuality: FilterQuality.medium);
    final a = _a;
    if (a == null || MediaQuery.disableAnimationsOf(context)) return img;
    final amp = widget.size * 0.05;
    return AnimatedBuilder(
      animation: a,
      builder: (context, child) {
        final t = Curves.easeInOut.transform(a.value);
        return Transform.translate(offset: Offset(0, amp - 2 * amp * t), child: Transform.rotate(angle: 0.04 * (t - 0.5), child: child));
      },
      child: img,
    );
  }
}
