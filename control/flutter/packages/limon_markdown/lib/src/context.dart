import 'package:flutter/widgets.dart';

import 'style.dart';

/// 图形块的种类。
enum LimonGraphicKind { image, svg, mermaid }

/// 点击图形（图片、SVG、流程图）时交给调用方的内容，用于打开全屏查看器。
@immutable
class LimonMarkdownGraphic {
  const LimonMarkdownGraphic.image(String this.url, {this.alt = ''}) : kind = LimonGraphicKind.image, code = null;
  const LimonMarkdownGraphic.svg(String this.code) : kind = LimonGraphicKind.svg, url = null, alt = 'SVG';
  const LimonMarkdownGraphic.mermaid(String this.code) : kind = LimonGraphicKind.mermaid, url = null, alt = '流程图';

  final LimonGraphicKind kind;

  /// 图片地址（kind 为 image 时）。
  final String? url;

  /// 图片的替代文字。
  final String alt;

  /// SVG 源码或 mermaid 源码。
  final String? code;

  @override
  bool operator ==(Object other) =>
      other is LimonMarkdownGraphic && other.kind == kind && other.url == url && other.alt == alt && other.code == code;

  @override
  int get hashCode => Object.hash(kind, url, alt, code);

  @override
  String toString() => 'LimonMarkdownGraphic($kind, ${url ?? code})';
}

typedef LimonImageBuilder = Widget Function(String url, String alt);
typedef LimonMermaidBuilder = Widget Function(String code);

/// 渲染时用到的样式与回调。缓存的控件拿着同一个对象，回调变化时只改字段、不用重建控件。
class MdContext {
  MdContext(this.style);

  LimonMarkdownStyle style;
  ValueChanged<String>? onTapLink;
  LimonImageBuilder? imageBuilder;
  LimonMermaidBuilder? mermaidBuilder;
  ValueChanged<String>? onOpenHtml;
  ValueChanged<LimonMarkdownGraphic>? onOpenImage;
  ValueChanged<String>? onCopy;

  /// 影响控件结构的部分（有没有这些钩子）变了要清缓存。
  int get shapeKey => Object.hash(
    style,
    imageBuilder != null,
    mermaidBuilder != null,
    onOpenHtml != null,
    onOpenImage != null,
  );
}
