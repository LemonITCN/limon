import 'package:material_ui/material_ui.dart';

/// 软键盘弹出时整个应用区域缩到键盘上面（像微信）：页面、弹窗、底部面板都只在键盘以上布局和滚动，
/// 底部的输入框跟着顶上来。
///
/// 页面没有用 Scaffold（它自带这个处理），所以在应用最外层统一做：按键盘高度留出底部空白，
/// 再把键盘高度从 MediaQuery 里去掉，里面的弹窗、面板就不会再躲一次键盘。
/// 桌面端没有软键盘，键盘高度一直是 0，不影响。
class KeyboardInset extends StatelessWidget {
  const KeyboardInset({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final bottom = mq.viewInsets.bottom;
    // 不论有没有键盘都套同样的两层：结构一变，下面的页面、焦点会整棵重建，键盘也会跟着收起
    // 尺寸也按键盘以上的区域算：弹窗、底部面板按屏幕高度比例定最大高度时，不会伸到键盘底下
    final h = (mq.size.height - bottom).clamp(0.0, mq.size.height);
    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      child: MediaQuery(
        data: mq.copyWith(size: Size(mq.size.width, h), viewInsets: mq.viewInsets.copyWith(bottom: 0)),
        child: child,
      ),
    );
  }
}
