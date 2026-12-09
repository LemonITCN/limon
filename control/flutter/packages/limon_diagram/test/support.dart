// 测试公用：加载真字体（避免 golden 里出现方块字）与 golden 截图辅助。
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:limon_diagram/limon_diagram.dart';

const testFontFamily = 'DiagramTestFont';

/// 本机字体候选：需同时含中文与拉丁字形。
const _fontCandidates = [
  '/Library/Fonts/Arial Unicode.ttf',
  '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
  '/System/Library/Fonts/Hiragino Sans GB.ttc',
  '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
  '/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc',
  'C:/Windows/Fonts/msyh.ttc',
];

bool fontLoaded = false;

Future<void> loadTestFont() async {
  if (fontLoaded) return;
  for (final p in _fontCandidates) {
    final f = File(p);
    if (!f.existsSync()) continue;
    final bytes = await f.readAsBytes();
    final loader = FontLoader(testFontFamily)..addFont(Future.value(ByteData.view(bytes.buffer)));
    await loader.load();
    fontLoaded = true;
    return;
  }
}

const testStyle = TextStyle(fontFamily: testFontFamily, fontSize: 14);

DiagramTheme lightTheme() => DiagramTheme.light(testStyle);
DiagramTheme darkTheme() => DiagramTheme.dark(testStyle);

/// 渲染一张 golden：test/goldens/名字_light.png 与 _dark.png。
Future<void> goldenPair(WidgetTester tester, String name, String source) async {
  for (final dark in [false, true]) {
    final d = Diagram.parse(source);
    final theme = dark ? darkTheme() : lightTheme();
    final size = d.layout(theme).size;
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = Size(size.width.ceilToDouble() * 2, size.height.ceilToDouble() * 2);
    final key = GlobalKey();
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: RepaintBoundary(key: key, child: DiagramView(diagram: d, theme: theme, paintBackground: true)),
      ),
    ));
    await expectLater(find.byKey(key), matchesGoldenFile('goldens/${name}_${dark ? 'dark' : 'light'}.png'));
  }
  tester.view.resetPhysicalSize();
  tester.view.resetDevicePixelRatio();
}
