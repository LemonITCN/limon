// pie：饼图。
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import '../diagram.dart';
import '../scene.dart';
import '../source.dart';
import '../style.dart';
import '../text.dart';

class PieModel extends DiagramModel {
  String? title;
  bool showData = false;
  final List<(String, double)> slices = [];

  @override
  String get kind => 'pie';

  @override
  bool get drawsOwnTitle => title != null;

  @override
  Scene build(RenderCtx ctx) {
    final t = ctx.theme;
    final fs = ctx.fs;
    final items = <SceneItem>[];
    var y = 0.0;
    final total = slices.fold(0.0, (s, e) => s + e.$2);
    const radius = 130.0;
    // 图例
    final legend = <TextBlock>[];
    for (final (label, v) in slices) {
      legend.add(ctx.text(showData ? '$label [${_fmt(v)}]' : label, maxWidth: fs * 20));
    }
    final legendW = legend.isEmpty ? 0.0 : legend.map((b) => b.width).reduce(math.max) + 26;
    final width = radius * 2 + 40 + legendW + 10;
    if (title != null && title!.isNotEmpty) {
      final tb = ctx.text(title!, size: fs * 1.25, bold: true, maxWidth: width);
      items.add(tb.at(width / 2, tb.height / 2, t.text));
      y += tb.height + 16;
    }
    final c = Offset(radius + 4, y + radius + 4);
    var a0 = -math.pi / 2;
    final ordered = [for (var i = 0; i < slices.length; i++) i];
    for (final i in ordered) {
      final v = slices[i].$2;
      if (v <= 0 || total <= 0) continue;
      final sweep = v / total * math.pi * 2;
      final color = t.paletteAt(i);
      if (sweep >= math.pi * 2 - 1e-6) {
        items.add(ShapeItem(PathData.circle(c, radius), fill: color, stroke: t.background, strokeWidth: 1.5));
      } else {
        final a1 = a0 + sweep;
        final p0 = c + Offset(math.cos(a0), math.sin(a0)) * radius;
        final p1 = c + Offset(math.cos(a1), math.sin(a1)) * radius;
        final path = PathData()
          ..moveTo(c.dx, c.dy)
          ..lineTo(p0.dx, p0.dy)
          ..arcTo(radius, radius, p1.dx, p1.dy, largeArc: sweep > math.pi, sweep: true)
          ..close();
        items.add(ShapeItem(path, fill: color, stroke: t.background, strokeWidth: 1.5));
      }
      final pct = v / total * 100;
      if (pct >= 3) {
        final mid = a0 + sweep / 2;
        final lp = c + Offset(math.cos(mid), math.sin(mid)) * radius * 0.68;
        final tb = ctx.text('${pct.toStringAsFixed(pct < 10 ? 1 : 0)}%', size: fs * 0.95, bold: true);
        items.add(tb.at(lp.dx, lp.dy, readableOn(color)));
      }
      a0 += sweep;
    }
    items.add(ShapeItem(PathData.circle(c, radius), stroke: t.isDark ? t.nodeStroke : t.nodeStroke, strokeWidth: 1));
    // 图例
    final lh = legend.fold(0.0, (s, b) => s + math.max(b.height, 16) + 6);
    var ly = c.dy - lh / 2;
    final lx = c.dx + radius + 30;
    for (var i = 0; i < legend.length; i++) {
      final h = math.max(legend[i].height, 16.0);
      items.add(ShapeItem(PathData.rect(Rect.fromLTWH(lx, ly + h / 2 - 7, 14, 14), radius: 3), fill: t.paletteAt(i)));
      items.add(legend[i].at(lx + 22, ly + h / 2, t.text, align: TextAlignH.left));
      ly += h + 6;
    }
    final height = math.max(c.dy + radius + 4, ly);
    return Scene(items, Size(width, height), t.background);
  }
}

String _fmt(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

PieModel parsePie(Preprocessed pre) {
  final m = PieModel();
  final head = pre.lines.first.trimmed;
  if (head.contains('showData')) m.showData = true;
  final ht = RegExp(r'title\s+(.*)$').firstMatch(head);
  if (ht != null) m.title = cleanLabel(ht[1]!);
  for (final l in pre.lines.skip(1)) {
    final s = l.trimmed;
    if (s == 'showData') {
      m.showData = true;
      continue;
    }
    if (s.startsWith('title')) {
      m.title = cleanLabel(s.substring(5).trim());
      continue;
    }
    if (s.startsWith('accTitle') || s.startsWith('accDescr')) continue;
    final sm = RegExp(r'^"([^"]*)"\s*:\s*([-+]?[\d.]+(?:[eE][-+]?\d+)?)\s*$').firstMatch(s) ??
        RegExp(r"^'([^']*)'\s*:\s*([-+]?[\d.]+)\s*$").firstMatch(s);
    if (sm == null) throw DiagramException('饼图的每一项应写成 "名称" : 数值', l.no);
    final v = double.tryParse(sm[2]!);
    if (v == null) throw DiagramException('「${sm[2]}」不是数字', l.no);
    if (v < 0) throw DiagramException('饼图数值不能为负数', l.no);
    m.slices.add((cleanLabel(sm[1]!), v));
  }
  if (m.slices.isEmpty) throw DiagramException('饼图没有任何数据', pre.lines.first.no);
  return m;
}
