// quadrantChart：四象限图。
import 'dart:math' as math;
import 'dart:ui' show Color, Offset, Rect, Size;

import '../diagram.dart';
import '../geometry.dart';
import '../scene.dart';
import '../source.dart';
import '../style.dart';
import '../text.dart';

class _QPoint {
  final String name;
  final double x, y;
  final double? radius;
  final Color? color;

  _QPoint(this.name, this.x, this.y, this.radius, this.color);
}

class QuadrantModel extends DiagramModel {
  String? title;
  String xLow = '', xHigh = '', yLow = '', yHigh = '';
  final List<String> quadrants = ['', '', '', ''];
  final List<_QPoint> points = [];

  @override
  String get kind => 'quadrant';

  @override
  bool get drawsOwnTitle => title != null;

  @override
  Scene build(RenderCtx ctx) {
    final t = ctx.theme;
    final fs = ctx.fs;
    final items = <SceneItem>[];
    const size = 420.0;
    final axisLabelH = ctx.m.lineHeight(fs) + 8;
    final left = axisLabelH + 6;
    var top = 0.0;
    final width = left + size + 10;
    if (title != null && title!.isNotEmpty) {
      final tb = ctx.text(title!, size: fs * 1.25, bold: true);
      items.add(tb.at(left + size / 2, tb.height / 2, t.text));
      top += tb.height + 14;
    }
    final area = Rect.fromLTWH(left, top, size, size);
    final half = size / 2;
    // 象限：1 右上，2 左上，3 左下，4 右下
    final rects = [
      Rect.fromLTWH(area.left + half, area.top, half, half),
      Rect.fromLTWH(area.left, area.top, half, half),
      Rect.fromLTWH(area.left, area.top + half, half, half),
      Rect.fromLTWH(area.left + half, area.top + half, half, half),
    ];
    final fills = t.isDark
        ? const [Color(0xFF2A2A1E), Color(0xFF1E2530), Color(0xFF1F2A22), Color(0xFF2A2026)]
        : const [Color(0xFFFFF8C9), Color(0xFFE6F0FB), Color(0xFFE8F6E4), Color(0xFFFBE9F0)];
    for (var i = 0; i < 4; i++) {
      items.add(ShapeItem(PathData.rect(rects[i]), fill: fills[i]));
      if (quadrants[i].isNotEmpty) {
        final tb = ctx.text(quadrants[i], maxWidth: half - 20, bold: true);
        items.add(tb.at(rects[i].center.dx, rects[i].top + 12, t.text.withValues(alpha: 0.75), anchor: TextAnchorV.top));
      }
    }
    items.add(ShapeItem(PathData.rect(area), stroke: t.nodeStroke, strokeWidth: 1.5));
    items.add(ShapeItem(PathData.line(Offset(area.center.dx, area.top), Offset(area.center.dx, area.bottom)),
        stroke: t.nodeStroke, strokeWidth: 1));
    items.add(ShapeItem(PathData.line(Offset(area.left, area.center.dy), Offset(area.right, area.center.dy)),
        stroke: t.nodeStroke, strokeWidth: 1));
    // 轴标签
    final small = fs * 0.9;
    if (xLow.isNotEmpty) items.add(ctx.text(xLow, size: small).at(area.left + half / 2, area.bottom + 6, t.textMuted, anchor: TextAnchorV.top));
    if (xHigh.isNotEmpty) items.add(ctx.text(xHigh, size: small).at(area.left + half * 1.5, area.bottom + 6, t.textMuted, anchor: TextAnchorV.top));
    if (xLow.isNotEmpty && xHigh.isNotEmpty) {
      final y = area.bottom + 6 + ctx.m.lineHeight(small) / 2;
      items.addAll(marker(MarkerType.arrow, Offset(area.center.dx + 14, y), const Offset(1, 0), t.textMuted, size: 0.8));
    }
    // 纵轴文字竖排（逐字）
    void vertical(String s, double cy) {
      final chars = s.runes.map(String.fromCharCode).toList();
      final lh = ctx.m.lineHeight(small);
      final isAscii = s.runes.every((r) => r < 0x2E80);
      if (isAscii) {
        final tb = ctx.text(s, size: small);
        // 拉丁文不竖排：按行折成两三段
        final lines = ctx.m.wrap(s, small, half - 20);
        items.add(TextItem(lines: lines, x: area.left - 8, y: cy, fontSize: small, color: t.textMuted,
            lineHeight: tb.lineHeight, align: TextAlignH.right));
        return;
      }
      items.add(TextItem(lines: chars, x: area.left - axisLabelH / 2 - 2, y: cy, fontSize: small, color: t.textMuted, lineHeight: lh * 0.85));
    }

    if (yLow.isNotEmpty) vertical(yLow, area.top + half * 1.5);
    if (yHigh.isNotEmpty) vertical(yHigh, area.top + half / 2);
    // 点
    for (final p in points) {
      final c = Offset(area.left + p.x.clamp(0, 1) * size, area.bottom - p.y.clamp(0, 1) * size);
      final color = p.color ?? t.accent;
      items.add(ShapeItem(PathData.circle(c, p.radius ?? 5), fill: color, stroke: t.background, strokeWidth: 1));
      final tb = ctx.text(p.name, size: small);
      items.add(tb.at(c.dx, c.dy + (p.radius ?? 5) + 3, t.text, anchor: TextAnchorV.top));
    }
    var extraLeft = 0.0;
    for (final it in items) {
      if (it is TextItem && it.align == TextAlignH.right) {
        final w = it.lines.map((l) => ctx.m.width(l, it.fontSize)).fold(0.0, math.max);
        extraLeft = math.max(extraLeft, w - (area.left - 8));
      }
    }
    final h = area.bottom + 8 + ctx.m.lineHeight(small) + 4;
    final out = extraLeft > 0 ? [for (final it in items) it.translated(extraLeft + 4, 0)] : items;
    return Scene(out, Size(width + math.max(0, extraLeft + 4), h), t.background);
  }
}

QuadrantModel parseQuadrant(Preprocessed pre) {
  final m = QuadrantModel();
  for (final l in pre.lines.skip(1)) {
    final s = l.trimmed;
    if (s.startsWith('title')) {
      m.title = cleanLabel(s.substring(5).trim());
      continue;
    }
    final ax = RegExp(r'^(x-axis|y-axis)\s+(.+?)(?:\s*-->\s*(.+))?$').firstMatch(s);
    if (ax != null) {
      final lo = cleanLabel(unquote(ax[2]!)), hi = cleanLabel(unquote(ax[3] ?? ''));
      if (ax[1] == 'x-axis') {
        m.xLow = lo;
        m.xHigh = hi;
      } else {
        m.yLow = lo;
        m.yHigh = hi;
      }
      continue;
    }
    final q = RegExp(r'^quadrant-([1-4])\s+(.+)$').firstMatch(s);
    if (q != null) {
      m.quadrants[int.parse(q[1]!) - 1] = cleanLabel(unquote(q[2]!));
      continue;
    }
    if (s.startsWith('classDef') || s.startsWith('accTitle') || s.startsWith('accDescr')) continue;
    final p = RegExp(r'^(.+?)(?::::\w+)?\s*:\s*\[\s*([-\d.]+)\s*,\s*([-\d.]+)\s*\]\s*(.*)$').firstMatch(s);
    if (p != null) {
      final x = double.tryParse(p[2]!), y = double.tryParse(p[3]!);
      if (x == null || y == null || x < 0 || x > 1 || y < 0 || y > 1) {
        throw DiagramException('点的坐标应在 0 到 1 之间', l.no);
      }
      double? radius;
      Color? color;
      for (final kv in RegExp(r'(radius|color)\s*:\s*([^,]+)').allMatches(p[4]!)) {
        if (kv[1] == 'radius') radius = double.tryParse(kv[2]!.trim());
        if (kv[1] == 'color') color = parseColor(kv[2]!.trim());
      }
      m.points.add(_QPoint(cleanLabel(unquote(p[1]!)), x, y, radius, color));
      continue;
    }
    throw DiagramException('无法识别「$s」', l.no);
  }
  return m;
}
