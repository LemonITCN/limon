// 内置浏览器真窗口测试（docs/browser.md）：先 `python3 scripts/dev_flutter_server.py <新目录>` 起本机服务器（每次用新目录，
// 用例会把 alice 的初始密码改掉），再
// `flutter test integration_test/browser_test.dart -d macos --dart-define=LIMON_ADDR=$(cat <目录>/addr.txt)`。
// 测试里起一个本机网页；让假模型「浏览器打开」它（授权条点「本会话」）、「浏览器点击」按钮、「浏览器滚动」，
// 核对模型拿到的网页文字；界面截图与网页截图写到 App 沙盒临时目录 limon_e2e_shots/。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:limon/main.dart' as app;
import 'package:limon/platform/browser/browser_controller.dart';
import 'package:limon/state/storage.dart';
import 'package:material_ui/material_ui.dart';

const addr = String.fromEnvironment('LIMON_ADDR');
final shots = Directory('${Directory.systemTemp.path}/limon_e2e_shots');

const page = '''<!doctype html>
<html><head><meta charset="utf-8"><title>Limon 测试页</title>
<style>body{font:16px -apple-system,sans-serif;margin:24px}button{font-size:16px;padding:8px 16px}</style></head>
<body><h1>内置浏览器测试</h1>
<p><a href="#bottom">到底部</a></p>
<p><button id="b" onclick="this.textContent='limon-e2e 已点击'">点我</button></p>
<p>这是正文第一段，用来核对读文字。</p>
<div style="height:2400px;background:linear-gradient(#fff,#ffe73c)"></div>
<p id="bottom">页面底部</p>
</body></html>''';

Future<void> shot(WidgetTester t, String name) async {
  await t.pump(const Duration(milliseconds: 300));
  final view = t.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  final img = await layer.toImage(Offset.zero & view.flutterView.physicalSize, pixelRatio: 1);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  shots.createSync(recursive: true);
  File('${shots.path}/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
}

/// 网页本身的截图（Flutter 图层截图里没有 WebView 的内容）
Future<void> webShot(String name) async {
  final bytes = await BrowserController.instance!.currentTab!.screenshot();
  expect(bytes, isNotNull, reason: '网页截不了图');
  shots.createSync(recursive: true);
  File('${shots.path}/$name.png').writeAsBytesSync(bytes!);
}

Future<void> waitFor(WidgetTester t, Finder f, {int seconds = 20}) async {
  for (var i = 0; i < seconds * 10; i++) {
    await t.pump(const Duration(milliseconds: 100));
    if (f.evaluate().isNotEmpty) return;
  }
  throw TestFailure('等不到 $f');
}

/// 等内置浏览器做完一步 [tool]
Future<void> waitForCall(WidgetTester t, String tool) async {
  for (var i = 0; i < 400; i++) {
    await t.pump(const Duration(milliseconds: 100));
    final c = BrowserController.instance!.lastCall;
    if (c != null && c.$1 == tool) {
      expect(c.$2.ok, isTrue, reason: c.$2.text);
      return;
    }
  }
  throw TestFailure('等不到浏览器做完 $tool');
}

Future<void> send(WidgetTester t, String text) async {
  final field = find.ancestor(of: find.text('给 Limon 发消息'), matching: find.byType(TextField));
  await waitFor(t, field);
  await t.enterText(field.first, text);
  await t.pump();
  // 测试驱动的输入连接偶尔还连在别的输入框上（地址栏刚失焦）：没输进去就直接写
  final ctl = t.widget<TextField>(field.first).controller!;
  if (ctl.text != text) ctl.text = text;
  await t.pump();
  await t.tap(find.byTooltip('发送'));
  await t.pump(const Duration(milliseconds: 300));
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('内置浏览器：授权、打开、点击、滚动、读文字', (t) async {
    expect(addr, isNotEmpty, reason: '要 --dart-define=LIMON_ADDR=...');
    // 本机网页
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) {
      req.response.headers.contentType = ContentType.html;
      req.response.write(page);
      req.response.close();
    });
    final url = 'http://127.0.0.1:${server.port}/';
    // ignore: avoid_print
    print('截图目录 ${shots.path}，测试网页 $url');

    final storage = await PlatformStorage.open();
    await storage.saveCredentials(null);
    final prefs = Prefs(storage)
      ..browserEnabled = true
      ..browserAlwaysSites = [];
    expect(prefs.browserEnabled, isTrue);

    await app.main();
    await waitFor(t, find.text('登录'));
    final fields = find.byType(TextField);
    await t.enterText(fields.at(0), addr);
    await t.enterText(fields.at(1), 'alice');
    await t.enterText(fields.at(2), 'alice-password-1');
    await t.tap(find.text('登录').last);
    await waitFor(t, find.text('再输一次'));
    final f2 = find.byType(TextField);
    final n = f2.evaluate().length;
    await t.enterText(f2.at(n - 2), 'alice-password-2');
    await t.enterText(f2.at(n - 1), 'alice-password-2');
    await t.tap(find.text('确定').last);
    await waitFor(t, find.text('给 Limon 发消息'));
    // 等事件流连上并上报浏览器开关
    await t.pump(const Duration(seconds: 2));
    expect(find.byTooltip('浏览器'), findsOneWidget, reason: '会话页顶栏没有浏览器按钮');

    // 1. 打开：第一次访问 127.0.0.1 弹授权条
    await send(t, '浏览器打开 $url');
    await waitFor(t, find.text('本会话'), seconds: 30);
    expect(find.textContaining('Limon 想访问'), findsOneWidget);
    await shot(t, 'b01_permission');
    await t.tap(find.text('本会话'));
    await waitFor(t, find.textContaining('结果：页面：Limon 测试页'), seconds: 40);
    await t.pump(const Duration(seconds: 1));
    await shot(t, 'b02_opened');
    await webShot('b02_opened_web');
    expect(BrowserController.instance!.currentTab!.title, 'Limon 测试页');

    // 2. 点击按钮：模型拿到点击后的快照（按钮文字变了）
    await send(t, '浏览器点击');
    await waitFor(t, find.textContaining('limon-e2e 已点击'), seconds: 40);
    await t.pump(const Duration(seconds: 1));
    await shot(t, 'b03_clicked');
    await webShot('b03_clicked_web');

    // 3. 滚动
    await send(t, '浏览器滚动');
    await waitForCall(t, 'scroll');
    expect(BrowserController.instance!.lastCall!.$2.text, startsWith('已向下滚动'));
    await t.pump(const Duration(seconds: 1));
    await shot(t, 'b04_scrolled');
    await webShot('b04_scrolled_web');

    // 4. 关掉面板：WebView 停到窗口外继续运行，照样能截图；AI 再操作时面板自动打开
    await t.tap(find.byTooltip('关闭浏览器'));
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byTooltip('关闭浏览器'), findsNothing);
    expect(BrowserController.instance!.slotRect, isNull);
    await webShot('b05_parked_web');
    BrowserController.instance!.lastCall = null;
    await send(t, '浏览器滚动');
    await waitFor(t, find.byTooltip('关闭浏览器'), seconds: 30);
    await waitForCall(t, 'scroll');
    await t.pump(const Duration(seconds: 2));
    await shot(t, 'b06_reopened');

    // 「一直允许」列表没被「本会话」写进去
    expect(Prefs(storage).browserAlwaysSites, isEmpty);
    await server.close(force: true);
    // 窗口里有 WKWebView 时 macOS 辅助功能会打开 Flutter 的语义树（系统给的句柄），测试结束检查会把它算成没释放：这里关掉
    t.binding.platformDispatcher.semanticsEnabledTestValue = false;
    addTearDown(t.binding.platformDispatcher.clearSemanticsEnabledTestValue);
    await t.pump();
  }, semanticsEnabled: false, timeout: const Timeout(Duration(minutes: 4)));
}
