/// 查看器里的一项：附件图片、内存里的图片（data: 地址）、网络图片、SVG、流程图、视频附件。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../models/models.dart';

/// 对话里直接播放的视频大小上限（更大的视频显示为文件条，点了下载）
const videoInlineMax = 50 << 20;

enum ViewerKind { attachment, bytes, network, svg, diagram, video }

class ViewerItem {
  final ViewerKind kind;

  /// 顶部显示的名字
  final String name;

  /// 附件（图片、视频）
  final Attachment? att;

  /// 内存里的图片（data: 地址解出来的）
  final Uint8List? bytes;
  final String mime;

  /// 网络图片地址
  final String? url;

  /// SVG / mermaid 源码
  final String? code;

  /// 对话里对应的缩略图（打开、关闭时从它放大 / 缩回）；找不到时淡入淡出
  final Rect? Function()? source;

  const ViewerItem._(this.kind, {required this.name, this.att, this.bytes, this.mime = '', this.url, this.code, this.source});

  factory ViewerItem.attachment(Attachment a, {Rect? Function()? source}) =>
      ViewerItem._(a.isVideo ? ViewerKind.video : ViewerKind.attachment, name: a.name.isEmpty ? (a.isVideo ? '视频' : '图片') : a.name, att: a, mime: a.mime, source: source);

  factory ViewerItem.svg(String code, {Rect? Function()? source}) => ViewerItem._(ViewerKind.svg, name: 'SVG 图片', code: code, mime: 'image/svg+xml', source: source);

  factory ViewerItem.diagram(String code, {Rect? Function()? source}) => ViewerItem._(ViewerKind.diagram, name: '流程图', code: code, source: source);

  /// Markdown 里的图片地址：data: 解成字节，http(s) 走网络；别的地址不能看，返回 null
  static ViewerItem? image(String url, {String alt = '', Rect? Function()? source}) {
    final name = alt.isEmpty ? '图片' : alt;
    final d = decodeDataUrl(url);
    if (d != null) return ViewerItem._(ViewerKind.bytes, name: name, bytes: d.$2, mime: d.$1, url: url, source: source);
    if (url.startsWith('http://') || url.startsWith('https://')) return ViewerItem._(ViewerKind.network, name: name, url: url, source: source);
    return null;
  }

  ViewerItem withSource(Rect? Function()? s) => ViewerItem._(kind, name: name, att: att, bytes: bytes, mime: mime, url: url, code: code, source: s);

  /// 同一项（打开时按它找起始位置）
  bool same(ViewerItem o) => o.kind == kind && o.att?.id == att?.id && o.url == url && o.code == code;

  bool get zoomable => kind != ViewerKind.video;
}

/// `data:image/png;base64,...` → (mime, 字节)；不是 data: 地址或解不开时 null
(String, Uint8List)? decodeDataUrl(String url) {
  if (!url.startsWith('data:')) return null;
  final comma = url.indexOf(',');
  if (comma < 0) return null;
  final head = url.substring(5, comma);
  final parts = head.split(';');
  final mime = parts.first.isEmpty ? 'application/octet-stream' : parts.first;
  final body = url.substring(comma + 1);
  try {
    if (parts.contains('base64')) return (mime, base64Decode(body.replaceAll(RegExp(r'\s'), '')));
    return (mime, Uint8List.fromList(utf8.encode(Uri.decodeComponent(body))));
  } catch (_) {
    return null;
  }
}

/// 一个控件在屏幕上的位置（打开查看器的起点）
Rect? globalRectOf(BuildContext? context) {
  if (context == null || !context.mounted) return null;
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}
