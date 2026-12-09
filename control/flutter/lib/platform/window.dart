/// 桌面窗口：macOS 透明标题栏下由 Flutter 画顶栏，空白处拖动窗口、双击缩放（原生端见 macos/Runner/MainFlutterWindow.swift）。
library;

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

abstract final class LimonWindow {
  static const _ch = MethodChannel('limon/window');

  /// macOS 标题栏与内容一体（红绿灯盖在内容上）
  static bool get unifiedTitleBar => !kIsWeb && Platform.isMacOS;

  /// 红绿灯区域：顶部高度与左侧宽度
  static const macTitleBarHeight = 28.0;
  static const macTrafficLightsWidth = 78.0;

  static Future<void> startDrag() async {
    if (!unifiedTitleBar) return;
    try {
      await _ch.invokeMethod('startDrag');
    } catch (_) {}
  }

  static Future<void> zoom() async {
    if (!unifiedTitleBar) return;
    try {
      await _ch.invokeMethod('zoom');
    } catch (_) {}
  }
}

/// 拖动区：macOS 上按住空白处拖动窗口、双击缩放；其他平台原样显示。
class WindowDragArea extends StatelessWidget {
  final Widget child;
  const WindowDragArea({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    if (!LimonWindow.unifiedTitleBar) return child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => LimonWindow.startDrag(),
      onDoubleTap: LimonWindow.zoom,
      child: child,
    );
  }
}
