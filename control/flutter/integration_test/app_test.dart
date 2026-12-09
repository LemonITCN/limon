// 真窗口端到端：先 `python3 scripts/dev_flutter_server.py <目录>` 起本机服务器，再
// `flutter test integration_test/app_test.dart -d macos --dart-define=LIMON_ADDR=$(cat <目录>/addr.txt)`。
// 走一遍登录 → 改初始密码 → 发「渲染测试」→ 等回复渲染完 → 打开流程图查看器，沿途截图到 build/e2e_shots/。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:limon/main.dart' as app;
import 'package:limon/state/storage.dart';
import 'package:limon_diagram/limon_diagram.dart';
import 'package:material_ui/material_ui.dart';

const addr = String.fromEnvironment('LIMON_ADDR');
// 沙盒里只能写自己的临时目录
final shots = Directory('${Directory.systemTemp.path}/limon_e2e_shots');

Future<void> shot(WidgetTester t, String name) async {
  await t.pump(const Duration(milliseconds: 300));
  final view = t.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  final img = await layer.toImage(Offset.zero & view.flutterView.physicalSize, pixelRatio: 1);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  shots.createSync(recursive: true);
  File('${shots.path}/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
}

Future<void> waitFor(WidgetTester t, Finder f, {int seconds = 20}) async {
  for (var i = 0; i < seconds * 10; i++) {
    await t.pump(const Duration(milliseconds: 100));
    if (f.evaluate().isNotEmpty) return;
  }
  throw TestFailure('等不到 $f');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('登录、改密码、发消息、渲染、查看器', (t) async {
    expect(addr, isNotEmpty, reason: '要 --dart-define=LIMON_ADDR=...');
    // ignore: avoid_print
    print('截图目录 ${shots.path}');
    // 清掉上次留下的登录状态，从登录页开始
    await (await PlatformStorage.open()).saveCredentials(null);
    await app.main();
    await waitFor(t, find.text('登录'));
    await shot(t, '01_login');
    final fields = find.byType(TextField);
    await t.enterText(fields.at(0), addr);
    await t.enterText(fields.at(1), 'alice');
    await t.enterText(fields.at(2), 'alice-password-1');
    await t.tap(find.text('登录').last);
    await waitFor(t, find.text('再输一次'));
    await shot(t, '02_change_password');
    final f2 = find.byType(TextField);
    final n = f2.evaluate().length;
    await t.enterText(f2.at(n - 2), 'alice-password-2');
    await t.enterText(f2.at(n - 1), 'alice-password-2');
    await t.tap(find.text('确定').last);
    await waitFor(t, find.text('给 Limon 发消息'));
    await shot(t, '03_home');
    await t.enterText(find.byType(TextField).last, '渲染测试');
    await t.pump();
    await t.tap(find.byTooltip('发送'));
    await waitFor(t, find.text('未完成'), seconds: 30);
    await t.pump(const Duration(seconds: 2));
    await shot(t, '04_rendered');
    final diagram = find.byType(DiagramView);
    expect(diagram, findsWidgets, reason: '流程图没画出来');
    await t.ensureVisible(diagram.first);
    await t.pump(const Duration(milliseconds: 500));
    await t.tap(diagram.first, warnIfMissed: false);
    await t.pump(const Duration(seconds: 1));
    await shot(t, '05_viewer');
  }, semanticsEnabled: false, timeout: const Timeout(Duration(minutes: 3)));
}
