// mindmap：缩进表示层级，根在中间，分支左右两侧展开。
import 'dart:math' as math;
import 'dart:ui' show Color, Offset, Rect, Size;

import '../diagram.dart';
import '../scene.dart';
import '../shapes.dart';
import '../source.dart';
import '../style.dart';
import '../text.dart';

enum _MShape { plain, rect, round, circle, bang, cloud, hexagon }

class _MNode {
  final String text;
  final _MShape shape;
  final int indent;
  final List<_MNode> children = [];
  _MNode? parent;

  // 布局
  TextBlock? tb;
  Size size = Size.zero;
  double subH = 0;
  Offset c = Offset.zero;
  int branch = 0;
  int depth = 0;
  int side = 1;

  _MNode(this.text, this.shape, this.indent);

  int get leaves => children.isEmpty ? 1 : children.fold(0, (s, c) => s + c.leaves);
}

class MindmapModel extends DiagramModel {
  late _MNode root;

  @override
  String get kind => 'mindmap';

  @override
  Scene build(RenderCtx ctx) {
    final t = ctx.theme;
    final fs = ctx.fs;
    void measure(_MNode n, int depth) {
      n.depth = depth;
      final size = depth == 0 ? fs * 1.15 : (depth == 1 ? fs * 1.0 : fs * 0.93);
      n.tb = ctx.text(n.text, size: size, maxWidth: fs * 14, bold: depth <= 1);
      final tw = n.tb!.width, th = n.tb!.height;
      n.size = switch (n.shape) {
        _MShape.plain => depth == 0 ? Size(tw + 40, th + 26) : (depth == 1 ? Size(tw + 24, th + 14) : Size(tw + 12, th + 10)),
        _MShape.rect || _MShape.round => Size(tw + 24, th + 16),
        _MShape.circle => Size.square(math.max(tw, th) + 28),
        _MShape.bang => Size(tw + 40, th + 30),
        _MShape.cloud => Size(tw + 36, th + 26),
        _MShape.hexagon => Size(tw + 24 + (th + 16) / 2, th + 16),
      };
      for (final c in n.children) {
        measure(c, depth + 1);
      }
    }

    measure(root, 0);
    const vgap = 12.0, hgap = 46.0;
    double subtree(_MNode n) {
      if (n.children.isEmpty) return n.subH = n.size.height;
      var s = 0.0;
      for (final c in n.children) {
        s += subtree(c);
      }
      s += vgap * (n.children.length - 1);
      return n.subH = math.max(n.size.height, s);
    }

    // 分左右
    final right = <_MNode>[], left = <_MNode>[];
    final total = root.leaves;
    var acc = 0;
    for (var i = 0; i < root.children.length; i++) {
      final c = root.children[i];
      c.branch = i;
      if (acc < total / 2 || right.isEmpty) {
        right.add(c);
        acc += c.leaves;
      } else {
        left.add(c);
      }
    }
    void setBranch(_MNode n, int b, int side) {
      n.branch = b;
      n.side = side;
      for (final c in n.children) {
        setBranch(c, b, side);
      }
    }

    for (final c in right) {
      setBranch(c, c.branch, 1);
    }
    for (final c in left) {
      setBranch(c, c.branch, -1);
    }
    double stackH(List<_MNode> ns) {
      var s = 0.0;
      for (final n in ns) {
        s += subtree(n);
      }
      return s + vgap * 2 * math.max(0, ns.length - 1);
    }

    final hr = stackH(right), hl = stackH(left);
    root.c = Offset.zero;
    void place(_MNode n, double top) {
      // n.c.dx 已设；子树纵向居中
      var s = 0.0;
      for (final c in n.children) {
        s += c.subH;
      }
      s += vgap * (n.children.length - 1);
      var y = n.c.dy - s / 2;
      for (final c in n.children) {
        c.c = Offset(n.c.dx + n.side * (n.size.width / 2 + hgap + c.size.width / 2), y + c.subH / 2);
        place(c, y);
        y += c.subH + vgap;
      }
    }

    void placeSide(List<_MNode> ns, double h, int side) {
      var y = -h / 2;
      for (final c in ns) {
        c.c = Offset(side * (root.size.width / 2 + hgap * 1.3 + c.size.width / 2), y + c.subH / 2);
        place(c, y);
        y += c.subH + vgap * 2;
      }
    }

    placeSide(right, hr, 1);
    placeSide(left, hl, -1);

    final all = <_MNode>[];
    void collect(_MNode n) {
      all.add(n);
      n.children.forEach(collect);
    }

    collect(root);
    var minX = double.infinity, minY = double.infinity, maxX = -double.infinity, maxY = -double.infinity;
    for (final n in all) {
      final r = Rect.fromCenter(center: n.c, width: n.size.width, height: n.size.height);
      minX = math.min(minX, r.left);
      minY = math.min(minY, r.top);
      maxX = math.max(maxX, r.right);
      maxY = math.max(maxY, r.bottom);
    }
    final shift = Offset(-minX + 4, -minY + 4);
    final edges = <SceneItem>[], nodes = <SceneItem>[];
    // 根节点用主色柠檬黄（浅色主题的强调色偏暗，根节点仍用亮黄）
    final rootColor = t.accent == const Color(0xFFC9A800) ? const Color(0xFFFFE73C) : t.accent;
    Color colorOf(_MNode n) => n.depth == 0 ? rootColor : t.paletteAt(n.branch + 1);
    for (final n in all) {
      final c = n.c + shift;
      final r = Rect.fromCenter(center: c, width: n.size.width, height: n.size.height);
      final color = colorOf(n);
      if (n.parent != null) {
        final p = n.parent!;
        final pc = p.c + shift;
        final from = Offset(pc.dx + n.side * p.size.width / 2 * (p.depth == 0 ? 0.85 : 1), pc.dy + (p.depth >= 2 && p.shape == _MShape.plain ? p.size.height / 2 : 0));
        final to = Offset(c.dx - n.side * n.size.width / 2, c.dy + (n.depth >= 2 && n.shape == _MShape.plain ? n.size.height / 2 : 0));
        final mx = (from.dx + to.dx) / 2;
        final path = PathData()
          ..moveTo(from.dx, from.dy)
          ..cubicTo(mx, from.dy, mx, to.dy, to.dx, to.dy);
        edges.add(ShapeItem(path, stroke: color, strokeWidth: math.max(1.5, 4.0 - n.depth)));
      }
      final tb = n.tb!;
      final textColor = n.depth == 0 ? t.accentText : (n.depth == 1 || n.shape != _MShape.plain ? readableOn(color) : t.text);
      switch (n.shape) {
        case _MShape.plain:
          if (n.depth == 0) {
            nodes.add(ShapeItem(PathData.rect(r, radius: r.height / 2), fill: rootColor));
          } else if (n.depth == 1) {
            nodes.add(ShapeItem(PathData.rect(r, radius: 8), fill: color));
          } else {
            nodes.add(ShapeItem(PathData.line(r.bottomLeft, r.bottomRight), stroke: color, strokeWidth: math.max(1.5, 4.0 - n.depth)));
          }
        case _MShape.rect:
          nodes.add(ShapeItem(PathData.rect(r, radius: 2), fill: color));
        case _MShape.round:
          nodes.add(ShapeItem(PathData.rect(r, radius: 8), fill: color));
        case _MShape.circle:
          nodes.add(ShapeItem(PathData.ellipse(r), fill: color));
        case _MShape.hexagon:
          nodes.addAll(drawShape(NodeShape.hexagon, r, fill: color, stroke: color).items);
        case _MShape.cloud:
          nodes.add(ShapeItem(_cloud(r), fill: color));
        case _MShape.bang:
          nodes.add(ShapeItem(_bang(r), fill: color));
      }
      nodes.add(tb.at(c.dx, c.dy, n.depth == 0 ? readableOn(rootColor) : textColor));
    }
    return Scene([...edges, ...nodes], Size(maxX - minX + 8, maxY - minY + 8), t.background);
  }
}

PathData _cloud(Rect r) {
  final p = PathData();
  final bumps = 4;
  final w = r.width, h = r.height;
  p.moveTo(r.left + w * 0.1, r.bottom - h * 0.15);
  // 上沿若干圆弧
  for (var i = 0; i < bumps; i++) {
    final x = r.left + w * (0.1 + 0.8 * (i + 1) / bumps);
    p.arcTo(w * 0.12, h * 0.3, x, r.top + h * 0.2 + (i.isEven ? 0 : h * 0.05), sweep: true);
  }
  p.arcTo(w * 0.1, h * 0.35, r.right - w * 0.1, r.bottom - h * 0.15, sweep: true);
  for (var i = bumps - 1; i >= 0; i--) {
    final x = r.left + w * (0.1 + 0.8 * i / bumps);
    p.arcTo(w * 0.12, h * 0.3, x, r.bottom - h * 0.15, sweep: true);
  }
  return p..close();
}

PathData _bang(Rect r) {
  final pts = <Offset>[];
  const n = 14;
  for (var i = 0; i < n * 2; i++) {
    final a = i / (n * 2) * math.pi * 2;
    final k = i.isEven ? 1.0 : 0.8;
    pts.add(r.center + Offset(math.cos(a) * r.width / 2 * k, math.sin(a) * r.height / 2 * k));
  }
  return PathData.polygon(pts);
}

MindmapModel parseMindmap(Preprocessed pre) {
  final m = MindmapModel();
  final stack = <_MNode>[];
  _MNode? root;
  for (final l in pre.lines.skip(1)) {
    final raw = l.text;
    final s = raw.trim();
    if (s.isEmpty) continue;
    if (s.startsWith('::icon') || s.startsWith(':::')) continue;
    final indent = raw.length - raw.trimLeft().length;
    final node = _parseNode(s, indent, l.no);
    if (root == null) {
      root = node;
      stack.add(node);
      continue;
    }
    while (stack.isNotEmpty && stack.last.indent >= indent) {
      stack.removeLast();
    }
    if (stack.isEmpty) throw DiagramException('思维导图只能有一个根节点（缩进要比根更深）', l.no);
    node.parent = stack.last;
    stack.last.children.add(node);
    stack.add(node);
  }
  if (root == null) throw DiagramException('思维导图没有内容', pre.lines.first.no);
  m.root = root;
  return m;
}

_MNode _parseNode(String s, int indent, int line) {
  var str = s.replaceFirst(RegExp(r':::.*$'), '').trim();
  const shapes = <(String, String, _MShape)>[
    ('((', '))', _MShape.circle),
    ('))', '((', _MShape.bang),
    (')', '(', _MShape.cloud),
    ('{{', '}}', _MShape.hexagon),
    ('(', ')', _MShape.round),
    ('[', ']', _MShape.rect),
  ];
  for (final (o, c, shape) in shapes) {
    final i = str.indexOf(o);
    if (i < 0 || !str.endsWith(c)) continue;
    final idPart = str.substring(0, i);
    if (idPart.contains(' ')) continue;
    var text = str.substring(i + o.length, str.length - c.length).trim();
    if (text.startsWith('"') && text.endsWith('"') && text.length >= 2) text = text.substring(1, text.length - 1);
    var md = false;
    if (text.startsWith('`') && text.endsWith('`') && text.length >= 2) {
      md = true;
      text = text.substring(1, text.length - 1);
    }
    return _MNode(cleanLabel(text, markdown: md), shape, indent);
  }
  if (str.startsWith('"') && str.endsWith('"') && str.length >= 2) str = str.substring(1, str.length - 1);
  return _MNode(cleanLabel(str), _MShape.plain, indent);
}
