// flowchart / graph：解析与绘制。
import 'dart:math' as math;
import 'dart:ui' show Rect, Size;

import '../diagram.dart';
import '../geometry.dart';
import '../graph_render.dart';
import '../scene.dart';
import '../shapes.dart';
import '../source.dart';
import '../style.dart';
import '../text.dart';

class FNode {
  final String id;
  String label;
  NodeShape shape = NodeShape.rect;
  bool markdown = false;
  bool explicit = false;
  final List<String> classes = [];
  NodeStyle style = NodeStyle.empty;
  String? subgraph;

  FNode(this.id) : label = id;
}

enum LineKind { solid, dotted, thick, invisible }

class FEdge {
  final String from;
  final String to;
  final String label;
  final LineKind line;
  final MarkerType start;
  final MarkerType end;
  final int length;
  NodeStyle style = NodeStyle.empty;

  FEdge(this.from, this.to, this.label, this.line, this.start, this.end, this.length);
}

class FSubgraph {
  final String id;
  String title;
  String? dir;
  String? parent;
  final List<String> classes = [];
  NodeStyle style = NodeStyle.empty;

  FSubgraph(this.id, this.title);
}

class FlowchartModel extends DiagramModel {
  String dir = 'TB';
  final Map<String, FNode> nodes = {};
  final List<FEdge> edges = [];
  final Map<String, FSubgraph> subgraphs = {};
  final Map<String, NodeStyle> classDefs = {};

  @override
  String get kind => 'flowchart';

  @override
  Scene build(RenderCtx ctx) {
    final t = ctx.theme;
    final fs = ctx.fs;
    final wrapW = fs * 14;
    final padX = fs * 1.05, padY = fs * 0.62;
    final defaultStyle = classDefs['default'];

    final gnodes = <GNode>[];
    for (final n in nodes.values) {
      var st = defaultStyle ?? NodeStyle.empty;
      for (final c in n.classes) {
        st = st.merge(classDefs[c]);
      }
      st = st.merge(n.style);
      final bold = st.bold ?? false, italic = st.italic ?? false;
      final tb = ctx.text(n.label, maxWidth: wrapW, bold: bold, italic: italic);
      final size = shapeSize(n.shape, tb.isEmpty ? Size(0, ctx.m.lineHeight(fs)) : tb.size, padX, padY);
      final fill = st.fill ?? t.nodeFill, stroke = st.stroke ?? t.nodeStroke;
      final textColor = st.color ?? (st.fill != null ? readableOn(st.fill!) : t.nodeText);
      gnodes.add(GNode(n.id, size, (Rect r) {
        final out = drawShape(n.shape, r, fill: fill, stroke: stroke, strokeWidth: st.strokeWidth ?? 1.2, dash: st.dash);
        final items = <SceneItem>[...out.items];
        if (!tb.isEmpty) items.add(tb.at(out.textCenter.dx, out.textCenter.dy, textColor));
        return (items, out.boundary);
      }, cluster: n.subgraph));
    }

    final gedges = <GEdge>[];
    for (final e in edges) {
      final st = e.style;
      final color = st.stroke ?? t.line;
      final width = st.strokeWidth ?? (e.line == LineKind.thick ? 3.0 : 1.4);
      final dash = st.dash ?? (e.line == LineKind.dotted ? const [3.0, 3.0] : null);
      gedges.add(GEdge(
        e.from,
        e.to,
        minlen: e.length,
        label: e.label.isEmpty ? null : ctx.text(e.label, maxWidth: wrapW),
        color: color,
        labelColor: st.color ?? t.text,
        width: width,
        dash: dash,
        startMarker: e.start,
        endMarker: e.end,
        markerSize: e.line == LineKind.thick ? 1.2 : 1,
        invisible: e.line == LineKind.invisible,
      ));
    }

    final gclusters = <GCluster>[];
    for (final s in subgraphs.values) {
      var st = NodeStyle.empty;
      for (final c in s.classes) {
        st = st.merge(classDefs[c]);
      }
      st = st.merge(s.style);
      gclusters.add(GCluster(
        s.id,
        parent: s.parent,
        title: s.title.isEmpty ? null : ctx.text(s.title, maxWidth: wrapW * 1.5, bold: true),
        fill: st.fill ?? t.clusterFill,
        stroke: st.stroke ?? t.clusterStroke,
        titleColor: st.color ?? t.clusterText,
        strokeWidth: st.strokeWidth ?? 1,
        dash: st.dash,
        dir: s.dir,
      ));
    }

    final g = renderGraph(GraphSpec(
      dir: dir,
      nodes: gnodes,
      edges: gedges,
      clusters: gclusters,
      labelBg: t.edgeLabelBg,
      nodesep: math.max(30, fs * 3.2),
      ranksep: math.max(30, fs * 3.4),
    ));
    return Scene(g.items, g.size, t.background);
  }
}

FlowchartModel parseFlowchart(Preprocessed pre) {
  final p = _FlowParser(pre);
  p.run();
  return p.model;
}

class _FlowParser {
  final Preprocessed pre;
  final model = FlowchartModel();
  final List<FSubgraph> stack = [];
  final Map<int, NodeStyle> linkStyles = {};
  NodeStyle? linkDefault;
  final Set<String> claimed = {};
  int anonSub = 0;

  _FlowParser(this.pre);

  void run() {
    final lines = pre.lines;
    final head = lines.first;
    final hm = RegExp(r'^\s*(graph|flowchart|flowchart-elk)\b\s*([A-Za-z]{2})?\s*;?\s*(.*)$', caseSensitive: false)
        .firstMatch(head.text);
    if (hm == null) throw DiagramException('流程图第一行应为 flowchart TD 或 graph LR', head.no);
    if (hm[2] != null) {
      final d = hm[2]!.toUpperCase();
      if (!const ['TB', 'TD', 'BT', 'LR', 'RL'].contains(d)) {
        throw DiagramException('不认识的方向「${hm[2]}」，应为 TB / TD / BT / LR / RL', head.no);
      }
      model.dir = d == 'TD' ? 'TB' : d;
    }
    final statements = <SrcLine>[];
    final rest = hm[3]?.trim() ?? '';
    if (rest.isNotEmpty) statements.addAll(_split(SrcLine(head.no, rest)));
    // 引号跨行时拼起来
    var i = 1;
    while (i < lines.length) {
      var l = lines[i];
      var text = l.text;
      while ('"'.allMatches(text).length.isOdd && i + 1 < lines.length) {
        i++;
        text = '$text\n${lines[i].text}';
      }
      statements.addAll(_split(SrcLine(l.no, text)));
      i++;
    }
    for (final s in statements) {
      _statement(s);
    }
    if (stack.isNotEmpty) {
      throw DiagramException('subgraph「${stack.last.title}」缺少对应的 end', lines.last.no);
    }
    // 连到子图 id 的「节点」其实是子图
    for (final id in model.subgraphs.keys) {
      final n = model.nodes[id];
      if (n != null && !n.explicit) model.nodes.remove(id);
    }
    for (var k = 0; k < model.edges.length; k++) {
      final st = linkStyles[k] ?? linkDefault;
      if (st != null) model.edges[k].style = (linkDefault ?? NodeStyle.empty).merge(linkStyles[k]);
    }
  }

  /// 按分号拆语句（引号、括号内的不拆）。
  List<SrcLine> _split(SrcLine l) {
    final out = <SrcLine>[];
    var q = false;
    var depth = 0;
    var buf = StringBuffer();
    for (final ch in l.text.split('')) {
      if (ch == '"') q = !q;
      if (!q && (ch == '[' || ch == '(' || ch == '{')) depth++;
      if (!q && (ch == ']' || ch == ')' || ch == '}')) depth = math.max(0, depth - 1);
      if (ch == ';' && !q && depth == 0) {
        if (buf.toString().trim().isNotEmpty) out.add(SrcLine(l.no, buf.toString()));
        buf = StringBuffer();
      } else {
        buf.write(ch);
      }
    }
    if (buf.toString().trim().isNotEmpty) out.add(SrcLine(l.no, buf.toString()));
    return out;
  }

  FNode _node(String id) {
    final n = model.nodes.putIfAbsent(id, () => FNode(id));
    if (stack.isNotEmpty && !claimed.contains(id) && !model.subgraphs.containsKey(id)) {
      n.subgraph = stack.last.id;
      claimed.add(id);
    }
    return n;
  }

  void _statement(SrcLine l) {
    final s = l.text.trim();
    if (s.isEmpty) return;
    final kw = RegExp(r'^([A-Za-z]+)\b').firstMatch(s)?[1];
    switch (kw) {
      case 'subgraph':
        _subgraph(s.substring(8).trim(), l.no);
        return;
      case 'end':
        if (s == 'end') {
          if (stack.isEmpty) throw DiagramException('多余的 end', l.no);
          stack.removeLast();
          return;
        }
      case 'direction':
        final d = s.substring(9).trim().toUpperCase();
        if (stack.isNotEmpty) {
          stack.last.dir = d == 'TD' ? 'TB' : d;
        } else {
          model.dir = d == 'TD' ? 'TB' : d;
        }
        return;
      case 'classDef':
        final m = RegExp(r'^classDef\s+(\S+)\s+(.*)$').firstMatch(s);
        if (m == null) throw DiagramException('classDef 格式应为 classDef 名字 样式', l.no);
        final st = NodeStyle.parse(m[2]!);
        for (final name in m[1]!.split(',')) {
          model.classDefs[name.trim()] = (model.classDefs[name.trim()] ?? NodeStyle.empty).merge(st);
        }
        return;
      case 'class':
        final m = RegExp(r'^class\s+(\S+)\s+(\S+)\s*$').firstMatch(s);
        if (m == null) throw DiagramException('class 格式应为 class 节点1,节点2 样式名', l.no);
        for (final id in m[1]!.split(',')) {
          final key = id.trim();
          if (model.subgraphs.containsKey(key)) {
            model.subgraphs[key]!.classes.add(m[2]!);
          } else {
            _node(key).classes.add(m[2]!);
          }
        }
        return;
      case 'style':
        final m = RegExp(r'^style\s+(\S+)\s+(.*)$').firstMatch(s);
        if (m == null) throw DiagramException('style 格式应为 style 节点 样式', l.no);
        final st = NodeStyle.parse(m[2]!);
        if (model.subgraphs.containsKey(m[1])) {
          model.subgraphs[m[1]]!.style = model.subgraphs[m[1]]!.style.merge(st);
        } else {
          final n = _node(m[1]!);
          n.style = n.style.merge(st);
        }
        return;
      case 'linkStyle':
        final m = RegExp(r'^linkStyle\s+(\S+)\s*(?:interpolate\s+\S+\s*)?(.*)$').firstMatch(s);
        if (m == null) throw DiagramException('linkStyle 格式应为 linkStyle 序号 样式', l.no);
        final st = NodeStyle.parse(m[2]!);
        if (m[1] == 'default') {
          linkDefault = (linkDefault ?? NodeStyle.empty).merge(st);
        } else {
          for (final x in m[1]!.split(',')) {
            final k = int.tryParse(x.trim());
            if (k == null) throw DiagramException('linkStyle 的序号「$x」不是数字', l.no);
            linkStyles[k] = (linkStyles[k] ?? NodeStyle.empty).merge(st);
          }
        }
        return;
      case 'click':
      case 'callback':
      case 'accTitle':
      case 'accDescr':
        return;
    }
    if (s.startsWith('accTitle') || s.startsWith('accDescr')) return;
    _chain(s, l.no);
  }

  void _subgraph(String rest, int line) {
    String id, title;
    final m1 = RegExp(r'^([^\s\[]+)\s*\[\s*"?(.*?)"?\s*\]\s*$').firstMatch(rest);
    if (rest.isEmpty) {
      id = '__subgraph${anonSub++}';
      title = '';
    } else if (m1 != null) {
      id = m1[1]!;
      title = m1[2]!;
    } else if (rest.startsWith('"')) {
      title = unquote(rest);
      id = '__subgraph${anonSub++}';
    } else {
      id = rest;
      title = rest;
    }
    final markdown = title.startsWith('`') && title.endsWith('`');
    if (markdown) title = title.substring(1, title.length - 1);
    final sg = model.subgraphs.putIfAbsent(id, () => FSubgraph(id, ''));
    sg.title = cleanLabel(title, markdown: markdown);
    if (stack.isNotEmpty) sg.parent = stack.last.id;
    // 子图 id 若已被当作节点引用，转成子图
    stack.add(sg);
  }

  // ---------- 节点 / 连线链 ----------
  late String _s;
  late int _p;
  late int _line;

  void _chain(String s, int line) {
    _s = s;
    _p = 0;
    _line = line;
    var left = _nodeGroup();
    while (true) {
      _ws();
      if (_p >= _s.length) break;
      final e = _edge();
      if (e == null) {
        throw DiagramException('无法识别「${_s.substring(_p).trim()}」，应为连线（如 --> 、--- 、-.-> 、==>）', line);
      }
      _ws();
      if (_p >= _s.length) throw DiagramException('连线后面缺少目标节点', line);
      final right = _nodeGroup();
      for (final a in left) {
        for (final b in right) {
          model.edges.add(FEdge(a, b, e.label, e.line, e.start, e.end, e.length));
        }
      }
      left = right;
    }
  }

  void _ws() {
    while (_p < _s.length && (_s[_p] == ' ' || _s[_p] == '\n')) {
      _p++;
    }
  }

  List<String> _nodeGroup() {
    final out = <String>[_nodeRef()];
    while (true) {
      final save = _p;
      _ws();
      if (_p < _s.length && _s[_p] == '&') {
        _p++;
        _ws();
        out.add(_nodeRef());
      } else {
        _p = save;
        break;
      }
    }
    return out;
  }

  bool _at(String tok) => _s.startsWith(tok, _p);

  String _nodeRef() {
    final start = _p;
    while (_p < _s.length) {
      final c = _s[_p];
      final n = _p + 1 < _s.length ? _s[_p + 1] : '';
      if (c == ' ' || c == '\n' || '[({&;|'.contains(c)) break;
      if (c == '>' && _p > start) break;
      if (c == ':' && _at(':::')) break;
      if (c == '-' && (n == '-' || n == '.' || n == '>') && _p > start) break;
      if (c == '=' && n == '=' && _p > start) break;
      if (c == '~' && _at('~~~')) break;
      if (c == '<' && (n == '-' || n == '=')) break;
      if (c == '@' && n == '{') break;
      _p++;
    }
    final id = _s.substring(start, _p);
    if (id.isEmpty) {
      throw DiagramException('这里应该是节点名：「${_s.substring(start).trim()}」', _line);
    }
    final node = _node(id);
    _shape(node);
    if (_at(':::')) {
      _p += 3;
      final cs = _p;
      while (_p < _s.length && !' \n;&-=.~<'.contains(_s[_p])) {
        _p++;
      }
      node.classes.add(_s.substring(cs, _p));
    }
    return id;
  }

  static const _shapes = <(String, String, NodeShape)>[
    ('(((', ')))', NodeShape.doubleCircle),
    ('((', '))', NodeShape.circle),
    ('([', '])', NodeShape.stadium),
    ('[[', ']]', NodeShape.subroutine),
    ('[(', ')]', NodeShape.cylinder),
    ('{{', '}}', NodeShape.hexagon),
    ('[/', '/]', NodeShape.parallelogram),
    ('[/', '\\]', NodeShape.trapezoid),
    ('[\\', '\\]', NodeShape.parallelogramAlt),
    ('[\\', '/]', NodeShape.trapezoidAlt),
    ('(', ')', NodeShape.round),
    ('[', ']', NodeShape.rect),
    ('{', '}', NodeShape.diamond),
    ('>', ']', NodeShape.flag),
  ];

  void _shape(FNode node) {
    if (_at('@{')) {
      _atShape(node);
      return;
    }
    for (final (open, close, shape) in _shapes) {
      if (!_at(open)) continue;
      final textStart = _p + open.length;
      String? text;
      var end = -1;
      var md = false;
      var k = textStart;
      while (k < _s.length && _s[k] == ' ') {
        k++;
      }
      if (k < _s.length && _s[k] == '"') {
        final q = _s.indexOf('"', k + 1);
        if (q < 0) throw DiagramException('引号没有闭合', _line);
        var after = q + 1;
        while (after < _s.length && _s[after] == ' ') {
          after++;
        }
        if (!_s.startsWith(close, after)) continue;
        text = _s.substring(k + 1, q);
        end = after + close.length;
        if (text.startsWith('`') && text.endsWith('`') && text.length >= 2) {
          md = true;
          text = text.substring(1, text.length - 1);
        }
      } else {
        final ci = _findClose(textStart, open, close);
        if (ci < 0) continue;
        if (open == '[/' || open == '[\\') {
          // [/ 与 [\ 有两种收尾，取更近的那个
          final other = close == '/]' ? '\\]' : '/]';
          final oi = _s.indexOf(other, textStart);
          if (oi >= 0 && oi < ci) continue;
        }
        text = _s.substring(textStart, ci);
        // 形如 [/ ... /] 与 [/ ... \] 都要试，选第一个能闭合的
        end = ci + close.length;
      }
      node.label = cleanLabel(text, markdown: md);
      node.markdown = md;
      node.shape = shape;
      node.explicit = true;
      _p = end;
      return;
    }
  }

  int _findClose(int from, String open, String close) {
    if (open == '(' || open == '[' || open == '{') {
      // 允许文字里有成对的同类括号
      final o = open, c = close;
      var depth = 0;
      for (var i = from; i < _s.length; i++) {
        if (_s[i] == o) depth++;
        if (_s.startsWith(c, i)) {
          if (depth == 0) return i;
          depth--;
        }
      }
      return -1;
    }
    return _s.indexOf(close, from);
  }

  void _atShape(FNode node) {
    final end = _s.indexOf('}', _p);
    if (end < 0) throw DiagramException('@{ 缺少 }', _line);
    final body = _s.substring(_p + 2, end);
    _p = end + 1;
    for (final m in RegExp(r'(\w+)\s*:\s*("([^"]*)"|[^,]+)').allMatches(body)) {
      final k = m[1]!, v = (m[3] ?? m[2]!).trim();
      if (k == 'label') {
        node.label = cleanLabel(v);
      } else if (k == 'shape') {
        node.shape = _namedShapes[v] ?? NodeShape.rect;
      }
    }
    node.explicit = true;
  }

  _EdgeTok? _edge() {
    final start = _p;
    var startM = MarkerType.none;
    if (_at('<')) {
      startM = MarkerType.arrow;
      _p++;
    } else if ((_at('o') || _at('x')) &&
        (_s.startsWith('--', _p + 1) || _s.startsWith('==', _p + 1) || _s.startsWith('-.', _p + 1))) {
      startM = _s[_p] == 'o' ? MarkerType.circle : MarkerType.cross;
      _p++;
    }
    LineKind kind;
    var label = '';
    int length;
    MarkerType endM = MarkerType.none;

    MarkerType readEnd() {
      if (_p >= _s.length) return MarkerType.none;
      final c = _s[_p];
      if (c == '>') {
        _p++;
        return MarkerType.arrow;
      }
      if ((c == 'o' || c == 'x') && (_p + 1 >= _s.length || ' \n|'.contains(_s[_p + 1]))) {
        _p++;
        return c == 'o' ? MarkerType.circle : MarkerType.cross;
      }
      return MarkerType.none;
    }

    int run(String ch) {
      var n = 0;
      while (_p < _s.length && _s[_p] == ch) {
        _p++;
        n++;
      }
      return n;
    }

    if (_at('~~~')) {
      kind = LineKind.invisible;
      length = math.max(1, run('~') - 2);
    } else if (_at('==')) {
      kind = LineKind.thick;
      final n = run('=');
      endM = readEnd();
      if (endM == MarkerType.none && n == 2 && _p < _s.length && _s[_p] == ' ') {
        // == 文字 ==>
        final close = RegExp(r'\s*={2,}[>ox]?').firstMatch(_s.substring(_p));
        if (close == null) return _fail(start);
        label = _s.substring(_p, _p + close.start).trim();
        _p += close.start;
        _ws();
        final n2 = run('=');
        endM = readEnd();
        length = endM == MarkerType.none ? math.max(1, n2 - 2) : math.max(1, n2 - 1);
      } else {
        length = endM == MarkerType.none ? math.max(1, n - 2) : math.max(1, n - 1);
      }
    } else if (_at('-.')) {
      kind = LineKind.dotted;
      _p++;
      final dots = run('.');
      if (_p < _s.length && _s[_p] == '-') {
        _p++;
        endM = readEnd();
        length = math.max(1, dots);
      } else {
        // -. 文字 .->
        final rest = _s.substring(_p);
        final close = RegExp(r'\s*\.+-[>ox]?').firstMatch(rest);
        if (close == null) return _fail(start);
        label = rest.substring(0, close.start).trim();
        _p += close.start;
        _ws();
        final d2 = run('.');
        _p++; // '-'
        endM = readEnd();
        length = math.max(1, d2);
      }
    } else if (_at('--')) {
      kind = LineKind.solid;
      final n = run('-');
      endM = readEnd();
      if (endM == MarkerType.none && n == 2) {
        // -- 文字 --> / -- 文字 ---
        final rest = _s.substring(_p);
        final close = RegExp(r'\s*(-{2,}[>ox](?=[\s|]|$|[^\-])|-{3,})').firstMatch(rest);
        if (close == null) return _fail(start);
        label = rest.substring(0, close.start).trim();
        _p += close.start;
        _ws();
        final n2 = run('-');
        endM = readEnd();
        length = endM == MarkerType.none ? math.max(1, n2 - 2) : math.max(1, n2 - 1);
      } else {
        length = endM == MarkerType.none ? math.max(1, n - 2) : math.max(1, n - 1);
      }
    } else {
      return _fail(start);
    }
    // |文字|
    final save = _p;
    _ws();
    if (_p < _s.length && _s[_p] == '|') {
      final e = _s.indexOf('|', _p + 1);
      if (e < 0) throw DiagramException('连线文字的 | 没有闭合', _line);
      label = _s.substring(_p + 1, e).trim();
      _p = e + 1;
    } else {
      _p = save;
    }
    var md = false;
    if (label.startsWith('"') && label.endsWith('"') && label.length >= 2) {
      label = label.substring(1, label.length - 1);
      if (label.startsWith('`') && label.endsWith('`') && label.length >= 2) {
        md = true;
        label = label.substring(1, label.length - 1);
      }
    }
    return _EdgeTok(cleanLabel(label, markdown: md), kind, startM, endM, length);
  }

  _EdgeTok? _fail(int start) {
    _p = start;
    return null;
  }
}

class _EdgeTok {
  final String label;
  final LineKind line;
  final MarkerType start;
  final MarkerType end;
  final int length;

  _EdgeTok(this.label, this.line, this.start, this.end, this.length);
}

const _namedShapes = <String, NodeShape>{
  'rect': NodeShape.rect,
  'rectangle': NodeShape.rect,
  'proc': NodeShape.rect,
  'process': NodeShape.rect,
  'rounded': NodeShape.round,
  'event': NodeShape.round,
  'stadium': NodeShape.stadium,
  'pill': NodeShape.stadium,
  'terminal': NodeShape.stadium,
  'subproc': NodeShape.subroutine,
  'subroutine': NodeShape.subroutine,
  'cyl': NodeShape.cylinder,
  'cylinder': NodeShape.cylinder,
  'db': NodeShape.cylinder,
  'database': NodeShape.cylinder,
  'circle': NodeShape.circle,
  'circ': NodeShape.circle,
  'dbl-circ': NodeShape.doubleCircle,
  'double-circle': NodeShape.doubleCircle,
  'diam': NodeShape.diamond,
  'diamond': NodeShape.diamond,
  'decision': NodeShape.diamond,
  'question': NodeShape.diamond,
  'hex': NodeShape.hexagon,
  'hexagon': NodeShape.hexagon,
  'prepare': NodeShape.hexagon,
  'lean-r': NodeShape.parallelogram,
  'in-out': NodeShape.parallelogram,
  'lean-l': NodeShape.parallelogramAlt,
  'out-in': NodeShape.parallelogramAlt,
  'trap-b': NodeShape.trapezoid,
  'priority': NodeShape.trapezoid,
  'trap-t': NodeShape.trapezoidAlt,
  'manual': NodeShape.trapezoidAlt,
  'flag': NodeShape.flag,
  'odd': NodeShape.flag,
  'doc': NodeShape.document,
  'document': NodeShape.document,
  'sm-circ': NodeShape.smallCircle,
  'start': NodeShape.smallCircle,
  'fr-circ': NodeShape.framedCircle,
  'stop': NodeShape.framedCircle,
  'fork': NodeShape.forkBar,
  'join': NodeShape.forkBar,
};
