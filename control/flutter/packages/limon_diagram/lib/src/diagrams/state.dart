// stateDiagram / stateDiagram-v2：解析与绘制。
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import '../diagram.dart';
import '../geometry.dart';
import '../graph_render.dart';
import '../scene.dart';
import '../shapes.dart';
import '../source.dart';
import '../style.dart';
import '../text.dart';

enum _SKind { normal, start, end, fork, join, choice }

class _State {
  final String id;
  String label;
  _SKind kind;
  final List<String> desc = [];
  String? parent;
  final List<String> classes = [];
  NodeStyle style = NodeStyle.empty;

  _State(this.id, this.kind) : label = id;
}

class _Composite {
  final String id;
  String label;
  String? parent;
  String? dir;
  bool region;

  _Composite(this.id, this.label, this.parent, {this.region = false});
}

class _Trans {
  final String from, to, label;

  _Trans(this.from, this.to, this.label);
}

class _SNote {
  final String target, text, pos;

  _SNote(this.target, this.text, this.pos);
}

class StateModel extends DiagramModel {
  String dir = 'TB';
  final Map<String, _State> states = {};
  final Map<String, _Composite> composites = {};
  final List<_Trans> trans = [];
  final List<_SNote> notes = [];
  final Map<String, NodeStyle> classDefs = {};

  @override
  String get kind => 'state';

  @override
  Scene build(RenderCtx ctx) {
    final t = ctx.theme;
    final fs = ctx.fs;
    final horizontal = dir == 'LR' || dir == 'RL';
    final nodes = <GNode>[];
    for (final s in states.values) {
      if (composites.containsKey(s.id)) continue;
      switch (s.kind) {
        case _SKind.start:
          nodes.add(GNode(s.id, const Size(16, 16), (r) {
            final o = drawShape(NodeShape.smallCircle, r, fill: t.text, stroke: t.text);
            return (o.items, o.boundary);
          }, cluster: s.parent));
          continue;
        case _SKind.end:
          nodes.add(GNode(s.id, const Size(18, 18), (r) {
            final o = drawShape(NodeShape.framedCircle, r, fill: t.background, stroke: t.text);
            return (o.items, o.boundary);
          }, cluster: s.parent));
          continue;
        case _SKind.fork:
        case _SKind.join:
          nodes.add(GNode(s.id, horizontal ? const Size(8, 60) : const Size(60, 8), (r) {
            final o = drawShape(NodeShape.forkBar, r, fill: t.text, stroke: t.text);
            return (o.items, o.boundary);
          }, cluster: s.parent));
          continue;
        case _SKind.choice:
          nodes.add(GNode(s.id, const Size(26, 26), (r) {
            final o = drawShape(NodeShape.diamond, r, fill: t.nodeFill, stroke: t.nodeStroke);
            return (o.items, o.boundary);
          }, cluster: s.parent));
          continue;
        case _SKind.normal:
          break;
      }
      var st = classDefs['default'] ?? NodeStyle.empty;
      for (final c in s.classes) {
        st = st.merge(classDefs[c]);
      }
      st = st.merge(s.style);
      final fill = st.fill ?? t.nodeFill, stroke = st.stroke ?? t.nodeStroke;
      final color = st.color ?? (st.fill != null ? readableOn(st.fill!) : t.nodeText);
      final name = ctx.text(s.label, maxWidth: fs * 14, bold: s.desc.isNotEmpty);
      final desc = s.desc.isEmpty ? null : ctx.text(s.desc.join('\n'), maxWidth: fs * 16);
      final w = math.max(name.width, desc?.width ?? 0) + fs * 2;
      final h = name.height + fs * 1.1 + (desc == null ? 0 : desc.height + fs * 0.8);
      nodes.add(GNode(s.id, Size(math.max(w, fs * 4), h), (Rect r) {
        final items = <SceneItem>[
          ShapeItem(PathData.rect(r, radius: 8), fill: fill, stroke: stroke, strokeWidth: st.strokeWidth ?? 1.2, dash: st.dash),
        ];
        if (desc == null) {
          items.add(name.at(r.center.dx, r.center.dy, color));
        } else {
          final ly = r.top + name.height + fs * 0.6;
          items.add(name.at(r.center.dx, r.top + fs * 0.3, color, anchor: TextAnchorV.top));
          items.add(ShapeItem(PathData.line(Offset(r.left, ly), Offset(r.right, ly)), stroke: stroke, strokeWidth: 1));
          items.add(desc.at(r.center.dx, ly + fs * 0.4, color, anchor: TextAnchorV.top));
        }
        return (items, Boundary.rect(r));
      }, cluster: s.parent));
    }
    final edges = <GEdge>[
      for (final tr in trans)
        GEdge(tr.from, tr.to,
            label: tr.label.isEmpty ? null : ctx.text(tr.label, maxWidth: fs * 14), color: t.line, labelColor: t.text),
    ];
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
      }, cluster: states[n.target]?.parent ?? composites[n.target]?.parent));
      // 左侧的说明把连线反过来，布局上就落在前面
      edges.add(n.pos == 'left'
          ? GEdge(id, n.target, color: t.noteStroke, labelColor: t.text, dash: const [4, 3], endMarker: MarkerType.none)
          : GEdge(n.target, id, color: t.noteStroke, labelColor: t.text, dash: const [4, 3], endMarker: MarkerType.none));
    }
    final clusters = [
      for (final c in composites.values)
        GCluster(c.id,
            parent: c.parent,
            title: c.region || c.label.isEmpty ? null : ctx.text(c.label, bold: true),
            fill: t.clusterFill,
            stroke: c.region ? t.nodeStroke : t.clusterStroke,
            titleColor: t.clusterText,
            radius: c.region ? 0 : 10,
            dash: c.region ? const [4, 4] : null,
            invisible: c.region,
            dir: c.dir),
    ];
    final g = renderGraph(GraphSpec(
        dir: dir, nodes: nodes, edges: edges, clusters: clusters, labelBg: t.edgeLabelBg, nodesep: fs * 3, ranksep: fs * 3));
    return Scene(g.items, g.size, t.background);
  }
}

StateModel parseStateDiagram(Preprocessed pre) {
  final m = StateModel();
  final scope = <String>[];
  final regionCount = <String, int>{};
  String? cur() => scope.isEmpty ? null : scope.last;
  String key(String? s) => s ?? '';

  _State state(String raw, {bool asTarget = false}) {
    var id = raw.trim();
    if (id == '[*]') {
      final sid = asTarget ? '\u0000end:${key(cur())}' : '\u0000start:${key(cur())}';
      return m.states.putIfAbsent(sid, () => _State(sid, asTarget ? _SKind.end : _SKind.start)..parent = cur());
    }
    final cls = RegExp(r':::(\w+)$').firstMatch(id);
    if (cls != null) id = id.substring(0, cls.start);
    final s = m.states.putIfAbsent(id, () => _State(id, _SKind.normal)..parent = cur());
    if (cls != null) s.classes.add(cls[1]!);
    return s;
  }

  var i = 1;
  final lines = pre.lines;
  while (i < lines.length) {
    final l = lines[i];
    final s = l.trimmed;
    i++;
    if (s == '}') {
      if (scope.isEmpty) throw DiagramException('多余的 }', l.no);
      // 退出复合状态（并发区一起退出）
      final top = scope.removeLast();
      if (m.composites[top]?.region == true && scope.isNotEmpty) scope.removeLast();
      continue;
    }
    if (s == '--') {
      if (scope.isEmpty) throw DiagramException('并发分隔 -- 只能写在复合状态里', l.no);
      var comp = scope.last;
      if (m.composites[comp]?.region == true) {
        scope.removeLast();
        comp = scope.last;
      } else {
        // 第一次分隔：把已有成员搬进第 0 区
        final r0 = '$comp\u0000r0';
        m.composites[r0] = _Composite(r0, '', comp, region: true);
        for (final st in m.states.values) {
          if (st.parent == comp) st.parent = r0;
        }
        for (final c in m.composites.values) {
          if (c.parent == comp && c.id != r0) c.parent = r0;
        }
        regionCount[comp] = 1;
      }
      final n = regionCount[comp]!;
      regionCount[comp] = n + 1;
      final rid = '$comp\u0000r$n';
      m.composites[rid] = _Composite(rid, '', comp, region: true);
      scope.add(rid);
      continue;
    }
    final kw = RegExp(r'^([A-Za-z]+)\b').firstMatch(s)?[1] ?? '';
    if (kw == 'direction') {
      final d = s.substring(9).trim().toUpperCase();
      if (scope.isEmpty) {
        m.dir = d;
      } else {
        m.composites[scope.last]?.dir = d;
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
    if (kw == 'class') {
      final cm = RegExp(r'^class\s+(\S+)\s+(\w+)').firstMatch(s);
      if (cm != null) {
        for (final n in cm[1]!.split(',')) {
          state(n).classes.add(cm[2]!);
        }
      }
      continue;
    }
    if (kw == 'style') {
      final sm = RegExp(r'^style\s+(\S+)\s+(.*)$').firstMatch(s);
      if (sm != null) state(sm[1]!).style = NodeStyle.parse(sm[2]!);
      continue;
    }
    if (kw == 'note') {
      final one = RegExp(r'^note\s+(left|right)\s+of\s+(\S+)\s*:\s*(.*)$').firstMatch(s);
      if (one != null) {
        m.notes.add(_SNote(one[2]!, cleanLabel(one[3]!), one[1]!));
        continue;
      }
      final multi = RegExp(r'^note\s+(left|right)\s+of\s+(\S+)\s*$').firstMatch(s);
      if (multi == null) throw DiagramException('note 格式应为 note right of 状态 : 文字', l.no);
      final buf = <String>[];
      while (i < lines.length && lines[i].trimmed.toLowerCase() != 'end note') {
        buf.add(lines[i].trimmed);
        i++;
      }
      if (i >= lines.length) throw DiagramException('note 缺少 end note', l.no);
      i++;
      m.notes.add(_SNote(multi[2]!, cleanLabel(buf.join('\n')), multi[1]!));
      continue;
    }
    if (kw == 'state') {
      var rest = s.substring(5).trim();
      final opens = rest.endsWith('{');
      if (opens) rest = rest.substring(0, rest.length - 1).trim();
      String id, label;
      final asm = RegExp(r'^"([^"]*)"\s+as\s+(\S+)$').firstMatch(rest);
      final asm2 = RegExp(r'^(\S+)\s+as\s+"([^"]*)"$').firstMatch(rest);
      final typed = RegExp(r'^(\S+)\s*(<<(fork|join|choice)>>|\[\[(fork|join|choice)\]\])$').firstMatch(rest);
      final descM = RegExp(r'^(\S+)\s*:\s*(.*)$').firstMatch(rest);
      if (typed != null) {
        final k = typed[3] ?? typed[4]!;
        final st = state(typed[1]!);
        st.kind = k == 'fork' ? _SKind.fork : k == 'join' ? _SKind.join : _SKind.choice;
        continue;
      } else if (asm != null) {
        id = asm[2]!;
        label = cleanLabel(asm[1]!);
      } else if (asm2 != null) {
        id = asm2[1]!;
        label = cleanLabel(asm2[2]!);
      } else if (descM != null && !opens) {
        final st = state(descM[1]!);
        st.desc.add(cleanLabel(descM[2]!));
        continue;
      } else {
        if (rest.isEmpty) throw DiagramException('state 后面缺少名字', l.no);
        id = rest;
        label = rest;
      }
      final st = state(id);
      st.label = label;
      if (opens) {
        m.composites[id] = _Composite(id, label, st.parent);
        scope.add(id);
      }
      continue;
    }
    if (const ['click', 'accTitle', 'accDescr', 'hide', 'scale'].contains(kw)) continue;
    final tm = RegExp(r'^(\S+)\s*-->\s*(\S+?)\s*(?::\s*(.*))?$').firstMatch(s);
    if (tm != null) {
      final a = state(tm[1]!), b = state(tm[2]!, asTarget: true);
      m.trans.add(_Trans(a.id, b.id, cleanLabel(tm[3] ?? '')));
      continue;
    }
    final dm = RegExp(r'^([^\s:]+)\s*:\s*(.*)$').firstMatch(s);
    if (dm != null) {
      final st = state(dm[1]!);
      if (st.label == st.id && st.desc.isEmpty) {
        st.label = cleanLabel(dm[2]!);
      } else {
        st.desc.add(cleanLabel(dm[2]!));
      }
      continue;
    }
    final single = RegExp(r'^(\S+)$').firstMatch(s);
    if (single != null) {
      state(single[1]!);
      continue;
    }
    throw DiagramException('无法识别「$s」', l.no);
  }
  if (scope.isNotEmpty) throw DiagramException('复合状态「${scope.last}」的 { 没有闭合', lines.last.no);
  // 复合状态本身作为簇，若它也出现在 states 里，确保父级一致
  for (final c in m.composites.values) {
    final st = m.states[c.id];
    if (st != null && !c.region) c.parent = st.parent;
  }
  return m;
}
