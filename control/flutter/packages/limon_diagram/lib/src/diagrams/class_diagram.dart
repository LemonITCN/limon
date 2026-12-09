// classDiagram：解析与绘制。
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import '../diagram.dart';
import '../geometry.dart';
import '../graph_render.dart';
import '../scene.dart';
import '../source.dart';
import '../style.dart';
import '../text.dart';

class _Member {
  final String text;
  final bool isStatic;
  final bool isAbstract;

  _Member(this.text, this.isStatic, this.isAbstract);
}

class _Class {
  final String id;
  String label;
  final List<String> annotations = [];
  final List<_Member> attrs = [];
  final List<_Member> methods = [];
  final List<String> classes = [];
  NodeStyle style = NodeStyle.empty;
  String? namespace;

  _Class(this.id) : label = id;
}

class _Rel {
  final String a, b;
  final MarkerType ma, mb;
  final bool dashed;
  final String label, cardA, cardB;

  _Rel(this.a, this.b, this.ma, this.mb, this.dashed, this.label, this.cardA, this.cardB);
}

class _ClsNote {
  final String? target;
  final String text;

  _ClsNote(this.target, this.text);
}

class ClassModel extends DiagramModel {
  String dir = 'TB';
  final Map<String, _Class> classes = {};
  final List<_Rel> rels = [];
  final List<_ClsNote> notes = [];
  final Map<String, String?> namespaces = {};
  final Map<String, NodeStyle> classDefs = {};

  @override
  String get kind => 'class';

  @override
  Scene build(RenderCtx ctx) {
    final t = ctx.theme;
    final fs = ctx.fs;
    final nodes = <GNode>[];
    for (final c in classes.values) {
      var st = classDefs['default'] ?? NodeStyle.empty;
      for (final k in c.classes) {
        st = st.merge(classDefs[k]);
      }
      st = st.merge(c.style);
      final fill = st.fill ?? t.nodeFill, stroke = st.stroke ?? t.nodeStroke;
      final textColor = st.color ?? t.nodeText;
      final ann = [for (final a in c.annotations) ctx.text('«$a»', size: fs * 0.85, italic: true)];
      final name = ctx.text(c.label, bold: true);
      List<TextBlock> mem(List<_Member> ms) =>
          [for (final x in ms) ctx.text(x.text, maxWidth: fs * 24, italic: x.isAbstract)];
      final attrs = mem(c.attrs), methods = mem(c.methods);
      const padX = 12.0, padY = 7.0;
      var w = name.width;
      for (final b in [...ann, ...attrs, ...methods]) {
        w = math.max(w, b.width);
      }
      w = math.max(w + padX * 2, fs * 6);
      var headH = padY * 2 + name.height;
      for (final a in ann) {
        headH += a.height;
      }
      double secH(List<TextBlock> bs) => bs.isEmpty ? padY * 1.4 : bs.fold(0.0, (s, b) => s + b.height) + padY * 2;
      final h = headH + secH(attrs) + secH(methods);
      nodes.add(GNode(c.id, Size(w, h), (Rect r) {
        final items = <SceneItem>[
          ShapeItem(PathData.rect(r, radius: 3), fill: fill, stroke: stroke, strokeWidth: st.strokeWidth ?? 1.2, dash: st.dash),
        ];
        var y = r.top + padY;
        for (final a in ann) {
          items.add(a.at(r.center.dx, y, textColor, anchor: TextAnchorV.top));
          y += a.height;
        }
        items.add(name.at(r.center.dx, y, textColor, anchor: TextAnchorV.top));
        y = r.top + headH;
        items.add(ShapeItem(PathData.line(Offset(r.left, y), Offset(r.right, y)), stroke: stroke, strokeWidth: 1));
        void sec(List<TextBlock> bs, List<_Member> ms) {
          var yy = y + padY;
          for (var i = 0; i < bs.length; i++) {
            items.add(bs[i].at(r.left + padX, yy, textColor, align: TextAlignH.left, anchor: TextAnchorV.top, underline: ms[i].isStatic));
            yy += bs[i].height;
          }
          y += secH(bs);
        }

        sec(attrs, c.attrs);
        items.add(ShapeItem(PathData.line(Offset(r.left, y), Offset(r.right, y)), stroke: stroke, strokeWidth: 1));
        sec(methods, c.methods);
        return (items, Boundary.rect(r));
      }, cluster: c.namespace));
    }
    final edges = <GEdge>[];
    for (final r in rels) {
      final la = r.cardA, lb = r.cardB;
      edges.add(GEdge(
        r.a,
        r.b,
        label: r.label.isEmpty ? null : ctx.text(r.label, maxWidth: fs * 14),
        color: t.line,
        labelColor: t.text,
        dash: r.dashed ? const [5, 4] : null,
        startMarker: r.ma,
        endMarker: r.mb,
        decorate: (la.isEmpty && lb.isEmpty)
            ? null
            : (pts) => [
                  if (la.isNotEmpty) _card(ctx, la, pts.first, startDir(pts)),
                  if (lb.isNotEmpty) _card(ctx, lb, pts.last, endDir(pts)),
                ],
      ));
    }
    var ni = 0;
    for (final n in notes) {
      final id = '\u0000note${ni++}';
      final tb = ctx.text(n.text, maxWidth: fs * 16);
      nodes.add(GNode(id, Size(tb.width + 20, tb.height + 14), (Rect r) {
        return (
          [
            ShapeItem(PathData.rect(r, radius: 2), fill: t.noteFill, stroke: t.noteStroke),
            tb.at(r.center.dx, r.center.dy, t.noteText),
          ],
          Boundary.rect(r)
        );
      }, cluster: n.target == null ? null : classes[n.target]?.namespace));
      if (n.target != null && classes.containsKey(n.target)) {
        edges.add(GEdge(id, n.target!, color: t.noteStroke, labelColor: t.text, dash: const [4, 3], endMarker: MarkerType.none));
      }
    }
    final clusters = [
      for (final e in namespaces.entries)
        GCluster(e.key,
            parent: e.value,
            title: ctx.text(e.key, bold: true),
            fill: t.clusterFill,
            stroke: t.clusterStroke,
            titleColor: t.clusterText),
    ];
    final g = renderGraph(GraphSpec(
        dir: dir, nodes: nodes, edges: edges, clusters: clusters, labelBg: t.edgeLabelBg, nodesep: fs * 3.5, ranksep: fs * 3.5));
    return Scene(g.items, g.size, t.background);
  }
}

/// 端点附近的多重性文字：沿连线方向退一点，再往一侧偏。
SceneItem _card(RenderCtx ctx, String s, Offset end, Offset dir) {
  final tb = ctx.text(s, size: ctx.fs * 0.85);
  final n = dir.distance < 1e-6 ? const Offset(0, 1) : dir / dir.distance;
  final p = Offset(-n.dy, n.dx);
  final c = end - n * (18 + tb.height / 2) + p * (tb.width / 2 + 8);
  return tb.at(c.dx, c.dy, ctx.theme.text);
}

final _relRe = RegExp(
    r'^([^\s{}\[\]:\"<>()|*,;.\-~`]+(?:~[^~]*~)?|`[^`]+`)\s*(?:"([^"]*)"\s*)?((?:<\||\*|o|<|\(\))?(?:--|\.\.)(?:\|>|\*|o|>|\(\))?)\s*(?:"([^"]*)"\s*)?([^\s{}\[\]:\"<>()|*,;.\-~`]+(?:~[^~]*~)?|`[^`]+`)\s*(?::\s*(.*))?$');

MarkerType _mk(String? s) => switch (s) {
      '<|' || '|>' => MarkerType.triangleOpen,
      '*' => MarkerType.diamond,
      'o' => MarkerType.diamondOpen,
      '<' || '>' => MarkerType.openArrow,
      '()' => MarkerType.circle,
      _ => MarkerType.none,
    };

String _generic(String s) => s.replaceAllMapped(RegExp(r'~([^~]*)~'), (m) => '<${m[1]}>');

ClassModel parseClassDiagram(Preprocessed pre) {
  final m = ClassModel();
  final nsStack = <String>[];
  _Class? body;
  _Class cls(String raw) {
    final id = raw.replaceAll('`', '').replaceAll(RegExp(r'~.*~'), '');
    final c = m.classes.putIfAbsent(id, () => _Class(id));
    if (raw.contains('~')) c.label = _generic(raw.replaceAll('`', ''));
    if (nsStack.isNotEmpty && c.namespace == null) c.namespace = nsStack.last;
    return c;
  }

  void member(_Class c, String raw) {
    var s = raw.trim();
    if (s.isEmpty) return;
    if (s.startsWith('<<') && s.endsWith('>>')) {
      c.annotations.add(s.substring(2, s.length - 2).trim());
      return;
    }
    var isStatic = false, isAbstract = false;
    if (s.endsWith(r'$')) {
      isStatic = true;
      s = s.substring(0, s.length - 1).trim();
    } else if (s.endsWith('*')) {
      isAbstract = true;
      s = s.substring(0, s.length - 1).trim();
    }
    final cm = RegExp(r'\)\s*([*$])').firstMatch(s);
    if (cm != null) {
      if (cm[1] == '*') {
        isAbstract = true;
      } else {
        isStatic = true;
      }
      s = s.replaceRange(cm.start + 1, cm.end, '');
    }
    s = _generic(s);
    final mem = _Member(cleanLabel(s), isStatic, isAbstract);
    if (s.contains('(')) {
      c.methods.add(mem);
    } else {
      c.attrs.add(mem);
    }
  }

  for (final l in pre.lines.skip(1)) {
    final s = l.trimmed;
    if (body != null) {
      if (s == '}') {
        body = null;
        continue;
      }
      member(body, s);
      continue;
    }
    if (s == '}') {
      if (nsStack.isEmpty) throw DiagramException('多余的 }', l.no);
      nsStack.removeLast();
      continue;
    }
    final kw = RegExp(r'^([A-Za-z]+)\b').firstMatch(s)?[1] ?? '';
    if (kw == 'direction') {
      m.dir = s.substring(9).trim().toUpperCase();
      continue;
    }
    if (kw == 'namespace') {
      final nm = RegExp(r'^namespace\s+([\w.]+)\s*\{?\s*$').firstMatch(s);
      if (nm == null) throw DiagramException('namespace 格式应为 namespace 名字 {', l.no);
      m.namespaces[nm[1]!] = nsStack.isEmpty ? null : nsStack.last;
      nsStack.add(nm[1]!);
      continue;
    }
    if (kw == 'class' && !s.startsWith('classDef')) {
      final cm = RegExp(r'^class\s+([^\s{}\[\]:\"<>()|*,;.\-~`]+(?:~[^~]*~)?|`[^`]+`)\s*(?:\["([^"]*)"\])?\s*(?::::(\w+))?\s*(\{)?\s*(.*?)\s*(\})?\s*$').firstMatch(s);
      if (cm == null) throw DiagramException('class 声明格式不对', l.no);
      final c = cls(cm[1]!);
      if (cm[2] != null) c.label = cleanLabel(cm[2]!);
      if (cm[3] != null) c.classes.add(cm[3]!);
      if (cm[4] != null) {
        if (cm[6] == null) {
          body = c;
          if (cm[5]!.isNotEmpty) member(c, cm[5]!);
        } else if (cm[5]!.isNotEmpty) {
          member(c, cm[5]!);
        }
      }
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
    if (kw == 'cssClass') {
      final cm = RegExp(r'^cssClass\s+"([^"]*)"\s+(\w+)').firstMatch(s);
      if (cm != null) {
        for (final n in cm[1]!.split(',')) {
          cls(n.trim()).classes.add(cm[2]!);
        }
      }
      continue;
    }
    if (kw == 'style') {
      final sm = RegExp(r'^style\s+(\S+)\s+(.*)$').firstMatch(s);
      if (sm != null) cls(sm[1]!).style = NodeStyle.parse(sm[2]!);
      continue;
    }
    if (kw == 'note') {
      final nm = RegExp(r'^note\s+(?:for\s+(\S+)\s+)?"(.*)"\s*$').firstMatch(s);
      if (nm == null) throw DiagramException('note 格式应为 note for 类名 "文字"', l.no);
      m.notes.add(_ClsNote(nm[1], cleanLabel(nm[2]!.replaceAll(r'\n', '\n'))));
      continue;
    }
    if (const ['click', 'callback', 'link', 'accTitle', 'accDescr'].contains(kw)) continue;
    final an = RegExp(r'^<<(.+)>>\s*([^\s{}\[\]:\"<>()|*,;.\-~`]+(?:~[^~]*~)?|`[^`]+`)\s*$').firstMatch(s);
    if (an != null) {
      cls(an[2]!).annotations.add(an[1]!.trim());
      continue;
    }
    final rm = _relRe.firstMatch(s);
    if (rm != null) {
      final rel = rm[3]!;
      final lm = RegExp(r'^(<\||\*|o|<|\(\))?(--|\.\.)(\|>|\*|o|>|\(\))?$').firstMatch(rel)!;
      cls(rm[1]!);
      cls(rm[5]!);
      m.rels.add(_Rel(rm[1]!.replaceAll('`', '').replaceAll(RegExp(r'~.*~'), ''), rm[5]!.replaceAll('`', '').replaceAll(RegExp(r'~.*~'), ''),
          _mk(lm[1]), _mk(lm[3]), lm[2] == '..', cleanLabel(rm[6] ?? ''), rm[2] ?? '', rm[4] ?? ''));
      continue;
    }
    final mm = RegExp(r'^([^\s{}\[\]:\"<>()|*,;.\-~`]+(?:~[^~]*~)?|`[^`]+`)\s*:\s*(.*)$').firstMatch(s);
    if (mm != null) {
      member(cls(mm[1]!), mm[2]!);
      continue;
    }
    final single = RegExp(r'^([^\s{}\[\]:\"<>()|*,;.\-~`]+(?:~[^~]*~)?|`[^`]+`)\s*$').firstMatch(s);
    if (single != null) {
      cls(single[1]!);
      continue;
    }
    throw DiagramException('无法识别「$s」', l.no);
  }
  if (body != null) throw DiagramException('类「${body.id}」的 { 没有闭合', pre.lines.last.no);
  return m;
}
