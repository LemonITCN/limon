// timeline：时间段横向排开，事件竖向堆在下面，可按 section 分组着色。
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import '../diagram.dart';
import '../geometry.dart';
import '../scene.dart';
import '../source.dart';
import '../style.dart';
import '../text.dart';

class _Period {
  final String label;
  final int section;
  final List<String> events = [];

  _Period(this.label, this.section);
}

class TimelineModel extends DiagramModel {
  String? title;
  final List<String> sections = [];
  final List<_Period> periods = [];

  @override
  String get kind => 'timeline';

  @override
  bool get drawsOwnTitle => title != null;

  @override
  Scene build(RenderCtx ctx) {
    final t = ctx.theme;
    final fs = ctx.fs;
    final colW = fs * 11;
    const gap = 16.0;
    final items = <SceneItem>[];
    var y = 0.0;
    final width = periods.length * colW + (periods.length - 1) * gap;
    if (title != null && title!.isNotEmpty) {
      final tb = ctx.text(title!, size: fs * 1.3, bold: true);
      items.add(tb.at(width / 2, tb.height / 2, t.text));
      y += tb.height + 18;
    }
    final hasSections = sections.isNotEmpty;
    double xOf(int i) => i * (colW + gap);
    final inner = colW - 16;
    // section 行
    if (hasSections) {
      final sh = sections.map((s) => ctx.text(s, maxWidth: inner * 2, bold: true).height).fold(0.0, math.max) + 16;
      for (var si = 0; si < sections.length; si++) {
        final idx = [for (var i = 0; i < periods.length; i++) if (periods[i].section == si) i];
        if (idx.isEmpty) continue;
        final r = Rect.fromLTRB(xOf(idx.first), y, xOf(idx.last) + colW, y + sh);
        final c = t.paletteAt(si);
        items.add(ShapeItem(PathData.rect(r, radius: 6), fill: c));
        items.add(ctx.text(sections[si], maxWidth: r.width - 16, bold: true).at(r.center.dx, r.center.dy, readableOn(c)));
      }
      y += sh + 12;
    }
    // 时间段
    final pTbs = [for (final p in periods) ctx.text(p.label, maxWidth: inner, bold: true)];
    final ph = pTbs.fold(0.0, (s, b) => math.max(s, b.height)) + 18;
    for (var i = 0; i < periods.length; i++) {
      final c = t.paletteAt(hasSections ? periods[i].section : i);
      final r = Rect.fromLTWH(xOf(i), y, colW, ph);
      items.add(ShapeItem(PathData.rect(r, radius: 6), fill: c));
      items.add(pTbs[i].at(r.center.dx, r.center.dy, readableOn(c)));
    }
    y += ph;
    // 轴线
    final axisY = y + 18;
    items.add(ShapeItem(PathData.line(Offset(-6, axisY), Offset(width + 4, axisY)), stroke: t.line, strokeWidth: 2));
    items.addAll(marker(MarkerType.arrow, Offset(width + 12, axisY), const Offset(1, 0), t.line));
    var maxY = axisY + 10;
    for (var i = 0; i < periods.length; i++) {
      final cx = xOf(i) + colW / 2;
      final c = t.paletteAt(hasSections ? periods[i].section : i);
      items.add(ShapeItem(PathData.circle(Offset(cx, axisY), 5), fill: c, stroke: t.line, strokeWidth: 1.5));
      var ey = axisY + 22;
      final startEy = ey;
      for (final e in periods[i].events) {
        final tb = ctx.text(e, maxWidth: inner);
        final r = Rect.fromLTWH(xOf(i) + 4, ey, colW - 8, tb.height + 14);
        items.add(ShapeItem(PathData.rect(r, radius: 5),
            fill: c.withValues(alpha: t.isDark ? 0.25 : 0.35), stroke: c, strokeWidth: 1));
        items.add(tb.at(r.center.dx, r.center.dy, t.text));
        ey = r.bottom + 8;
      }
      if (periods[i].events.isNotEmpty) {
        items.insert(0, ShapeItem(PathData.line(Offset(cx, axisY), Offset(cx, ey - 8)),
            stroke: t.line.withValues(alpha: 0.5), strokeWidth: 1, dash: const [3, 3]));
      }
      maxY = math.max(maxY, math.max(ey, startEy));
    }
    final dx = 8.0;
    return Scene([for (final it in items) it.translated(dx, 0)], Size(width + dx + 16, maxY), t.background);
  }
}

TimelineModel parseTimeline(Preprocessed pre) {
  final m = TimelineModel();
  var section = -1;
  for (final l in pre.lines.skip(1)) {
    final s = l.trimmed;
    if (s.startsWith('title ') || s == 'title') {
      m.title = cleanLabel(s.substring(5).trim());
      continue;
    }
    if (s.startsWith('section ')) {
      m.sections.add(cleanLabel(s.substring(8).trim()));
      section = m.sections.length - 1;
      continue;
    }
    if (s.startsWith('accTitle') || s.startsWith('accDescr') || s.startsWith('direction')) continue;
    final parts = s.split(RegExp(r'\s:\s|\s:$|^:\s|^:$')).map((e) => e.trim()).toList();
    if (s.startsWith(':')) {
      if (m.periods.isEmpty) throw DiagramException('事件前面缺少时间段', l.no);
      for (final e in parts.where((e) => e.isNotEmpty)) {
        m.periods.last.events.add(cleanLabel(e));
      }
      continue;
    }
    final p = _Period(cleanLabel(parts.first), math.max(section, 0));
    for (final e in parts.skip(1).where((e) => e.isNotEmpty)) {
      p.events.add(cleanLabel(e));
    }
    m.periods.add(p);
  }
  if (m.periods.isEmpty) throw DiagramException('时间线没有任何时间段', pre.lines.first.no);
  return m;
}
