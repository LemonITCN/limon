/// 图表：bar、line、area、pie、donut；堆叠、横向。CustomPainter 自绘，按实际宽度画；悬停或点按显示数值，图例点击隐藏系列（至少留一项）。
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../models/models.dart';
import '../../ui/widgets.dart';
import 'ui_common.dart';

class _S {
  final String name;
  final List<double?> data;
  final Color color;
  final int idx;
  const _S(this.name, this.data, this.color, this.idx);
}

List<_S> _series(Json c) {
  final raw = arrOf(c['series']).take(12).toList();
  return [
    for (var i = 0; i < raw.length; i++)
      _S(
        jStr(raw[i]['name']).isNotEmpty ? jStr(raw[i]['name']) : (raw.length > 1 ? '系列 ${i + 1}' : ''),
        [for (final v in listOf(raw[i]['data']).take(500)) numOf(v)],
        uiColors.containsKey(raw[i]['color']) ? uiColors[raw[i]['color']]! : uiColors[uiPalette[i % uiPalette.length]]!,
        i,
      ),
  ];
}

bool _isPie(Json c) => jStr(c['kind']) == 'pie' || jStr(c['kind']) == 'donut';

String _fmtV(double v, String unit) => '${fmtNum(v)}${unit.isEmpty ? '' : ' $unit'}';

class _Slice {
  final int i;
  final String label;
  final double v;
  final Color color;
  const _Slice(this.i, this.label, this.v, this.color);
}

List<_Slice> _slices(Json c) {
  final s = arrOf(c['series']).firstOrNull;
  final data = s == null ? <double?>[] : [for (final v in listOf(s['data']).take(500)) numOf(v)];
  final xs = [for (final x in listOf(c['x'])) '$x'];
  return [
    for (var i = 0; i < data.length; i++)
      _Slice(i, i < xs.length ? xs[i] : '第 ${i + 1} 项', data[i] != null && data[i]! > 0 ? data[i]! : 0, uiColors[uiPalette[i % uiPalette.length]]!),
  ];
}

double _niceStep(double range, int count) {
  final raw = range / math.max(1, count);
  final p = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
  final f = raw / p;
  return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * p;
}

({double lo, double hi, List<double> ticks}) _niceScale(double min, double max, int count) {
  if (min == max) {
    if (max == 0) {
      max = 1;
    } else if (max > 0) {
      min = 0;
    } else {
      max = 0;
    }
  }
  final step = _niceStep(max - min, count);
  final lo = (min / step).floor() * step;
  final hi = (max / step).ceil() * step;
  final ticks = <double>[];
  for (var v = lo; v <= hi + step / 2; v += step) {
    ticks.add(v.abs() < step / 1e6 ? 0 : double.parse(v.toStringAsPrecision(12)));
  }
  return (lo: lo, hi: hi, ticks: ticks);
}

class UiChart extends StatefulWidget {
  final UiCtx k;
  const UiChart(this.k, {super.key});

  @override
  State<UiChart> createState() => _UiChartState();
}

class _UiChartState extends State<UiChart> {
  int _hover = -1;
  Offset _tipAt = Offset.zero;

  UiCtx get k => widget.k;
  Json get c => k.c;

  void _toggle(int i, int total) {
    final h = k.view.hidden;
    if (h.contains(i)) {
      h.remove(i);
    } else {
      if (total - h.length <= 1) return;
      h.add(i);
    }
    _hover = -1;
    k.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final lc = context.lc;
    final unit = jStr(c['unit']);
    final tick = DefaultTextStyle.of(context).style.copyWith(fontSize: 11, color: lc.text2, height: 1.2, fontWeight: FontWeight.w400, fontFeatures: const [FontFeature.tabularFigures()], decoration: TextDecoration.none);
    if (_isPie(c)) {
      final all = _slices(c);
      final hidden = k.view.hidden;
      final vis = all.where((s) => !hidden.contains(s.i) && s.v > 0).toList();
      final total = vis.fold<double>(0, (a, s) => a + s.v);
      final legend = ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 180, maxWidth: 380),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final s in all)
            Pressable(
              onTap: () => _toggle(s.i, all.length),
              builder: (context, hovered, pressed) => Opacity(
                opacity: hidden.contains(s.i) ? 0.4 : 1,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(children: [
                    _Swatch(s.color, off: hidden.contains(s.i)),
                    const SizedBox(width: 8),
                    Expanded(child: Text(s.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: lc.text))),
                    const SizedBox(width: 8),
                    Text(_fmtV(s.v, unit), style: TextStyle(fontSize: 13, color: lc.text, fontFeatures: const [FontFeature.tabularFigures()])),
                    SizedBox(
                      width: 60,
                      child: Text(hidden.contains(s.i) || total == 0 ? '' : '${(s.v / total * 100).toStringAsFixed(1)}%',
                          textAlign: TextAlign.right, style: TextStyle(fontSize: 13, color: lc.text2, fontFeatures: const [FontFeature.tabularFigures()])),
                    ),
                  ]),
                ),
              ),
            ),
        ]),
      );
      return LayoutBuilder(builder: (context, cons) {
        final d = math.min(cons.maxWidth, k.compact ? 200.0 : 220.0);
        final plot = _plot(
          context,
          size: Size(d, d),
          painter: _PiePainter(vis, total, jStr(c['kind']) == 'donut', lc, unit, _hover, tick),
          hitIndex: (p) => _pieHit(p, d, vis, total, jStr(c['kind']) == 'donut'),
          tip: (i) {
            final s = vis.where((x) => x.i == i).firstOrNull;
            if (s == null) return null;
            return [
              _tipRow(lc, s.color, s.label, ''),
              Row(mainAxisSize: MainAxisSize.min, children: [
                Text(_fmtV(s.v, unit), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: lc.text)),
                const SizedBox(width: 8),
                Text('${(s.v / total * 100).toStringAsFixed(1)}%', style: TextStyle(fontSize: 12, color: lc.text2)),
              ]),
            ];
          },
        );
        return Wrap(
          spacing: 20,
          runSpacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: k.compact ? WrapAlignment.center : WrapAlignment.start,
          children: [plot, legend],
        );
      });
    }
    final all = _series(c);
    final vis = all.where((s) => !k.view.hidden.contains(s.idx)).toList();
    final xs = [for (final x in listOf(c['x'])) '$x'];
    final n = [xs.length, ...all.map((s) => s.data.length)].fold<int>(0, math.max);
    final labels = [for (var i = 0; i < n; i++) i < xs.length ? xs[i] : '${i + 1}'];
    final kind = jStr(c['kind']) == 'line' || jStr(c['kind']) == 'area' ? jStr(c['kind']) : 'bar';
    final stacked = jBool(c['stacked']) && vis.length > 1;
    final horiz = kind == 'bar' && jBool(c['horizontal']);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (all.length > 1)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Wrap(spacing: 14, runSpacing: 4, children: [
            for (final s in all)
              Pressable(
                onTap: () => _toggle(s.idx, all.length),
                builder: (context, hovered, pressed) => Opacity(
                  opacity: k.view.hidden.contains(s.idx) ? 0.4 : 1,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      _Swatch(s.color, off: k.view.hidden.contains(s.idx)),
                      const SizedBox(width: 6),
                      Text(s.name, style: TextStyle(fontSize: 12, color: lc.text)),
                    ]),
                  ),
                ),
              ),
          ]),
        ),
      if (unit.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 2), child: Text('单位：$unit', style: TextStyle(fontSize: 12, color: lc.text2))),
      LayoutBuilder(builder: (context, cons) {
        final geo = _CartGeo.build(cons.maxWidth, vis, n, labels, kind, stacked, horiz, k.compact, tick);
        return _plot(
          context,
          size: Size(cons.maxWidth, geo.h),
          painter: _CartPainter(geo, vis, labels, kind, stacked, horiz, lc, _hover, tick),
          hitIndex: (p) => geo.hit(p),
          tip: (i) {
            final rows = <Widget>[
              Padding(padding: const EdgeInsets.only(bottom: 3), child: Text(labels[i], style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: lc.text))),
              for (final s in vis) _tipRow(lc, s.color, s.name.isEmpty ? '数值' : s.name, i < s.data.length && s.data[i] != null ? _fmtV(s.data[i]!, unit) : '—'),
            ];
            if (stacked) {
              final tot = vis.fold<double>(0, (a, s) => a + (i < s.data.length ? (s.data[i] ?? 0) : 0));
              rows.add(Container(
                margin: const EdgeInsets.only(top: 3),
                padding: const EdgeInsets.only(top: 3),
                decoration: BoxDecoration(border: Border(top: BorderSide(color: lc.divider))),
                child: _tipRow(lc, null, '合计', _fmtV(tot, unit)),
              ));
            }
            return rows;
          },
        );
      }),
    ]);
  }

  Widget _tipRow(LimonColors lc, Color? color, String name, String v) => Row(mainAxisSize: MainAxisSize.min, children: [
        if (color != null) ...[_Swatch(color), const SizedBox(width: 6)],
        Text(name, style: TextStyle(fontSize: 12, color: lc.text2)),
        if (v.isNotEmpty) ...[
          const SizedBox(width: 16),
          Text(v, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: lc.text, fontFeatures: const [FontFeature.tabularFigures()])),
        ],
      ]);

  Widget _plot(BuildContext context,
      {required Size size, required CustomPainter painter, required int Function(Offset) hitIndex, required List<Widget>? Function(int) tip}) {
    final lc = context.lc;
    void at(Offset p) {
      final i = hitIndex(p);
      if (i != _hover || p != _tipAt) {
        setState(() {
          _hover = i;
          _tipAt = p;
        });
      }
    }

    final tipRows = _hover >= 0 ? tip(_hover) : null;
    return SizedBox(
      width: size.width,
      height: size.height,
      child: MouseRegion(
        onHover: (e) => at(e.localPosition),
        onExit: (_) => setState(() => _hover = -1),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => at(d.localPosition),
          child: Stack(clipBehavior: Clip.none, children: [
            CustomPaint(size: size, painter: painter),
            if (tipRows != null)
              _Tip(
                at: _tipAt,
                area: size,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  constraints: const BoxConstraints(minWidth: 110),
                  decoration: BoxDecoration(
                    color: lc.dark ? lc.bg2 : lc.bg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: lc.divider),
                    boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: lc.dark ? 0.5 : 0.12), blurRadius: 16, offset: const Offset(0, 4))],
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: tipRows),
                ),
              ),
          ]),
        ),
      ),
    );
  }

  int _pieHit(Offset p, double d, List<_Slice> vis, double total, bool donut) {
    final r = d / 2 - 4;
    final o = p - Offset(d / 2, d / 2);
    final dist = o.distance;
    if (dist > r || (donut && dist < r * 0.62) || total <= 0) return -1;
    var a = math.atan2(o.dx, -o.dy);
    if (a < 0) a += math.pi * 2;
    var acc = 0.0;
    for (final s in vis) {
      final a1 = acc + s.v / total * math.pi * 2;
      if (a >= acc && a < a1) return s.i;
      acc = a1;
    }
    return -1;
  }
}

/// 提示框：放在指针右侧，放不下放左侧
class _Tip extends StatelessWidget {
  final Offset at;
  final Size area;
  final Widget child;
  const _Tip({required this.at, required this.area, required this.child});

  @override
  Widget build(BuildContext context) => CustomSingleChildLayout(delegate: _TipLayout(at, area), child: child);
}

class _TipLayout extends SingleChildLayoutDelegate {
  final Offset at;
  final Size area;
  _TipLayout(this.at, this.area);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => const BoxConstraints();

  @override
  Offset getPositionForChild(Size size, Size child) {
    var left = at.dx + 14;
    if (left + child.width > area.width) left = math.max(0.0, at.dx - child.width - 14);
    final top = (at.dy - child.height / 2).clamp(0.0, math.max(0.0, area.height - child.height)).toDouble();
    return Offset(left, top);
  }

  @override
  bool shouldRelayout(_TipLayout old) => old.at != at || old.area != area;
}

class _Swatch extends StatelessWidget {
  final Color color;
  final bool off;
  const _Swatch(this.color, {this.off = false});

  @override
  Widget build(BuildContext context) => Container(
        width: 10,
        height: 10,
        decoration: BoxDecoration(
          color: off ? Colors.transparent : color,
          borderRadius: BorderRadius.circular(3),
          border: off ? Border.all(color: context.lc.text2, width: 1.5) : null,
        ),
      );
}

// ---------------- 直角坐标 ----------------

double _textW(String s, [double fs = 11]) {
  var w = 0.0;
  for (final r in s.runes) {
    w += r >= 0x2E80 ? fs : fs * 0.58;
  }
  return w;
}

String _clip(String s, double maxW, [double fs = 11]) {
  if (_textW(s, fs) <= maxW) return s;
  var out = '';
  for (final r in s.runes) {
    final ch = String.fromCharCode(r);
    if (_textW('$out$ch…', fs) > maxW) break;
    out += ch;
  }
  return '$out…';
}

class _CartGeo {
  final double w, h, padL, padT, pw, ph, band;
  final ({double lo, double hi, List<double> ticks}) sc;
  final List<String> tickLabels;
  final bool horiz;
  final int n;
  final double rowH;
  final double maxLab;
  _CartGeo(this.w, this.h, this.padL, this.padT, this.pw, this.ph, this.band, this.sc, this.tickLabels, this.horiz, this.n, this.rowH, this.maxLab);

  double y(double v) => padT + ph - (v - sc.lo) / (sc.hi - sc.lo) * ph;
  double x(double v) => padL + (v - sc.lo) / (sc.hi - sc.lo) * pw;
  double cx(int i) => padL + band * i + band / 2;

  int hit(Offset p) {
    if (p.dx < padL || p.dx > padL + pw || p.dy < padT || p.dy > padT + ph) return -1;
    final i = horiz ? ((p.dy - padT) / rowH).floor() : ((p.dx - padL) / band).floor();
    return i >= 0 && i < n ? i : -1;
  }

  static _CartGeo build(double w, List<_S> vis, int n, List<String> labels, String kind, bool stacked, bool horiz, bool compact, TextStyle tick) {
    var min = double.infinity, max = double.negativeInfinity;
    final pos = List<double>.filled(n, 0), neg = List<double>.filled(n, 0);
    for (final s in vis) {
      for (var i = 0; i < n && i < s.data.length; i++) {
        final v = s.data[i];
        if (v == null) continue;
        if (stacked) {
          v >= 0 ? pos[i] += v : neg[i] += v;
        } else {
          min = math.min(min, v);
          max = math.max(max, v);
        }
      }
    }
    if (stacked && n > 0) {
      min = neg.reduce((a, b) => math.min(a, b));
      max = pos.reduce((a, b) => math.max(a, b));
    }
    if (!min.isFinite) {
      min = 0;
      max = 1;
    }
    if (kind != 'line' || (min > 0 && min < max * 0.5)) min = math.min(0, min);
    if (kind != 'line') max = math.max(0, max);
    final sc = _niceScale(min, max, horiz ? math.max(2, (w / 90).floor()) : 5);
    final tl = [for (final t in sc.ticks) shortNum(t)];
    if (!horiz) {
      final padL = tl.map((t) => _textW(t)).fold<double>(0, math.max).ceilToDouble() + 10;
      const padR = 10.0, padT = 10.0, padB = 24.0;
      final h = compact ? 200.0 : 240.0;
      final pw = math.max(10.0, w - padL - padR), ph = h - padT - padB;
      return _CartGeo(w, h, padL, padT, pw, ph, pw / math.max(1, n), sc, tl, false, n, 0, 0);
    }
    final k = stacked ? 1 : math.max(1, vis.length);
    final rowH = math.max(22.0, math.min(40.0, 10.0 + k * 12));
    const padT = 6.0, padB = 22.0, padR = 12.0;
    final maxLab = math.min(w * 0.32, labels.map((l) => _textW(l)).fold<double>(10, math.max));
    final padL = maxLab.ceilToDouble() + 12;
    final ph = rowH * math.max(1, n);
    final h = padT + ph + padB;
    final pw = math.max(10.0, w - padL - padR);
    return _CartGeo(w, h, padL, padT, pw, ph, 0, sc, tl, true, n, rowH, maxLab);
  }
}

void _text(Canvas canvas, String s, TextStyle style, Offset at, {TextAlign align = TextAlign.left}) {
  final tp = TextPainter(text: TextSpan(text: s, style: style), textDirection: TextDirection.ltr, maxLines: 1)..layout();
  var x = at.dx;
  if (align == TextAlign.right) x -= tp.width;
  if (align == TextAlign.center) x -= tp.width / 2;
  tp.paint(canvas, Offset(x, at.dy - tp.height / 2));
  tp.dispose();
}

class _CartPainter extends CustomPainter {
  final _CartGeo g;
  final List<_S> vis;
  final List<String> labels;
  final String kind;
  final bool stacked;
  final bool horiz;
  final LimonColors lc;
  final int hover;
  final TextStyle tick;
  _CartPainter(this.g, this.vis, this.labels, this.kind, this.stacked, this.horiz, this.lc, this.hover, this.tick);

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = lc.divider
      ..strokeWidth = 1;
    final axis = Paint()
      ..color = lc.text2.withValues(alpha: 0.55)
      ..strokeWidth = 1;
    final n = g.n;
    if (!horiz) {
      for (var j = 0; j < g.sc.ticks.length; j++) {
        final t = g.sc.ticks[j];
        final yy = g.y(t).roundToDouble() + 0.5;
        canvas.drawLine(Offset(g.padL, yy), Offset(g.w - 10, yy), t == 0 ? axis : grid);
        _text(canvas, g.tickLabels[j], tick, Offset(g.padL - 6, yy), align: TextAlign.right);
      }
      final lw = labels.map((l) => _textW(l)).fold<double>(10, math.max) + 8;
      final every = math.max(1, (lw / math.max(1e-6, g.band)).ceil());
      for (var i = 0; i < n; i += every) {
        _text(canvas, _clip(labels[i], g.band * every - 4), tick, Offset(g.cx(i), g.h - 10), align: TextAlign.center);
      }
      if (hover >= 0) {
        if (kind == 'bar') {
          canvas.drawRect(Rect.fromLTWH(g.padL + g.band * hover, g.padT, g.band, g.ph), Paint()..color = lc.text2.withValues(alpha: 0.08));
        } else {
          final p = Paint()
            ..color = lc.text2.withValues(alpha: 0.7)
            ..strokeWidth = 1;
          for (var y = g.padT; y < g.padT + g.ph; y += 6) {
            canvas.drawLine(Offset(g.cx(hover), y), Offset(g.cx(hover), math.min(y + 3, g.padT + g.ph)), p);
          }
        }
      }
      if (kind == 'bar') {
        final gw = g.band * (n > 40 ? 0.86 : 0.68);
        final k = stacked ? 1 : math.max(1, vis.length);
        final bw = math.max(1.0, gw / k);
        final accP = List<double>.filled(n, 0), accN = List<double>.filled(n, 0);
        for (var si = 0; si < vis.length; si++) {
          final s = vis[si];
          for (var i = 0; i < n && i < s.data.length; i++) {
            final v = s.data[i];
            if (v == null) continue;
            double y0, y1;
            if (stacked) {
              final base = v >= 0 ? accP[i] : accN[i];
              y0 = g.y(base);
              y1 = g.y(base + v);
              v >= 0 ? accP[i] += v : accN[i] += v;
            } else {
              y0 = g.y(0);
              y1 = g.y(v);
            }
            final x = g.padL + g.band * i + (g.band - gw) / 2 + (stacked ? 0 : bw * si);
            final r = Rect.fromLTWH(x, math.min(y0, y1), math.max(1, bw - (k > 1 && bw > 4 ? 1.5 : 0)), math.max(1, (y1 - y0).abs()));
            canvas.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(bw > 8 ? 2 : 0)), Paint()..color = s.color);
          }
        }
      } else {
        final acc = List<double>.filled(n, 0);
        final layers = <(_S, List<double?>, List<double>)>[];
        for (final s in vis) {
          final base = [...acc];
          final top = <double?>[];
          for (var i = 0; i < n; i++) {
            final v = i < s.data.length ? s.data[i] : null;
            if (v == null) {
              top.add(null);
            } else if (stacked) {
              acc[i] += v;
              top.add(acc[i]);
            } else {
              top.add(v);
            }
          }
          layers.add((s, top, base));
        }
        if (kind == 'area') {
          final zero = math.max(g.sc.lo, math.min(0, g.sc.hi)).toDouble();
          for (final l in layers.reversed) {
            final seg = <Offset>[], segB = <Offset>[];
            void flush() {
              if (seg.length > 1) {
                final path = Path()..addPolygon([...seg, ...segB.reversed], true);
                canvas.drawPath(path, Paint()..color = l.$1.color.withValues(alpha: stacked ? 0.55 : 0.16));
              }
              seg.clear();
              segB.clear();
            }

            for (var i = 0; i < n; i++) {
              final v = l.$2[i];
              if (v == null) {
                flush();
                continue;
              }
              seg.add(Offset(g.cx(i), g.y(v)));
              segB.add(Offset(g.cx(i), g.y(stacked ? l.$3[i] : zero)));
            }
            flush();
          }
        }
        for (final l in layers) {
          final path = Path();
          var pen = false;
          for (var i = 0; i < n; i++) {
            final v = l.$2[i];
            if (v == null) {
              pen = false;
              continue;
            }
            pen ? path.lineTo(g.cx(i), g.y(v)) : path.moveTo(g.cx(i), g.y(v));
            pen = true;
          }
          canvas.drawPath(
              path,
              Paint()
                ..color = l.$1.color
                ..style = PaintingStyle.stroke
                ..strokeWidth = 2
                ..strokeJoin = StrokeJoin.round
                ..strokeCap = StrokeCap.round);
          if (n <= 40) {
            for (var i = 0; i < n; i++) {
              final v = l.$2[i];
              if (v == null) continue;
              final o = Offset(g.cx(i), g.y(v));
              canvas.drawCircle(o, 2.6, Paint()..color = lc.bg);
              canvas.drawCircle(
                  o,
                  2.6,
                  Paint()
                    ..color = l.$1.color
                    ..style = PaintingStyle.stroke
                    ..strokeWidth = 1.6);
            }
          }
        }
      }
      return;
    }
    // 横向条形
    for (var j = 0; j < g.sc.ticks.length; j++) {
      final t = g.sc.ticks[j];
      final xx = g.x(t).roundToDouble() + 0.5;
      canvas.drawLine(Offset(xx, g.padT), Offset(xx, g.padT + g.ph), t == 0 ? axis : grid);
      _text(canvas, g.tickLabels[j], tick, Offset(xx, g.h - 10), align: TextAlign.center);
    }
    for (var i = 0; i < n; i++) {
      _text(canvas, _clip(labels[i], g.maxLab), tick, Offset(g.padL - 8, g.padT + g.rowH * i + g.rowH / 2), align: TextAlign.right);
    }
    if (hover >= 0) canvas.drawRect(Rect.fromLTWH(g.padL, g.padT + g.rowH * hover, g.pw, g.rowH), Paint()..color = lc.text2.withValues(alpha: 0.08));
    final k = stacked ? 1 : math.max(1, vis.length);
    final gh = g.rowH * 0.7;
    final bh = gh / k;
    final accP = List<double>.filled(n, 0), accN = List<double>.filled(n, 0);
    for (var si = 0; si < vis.length; si++) {
      final s = vis[si];
      for (var i = 0; i < n && i < s.data.length; i++) {
        final v = s.data[i];
        if (v == null) continue;
        double x0, x1;
        if (stacked) {
          final base = v >= 0 ? accP[i] : accN[i];
          x0 = g.x(base);
          x1 = g.x(base + v);
          v >= 0 ? accP[i] += v : accN[i] += v;
        } else {
          x0 = g.x(0);
          x1 = g.x(v);
        }
        final yy = g.padT + g.rowH * i + (g.rowH - gh) / 2 + (stacked ? 0 : bh * si);
        final r = Rect.fromLTWH(math.min(x0, x1), yy, math.max(1, (x1 - x0).abs()), math.max(1, bh - (k > 1 ? 1.5 : 0)));
        canvas.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(bh > 8 ? 2 : 0)), Paint()..color = s.color);
      }
    }
  }

  @override
  bool shouldRepaint(_CartPainter old) => true;
}

class _PiePainter extends CustomPainter {
  final List<_Slice> vis;
  final double total;
  final bool donut;
  final LimonColors lc;
  final String unit;
  final int hover;
  final TextStyle tick;
  _PiePainter(this.vis, this.total, this.donut, this.lc, this.unit, this.hover, this.tick);

  @override
  void paint(Canvas canvas, Size size) {
    final d = size.width;
    final r = d / 2 - 4, r0 = donut ? r * 0.62 : 0.0;
    final c = Offset(d / 2, d / 2);
    if (vis.isEmpty || total <= 0) {
      canvas.drawCircle(
          c,
          r,
          Paint()
            ..color = lc.divider
            ..style = PaintingStyle.stroke);
    } else {
      var a = 0.0;
      for (final s in vis) {
        final sweep = s.v / total * math.pi * 2;
        final path = Path();
        final outer = Rect.fromCircle(center: c, radius: r);
        if (r0 > 0) {
          final inner = Rect.fromCircle(center: c, radius: r0);
          if (sweep >= math.pi * 2 - 1e-6) {
            path
              ..fillType = PathFillType.evenOdd
              ..addOval(outer)
              ..addOval(inner);
          } else {
            path
              ..arcTo(outer, a - math.pi / 2, sweep, true)
              ..arcTo(inner, a - math.pi / 2 + sweep, -sweep, false)
              ..close();
          }
        } else if (sweep >= math.pi * 2 - 1e-6) {
          path.addOval(outer);
        } else {
          path
            ..moveTo(c.dx, c.dy)
            ..arcTo(outer, a - math.pi / 2, sweep, false)
            ..close();
        }
        final dim = hover >= 0 && hover != s.i;
        canvas.drawPath(path, Paint()..color = s.color.withValues(alpha: dim ? 0.75 : 1));
        if (vis.length > 1) {
          canvas.drawPath(
              path,
              Paint()
                ..color = lc.bg
                ..style = PaintingStyle.stroke
                ..strokeWidth = 1.5);
        }
        a += sweep;
      }
    }
    if (r0 > 0) {
      _text(canvas, shortNum(total), tick.copyWith(fontSize: 18, fontWeight: FontWeight.w700, color: lc.text),
          Offset(c.dx, c.dy - 8), align: TextAlign.center);
      _text(canvas, unit.isEmpty ? '合计' : '合计 · $unit', tick, Offset(c.dx, c.dy + 12), align: TextAlign.center);
    }
  }

  @override
  bool shouldRepaint(_PiePainter old) => true;
}

Widget uiChart(BuildContext context, UiCtx k) => UiChart(k);
