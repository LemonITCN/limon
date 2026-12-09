import 'package:flutter/widgets.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:video_player_media_kit/video_player_media_kit.dart';

import 'app.dart';
import 'platform/badge.dart';
import 'platform/device.dart';
import 'platform/updater.dart';
import 'state/app_state.dart';
import 'state/storage.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LucideIcons.forceCompileTimeTreeShaking();
  // Windows、Linux 上 video_player 没有官方实现，用 media_kit 补上
  VideoPlayerMediaKit.ensureInitialized(windows: true, linux: true);
  final storage = await PlatformStorage.open();
  var version = '0.0.0';
  try {
    version = (await PackageInfo.fromPlatform()).version;
  } catch (_) {}
  final state = AppState(storage: storage, appVersion: version);
  // 检查更新（桌面、安卓；iOS 只提示）
  Updater.attach(state);
  AppBadge.attach(state);
  // 系统通知、生物识别解锁、定位
  final nav = GlobalKey<NavigatorState>();
  await DevicePlatform.install(state, nav);
  runApp(LimonApp(state: state, navigatorKey: nav));
  await state.start();
}
