// journey：用户旅程（分段、任务、评分表情、参与者）。
import 'dart:math' as math;
import 'dart:ui' show Color, Offset, Rect, Size;

import '../diagram.dart';
import '../geometry.dart';
import '../scene.dart';
import '../source.dart';
import '../style.dart';
import '../text.dart';

class _JTask {
  final String name;
  final int score;
  final List<String> actors;
  final int section;

  _JTask(this.name, this.score, this.actors, this.section);
}

class JourneyModel extends DiagramModel {
  String? title;
  final List<String> sections = [];
  final List<_JTask> tasks = [];

  @override
  String get kind => 'journey';

  @override
  bool get drawsOwnTitle => title != null;

  @override
  Scene build(RenderCtx ctx) {
    final t = ctx.theme;
    final fs = ctx.fs;
    final items = <SceneItem>[];
    final actors = <String>[];
    for (final task in tasks) {
      for (final a in task.actors) {
        if (!actors.contains(a)) actors.add(a);
      }
    }
    // 左侧参与者图例
    final aTbs = [for (final a in actors) ctx.text(a, maxWidth: fs * 9)];
    final legendW = aTbs.isEmpty ? 0.0 : aTbs.map((b) => b.width).reduce(math.max) + 34;
    Color actorColor(int i) => t.paletteAt(i + 3);
    final colW = fs * 10;
    const gap = 10.0;
    final x0 = legendW + 10;
    var y = 0.0;
    final width = x0 + tasks.length * (colW + gap);
    if (title != null && title!.isNotEmpty) {
      final tb = ctx.text(title!, size: fs * 1.25, bold: true);
      items.add(tb.at(width / 2, tb.height / 2, t.text));
      y += tb.height + 16;
    }
    final top = y;
    double xOf(int i) => x0 + i * (colW + gap);
    // 分段
    final sh = ctx.m.lineHeight(fs) * 2 + 12;
    for (var si = 0; si < sections.length; si++) {
      final idx = [for (var i = 0; i < tasks.length; i++) if (tasks[i].section == si) i];
      if (idx.isEmpty) continue;
      final r = Rect.fromLTRB(xOf(idx.first), y, xOf(idx.last) + colW, y + sh);
      final c = t.paletteAt(si);
      items.add(ShapeItem(PathData.rect(r, radius: 6), fill: c));
      items.add(ctx.text(sections[si], maxWidth: r.width - 12, bold: true).at(r.center.dx, r.center.dy, readableOn(c)));
    }
    if (sections.isNotEmpty) y += sh + 10;
    // 任务
    final tTbs = [for (final task in tasks) ctx.text(task.name, maxWidth: colW - 16)];
    final th = tTbs.fold(0.0, (s, b) => math.max(s, b.height)) + 30;
    const areaH = 150.0;
    final areaTop = y + th + 20;
    for (var i = 0; i < tasks.length; i++) {
      final task = tasks[i];
      final c = t.paletteAt(task.section);
      final r = Rect.fromLTWH(xOf(i), y, colW, th);
      final cx = r.center.dx;
      items.add(ShapeItem(PathData.line(Offset(cx, r.bottom), Offset(cx, areaTop + areaH)),
          stroke: t.line.withValues(alpha: 0.45), strokeWidth: 1, dash: const [3, 3]));
      items.add(ShapeItem(PathData.rect(r, radius: 6), fill: c.withValues(alpha: t.isDark ? 0.3 : 0.4), stroke: c, strokeWidth: 1));
      items.add(tTbs[i].at(cx, r.top + 8 + (th - 16) / 2, t.text));
      // 参与者小圆点
      for (var k = 0; k < task.actors.length; k++) {
        final ai = actors.indexOf(task.actors[k]);
        items.add(ShapeItem(PathData.circle(Offset(r.left + 10 + k * 12, r.top + 8), 4.5),
            fill: actorColor(ai), stroke: t.background, strokeWidth: 1));
      }
      final fy = areaTop + (5 - task.score.clamp(1, 5)) / 4 * (areaH - 30) + 15;
      items.addAll(_face(Offset(cx, fy), task.score, t.isDark ? const Color(0xFFE8CF2E) : const Color(0xFFFFE066), t.text));
    }
    final arrowY = areaTop + areaH + 10;
    items.add(ShapeItem(PathData.line(Offset(x0, arrowY), Offset(width - gap - 6, arrowY)), stroke: t.line, strokeWidth: 1.5));
    items.addAll(marker(MarkerType.arrow, Offset(width - gap + 2, arrowY), const Offset(1, 0), t.line));
    // 图例
    var ly = top + 6;
    for (var i = 0; i < actors.length; i++) {
      items.add(ShapeItem(PathData.circle(Offset(9, ly + aTbs[i].height / 2), 6), fill: actorColor(i)));
      items.add(aTbs[i].at(22, ly, t.text, align: TextAlignH.left, anchor: TextAnchorV.top));
      ly += aTbs[i].height + 8;
    }
    return Scene(items, Size(width + 4, arrowY + 8), t.background);
  }
}

List<SceneItem> _face(Offset c, int score, Color fill, Color ink) {
  const r = 14.0;
  final out = <SceneItem>[
    ShapeItem(PathData.circle(c, r), fill: fill, stroke: ink, strokeWidth: 1.2),
    ShapeItem(PathData.circle(c + const Offset(-4.5, -4), 1.8), fill: ink),
    ShapeItem(PathData.circle(c + const Offset(4.5, -4), 1.8), fill: ink),
  ];
  final mouth = PathData();
  if (score > 3) {
    mouth
      ..moveTo(c.dx - 6, c.dy + 3)
      ..cubicTo(c.dx - 3, c.dy + 8, c.dx + 3, c.dy + 8, c.dx + 6, c.dy + 3);
  } else if (score < 3) {
    mouth
      ..moveTo(c.dx - 6, c.dy + 8)
      ..cubicTo(c.dx - 3, c.dy + 3, c.dx + 3, c.dy + 3, c.dx + 6, c.dy + 8);
  } else {
    mouth
      ..moveTo(c.dx - 6, c.dy + 6)
      ..lineTo(c.dx + 6, c.dy + 6);
  }
  out.add(ShapeItem(mouth, stroke: ink, strokeWidth: 1.4));
  return out;
}

JourneyModel parseJourney(Preprocessed pre) {
  final m = JourneyModel();
  var section = -1;
  for (final l in pre.lines.skip(1)) {
    final s = l.trimmed;
    if (s.startsWith('title')) {
      m.title = cleanLabel(s.substring(5).trim());
      continue;
    }
    if (s.startsWith('section')) {
      m.sections.add(cleanLabel(s.substring(7).trim()));
      section = m.sections.length - 1;
      continue;
    }
    if (s.startsWith('accTitle') || s.startsWith('accDescr')) continue;
    final tm = RegExp(r'^(.+?)\s*:\s*(\d+)\s*(?::\s*(.*))?$').firstMatch(s);
    if (tm == null) throw DiagramException('任务应写成「名称: 分数: 参与者」', l.no);
    final score = int.parse(tm[2]!);
    if (score < 1 || score > 5) throw DiagramException('分数应在 1 到 5 之间', l.no);
    if (section < 0) {
      m.sections.add('');
      section = 0;
    }
    final actors = (tm[3] ?? '').split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    m.tasks.add(_JTask(cleanLabel(tm[1]!), score, actors, section));
  }
  if (m.tasks.isEmpty) throw DiagramException('旅程图没有任何任务', pre.lines.first.no);
  return m;
}
