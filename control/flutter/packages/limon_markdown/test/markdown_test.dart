import 'package:material_ui/material_ui.dart' show SelectionArea, DefaultMaterialLocalizations;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:limon_markdown/limon_markdown.dart';
import 'package:limon_markdown/src/chunker.dart';
import 'package:limon_markdown/src/code_block.dart';
import 'package:limon_markdown/src/context.dart';
import 'package:limon_markdown/src/cursor.dart';
import 'package:limon_markdown/src/inline.dart';
import 'package:limon_markdown/src/widget.dart';

Widget host(Widget child, {double width = 400}) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(),
    child: Align(alignment: Alignment.topLeft, child: SizedBox(width: width, child: child)),
  ),
);

Future<void> pumpMd(
  WidgetTester tester,
  String text, {
  bool streaming = false,
  LimonMermaidBuilder? mermaid,
  ValueChanged<String>? onOpenHtml,
  ValueChanged<String>? onTapLink,
  ValueChanged<String>? onCopy,
  ValueChanged<LimonMarkdownGraphic>? onOpenImage,
  LimonImageBuilder? imageBuilder,
}) async {
  await tester.pumpWidget(host(LimonMarkdown(
    text: text,
    streaming: streaming,
    style: LimonMarkdownStyle.light(),
    mermaidBuilder: mermaid,
    onOpenHtml: onOpenHtml,
    onTapLink: onTapLink,
    onCopy: onCopy,
    onOpenImage: onOpenImage,
    imageBuilder: imageBuilder,
  )));
}

/// 页面上所有 Text.rich / Text 的纯文字拼起来。
String allText(WidgetTester tester) {
  return tester
      .widgetList<RichText>(find.byType(RichText))
      .map((r) => r.text.toPlainText())
      .join('\n');
}

List<String> kinds(String text, {bool streaming = false}) {
  final r = buildMarkdownBlocks(MdContext(LimonMarkdownStyle.light()), text, streaming: streaming);
  return r.blocks.map((b) => b.kind).toList();
}

void main() {
  group('块结构', () {
    test('标题、段落、列表、引用、分隔线、表格、代码、公式', () {
      expect(
        kinds('# 标题\n\n段落\n\n- a\n- b\n\n1. x\n\n> 引用\n\n---\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```js\nx\n```\n\n\$\$\nx^2\n\$\$'),
        ['h1', 'p', 'ul', 'ol', 'blockquote', 'hr', 'table', 'code', 'math'],
      );
    });

    test('特殊代码块：没给钩子时退回普通代码块', () {
      expect(kinds('```mermaid\ngraph TD\nA-->B\n```'), ['code']);
      expect(kinds('```html\n<p>hi</p>\n```'), ['code']);
      expect(kinds('```svg\n<svg></svg>\n```'), ['svg']);
      expect(kinds('```xml\n<svg width="1" height="1"></svg>\n```'), ['svg']);
      expect(kinds('```xml\n<a/>\n```'), ['code']);
    });

    test('段落中间的 \$\$x\$\$ 不当块级公式', () {
      expect(kinds('\$\$x\$\$ 是行内的'), ['p']);
      expect(kinds('\$\$x\$\$'), ['math']);
      expect(kinds(r'\[x+1\]'), ['math']);
    });
  });

  group('嵌套列表', () {
    testWidgets('有序列表套无序列表再套一层，编号与符号正确', (tester) async {
      await pumpMd(tester, '3. 第一\n4. 第二\n   - 子项\n     - 孙项\n5. 第三');
      final t = allText(tester);
      expect(t, contains('3.'));
      expect(t, contains('4.'));
      expect(t, contains('5.'));
      expect(t, contains('◦'));
      expect(t, contains('▪'));
      expect(find.text('孙项', findRichText: true), findsOneWidget);
    });

    testWidgets('任务列表显示勾选框，不显示 [x] 原文', (tester) async {
      await pumpMd(tester, '- [x] 完成\n- [ ] 未完成');
      final icons = tester.widgetList<Icon>(find.byType(Icon)).toList();
      expect(icons.length, 2);
      expect(allText(tester), isNot(contains('[x]')));
    });
  });

  group('表格', () {
    testWidgets('列数、表头加粗、列对齐', (tester) async {
      await pumpMd(tester, '| 名称 | 大小 | 状态 |\n|:---|---:|:---:|\n| a | 1 GB | 好 |\n| b | 2 GB |');
      final table = tester.widget<Table>(find.byType(Table));
      expect(table.children.length, 3);
      expect(table.children.every((r) => r.children.length == 3), isTrue);
      final cells = tester.widgetList<MdInlineText>(find.byType(MdInlineText)).toList();
      expect(cells[0].style.fontWeight, FontWeight.w600);
      expect(cells[1].textAlign, TextAlign.right);
      expect(cells[2].textAlign, TextAlign.center);
      expect(cells[3].style.fontWeight, FontWeight.w400);
      // 表格放在横向滚动里
      expect(find.ancestor(of: find.byType(Table), matching: find.byType(SingleChildScrollView)), findsOneWidget);
    });
  });

  group('公式', () {
    testWidgets('四种写法', (tester) async {
      await pumpMd(tester, '行内 \$a+b\$ 与 \\(c^2\\)。\n\n\$\$\n\\frac{1}{2}\n\$\$\n\n\\[\nx\n\\]');
      expect(find.byType(Math), findsNWidgets(4));
    });

    testWidgets('金额不当公式', (tester) async {
      await pumpMd(tester, '价格从 \$5 涨到 \$10 了');
      expect(find.byType(Math), findsNothing);
      expect(allText(tester), contains('\$5 涨到 \$10'));
    });

    testWidgets('解析失败显示原文', (tester) async {
      await pumpMd(tester, '错误 \$\\frac{1}{\$ 结束');
      expect(allText(tester), contains('\\frac{1}{'));
    });
  });

  group('流式', () {
    testWidgets('没闭合的代码块照常显示，末尾有光标', (tester) async {
      await pumpMd(tester, '说明：\n\n```dart\nvoid main() {\n  print(1);', streaming: true);
      final block = tester.widget<MdCodeBlock>(find.byType(MdCodeBlock));
      expect(block.open, isTrue);
      expect(block.code, contains('print(1);'));
      expect(find.byType(BlinkCursor), findsOneWidget);
    });

    testWidgets('光标跟在最后一段文字后面', (tester) async {
      await pumpMd(tester, '第一段\n\n- 项一\n- 项二正在写', streaming: true);
      final last = tester.widgetList<MdInlineText>(find.byType(MdInlineText)).last;
      expect(last.cursor, isTrue);
      expect(find.byType(BlinkCursor), findsOneWidget);
    });

    testWidgets('写完后不再有光标', (tester) async {
      await pumpMd(tester, '完成了');
      expect(find.byType(BlinkCursor), findsNothing);
    });

    test('还没写完的表格行先不显示', () {
      expect(tidyStreamingTail('表：\n\n| a | b |\n|---|---|\n| 1 | 2'), '表：\n\n| a | b |\n|---|---|');
      // 只有表头、分隔行还没来
      expect(tidyStreamingTail('表：\n\n| a | b |\n'), '表：\n');
      expect(tidyStreamingTail('代码：\n\n``'), '代码：\n');
      expect(tidyStreamingTail('普通文字'), '普通文字');
    });

    test('没闭合的公式块不报错', () {
      expect(kinds('\$\$\n\\sum_{i=1}', streaming: true), ['math', 'cursor']);
    });

    testWidgets('追加文字时前面的块复用同一个控件', (tester) async {
      const head = '# 标题\n\n第一段文字。\n\n```py\nprint(1)\n```\n\n';
      await pumpMd(tester, '$head第二段', streaming: true);
      final before = tester.widget<MdCodeBlock>(find.byType(MdCodeBlock));
      await pumpMd(tester, '$head第二段继续写', streaming: true);
      final after = tester.widget<MdCodeBlock>(find.byType(MdCodeBlock));
      expect(identical(before, after), isTrue);
    });
  });

  testWidgets('行内代码画圆角底色', (tester) async {
    await pumpMd(tester, '运行 `ls -la` 查看');
    expect(find.byType(CustomPaint), paints..rrect(color: LimonMarkdownStyle.light().codeBackgroundColor));
  });

  group('切段', () {
    test('代码块里的空行不切', () {
      final c = splitChunks('a\n\n```\nx\n\ny\n```\n\nb');
      expect(c.map((e) => e.text).toList(), ['a', '```\nx\n\ny\n```', 'b']);
    });

    test('缩进续行不切', () {
      final c = splitChunks('- a\n\n  续行\n- b\n\nc');
      expect(c.length, 2);
    });

    test('有链接引用定义时整篇一起', () {
      expect(splitChunks('见 [文档][1]\n\n[1]: https://a.b').length, 1);
    });

    test('没闭合的代码块标记 openFence', () {
      final c = splitChunks('a\n\n```js\nx');
      expect(c.last.openFence, isTrue);
    });
  });

  group('钩子', () {
    testWidgets('mermaid 交给调用方画，可切源码', (tester) async {
      String? got;
      await pumpMd(tester, '```mermaid\ngraph TD\nA-->B\n```', mermaid: (code) {
        got = code;
        return const SizedBox(width: 50, height: 20, key: ValueKey('diagram'));
      });
      expect(got, 'graph TD\nA-->B');
      expect(find.byKey(const ValueKey('diagram')), findsOneWidget);
      expect(find.text('流程图'), findsOneWidget);
      await tester.tap(find.text('源码'));
      await tester.pump();
      expect(find.byKey(const ValueKey('diagram')), findsNothing);
      expect(find.text('预览'), findsOneWidget);
    });

    testWidgets('点图形块交给调用方打开查看器', (tester) async {
      LimonMarkdownGraphic? opened;
      await pumpMd(
        tester,
        '```mermaid\ngraph TD\n```',
        mermaid: (code) => const SizedBox(width: 50, height: 20, key: ValueKey('diagram')),
        onOpenImage: (g) => opened = g,
      );
      await tester.tap(find.byKey(const ValueKey('diagram')));
      expect(opened, const LimonMarkdownGraphic.mermaid('graph TD'));
    });

    testWidgets('图片交给 imageBuilder，点击回调', (tester) async {
      LimonMarkdownGraphic? opened;
      await pumpMd(
        tester,
        '![截图](https://a.b/c.png)',
        imageBuilder: (url, alt) => SizedBox(width: 40, height: 30, key: ValueKey('img:$url:$alt')),
        onOpenImage: (g) => opened = g,
      );
      await tester.tap(find.byKey(const ValueKey('img:https://a.b/c.png:截图')));
      expect(opened, const LimonMarkdownGraphic.image('https://a.b/c.png', alt: '截图'));
    });

    testWidgets('SVG 块用 flutter_svg 画', (tester) async {
      await pumpMd(tester, '```svg\n<svg xmlns="http://www.w3.org/2000/svg" width="20" height="10"><rect width="20" height="10"/></svg>\n```');
      expect(find.byType(SvgPicture), findsOneWidget);
      expect(find.text('SVG'), findsOneWidget);
    });

    testWidgets('HTML 块「预览」回调', (tester) async {
      String? html;
      await pumpMd(tester, '```html\n<p>hi</p>\n```', onOpenHtml: (c) => html = c);
      expect(find.text('HTML 预览'), findsOneWidget);
      await tester.tap(find.text('预览'));
      expect(html, '<p>hi</p>');
    });

    testWidgets('链接点击回调', (tester) async {
      String? url;
      await pumpMd(tester, '[链接](https://limon.example)', onTapLink: (u) => url = u);
      await tester.tapAt(tester.getTopLeft(find.text('链接', findRichText: true)) + const Offset(8, 8));
      expect(url, 'https://limon.example');
    });

    testWidgets('复制写入剪贴板并回调', (tester) async {
      final log = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        log.add(call);
        return null;
      });
      String? copied;
      await pumpMd(tester, '```sh\nls -la\n```', onCopy: (t) => copied = t);
      await tester.tap(find.text('复制'));
      expect(copied, 'ls -la');
      expect(log.any((c) => c.method == 'Clipboard.setData' && (c.arguments as Map)['text'] == 'ls -la'), isTrue);
    });
  });

  testWidgets('SelectionArea 里全选复制：包含正文与代码，不含按钮文字', (tester) async {
    String? clip;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clip = (call.arguments as Map)['text'] as String;
      return null;
    });
    await tester.pumpWidget(Localizations(
      locale: const Locale('en'),
      delegates: const [DefaultMaterialLocalizations.delegate, DefaultWidgetsLocalizations.delegate],
      child: host(Overlay(initialEntries: [
        OverlayEntry(
          builder: (_) => SelectionArea(
            child: LimonMarkdown(text: '第一段 `code`\n\n第二段\n\n```js\nlet a = 1\n```', style: LimonMarkdownStyle.light()),
          ),
        ),
      ])),
    ));
    await tester.pump();
    final region = tester.state<SelectableRegionState>(find.byType(SelectableRegion));
    region.selectAll(SelectionChangedCause.keyboard);
    await tester.pump();
    // ignore: deprecated_member_use
    region.copySelection(SelectionChangedCause.keyboard);
    await tester.pump();
    expect(clip, isNotNull);
    expect(clip, contains('第一段'));
    expect(clip, contains('code'));
    expect(clip, contains('第二段'));
    expect(clip, contains('let a = 1'));
    expect(clip, isNot(contains('复制')));
    expect(clip, isNot(contains('￼')));
  });
}
