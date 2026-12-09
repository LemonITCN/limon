// 「有新版本」对话框 golden：手机 390×844 与桌面 1280×800，浅色与深色。
// 生成：flutter test --update-goldens test/update_golden_test.dart（图在 test/goldens/update/）。
// 字体同 phase3_golden_test.dart：Lucide 从包里加载，中文用 macOS 系统字体。
@Tags(['golden'])
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:limon/app.dart';
import 'package:limon/platform/updater.dart';
import 'package:limon/state/app_state.dart';
import 'package:limon/state/storage.dart';
import 'package:material_ui/material_ui.dart';

const testFont = 'LimonTestSans';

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

const _notes = '- 会话列表支持按智能体筛选\n- 修复 Windows 上粘贴图片偶尔失败\n- 定时任务可以设置结束日期\n- 设置里可以清除内置浏览器数据';

class _Host extends StatelessWidget {
  const _Host();

  @override
  Widget build(BuildContext context) => const ColoredBox(
        color: Colors.black54,
        child: UpdateDialog(version: '0.1.9', current: '0.1.8', notes: _notes),
      );
}

void main() {
  setUpAll(_loadFonts);

  for (final (name, size, desktop) in [('phone', const Size(390, 844), false), ('desktop', const Size(1280, 800), true)]) {
    for (final dark in [false, true]) {
      testWidgets('有新版本 $name ${dark ? '深色' : '浅色'}', (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final s = AppState(storage: MemoryStorage(), appVersion: '0.1.8')..theme = dark ? ThemePref.dark : ThemePref.light;
        await t.pumpWidget(LimonApp(state: s, desktop: desktop, fontFamily: testFont, fontFallback: const [testFont], home: const _Host()));
        await t.pump(const Duration(milliseconds: 400));
        expect(t.takeException(), isNull);
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/update/update_$name${dark ? '_dark' : ''}.png'));
      });
    }
  }
}
