import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../icons.dart';
import '../theme.dart';
import 'mascot.dart';
import 'buttons.dart';

/// 转圈
class LSpinner extends StatelessWidget {
  final double size;
  final Color? color;
  final double stroke;
  const LSpinner({super.key, this.size = 16, this.color, this.stroke = 2});

  @override
  Widget build(BuildContext context) {
    // golden / 测试里动画不会停，TickerMode 关闭时画静止的弧
    return SizedBox(
      width: size,
      height: size,
      child: CircularProgressIndicator(
        strokeWidth: stroke,
        value: TickerMode.valuesOf(context).enabled ? null : 0.7,
        color: color ?? context.lc.text2,
        strokeCap: StrokeCap.round,
      ),
    );
  }
}

/// 整块加载中
class LoadingView extends StatelessWidget {
  final String? text;
  const LoadingView({super.key, this.text});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const LSpinner(size: 22),
        if (text != null) ...[const SizedBox(height: 10), Text(text!, style: TextStyle(color: c.text2, fontSize: c.small + 1))],
      ]),
    );
  }
}

/// 空状态：图标 + 一句话 + 可选按钮
class EmptyView extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;
  const EmptyView({super.key, required this.icon, required this.title, this.subtitle, this.action});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          // 柠檬宝宝 + 右下角栏目图标
          SizedBox(
            width: 76,
            height: 70,
            child: Stack(children: [
              const Positioned(left: 0, top: 0, child: Mascot(size: 64, float: true)),
              Positioned(
                right: 0,
                bottom: 0,
                child: Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(color: c.bg2, shape: BoxShape.circle, border: Border.all(color: c.divider)),
                  child: Icon(icon, size: 14, color: c.text2),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 12),
          Text(title, textAlign: TextAlign.center, style: TextStyle(color: c.text2, fontSize: c.body)),
          if (subtitle != null) ...[const SizedBox(height: 4), Text(subtitle!, textAlign: TextAlign.center, style: TextStyle(color: c.text2, fontSize: c.small))],
          if (action != null) ...[const SizedBox(height: 16), action!],
        ]),
      ),
    );
  }
}

/// 轻提示：全局一个，显示 2.5 秒。状态层调用 [ToastController.show]，界面由 [ToastHost] 显示。
class ToastController extends ChangeNotifier {
  String? _text;
  int _gen = 0;
  Timer? _timer;

  String? get text => _text;
  int get gen => _gen;

  void show(String text) {
    if (text.isEmpty) return;
    _text = text;
    _gen++;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 2500), () {
      _text = null;
      notifyListeners();
    });
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

class ToastHost extends StatelessWidget {
  final ToastController controller;
  final Widget child;
  const ToastHost({super.key, required this.controller, required this.child});

  @override
  Widget build(BuildContext context) {
    return Stack(children: [
      child,
      Positioned(
        left: 16,
        right: 16,
        bottom: 96,
        child: IgnorePointer(
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              final t = controller.text;
              return AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                child: t == null
                    ? const SizedBox.shrink()
                    : Center(
                        key: ValueKey(controller.gen),
                        child: _ToastBubble(text: t),
                      ),
              );
            },
          ),
        ),
      ),
    ]);
  }
}

class _ToastBubble extends StatelessWidget {
  final String text;
  const _ToastBubble({required this.text});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Container(
      constraints: const BoxConstraints(maxWidth: 420),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: c.dark ? const Color(0xFF2C3035) : const Color(0xFF1F2328),
        borderRadius: BorderRadius.circular(LimonRadius.control),
        boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 16, offset: Offset(0, 4))],
      ),
      child: Text(text, textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontSize: c.body - 1, decoration: TextDecoration.none)),
    );
  }
}

/// 在某个控件旁边弹出浮层（说明、菜单、选择列表）。点浮层外关闭；返回浮层 pop 的值。
Future<T?> showAnchored<T>(BuildContext context, {required WidgetBuilder builder, double width = 280, double maxHeight = 420, bool above = false, Rect? anchor}) {
  final box = context.findRenderObject() as RenderBox?;
  final rect = anchor ?? (box == null ? Rect.zero : box.localToGlobal(Offset.zero) & box.size);
  return showGeneralDialog<T>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: true,
    barrierLabel: '关闭',
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 170),
    pageBuilder: (ctx, a1, a2) {
      final screen = MediaQuery.sizeOf(ctx);
      final c = ctx.lc;
      final w = width.clamp(120.0, screen.width - 16);
      var left = rect.left;
      if (left + w > screen.width - 8) left = screen.width - 8 - w;
      if (left < 8) left = 8;
      final spaceBelow = screen.height - rect.bottom - 8;
      final spaceAbove = rect.top - 8;
      final goAbove = above ? spaceAbove > 120 || spaceAbove > spaceBelow : spaceBelow < 160 && spaceAbove > spaceBelow;
      final mh = (goAbove ? spaceAbove : spaceBelow).clamp(80.0, maxHeight) - 4;
      return Stack(children: [
        Positioned(
          left: left,
          top: goAbove ? null : rect.bottom + 4,
          bottom: goAbove ? screen.height - rect.top + 4 : null,
          width: w,
          // 从锚点方向轻微放大出现
          child: ScaleTransition(
            scale: Tween(begin: 0.94, end: 1.0).animate(CurvedAnimation(parent: a1, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic)),
            alignment: Alignment(((rect.center.dx - left) / w * 2 - 1).clamp(-1.0, 1.0), goAbove ? 1 : -1),
            child: Material(
              color: c.dark ? c.bg2 : c.bg,
              elevation: 0,
              borderRadius: BorderRadius.circular(LimonRadius.control),
              child: Container(
                constraints: BoxConstraints(maxHeight: mh),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(LimonRadius.control),
                  border: Border.all(color: c.divider),
                  boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: c.dark ? 0.4 : 0.12), blurRadius: 24, offset: const Offset(0, 8))],
                ),
                clipBehavior: Clip.antiAlias,
                child: builder(ctx),
              ),
            ),
          ),
        ),
      ]);
    },
    transitionBuilder: (ctx, a, _, child) => FadeTransition(opacity: CurvedAnimation(parent: a, curve: Curves.easeOut), child: child),
  );
}

/// (i) 说明：点开显示一段说明文字（界面不堆说明小字，解释都放这里）。
class InfoTip extends StatelessWidget {
  final String text;
  final double size;
  const InfoTip(this.text, {super.key, this.size = 15});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Builder(
      builder: (ctx) => Pressable(
        semanticLabel: '说明',
        onTap: () => showAnchored<void>(
          ctx,
          width: 280,
          builder: (_) => Padding(
            padding: const EdgeInsets.all(12),
            child: Text(text, style: TextStyle(color: c.text, fontSize: c.small + 1, height: 1.5)),
          ),
        ),
        builder: (context, hovered, pressed) => Padding(
          padding: const EdgeInsets.all(3),
          child: Icon(LIcons.info, size: size, color: hovered ? c.text : c.text2),
        ),
      ),
    );
  }
}

/// 状态小圆点
class StatusDot extends StatelessWidget {
  final Color color;
  final double size;
  const StatusDot(this.color, {super.key, this.size = 7});

  @override
  Widget build(BuildContext context) => Container(width: size, height: size, decoration: BoxDecoration(color: color, shape: BoxShape.circle));
}

/// 角标（未读数）
class Badge0 extends StatelessWidget {
  final int count;
  const Badge0(this.count, {super.key});

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    return Container(
      constraints: const BoxConstraints(minWidth: 16),
      height: 16,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      alignment: Alignment.center,
      decoration: BoxDecoration(color: context.lc.danger, borderRadius: BorderRadius.circular(8)),
      child: Text(count > 99 ? '99+' : '$count', style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600, height: 1.1)),
    );
  }
}
