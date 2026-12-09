// gitGraph：分支、提交、合并、拣选。
import 'dart:math' as math;
import 'dart:ui' show Color, Offset, Rect, Size;

import '../diagram.dart';
import '../scene.dart';
import '../source.dart';
import '../style.dart';

class _Commit {
  final String? id;
  final String branch;
  final List<int> parents;
  final String type; // NORMAL / HIGHLIGHT / REVERSE
  final String? tag;
  final String? msg;
  final bool merge;
  final bool cherry;

  _Commit(this.id, this.branch, this.parents, this.type, this.tag, this.msg, {this.merge = false, this.cherry = false});
}

class GitGraphModel extends DiagramModel {
  String dir = 'LR';
  final List<String> branches = ['main'];
  final Map<String, double> order = {};
  final List<_Commit> commits = [];

  @override
  String get kind => 'gitGraph';

  @override
  Scene build(RenderCtx ctx) {
    final t = ctx.theme;
    final fs = ctx.fs;
    final small = fs * 0.85;
    final items = <SceneItem>[];
    final lanes = [...branches]..sort((a, b) => (order[a] ?? branches.indexOf(a).toDouble())
        .compareTo(order[b] ?? branches.indexOf(b).toDouble()));
    final laneOf = {for (var i = 0; i < lanes.length; i++) lanes[i]: i};
    Color colorOf(String b) => t.paletteAt(laneOf[b]!);
    final vertical = dir == 'TB' || dir == 'BT';
    final labels = [
      for (final c in commits) (c.msg ?? c.id) == null ? null : ctx.text(c.msg ?? c.id!, size: small, maxWidth: fs * 10),
    ];
    final bTbs = {for (final b in lanes) b: ctx.text(b, size: small, bold: true)};
    final laneGap = vertical ? math.max(70.0, bTbs.values.map((e) => e.width + 24).fold(0.0, math.max)) : 56.0;
    final head = vertical ? 40.0 : bTbs.values.map((e) => e.width + 24).fold(0.0, math.max) + 16;
    // 每个提交在主轴上的位置
    final pos = <double>[];
    var cur = head + 20;
    for (var i = 0; i < commits.length; i++) {
      final lw = labels[i]?.width ?? 0;
      final step = vertical ? 48.0 : math.max(54.0, lw + 14);
      if (i > 0) cur += step / 2;
      pos.add(cur);
      cur += step / 2;
    }
    final mainLen = cur + 20;
    Offset at(int i) {
      final lane = laneOf[commits[i].branch]!;
      final cross = 30 + lane * laneGap;
      final along = pos[i];
      if (!vertical) return Offset(along, cross);
      return Offset(cross, dir == 'BT' ? mainLen - along : along);
    }

    // 分支线
    for (final b in lanes) {
      final idx = [for (var i = 0; i < commits.length; i++) if (commits[i].branch == b) i];
      final lane = laneOf[b]!;
      final cross = 30 + lane * laneGap;
      final c = colorOf(b);
      final a0 = head, a1 = mainLen - 10;
      final p0 = vertical ? Offset(cross, dir == 'BT' ? mainLen - a0 : a0) : Offset(a0, cross);
      final p1 = vertical ? Offset(cross, dir == 'BT' ? mainLen - a1 : a1) : Offset(a1, cross);
      items.add(ShapeItem(PathData.line(p0, p1), stroke: t.gridLine, strokeWidth: 1, dash: const [4, 4]));
      // 标签
      final tb = bTbs[b]!;
      final lr = vertical
          ? Rect.fromCenter(center: Offset(cross, dir == 'BT' ? mainLen - 16 : 16), width: tb.width + 16, height: tb.height + 8)
          : Rect.fromLTWH(6, cross - (tb.height + 8) / 2, tb.width + 16, tb.height + 8);
      items.add(ShapeItem(PathData.rect(lr, radius: 5), fill: c));
      items.add(tb.at(lr.center.dx, lr.center.dy, readableOn(c)));
      if (idx.isEmpty) continue;
    }
    // 连线
    final lines = <SceneItem>[];
    for (var i = 0; i < commits.length; i++) {
      final c = commits[i];
      final pc = at(i);
      for (var k = 0; k < c.parents.length; k++) {
        final p = c.parents[k];
        final pp = at(p);
        final mergeIn = k > 0;
        final color = colorOf(mergeIn ? commits[p].branch : c.branch);
        List<Offset> pts;
        if ((pp.dx - pc.dx).abs() < 0.5 || (pp.dy - pc.dy).abs() < 0.5) {
          pts = [pp, pc];
        } else if (!vertical) {
          pts = mergeIn ? [pp, Offset(pc.dx, pp.dy), pc] : [pp, Offset(pp.dx, pc.dy), pc];
        } else {
          pts = mergeIn ? [pp, Offset(pp.dx, pc.dy), pc] : [pp, Offset(pc.dx, pp.dy), pc];
        }
        lines.add(ShapeItem(PathData.rounded(pts, radius: 16), stroke: color, strokeWidth: 2.5));
      }
    }
    items.addAll(lines);
    // 提交点
    var maxCross = 30 + (lanes.length - 1) * laneGap + 30;
    for (var i = 0; i < commits.length; i++) {
      final c = commits[i];
      final p = at(i);
      final color = colorOf(c.branch);
      const r = 9.0;
      if (c.type == 'HIGHLIGHT') {
        items.add(ShapeItem(PathData.rect(Rect.fromCenter(center: p, width: 18, height: 18), radius: 2),
            fill: color, stroke: t.background, strokeWidth: 2));
      } else if (c.type == 'REVERSE') {
        items.add(ShapeItem(PathData.circle(p, r), fill: color, stroke: t.background, strokeWidth: 2));
        items.add(ShapeItem(PathData.line(p + const Offset(-5, -5), p + const Offset(5, 5)), stroke: t.background, strokeWidth: 2));
        items.add(ShapeItem(PathData.line(p + const Offset(-5, 5), p + const Offset(5, -5)), stroke: t.background, strokeWidth: 2));
      } else if (c.merge) {
        items.add(ShapeItem(PathData.circle(p, r), fill: t.background, stroke: color, strokeWidth: 3));
        items.add(ShapeItem(PathData.circle(p, 4), fill: color));
      } else if (c.cherry) {
        items.add(ShapeItem(PathData.circle(p, r), fill: color, stroke: t.background, strokeWidth: 2));
        items.add(ShapeItem(PathData.circle(p, 3.5), fill: t.background));
      } else {
        items.add(ShapeItem(PathData.circle(p, r), fill: color, stroke: t.background, strokeWidth: 2));
      }
      final lb = labels[i];
      if (lb != null) {
        final lr = vertical
            ? Rect.fromLTWH(p.dx + 14, p.dy - (lb.height + 4) / 2, lb.width + 8, lb.height + 4)
            : Rect.fromCenter(center: Offset(p.dx, p.dy + 16 + (lb.height + 4) / 2), width: lb.width + 8, height: lb.height + 4);
        items.add(ShapeItem(PathData.rect(lr, radius: 3), fill: t.isDark ? const Color(0xFF22262A) : const Color(0xFFF0F1F3)));
        items.add(lb.at(lr.center.dx, lr.center.dy, t.text));
        maxCross = math.max(maxCross, vertical ? lr.right + 6 : lr.bottom + 6);
      }
      if (c.tag != null) {
        final tb = ctx.text(c.tag!, size: small);
        final tr = vertical
            ? Rect.fromLTWH(p.dx - 14 - tb.width - 14, p.dy - (tb.height + 4) / 2, tb.width + 14, tb.height + 4)
            : Rect.fromCenter(center: Offset(p.dx, p.dy - 16 - (tb.height + 4) / 2), width: tb.width + 14, height: tb.height + 4);
        final notch = vertical
            ? [tr.topLeft, Offset(tr.right, tr.top), Offset(tr.right + 6, tr.center.dy), Offset(tr.right, tr.bottom), tr.bottomLeft]
            : [Offset(tr.left, tr.top), tr.topRight, tr.bottomRight, Offset(tr.center.dx + 5, tr.bottom), Offset(tr.center.dx, tr.bottom + 5), Offset(tr.center.dx - 5, tr.bottom), tr.bottomLeft];
        items.add(ShapeItem(PathData.polygon(notch), fill: t.noteFill, stroke: t.noteStroke));
        items.add(tb.at(tr.center.dx, tr.center.dy, t.noteText));
      }
    }
    // 标签可能伸到上方 / 左侧：整体平移
    var minX = 0.0, minY = 0.0;
    for (final c in commits) {
      if (c.tag == null) continue;
      final p = at(commits.indexOf(c));
      final tb = ctx.text(c.tag!, size: small);
      if (vertical) {
        minX = math.min(minX, p.dx - 28 - tb.width - 4);
      } else {
        minY = math.min(minY, p.dy - 22 - tb.height - 10);
      }
    }
    final size = vertical ? Size(maxCross - minX, mainLen) : Size(mainLen, maxCross - minY);
    return Scene([for (final it in items) it.translated(-minX, -minY)], size, t.background);
  }
}

GitGraphModel parseGitGraph(Preprocessed pre) {
  final m = GitGraphModel();
  final hm = RegExp(r'^\s*gitGraph\s*(LR|TB|BT)?\s*:?', caseSensitive: false).firstMatch(pre.lines.first.text);
  if (hm?[1] != null) m.dir = hm![1]!.toUpperCase();
  var cur = 'main';
  final heads = <String, int?>{'main': null};
  final ids = <String, int>{};
  Map<String, String> opts(String s) {
    final out = <String, String>{};
    for (final mm in RegExp(r'(\w+)\s*:\s*("([^"]*)"|\S+)').allMatches(s)) {
      out[mm[1]!] = mm[3] ?? mm[2]!;
    }
    return out;
  }

  void add(_Commit c) {
    m.commits.add(c);
    final i = m.commits.length - 1;
    heads[c.branch] = i;
    if (c.id != null) ids[c.id!] = i;
  }

  for (final l in pre.lines.skip(1)) {
    final s = l.trimmed;
    final kw = RegExp(r'^([A-Za-z\-]+)').firstMatch(s)?[1] ?? '';
    final rest = s.substring(kw.length).trim();
    switch (kw) {
      case 'commit':
        final o = opts(rest);
        final h = heads[cur];
        add(_Commit(o['id'], cur, [?h], (o['type'] ?? 'NORMAL').toUpperCase(), o['tag'], o['msg']));
      case 'branch':
        final name = rest.split(RegExp(r'\s+')).first.replaceAll('"', '');
        if (heads.containsKey(name)) throw DiagramException('分支「$name」已存在', l.no);
        final o = opts(rest);
        heads[name] = heads[cur];
        m.branches.add(name);
        final ord = double.tryParse(o['order'] ?? '');
        if (ord != null) m.order[name] = ord;
        cur = name;
      case 'checkout':
      case 'switch':
        final name = rest.replaceAll('"', '').trim();
        if (!heads.containsKey(name)) throw DiagramException('分支「$name」不存在，先用 branch 创建', l.no);
        cur = name;
      case 'merge':
        final name = rest.split(RegExp(r'\s+')).first.replaceAll('"', '');
        if (!heads.containsKey(name)) throw DiagramException('要合并的分支「$name」不存在', l.no);
        if (name == cur) throw DiagramException('不能把分支合并到自身', l.no);
        final o = opts(rest);
        final a = heads[cur], b = heads[name];
        if (b == null) throw DiagramException('分支「$name」还没有提交，无法合并', l.no);
        add(_Commit(o['id'], cur, [?a, b], (o['type'] ?? 'NORMAL').toUpperCase(), o['tag'], null, merge: true));
      case 'cherry-pick':
        final o = opts(rest);
        final src = ids[o['id'] ?? ''];
        if (src == null) throw DiagramException('cherry-pick 的提交 id「${o['id']}」不存在', l.no);
        final h = heads[cur];
        add(_Commit(null, cur, [?h], 'NORMAL', o['tag'], 'cherry: ${o['id']}', cherry: true));
      case 'accTitle':
      case 'accDescr':
      case 'title':
        break;
      default:
        throw DiagramException('无法识别「$s」，应为 commit / branch / checkout / merge / cherry-pick', l.no);
    }
  }
  if (m.commits.isEmpty) throw DiagramException('gitGraph 没有任何提交', pre.lines.first.no);
  return m;
}
