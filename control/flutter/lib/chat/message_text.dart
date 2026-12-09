/// 助手正文：packages/limon_markdown 渲染（代码高亮、表格、公式、SVG、流程图），接上链接、图片、复制、查看器、HTML 预览。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/rendering.dart';
import 'package:limon_markdown/limon_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../platform/browser/html_preview.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../ui/theme.dart';
import '../ui/widgets/inputs.dart' show monoFont;
import '../viewer/viewer.dart';
import 'diagram_block.dart';
import 'media.dart';

/// 用系统浏览器打开链接（只接受 http / https）
Future<void> openExternalLink(String url) async {
  final u = Uri.tryParse(url.trim());
  if (u == null || (u.scheme != 'http' && u.scheme != 'https')) return;
  await launchUrl(u, mode: LaunchMode.externalApplication);
}

/// HTML 代码块「预览」：整个窗口的只读网页页（lib/platform/browser/html_preview.dart）；
/// 没有 WebView 的平台写成临时文件用系统浏览器打开
Future<void> openHtmlPreview(BuildContext context, String code) async {
  if (HtmlPreviewPage.supported) return HtmlPreviewPage.open(context, code);
  final app = Scope.read<AppState>(context);
  try {
    final dir = await getTemporaryDirectory();
    final sub = Directory('${dir.path}/limon-html');
    await sub.create(recursive: true);
    final f = File('${sub.path}/preview-${DateTime.now().millisecondsSinceEpoch}.html');
    await f.writeAsString(code, flush: true);
    if (!await launchUrl(Uri.file(f.path), mode: LaunchMode.externalApplication)) app.showToast('没有可以打开网页的应用');
  } catch (e) {
    app.showToast('打开失败：$e');
  }
}

/// 按当前主题生成正文样式
LimonMarkdownStyle chatMarkdownStyle(BuildContext context, {double? fontSize, Color? color, double? lineHeight}) {
  final c = context.lc;
  final base = Theme.of(context).textTheme.bodyMedium;
  final fs = fontSize ?? c.body;
  final s = c.dark
      ? LimonMarkdownStyle.dark(fontSize: fs, fontFamily: base?.fontFamily, fontFamilyFallback: base?.fontFamilyFallback, monoFontFamily: monoFont, monoFontFamilyFallback: c.monoFallback)
      : LimonMarkdownStyle.light(fontSize: fs, fontFamily: base?.fontFamily, fontFamilyFallback: base?.fontFamilyFallback, monoFontFamily: monoFont, monoFontFamilyFallback: c.monoFallback);
  if (color == null && lineHeight == null) return s;
  return s.copyWith(textColor: color, lineHeight: lineHeight);
}

/// Markdown 正文（助手消息、思考过程、交互组件里的说明文字）。
class ChatMarkdown extends StatefulWidget {
  final String text;

  /// 流式中：容忍没写完的 Markdown，末尾显示闪烁光标
  final bool streaming;
  final double? fontSize;
  final Color? color;
  final double? lineHeight;

  /// 同一条消息里能在查看器里看的全部项（按出现顺序）；不给时只看点的这一项
  final List<ViewerItem> Function()? group;

  const ChatMarkdown(this.text, {super.key, this.streaming = false, this.fontSize, this.color, this.lineHeight, this.group});

  @override
  State<ChatMarkdown> createState() => _ChatMarkdownState();
}

class _ChatMarkdownState extends State<ChatMarkdown> {
  /// 最近一次按下的位置：点了图形时据此找到缩略图在屏幕上的位置，查看器从那里放大
  Offset? _down;

  void _open(LimonMarkdownGraphic g) {
    final down = _down;
    Rect? rect;
    if (down != null) rect = _graphicRectAt(context, down);
    Rect? src() => rect;
    final ViewerItem? tapped = switch (g.kind) {
      LimonGraphicKind.image => ViewerItem.image(g.url ?? '', alt: g.alt, source: src),
      LimonGraphicKind.svg => ViewerItem.svg(g.code ?? '', source: src),
      LimonGraphicKind.mermaid => parseDiagram(g.code ?? '').$1 == null ? null : ViewerItem.diagram(g.code ?? '', source: src),
    };
    if (tapped == null) return;
    final group = widget.group?.call() ?? const <ViewerItem>[];
    final i = group.indexWhere((x) => x.same(tapped));
    if (i < 0) {
      openViewer(context, [tapped], 0);
    } else {
      final list = [...group];
      list[i] = tapped;
      openViewer(context, list, i);
    }
  }

  Widget _image(String url, String alt) => MarkdownImage(url: url, alt: alt);

  @override
  Widget build(BuildContext context) {
    final app = Scope.read<AppState>(context);
    return Listener(
      onPointerDown: (e) => _down = e.position,
      child: LimonMarkdown(
        text: widget.text,
        streaming: widget.streaming,
        style: chatMarkdownStyle(context, fontSize: widget.fontSize, color: widget.color, lineHeight: widget.lineHeight),
        onTapLink: openExternalLink,
        imageBuilder: _image,
        mermaidBuilder: (code) => DiagramBlock(code),
        onOpenHtml: (code) => openHtmlPreview(context, code),
        onOpenImage: _open,
        onCopy: (_) => app.showToast('已复制'),
      ),
    );
  }
}

/// 点在图形上时，找到被点的那块图（最里层、够大的绘制对象）在屏幕上的位置
Rect? _graphicRectAt(BuildContext context, Offset global) {
  final result = HitTestResult();
  WidgetsBinding.instance.hitTestInView(result, global, View.of(context).viewId);
  for (final e in result.path) {
    final t = e.target;
    if (t is RenderBox && t.attached && t.hasSize && t.size.width >= 24 && t.size.height >= 24) {
      return MatrixUtils.transformRect(t.getTransformTo(null), Offset.zero & t.size);
    }
  }
  return null;
}

/// Markdown 里的图片：data: 地址直接解码，http(s) 走网络；宽高不超过 520。
class MarkdownImage extends StatelessWidget {
  final String url;
  final String alt;
  const MarkdownImage({super.key, required this.url, required this.alt});

  static final Map<String, Uint8List> _decoded = {};

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    Widget fail() => Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(color: c.bg2, border: Border.all(color: c.divider), borderRadius: BorderRadius.circular(10)),
          child: Text(alt.isEmpty ? '图片无法显示' : alt, style: TextStyle(fontSize: c.small + 1, color: c.text2)),
        );
    Widget img;
    if (url.startsWith('data:')) {
      var b = _decoded[url];
      if (b == null) {
        final d = decodeDataUrl(url);
        if (d == null) return fail();
        b = d.$2;
        if (_decoded.length > 64) _decoded.clear();
        _decoded[url] = b;
      }
      img = Image.memory(b, fit: BoxFit.contain, gaplessPlayback: true, errorBuilder: (_, _, _) => fail());
    } else if (url.startsWith('http://') || url.startsWith('https://')) {
      img = Image.network(url, fit: BoxFit.contain, errorBuilder: (_, _, _) => fail());
    } else {
      return fail();
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520, maxHeight: 520),
      child: ClipRRect(borderRadius: BorderRadius.circular(10), child: img),
    );
  }
}

/// 兼容第 1 阶段的接口：助手正文
class MessageText extends StatelessWidget {
  final String text;
  final bool streaming;
  final TextStyle? style;
  final List<ViewerItem> Function()? group;
  const MessageText(this.text, {super.key, this.streaming = false, this.style, this.group});

  @override
  Widget build(BuildContext context) =>
      ChatMarkdown(text, streaming: streaming, fontSize: style?.fontSize, color: style?.color, lineHeight: style?.height, group: group);
}

/// 单独的一组查看项：同一条消息里的 Markdown 图形 + 附件
List<ViewerItem> messageMedia(String text, List<ViewerItem> attachments) => [...markdownMedia(text), ...attachments];
