// 绘制清单：布局阶段产出与平台无关的图元，Canvas 与 SVG 两种输出共用。
import 'dart:math' as math;
import 'dart:ui' show Color, Offset, Rect, Size;

/// 路径命令（坐标均为绝对坐标）。
sealed class PathCmd {
  const PathCmd();
}

class MoveTo extends PathCmd {
  final double x, y;
  const MoveTo(this.x, this.y);
}

class LineTo extends PathCmd {
  final double x, y;
  const LineTo(this.x, this.y);
}

class CubicTo extends PathCmd {
  final double x1, y1, x2, y2, x, y;
  const CubicTo(this.x1, this.y1, this.x2, this.y2, this.x, this.y);
}

class ArcTo extends PathCmd {
  final double rx, ry, rotation, x, y;
  final bool largeArc, sweep;
  const ArcTo(this.rx, this.ry, this.x, this.y,
      {this.rotation = 0, this.largeArc = false, this.sweep = true});
}

class ClosePath extends PathCmd {
  const ClosePath();
}

/// 可变的路径构建器。
class PathData {
  final List<PathCmd> cmds = [];

  PathData();

  PathData moveTo(double x, double y) => this..cmds.add(MoveTo(x, y));
  PathData lineTo(double x, double y) => this..cmds.add(LineTo(x, y));
  PathData cubicTo(double x1, double y1, double x2, double y2, double x, double y) =>
      this..cmds.add(CubicTo(x1, y1, x2, y2, x, y));
  PathData arcTo(double rx, double ry, double x, double y,
          {bool largeArc = false, bool sweep = true, double rotation = 0}) =>
      this..cmds.add(ArcTo(rx, ry, x, y, largeArc: largeArc, sweep: sweep, rotation: rotation));
  PathData close() => this..cmds.add(const ClosePath());

  static PathData rect(Rect r, {double radius = 0}) {
    final p = PathData();
    if (radius <= 0) {
      p.moveTo(r.left, r.top).lineTo(r.right, r.top).lineTo(r.right, r.bottom).lineTo(r.left, r.bottom).close();
      return p;
    }
    final rr = math.min(radius, math.min(r.width, r.height) / 2);
    p
      ..moveTo(r.left + rr, r.top)
      ..lineTo(r.right - rr, r.top)
      ..arcTo(rr, rr, r.right, r.top + rr)
      ..lineTo(r.right, r.bottom - rr)
      ..arcTo(rr, rr, r.right - rr, r.bottom)
      ..lineTo(r.left + rr, r.bottom)
      ..arcTo(rr, rr, r.left, r.bottom - rr)
      ..lineTo(r.left, r.top + rr)
      ..arcTo(rr, rr, r.left + rr, r.top)
      ..close();
    return p;
  }

  static PathData ellipse(Rect r) {
    final rx = r.width / 2, ry = r.height / 2;
    return PathData()
      ..moveTo(r.left, r.center.dy)
      ..arcTo(rx, ry, r.right, r.center.dy)
      ..arcTo(rx, ry, r.left, r.center.dy)
      ..close();
  }

  static PathData circle(Offset c, double r) => ellipse(Rect.fromCircle(center: c, radius: r));

  static PathData polygon(List<Offset> pts) {
    final p = PathData();
    for (var i = 0; i < pts.length; i++) {
      i == 0 ? p.moveTo(pts[i].dx, pts[i].dy) : p.lineTo(pts[i].dx, pts[i].dy);
    }
    return p..close();
  }

  static PathData polyline(List<Offset> pts) {
    final p = PathData();
    for (var i = 0; i < pts.length; i++) {
      i == 0 ? p.moveTo(pts[i].dx, pts[i].dy) : p.lineTo(pts[i].dx, pts[i].dy);
    }
    return p;
  }

  static PathData line(Offset a, Offset b) => PathData()..moveTo(a.dx, a.dy)..lineTo(b.dx, b.dy);

  /// d3 curveBasis 同款平滑曲线（过首尾点）。
  static PathData basis(List<Offset> pts) {
    final p = PathData();
    if (pts.isEmpty) return p;
    if (pts.length < 3) return polyline(pts);
    var x0 = double.nan, y0 = double.nan, x1 = double.nan, y1 = double.nan;
    var state = 0;
    void bez(double x, double y) {
      p.cubicTo((2 * x0 + x1) / 3, (2 * y0 + y1) / 3, (x0 + 2 * x1) / 3, (y0 + 2 * y1) / 3,
          (x0 + 4 * x1 + x) / 6, (y0 + 4 * y1 + y) / 6);
    }

    for (final pt in pts) {
      final x = pt.dx, y = pt.dy;
      switch (state) {
        case 0:
          state = 1;
          p.moveTo(x, y);
        case 1:
          state = 2;
        case 2:
          state = 3;
          p.lineTo((5 * x0 + x1) / 6, (5 * y0 + y1) / 6);
          bez(x, y);
        default:
          bez(x, y);
      }
      x0 = x1;
      x1 = x;
      y0 = y1;
      y1 = y;
    }
    if (state == 3) bez(x1, y1);
    p.lineTo(x1, y1);
    return p;
  }

  /// 圆角折线：拐点处用二次近似圆角。
  static PathData rounded(List<Offset> pts, {double radius = 8}) {
    final p = PathData();
    if (pts.isEmpty) return p;
    p.moveTo(pts.first.dx, pts.first.dy);
    for (var i = 1; i < pts.length - 1; i++) {
      final a = pts[i - 1], b = pts[i], c = pts[i + 1];
      final d1 = (b - a).distance, d2 = (c - b).distance;
      final r = math.min(radius, math.min(d1, d2) / 2);
      if (r < 0.5) {
        p.lineTo(b.dx, b.dy);
        continue;
      }
      final p1 = b - (b - a) / d1 * r;
      final p2 = b + (c - b) / d2 * r;
      p.lineTo(p1.dx, p1.dy);
      // 二次曲线转三次
      p.cubicTo(p1.dx + (b.dx - p1.dx) * 2 / 3, p1.dy + (b.dy - p1.dy) * 2 / 3,
          p2.dx + (b.dx - p2.dx) * 2 / 3, p2.dy + (b.dy - p2.dy) * 2 / 3, p2.dx, p2.dy);
    }
    if (pts.length > 1) p.lineTo(pts.last.dx, pts.last.dy);
    return p;
  }

  PathData translated(double dx, double dy) {
    final p = PathData();
    for (final c in cmds) {
      p.cmds.add(switch (c) {
        MoveTo() => MoveTo(c.x + dx, c.y + dy),
        LineTo() => LineTo(c.x + dx, c.y + dy),
        CubicTo() => CubicTo(c.x1 + dx, c.y1 + dy, c.x2 + dx, c.y2 + dy, c.x + dx, c.y + dy),
        ArcTo() => ArcTo(c.rx, c.ry, c.x + dx, c.y + dy,
            rotation: c.rotation, largeArc: c.largeArc, sweep: c.sweep),
        ClosePath() => c,
      });
    }
    return p;
  }

  String toSvg() {
    final b = StringBuffer();
    String n(double v) => fmtNum(v);
    for (final c in cmds) {
      switch (c) {
        case MoveTo():
          b.write('M${n(c.x)} ${n(c.y)}');
        case LineTo():
          b.write('L${n(c.x)} ${n(c.y)}');
        case CubicTo():
          b.write('C${n(c.x1)} ${n(c.y1)} ${n(c.x2)} ${n(c.y2)} ${n(c.x)} ${n(c.y)}');
        case ArcTo():
          b.write('A${n(c.rx)} ${n(c.ry)} ${n(c.rotation)} ${c.largeArc ? 1 : 0} ${c.sweep ? 1 : 0} ${n(c.x)} ${n(c.y)}');
        case ClosePath():
          b.write('Z');
      }
    }
    return b.toString();
  }
}

String fmtNum(double v) {
  if (v.isNaN || v.isInfinite) return '0';
  final r = (v * 100).roundToDouble() / 100;
  if (r == r.truncateToDouble()) return r.toInt().toString();
  return r.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '');
}

/// 图元基类。
sealed class SceneItem {
  const SceneItem();
  SceneItem translated(double dx, double dy);
}

class ShapeItem extends SceneItem {
  final PathData path;
  final Color? fill;
  final Color? stroke;
  final double strokeWidth;
  final List<double>? dash;

  const ShapeItem(this.path, {this.fill, this.stroke, this.strokeWidth = 1, this.dash});

  @override
  ShapeItem translated(double dx, double dy) =>
      ShapeItem(path.translated(dx, dy), fill: fill, stroke: stroke, strokeWidth: strokeWidth, dash: dash);
}

enum TextAlignH { left, center, right }

enum TextAnchorV { top, middle, bottom }

/// 文字图元：已经折好行，渲染时逐行绘制。
class TextItem extends SceneItem {
  final List<String> lines;
  final double x, y;
  final TextAlignH align;
  final TextAnchorV anchor;
  final double fontSize;
  final bool bold;
  final bool italic;
  final bool underline;
  final Color color;
  final double lineHeight;

  const TextItem({
    required this.lines,
    required this.x,
    required this.y,
    required this.fontSize,
    required this.color,
    required this.lineHeight,
    this.align = TextAlignH.center,
    this.anchor = TextAnchorV.middle,
    this.bold = false,
    this.italic = false,
    this.underline = false,
  });

  double get blockHeight => lines.length * lineHeight;

  double get top => switch (anchor) {
        TextAnchorV.top => y,
        TextAnchorV.middle => y - blockHeight / 2,
        TextAnchorV.bottom => y - blockHeight,
      };

  @override
  TextItem translated(double dx, double dy) => TextItem(
        lines: lines,
        x: x + dx,
        y: y + dy,
        fontSize: fontSize,
        color: color,
        lineHeight: lineHeight,
        align: align,
        anchor: anchor,
        bold: bold,
        italic: italic,
        underline: underline,
      );
}

/// 布局结果：图元 + 尺寸。
class Scene {
  final List<SceneItem> items;
  final Size size;
  final Color background;

  const Scene(this.items, this.size, this.background);
}

/// 计算一组图元的大致包围盒（文字宽度需外部给出时用 TextItem 估计）。
Rect pathBounds(PathData p) {
  var minX = double.infinity, minY = double.infinity, maxX = -double.infinity, maxY = -double.infinity;
  void add(double x, double y) {
    minX = math.min(minX, x);
    minY = math.min(minY, y);
    maxX = math.max(maxX, x);
    maxY = math.max(maxY, y);
  }

  double lx = 0, ly = 0;
  for (final c in p.cmds) {
    switch (c) {
      case MoveTo():
        add(c.x, c.y);
        lx = c.x;
        ly = c.y;
      case LineTo():
        add(c.x, c.y);
        lx = c.x;
        ly = c.y;
      case CubicTo():
        add(c.x1, c.y1);
        add(c.x2, c.y2);
        add(c.x, c.y);
        lx = c.x;
        ly = c.y;
      case ArcTo():
        // 圆弧：把起止点的外接椭圆范围计入（保守）
        final cx = (lx + c.x) / 2, cy = (ly + c.y) / 2;
        add(cx - c.rx, cy - c.ry);
        add(cx + c.rx, cy + c.ry);
        add(c.x, c.y);
        lx = c.x;
        ly = c.y;
      case ClosePath():
        break;
    }
  }
  if (minX == double.infinity) return Rect.zero;
  return Rect.fromLTRB(minX, minY, maxX, maxY);
}
