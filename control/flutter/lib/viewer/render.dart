/// SVG、流程图转高清 PNG（查看器保存用）与原始尺寸。
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:limon_diagram/limon_diagram.dart';

/// 矢量图存 PNG：长边至少 2048，最多 8192
double _hiResScale(Size s) {
  final long = math.max(s.width, s.height);
  if (long <= 0) return 1;
  return math.min(math.max(1, 2048 / long), 8192 / long);
}

/// SVG 的原始尺寸（解析失败返回 null）
Future<Size?> svgSize(String code) async {
  try {
    final info = await vg.loadPicture(SvgStringLoader(code), null);
    final s = info.size;
    info.picture.dispose();
    return s.isEmpty ? null : s;
  } catch (_) {
    return null;
  }
}

/// SVG 转 PNG，透明底按 [background] 填充
Future<Uint8List> svgToPng(String code, Color background) async {
  final info = await vg.loadPicture(SvgStringLoader(code), null);
  try {
    var size = info.size;
    if (size.isEmpty) size = const Size(800, 600);
    final k = _hiResScale(size);
    final w = math.max(1, (size.width * k).round()), h = math.max(1, (size.height * k).round());
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    canvas.drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = background);
    canvas.scale(w / size.width, h / size.height);
    canvas.drawPicture(info.picture);
    final pic = rec.endRecording();
    final img = await pic.toImage(w, h);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    pic.dispose();
    return data!.buffer.asUint8List();
  } finally {
    info.picture.dispose();
  }
}

/// 流程图转 PNG（带主题背景色）
Future<Uint8List> diagramToPng(String code, DiagramTheme theme) async {
  final d = Diagram.parse(code);
  final size = d.layout(theme).size;
  return d.toPng(theme, pixelRatio: _hiResScale(size));
}
