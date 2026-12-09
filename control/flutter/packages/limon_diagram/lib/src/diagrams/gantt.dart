// gantt：甘特图（dateFormat、section、done / active / crit / milestone、after / until、excludes weekends）。
import 'dart:math' as math;
import 'dart:ui' show Color, Offset, Rect, Size;

import '../diagram.dart';
import '../scene.dart';
import '../source.dart';
import '../text.dart';

class _Task {
  final String name;
  final String section;
  String? id;
  bool done = false, active = false, crit = false, milestone = false;
  DateTime? start, end;
  String startRaw = '', endRaw = '';
  final int line;

  _Task(this.name, this.section, this.line);
}

class GanttModel extends DiagramModel {
  String? title;
  String dateFormat = 'YYYY-MM-DD';
  String? axisFormat;
  bool excludeWeekends = false;
  final Set<String> excludeDates = {};
  final List<String> sections = [];
  final List<_Task> tasks = [];

  @override
  String get kind => 'gantt';

  @override
  bool get drawsOwnTitle => title != null;

  @override
  Scene build(RenderCtx ctx) {
    final t = ctx.theme;
    final fs = ctx.fs;
    final items = <SceneItem>[];
    var minT = tasks.map((e) => e.start!).reduce((a, b) => a.isBefore(b) ? a : b);
    var maxT = tasks.map((e) => e.end!).reduce((a, b) => a.isAfter(b) ? a : b);
    if (!maxT.isAfter(minT)) maxT = minT.add(const Duration(days: 1));
    final spanMs = maxT.difference(minT).inMilliseconds.toDouble();
    final spanDays = spanMs / 86400000;

    final secNames = [for (final s in sections) ctx.text(s, maxWidth: fs * 10, bold: true)];
    final leftW = secNames.isEmpty ? 0.0 : secNames.map((b) => b.width).reduce(math.max) + 24;
    final chartW = (spanDays * 36).clamp(520.0, 1000.0);
    double xOf(DateTime d) => leftW + d.difference(minT).inMilliseconds / spanMs * chartW;

    var y = 0.0;
    if (title != null && title!.isNotEmpty) {
      final tb = ctx.text(title!, size: fs * 1.25, bold: true);
      items.add(tb.at((leftW + chartW) / 2, tb.height / 2, t.text));
      y += tb.height + 14;
    }
    const rowH = 30.0, barH = 20.0;
    final top = y;
    // 行
    final rows = <(_Task, double)>[];
    final secSpans = <(int, double, double)>[];
    for (var si = 0; si < sections.length; si++) {
      final st = y;
      for (final task in tasks.where((x) => x.section == sections[si])) {
        rows.add((task, y));
        y += rowH;
      }
      if (y > st) secSpans.add((si, st, y));
    }
    final chartBottom = y;

    // 分区底色
    for (final (si, a, b) in secSpans) {
      final c = t.paletteAt(si);
      items.add(ShapeItem(PathData.rect(Rect.fromLTRB(0, a, leftW + chartW, b)),
          fill: c.withValues(alpha: t.isDark ? 0.12 : 0.18)));
      items.add(secNames[si].at(10, (a + b) / 2, t.text, align: TextAlignH.left));
    }

    // 刻度
    final ticks = _ticks(minT, maxT);
    final fmt = axisFormat ?? (ticks.$2 < const Duration(days: 1) ? '%H:%M' : '%Y-%m-%d');
    for (final d in ticks.$1) {
      final x = xOf(d);
      if (x < leftW - 0.5 || x > leftW + chartW + 0.5) continue;
      items.add(ShapeItem(PathData.line(Offset(x, top), Offset(x, chartBottom + 4)), stroke: t.gridLine, strokeWidth: 1));
      final tb = ctx.text(_strftime(fmt, d), size: fs * 0.8);
      items.add(tb.at(x, chartBottom + 8, t.textMuted, anchor: TextAnchorV.top));
    }

    // 任务条
    final normal = t.paletteAt(2), activeC = t.paletteAt(2).withValues(alpha: 0.45);
    final doneC = t.isDark ? const Color(0xFF4A5058) : const Color(0xFFD5D8DC);
    var maxRight = leftW + chartW;
    for (final (task, ry) in rows) {
      final x0 = xOf(task.start!), x1 = xOf(task.end!);
      final cy = ry + rowH / 2;
      final tb = ctx.text(task.name, size: fs * 0.9);
      if (task.milestone) {
        const s = 8.0;
        final pts = [Offset(x0, cy - s), Offset(x0 + s, cy), Offset(x0, cy + s), Offset(x0 - s, cy)];
        items.add(ShapeItem(PathData.polygon(pts),
            fill: task.crit ? t.danger : (task.done ? doneC : t.accent), stroke: task.crit ? t.danger : t.nodeStroke));
        items.add(tb.at(x0 + s + 6, cy, t.text, align: TextAlignH.left));
        maxRight = math.max(maxRight, x0 + s + 6 + tb.width + 4);
        continue;
      }
      final r = Rect.fromLTRB(x0, cy - barH / 2, math.max(x1, x0 + 2), cy + barH / 2);
      final fill = task.done ? doneC : (task.active ? activeC : normal);
      final stroke = task.crit ? t.danger : (task.active ? normal : null);
      items.add(ShapeItem(PathData.rect(r, radius: 3),
          fill: task.crit && !task.done && !task.active ? t.danger.withValues(alpha: 0.75) : fill,
          stroke: stroke,
          strokeWidth: task.crit ? 1.6 : 1.2));
      final textColor = task.crit && !task.done && !task.active ? const Color(0xFFFFFFFF) : t.paletteText;
      if (tb.width + 10 <= r.width) {
        items.add(tb.at(r.center.dx, cy, task.done || (task.active && !task.crit) ? t.text : textColor));
      } else {
        items.add(tb.at(r.right + 6, cy, t.text, align: TextAlignH.left));
        maxRight = math.max(maxRight, r.right + 6 + tb.width + 4);
      }
    }
    items.add(ShapeItem(PathData.line(Offset(leftW, chartBottom), Offset(leftW + chartW, chartBottom)), stroke: t.line, strokeWidth: 1));
    return Scene(items, Size(maxRight, chartBottom + 8 + ctx.m.lineHeight(fs * 0.8) + 2), t.background);
  }
}

(List<DateTime>, Duration) _ticks(DateTime a, DateTime b) {
  final span = b.difference(a);
  const steps = [
    Duration(hours: 1),
    Duration(hours: 3),
    Duration(hours: 6),
    Duration(hours: 12),
    Duration(days: 1),
    Duration(days: 2),
    Duration(days: 7),
    Duration(days: 14),
    Duration(days: 30),
    Duration(days: 91),
    Duration(days: 182),
    Duration(days: 365),
  ];
  var step = steps.last;
  for (final s in steps) {
    if (span.inMinutes / s.inMinutes <= 10) {
      step = s;
      break;
    }
  }
  final out = <DateTime>[];
  DateTime cur;
  if (step >= const Duration(days: 365)) {
    cur = DateTime(a.year);
    while (!cur.isAfter(b)) {
      if (!cur.isBefore(a)) out.add(cur);
      cur = DateTime(cur.year + 1);
    }
  } else if (step >= const Duration(days: 30)) {
    final months = step.inDays ~/ 30;
    cur = DateTime(a.year, a.month);
    while (!cur.isAfter(b)) {
      if (!cur.isBefore(a)) out.add(cur);
      cur = DateTime(cur.year, cur.month + months);
    }
  } else if (step >= const Duration(days: 7)) {
    // 从周一开始
    cur = DateTime(a.year, a.month, a.day);
    while (cur.weekday != DateTime.monday) {
      cur = cur.add(const Duration(days: 1));
    }
    while (!cur.isAfter(b)) {
      out.add(cur);
      cur = DateTime(cur.year, cur.month, cur.day + step.inDays);
    }
  } else if (step >= const Duration(days: 1)) {
    cur = DateTime(a.year, a.month, a.day);
    while (!cur.isAfter(b)) {
      if (!cur.isBefore(a)) out.add(cur);
      cur = DateTime(cur.year, cur.month, cur.day + step.inDays);
    }
  } else {
    cur = DateTime(a.year, a.month, a.day, a.hour);
    while (!cur.isAfter(b)) {
      if (!cur.isBefore(a)) out.add(cur);
      cur = cur.add(step);
    }
  }
  return (out, step);
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _monthsFull = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

String _strftime(String f, DateTime d) {
  String two(int v) => v.toString().padLeft(2, '0');
  return f.replaceAllMapped(RegExp(r'%-?([a-zA-Z%])'), (m) {
    switch (m[1]) {
      case 'Y':
        return '${d.year}';
      case 'y':
        return two(d.year % 100);
      case 'm':
        return two(d.month);
      case 'd':
        return two(d.day);
      case 'e':
        return '${d.day}';
      case 'H':
        return two(d.hour);
      case 'I':
        return two(d.hour % 12 == 0 ? 12 : d.hour % 12);
      case 'M':
        return two(d.minute);
      case 'S':
        return two(d.second);
      case 'b':
        return _months[d.month - 1];
      case 'B':
        return _monthsFull[d.month - 1];
      case 'a':
        return _days[d.weekday - 1];
      case 'p':
        return d.hour < 12 ? 'AM' : 'PM';
      case 'j':
        return d.difference(DateTime(d.year)).inDays.toString().padLeft(3, '0');
      case '%':
        return '%';
    }
    return m[0]!;
  });
}

/// 按 dayjs 风格的 dateFormat 解析日期。
DateTime? parseDate(String raw, String fmt) {
  final s = raw.trim();
  if (fmt == 'X') {
    final v = double.tryParse(s);
    return v == null ? null : DateTime.fromMillisecondsSinceEpoch((v * 1000).round());
  }
  if (fmt == 'x') {
    final v = int.tryParse(s);
    return v == null ? null : DateTime.fromMillisecondsSinceEpoch(v);
  }
  final tokens = RegExp(r'YYYY|YY|MM|M|DD|D|HH|H|hh|h|mm|m|ss|s|SSS|A|a|.');
  final groups = <String>[];
  final re = StringBuffer('^');
  for (final m in tokens.allMatches(fmt)) {
    final tk = m[0]!;
    switch (tk) {
      case 'YYYY':
        re.write(r'(\d{4})');
      case 'YY' || 'MM' || 'DD' || 'HH' || 'hh' || 'mm' || 'ss':
        re.write(r'(\d{2})');
      case 'M' || 'D' || 'H' || 'h' || 'm' || 's':
        re.write(r'(\d{1,2})');
      case 'SSS':
        re.write(r'(\d{3})');
      case 'A' || 'a':
        re.write(r'([AaPp][Mm])');
      default:
        re.write(RegExp.escape(tk));
        continue;
    }
    groups.add(tk);
  }
  re.write(r'$');
  final m = RegExp(re.toString()).firstMatch(s);
  if (m == null) return DateTime.tryParse(s);
  var y = 1970, mo = 1, d = 1, h = 0, mi = 0, se = 0, ms = 0;
  bool? pm;
  for (var i = 0; i < groups.length; i++) {
    final v = m[i + 1]!;
    switch (groups[i]) {
      case 'YYYY':
        y = int.parse(v);
      case 'YY':
        y = 2000 + int.parse(v);
      case 'MM' || 'M':
        mo = int.parse(v);
      case 'DD' || 'D':
        d = int.parse(v);
      case 'HH' || 'H' || 'hh' || 'h':
        h = int.parse(v);
      case 'mm' || 'm':
        mi = int.parse(v);
      case 'ss' || 's':
        se = int.parse(v);
      case 'SSS':
        ms = int.parse(v);
      case 'A' || 'a':
        pm = v.toLowerCase() == 'pm';
    }
  }
  if (pm == true && h < 12) h += 12;
  if (pm == false && h == 12) h = 0;
  return DateTime(y, mo, d, h, mi, se, ms);
}

Duration? _duration(String s) {
  final m = RegExp(r'^([\d.]+)\s*(ms|s|m|h|d|w|M|y)$').firstMatch(s.trim());
  if (m == null) return null;
  final v = double.parse(m[1]!);
  final ms = switch (m[2]) {
    'ms' => v,
    's' => v * 1000,
    'm' => v * 60000,
    'h' => v * 3600000,
    'd' => v * 86400000,
    'w' => v * 7 * 86400000,
    'M' => v * 30 * 86400000,
    _ => v * 365 * 86400000,
  };
  return Duration(milliseconds: ms.round());
}

GanttModel parseGantt(Preprocessed pre) {
  final m = GanttModel();
  var section = '';
  for (final l in pre.lines.skip(1)) {
    final s = l.trimmed;
    final kw = RegExp(r'^([A-Za-z]+)\b').firstMatch(s)?[1] ?? '';
    switch (kw) {
      case 'title':
        m.title = cleanLabel(s.substring(5).trim());
        continue;
      case 'dateFormat':
        m.dateFormat = s.substring(10).trim();
        continue;
      case 'axisFormat':
        m.axisFormat = s.substring(10).trim();
        continue;
      case 'excludes':
        for (final x in s.substring(8).split(RegExp(r'[\s,]+'))) {
          if (x.toLowerCase() == 'weekends') {
            m.excludeWeekends = true;
          } else if (x.isNotEmpty) {
            m.excludeDates.add(x);
          }
        }
        continue;
      case 'section':
        section = cleanLabel(s.substring(7).trim());
        if (!m.sections.contains(section)) m.sections.add(section);
        continue;
      case 'includes':
      case 'todayMarker':
      case 'tickInterval':
      case 'weekday':
      case 'inclusiveEndDates':
      case 'topAxis':
      case 'displayMode':
      case 'click':
      case 'accTitle':
      case 'accDescr':
        continue;
    }
    final i = s.indexOf(':');
    if (i < 0) throw DiagramException('任务应写成「名称 : 起止」', l.no);
    if (!m.sections.contains(section)) m.sections.add(section);
    final task = _Task(cleanLabel(s.substring(0, i).trim()), section, l.no);
    final parts = s.substring(i + 1).split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    while (parts.isNotEmpty && const ['done', 'active', 'crit', 'milestone'].contains(parts.first)) {
      switch (parts.removeAt(0)) {
        case 'done':
          task.done = true;
        case 'active':
          task.active = true;
        case 'crit':
          task.crit = true;
        case 'milestone':
          task.milestone = true;
      }
    }
    if (parts.length >= 3) {
      task.id = parts[0];
      task.startRaw = parts[1];
      task.endRaw = parts[2];
    } else if (parts.length == 2) {
      task.startRaw = parts[0];
      task.endRaw = parts[1];
    } else if (parts.length == 1) {
      task.endRaw = parts[0];
    } else {
      throw DiagramException('任务「${task.name}」缺少时间', l.no);
    }
    m.tasks.add(task);
  }
  if (m.tasks.isEmpty) throw DiagramException('甘特图没有任何任务', pre.lines.first.no);
  // 计算起止
  final byId = <String, _Task>{};
  DateTime? prevEnd;
  bool excluded(DateTime d) =>
      (m.excludeWeekends && (d.weekday == DateTime.saturday || d.weekday == DateTime.sunday)) ||
      m.excludeDates.contains('${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}');
  for (final task in m.tasks) {
    DateTime? st;
    final sr = task.startRaw;
    if (sr.isEmpty) {
      st = prevEnd;
      if (st == null) throw DiagramException('第一个任务必须写开始日期', task.line);
    } else if (sr.startsWith('after ')) {
      for (final id in sr.substring(6).trim().split(RegExp(r'\s+'))) {
        final dep = byId[id];
        if (dep == null) throw DiagramException('after 引用的任务「$id」不存在（需写在前面）', task.line);
        if (st == null || dep.end!.isAfter(st)) st = dep.end;
      }
    } else {
      st = parseDate(sr, m.dateFormat);
      if (st == null) throw DiagramException('日期「$sr」与 dateFormat ${m.dateFormat} 不符', task.line);
    }
    // 起点落在排除日上时顺延
    if (st != null && (m.excludeWeekends || m.excludeDates.isNotEmpty)) {
      var guard = 0;
      while (excluded(st!) && guard++ < 30) {
        st = DateTime(st.year, st.month, st.day + 1);
      }
    }
    final er = task.endRaw;
    DateTime? en;
    final dur = _duration(er);
    if (dur != null) {
      if ((m.excludeWeekends || m.excludeDates.isNotEmpty) && dur.inHours >= 24 && dur.inMilliseconds % 86400000 == 0) {
        var days = dur.inDays;
        var cur = st!;
        var guard = 0;
        while (days > 0 && guard++ < 5000) {
          if (!excluded(cur)) days--;
          cur = DateTime(cur.year, cur.month, cur.day + 1);
        }
        en = cur;
      } else {
        en = st!.add(dur);
      }
    } else if (er.startsWith('until ')) {
      final dep = byId[er.substring(6).trim()];
      if (dep == null) throw DiagramException('until 引用的任务不存在', task.line);
      en = dep.start;
    } else {
      en = parseDate(er, m.dateFormat);
      if (en == null) throw DiagramException('结束时间「$er」既不是日期也不是时长（如 3d）', task.line);
    }
    task.start = st;
    task.end = en!.isBefore(st!) ? st : en;
    if (task.id != null) byId[task.id!] = task;
    prevEnd = task.end;
  }
  m.sections.removeWhere((s) => !m.tasks.any((t) => t.section == s));
  return m;
}
