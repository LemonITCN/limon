import 'package:flutter/widgets.dart';

import 'builder.dart';
import 'chunker.dart';
import 'selection.dart';
import 'context.dart';
import 'style.dart';
import 'syntax.dart';

/// 助手消息正文：Markdown → Flutter 控件。
///
/// 放进 SelectionArea 里可以跨段落选择复制；代码块顶部的按钮不参与选择。
/// [streaming] 为真时容忍没写完的 Markdown，并在末尾显示闪烁光标。
class LimonMarkdown extends StatefulWidget {
  const LimonMarkdown({
    super.key,
    required this.text,
    required this.style,
    this.streaming = false,
    this.onTapLink,
    this.imageBuilder,
    this.mermaidBuilder,
    this.onOpenHtml,
    this.onOpenImage,
    this.onCopy,
  });

  final String text;
  final bool streaming;
  final LimonMarkdownStyle style;

  /// 点击链接。
  final ValueChanged<String>? onTapLink;

  /// 画图片（Markdown 里的 `![alt](url)`）。不给时显示图片图标 + 替代文字。
  final LimonImageBuilder? imageBuilder;

  /// 画 mermaid 流程图。不给时 mermaid 代码块按普通代码块显示。
  final LimonMermaidBuilder? mermaidBuilder;

  /// HTML 代码块的「预览」。不给时 html 代码块按普通代码块显示。
  final ValueChanged<String>? onOpenHtml;

  /// 点击图片、SVG、流程图，打开全屏查看器。
  final ValueChanged<LimonMarkdownGraphic>? onOpenImage;

  /// 复制了代码 / 源码之后调用（内容已写入剪贴板），由调用方提示「已复制」。
  final ValueChanged<String>? onCopy;

  @override
  State<LimonMarkdown> createState() => _LimonMarkdownState();
}

class _LimonMarkdownState extends State<LimonMarkdown> {
  late final MdContext _ctx = MdContext(widget.style);
  int _shape = 0;

  /// 段原文（含状态标记）→ 构建好的块。只保留本次用到的段。
  Map<String, List<MdBlock>> _cache = {};

  void _syncCtx() {
    _ctx
      ..style = widget.style
      ..onTapLink = widget.onTapLink
      ..imageBuilder = widget.imageBuilder
      ..mermaidBuilder = widget.mermaidBuilder
      ..onOpenHtml = widget.onOpenHtml
      ..onOpenImage = widget.onOpenImage
      ..onCopy = widget.onCopy;
    final shape = _ctx.shapeKey;
    if (shape != _shape) {
      _shape = shape;
      _cache = {};
    }
  }

  @override
  Widget build(BuildContext context) {
    _syncCtx();
    final blocks = buildMarkdownBlocks(_ctx, widget.text, streaming: widget.streaming, cache: _cache);
    _cache = blocks.cache;
    return MdSelectionRoot(child: stackBlocks(blocks.blocks));
  }
}

/// 构建结果：块列表与新的缓存。
class MdBuildResult {
  MdBuildResult(this.blocks, this.cache);
  final List<MdBlock> blocks;
  final Map<String, List<MdBlock>> cache;
}

/// 把正文切段、逐段解析构建；[cache] 里有的段直接复用。
MdBuildResult buildMarkdownBlocks(
  MdContext ctx,
  String text, {
  bool streaming = false,
  Map<String, List<MdBlock>>? cache,
}) {
  final src = streaming ? tidyStreamingTail(text) : text;
  final chunks = splitChunks(src);
  final next = <String, List<MdBlock>>{};
  final all = <MdBlock>[];
  for (var i = 0; i < chunks.length; i++) {
    final c = chunks[i];
    final last = i == chunks.length - 1;
    final cursor = streaming && last;
    final open = streaming && last && c.openFence;
    final key = '$i${cursor ? 'c' : '-'}${open ? 'o' : '-'}${c.text}';
    var blocks = cache?[key] ?? next[key];
    if (blocks == null) {
      final nodes = parseMarkdown(c.text);
      blocks = MdBuilder(ctx, cursor: cursor, openFence: open).build(nodes);
      // 每段的块套上稳定的键，后面的段变化时前面的控件原样保留
      blocks = [
        for (var j = 0; j < blocks.length; j++)
          MdBlock(KeyedSubtree(key: ValueKey('$i:$j'), child: blocks[j].widget), blocks[j].top, blocks[j].bottom, kind: blocks[j].kind),
      ];
    }
    next[key] = blocks;
    all.addAll(blocks);
  }
  if (streaming && chunks.isEmpty) {
    all.addAll(MdBuilder(ctx, cursor: true).build(const []));
  }
  return MdBuildResult(all, next);
}
