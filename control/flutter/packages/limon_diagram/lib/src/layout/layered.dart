// 分层布局（Sugiyama）：去环 → 分层 → 拆长边加虚节点 → 簇边界 → 交叉最少排序 → 坐标分配 → 连线点列。
// 效果参照 dagre：边长按 2 倍分层，中间层放连线文字；簇（subgraph）用每层左右边界虚节点保证连续、不被外部节点侵入。
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

class LayoutNode {
  final String id;
  final double width;
  final double height;
  final String? cluster;

  /// 有自环时在一侧留出的额外空间。
  double selfLoopExtra;

  LayoutNode(this.id, this.width, this.height, {this.cluster, this.selfLoopExtra = 0});
}

class LayoutEdge {
  final String from;
  final String to;
  final int minlen;
  final double labelWidth;
  final double labelHeight;
  final double weight;

  LayoutEdge(this.from, this.to, {this.minlen = 1, this.labelWidth = 0, this.labelHeight = 0, this.weight = 1});

  bool get hasLabel => labelWidth > 0 && labelHeight > 0;
}

class LayoutCluster {
  final String id;
  final String? parent;
  final double titleWidth;
  final double titleHeight;

  LayoutCluster(this.id, {this.parent, this.titleWidth = 0, this.titleHeight = 0});
}

class LayeredGraph {
  String rankdir;
  double nodesep;
  double ranksep;
  double edgesep;
  double clusterPad;
  final List<LayoutNode> nodes = [];
  final List<LayoutEdge> edges = [];
  final List<LayoutCluster> clusters = [];

  LayeredGraph({this.rankdir = 'TB', this.nodesep = 50, this.ranksep = 50, this.edgesep = 20, this.clusterPad = 16});
}

class LayoutResult {
  final Map<String, Rect> nodes;
  final Map<String, Rect> clusters;

  /// 与输入 edges 同序；自环为空列表。点列包含两端节点中心。
  final List<List<Offset>> edgePoints;
  final List<Offset?> labelCenters;
  final Size size;

  const LayoutResult(this.nodes, this.clusters, this.edgePoints, this.labelCenters, this.size);
}

enum _Kind { node, dummy, label, borderL, borderR }

class _V {
  final String id;
  final _Kind kind;
  double w;
  double h;
  int rank;
  int order = 0;
  double x = 0;

  /// 直接所属簇；边界节点为其所属簇。
  final String? cluster;
  double loopExtra = 0;
  final List<_V> up = [];
  final List<double> upW = [];
  final List<_V> down = [];
  final List<double> downW = [];

  _V(this.id, this.kind, this.w, this.h, this.rank, this.cluster);

  bool get isBorder => kind == _Kind.borderL || kind == _Kind.borderR;
  bool get isDummy => kind == _Kind.dummy || kind == _Kind.label;
}

/// 分层布局入口：先按连通分量拆开分别布局，再沿层的垂直方向依次排开。
LayoutResult layoutLayered(LayeredGraph g) {
  final parent = <String, String>{};
  String find(String x) {
    var r = x;
    while (parent[r] != null && parent[r] != r) {
      r = parent[r]!;
    }
    var c = x;
    while (parent[c] != null && parent[c] != r) {
      final n = parent[c]!;
      parent[c] = r;
      c = n;
    }
    return r;
  }

  void union(String a, String b) {
    parent.putIfAbsent(a, () => a);
    parent.putIfAbsent(b, () => b);
    final ra = find(a), rb = find(b);
    if (ra != rb) parent[rb] = ra;
  }

  final clusterParent = {for (final c in g.clusters) c.id: c.parent};
  String rootCluster(String c) {
    var cur = c;
    final seen = <String>{};
    while (clusterParent[cur] != null && clusterParent.containsKey(clusterParent[cur]) && seen.add(cur)) {
      cur = clusterParent[cur]!;
    }
    return '\u0000c:$cur';
  }

  for (final n in g.nodes) {
    parent.putIfAbsent(n.id, () => n.id);
    if (n.cluster != null && clusterParent.containsKey(n.cluster)) union(n.id, rootCluster(n.cluster!));
  }
  for (final c in g.clusters) {
    final k = rootCluster(c.id);
    parent.putIfAbsent(k, () => k);
  }
  for (final e in g.edges) {
    if (parent.containsKey(e.from) && parent.containsKey(e.to)) union(e.from, e.to);
  }
  final comps = <String, List<String>>{};
  for (final n in g.nodes) {
    comps.putIfAbsent(find(n.id), () => []).add(n.id);
  }
  for (final c in g.clusters) {
    comps.putIfAbsent(find(rootCluster(c.id)), () => []);
  }
  if (comps.length <= 1) return _layoutOne(g);

  final horizontal = g.rankdir == 'LR' || g.rankdir == 'RL';
  final outNodes = <String, Rect>{}, outClusters = <String, Rect>{};
  final outEdges = List<List<Offset>>.filled(g.edges.length, const []);
  final outLabels = List<Offset?>.filled(g.edges.length, null);
  final results = <(LayoutResult, List<int>)>[];
  for (final key in comps.keys) {
    final sub = LayeredGraph(
        rankdir: g.rankdir, nodesep: g.nodesep, ranksep: g.ranksep, edgesep: g.edgesep, clusterPad: g.clusterPad);
    final ids = comps[key]!.toSet();
    sub.nodes.addAll(g.nodes.where((n) => ids.contains(n.id)));
    sub.clusters.addAll(g.clusters.where((c) => find(rootCluster(c.id)) == key));
    final idx = <int>[];
    for (var i = 0; i < g.edges.length; i++) {
      if (ids.contains(g.edges[i].from)) {
        idx.add(i);
        sub.edges.add(g.edges[i]);
      }
    }
    results.add((_layoutOne(sub), idx));
  }
  var cross = 0.0, along = 0.0;
  for (final (r, _) in results) {
    along = math.max(along, horizontal ? r.size.width : r.size.height);
  }
  for (final (r, idx) in results) {
    final w = horizontal ? r.size.height : r.size.width;
    final l = horizontal ? r.size.width : r.size.height;
    // 沿层方向对齐到起始端（BT / RL 对齐到末端）
    final shiftAlong = (g.rankdir == 'BT' || g.rankdir == 'RL') ? along - l : 0.0;
    final d = horizontal ? Offset(shiftAlong, cross) : Offset(cross, shiftAlong);
    r.nodes.forEach((k, v) => outNodes[k] = v.shift(d));
    r.clusters.forEach((k, v) => outClusters[k] = v.shift(d));
    for (var j = 0; j < idx.length; j++) {
      outEdges[idx[j]] = [for (final p in r.edgePoints[j]) p + d];
      final lc = r.labelCenters[j];
      outLabels[idx[j]] = lc == null ? null : lc + d;
    }
    cross += w + g.nodesep;
  }
  cross -= g.nodesep;
  return LayoutResult(outNodes, outClusters, outEdges, outLabels, horizontal ? Size(along, cross) : Size(cross, along));
}

LayoutResult _layoutOne(LayeredGraph g) {
  final horizontal = g.rankdir == 'LR' || g.rankdir == 'RL';
  // ---------- 簇 ----------
  final clusterById = {for (final c in g.clusters) c.id: c};
  final chainCache = <String?, List<String>>{};
  List<String> chainOf(String? c) {
    if (c == null || !clusterById.containsKey(c)) return const [];
    return chainCache.putIfAbsent(c, () {
      final out = <String>[];
      String? cur = c;
      final seen = <String>{};
      while (cur != null && clusterById.containsKey(cur) && seen.add(cur)) {
        out.add(cur);
        cur = clusterById[cur]!.parent;
      }
      return out.reversed.toList();
    });
  }

  String? lca(String? a, String? b) {
    final ca = chainOf(a), cb = chainOf(b);
    String? r;
    for (var i = 0; i < math.min(ca.length, cb.length); i++) {
      if (ca[i] != cb[i]) break;
      r = ca[i];
    }
    return r;
  }

  final titleTop = <String, double>{}, titleBottom = <String, double>{}, titleLeft = <String, double>{};
  for (final c in g.clusters) {
    final th = c.titleHeight;
    switch (g.rankdir) {
      case 'BT':
        titleBottom[c.id] = th;
      case 'LR':
      case 'RL':
        titleLeft[c.id] = th;
      default:
        titleTop[c.id] = th;
    }
  }

  // 空簇放一个占位节点
  final nodes = [...g.nodes];
  final hasMember = <String>{};
  for (final n in nodes) {
    hasMember.addAll(chainOf(n.cluster));
  }
  for (final c in g.clusters) {
    if (!hasMember.contains(c.id)) {
      nodes.add(LayoutNode('\u0000empty:${c.id}', math.max(c.titleWidth, 20), 10, cluster: c.id));
      hasMember.addAll(chainOf(c.id));
    }
  }

  // ---------- 节点 ----------
  final vs = <String, _V>{};
  for (final n in nodes) {
    final w = horizontal ? n.height : n.width;
    final h = horizontal ? n.width : n.height;
    vs[n.id] = _V(n.id, _Kind.node, w, h, 0, clusterById.containsKey(n.cluster) ? n.cluster : null)
      ..loopExtra = n.selfLoopExtra;
  }
  final nodeOrderIndex = {for (var i = 0; i < nodes.length; i++) nodes[i].id: i};

  // ---------- 去环 ----------
  final edgeList = <int>[];
  for (var i = 0; i < g.edges.length; i++) {
    final e = g.edges[i];
    if (e.from == e.to || !vs.containsKey(e.from) || !vs.containsKey(e.to)) continue;
    edgeList.add(i);
  }
  final outAdj = <String, List<int>>{};
  for (final i in edgeList) {
    outAdj.putIfAbsent(g.edges[i].from, () => []).add(i);
  }
  final reversed = <int>{};
  final state = <String, int>{}; // 1 在栈上，2 完成
  void dfs(String v) {
    // 迭代式 DFS，避免深递归
    final stack = <(String, int)>[(v, 0)];
    state[v] = 1;
    while (stack.isNotEmpty) {
      final (cur, idx) = stack.last;
      final outs = outAdj[cur] ?? const [];
      if (idx < outs.length) {
        stack[stack.length - 1] = (cur, idx + 1);
        final ei = outs[idx];
        final to = g.edges[ei].to;
        final s = state[to] ?? 0;
        if (s == 1) {
          reversed.add(ei);
        } else if (s == 0) {
          state[to] = 1;
          stack.add((to, 0));
        }
      } else {
        state[cur] = 2;
        stack.removeLast();
      }
    }
  }

  // 先从无入边的节点开始，保持声明顺序
  final hasIn = <String>{for (final i in edgeList) g.edges[i].to};
  for (final n in nodes) {
    if (!hasIn.contains(n.id) && (state[n.id] ?? 0) == 0) dfs(n.id);
  }
  for (final n in nodes) {
    if ((state[n.id] ?? 0) == 0) dfs(n.id);
  }

  // 有向工作边（上 → 下）
  final wFrom = <int, String>{}, wTo = <int, String>{};
  for (final i in edgeList) {
    final e = g.edges[i];
    if (reversed.contains(i)) {
      wFrom[i] = e.to;
      wTo[i] = e.from;
    } else {
      wFrom[i] = e.from;
      wTo[i] = e.to;
    }
  }

  // ---------- 分层：最长路径 + 迭代收紧 ----------
  final preds = <String, List<int>>{}, succs = <String, List<int>>{};
  for (final i in edgeList) {
    succs.putIfAbsent(wFrom[i]!, () => []).add(i);
    preds.putIfAbsent(wTo[i]!, () => []).add(i);
  }
  int minlenOf(int i) => math.max(1, g.edges[i].minlen) * 2;
  final rank = <String, int>{};
  // 拓扑序
  final indeg = <String, int>{for (final n in nodes) n.id: 0};
  for (final i in edgeList) {
    indeg[wTo[i]!] = indeg[wTo[i]!]! + 1;
  }
  final queue = <String>[for (final n in nodes) if (indeg[n.id] == 0) n.id];
  final topo = <String>[];
  var qi = 0;
  while (qi < queue.length) {
    final v = queue[qi++];
    topo.add(v);
    for (final i in succs[v] ?? const <int>[]) {
      final t = wTo[i]!;
      indeg[t] = indeg[t]! - 1;
      if (indeg[t] == 0) queue.add(t);
    }
  }
  for (final v in topo) {
    var r = 0;
    for (final i in preds[v] ?? const <int>[]) {
      r = math.max(r, rank[wFrom[i]!]! + minlenOf(i));
    }
    rank[v] = r;
  }
  // 收紧：入边多就往上靠，出边多就往下靠；只有出边的源点贴近其后继
  for (var iter = 0; iter < 40; iter++) {
    var changed = false;
    for (final v in topo.reversed) {
      final ps = preds[v] ?? const <int>[], ss = succs[v] ?? const <int>[];
      var lo = -1 << 30, hi = 1 << 30;
      double win = 0, wout = 0;
      for (final i in ps) {
        lo = math.max(lo, rank[wFrom[i]!]! + minlenOf(i));
        win += g.edges[i].weight;
      }
      for (final i in ss) {
        hi = math.min(hi, rank[wTo[i]!]! - minlenOf(i));
        wout += g.edges[i].weight;
      }
      final cur = rank[v]!;
      int target = cur;
      if (wout > win && hi < (1 << 30)) {
        target = hi;
      } else if (win > wout && lo > (-1 << 30)) {
        target = lo;
      }
      if (target != cur && target >= (lo > (-1 << 30) ? lo : -1 << 30) && target <= hi) {
        rank[v] = target;
        changed = true;
      }
    }
    if (!changed) break;
  }
  var minRank = 1 << 30;
  for (final r in rank.values) {
    minRank = math.min(minRank, r);
  }
  for (final k in rank.keys.toList()) {
    rank[k] = rank[k]! - minRank;
    vs[k]!.rank = rank[k]!;
  }

  // ---------- 拆长边 ----------
  final edgeChains = <int, List<_V>>{};
  final labelOf = <int, _V>{};
  var dummyId = 0;
  void link(_V a, _V b, double w) {
    final kw = (a.isDummy && b.isDummy) ? 8.0 : ((a.isDummy || b.isDummy) ? 2.0 : 1.0);
    a.down.add(b);
    a.downW.add(w * kw);
    b.up.add(a);
    b.upW.add(w * kw);
  }

  for (final i in edgeList) {
    final e = g.edges[i];
    final a = vs[wFrom[i]!]!, b = vs[wTo[i]!]!;
    final cl = lca(a.cluster, b.cluster);
    final chain = <_V>[a];
    final labelRank = a.rank + ((b.rank - a.rank) / 2).floor();
    for (var r = a.rank + 1; r < b.rank; r++) {
      final isLabel = e.hasLabel && r == labelRank;
      final lw = horizontal ? e.labelHeight : e.labelWidth;
      final lh = horizontal ? e.labelWidth : e.labelHeight;
      final d = _V('\u0000d${dummyId++}', isLabel ? _Kind.label : _Kind.dummy, isLabel ? lw : 0, isLabel ? lh : 0, r, cl);
      vs[d.id] = d;
      chain.add(d);
      if (isLabel) labelOf[i] = d;
    }
    chain.add(b);
    // 反向边（回环）权重低一些，主干保持笔直
    final w = reversed.contains(i) ? e.weight * 0.3 : e.weight;
    for (var k = 0; k < chain.length - 1; k++) {
      link(chain[k], chain[k + 1], w);
    }
    edgeChains[i] = chain;
  }

  // ---------- 簇边界 ----------
  final cMin = <String, int>{}, cMax = <String, int>{};
  for (final v in vs.values) {
    for (final c in chainOf(v.cluster)) {
      cMin[c] = math.min(cMin[c] ?? (1 << 30), v.rank);
      cMax[c] = math.max(cMax[c] ?? -1, v.rank);
    }
  }
  final bordersL = <String, List<_V>>{}, bordersR = <String, List<_V>>{};
  for (final c in g.clusters) {
    if (!cMin.containsKey(c.id)) continue;
    for (var r = cMin[c.id]!; r <= cMax[c.id]!; r++) {
      final l = _V('\u0000L:${c.id}:$r', _Kind.borderL, 0, 0, r, c.id);
      final rr = _V('\u0000R:${c.id}:$r', _Kind.borderR, 0, 0, r, c.id);
      vs[l.id] = l;
      vs[rr.id] = rr;
      bordersL.putIfAbsent(c.id, () => []).add(l);
      bordersR.putIfAbsent(c.id, () => []).add(rr);
    }
  }

  // ---------- 排序 ----------
  var maxRank = 0;
  for (final v in vs.values) {
    maxRank = math.max(maxRank, v.rank);
  }
  final layers = List.generate(maxRank + 1, (_) => <_V>[]);
  {
    // 初始顺序：按声明顺序 DFS
    final visited = <_V>{};
    void visit(_V v) {
      final st = <_V>[v];
      while (st.isNotEmpty) {
        final cur = st.removeLast();
        if (!visited.add(cur)) continue;
        layers[cur.rank].add(cur);
        for (final d in cur.down.reversed) {
          if (!visited.contains(d)) st.add(d);
        }
      }
    }

    final starts = nodes.map((n) => vs[n.id]!).toList()
      ..sort((a, b) {
        final c = a.rank.compareTo(b.rank);
        return c != 0 ? c : nodeOrderIndex[a.id]!.compareTo(nodeOrderIndex[b.id]!);
      });
    for (final v in starts) {
      visit(v);
    }
    for (final v in vs.values) {
      if (!visited.contains(v)) {
        visited.add(v);
        layers[v.rank].add(v);
      }
    }
  }

  void assignOrder(List<_V> layer) {
    for (var i = 0; i < layer.length; i++) {
      layer[i].order = i;
    }
  }

  // 簇的全局位置键：成员在各层的相对位置平均
  final clusterKey = <String?, double>{};
  void updateClusterKeys() {
    if (g.clusters.isEmpty) return;
    final sum = <String, double>{}, cnt = <String, int>{};
    for (final layer in layers) {
      final n = math.max(1, layer.length - 1);
      for (final v in layer) {
        if (v.isBorder) continue;
        for (final c in chainOf(v.cluster)) {
          sum[c] = (sum[c] ?? 0) + v.order / n;
          cnt[c] = (cnt[c] ?? 0) + 1;
        }
      }
    }
    clusterKey.clear();
    for (final c in sum.keys) {
      clusterKey[c] = sum[c]! / cnt[c]!;
    }
  }

  // 层内按簇层级排序，保证簇连续、边界在两端
  List<_V> hierSort(List<_V> layer, Map<_V, double> bary) {
    final root = _Group(null);
    for (final v in layer) {
      var grp = root;
      for (final c in chainOf(v.cluster)) {
        grp = grp.children.putIfAbsent(c, () => _Group(c));
      }
      grp.items.add(v);
    }
    final out = <_V>[];
    void emit(_Group grp) {
      final entries = <(double, Object)>[];
      for (final v in grp.items) {
        if (v.isBorder && v.cluster == grp.id) continue;
        entries.add((bary[v] ?? v.order.toDouble(), v));
      }
      for (final child in grp.children.values) {
        entries.add((child.bary(bary), child));
      }
      _stableSortBy(entries, (e) => e.$1);
      // 同级子簇在各层的先后保持一致（否则簇矩形会互相压住）
      final slots = <int>[];
      final groups = <_Group>[];
      for (var k = 0; k < entries.length; k++) {
        if (entries[k].$2 is _Group) {
          slots.add(k);
          groups.add(entries[k].$2 as _Group);
        }
      }
      if (groups.length > 1) {
        _stableSortBy(groups, (gr) => clusterKey[gr.id] ?? 0);
        for (var k = 0; k < slots.length; k++) {
          entries[slots[k]] = (0, groups[k]);
        }
      }
      final l = grp.items.where((v) => v.kind == _Kind.borderL && v.cluster == grp.id);
      final r = grp.items.where((v) => v.kind == _Kind.borderR && v.cluster == grp.id);
      out.addAll(l);
      for (final e in entries) {
        final o = e.$2;
        if (o is _V) {
          out.add(o);
        } else {
          emit(o as _Group);
        }
      }
      out.addAll(r);
    }

    emit(root);
    return out;
  }

  for (var r = 0; r <= maxRank; r++) {
    assignOrder(layers[r]);
  }
  updateClusterKeys();
  for (var r = 0; r <= maxRank; r++) {
    layers[r] = hierSort(layers[r], const {});
    assignOrder(layers[r]);
  }

  int crossingsBetween(List<_V> upper) {
    // 上层到下层的线段，按上层位置排序后统计下层逆序数
    final segs = <(int, int)>[];
    for (final u in upper) {
      for (final d in u.down) {
        segs.add((u.order, d.order));
      }
    }
    if (segs.length < 2) return 0;
    segs.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
    var maxO = 0;
    for (final s in segs) {
      maxO = math.max(maxO, s.$2);
    }
    final tree = List<int>.filled(maxO + 2, 0);
    var count = 0;
    var seen = 0;
    for (final s in segs) {
      // 已插入的、下端大于当前的数量
      var i = s.$2 + 1, le = 0;
      while (i > 0) {
        le += tree[i];
        i -= i & -i;
      }
      count += seen - le;
      i = s.$2 + 1;
      while (i < tree.length) {
        tree[i]++;
        i += i & -i;
      }
      seen++;
    }
    return count;
  }

  int totalCrossings() {
    var c = 0;
    for (var r = 0; r < maxRank; r++) {
      c += crossingsBetween(layers[r]);
    }
    return c;
  }

  var best = [for (final l in layers) [...l]];
  var bestCross = totalCrossings();
  final iterations = vs.length > 1500 ? 8 : 24;
  for (var it = 0; it < iterations && bestCross > 0; it++) {
    final downSweep = it.isEven;
    final rs = downSweep ? [for (var r = 1; r <= maxRank; r++) r] : [for (var r = maxRank - 1; r >= 0; r--) r];
    for (final r in rs) {
      final bary = <_V, double>{};
      for (final v in layers[r]) {
        final ns = downSweep ? v.up : v.down;
        final ws = downSweep ? v.upW : v.downW;
        if (ns.isEmpty) continue;
        double s = 0, w = 0;
        for (var k = 0; k < ns.length; k++) {
          s += ns[k].order * ws[k];
          w += ws[k];
        }
        bary[v] = s / w;
      }
      layers[r] = hierSort(layers[r], bary);
      assignOrder(layers[r]);
    }
    _transpose(layers, chainOf, maxRank);
    updateClusterKeys();
    final c = totalCrossings();
    if (c < bestCross) {
      bestCross = c;
      best = [for (final l in layers) [...l]];
    }
  }
  for (var r = 0; r <= maxRank; r++) {
    layers[r]
      ..clear()
      ..addAll(best[r]);
    assignOrder(layers[r]);
  }

  // ---------- y 坐标 ----------
  final rowH = List<double>.filled(maxRank + 1, 0);
  final topExtra = List<double>.filled(maxRank + 1, 0), botExtra = List<double>.filled(maxRank + 1, 0);
  for (var r = 0; r <= maxRank; r++) {
    for (final v in layers[r]) {
      rowH[r] = math.max(rowH[r], v.h);
      double te = 0, be = 0;
      for (final c in chainOf(v.cluster)) {
        if (cMin[c] == r) te += g.clusterPad + (titleTop[c] ?? 0);
        if (cMax[c] == r) be += g.clusterPad + (titleBottom[c] ?? 0);
      }
      topExtra[r] = math.max(topExtra[r], te);
      botExtra[r] = math.max(botExtra[r], be);
    }
  }
  final rowTop = List<double>.filled(maxRank + 1, 0);
  var yCursor = topExtra[0];
  for (var r = 0; r <= maxRank; r++) {
    if (r > 0) yCursor += g.ranksep / 2 + botExtra[r - 1] + topExtra[r];
    rowTop[r] = yCursor;
    yCursor += rowH[r];
  }

  // ---------- x 坐标 ----------
  double sep(_V a, _V b) {
    var s = (a.w + b.w) / 2 + a.loopExtra;
    if (a.kind == _Kind.borderL) {
      s += g.clusterPad + (titleLeft[a.cluster] ?? 0);
    } else if (b.kind == _Kind.borderR) {
      s += g.clusterPad;
    } else if (a.kind == _Kind.borderR || b.kind == _Kind.borderL) {
      s += g.nodesep * 0.6;
    } else if (a.isDummy && b.isDummy) {
      s += g.edgesep;
    } else if (a.isDummy || b.isDummy) {
      s += (g.nodesep + g.edgesep) / 2;
    } else {
      s += g.nodesep;
    }
    return s;
  }

  for (final layer in layers) {
    var x = 0.0;
    for (var i = 0; i < layer.length; i++) {
      if (i > 0) x += sep(layer[i - 1], layer[i]);
      layer[i].x = x;
    }
  }

  void place(List<_V> layer, List<double> desired, List<double> weight) {
    final n = layer.length;
    if (n == 0) return;
    final cum = List<double>.filled(n, 0);
    for (var i = 1; i < n; i++) {
      cum[i] = cum[i - 1] + sep(layer[i - 1], layer[i]);
    }
    // PAVA：最小化 Σw(y - t)²，约束 y 非降
    final bw = <double>[], bs = <double>[], bc = <int>[];
    for (var i = 0; i < n; i++) {
      final w = math.max(weight[i], 1e-4);
      bw.add(w);
      bs.add(w * (desired[i] - cum[i]));
      bc.add(1);
      while (bw.length > 1 && bs[bs.length - 2] / bw[bw.length - 2] > bs.last / bw.last) {
        final w2 = bw.removeLast(), s2 = bs.removeLast(), c2 = bc.removeLast();
        bw[bw.length - 1] += w2;
        bs[bs.length - 1] += s2;
        bc[bc.length - 1] += c2;
      }
    }
    var i = 0;
    for (var b = 0; b < bw.length; b++) {
      final y = bs[b] / bw[b];
      for (var k = 0; k < bc[b]; k++) {
        layer[i].x = y + cum[i];
        i++;
      }
    }
  }

  double borderTarget(_V v, {required bool extreme}) {
    final list = v.kind == _Kind.borderL ? bordersL[v.cluster]! : bordersR[v.cluster]!;
    if (extreme) {
      var m = v.kind == _Kind.borderL ? double.infinity : -double.infinity;
      for (final b in list) {
        m = v.kind == _Kind.borderL ? math.min(m, b.x) : math.max(m, b.x);
      }
      return m;
    }
    var s = 0.0;
    for (final b in list) {
      s += b.x;
    }
    return s / list.length;
  }

  void sweep(int r, {required bool useUp, required bool useDown, double borderWeight = 3, bool extreme = false}) {
    final layer = layers[r];
    final desired = List<double>.filled(layer.length, 0), weight = List<double>.filled(layer.length, 0);
    for (var i = 0; i < layer.length; i++) {
      final v = layer[i];
      if (v.isBorder) {
        desired[i] = borderTarget(v, extreme: extreme);
        weight[i] = borderWeight;
        continue;
      }
      double s = 0, w = 0;
      if (useUp) {
        for (var k = 0; k < v.up.length; k++) {
          s += v.up[k].x * v.upW[k];
          w += v.upW[k];
        }
      }
      if (useDown) {
        for (var k = 0; k < v.down.length; k++) {
          s += v.down[k].x * v.downW[k];
          w += v.downW[k];
        }
      }
      if (w > 0) {
        desired[i] = s / w;
        weight[i] = w;
      } else {
        desired[i] = v.x;
        weight[i] = 0.01;
      }
    }
    place(layer, desired, weight);
  }

  final xIters = vs.length > 3000 ? 4 : 10;
  for (var it = 0; it < xIters; it++) {
    for (var r = 1; r <= maxRank; r++) {
      sweep(r, useUp: true, useDown: false);
    }
    for (var r = maxRank - 1; r >= 0; r--) {
      sweep(r, useUp: false, useDown: true);
    }
  }
  for (var it = 0; it < 3; it++) {
    for (var r = 0; r <= maxRank; r++) {
      sweep(r, useUp: true, useDown: true);
    }
    for (var r = maxRank; r >= 0; r--) {
      sweep(r, useUp: true, useDown: true);
    }
  }
  // 簇边界对齐：同一簇同一侧的边界在各层取同一个 x。
  // 把它们合成一个变量，按层内先后建约束图，从左往右「只往右推」求一个可行解。
  void alignBorders() {
    String key(_V v) => v.isBorder ? '${v.kind == _Kind.borderL ? 'L' : 'R'}\u0000${v.cluster}' : v.id;
    final want = <String, double>{};
    for (final v in vs.values) {
      final k = key(v);
      if (v.kind == _Kind.borderL) {
        want[k] = math.min(want[k] ?? double.infinity, v.x);
      } else if (v.kind == _Kind.borderR) {
        want[k] = math.max(want[k] ?? -double.infinity, v.x);
      } else {
        want[k] = v.x;
      }
    }
    final incoming = <String, List<(String, double)>>{};
    final outgoing = <String, List<String>>{};
    final indeg = <String, int>{for (final k in want.keys) k: 0};
    for (final layer in layers) {
      for (var i = 1; i < layer.length; i++) {
        final a = key(layer[i - 1]), b = key(layer[i]);
        incoming.putIfAbsent(b, () => []).add((a, sep(layer[i - 1], layer[i])));
        outgoing.putIfAbsent(a, () => []).add(b);
        indeg[b] = indeg[b]! + 1;
      }
    }
    final q = [for (final e in indeg.entries) if (e.value == 0) e.key];
    final x = <String, double>{};
    var qi = 0;
    while (qi < q.length) {
      final k = q[qi++];
      var v = want[k]!;
      for (final (p, s) in incoming[k] ?? const <(String, double)>[]) {
        v = math.max(v, (x[p] ?? want[p]!) + s);
      }
      x[k] = v;
      for (final o in outgoing[k] ?? const <String>[]) {
        indeg[o] = indeg[o]! - 1;
        if (indeg[o] == 0) q.add(o);
      }
    }
    if (x.length < want.length) return; // 有环（理论上不会），放弃对齐
    for (final v in vs.values) {
      v.x = x[key(v)]!;
    }
  }

  if (g.clusters.isNotEmpty) {
    alignBorders();
    for (var it = 0; it < 2; it++) {
      for (var r = 0; r <= maxRank; r++) {
        sweep(r, useUp: true, useDown: true, borderWeight: 1e6, extreme: true);
      }
      for (var r = maxRank; r >= 0; r--) {
        sweep(r, useUp: true, useDown: true, borderWeight: 1e6, extreme: true);
      }
    }
    alignBorders();
  }
  var minX = double.infinity;
  for (final v in vs.values) {
    minX = math.min(minX, v.x - v.w / 2);
  }
  for (final v in vs.values) {
    v.x -= minX;
  }

  // ---------- 输出（布局空间） ----------
  Offset center(_V v) => Offset(v.x, rowTop[v.rank] + rowH[v.rank] / 2);
  final clusterRects = <String, Rect>{};
  // 自底向上计算簇矩形
  final byDepth = [...g.clusters.where((c) => cMin.containsKey(c.id))]
    ..sort((a, b) => chainOf(b.id).length.compareTo(chainOf(a.id).length));
  for (final c in byDepth) {
    final ls = bordersL[c.id]!, rs = bordersR[c.id]!;
    var left = double.infinity, right = -double.infinity;
    for (final b in ls) {
      left = math.min(left, b.x);
    }
    for (final b in rs) {
      right = math.max(right, b.x);
    }
    var top = rowTop[cMin[c.id]!], bottom = rowTop[cMax[c.id]!] + rowH[cMax[c.id]!];
    for (final other in g.clusters) {
      if (other.parent == c.id && clusterRects.containsKey(other.id)) {
        top = math.min(top, clusterRects[other.id]!.top);
        bottom = math.max(bottom, clusterRects[other.id]!.bottom);
      }
    }
    top -= g.clusterPad + (titleTop[c.id] ?? 0);
    bottom += g.clusterPad + (titleBottom[c.id] ?? 0);
    var rect = Rect.fromLTRB(left, top, right, bottom);
    // 标题宽度不够时两侧扩一点
    final need = c.titleWidth + 2 * g.clusterPad;
    if (!horizontal && rect.width < need) {
      final d = (need - rect.width) / 2;
      rect = Rect.fromLTRB(rect.left - d, rect.top, rect.right + d, rect.bottom);
    } else if (horizontal && rect.height < need) {
      final d = (need - rect.height) / 2;
      rect = Rect.fromLTRB(rect.left, rect.top - d, rect.right, rect.bottom + d);
    }
    clusterRects[c.id] = rect;
  }

  // 包围盒
  var bx0 = double.infinity, by0 = double.infinity, bx1 = -double.infinity, by1 = -double.infinity;
  void addRect(Rect r) {
    bx0 = math.min(bx0, r.left);
    by0 = math.min(by0, r.top);
    bx1 = math.max(bx1, r.right);
    by1 = math.max(by1, r.bottom);
  }

  for (final v in vs.values) {
    if (v.isBorder) continue;
    final c = center(v);
    addRect(Rect.fromCenter(center: c, width: v.w + v.loopExtra * 2, height: v.h));
  }
  for (final r in clusterRects.values) {
    addRect(r);
  }
  if (bx0 == double.infinity) {
    bx0 = by0 = 0;
    bx1 = by1 = 0;
  }
  final lw = bx1 - bx0, lh = by1 - by0;

  Offset tf(Offset p) {
    final x = p.dx - bx0, y = p.dy - by0;
    switch (g.rankdir) {
      case 'BT':
        return Offset(x, lh - y);
      case 'LR':
        return Offset(y, x);
      case 'RL':
        return Offset(lh - y, x);
      default:
        return Offset(x, y);
    }
  }

  Rect tfRect(Rect r) => Rect.fromPoints(tf(r.topLeft), tf(r.bottomRight));

  final outNodes = <String, Rect>{};
  for (final n in g.nodes) {
    final v = vs[n.id]!;
    outNodes[n.id] = Rect.fromCenter(center: tf(center(v)), width: n.width, height: n.height);
  }
  final outClusters = {for (final e in clusterRects.entries) e.key: tfRect(e.value)};
  final outEdges = <List<Offset>>[];
  final labels = <Offset?>[];
  for (var i = 0; i < g.edges.length; i++) {
    final chain = edgeChains[i];
    if (chain == null) {
      outEdges.add(const []);
      labels.add(null);
      continue;
    }
    var pts = chain.map((v) => tf(center(v))).toList();
    if (reversed.contains(i)) pts = pts.reversed.toList();
    outEdges.add(pts);
    final lv = labelOf[i];
    labels.add(lv == null ? null : tf(center(lv)));
  }
  final size = horizontal ? Size(lh, lw) : Size(lw, lh);
  return LayoutResult(outNodes, outClusters, outEdges, labels, size);
}

class _Group {
  final String? id;
  final List<_V> items = [];
  final Map<String, _Group> children = {};

  _Group(this.id);

  double bary(Map<_V, double> b) {
    double s = 0;
    var n = 0;
    void walk(_Group g) {
      for (final v in g.items) {
        if (v.isBorder) continue;
        s += b[v] ?? v.order.toDouble();
        n++;
      }
      for (final c in g.children.values) {
        walk(c);
      }
    }

    walk(this);
    if (n == 0) {
      for (final v in items) {
        s += v.order;
        n++;
      }
    }
    return n == 0 ? 0 : s / n;
  }
}

void _stableSortBy<T>(List<T> list, double Function(T) key) {
  final indexed = [for (var i = 0; i < list.length; i++) (i, list[i])];
  indexed.sort((a, b) {
    final c = key(a.$2).compareTo(key(b.$2));
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  for (var i = 0; i < list.length; i++) {
    list[i] = indexed[i].$2;
  }
}

/// 相邻同簇节点互换能减少交叉就换。
void _transpose(List<List<_V>> layers, List<String> Function(String?) chainOf, int maxRank) {
  int cross(_V a, _V b) {
    // a 在 b 左侧时，两者邻边之间的交叉数
    var c = 0;
    for (final ua in a.up) {
      for (final ub in b.up) {
        if (ua.order > ub.order) c++;
      }
    }
    for (final da in a.down) {
      for (final db in b.down) {
        if (da.order > db.order) c++;
      }
    }
    return c;
  }

  for (var pass = 0; pass < 4; pass++) {
    var improved = false;
    for (var r = 0; r <= maxRank; r++) {
      final layer = layers[r];
      for (var i = 0; i < layer.length - 1; i++) {
        final a = layer[i], b = layer[i + 1];
        if (a.isBorder || b.isBorder || a.cluster != b.cluster) continue;
        if (a.up.length + a.down.length + b.up.length + b.down.length > 40) continue;
        final before = cross(a, b), after = cross(b, a);
        if (after < before) {
          layer[i] = b;
          layer[i + 1] = a;
          a.order = i + 1;
          b.order = i;
          improved = true;
        }
      }
    }
    if (!improved) break;
  }
}
