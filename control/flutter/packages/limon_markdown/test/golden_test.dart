import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:limon_markdown/limon_markdown.dart';

import 'test_fonts.dart';

/// 示例文档的 golden：手机 390 宽（字号 15）、桌面 760 宽（字号 14），浅色深色各一张。
/// 生成：flutter test --update-goldens test/golden_test.dart
void main() {
  final sample = File('test/fixtures/sample.md').readAsStringSync();

  setUpAll(loadTestFonts);

  for (final dark in [false, true]) {
    for (final phone in [true, false]) {
      final name = '${phone ? 'phone' : 'desktop'}_${dark ? 'dark' : 'light'}';
      testWidgets('golden $name', (tester) async {
        final width = phone ? 390.0 : 760.0;
        final style = testStyle(dark: dark, fontSize: phone ? 15 : 14);
        final key = GlobalKey();
        Widget app() => Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(),
            child: Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: key,
                child: Container(
                  width: width,
                  color: style.backgroundColor,
                  padding: EdgeInsets.symmetric(horizontal: phone ? 14 : 20, vertical: 16),
                  child: LimonMarkdown(text: sample, style: style),
                ),
              ),
            ),
          ),
        );
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 5000);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(app());
        // SVG 在后台解码
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
        await tester.pump();
        final h = (key.currentContext!.findRenderObject() as RenderBox).size.height;
        tester.view.physicalSize = Size(width, h);
        await tester.pump();
        await expectLater(find.byKey(key), matchesGoldenFile('goldens/$name.png'));
      });
    }
  }

  testWidgets('golden streaming（生成中：未闭合代码块 + 光标）', (tester) async {
    final style = testStyle(dark: false);
    final key = GlobalKey();
    const text = '正在整理：\n\n1. 扫描 `~/Library`\n2. 统计大小\n\n```python\nfor root, dirs, files in os.walk(path):\n    total += sum(';
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 400);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: RepaintBoundary(
          key: key,
          child: Container(
            width: 390,
            color: style.backgroundColor,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
            child: LimonMarkdown(text: text, style: style, streaming: true),
          ),
        ),
      ),
    ));
    await expectLater(find.byKey(key), matchesGoldenFile('goldens/phone_light_streaming.png'));
  });
}
