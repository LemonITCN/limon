/// 日历与日程：月视图、周视图（时间轴）、日程列表；可前后翻页；选一天、选空闲时段、选一个事件。
/// 手机布局下周视图改日程列表；要选时段时改为单日时间轴。
library;

import 'dart:math' as math;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/models.dart';
import '../../ui/widgets.dart';
import '../message_text.dart';
import 'ui_common.dart';
import 'ui_dates.dart';

const _hourH = 44.0;

class _Ev {
  final int i;
  final Json e;
  final int sd, sm, ed, em;
  final bool allDay;
  final Color color;
  const _Ev(this.i, this.e, this.sd, this.sm, this.ed, this.em, this.allDay, this.color);
  String get title => jStr(e['title']);
}

List<_Ev> _events(Json c) {
  final out = <_Ev>[];
  final list = arrOf(c['events']).take(500).toList();
  for (var i = 0; i < list.length; i++) {
    final e = list[i];
    final s = parseDT(e['start']);
    if (s == null) continue;
    final en = parseDT(e['end']);
    final allDay = jBool(e['all_day']) || s.min == null;
    final sd = s.day;
    var sm = s.min ?? 0;
    int ed, em;
    if (allDay) {
      sm = 0;
      ed = en != null && en.day >= sd ? en.day : sd;
      em = 1440;
    } else if (en != null && (en.day > sd || (en.day == sd && (en.min ?? 1440) > sm))) {
      ed = en.day;
      em = en.min ?? 1440;
    } else {
      ed = sd;
      em = math.min(1440, sm + 60);
    }
    out.add(_Ev(i, e, sd, sm, ed, em, allDay, uiColor(e['color'], 'blue')));
  }
  out.sort((a, b) {
    if (a.sd != b.sd) return a.sd - b.sd;
    if (a.allDay != b.allDay) return a.allDay ? -1 : 1;
    if (a.sm != b.sm) return a.sm - b.sm;
    return a.i - b.i;
  });
  return out;
}

List<_Ev> _onDay(List<_Ev> evs, int d) => evs.where((e) => e.sd <= d && e.ed >= d).toList();

String _timeText(_Ev e, [int? day]) {
  if (e.allDay) return '全天';
  final s = day == null || day == e.sd ? fmtHM(e.sm) : '00:00';
  final t = day == null || day == e.ed ? fmtHM(e.em) : '24:00';
  return '$s–$t';
}

String calSelText(Json c, Map<String, dynamic>? v) {
  if (v == null) return '';
  if (v['date'] != null) {
    final p = parseDT(v['date']);
    return p != null ? cnDay(p.day) : '${v['date']}';
  }
  if (v['start'] != null) {
    final s = parseDT(v['start']), e = parseDT(v['end']);
    if (s == null) return '${v['start']}';
    return '${cnDay(s.day)} ${fmtHM(s.min ?? 0)}${e != null ? '–${fmtHM(e.min ?? 0)}' : ''}';
  }
  if (v['event'] is num) {
    final ev = _events(c).where((x) => x.i == (v['event'] as num).toInt()).firstOrNull;
    return ev != null ? '${ev.title}（${cnDay(ev.sd)} ${_timeText(ev)}）' : '';
  }
  return '';
}

class UiCalendar extends StatelessWidget {
  final UiCtx k;
  const UiCalendar(this.k, {super.key});

  Json get c => k.c;

  String get _base => jStr(c['view']) == 'week' || jStr(c['view']) == 'agenda' ? jStr(c['view']) : 'month';

  String get _view {
    if (_base == 'week' && k.compact) return jStr(c['select']) == 'slot' ? 'day' : 'agenda';
    return _base;
  }

  String get _mode {
    final s = jStr(c['select'], 'none');
    return k.interactive && (s == 'day' || s == 'slot' || s == 'event') ? s : 'none';
  }

  Map<String, dynamic>? get _sel => k.answered ? (k.ui['answer'] is Map ? jMap(k.ui['answer']) : null) : k.view.calSel;

  int get _slotLen {
    final n = numOf(c['slot_minutes']);
    return n != null && n >= 5 && n <= 720 ? n.round() : 30;
  }

  int _initialDay(List<_Ev> evs) {
    final a = k.answered ? k.answer : null;
    if (a != null) {
      final p = parseDT(a['date'] ?? a['start']);
      if (p != null) return p.day;
      if (a['event'] is num) {
        final ev = evs.where((e) => e.i == (a['event'] as num).toInt()).firstOrNull;
        if (ev != null) return ev.sd;
      }
    }
    final d = parseDT(c['date']);
    if (d != null) return d.day;
    if (evs.isNotEmpty) return evs.first.sd;
    return today();
  }

  int _cursor(List<_Ev> evs) => parseDT(k.view.cursor)?.day ?? _initialDay(evs);

  (int, int) _range(int cur) {
    final v = _view;
    if (v == 'day') return (cur, cur);
    if (v == 'week' || (v == 'agenda' && _base == 'week')) {
      final s = weekStart(cur);
      return (s, s + 6);
    }
    final s = monthStart(cur);
    return (s, addMonths(s, 1) - 1);
  }

  String _title(int cur) {
    final (a, b) = _range(cur);
    final A = ymd(a), B = ymd(b);
    if (_view == 'day') return cnDay(a, withYear: true);
    if (b - a > 7) return '${A.y}年${A.m}月';
    if (A.y != B.y) return '${A.y}年${A.m}月${A.d}日 – ${B.y}年${B.m}月${B.d}日';
    if (A.m != B.m) return '${A.y}年${A.m}月${A.d}日 – ${B.m}月${B.d}日';
    return '${A.y}年${A.m}月${A.d}日 – ${B.d}日';
  }

  bool _isSelEv(_Ev e) {
    final s = _sel;
    return s != null && s['event'] is num && (s['event'] as num).toInt() == e.i;
  }

  int? get _selDay => _sel != null && _sel!['date'] != null ? parseDT(_sel!['date'])?.day : null;

  void _nav(int d, List<_Ev> evs) {
    final cur = _cursor(evs);
    final v = _view;
    int n;
    if (v == 'day') {
      n = cur + d;
    } else if (v == 'week' || (v == 'agenda' && _base == 'week')) {
      n = cur + 7 * d;
    } else {
      n = addMonths(monthStart(cur), d);
    }
    k.view.cursor = fmtDate(n);
    k.view.dayOpen = '';
    k.refresh();
  }

  void _tapDay(int d) {
    final ds = fmtDate(d);
    if (_mode == 'day' && k.live) {
      k.view.calSel = {'date': ds};
      k.view.error = '';
    }
    if (_view == 'month') k.view.dayOpen = k.view.dayOpen == ds && _mode != 'day' ? '' : ds;
    k.refresh();
  }

  void _tapEv(_Ev e, int d) {
    if (_mode == 'event' && k.live) {
      k.view.calSel = {'event': e.i};
      k.view.error = '';
      k.refresh();
      return;
    }
    if (_view == 'agenda') return;
    final ds = fmtDate(d);
    if (_mode == 'day' && k.live) k.view.calSel = {'date': ds};
    k.view.dayOpen = k.view.dayOpen == ds && _mode != 'day' ? '' : ds;
    k.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final lc = context.lc;
    final evs = _events(c);
    final cur = _cursor(evs);
    final body = switch (_view) {
      'month' => _month(context, evs, cur),
      'week' => _week(context, evs, cur, 7),
      'day' => _week(context, evs, cur, 1),
      _ => _agenda(context, evs, cur),
    };
    final mode = _mode;
    Widget? foot;
    if (mode != 'none' && (k.live || k.view.pending)) {
      final t = calSelText(c, k.view.calSel);
      final hint = t.isNotEmpty ? '已选：$t' : mode == 'day' ? '点选一天' : mode == 'slot' ? '在时间轴上点选一个空闲时段' : '点选一个日程';
      foot = UiFoot(hint: hint, children: [
        UiButton(jStr(c['submit_label'], '确定'),
            kind: UiBtnKind.primary,
            pending: k.view.pending,
            onTap: k.live && t.isNotEmpty ? () => k.submit(Map<String, dynamic>.from(k.view.calSel!)) : null),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(children: [
          Expanded(child: Text(_title(cur), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: lc.text, fontFeatures: const [FontFeature.tabularFigures()]))),
          Pressable(
            onTap: () {
              k.view.cursor = fmtDate(today());
              k.view.dayOpen = '';
              k.refresh();
            },
            builder: (context, hovered, pressed) => Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              margin: const EdgeInsets.only(right: 4),
              decoration: BoxDecoration(color: hovered ? lc.hover : null, borderRadius: BorderRadius.circular(8), border: Border.all(color: lc.divider)),
              child: Text('今天', style: TextStyle(fontSize: 12, color: lc.text)),
            ),
          ),
          LIconButton(LucideIcons.chevronLeft, tooltip: '上一页', size: 16, box: 28, onPressed: () => _nav(-1, evs)),
          LIconButton(LucideIcons.chevronRight, tooltip: '下一页', size: 16, box: 28, onPressed: () => _nav(1, evs)),
        ]),
      ),
      body,
      ?foot,
    ]);
  }

  // ---------------- 月视图 ----------------

  Widget _month(BuildContext context, List<_Ev> evs, int cur) {
    final lc = context.lc;
    final ms = monthStart(cur);
    final me = addMonths(ms, 1) - 1;
    final gs = weekStart(ms);
    final weeks = ((me - gs + 1) / 7).ceil();
    final td = today();
    final selDay = _selDay;
    final maxChips = k.compact ? 0 : 3;
    final rows = <Widget>[];
    for (var w = 0; w < weeks; w++) {
      final cells = <Widget>[];
      for (var j = 0; j < 7; j++) {
        final d = gs + w * 7 + j;
        final list = _onDay(evs, d);
        final out = d < ms || d > me;
        final open = k.view.dayOpen == fmtDate(d);
        final isSel = selDay == d;
        final dn = Container(
          width: 22,
          height: 22,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: d == td ? lc.primary : null, shape: BoxShape.circle),
          child: Text('${ymd(d).d}',
              style: TextStyle(
                fontSize: 12,
                fontWeight: d == td ? FontWeight.w700 : FontWeight.w400,
                color: d == td ? lc.onPrimary : (out ? lc.text2.withValues(alpha: 0.55) : lc.text),
                fontFeatures: const [FontFeature.tabularFigures()],
              )),
        );
        final inner = <Widget>[dn];
        if (maxChips > 0) {
          for (final e in list.take(maxChips)) {
            inner.add(Pressable(
              onTap: () => _tapEv(e, d),
              builder: (context, hovered, pressed) => _chip(lc, e, d, showTime: !e.allDay),
            ));
          }
          if (list.length > maxChips) {
            inner.add(Padding(padding: const EdgeInsets.only(left: 4), child: Text('还有 ${list.length - maxChips} 项', style: TextStyle(fontSize: 11, color: lc.text2))));
          }
        } else if (list.isNotEmpty) {
          inner.add(Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              for (final e in list.take(4))
                Container(width: 5, height: 5, margin: const EdgeInsets.symmetric(horizontal: 1.5), decoration: BoxDecoration(color: e.color, shape: BoxShape.circle)),
            ]),
          ));
        }
        cells.add(Expanded(
          child: Pressable(
            onTap: () => _tapDay(d),
            focusable: false,
            builder: (context, hovered, pressed) => Container(
              constraints: BoxConstraints(minHeight: k.compact ? 46 : 84),
              padding: EdgeInsets.symmetric(horizontal: k.compact ? 0 : 4, vertical: k.compact ? 3 : 4),
              decoration: BoxDecoration(
                color: isSel ? uiTint(lc, lc.primary, 0.10) : (open || hovered ? lc.bg2 : (out ? Color.alphaBlend(lc.bg2.withValues(alpha: 0.45), lc.bg) : null)),
                border: Border(right: BorderSide(color: lc.divider), bottom: BorderSide(color: lc.divider)),
              ),
              foregroundDecoration: isSel ? BoxDecoration(border: Border.all(color: lc.accent, width: 2)) : null,
              child: Column(
                crossAxisAlignment: k.compact ? CrossAxisAlignment.center : CrossAxisAlignment.start,
                children: [for (var x = 0; x < inner.length; x++) ...[if (x > 0) const SizedBox(height: 2), inner[x]]],
              ),
            ),
          ),
        ));
      }
      rows.add(IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: cells)));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        for (final w in const ['一', '二', '三', '四', '五', '六', '日'])
          Expanded(child: Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(w, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: lc.text2)))),
      ]),
      Container(
        decoration: BoxDecoration(border: Border(top: BorderSide(color: lc.divider), left: BorderSide(color: lc.divider)), borderRadius: BorderRadius.circular(8)),
        clipBehavior: Clip.antiAlias,
        child: Column(children: rows),
      ),
      ?_dayPanel(context, evs),
    ]);
  }

  Widget _chip(LimonColors lc, _Ev e, int d, {bool showTime = true}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: uiTint(lc, e.color, e.allDay ? 0.22 : 0.12),
          borderRadius: BorderRadius.circular(4),
          border: Border(left: BorderSide(color: e.color, width: 2.5)),
          boxShadow: _isSelEv(e) ? [BoxShadow(color: lc.accent, spreadRadius: 1.5)] : null,
        ),
        child: Row(children: [
          if (showTime) ...[
            Text(fmtHM(d == e.sd ? e.sm : 0), style: TextStyle(fontSize: 11, height: 1.5, color: lc.text2, fontFeatures: const [FontFeature.tabularFigures()])),
            const SizedBox(width: 4),
          ],
          Expanded(child: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, height: 1.5, color: lc.text))),
        ]),
      );

  Widget? _dayPanel(BuildContext context, List<_Ev> evs) {
    final p = parseDT(k.view.dayOpen);
    if (p == null) return null;
    final lc = context.lc;
    final list = _onDay(evs, p.day);
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(color: lc.bg, borderRadius: BorderRadius.circular(10), border: Border.all(color: lc.divider)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text(cnDay(p.day), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: lc.text))),
          LIconButton(LucideIcons.x, tooltip: '收起', size: 15, box: 26, onPressed: () {
            k.view.dayOpen = '';
            k.refresh();
          }),
        ]),
        const SizedBox(height: 4),
        if (list.isEmpty)
          Padding(padding: const EdgeInsets.symmetric(vertical: 18), child: Text('没有安排', textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: lc.text2)))
        else
          for (final e in list) _agendaRow(context, e, p.day),
      ]),
    );
  }

  // ---------------- 周视图 / 单日 ----------------

  (int, int) _bounds(List<_Ev> evs, int from, int to) {
    var ds = parseHM(c['day_start'], 8 * 60), de = parseHM(c['day_end'], 20 * 60);
    if (de <= ds) {
      ds = 8 * 60;
      de = 20 * 60;
    }
    for (final e in evs) {
      if (e.allDay || e.ed < from || e.sd > to) continue;
      final s = e.sd < from ? 0 : e.sm;
      final t = e.ed > to ? 1440 : e.em;
      ds = math.min(ds, (s ~/ 60) * 60);
      de = math.max(de, (t / 60).ceil() * 60);
    }
    return (ds, math.min(1440, de));
  }

  Widget _week(BuildContext context, List<_Ev> evs, int cur, int days) {
    final lc = context.lc;
    final (from, _) = _range(cur);
    final to = from + days - 1;
    final (ds, de) = _bounds(evs, from, to);
    final h = (de - ds) / 60 * _hourH;
    double y(int m) => (m - ds) / 60 * _hourH;
    final td = today();
    final mode = _mode;
    final selDay = _selDay;
    final sel = _sel;
    final selS = sel != null && sel['start'] != null ? parseDT(sel['start']) : null;
    final selE = sel != null && sel['end'] != null ? parseDT(sel['end']) : null;
    final anyAllDay = [for (var d = from; d <= to; d++) ..._onDay(evs, d)].any((e) => e.allDay);
    const gut = 52.0;

    final heads = <Widget>[const SizedBox(width: gut)];
    final allday = <Widget>[SizedBox(width: gut, child: Text('全天', style: TextStyle(fontSize: 11, color: lc.text2)))];
    final cols = <Widget>[];
    for (var j = 0; j < days; j++) {
      final d = from + j;
      final isToday = d == td;
      heads.add(Expanded(
        child: Pressable(
          onTap: () => _tapDay(d),
          focusable: false,
          builder: (context, hovered, pressed) => Container(
            padding: const EdgeInsets.only(top: 2, bottom: 8),
            decoration: BoxDecoration(
              color: hovered && mode == 'day' && k.live ? lc.bg2 : null,
              borderRadius: BorderRadius.circular(8),
              border: selDay == d ? Border.all(color: lc.accent, width: 2) : null,
            ),
            child: Column(children: [
              Text(weekNames[weekday(d)], style: TextStyle(fontSize: 12, color: lc.text2)),
              const SizedBox(height: 1),
              Container(
                width: 30,
                height: 30,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: isToday ? lc.primary : null, shape: BoxShape.circle),
                child: Text('${ymd(d).d}',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: isToday ? lc.onPrimary : lc.text, fontFeatures: const [FontFeature.tabularFigures()])),
              ),
            ]),
          ),
        ),
      ));
      final list = _onDay(evs, d);
      allday.add(Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Column(children: [
            for (final e in list.where((e) => e.allDay))
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Pressable(onTap: () => _tapEv(e, d), builder: (context, hovered, pressed) => _chip(lc, e, d, showTime: false)),
              ),
          ]),
        ),
      ));
      final segs = <(_Ev, int, int)>[
        for (final e in list.where((e) => !e.allDay)) (e, math.max(ds, d == e.sd ? e.sm : 0), math.min(de, d == e.ed ? e.em : 1440)),
      ].where((g) => g.$3 > g.$2).toList();
      final laid = _layoutDay(segs);
      cols.add(Expanded(
        child: LayoutBuilder(builder: (context, cons) {
          final cw = cons.maxWidth;
          final blocks = <Widget>[];
          for (final g in laid) {
            final top = y(g.s), bh = math.max(18.0, y(g.t) - y(g.s) - 2);
            final w = cw / g.cols;
            final short = bh < 36;
            final e = g.e;
            blocks.add(Positioned(
              top: top,
              height: bh,
              left: w * g.col + 2,
              width: w - 4,
              child: Pressable(
                onTap: () => _tapEv(e, d),
                tooltip: e.title,
                builder: (context, hovered, pressed) => Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: uiTint(lc, e.color, hovered ? 0.24 : 0.16),
                    borderRadius: BorderRadius.circular(6),
                    border: Border(left: BorderSide(color: e.color, width: 3)),
                    boxShadow: _isSelEv(e) ? [BoxShadow(color: lc.accent, spreadRadius: 2)] : null,
                  ),
                  child: ClipRect(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, height: 1.35, fontWeight: FontWeight.w600, color: lc.text)),
                      if (!short)
                        Text('${_timeText(e, d)}${jStr(e.e['location']).isNotEmpty ? ' · ${jStr(e.e['location'])}' : ''}',
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, height: 1.35, color: lc.text2, fontFeatures: const [FontFeature.tabularFigures()])),
                    ]),
                  ),
                ),
              ),
            ));
          }
          if (selS != null && selS.day == d) {
            final s = selS.min ?? 0, t = selE?.min ?? s + _slotLen;
            blocks.add(Positioned(
              top: y(s),
              height: math.max(14, y(t) - y(s) - 1),
              left: 2,
              right: 2,
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(
                    color: lc.primary,
                    borderRadius: BorderRadius.circular(6),
                    boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.15), blurRadius: 4, offset: const Offset(0, 1))],
                  ),
                  child: Text('${fmtHM(s)}–${fmtHM(t)}', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: lc.onPrimary)),
                ),
              ),
            ));
          }
          final grid = CustomPaint(painter: _HourLines(lc.divider, ds, de));
          Widget col = Container(
            height: h,
            decoration: BoxDecoration(color: isToday ? uiTint(lc, lc.primary, 0.05) : null, border: Border(left: BorderSide(color: lc.divider))),
            child: Stack(clipBehavior: Clip.hardEdge, children: [Positioned.fill(child: grid), ...blocks]),
          );
          if (mode == 'slot' && k.live) {
            col = _SlotPicker(
              ds: ds,
              de: de,
              len: _slotLen,
              onPick: (m) {
                final busy = evs.any((e) => !e.allDay && e.sd <= d && e.ed >= d && (d == e.sd ? e.sm : 0) < m + _slotLen && (d == e.ed ? e.em : 1440) > m);
                if (busy) {
                  k.view.error = '这个时段已有安排';
                } else {
                  k.view.error = '';
                  k.view.calSel = {'start': '${fmtDate(d)}T${fmtHM(m)}', 'end': '${fmtDate(d)}T${fmtHM(m + _slotLen)}'};
                }
                k.refresh();
              },
              child: col,
            );
          }
          return col;
        }),
      ));
    }
    final hours = <Widget>[
      for (var m = (ds / 60).ceil() * 60; m < de; m += 60)
        Positioned(
          top: m == ds ? y(m) : y(m) - 7,
          right: 8,
          child: Text(fmtHM(m), style: TextStyle(fontSize: 11, height: 1.2, color: lc.text2, fontFeatures: const [FontFeature.tabularFigures()])),
        ),
    ];
    final inner = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: heads),
      if (anyAllDay)
        Container(
          padding: const EdgeInsets.symmetric(vertical: 3),
          decoration: BoxDecoration(border: Border(top: BorderSide(color: lc.divider))),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: allday),
        ),
      Container(
        decoration: BoxDecoration(border: Border(top: BorderSide(color: lc.divider))),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: gut, height: h, child: Stack(clipBehavior: Clip.none, children: hours)),
          ...cols,
        ]),
      ),
    ]);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      LayoutBuilder(builder: (context, cons) {
        final minW = days == 1 ? 0.0 : gut + days * 92;
        if (cons.maxWidth >= minW) return inner;
        return SingleChildScrollView(scrollDirection: Axis.horizontal, child: SizedBox(width: minW, child: inner));
      }),
      ?_dayPanel(context, evs),
    ]);
  }

  // ---------------- 日程列表 ----------------

  Widget _agendaRow(BuildContext context, _Ev e, int d) {
    final lc = context.lc;
    final pick = _mode == 'event' && k.live;
    final sel = _isSelEv(e);
    final loc = jStr(e.e['location']), desc = jStr(e.e['description']);
    return Pressable(
      onTap: pick ? () => _tapEv(e, d) : null,
      builder: (context, hovered, pressed) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        margin: const EdgeInsets.only(bottom: 2),
        decoration: BoxDecoration(color: sel ? uiTint(lc, lc.primary, 0.14) : (pick && hovered ? lc.bg2 : null), borderRadius: BorderRadius.circular(8)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: k.compact ? 76 : 92,
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(_timeText(e, d), style: TextStyle(fontSize: 12, color: lc.text2, fontFeatures: const [FontFeature.tabularFigures()])),
              ),
            ),
            Expanded(
              child: Container(
                padding: const EdgeInsets.only(left: 10),
                decoration: BoxDecoration(border: Border(left: BorderSide(color: e.color, width: 3))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(e.title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, height: 1.4, color: lc.text)),
                  if (loc.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Row(children: [
                        Icon(LucideIcons.mapPin, size: 12, color: lc.text2),
                        const SizedBox(width: 3),
                        Flexible(child: Text(loc, style: TextStyle(fontSize: 12, color: lc.text2))),
                      ]),
                    ),
                  if (desc.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 2), child: ChatMarkdown(desc, fontSize: 13, color: lc.text2)),
                ]),
              ),
            ),
            if (sel) Padding(padding: const EdgeInsets.only(left: 6, top: 2), child: Icon(LucideIcons.check, size: 16, color: lc.accent)),
          ]),
      ),
    );
  }

  Widget _agenda(BuildContext context, List<_Ev> evs, int cur) {
    final lc = context.lc;
    final (from, to) = _range(cur);
    final td = today();
    final mode = _mode;
    final selDay = _selDay;
    final days = <Widget>[];
    for (var d = from; d <= to; d++) {
      final list = _onDay(evs, d);
      if (list.isEmpty && mode != 'day') continue;
      final isSel = selDay == d;
      days.add(Container(
        padding: EdgeInsets.only(top: days.isEmpty ? 0 : 8),
        margin: EdgeInsets.only(top: days.isEmpty ? 0 : 4),
        decoration: BoxDecoration(border: days.isEmpty ? null : Border(top: BorderSide(color: lc.divider))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Pressable(
            onTap: () => _tapDay(d),
            focusable: false,
            builder: (context, hovered, pressed) => Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              decoration: BoxDecoration(
                color: isSel ? uiTint(lc, lc.primary, 0.16) : (hovered && mode == 'day' && k.live ? lc.bg2 : null),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Row(children: [
                Text('${ymd(d).m}月${ymd(d).d}日', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: lc.text)),
                const SizedBox(width: 8),
                Text(weekNames[weekday(d)], style: TextStyle(fontSize: 13, color: lc.text2)),
                if (d == td) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7),
                    decoration: BoxDecoration(color: lc.primary, borderRadius: BorderRadius.circular(999)),
                    child: Text('今天', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: lc.onPrimary)),
                  ),
                ],
                const Spacer(),
                if (isSel) Icon(LucideIcons.check, size: 16, color: lc.accent),
              ]),
            ),
          ),
          if (list.isEmpty)
            Padding(padding: const EdgeInsets.fromLTRB(4, 2, 0, 4), child: Text('没有安排', style: TextStyle(fontSize: 12, color: lc.text2)))
          else
            Padding(padding: const EdgeInsets.only(top: 2, bottom: 4), child: Column(children: [for (final e in list) _agendaRow(context, e, d)])),
        ]),
      ));
    }
    if (days.isEmpty) {
      return Padding(padding: const EdgeInsets.symmetric(vertical: 18), child: Text('这段时间没有安排', textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: lc.text2)));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: days);
  }
}

class _Laid {
  final _Ev e;
  final int s, t, col;
  int cols = 1;
  _Laid(this.e, this.s, this.t, this.col);
}

/// 重叠的事件分列排开
List<_Laid> _layoutDay(List<(_Ev, int, int)> segs) {
  final sorted = [...segs]..sort((a, b) => a.$2 != b.$2 ? a.$2 - b.$2 : b.$3 - a.$3);
  final out = <_Laid>[];
  var cluster = <_Laid>[];
  var colsEnd = <int>[];
  var clusterEnd = -1;
  void flush() {
    for (final x in cluster) {
      x.cols = colsEnd.length;
    }
    cluster = [];
    colsEnd = [];
  }

  for (final g in sorted) {
    if (g.$2 >= clusterEnd) {
      flush();
      clusterEnd = -1;
    }
    var col = colsEnd.indexWhere((end) => end <= g.$2);
    if (col < 0) {
      col = colsEnd.length;
      colsEnd.add(g.$3);
    } else {
      colsEnd[col] = g.$3;
    }
    final item = _Laid(g.$1, g.$2, g.$3, col);
    cluster.add(item);
    out.add(item);
    clusterEnd = math.max(clusterEnd, g.$3);
  }
  flush();
  return out;
}

class _HourLines extends CustomPainter {
  final Color color;
  final int ds, de;
  _HourLines(this.color, this.ds, this.de);

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 1;
    for (var m = ds; m < de; m += 60) {
      final y = (m - ds) / 60 * _hourH + 0.5;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
  }

  @override
  bool shouldRepaint(_HourLines old) => old.color != color || old.ds != ds || old.de != de;
}

/// 时间轴上选时段：点按选中，鼠标悬停预览
class _SlotPicker extends StatefulWidget {
  final int ds, de, len;
  final ValueChanged<int> onPick;
  final Widget child;
  const _SlotPicker({required this.ds, required this.de, required this.len, required this.onPick, required this.child});

  @override
  State<_SlotPicker> createState() => _SlotPickerState();
}

class _SlotPickerState extends State<_SlotPicker> {
  int? _ghost;

  int? _at(double dy) {
    final m = widget.ds + dy / _hourH * 60;
    final s = ((m - widget.ds) / widget.len).floor() * widget.len + widget.ds;
    if (s < widget.ds || s + widget.len > widget.de) return null;
    return s;
  }

  @override
  Widget build(BuildContext context) {
    final lc = context.lc;
    final g = _ghost;
    return MouseRegion(
      cursor: SystemMouseCursors.copy,
      onHover: (e) => setState(() => _ghost = _at(e.localPosition.dy)),
      onExit: (_) => setState(() => _ghost = null),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTapUp: (d) {
          final m = _at(d.localPosition.dy);
          if (m != null) widget.onPick(m);
        },
        child: Stack(children: [
          widget.child,
          if (g != null)
            Positioned(
              top: (g - widget.ds) / 60 * _hourH,
              height: math.max(12, widget.len / 60 * _hourH - 1),
              left: 2,
              right: 2,
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(
                    color: uiTint(lc, lc.primary, 0.10),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: lc.accent, width: 1.5),
                  ),
                  child: Text('${fmtHM(g)}–${fmtHM(g + widget.len)}', style: TextStyle(fontSize: 11, color: lc.text2)),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

Widget uiCalendar(BuildContext context, UiCtx k) => UiCalendar(k);
