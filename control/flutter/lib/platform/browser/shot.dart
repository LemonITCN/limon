/// 内置浏览器截图处理：按元素区域裁剪、长边缩到 1280、编码 JPEG（docs/browser.md 3.3 screenshot）。
/// 用纯 Dart 的 image 包，在后台 isolate 里做，各平台 WebView 给的 PNG / JPEG 都能处理。
library;

import 'dart:math' as math;
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import 'browser_logic.dart';

class ShotResult {
  final Uint8List jpeg;
  final int width;
  final int height;

  /// 截图像素 / 原图像素
  final double scale;

  /// 裁剪区域左上角（原图像素）
  final double offX;
  final double offY;

  /// 原图像素 / 页面 CSS 像素
  final double pxPerCss;

  const ShotResult(this.jpeg, this.width, this.height, this.scale, this.offX, this.offY, this.pxPerCss);
}

/// [cssRect]：只截这个元素（页面 CSS 像素，视口坐标）；[viewportCssWidth]：视口 CSS 宽度（换算比例用）。
/// [encode] 为 false 时只算比例不编码。
Future<ShotResult> processShot(Uint8List bytes, {Rect? cssRect, double viewportCssWidth = 0, bool encode = true}) =>
    compute(_process, (bytes, cssRect == null ? null : [cssRect.left, cssRect.top, cssRect.width, cssRect.height], viewportCssWidth, encode));

ShotResult _process((Uint8List, List<double>?, double, bool) a) {
  final (bytes, rect, vw, encode) = a;
  final full = img.decodeImage(bytes);
  if (full == null) throw StateError('截图格式不对');
  final pxPerCss = vw > 0 ? full.width / vw : 1.0;
  var x = 0, y = 0, w = full.width, h = full.height;
  if (rect != null) {
    x = (rect[0] * pxPerCss).round().clamp(0, full.width - 1);
    y = (rect[1] * pxPerCss).round().clamp(0, full.height - 1);
    w = math.max(1, (rect[2] * pxPerCss).round()).clamp(1, full.width - x);
    h = math.max(1, (rect[3] * pxPerCss).round()).clamp(1, full.height - y);
  }
  final (ow, oh, scale) = BrowserLogic.shotSize(w, h);
  if (!encode) return ShotResult(Uint8List(0), ow, oh, scale, x.toDouble(), y.toDouble(), pxPerCss);
  var part = (x == 0 && y == 0 && w == full.width && h == full.height) ? full : img.copyCrop(full, x: x, y: y, width: w, height: h);
  if (ow != part.width || oh != part.height) part = img.copyResize(part, width: ow, height: oh, interpolation: img.Interpolation.average);
  // 去掉透明通道（JPEG 不支持），透明处按白底
  if (part.numChannels == 4) {
    final bg = img.Image(width: part.width, height: part.height, numChannels: 3)..clear(img.ColorRgb8(255, 255, 255));
    part = img.compositeImage(bg, part);
  }
  final jpeg = img.encodeJpg(part, quality: 82);
  return ShotResult(jpeg, ow, oh, scale, x.toDouble(), y.toDouble(), pxPerCss);
}
