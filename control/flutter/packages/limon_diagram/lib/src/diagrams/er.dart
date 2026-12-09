// erDiagram：实体属性表 + 关系基数（鸦脚符号）。
import 'dart:math' as math;
import 'dart:ui' show Color, Offset, Rect, Size;

import '../diagram.dart';
import '../geometry.dart';
import '../graph_render.dart';
import '../scene.dart';
import '../source.dart';
import '../style.dart';
import '../text.dart';

class _Attr {
  final String type, name, keys, comment;

  _Attr(this.type, this.name, this.keys, this.comment);
}

class _Entity {
  final String id;
  String label;
  final List<_Attr> attrs = [];
  NodeStyle style = NodeStyle.empty;
  final List<String> classes = [];

  _Entity(this.id) : label = id;
}

/// 基数：zeroOne / one / zeroMany / oneMany
enum _Card { zeroOne, one, zeroMany, oneMany }

class _ERel {
  final String a, b, label;
  final _Card ca, cb;
  final bool identifying;

  _ERel(this.a, this.b, this.ca, this.cb, this.identifying, this.label);
}

class ErModel extends DiagramModel {
  String dir = 'TB';
  final Map<String, _Entity> entities = {};
  final List<_ERel> rels = [];
  final Map<String, NodeStyle> classDefs = {};

  @override
  String get kind => 'er';

  @override
  Scene build(RenderCtx ctx) {
    final t = ctx.theme;
    final fs = ctx.fs;
    final small = fs * 0.9;
    final nodes = <GNode>[];
    for (final e in entities.values) {
      var st = classDefs['default'] ?? NodeStyle.empty;
      for (final c in e.classes) {
        st = st.merge(classDefs[c]);
      }
      st = st.merge(e.style);
      final fill = st.fill ?? t.nodeFill, stroke = st.stroke ?? t.nodeStroke;
      final color = st.color ?? t.nodeText;
      final name = ctx.text(e.label, bold: true);
      final cols = <List<TextBlock>>[[], [], [], []];
      for (final a in e.attrs) {
        cols[0].add(ctx.text(a.type, size: small));
        cols[1].add(ctx.text(a.name, size: small));
        cols[2].add(ctx.text(a.keys, size: small, bold: true));
        cols[3].add(ctx.text(a.comment, size: small, maxWidth: fs * 14));
      }
      const pad = 9.0;
      final colW = [
        for (final c in cols) c.isEmpty ? 0.0 : c.map((b) => b.width).reduce(math.max),
      ];
      final used = [for (final w in colW) w > 0];
      var tableW = 0.0;
      for (var k = 0; k < 4; k++) {
        if (used[k]) tableW += colW[k] + pad * 2;
      }
      final rowH = <double>[
        for (var r = 0; r < e.attrs.length; r++)
          math.max(cols[0][r].height, cols[3][r].height) + 8,
      ];
      final headH = name.height + 14;
      final w = math.max(tableW, name.width + 30);
      // 多出的宽度分给最后一列
      final extra = w - tableW;
      final h = headH + rowH.fold(0.0, (s, x) => s + x);
      nodes.add(GNode(e.id, Size(w, h), (Rect r) {
        final items = <SceneItem>[
          ShapeItem(PathData.rect(r, radius: 3), fill: fill, stroke: stroke, strokeWidth: st.strokeWidth ?? 1.2),
          if (e.attrs.isNotEmpty)
            ShapeItem(PathData.rect(Rect.fromLTRB(r.left, r.top + headH, r.right, r.bottom)),
                fill: t.isDark ? const Color(0xFF181B1E) : const Color(0xFFFFFFFF)),
          name.at(r.center.dx, r.top + headH / 2, color),
        ];
        var y = r.top + headH;
        for (var row = 0; row < e.attrs.length; row++) {
          items.add(ShapeItem(PathData.line(Offset(r.left, y), Offset(r.right, y)), stroke: stroke, strokeWidth: 0.8));
          var x = r.left;
          var lastUsed = 3;
          while (lastUsed > 0 && !used[lastUsed]) {
            lastUsed--;
          }
          for (var k = 0; k < 4; k++) {
            if (!used[k]) continue;
            final cw = colW[k] + pad * 2 + (k == lastUsed ? extra : 0);
            items.add(cols[k][row].at(x + pad, y + rowH[row] / 2, k == 2 ? t.accent : color,
                align: TextAlignH.left));
            if (row == 0 && x > r.left) {
              items.add(ShapeItem(PathData.line(Offset(x, r.top + headH), Offset(x, r.bottom)), stroke: stroke, strokeWidth: 0.8));
            }
            x += cw;
          }
          y += rowH[row];
        }
        items.add(ShapeItem(PathData.rect(r, radius: 3), stroke: stroke, strokeWidth: st.strokeWidth ?? 1.2));
        return (items, Boundary.rect(r));
      }));
    }
    final edges = <GEdge>[
      for (final r in rels)
        GEdge(r.a, r.b,
            label: r.label.isEmpty ? null : ctx.text(r.label, maxWidth: fs * 12),
            color: t.line,
            labelColor: t.text,
            dash: r.identifying ? null : const [6, 4],
            endMarker: MarkerType.none,
            decorate: (pts) => [
                  ..._crow(r.ca, pts.first, startDir(pts), t.line, t.background),
                  ..._crow(r.cb, pts.last, endDir(pts), t.line, t.background),
                ]),
    ];
    final g = renderGraph(GraphSpec(
        dir: dir, nodes: nodes, edges: edges, clusters: const [], labelBg: t.edgeLabelBg, nodesep: fs * 4, ranksep: fs * 4.2));
    return Scene(g.items, g.size, t.background);
  }
}

/// 鸦脚符号：end 为连线端点（贴着实体边），dir 指向实体。
List<SceneItem> _crow(_Card c, Offset end, Offset dir, Color color, Color bg) {
  final n = dir.distance < 1e-6 ? const Offset(0, 1) : dir / dir.distance;
  final p = Offset(-n.dy, n.dx);
  final out = <SceneItem>[];
  ShapeItem line(Offset a, Offset b) => ShapeItem(PathData.line(a, b), stroke: color, strokeWidth: 1.4);
  final many = c == _Card.zeroMany || c == _Card.oneMany;
  if (many) {
    final root = end - n * 14;
    out.add(line(root, end + p * 8));
    out.add(line(root, end - p * 8));
    out.add(line(root, end));
  }
  final barAt = many ? end - n * 17 : end - n * 8;
  if (c == _Card.one) {
    out.add(line(barAt + p * 7, barAt - p * 7));
    final b2 = end - n * 13;
    out.add(line(b2 + p * 7, b2 - p * 7));
  } else if (c == _Card.oneMany) {
    out.add(line(barAt + p * 7, barAt - p * 7));
  } else {
    // zeroOne：一竖 + 圆；zeroMany：圆
    if (c == _Card.zeroOne) out.add(line(barAt + p * 7, barAt - p * 7));
    final cc = end - n * (many ? 23 : 19);
    out.add(ShapeItem(PathData.circle(cc, 5), fill: bg, stroke: color, strokeWidth: 1.4));
  }
  return out;
}

_Card? _cardOf(String s, {required bool left}) {
  switch (s) {
    case '|o':
    case 'o|':
      return _Card.zeroOne;
    case '||':
      return _Card.one;
    case '}o':
    case 'o{':
      return _Card.zeroMany;
    case '}|':
    case '|{':
      return _Card.oneMany;
  }
  return null;
}

const _wordCards = {
  'one or zero': _Card.zeroOne,
  'zero or one': _Card.zeroOne,
  'one or more': _Card.oneMany,
  'one or many': _Card.oneMany,
  'many(1)': _Card.oneMany,
  '1+': _Card.oneMany,
  'zero or more': _Card.zeroMany,
  'zero or many': _Card.zeroMany,
  'many(0)': _Card.zeroMany,
  '0+': _Card.zeroMany,
  'only one': _Card.one,
  '1': _Card.one,
};

ErModel parseEr(Preprocessed pre) {
  final m = ErModel();
  _Entity ent(String raw) {
    var id = raw.trim();
    String? alias;
    final am = RegExp(r'^([^\[\s]+)\s*\[\s*"?(.*?)"?\s*\]$').firstMatch(id);
    if (am != null) {
      id = am[1]!;
      alias = am[2];
    }
    final cls = RegExp(r':::(\w+)$').firstMatch(id);
    if (cls != null) id = id.substring(0, cls.start);
    id = unquote(id);
    final e = m.entities.putIfAbsent(id, () => _Entity(id));
    if (alias != null) e.label = cleanLabel(alias);
    if (cls != null) e.classes.add(cls[1]!);
    return e;
  }

  final relRe = RegExp(r'^(\S+?)\s*(\|o|\|\||\}o|\}\||o\||\|\{)(--|\.\.)(o\||\|\||o\{|\|\{|\|o|\}o|\}\|)\s*(\S+?)\s*:\s*(.*)$');
  final wordRe = RegExp(
      r'^(\S+)\s+(one or zero|zero or one|one or more|one or many|many\(1\)|1\+|zero or more|zero or many|many\(0\)|0\+|only one|1)\s+(to|optionally to)\s+(one or zero|zero or one|one or more|one or many|many\(1\)|1\+|zero or more|zero or many|many\(0\)|0\+|only one|1)\s+(\S+)\s*:\s*(.*)$');
  var i = 1;
  final lines = pre.lines;
  while (i < lines.length) {
    final l = lines[i];
    final s = l.trimmed;
    i++;
    final kw = RegExp(r'^([A-Za-z]+)\b').firstMatch(s)?[1] ?? '';
    if (kw == 'direction') {
      m.dir = s.substring(9).trim().toUpperCase();
      continue;
    }
    if (kw == 'classDef') {
      final dm = RegExp(r'^classDef\s+(\S+)\s+(.*)$').firstMatch(s);
      if (dm != null) {
        for (final n in dm[1]!.split(',')) {
          m.classDefs[n.trim()] = NodeStyle.parse(dm[2]!);
        }
      }
      continue;
    }
    if (kw == 'style') {
      final sm = RegExp(r'^style\s+(\S+)\s+(.*)$').firstMatch(s);
      if (sm != null) ent(sm[1]!).style = NodeStyle.parse(sm[2]!);
      continue;
    }
    if (kw == 'class' && RegExp(r'^class\s+\S+\s+\w+$').hasMatch(s)) {
      final cm = RegExp(r'^class\s+(\S+)\s+(\w+)$').firstMatch(s)!;
      for (final n in cm[1]!.split(',')) {
        ent(n).classes.add(cm[2]!);
      }
      continue;
    }
    if (const ['accTitle', 'accDescr'].contains(kw)) continue;
    final inline = RegExp(r'^([^{]+?)\s*\{\s*(.*?)\s*\}$').firstMatch(s);
    if (inline != null) {
      // 单行写法：A { int id PK }
      final e = ent(inline[1]!);
      final am = _attrRe.firstMatch(inline[2]!);
      if (inline[2]!.isNotEmpty) {
        if (am == null) throw DiagramException('属性格式应为「类型 名字 [PK|FK|UK] ["说明"]」', l.no);
        e.attrs.add(_Attr(_generic(am[1]!), am[2]!, (am[3] ?? '').replaceAll(RegExp(r'\s'), ''), am[4] ?? ''));
      }
      continue;
    }
    if (s.endsWith('{')) {
      final e = ent(s.substring(0, s.length - 1));
      while (i < lines.length && lines[i].trimmed != '}') {
        final a = lines[i].trimmed;
        final am = _attrRe.firstMatch(a);
        if (am == null) throw DiagramException('属性格式应为「类型 名字 [PK|FK|UK] ["说明"]」', lines[i].no);
        e.attrs.add(_Attr(_generic(am[1]!), am[2]!, (am[3] ?? '').replaceAll(RegExp(r'\s'), ''), am[4] ?? ''));
        i++;
      }
      if (i >= lines.length) throw DiagramException('实体「${e.id}」的 { 没有闭合', l.no);
      i++;
      continue;
    }
    final rm = relRe.firstMatch(s);
    if (rm != null) {
      final a = ent(rm[1]!), b = ent(rm[5]!);
      m.rels.add(_ERel(a.id, b.id, _cardOf(rm[2]!, left: true)!, _cardOf(rm[4]!, left: false)!, rm[3] == '--',
          cleanLabel(unquote(rm[6]!))));
      continue;
    }
    final wm = wordRe.firstMatch(s);
    if (wm != null) {
      final a = ent(wm[1]!), b = ent(wm[5]!);
      m.rels.add(_ERel(a.id, b.id, _wordCards[wm[2]]!, _wordCards[wm[4]]!, wm[3] == 'to', cleanLabel(unquote(wm[6]!))));
      continue;
    }
    if (RegExp(r'^[^\s:]+$').hasMatch(s)) {
      ent(s);
      continue;
    }
    throw DiagramException('无法识别「$s」，关系应写成 A ||--o{ B : 标签', l.no);
  }
  return m;
}

String _generic(String s) => s.replaceAllMapped(RegExp(r'~([^~]*)~'), (m) => '<${m[1]}>');

final _attrRe = RegExp(r'^(\S+)\s+(\S+)\s*((?:PK|FK|UK)(?:\s*,\s*(?:PK|FK|UK))*)?\s*(?:"([^"]*)")?\s*$');
