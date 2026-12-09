import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'context.dart';
import 'highlight.dart';
import 'selection.dart';

/// 块的外框：顶部一条（标题 + 按钮），下面内容。与旧渲染器 .block 一致。
class MdBlockFrame extends StatelessWidget {
  const MdBlockFrame({super.key, required this.ctx, required this.title, required this.actions, required this.body});

  final MdContext ctx;
  final String title;
  final List<Widget> actions;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final s = ctx.style;
    return Container(
      decoration: BoxDecoration(
        color: s.codeBackgroundColor,
        border: Border.all(color: s.lineColor),
        borderRadius: BorderRadius.circular(s.radius),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SelectionContainer.disabled(
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: s.lineColor))),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textScaler: TextScaler.noScaling,
                      style: s.body.copyWith(fontSize: 12, height: 1.5, color: s.secondaryTextColor),
                    ),
                  ),
                  for (var i = 0; i < actions.length; i++) ...[
                    if (i > 0) const SizedBox(width: 4),
                    actions[i],
                  ],
                ],
              ),
            ),
          ),
          body,
        ],
      ),
    );
  }
}

/// 块顶部的小按钮（「复制」「源码」「预览」）。
class MdMiniButton extends StatefulWidget {
  const MdMiniButton({super.key, required this.ctx, required this.label, required this.onTap});

  final MdContext ctx;
  final String label;
  final VoidCallback onTap;

  @override
  State<MdMiniButton> createState() => _MdMiniButtonState();
}

class _MdMiniButtonState extends State<MdMiniButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.ctx.style;
    return Semantics(
      button: true,
      label: widget.label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: _hover ? s.lineColor : null,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              widget.label,
              textScaler: TextScaler.noScaling,
              style: s.body.copyWith(fontSize: 12, height: 1.5, color: _hover ? s.textColor : s.secondaryTextColor),
            ),
          ),
        ),
      ),
    );
  }
}

void mdCopy(MdContext ctx, String text) {
  Clipboard.setData(ClipboardData(text: text));
  ctx.onCopy?.call(text);
}

/// 高亮后的代码正文：等宽、横向滚动、不折行。
class MdCodeBody extends StatelessWidget {
  const MdCodeBody({super.key, required this.ctx, required this.code, required this.lang, this.open = false});

  final MdContext ctx;
  final String code;
  final String lang;

  /// 代码块还没闭合（流式中）：只高亮已经写完的行，最后半行原样显示，避免每来几个字就整块重算。
  final bool open;

  @override
  Widget build(BuildContext context) {
    final s = ctx.style;
    final hl = CodeHighlighter.instance;
    TextSpan span;
    if (open) {
      final cut = code.lastIndexOf('\n');
      final done = cut < 0 ? '' : code.substring(0, cut + 1);
      final rest = cut < 0 ? code : code.substring(cut + 1);
      span = TextSpan(children: [
        if (done.isNotEmpty) hl.highlight(done, lang, s.codeTheme, auto: false),
        TextSpan(text: rest),
      ]);
    } else {
      span = hl.highlight(code, lang, s.codeTheme);
    }
    final style = s.body.merge(s.mono).copyWith(fontSize: s.codeFontSize, height: 1.5);
    return MdHScroll(
      padding: const EdgeInsets.all(12),
      child: Text.rich(
        TextSpan(style: style, children: [span]),
        softWrap: false,
        textScaler: TextScaler.noScaling,
      ),
    );
  }
}

/// 普通代码块：语言标签 + 复制。
class MdCodeBlock extends StatelessWidget {
  const MdCodeBlock({super.key, required this.ctx, required this.code, required this.lang, this.open = false});

  final MdContext ctx;
  final String code;
  final String lang;
  final bool open;

  @override
  Widget build(BuildContext context) {
    return MdBlockFrame(
      ctx: ctx,
      title: lang.isEmpty ? '代码' : lang,
      actions: [MdMiniButton(ctx: ctx, label: '复制', onTap: () => mdCopy(ctx, code))],
      body: MdCodeBody(ctx: ctx, code: code, lang: lang, open: open),
    );
  }
}

/// 图形块（mermaid、SVG）：默认显示图形，「源码」切换到源码，「复制」复制源码。
class MdGraphicBlock extends StatefulWidget {
  const MdGraphicBlock({
    super.key,
    required this.ctx,
    required this.title,
    required this.code,
    required this.sourceLang,
    required this.graphic,
    required this.builder,
    this.open = false,
  });

  final MdContext ctx;
  final String title;
  final String code;
  final String sourceLang;
  final LimonMarkdownGraphic graphic;
  final WidgetBuilder builder;

  /// 还没写完（流式中）：先显示源码。
  final bool open;

  @override
  State<MdGraphicBlock> createState() => _MdGraphicBlockState();
}

class _MdGraphicBlockState extends State<MdGraphicBlock> {
  bool _source = false;

  @override
  Widget build(BuildContext context) {
    final ctx = widget.ctx;
    final s = ctx.style;
    final showSource = _source || widget.open;
    Widget body;
    if (showSource) {
      body = MdCodeBody(ctx: ctx, code: widget.code, lang: widget.sourceLang, open: widget.open);
    } else {
      Widget g = Builder(builder: widget.builder);
      final onOpen = ctx.onOpenImage;
      if (onOpen != null) {
        g = MouseRegion(
          cursor: SystemMouseCursors.zoomIn,
          child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => onOpen(widget.graphic), child: g),
        );
      }
      body = Container(
        color: s.backgroundColor,
        padding: const EdgeInsets.all(12),
        alignment: Alignment.center,
        child: g,
      );
    }
    return MdBlockFrame(
      ctx: ctx,
      title: widget.title,
      actions: [
        if (!widget.open)
          MdMiniButton(ctx: ctx, label: _source ? '预览' : '源码', onTap: () => setState(() => _source = !_source)),
        MdMiniButton(ctx: ctx, label: '复制', onTap: () => mdCopy(ctx, widget.code)),
      ],
      body: body,
    );
  }
}

/// SVG：用 flutter_svg 画，画不出来时显示源码。宽度不超过可用宽度。
class MdSvg extends StatelessWidget {
  const MdSvg({super.key, required this.ctx, required this.code});

  final MdContext ctx;
  final String code;

  @override
  Widget build(BuildContext context) {
    final s = ctx.style;
    return LayoutBuilder(
      builder: (context, c) {
        final size = _svgSize(code);
        var w = size?.width ?? c.maxWidth;
        var h = size?.height;
        if (w > c.maxWidth) {
          if (h != null) h = h * c.maxWidth / w;
          w = c.maxWidth;
        }
        return SvgPicture.string(
          code,
          width: w,
          height: h,
          fit: BoxFit.contain,
          errorBuilder: (context, error, stack) => Text(
            'SVG 无法显示',
            textScaler: TextScaler.noScaling,
            style: s.body.copyWith(fontSize: 13, color: s.dangerColor),
          ),
        );
      },
    );
  }

  /// 从 width / height 或 viewBox 读出原始尺寸。
  static Size? _svgSize(String code) {
    final tag = RegExp(r'<svg\b[^>]*>', caseSensitive: false).firstMatch(code)?.group(0);
    if (tag == null) return null;
    double? attr(String name) {
      final m = RegExp('\\b$name\\s*=\\s*["\']\\s*([0-9.]+)(px)?\\s*["\']').firstMatch(tag);
      return m == null ? null : double.tryParse(m.group(1)!);
    }

    final w = attr('width'), h = attr('height');
    if (w != null && h != null) return Size(w, h);
    final vb = RegExp(r'''viewBox\s*=\s*["']\s*([-0-9.]+)[\s,]+([-0-9.]+)[\s,]+([0-9.]+)[\s,]+([0-9.]+)''').firstMatch(tag);
    if (vb != null) {
      final vw = double.tryParse(vb.group(3)!), vh = double.tryParse(vb.group(4)!);
      if (vw != null && vh != null && vw > 0) {
        if (w != null) return Size(w, w * vh / vw);
        return Size(vw, vh);
      }
    }
    return null;
  }
}

/// HTML 块：高亮源码 +「预览」（交给调用方打开）+「复制」。
class MdHtmlBlock extends StatelessWidget {
  const MdHtmlBlock({super.key, required this.ctx, required this.code, this.open = false});

  final MdContext ctx;
  final String code;
  final bool open;

  @override
  Widget build(BuildContext context) {
    return MdBlockFrame(
      ctx: ctx,
      title: 'HTML 预览',
      actions: [
        if (!open) MdMiniButton(ctx: ctx, label: '预览', onTap: () => ctx.onOpenHtml?.call(code)),
        MdMiniButton(ctx: ctx, label: '复制', onTap: () => mdCopy(ctx, code)),
      ],
      body: MdCodeBody(ctx: ctx, code: code, lang: 'html', open: open),
    );
  }
}
