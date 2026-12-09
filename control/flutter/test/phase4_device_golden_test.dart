// 第 4 阶段平台能力 A 的界面 golden：解锁页的生物识别（弹系统框时 / 取消后改用验证码）、
// 桌面拖文件进会话区的放下提示层、手机输入区「+」菜单的相册 / 拍照。
// 生成：flutter test --update-goldens test/phase4_device_golden_test.dart（图在 test/goldens/phase4_device/）。
// 字体同 golden_test.dart：Lucide 从包里加载，中文用 macOS 系统字体。
@Tags(['golden'])
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:limon/app.dart';
import 'package:limon/models/models.dart';
import 'package:limon/pages/auth_pages.dart';
import 'package:limon/pages/session_page.dart';
import 'package:limon/platform/attach_input.dart';
import 'package:limon/state/app_state.dart';
import 'package:limon/state/storage.dart';
import 'package:limon/ui/format.dart';
import 'package:material_ui/material_ui.dart';

const testFont = 'LimonTestSans';
const phone = Size(390, 844);
const desktop = Size(1280, 800);
final now = DateTime(2026, 12, 9, 15, 30);

Future<void> _loadFonts() async {
  final lucide = FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'));
  await lucide.load();
  for (final p in ['/System/Library/Fonts/Hiragino Sans GB.ttc', '/System/Library/Fonts/STHeiti Medium.ttc']) {
    final f = File(p);
    if (f.existsSync()) {
      final l = FontLoader(testFont)..addFont(f.readAsBytes().then((b) => ByteData.view(b.buffer)));
      await l.load();
      return;
    }
  }
}

AppState _state() {
  final s = AppState(storage: MemoryStorage(), appVersion: '1.0.0');
  s.phase = AppPhase.main;
  s.me = const Me(
    user: User(id: 'u1', username: 'alice', displayName: 'Alice'),
    tokenId: 't1',
    security: SecurityInfo(totpEnabled: true, twofaMode: 'launch', launchMethod: 'biometric'),
  );
  s.workers = const [WorkerInfo(id: 'w1', name: 'MacBook Pro', online: true, os: 'macos')];
  s.models = const [ModelInfo(providerId: 'p1', providerName: 'OpenCode Go', modelId: 'kimi-k2', name: 'Kimi K2')];
  s.sessions = [Session(id: 's1', title: '整理下载文件夹', updatedAt: now.millisecondsSinceEpoch, model: const ModelRef('p1', 'kimi-k2'))];
  s.sessionsLoaded = true;
  return s;
}

LimonApp _app(AppState s, {required bool desktop, required bool dark, Widget? home}) {
  s.theme = dark ? ThemePref.dark : ThemePref.light;
  return LimonApp(state: s, desktop: desktop, fontFamily: testFont, fontFallback: const [testFont], home: home);
}

Future<void> _pump(WidgetTester t, Widget app, Size size, {bool tickers = false}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(TickerMode(enabled: tickers, child: app));
  await t.runAsync(() async {
    for (final e in find.byType(Image).evaluate()) {
      await precacheImage((e.widget as Image).image, e);
    }
  });
  await t.pump(const Duration(milliseconds: 50));
}

Future<void> _match(WidgetTester t, String name) async {
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 400));
  await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/phase4_device/$name.png'));
}

void main() {
  setUpAll(() async {
    limonNow = () => now;
    await _loadFonts();
  });

  tearDown(() {
    UnlockHooks.canBiometric = null;
    UnlockHooks.unlockBiometric = null;
    debugPhonePlatform = null;
    debugShowDropHint = false;
  });

  for (final dark in [false, true]) {
    final mode = dark ? 'dark' : 'light';
    for (final isPhone in [true, false]) {
      final d = isPhone ? 'phone' : 'desktop';

      testWidgets('解锁 生物识别弹框中 $d $mode', (t) async {
        final s = _state()..phase = AppPhase.locked;
        UnlockHooks.canBiometric = () => true;
        UnlockHooks.biometricName = 'Face ID';
        UnlockHooks.biometricFace = true;
        final pending = Completer<bool>();
        UnlockHooks.unlockBiometric = (_) => pending.future;
        await _pump(t, _app(s, desktop: !isPhone, dark: dark, home: const UnlockPage()), isPhone ? phone : desktop);
        await _match(t, 'unlock_bio_${d}_$mode');
      });

      testWidgets('解锁 取消后改用验证码 $d $mode', (t) async {
        final s = _state()..phase = AppPhase.locked;
        UnlockHooks.canBiometric = () => true;
        UnlockHooks.biometricName = '触控 ID';
        UnlockHooks.biometricFace = false;
        UnlockHooks.unlockBiometric = (onError) async {
          onError('没有通过验证');
          return false;
        };
        await _pump(t, _app(s, desktop: !isPhone, dark: dark, home: const UnlockPage()), isPhone ? phone : desktop);
        await _match(t, 'unlock_code_${d}_$mode');
      });
    }

    testWidgets('拖文件进会话区 desktop $mode', (t) async {
      debugShowDropHint = true;
      final s = _state()..currentKey = 's1';
      final c = s.controller('s1');
      c.loaded = true;
      c.messages = [Message(id: 'm1', seq: 1, role: MsgRole.user, text: '帮我看看这份报价单', createdAt: now.millisecondsSinceEpoch)];
      await _pump(t, _app(s, desktop: true, dark: dark), desktop);
      await _match(t, 'drop_desktop_$mode');
    });

    testWidgets('「+」菜单 相册 拍照 phone $mode', (t) async {
      debugPhonePlatform = true;
      final s = _state();
      final k = s.newKey();
      await _pump(t, _app(s, desktop: false, dark: dark, home: Material(child: SessionPage(sessionKey: k))), phone, tickers: true);
      await t.tap(find.byTooltip('添加'));
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await _match(t, 'plus_menu_phone_$mode');
    });
  }
}
