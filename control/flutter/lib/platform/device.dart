/// 平台能力 A 的总装（第 4 阶段）：系统通知、生物识别解锁、定位。
/// 在 main.dart 里 runApp 之前调用 [DevicePlatform.install]：把事件流里的 notification / location_call /
/// location_cancel 接到这里，把设置页（SettingsHooks）、解锁页（UnlockHooks）要的平台能力接上。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../core/client.dart' show LimonError;
import '../models/json.dart';
import '../models/notification.dart';
import '../pages/auth_pages.dart' show UnlockHooks;
import '../pages/settings_page.dart' show SettingsHooks;
import '../state/app_state.dart';
import '../ui/adaptive_shell.dart' show openSessionUi;
import 'biometric.dart';
import 'location.dart';
import 'location_backends.dart';
import 'notifier.dart';
import 'ohos.dart';

class DevicePlatform {
  final AppState app;
  final GlobalKey<NavigatorState> navigator;
  final SystemNotifier notifier;
  final BiometricUnlock biometric;
  late final LocationService location;

  AppPhase? _phase;
  bool _locationOn;
  String? _pendingOpen;
  AppLifecycleListener? _life;

  static DevicePlatform? instance;

  DevicePlatform._(this.app, this.navigator, {SystemNotifier? notifier, BiometricUnlock? biometric, LocationBackend? locationBackend, bool useLocationBackend = false})
      : notifier = notifier ?? SystemNotifier(),
        biometric = biometric ?? BiometricUnlock(app, platformBiometricBackend(), SecureBioKeyStore()),
        _locationOn = app.locationEnabled {
    location = LocationService(
      backend: useLocationBackend ? locationBackend : platformLocationBackend(),
      enabled: () => app.locationEnabled,
      inBackground: () => _mobile && !app.foreground,
      post: (id, body) async {
        final c = app.client;
        if (c == null) return;
        try {
          await c.post('/api/location/calls/${Uri.encodeComponent(id)}/result', body);
        } on LimonError catch (e) {
          debugPrint('回传位置结果失败：${e.message}');
        }
      },
    );
  }

  /// 测试用：不碰平台插件
  @visibleForTesting
  factory DevicePlatform.forTest(AppState app, {required BiometricUnlock biometric, LocationBackend? locationBackend, SystemNotifier? notifier}) =>
      DevicePlatform._(app, GlobalKey<NavigatorState>(), notifier: notifier, biometric: biometric, locationBackend: locationBackend, useLocationBackend: true);

  static bool get _mobile => isMobileOs;

  /// 启动时（runApp 之前）调用一次
  static Future<DevicePlatform> install(AppState app, GlobalKey<NavigatorState> navigator) async {
    final d = DevicePlatform._(app, navigator);
    instance = d;
    d.attach();
    d.notifier.onOpen = d._openSession;
    await Future.wait([
      d.notifier.init(),
      d.biometric.refresh().catchError((_) {}),
    ]);
    // 设备能力查到了：把名字（Face ID / 触控 ID…）与可用状态交给设置页、解锁页
    d._hooks();
    // 回到前台时重新查一次生物识别（可能刚在系统设置里录入了指纹）
    d._life = AppLifecycleListener(onResume: () => unawaited(d.biometric.refresh().then((_) => d._hooks())));
    return d;
  }

  /// 接上事件流与设置页 / 解锁页（测试也走这里）
  void attach() {
    app.eventTaps.add(onEvent);
    app.addListener(_onApp);
    _hooks();
  }

  void detach() {
    app.eventTaps.remove(onEvent);
    app.removeListener(_onApp);
    _life?.dispose();
    location.cancelAll();
  }

  void _hooks() {
    final b = biometric;
    SettingsHooks.biometricAvailable = () => b.backend != null && b.info.available;
    SettingsHooks.biometricName = b.info.name;
    SettingsHooks.setLaunchMethod = (context, method) => b.setLaunchMethod(method);
    SettingsHooks.systemNotifyChanged = (on) {
      if (on) unawaited(notifier.requestPermission());
    };
    UnlockHooks.canBiometric = () => b.canUnlock;
    UnlockHooks.biometricName = b.info.name;
    UnlockHooks.biometricFace = b.info.face;
    UnlockHooks.unlockBiometric = (onError) async => await b.unlock(onError: onError) == BioUnlockResult.ok;
  }

  /// 事件流消息
  void onEvent(Json o) {
    switch (jStr(o['type'])) {
      case 'notification':
        final m = jMapOrNull(o['notification']);
        if (m == null) return;
        final n = LimonNotification.fromJson(m);
        // 桌面窗口没在最前面也算不在看（lifecycle 为 inactive）
        final fg = app.foreground && WidgetsBinding.instance.lifecycleState != AppLifecycleState.inactive;
        if (shouldNotify(enabled: app.prefs.systemNotify, foreground: fg, activeSessionId: app.active?.sessionId, sessionId: n.sessionId)) {
          unawaited(notifier.show(n));
        }
      case 'location_call':
      case 'location_cancel':
        location.onEvent(o);
    }
  }

  void _onApp() {
    final p = app.phase;
    if (p != _phase) {
      final was = _phase;
      _phase = p;
      if (p == AppPhase.main && was != AppPhase.main) {
        // 进主界面：开关开着就要系统通知权限；点通知启动的打开那个会话
        if (app.prefs.systemNotify) unawaited(notifier.requestPermission());
        final s = _pendingOpen;
        _pendingOpen = null;
        if (s != null) WidgetsBinding.instance.addPostFrameCallback((_) => _openSession(s));
        // 登录后令牌 ID 可能变了：重读本机生物识别记录
        unawaited(biometric.refresh().then((_) => _hooks()));
      }
      if (p == AppPhase.login) location.cancelAll();
    }
    final on = app.locationEnabled;
    if (on != _locationOn) {
      _locationOn = on;
      if (!on) location.switchedOff();
    }
  }

  /// 点了系统通知：打开对应会话（还没进主界面时先记着）
  void _openSession(String sessionId) {
    if (app.phase != AppPhase.main) {
      _pendingOpen = sessionId;
      return;
    }
    final ctx = navigator.currentContext;
    if (ctx == null) {
      app.openSession(sessionId);
      return;
    }
    navigator.currentState?.popUntil((r) => r.isFirst);
    openSessionUi(ctx, sessionId);
  }
}
