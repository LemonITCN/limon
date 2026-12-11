/// 系统通知（docs/ui.md 4）：收到 notification 事件且（App 不在前台，或在前台但不在这个会话页）时弹系统通知，
/// 点击打开对应会话。不接厂商推送：只在 App 连着事件流时弹本地通知（手机在后台时收不到，靠邮件通知）。
/// 五端都用 flutter_local_notifications（Linux 走 org.freedesktop.Notifications，Windows 是 toast）；
/// 鸿蒙没有这个插件的实现，走 packages/limon_ohos（NotificationKit，点通知带会话 ID 拉起 App）。
library;

import '../ui/format.dart' show stripMarkdown;
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../models/notification.dart';
import 'ohos.dart';

/// 要不要弹：设置开着，并且用户没有正看着这个会话（照旧客户端：前台且当前会话就是通知的会话时不弹）
bool shouldNotify({required bool enabled, required bool foreground, required String? activeSessionId, required String? sessionId}) {
  if (!enabled) return false;
  final viewing = foreground && activeSessionId != null && activeSessionId == sessionId;
  return !viewing;
}

/// 通知 ID：同一条通知只占一个位置
int notificationIntId(String id) => id.hashCode & 0x7fffffff;

class SystemNotifier {
  final _p = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  bool _requested = false;

  /// 点了通知：打开会话
  void Function(String sessionId)? onOpen;

  static const _channelId = 'limon';
  static const _channelName = '通知';

  /// Windows 通知激活回调的 GUID（固定，换了会让已发出的通知点不开）
  static const _windowsGuid = '6f1c2a8e-4d3b-4f0a-9c51-2b7e8d4a6c13';

  bool get supported =>
      !kIsWeb && (Platform.isIOS || Platform.isAndroid || Platform.isMacOS || Platform.isWindows || Platform.isLinux || LimonOhos.isOhos);

  Future<void> init() async {
    if (!supported || _ready) return;
    if (LimonOhos.isOhos) {
      try {
        await LimonOhos.setOnOpenSession(_open);
        _ready = true;
      } catch (e) {
        debugPrint('系统通知初始化失败：$e');
      }
      return;
    }
    try {
      const darwin = DarwinInitializationSettings(
        // 权限在进主界面后、开关开着时再要（照旧客户端）
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
        defaultPresentBanner: true,
        defaultPresentList: true,
        defaultPresentSound: true,
      );
      final ok = await _p.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_notification'),
          iOS: darwin,
          macOS: darwin,
          linux: LinuxInitializationSettings(defaultActionName: '打开'),
          windows: WindowsInitializationSettings(appName: 'Limon', appUserModelId: 'cn.lemonit.Limon', guid: _windowsGuid),
        ),
        onDidReceiveNotificationResponse: (r) => _open(r.payload),
      );
      _ready = ok ?? true;
      // App 是点通知启动的：进主界面后打开那个会话（Linux 的插件没有实现这个接口）
      if (!Platform.isLinux) {
        final launch = await _p.getNotificationAppLaunchDetails();
        if (launch?.didNotificationLaunchApp == true) _open(launch?.notificationResponse?.payload);
      }
    } catch (e) {
      debugPrint('系统通知初始化失败：$e');
    }
  }

  void _open(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return;
    final f = onOpen;
    if (f != null) f(sessionId);
  }

  /// 要系统权限（iOS / macOS 弹框；安卓 13 起弹框；桌面其他平台不用）。一次运行只要一次。
  Future<void> requestPermission() async {
    if (!_ready || _requested) return;
    _requested = true;
    try {
      if (LimonOhos.isOhos) {
        await LimonOhos.requestNotificationPermission();
      } else if (Platform.isIOS) {
        await _p.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()?.requestPermissions(alert: true, badge: true, sound: true);
      } else if (Platform.isMacOS) {
        await _p.resolvePlatformSpecificImplementation<MacOSFlutterLocalNotificationsPlugin>()?.requestPermissions(alert: true, badge: true, sound: true);
      } else if (Platform.isAndroid) {
        await _p.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission();
      }
    } catch (_) {}
  }

  Future<void> show(LimonNotification n) async {
    if (!_ready) return;
    final thread = n.sessionId ?? 'limon';
    // 系统通知不认 markdown：去掉标记，保留换行
    final title = stripMarkdown(n.title).replaceAll('\n', ' ');
    final body = stripMarkdown(n.body);
    if (LimonOhos.isOhos) {
      try {
        await LimonOhos.notify(id: notificationIntId(n.id), title: title, body: body, sessionId: n.sessionId);
      } catch (e) {
        debugPrint('弹系统通知失败：$e');
      }
      return;
    }
    try {
      await _p.show(
        id: notificationIntId(n.id),
        title: title,
        body: body,
        payload: n.sessionId ?? '',
        notificationDetails: NotificationDetails(
          android: const AndroidNotificationDetails(_channelId, _channelName, importance: Importance.high, priority: Priority.high, icon: 'ic_notification'),
          iOS: DarwinNotificationDetails(threadIdentifier: thread),
          macOS: DarwinNotificationDetails(threadIdentifier: thread),
          linux: const LinuxNotificationDetails(),
          windows: const WindowsNotificationDetails(),
        ),
      );
    } catch (e) {
      debugPrint('弹系统通知失败：$e');
    }
  }
}
