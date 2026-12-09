// 节点形状：按文字尺寸算外框、生成绘制路径与求交轮廓。
import 'dart:math' as math;
import 'dart:ui' show Color, Offset, Rect, Size;

import 'geometry.dart';
import 'scene.dart';

enum NodeShape {
  rect,
  round,
  stadium,
  subroutine,
  cylinder,
  circle,
  doubleCircle,
  diamond,
  hexagon,
  parallelogram,
  parallelogramAlt,
  trapezoid,
  trapezoidAlt,
  flag,
  smallCircle,
  framedCircle,
  forkBar,
  document,
  note,
}

/// 由文字尺寸算节点外框。padX / padY 是文字到边的留白。
Size shapeSize(NodeShape s, Size text, double padX, double padY) {
  final w = text.width + padX * 2, h = text.height + padY * 2;
  switch (s) {
    case NodeShape.rect:
    case NodeShape.round:
    case NodeShape.note:
      return Size(w, h);
    case NodeShape.stadium:
      return Size(w + h * 0.35, h);
    case NodeShape.subroutine:
      return Size(w + 16, h);
    case NodeShape.cylinder:
      final rx = w / 2, ry = rx / (2.5 + w / 50);
      return Size(w, h + ry * 2);
    case NodeShape.circle:
      final d = math.max(text.width, text.height) + padY * 2 + 6;
      return Size(d, d);
    case NodeShape.doubleCircle:
      final d = math.max(text.width, text.height) + padY * 2 + 16;
      return Size(d, d);
    case NodeShape.diamond:
      // 菱形内切文字矩形：半宽 A、半高 B 满足 (tw/2)/A + (th/2)/B <= 1
      final tw = text.width + padX, th = text.height + padY;
      final a = tw / 2 + th * 0.7 + 4;
      final b = (th / 2) / (1 - (tw / 2) / a) + 2;
      return Size(a * 2, math.max(b * 2, h));
    case NodeShape.hexagon:
      return Size(w + h * 0.5, h);
    case NodeShape.parallelogram:
    case NodeShape.parallelogramAlt:
    case NodeShape.trapezoid:
    case NodeShape.trapezoidAlt:
      return Size(w + h * 0.6, h);
    case NodeShape.flag:
      return Size(w + h * 0.3, h);
    case NodeShape.smallCircle:
      return const Size(16, 16);
    case NodeShape.framedCircle:
      return const Size(18, 18);
    case NodeShape.forkBar:
      return const Size(70, 8);
    case NodeShape.document:
      return Size(w, h + 8);
  }
}

class ShapeOut {
  final List<SceneItem> items;
  final Boundary boundary;

  /// 文字可用的中心（圆柱等形状文字略下移）。
  final Offset textCenter;

  const ShapeOut(this.items, this.boundary, this.textCenter);
}

ShapeOut drawShape(NodeShape s, Rect r,
    {required Color fill, required Color stroke, double strokeWidth = 1.2, List<double>? dash}) {
  ShapeItem item(PathData p, {Color? f}) =>
      ShapeItem(p, fill: f ?? fill, stroke: stroke, strokeWidth: strokeWidth, dash: dash);
  final l = r.left, t = r.top, rt = r.right, b = r.bottom, w = r.width, h = r.height;
  switch (s) {
    case NodeShape.rect:
    case NodeShape.note:
      return ShapeOut([item(PathData.rect(r, radius: s == NodeShape.note ? 2 : 3))], Boundary.rect(r), r.center);
    case NodeShape.round:
      return ShapeOut([item(PathData.rect(r, radius: math.min(10, h / 2.6)))], Boundary.rect(r), r.center);
    case NodeShape.stadium:
      return ShapeOut([item(PathData.rect(r, radius: h / 2))], Boundary.rect(r), r.center);
    case NodeShape.subroutine:
      return ShapeOut([
        item(PathData.rect(r)),
        ShapeItem(PathData.line(Offset(l + 8, t), Offset(l + 8, b)), stroke: stroke, strokeWidth: strokeWidth),
        ShapeItem(PathData.line(Offset(rt - 8, t), Offset(rt - 8, b)), stroke: stroke, strokeWidth: strokeWidth),
      ], Boundary.rect(r), r.center);
    case NodeShape.cylinder:
      final rx = w / 2, ry = rx / (2.5 + w / 50);
      final body = PathData()
        ..moveTo(l, t + ry)
        ..arcTo(rx, ry, rt, t + ry, sweep: true)
        ..lineTo(rt, b - ry)
        ..arcTo(rx, ry, l, b - ry, sweep: true)
        ..close();
      final top = PathData()
        ..moveTo(l, t + ry)
        ..arcTo(rx, ry, rt, t + ry, sweep: false);
      return ShapeOut([
        item(body),
        ShapeItem(top, stroke: stroke, strokeWidth: strokeWidth),
      ], Boundary.rect(r), Offset(r.center.dx, r.center.dy + ry / 2));
    case NodeShape.circle:
      return ShapeOut([item(PathData.ellipse(r))], Boundary.ellipse(r), r.center);
    case NodeShape.doubleCircle:
      return ShapeOut([
        item(PathData.ellipse(r)),
        ShapeItem(PathData.ellipse(r.deflate(4)), stroke: stroke, strokeWidth: strokeWidth),
      ], Boundary.ellipse(r), r.center);
    case NodeShape.diamond:
      final pts = [Offset(r.center.dx, t), Offset(rt, r.center.dy), Offset(r.center.dx, b), Offset(l, r.center.dy)];
      return ShapeOut([item(PathData.polygon(pts))], Boundary.polygon(r, pts), r.center);
    case NodeShape.hexagon:
      final k = h / 4;
      final pts = [
        Offset(l + k, t), Offset(rt - k, t), Offset(rt, r.center.dy), Offset(rt - k, b), Offset(l + k, b), Offset(l, r.center.dy),
      ];
      return ShapeOut([item(PathData.polygon(pts))], Boundary.polygon(r, pts), r.center);
    case NodeShape.parallelogram:
    case NodeShape.parallelogramAlt:
      final k = h * 0.3;
      final pts = s == NodeShape.parallelogram
          ? [Offset(l + k, t), Offset(rt, t), Offset(rt - k, b), Offset(l, b)]
          : [Offset(l, t), Offset(rt - k, t), Offset(rt, b), Offset(l + k, b)];
      return ShapeOut([item(PathData.polygon(pts))], Boundary.polygon(r, pts), r.center);
    case NodeShape.trapezoid:
    case NodeShape.trapezoidAlt:
      final k = h * 0.3;
      final pts = s == NodeShape.trapezoid
          ? [Offset(l + k, t), Offset(rt - k, t), Offset(rt, b), Offset(l, b)]
          : [Offset(l, t), Offset(rt, t), Offset(rt - k, b), Offset(l + k, b)];
      return ShapeOut([item(PathData.polygon(pts))], Boundary.polygon(r, pts), r.center);
    case NodeShape.flag:
      final k = h * 0.3;
      final pts = [Offset(l, t), Offset(rt, t), Offset(rt, b), Offset(l, b), Offset(l + k, r.center.dy)];
      return ShapeOut([item(PathData.polygon(pts))], Boundary.polygon(r, pts), Offset(r.center.dx + k / 3, r.center.dy));
    case NodeShape.smallCircle:
      return ShapeOut([ShapeItem(PathData.ellipse(r), fill: stroke, stroke: stroke, strokeWidth: 1)],
          Boundary.ellipse(r), r.center);
    case NodeShape.framedCircle:
      return ShapeOut([
        ShapeItem(PathData.ellipse(r), fill: fill, stroke: stroke, strokeWidth: 1.5),
        ShapeItem(PathData.ellipse(r.deflate(4)), fill: stroke, stroke: stroke, strokeWidth: 1),
      ], Boundary.ellipse(r), r.center);
    case NodeShape.forkBar:
      return ShapeOut([ShapeItem(PathData.rect(r, radius: 2), fill: stroke, stroke: stroke, strokeWidth: 1)],
          Boundary.rect(r), r.center);
    case NodeShape.document:
      final wave = 8.0;
      final p = PathData()
        ..moveTo(l, t)
        ..lineTo(rt, t)
        ..lineTo(rt, b - wave)
        ..cubicTo(rt - w * 0.25, b - wave * 2.2, l + w * 0.4, b + wave * 0.8, l, b - wave)
        ..close();
      return ShapeOut([item(p)], Boundary.rect(r), Offset(r.center.dx, r.center.dy - wave / 2));
  }
}
