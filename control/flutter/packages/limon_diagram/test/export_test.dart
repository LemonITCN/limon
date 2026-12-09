// 导出、缓存、主题与大图布局基准。
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:limon_diagram/limon_diagram.dart';

import 'support.dart';

String bigFlowchart(int n, {int seed = 7}) {
  final r = math.Random(seed);
  final b = StringBuffer('flowchart TD\n');
  for (var i = 1; i < n; i++) {
    // 每个节点连到前面某个节点，再随机加一些横向边，并分进若干子图
    final p = math.max(0, i - 1 - r.nextInt(math.min(i, 6)));
    b.writeln('  n$p[节点 $p] --> n$i[节点 $i]');
    if (i % 7 == 0) b.writeln('  n${r.nextInt(i)} -.->|回看| n$i');
  }
  for (var g = 0; g < n ~/ 40; g++) {
    b.writeln('  subgraph 组$g');
    for (var k = 0; k < 6; k++) {
      b.writeln('    n${g * 40 + k * 3 + 1}');
    }
    b.writeln('  end');
  }
  return b.toString();
}

void main() {
  setUpAll(loadTestFont);

  test('PNG 与 SVG 导出', () async {
    final d = Diagram.parse('flowchart LR\n  A[开始] --> B{判断} -->|是| C((结束))');
    final png = await d.toPng(lightTheme(), pixelRatio: 2);
    expect(png.sublist(1, 4), [0x50, 0x4E, 0x47]); // PNG 签名
    final svg = d.toSvg(darkTheme());
    expect(svg, startsWith('<svg'));
    expect(svg, contains('开始'));
    expect(svg, contains('</svg>'));
  });

  test('同一源码 + 主题只布局一次', () {
    const src = 'graph TD\n  缓存A --> 缓存B';
    final a = Diagram.parse(src), b = Diagram.parse(src);
    expect(identical(a, b), isTrue);
    expect(identical(a.layout(lightTheme()), a.layout(lightTheme())), isTrue);
    expect(identical(a.layout(lightTheme()), a.layout(darkTheme())), isFalse);
  });

  test('init 指令主题会生效', () {
    final d = Diagram.parse("%%{init: {'theme': 'forest'}}%%\ngraph TD\n  A-->B");
    expect(d.layout(lightTheme()).theme.nodeFill, DiagramTheme.mermaid('forest')!.nodeFill);
  });

  test('布局基准：几百个节点', () {
    for (final n in [100, 300, 500]) {
      final src = bigFlowchart(n);
      final sw = Stopwatch()..start();
      final l = Diagram.parse(src).layout(lightTheme());
      sw.stop();
      // ignore: avoid_print
      print('flowchart $n 节点：${sw.elapsedMilliseconds} ms，尺寸 ${l.size.width.round()}×${l.size.height.round()}');
      expect(sw.elapsedMilliseconds, lessThan(n <= 300 ? 3000 : 8000));
    }
  });
}
