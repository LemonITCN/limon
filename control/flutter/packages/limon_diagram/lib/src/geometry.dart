// 图形边界求交、连线端点裁剪、箭头等公用几何。
import 'dart:math' as math;
import 'dart:ui' show Color, Offset, Rect;

import 'scene.dart';

/// 节点外轮廓：多边形或椭圆，用于把连线裁到边上。
class Boundary {
  final Rect rect;
  final List<Offset>? polygon;
  final bool ellipse;

  const Boundary.rect(this.rect)
      : polygon = null,
        ellipse = false;
  const Boundary.polygon(this.rect, List<Offset> this.polygon) : ellipse = false;
  const Boundary.ellipse(this.rect)
      : polygon = null,
        ellipse = true;

  Offset get center => rect.center;

  /// 从中心朝 toward 方向的射线与轮廓的交点。
  Offset intersect(Offset toward) {
    final c = rect.center;
    final d = toward - c;
    if (d.distance < 1e-6) return c;
    if (ellipse) {
      final rx = rect.width / 2, ry = rect.height / 2;
      final t = 1 / math.sqrt((d.dx * d.dx) / (rx * rx) + (d.dy * d.dy) / (ry * ry));
      return t >= 1 ? toward : c + d * t;
    }
    final poly = polygon ??
        [rect.topLeft, rect.topRight, rect.bottomRight, rect.bottomLeft];
    double? best;
    for (var i = 0; i < poly.length; i++) {
      final a = poly[i], b = poly[(i + 1) % poly.length];
      final t = _raySeg(c, d, a, b);
      if (t != null && (best == null || t < best)) best = t;
    }
    if (best == null || best >= 1) return toward;
    return c + d * best;
  }

  bool contains(Offset p) {
    if (ellipse) {
      final rx = rect.width / 2, ry = rect.height / 2;
      final d = p - rect.center;
      return (d.dx * d.dx) / (rx * rx) + (d.dy * d.dy) / (ry * ry) <= 1;
    }
    return rect.contains(p);
  }
}

/// 射线 c + t*d 与线段 ab 的交点参数 t（t>0）。
double? _raySeg(Offset c, Offset d, Offset a, Offset b) {
  final e = b - a;
  final den = d.dx * e.dy - d.dy * e.dx;
  if (den.abs() < 1e-9) return null;
  final ac = a - c;
  final t = (ac.dx * e.dy - ac.dy * e.dx) / den;
  final u = (ac.dx * d.dy - ac.dy * d.dx) / den;
  if (t > 1e-9 && u >= -1e-9 && u <= 1 + 1e-9) return t;
  return null;
}

/// 把点列首尾裁到两端节点轮廓上。
List<Offset> clipEnds(List<Offset> pts, Boundary? from, Boundary? to) {
  if (pts.length < 2) return pts;
  final out = [...pts];
  if (from != null) {
    // 跳过仍在起点轮廓内的中间点
    var k = 1;
    while (k < out.length - 1 && from.contains(out[k])) {
      k++;
    }
    final p = from.intersect(out[k]);
    out.replaceRange(0, k, [p]);
  }
  if (to != null) {
    var k = out.length - 2;
    while (k > 0 && to.contains(out[k])) {
      k--;
    }
    final p = to.intersect(out[k]);
    out.replaceRange(k + 1, out.length, [p]);
  }
  return out;
}

/// 折线裁到矩形外：从起点出发，第一次进入 rect 的位置截断（用于连到子图边框）。
List<Offset> cutAtRectEntry(List<Offset> pts, Rect r) {
  for (var i = 1; i < pts.length; i++) {
    if (r.contains(pts[i]) && !r.contains(pts[i - 1])) {
      final p = _segRectHit(pts[i - 1], pts[i], r);
      return [...pts.sublist(0, i), p];
    }
  }
  return pts;
}

List<Offset> cutAtRectExit(List<Offset> pts, Rect r) =>
    cutAtRectEntry(pts.reversed.toList(), r).reversed.toList();

Offset _segRectHit(Offset a, Offset b, Rect r) {
  // a 在外，b 在内：二分逼近
  var lo = a, hi = b;
  for (var i = 0; i < 30; i++) {
    final m = (lo + hi) / 2;
    if (r.contains(m)) {
      hi = m;
    } else {
      lo = m;
    }
  }
  return hi;
}

/// 末端往回缩 len。
List<Offset> shortenEnd(List<Offset> pts, double len) {
  if (pts.length < 2 || len <= 0) return pts;
  final out = [...pts];
  final a = out[out.length - 2], b = out.last;
  final d = (b - a).distance;
  if (d < 1e-6) return out;
  final k = math.min(len, d * 0.9) / d;
  out[out.length - 1] = b - (b - a) * k;
  return out;
}

List<Offset> shortenStart(List<Offset> pts, double len) => shortenEnd(pts.reversed.toList(), len).reversed.toList();

enum MarkerType { none, arrow, openArrow, circle, cross, triangle, triangleOpen, diamond, diamondOpen, halfArrowTop }

/// 箭头等端点标记，tip 为端点，dir 为指向端点的方向。
List<SceneItem> marker(MarkerType t, Offset tip, Offset dir, Color color, {double size = 1, Color? fill, double strokeWidth = 1.4}) {
  final n = dir.distance < 1e-6 ? const Offset(0, 1) : dir / dir.distance;
  final p = Offset(-n.dy, n.dx);
  switch (t) {
    case MarkerType.none:
      return const [];
    case MarkerType.arrow:
      final l = 9 * size, w = 4.2 * size;
      final base = tip - n * l;
      return [
        ShapeItem(PathData.polygon([tip, base + p * w, base - p * w]), fill: color, stroke: color, strokeWidth: 1),
      ];
    case MarkerType.openArrow:
      final l = 9 * size, w = 4.5 * size;
      final base = tip - n * l;
      return [
        ShapeItem(PathData.polyline([base + p * w, tip, base - p * w]), stroke: color, strokeWidth: strokeWidth),
      ];
    case MarkerType.halfArrowTop:
      final l = 9 * size, w = 4.5 * size;
      final base = tip - n * l;
      return [ShapeItem(PathData.polyline([base + p * w, tip]), stroke: color, strokeWidth: strokeWidth)];
    case MarkerType.circle:
      final r = 4 * size;
      return [ShapeItem(PathData.circle(tip - n * r, r), fill: fill ?? color, stroke: color, strokeWidth: 1.2)];
    case MarkerType.cross:
      final c = tip - n * 5 * size;
      final s = 4 * size;
      final a = (n + p) / math.sqrt2 * s, b = (n - p) / math.sqrt2 * s;
      return [
        ShapeItem(PathData.line(c - a, c + a), stroke: color, strokeWidth: 2),
        ShapeItem(PathData.line(c - b, c + b), stroke: color, strokeWidth: 2),
      ];
    case MarkerType.triangle:
    case MarkerType.triangleOpen:
      final l = 14 * size, w = 7 * size;
      final base = tip - n * l;
      return [
        ShapeItem(PathData.polygon([tip, base + p * w, base - p * w]),
            fill: t == MarkerType.triangle ? color : (fill ?? const Color(0xFFFFFFFF)), stroke: color, strokeWidth: strokeWidth),
      ];
    case MarkerType.diamond:
    case MarkerType.diamondOpen:
      final l = 16 * size, w = 6 * size;
      final mid = tip - n * (l / 2);
      return [
        ShapeItem(PathData.polygon([tip, mid + p * w, tip - n * l, mid - p * w]),
            fill: t == MarkerType.diamond ? color : (fill ?? const Color(0xFFFFFFFF)), stroke: color, strokeWidth: strokeWidth),
      ];
  }
}

/// 标记占用的长度：连线要缩回这么多，免得线头戳出箭头尖。
double markerInset(MarkerType t, {double size = 1}) => switch (t) {
      MarkerType.arrow => 8 * size,
      MarkerType.openArrow => 1,
      MarkerType.halfArrowTop => 1,
      MarkerType.circle => 8 * size,
      MarkerType.cross => 0,
      MarkerType.triangle || MarkerType.triangleOpen => 14 * size,
      MarkerType.diamond || MarkerType.diamondOpen => 16 * size,
      MarkerType.none => 0,
    };

/// 末段方向。
Offset endDir(List<Offset> pts) {
  for (var i = pts.length - 2; i >= 0; i--) {
    final d = pts.last - pts[i];
    if (d.distance > 0.5) return d;
  }
  return const Offset(0, 1);
}

Offset startDir(List<Offset> pts) => endDir(pts.reversed.toList());

/// 折线上按长度比例取点（0..1）。
Offset pointAlong(List<Offset> pts, double t) {
  if (pts.isEmpty) return Offset.zero;
  if (pts.length == 1) return pts.first;
  var total = 0.0;
  for (var i = 1; i < pts.length; i++) {
    total += (pts[i] - pts[i - 1]).distance;
  }
  var target = total * t;
  for (var i = 1; i < pts.length; i++) {
    final d = (pts[i] - pts[i - 1]).distance;
    if (target <= d && d > 0) return pts[i - 1] + (pts[i] - pts[i - 1]) * (target / d);
    target -= d;
  }
  return pts.last;
}
