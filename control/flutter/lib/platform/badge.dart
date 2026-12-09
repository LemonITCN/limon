/// 应用图标角标 = 未读通知数（照旧客户端：macOS 程序坞、iOS 图标；其他平台没有）。
library;

import 'dart:io';

import 'package:flutter/services.dart';

import '../state/app_state.dart';

class AppBadge {
  static const _ch = MethodChannel('limon/window');

  static void attach(AppState app) {
    if (!(Platform.isMacOS || Platform.isIOS)) return;
    var last = -1;
    void push() {
      final n = app.client == null ? 0 : app.unread;
      if (n == last) return;
      last = n;
      _ch.invokeMethod<void>('badge', n).catchError((_) {});
    }

    app.addListener(push);
    push();
  }
}
