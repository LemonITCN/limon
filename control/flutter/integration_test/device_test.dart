// 第 4 阶段平台能力 A 的真窗口测试（macOS）：先 `python3 scripts/dev_flutter_server.py <目录>` 起本机服务器，再
// `flutter test integration_test/device_test.dart -d macos --dart-define=LIMON_ADDR=$(cat <目录>/addr.txt)`。
// 登录 → 改初始密码 → 「定位一下」（服务器经事件流下发 location_call，客户端回报位置，模型拿到结果）→
// 输入框里粘贴文字 / 粘贴文件（加附件）。定位用假的系统定位，不弹系统授权框。截图写到 App 沙盒的临时目录。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:limon/main.dart' as app;
import 'package:limon/platform/device.dart';
import 'package:limon_biometric/limon_biometric.dart';
import 'package:limon/platform/location.dart';
import 'package:limon/platform/location_backends.dart';
import 'package:limon/state/storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pasteboard/pasteboard.dart';

const addr = String.fromEnvironment('LIMON_ADDR');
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

/// 假的系统定位：杭州西湖区
class FakeLocation implements LocationBackend {
  int calls = 0;
  @override
  Future<LocationFix> locate({required bool precise, required Future<void> cancel}) async {
    calls++;
    return LocationFix(latitude: 30.274151, longitude: 120.155153, accuracyM: 35, timestamp: DateTime.now().millisecondsSinceEpoch);
  }

  @override
  Future<LocationPlace?> reverse(LocationFix fix, {required bool precise}) async =>
      const LocationPlace(country: '中国', province: '浙江省', city: '杭州市', district: '西湖区');
}

Future<void> cmdV(WidgetTester t) async {
  await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await t.sendKeyEvent(LogicalKeyboardKey.keyV);
  await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('定位请求回报、粘贴文字与文件', (t) async {
    expect(addr, isNotEmpty, reason: '要 --dart-define=LIMON_ADDR=...');
    // ignore: avoid_print
    print('截图目录 ${shots.path}');
    final loc = FakeLocation();
    debugLocationBackend = loc;
    await (await PlatformStorage.open()).saveCredentials(null);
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
    // 等事件流连上并上报「允许 AI 获取位置」
    await t.pump(const Duration(seconds: 2));

    // 定位：模型调 get_location → 服务器下发 location_call → 回报 → 模型回「结果：用户当前位置…」
    await t.enterText(find.byType(TextField).last, '定位一下我在哪');
    await t.pump();
    await t.tap(find.byTooltip('发送'));
    await waitFor(t, find.textContaining('用户当前位置'), seconds: 40);
    expect(loc.calls, 1);
    await t.pump(const Duration(seconds: 1));
    await shot(t, 'device_01_location');

    // 粘贴文字：按文字插入输入框
    final input = find.byType(TextField).last;
    await t.tap(input);
    await t.pump();
    await Clipboard.setData(const ClipboardData(text: '粘贴的一段文字'));
    await cmdV(t);
    await waitFor(t, find.text('粘贴的一段文字'), seconds: 5);

    // 粘贴文件：加附件（上传）
    final dir = Directory('${Directory.systemTemp.path}/limon_paste')..createSync(recursive: true);
    final file = File('${dir.path}/报价单-测试.txt')..writeAsStringSync('limon 粘贴文件测试');
    expect(await Pasteboard.writeFiles([file.path]), true);
    await cmdV(t);
    await waitFor(t, find.text('报价单-测试.txt'), seconds: 10);
    await t.pump(const Duration(seconds: 2));
    await shot(t, 'device_02_paste_file');

    // 生物识别：查设备能力；Secure Enclave 能在这个（沙盒、自签名）应用里生成密钥（签名要按指纹，这里不做）
    final st = await AppleBiometric.status();
    // ignore: avoid_print
    print('生物识别：${st.kind} ${st.reason}；设置里显示为 ${DevicePlatform.instance?.biometric.info.name}');
    if (st.kind != 'none') {
      final (data, pub) = await AppleBiometric.createKey();
      expect(pub.length, 65);
      expect(pub.first, 4);
      expect(data, isNotEmpty);
    }
  }, semanticsEnabled: false, timeout: const Timeout(Duration(minutes: 3)));
}
