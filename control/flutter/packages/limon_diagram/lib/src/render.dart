// 把 Scene 画到 Canvas，或导出 SVG 文本。
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'scene.dart';
import 'style.dart';
import 'text.dart';

/// 绘制器：缓存 Path 与 TextPainter，同一份 Scene 重绘不重复排版。
class SceneRenderer {
  final Scene scene;
  final TextMeasurer measurer;
  final List<Object?> _cache;

  SceneRenderer(this.scene, this.measurer) : _cache = List<Object?>.filled(scene.items.length, null);

  void paint(Canvas canvas, {bool background = false}) {
    if (background) {
      canvas.drawRect(Offset.zero & scene.size, Paint()..color = scene.background);
    }
    for (var i = 0; i < scene.items.length; i++) {
      final item = scene.items[i];
      switch (item) {
        case ShapeItem():
          _paintShape(canvas, i, item);
        case TextItem():
          _paintText(canvas, i, item);
      }
    }
  }

  void _paintShape(Canvas canvas, int i, ShapeItem s) {
    var cached = _cache[i] as (ui.Path, ui.Path?)?;
    if (cached == null) {
      final p = toUiPath(s.path);
      cached = (p, s.dash != null && s.stroke != null ? _dashed(p, s.dash!) : null);
      _cache[i] = cached;
    }
    if (s.fill != null) {
      canvas.drawPath(cached.$1, Paint()
        ..style = PaintingStyle.fill
        ..color = s.fill!
        ..isAntiAlias = true);
    }
    if (s.stroke != null && s.strokeWidth > 0) {
      canvas.drawPath(
          cached.$2 ?? cached.$1,
          Paint()
            ..style = PaintingStyle.stroke
            ..color = s.stroke!
            ..strokeWidth = s.strokeWidth
            ..strokeJoin = StrokeJoin.round
            ..strokeCap = StrokeCap.butt
            ..isAntiAlias = true);
    }
  }

  void _paintText(Canvas canvas, int i, TextItem t) {
    var painters = _cache[i] as List<TextPainter>?;
    if (painters == null) {
      final style = measurer.styleFor(t.fontSize, bold: t.bold, italic: t.italic, color: t.color).copyWith(
          decoration: t.underline ? TextDecoration.underline : TextDecoration.none, decorationColor: t.color);
      painters = [
        for (final l in t.lines)
          TextPainter(text: TextSpan(text: l, style: style), textDirection: TextDirection.ltr, maxLines: 1)..layout(),
      ];
      _cache[i] = painters;
    }
    final top = t.top;
    for (var k = 0; k < painters.length; k++) {
      final tp = painters[k];
      final x = switch (t.align) {
        TextAlignH.left => t.x,
        TextAlignH.center => t.x - tp.width / 2,
        TextAlignH.right => t.x - tp.width,
      };
      final y = top + k * t.lineHeight + (t.lineHeight - tp.height) / 2;
      tp.paint(canvas, Offset(x, y));
    }
  }

  void dispose() {
    for (final c in _cache) {
      if (c is List<TextPainter>) {
        for (final tp in c) {
          tp.dispose();
        }
      }
    }
  }
}

ui.Path toUiPath(PathData d) {
  final p = ui.Path();
  for (final c in d.cmds) {
    switch (c) {
      case MoveTo():
        p.moveTo(c.x, c.y);
      case LineTo():
        p.lineTo(c.x, c.y);
      case CubicTo():
        p.cubicTo(c.x1, c.y1, c.x2, c.y2, c.x, c.y);
      case ArcTo():
        p.arcToPoint(Offset(c.x, c.y),
            radius: Radius.elliptical(c.rx, c.ry), rotation: c.rotation, largeArc: c.largeArc, clockwise: c.sweep);
      case ClosePath():
        p.close();
    }
  }
  return p;
}

ui.Path _dashed(ui.Path src, List<double> dash) {
  final out = ui.Path();
  if (dash.isEmpty || dash.every((d) => d <= 0)) return src;
  for (final m in src.computeMetrics()) {
    var dist = 0.0;
    var k = 0;
    var draw = true;
    while (dist < m.length) {
      final len = dash[k % dash.length];
      if (draw) out.addPath(m.extractPath(dist, dist + len), Offset.zero);
      dist += len;
      draw = !draw;
      k++;
    }
  }
  return out;
}

String _esc(String s) =>
    s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

String sceneToSvg(Scene scene, TextStyle textStyle, {bool background = true}) {
  final b = StringBuffer();
  final w = fmtNum(scene.size.width), h = fmtNum(scene.size.height);
  final family = textStyle.fontFamily == null
      ? '-apple-system, "PingFang SC", "Microsoft YaHei", "Noto Sans CJK SC", sans-serif'
      : '"${textStyle.fontFamily}", sans-serif';
  b.write('<svg xmlns="http://www.w3.org/2000/svg" width="$w" height="$h" viewBox="0 0 $w $h" '
      'font-family="${_esc(family)}">');
  if (background) b.write('<rect width="100%" height="100%" fill="${colorToCss(scene.background)}"/>');
  String paintAttr(String name, Color? c) {
    if (c == null) return ' $name="none"';
    final o = colorOpacity(c);
    return ' $name="${colorToCss(c)}"${o < 1 ? ' $name-opacity="${fmtNum(o)}"' : ''}';
  }

  for (final item in scene.items) {
    switch (item) {
      case ShapeItem():
        b.write('<path d="${item.path.toSvg()}"');
        b.write(paintAttr('fill', item.fill));
        if (item.stroke != null && item.strokeWidth > 0) {
          b.write(paintAttr('stroke', item.stroke));
          b.write(' stroke-width="${fmtNum(item.strokeWidth)}" stroke-linejoin="round"');
          if (item.dash != null) b.write(' stroke-dasharray="${item.dash!.map(fmtNum).join(' ')}"');
        }
        b.write('/>');
      case TextItem():
        final anchor = switch (item.align) {
          TextAlignH.left => 'start',
          TextAlignH.center => 'middle',
          TextAlignH.right => 'end',
        };
        b.write('<text text-anchor="$anchor" font-size="${fmtNum(item.fontSize)}"');
        b.write(paintAttr('fill', item.color));
        if (item.bold) b.write(' font-weight="600"');
        if (item.italic) b.write(' font-style="italic"');
        if (item.underline) b.write(' text-decoration="underline"');
        b.write('>');
        final top = item.top;
        for (var k = 0; k < item.lines.length; k++) {
          final y = top + k * item.lineHeight + item.lineHeight / 2;
          b.write('<tspan x="${fmtNum(item.x)}" y="${fmtNum(y)}" dominant-baseline="central">${_esc(item.lines[k])}</tspan>');
        }
        b.write('</text>');
    }
  }
  b.write('</svg>');
  return b.toString();
}
