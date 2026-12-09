// 解析测试：每种图若干正常用例与错误用例。
import 'package:flutter_test/flutter_test.dart';
import 'package:limon_diagram/limon_diagram.dart';
import 'package:limon_diagram/src/diagrams/flowchart.dart';
import 'package:limon_diagram/src/geometry.dart';
import 'package:limon_diagram/src/shapes.dart';

import 'samples.dart';
import 'support.dart';

FlowchartModel flow(String s) => Diagram.parse(s).model as FlowchartModel;

void expectError(String src, {int? line, String? has}) {
  try {
    Diagram.parse(src);
    fail('应当报错：$src');
  } on DiagramException catch (e) {
    if (line != null) expect(e.line, line, reason: e.toString());
    if (has != null) expect(e.message, contains(has));
  }
}

void main() {
  setUpAll(loadTestFont);

  group('识别图类型', () {
    test('所有示例都能解析', () {
      final kinds = <String>{};
      for (final e in goldenSamples.entries) {
        kinds.add(Diagram.parse(e.value).kind);
      }
      expect(kinds, containsAll([
        'flowchart', 'sequence', 'class', 'state', 'er', 'gantt', 'pie', 'mindmap', 'timeline', 'journey',
        'quadrant', 'gitGraph',
      ]));
    });
    test('不认识的图', () => expectError('zenuml\n  A.b()', line: 1, has: '不支持'));
    test('空内容', () => expectError('   \n %% 只有注释\n'));
    test('init 指令里的主题', () {
      final d = Diagram.parse("%%{init: {'theme': 'dark', 'themeVariables': {'primaryColor': '#ff0000'}}}%%\ngraph TD\nA-->B");
      expect(d.themeName, 'dark');
    });
    test('front matter 标题', () {
      final d = Diagram.parse('---\ntitle: 你好\n---\nflowchart LR\nA-->B');
      expect(d.title, '你好');
    });
  });

  group('flowchart', () {
    test('方向与节点形状', () {
      final m = flow('''
flowchart RL
  a[矩形] --> b(圆角) --> c([体育场]) --> d[[子程序]] --> e[(圆柱)]
  f((圆)) --> g{菱形} --> h{{六边形}} --> i[/平行/] --> j[\\反平行\\]
  k[/梯形\\] --> l[\\倒梯形/] --> m>旗形] --> n(((双圆)))
''');
      expect(m.dir, 'RL');
      final shapes = {for (final n in m.nodes.values) n.id: n.shape};
      expect(shapes['a'], NodeShape.rect);
      expect(shapes['b'], NodeShape.round);
      expect(shapes['c'], NodeShape.stadium);
      expect(shapes['d'], NodeShape.subroutine);
      expect(shapes['e'], NodeShape.cylinder);
      expect(shapes['f'], NodeShape.circle);
      expect(shapes['g'], NodeShape.diamond);
      expect(shapes['h'], NodeShape.hexagon);
      expect(shapes['i'], NodeShape.parallelogram);
      expect(shapes['j'], NodeShape.parallelogramAlt);
      expect(shapes['k'], NodeShape.trapezoid);
      expect(shapes['l'], NodeShape.trapezoidAlt);
      expect(shapes['m'], NodeShape.flag);
      expect(shapes['n'], NodeShape.doubleCircle);
      expect(m.nodes['b']!.label, '圆角');
      expect(m.edges.length, 11);
    });
    test('连线种类、长度、文字', () {
      final m = flow('''
graph TD
  A --> B
  A --- C
  A -.-> D
  A ==> E
  A --o F
  A --x G
  A <--> H
  A ~~~ I
  A ---> J
  A -->|标签| K
  A -- 文字 --> L
  A -. 虚线文字 .-> M
  A == 粗线文字 ==> N
  A -..-> O
''');
      final e = {for (final x in m.edges) x.to: x};
      expect(e['B']!.end, MarkerType.arrow);
      expect(e['C']!.end, MarkerType.none);
      expect(e['D']!.line, LineKind.dotted);
      expect(e['E']!.line, LineKind.thick);
      expect(e['F']!.end, MarkerType.circle);
      expect(e['G']!.end, MarkerType.cross);
      expect(e['H']!.start, MarkerType.arrow);
      expect(e['I']!.line, LineKind.invisible);
      expect(e['J']!.length, 2);
      expect(e['K']!.label, '标签');
      expect(e['L']!.label, '文字');
      expect(e['M']!.label, '虚线文字');
      expect(e['M']!.line, LineKind.dotted);
      expect(e['N']!.label, '粗线文字');
      expect(e['O']!.length, 2);
    });
    test('链式与 &', () {
      final m = flow('flowchart LR\n  A & B --> C & D --> E');
      expect(m.edges.map((e) => '${e.from}${e.to}').toList(), ['AC', 'AD', 'BC', 'BD', 'CE', 'DE']);
    });
    test('分号分隔、注释、引号与 <br>、Markdown 字符串', () {
      final m = flow('graph TD;A["含 ; 的(括号)文字"]-->B;%% 注释\nB-->C["第一行<br/>第二行"]\nD["`**粗体** 和 *斜体*`"]');
      expect(m.nodes['A']!.label, '含 ; 的(括号)文字');
      expect(m.nodes['C']!.label, '第一行\n第二行');
      expect(m.nodes['D']!.label, '粗体 和 斜体');
    });
    test('subgraph 嵌套、方向、连到子图', () {
      final m = flow('''
flowchart LR
  subgraph 外层 [外层标题]
    direction TB
    subgraph inner
      x --> y
    end
    z
  end
  y --> w
  外层 --> w
''');
      expect(m.subgraphs['外层']!.title, '外层标题');
      expect(m.subgraphs['外层']!.dir, 'TB');
      expect(m.subgraphs['inner']!.parent, '外层');
      expect(m.nodes['x']!.subgraph, 'inner');
      expect(m.nodes['z']!.subgraph, '外层');
      expect(m.nodes.containsKey('外层'), isFalse);
      expect(m.nodes['w']!.subgraph, isNull);
    });
    test('classDef / class / ::: / style / linkStyle', () {
      final m = flow('''
flowchart TD
  A:::hot --> B
  classDef hot fill:#f96,stroke:#333,stroke-width:4px
  class B hot
  style A color:#fff
  linkStyle 0 stroke:#ff3,stroke-width:2px
''');
      expect(m.nodes['A']!.classes, ['hot']);
      expect(m.nodes['B']!.classes, ['hot']);
      expect(m.classDefs['hot']!.strokeWidth, 4);
      expect(m.nodes['A']!.style.color, isNotNull);
      expect(m.edges[0].style.strokeWidth, 2);
    });
    test('错误：缺 end、多余 end、坏连线、坏方向', () {
      expectError('flowchart TD\n  subgraph a\n  x-->y', has: 'end');
      expectError('flowchart TD\n  x-->y\n  end', line: 3);
      expectError('flowchart TD\n  A --> B\n  A -> B', line: 3);
      expectError('flowchart XY\n  A-->B', line: 1);
      expectError('flowchart TD\n  A --> ', line: 2);
      expectError('flowchart TD\n  A["没闭合 --> B', line: 2);
    });
  });

  group('sequence', () {
    test('参与者、消息、块', () {
      final d = Diagram.parse('''
sequenceDiagram
  participant A as 甲
  actor B
  A->>+B: 你好
  B-->>-A: 好
  A-)B: 异步
  A-xB: 失败
  loop 每分钟
    A->>A: 自调用
  end
  Note over A,B: 说明
''');
      expect(d.kind, 'sequence');
      expect(d.layout(lightTheme()).size.width, greaterThan(100));
    });
    test('错误', () {
      expectError('sequenceDiagram\n  A->>B: hi\n  loop x\n  A->>B: y', has: 'end');
      expectError('sequenceDiagram\n  A 说 B', line: 2);
      expectError('sequenceDiagram\n  else 没有块', line: 2);
    });
  });

  group('class / state / er', () {
    test('类图关系与成员', () {
      final d = Diagram.parse('classDiagram\n  A <|-- B\n  A *-- C\n  A o-- D\n  A ..> E\n  A : +int x\n  A : +f()\n');
      expect(d.kind, 'class');
      expect(d.layout(lightTheme()).size.height, greaterThan(100));
    });
    test('类图错误', () => expectError('classDiagram\n  class A {\n  +x', has: '没有闭合'));
    test('状态图', () {
      final d = Diagram.parse('stateDiagram-v2\n  [*] --> A\n  state A {\n    [*] --> B\n  }\n  A --> [*]');
      expect(d.kind, 'state');
    });
    test('状态图错误', () {
      expectError('stateDiagram\n  state A {\n  B --> C', has: '没有闭合');
      expectError('stateDiagram\n  --', line: 2);
    });
    test('ER 图', () {
      final d = Diagram.parse('erDiagram\n  A ||--o{ B : has\n  A { int id PK }');
      expect(d.kind, 'er');
    });
    test('ER 错误', () => expectError('erDiagram\n  A ->> B', line: 2));
  });

  group('其他图', () {
    test('甘特图日期计算', () {
      final d = Diagram.parse('gantt\n  dateFormat YYYY-MM-DD\n  section S\n  a :a1, 2024-01-01, 3d\n  b :after a1, 2d');
      expect(d.kind, 'gantt');
      expectError('gantt\n  dateFormat YYYY-MM-DD\n  a :2024/01/01, 3d', line: 3);
      expectError('gantt\n  a :after x, 3d', has: 'after');
    });
    test('饼图', () {
      expect(Diagram.parse('pie\n "a" : 1\n "b" : 2').kind, 'pie');
      expectError('pie\n "a" : 一', line: 2);
      expectError('pie title 空', has: '没有');
    });
    test('思维导图', () {
      expect(Diagram.parse('mindmap\n  root\n    a\n    b').kind, 'mindmap');
      expectError('mindmap\n    root\n  另一个根', line: 3);
    });
    test('时间线、旅程、象限、git', () {
      expect(Diagram.parse('timeline\n  2020 : a : b').kind, 'timeline');
      expect(Diagram.parse('journey\n  section s\n  t: 3: me').kind, 'journey');
      expectError('journey\n  t: 9: me', has: '1 到 5');
      expect(Diagram.parse('quadrantChart\n  a: [0.1, 0.2]').kind, 'quadrant');
      expectError('quadrantChart\n  a: [2, 0.2]', line: 2);
      expect(Diagram.parse('gitGraph\n  commit\n  branch d\n  commit\n  checkout main\n  merge d').kind, 'gitGraph');
      expectError('gitGraph\n  commit\n  checkout 不存在', line: 3);
      expectError('gitGraph\n  commit\n  merge main', line: 3);
    });
  });
}
