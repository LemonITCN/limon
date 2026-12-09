/// 依赖注入：用 Flutter 自带的 InheritedNotifier 把 ChangeNotifier 放进控件树。
///
/// 选它而不用 provider 包：全局只有 AppState 一个根对象，会话页的 SessionController 直接作参数传下去，
/// 几十行就够用，不多一个依赖，读法也直接（`Scope.of<AppState>(context)` 订阅变化，`Scope.read` 只取不订阅）。
library;

import 'package:flutter/widgets.dart';

class Scope<T extends Listenable> extends InheritedNotifier<T> {
  const Scope({super.key, required T value, required super.child}) : super(notifier: value);

  /// 取对象并在它通知变化时重建当前控件
  static T of<T extends Listenable>(BuildContext context) {
    final s = context.dependOnInheritedWidgetOfExactType<Scope<T>>();
    assert(s != null, '控件树上没有 Scope<$T>');
    return s!.notifier!;
  }

  /// 只取对象，不订阅（事件回调里用）
  static T read<T extends Listenable>(BuildContext context) {
    final s = context.getInheritedWidgetOfExactType<Scope<T>>();
    assert(s != null, '控件树上没有 Scope<$T>');
    return s!.notifier!;
  }
}
