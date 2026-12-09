// 通用「节点 + 连线 + 簇」图的布局与绘制，流程图、状态图、类图、ER 图共用。
// 子图声明了与外层不同的方向且没有连线跨出边界时，单独按自己的方向布局后当作一个节点放进外层（同 mermaid）。
import 'dart:math' as math;
import 'dart:ui' show Color, Offset, Rect, Size;

import 'geometry.dart';
import 'layout/layered.dart';
import 'scene.dart';
import 'text.dart';

class GNode {
  final String id;
  final Size size;
  final String? cluster;

  /// 在给定外框里画出节点，返回图元与求交轮廓。
  final (List<SceneItem>, Boundary) Function(Rect rect) draw;

  GNode(this.id, this.size, this.draw, {this.cluster});
}

class GEdge {
  final String from;
  final String to;
  final int minlen;
  final TextBlock? label;
  final Color color;
  final Color labelColor;
  final double width;
  final List<double>? dash;
  final MarkerType startMarker;
  final MarkerType endMarker;
  final double markerSize;
  final bool invisible;

  /// 端点附近的附加绘制（类图多重性、ER 基数等），参数为裁剪后的点列。
  final List<SceneItem> Function(List<Offset> pts)? decorate;

  GEdge(
    this.from,
    this.to, {
    this.minlen = 1,
    this.label,
    required this.color,
    required this.labelColor,
    this.width = 1.4,
    this.dash,
    this.startMarker = MarkerType.none,
    this.endMarker = MarkerType.arrow,
    this.markerSize = 1,
    this.invisible = false,
    this.decorate,
  });
}

class GCluster {
  final String id;
  final String? parent;
  final TextBlock? title;
  final Color fill;
  final Color stroke;
  final Color titleColor;
  final double strokeWidth;
  final List<double>? dash;
  final double radius;
  final String? dir;

  /// 不画边框（状态图并发区等）。
  final bool invisible;

  GCluster(this.id,
      {this.parent,
      this.title,
      required this.fill,
      required this.stroke,
      required this.titleColor,
      this.strokeWidth = 1,
      this.dash,
      this.radius = 6,
      this.dir,
      this.invisible = false});
}

class GraphSpec {
  final String dir;
  final List<GNode> nodes;
  final List<GEdge> edges;
  final List<GCluster> clusters;
  final Color labelBg;
  final double nodesep;
  final double ranksep;
  final double clusterPad;

  GraphSpec({
    required this.dir,
    required this.nodes,
    required this.edges,
    required this.clusters,
    required this.labelBg,
    this.nodesep = 50,
    this.ranksep = 50,
    this.clusterPad = 14,
  });
}

class GraphOut {
  final List<SceneItem> items;
  final Size size;

  GraphOut(this.items, this.size);
}

class _Layers {
  final List<SceneItem> clusters = [];
  final List<SceneItem> edges = [];
  final List<SceneItem> nodes = [];
  final List<SceneItem> labels = [];

  void addAll(_Layers o, double dx, double dy) {
    clusters.addAll(o.clusters.map((e) => e.translated(dx, dy)));
    clusters.addAll(o.edges.map((e) => e.translated(dx, dy)));
    clusters.addAll(o.nodes.map((e) => e.translated(dx, dy)));
    clusters.addAll(o.labels.map((e) => e.translated(dx, dy)));
  }
}

class _Local {
  final _Layers layers;
  final Size size;
  _Local(this.layers, this.size);
}

GraphOut renderGraph(GraphSpec spec) {
  final r = _GraphRenderer(spec);
  final local = r.scope(null, _normDir(spec.dir));
  final items = [...local.layers.clusters, ...local.layers.edges, ...local.layers.nodes, ...local.layers.labels];
  return GraphOut(items, local.size);
}

String _normDir(String d) => switch (d.toUpperCase()) {
      'TD' => 'TB',
      'TB' || 'BT' || 'LR' || 'RL' => d.toUpperCase(),
      _ => 'TB',
    };

class _GraphRenderer {
  final GraphSpec spec;
  late final Map<String, GNode> nodeById = {for (final n in spec.nodes) n.id: n};
  late final Map<String, GCluster> clusterById = {for (final c in spec.clusters) c.id: c};
  late final Map<String?, List<GCluster>> childrenOf = () {
    final m = <String?, List<GCluster>>{};
    for (final c in spec.clusters) {
      final p = clusterById.containsKey(c.parent) ? c.parent : null;
      m.putIfAbsent(p, () => []).add(c);
    }
    return m;
  }();

  _GraphRenderer(this.spec);

  /// x 是否在簇 c 之内（节点或子簇）。
  bool within(String x, String c) {
    String? cur = nodeById[x]?.cluster ?? (clusterById.containsKey(x) ? clusterById[x]!.parent : null);
    if (x == c) return false;
    final seen = <String>{};
    while (cur != null && seen.add(cur)) {
      if (cur == c) return true;
      cur = clusterById[cur]?.parent;
    }
    return false;
  }

  bool crosses(String c) {
    // 一端在内一端在外（连到子图本身的不算）
    for (final e in spec.edges) {
      if (e.from == c || e.to == c) continue;
      if (within(e.from, c) != within(e.to, c)) return true;
    }
    return false;
  }

  String? firstDescendantNode(String c) {
    for (final n in spec.nodes) {
      if (within(n.id, c)) return n.id;
    }
    return null;
  }

  _Local scope(String? scopeId, String dir) {
    final g = LayeredGraph(
        rankdir: dir, nodesep: spec.nodesep, ranksep: spec.ranksep, edgesep: 18, clusterPad: spec.clusterPad);
    final collapsed = <String, _Local>{};
    final inScopeClusters = <String>{};
    final rep = <String, String>{}; // 原 id → 布局中的节点 id

    void addCluster(GCluster c, String? parentInLayout) {
      // 没有连线跨出边界的子图单独布局后当作一个节点（同 mermaid），可以有自己的方向
      final childDir = c.dir == null ? dir : _normDir(c.dir!);
      if (!crosses(c.id)) {
        final sub = scope(c.id, childDir);
        collapsed[c.id] = sub;
        final th = c.title == null || c.title!.isEmpty ? 0.0 : c.title!.height + 6;
        final pad = spec.clusterPad;
        final w = math.max(sub.size.width + pad * 2, (c.title?.width ?? 0) + pad * 2);
        g.nodes.add(LayoutNode(c.id, w, sub.size.height + pad * 2 + th, cluster: parentInLayout));
        rep[c.id] = c.id;
        return;
      }
      inScopeClusters.add(c.id);
      final th = c.title == null || c.title!.isEmpty ? 0.0 : c.title!.height + 4;
      g.clusters.add(LayoutCluster(c.id, parent: parentInLayout, titleWidth: c.title?.width ?? 0, titleHeight: th));
      for (final ch in childrenOf[c.id] ?? const <GCluster>[]) {
        addCluster(ch, c.id);
      }
    }

    for (final c in childrenOf[scopeId] ?? const <GCluster>[]) {
      addCluster(c, null);
    }

    String? collapsedAncestor(String nodeOrCluster) {
      String? cur = nodeById[nodeOrCluster]?.cluster ?? clusterById[nodeOrCluster]?.parent;
      String? found;
      final seen = <String>{};
      while (cur != null && cur != scopeId && seen.add(cur)) {
        if (collapsed.containsKey(cur)) found = cur;
        cur = clusterById[cur]?.parent;
      }
      return found;
    }

    bool inScope(String id) => scopeId == null || within(id, scopeId);

    for (final n in spec.nodes) {
      if (!inScope(n.id)) continue;
      final ca = collapsedAncestor(n.id);
      if (ca != null) {
        rep[n.id] = ca;
        continue;
      }
      g.nodes.add(LayoutNode(n.id, n.size.width, n.size.height,
          cluster: inScopeClusters.contains(n.cluster) ? n.cluster : null));
      rep[n.id] = n.id;
    }

    // 连线
    final edgeIdx = <int>[];
    final clusterEnd = <int, (String?, String?)>{};
    final selfLoops = <int>[];
    String? resolve(String id, void Function(String) onCluster) {
      if (nodeById.containsKey(id)) return rep[id];
      if (collapsed.containsKey(id)) return id;
      if (inScopeClusters.contains(id)) {
        final d = firstDescendantNode(id);
        if (d == null) return null;
        onCluster(id);
        return rep[d];
      }
      final ca = clusterById.containsKey(id) ? collapsedAncestor(id) : null;
      return ca;
    }

    for (var i = 0; i < spec.edges.length; i++) {
      final e = spec.edges[i];
      if (!inScope(e.from) && e.from != scopeId) continue;
      if (!inScope(e.to) && e.to != scopeId) continue;
      if (e.from == scopeId || e.to == scopeId) continue;
      String? fc, tc;
      final a = resolve(e.from, (c) => fc = c), b = resolve(e.to, (c) => tc = c);
      if (a == null || b == null) continue;
      // 两端都在同一个折叠子图里：交给子图自己画
      if (a == b && collapsed.containsKey(a) && e.from != a && e.to != a) continue;
      if (a == b) {
        selfLoops.add(i);
        continue;
      }
      edgeIdx.add(i);
      clusterEnd[i] = (fc, tc);
      final lb = e.label;
      final hasLabel = lb != null && !lb.isEmpty;
      g.edges.add(LayoutEdge(a, b,
          minlen: e.minlen,
          labelWidth: hasLabel ? lb.width + 8 : 0,
          labelHeight: hasLabel ? lb.height + 4 : 0,
          weight: e.invisible ? 0.5 : 1));
    }
    final horizontal = dir == 'LR' || dir == 'RL';
    for (final i in selfLoops) {
      final e = spec.edges[i];
      final id = rep[e.from] ?? e.from;
      final ln = g.nodes.where((n) => n.id == id);
      if (ln.isNotEmpty) {
        ln.first.selfLoopExtra = math.max(ln.first.selfLoopExtra, 36 + (horizontal ? 0 : (e.label?.width ?? 0)));
      }
    }

    final res = layoutLayered(g);
    final out = _Layers();

    // 簇
    final clusterRects = res.clusters;
    final sortedClusters = clusterRects.keys.toList()
      ..sort((a, b) => _depth(a).compareTo(_depth(b)));
    for (final id in sortedClusters) {
      final c = clusterById[id]!;
      final r = clusterRects[id]!;
      _drawCluster(out.clusters, c, r);
    }

    // 节点
    final boundaries = <String, Boundary>{};
    for (final e in res.nodes.entries) {
      final id = e.key;
      final r = e.value;
      if (collapsed.containsKey(id)) {
        final c = clusterById[id]!;
        _drawCluster(out.clusters, c, r);
        final sub = collapsed[id]!;
        final th = c.title == null || c.title!.isEmpty ? 0.0 : c.title!.height + 6;
        final dx = r.left + (r.width - sub.size.width) / 2;
        final dy = r.top + spec.clusterPad + th;
        out.addAll(sub.layers, dx, dy);
        boundaries[id] = Boundary.rect(r);
        continue;
      }
      final n = nodeById[id];
      if (n == null) continue;
      final (items, b) = n.draw(r);
      out.nodes.addAll(items);
      boundaries[id] = b;
    }

    // 连线
    for (var k = 0; k < edgeIdx.length; k++) {
      final i = edgeIdx[k];
      final e = spec.edges[i];
      if (e.invisible) continue;
      var pts = res.edgePoints[k];
      if (pts.length < 2) continue;
      final le = g.edges[k];
      final (fc, tc) = clusterEnd[i]!;
      Boundary? fb = boundaries[le.from], tb = boundaries[le.to];
      if (fc != null && clusterRects[fc] != null) {
        final cr = clusterRects[fc]!;
        pts = clipEnds(pts, fb, null);
        pts = cutAtRectExit(pts, cr);
        fb = null;
      }
      if (tc != null && clusterRects[tc] != null) {
        final cr = clusterRects[tc]!;
        pts = clipEnds(pts, null, tb);
        pts = cutAtRectEntry(pts, cr);
        tb = null;
      }
      pts = clipEnds(pts, fb, tb);
      _drawEdge(out, e, pts, res.labelCenters[k]);
    }
    for (final i in selfLoops) {
      final e = spec.edges[i];
      final id = rep[e.from] ?? e.from;
      final r = res.nodes[id];
      if (r == null || e.invisible) continue;
      _drawSelfLoop(out, e, r, horizontal);
    }
    return _Local(out, res.size);
  }

  int _depth(String c) {
    var d = 0;
    String? cur = clusterById[c]?.parent;
    final seen = <String>{};
    while (cur != null && seen.add(cur)) {
      d++;
      cur = clusterById[cur]?.parent;
    }
    return d;
  }

  void _drawCluster(List<SceneItem> out, GCluster c, Rect r) {
    if (!c.invisible) {
      out.add(ShapeItem(PathData.rect(r, radius: c.radius),
          fill: c.fill, stroke: c.stroke, strokeWidth: c.strokeWidth, dash: c.dash));
    } else if (c.dash != null) {
      out.add(ShapeItem(PathData.rect(r, radius: c.radius), stroke: c.stroke, strokeWidth: c.strokeWidth, dash: c.dash));
    }
    final t = c.title;
    if (t != null && !t.isEmpty) {
      out.add(t.at(r.center.dx, r.top + 6, c.titleColor, anchor: TextAnchorV.top));
    }
  }

  void _drawEdge(_Layers out, GEdge e, List<Offset> clipped, Offset? labelCenter) {
    var pts = clipped;
    final endIn = markerInset(e.endMarker, size: e.markerSize), startIn = markerInset(e.startMarker, size: e.markerSize);
    pts = shortenEnd(pts, endIn);
    pts = shortenStart(pts, startIn);
    out.edges.add(ShapeItem(PathData.basis(pts), stroke: e.color, strokeWidth: e.width, dash: e.dash));
    if (e.endMarker != MarkerType.none) {
      out.edges.addAll(marker(e.endMarker, clipped.last, endDir(clipped), e.color,
          size: e.markerSize, fill: spec.labelBg, strokeWidth: math.max(1.2, e.width * 0.9)));
    }
    if (e.startMarker != MarkerType.none) {
      out.edges.addAll(marker(e.startMarker, clipped.first, startDir(clipped), e.color,
          size: e.markerSize, fill: spec.labelBg, strokeWidth: math.max(1.2, e.width * 0.9)));
    }
    if (e.decorate != null) out.labels.addAll(e.decorate!(clipped));
    final lb = e.label;
    if (lb != null && !lb.isEmpty) {
      final c = labelCenter ?? pointAlong(clipped, 0.5);
      _label(out, lb, c, e.labelColor);
    }
  }

  void _label(_Layers out, TextBlock lb, Offset c, Color color) {
    final r = Rect.fromCenter(center: c, width: lb.width + 8, height: lb.height + 2);
    out.labels.add(ShapeItem(PathData.rect(r, radius: 3), fill: spec.labelBg));
    out.labels.add(lb.at(c.dx, c.dy, color));
  }

  void _drawSelfLoop(_Layers out, GEdge e, Rect r, bool horizontal) {
    final List<Offset> ctrl;
    Offset labelAt;
    if (!horizontal) {
      final k = math.min(r.height / 4, 10.0);
      final s = Offset(r.right, r.center.dy - k), t = Offset(r.right, r.center.dy + k);
      ctrl = [s, Offset(r.right + 34, r.center.dy - k - 14), Offset(r.right + 34, r.center.dy + k + 14), t];
      labelAt = Offset(r.right + 30 + (e.label?.width ?? 0) / 2 + 6, r.center.dy);
    } else {
      final k = math.min(r.width / 4, 10.0);
      final s = Offset(r.center.dx + k, r.bottom), t = Offset(r.center.dx - k, r.bottom);
      ctrl = [s, Offset(r.center.dx + k + 14, r.bottom + 34), Offset(r.center.dx - k - 14, r.bottom + 34), t];
      labelAt = Offset(r.center.dx, r.bottom + 30 + (e.label?.height ?? 0) / 2 + 4);
    }
    final p = PathData()
      ..moveTo(ctrl[0].dx, ctrl[0].dy)
      ..cubicTo(ctrl[1].dx, ctrl[1].dy, ctrl[2].dx, ctrl[2].dy, ctrl[3].dx, ctrl[3].dy);
    out.edges.add(ShapeItem(p, stroke: e.color, strokeWidth: e.width, dash: e.dash));
    out.edges.addAll(marker(e.endMarker, ctrl[3], ctrl[3] - ctrl[2], e.color, size: e.markerSize, fill: spec.labelBg));
    final lb = e.label;
    if (lb != null && !lb.isEmpty) _label(out, lb, labelAt, e.labelColor);
  }
}
