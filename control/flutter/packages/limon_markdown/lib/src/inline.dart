import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:markdown/markdown.dart' as md;

import 'context.dart';
import 'cursor.dart';
import 'selection.dart';
import 'syntax.dart';

/// 一段行内内容（段落、标题、表格单元格、列表项文字）。
///
/// 用 Text.rich 画，放在 SelectionArea 里可以跨段落选择复制。
/// 行内代码的圆角底色由背后的 CustomPaint 按文字排版结果画出。
class MdInlineText extends StatefulWidget {
  const MdInlineText({
    super.key,
    required this.nodes,
    required this.style,
    required this.ctx,
    this.cursor = false,
    this.textAlign = TextAlign.start,
  });

  final List<md.Node> nodes;
  final TextStyle style;
  final MdContext ctx;
  final bool cursor;
  final TextAlign textAlign;

  @override
  State<MdInlineText> createState() => _MdInlineTextState();
}

class _MdInlineTextState extends State<MdInlineText> {
  final List<GestureRecognizer> _recognizers = [];
  final GlobalKey _textKey = GlobalKey();

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _disposeRecognizers();
    final b = InlineSpanBuilder(widget.ctx, _recognizers);
    final spans = b.build(widget.nodes, widget.style);
    if (widget.cursor) {
      spans.add(cursorSpan(widget.ctx.style, widget.style.fontSize ?? widget.ctx.style.fontSize));
    }
    final text = Text.rich(
      TextSpan(children: spans, style: widget.style),
      key: _textKey,
      textAlign: widget.textAlign,
      textScaler: TextScaler.noScaling,
    );
    if (b.codeRanges.isEmpty) return MdSelectionUnit(child: text);
    return MdSelectionUnit(
      child: CustomPaint(
        painter: _CodeBgPainter(_textKey, b.codeRanges, widget.ctx.style.codeBackgroundColor),
        child: text,
      ),
    );
  }
}

/// 把行内节点转成 InlineSpan，同时记下行内代码的位置（按 UTF-16 偏移，WidgetSpan 记 1）。
class InlineSpanBuilder {
  InlineSpanBuilder(this.ctx, this.recognizers);

  static const double _codePad = 4;

  final MdContext ctx;
  final List<GestureRecognizer> recognizers;
  final List<TextRange> codeRanges = [];
  int _offset = 0;
  String _lastChar = '';

  List<InlineSpan> build(List<md.Node> nodes, TextStyle style, {GestureRecognizer? link}) {
    final out = <InlineSpan>[];
    for (var i = 0; i < nodes.length; i++) {
      final n = nodes[i];
      if (n is md.Text) {
        final next = i + 1 < nodes.length ? _firstChar(nodes[i + 1]) : '';
        final t = _softBreaks(n.text, next);
        if (t.isEmpty) continue;
        out.add(TextSpan(text: t, style: style, recognizer: link, mouseCursor: link != null ? SystemMouseCursors.click : null));
        _advance(t);
      } else if (n is md.Element) {
        _element(n, style, link, out);
      }
    }
    return out;
  }

  void _advance(String t) {
    _offset += t.length;
    if (t.isNotEmpty) _lastChar = t[t.length - 1];
  }

  void _widget(InlineSpan s, List<InlineSpan> out) {
    out.add(s);
    _offset += 1;
    _lastChar = '￼';
  }

  void _element(md.Element e, TextStyle style, GestureRecognizer? link, List<InlineSpan> out) {
    final s = ctx.style;
    switch (e.tag) {
      case 'strong':
        out.addAll(build(e.children ?? const [], style.copyWith(fontWeight: FontWeight.w600), link: link));
      case 'em':
        out.addAll(build(e.children ?? const [], style.copyWith(fontStyle: FontStyle.italic), link: link));
      case 'del':
        out.addAll(build(e.children ?? const [], style.copyWith(decoration: TextDecoration.lineThrough, decorationColor: style.color), link: link));
      case 'code':
        final text = e.textContent;
        final fs = (style.fontSize ?? s.fontSize) * 0.88;
        // 两侧各留一点空隙给圆角底色（占位符不会被选中复制）
        _widget(const WidgetSpan(child: SizedBox(width: _codePad)), out);
        final start = _offset;
        out.add(TextSpan(
          text: text,
          style: style.merge(s.mono).copyWith(fontSize: fs, height: (style.height ?? s.lineHeight) / 0.88),
          recognizer: link,
        ));
        _advance(text);
        codeRanges.add(TextRange(start: start, end: _offset));
        _widget(const WidgetSpan(child: SizedBox(width: _codePad)), out);
      case 'a':
        final href = e.attributes['href'] ?? '';
        if ((e.attributes['class'] ?? '') == 'footnote-backref') return;
        final r = TapGestureRecognizer()..onTap = () => ctx.onTapLink?.call(href);
        recognizers.add(r);
        out.addAll(build(e.children ?? const [], style.copyWith(color: s.linkColor), link: r));
      case 'br':
        out.add(TextSpan(text: '\n', style: style));
        _advance('\n');
      case 'img':
        final url = e.attributes['src'] ?? '';
        final alt = e.attributes['alt'] ?? e.textContent;
        _widget(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: MdImage(url: url, alt: alt, ctx: ctx, inline: true),
          ),
          out,
        );
      case kMathTag:
        final tex = e.attributes['tex'] ?? '';
        final display = e.attributes['display'] == '1';
        _widget(
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: MdMath(tex: tex, display: display, ctx: ctx, fontSize: style.fontSize ?? s.fontSize, color: style.color),
          ),
          out,
        );
      case kHtmlTag:
        final raw = (e.attributes['raw'] ?? '').toLowerCase();
        if (RegExp(r'^<br\s*/?>$').hasMatch(raw)) {
          out.add(TextSpan(text: '\n', style: style));
          _advance('\n');
        }
      case 'sup':
        if ((e.attributes['class'] ?? '') == 'footnote-ref') {
          final label = e.textContent;
          _widget(
            WidgetSpan(
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              child: Transform.translate(
                offset: Offset(0, -(style.fontSize ?? s.fontSize) * 0.35),
                child: Text(label, textScaler: TextScaler.noScaling, style: style.copyWith(fontSize: (style.fontSize ?? s.fontSize) * 0.75, color: s.linkColor, height: 1)),
              ),
            ),
            out,
          );
        } else {
          out.addAll(build(e.children ?? const [], style.copyWith(fontSize: (style.fontSize ?? s.fontSize) * 0.8), link: link));
        }
      case 'input':
        // 任务列表的勾选框在列表里单独画
        return;
      default:
        out.addAll(build(e.children ?? const [], style, link: link));
    }
  }

  /// 软换行：两边都是中日韩文字时去掉，否则换成空格（与浏览器显示一致）。
  String _softBreaks(String t, String next) {
    if (!t.contains('\n')) return t;
    final b = StringBuffer();
    for (var i = 0; i < t.length; i++) {
      final c = t[i];
      if (c != '\n') {
        b.write(c);
        continue;
      }
      final prev = i > 0 ? t[i - 1] : _lastChar;
      var j = i + 1;
      while (j < t.length && (t[j] == ' ' || t[j] == '\t')) {
        j++;
      }
      final after = j < t.length ? t[j] : next;
      if (!(_isCjk(prev) && _isCjk(after))) b.write(' ');
      i = j - 1;
    }
    return b.toString();
  }

  static String _firstChar(md.Node n) {
    final t = n.textContent;
    return t.isEmpty ? '' : t[0];
  }

  static bool _isCjk(String c) {
    if (c.isEmpty) return false;
    final u = c.codeUnitAt(0);
    return (u >= 0x2E80 && u <= 0x9FFF) || (u >= 0xF900 && u <= 0xFAFF) || (u >= 0xFF00 && u <= 0xFFEF) || (u >= 0xAC00 && u <= 0xD7AF);
  }
}

class _CodeBgPainter extends CustomPainter {
  _CodeBgPainter(this.textKey, this.ranges, this.color);

  final GlobalKey textKey;
  final List<TextRange> ranges;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final ro = _paragraphOf(textKey.currentContext?.findRenderObject());
    if (ro == null || !ro.hasSize) return;
    // 段落相对本控件的偏移（Text 在选择容器里时外面会多一层）
    final self = textKey.currentContext?.findAncestorRenderObjectOfType<RenderCustomPaint>();
    final origin = self == null ? Offset.zero : MatrixUtils.transformPoint(ro.getTransformTo(self), Offset.zero);
    final paint = Paint()..color = color;
    for (final r in ranges) {
      final boxes = ro.getBoxesForSelection(TextSelection(baseOffset: r.start, extentOffset: r.end));
      for (final b in boxes) {
        final rect = Rect.fromLTRB(b.left - 4, b.top - 1, b.right + 4, b.bottom + 1).shift(origin);
        canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(5)), paint);
      }
    }
  }

  static RenderParagraph? _paragraphOf(RenderObject? ro) {
    if (ro == null) return null;
    if (ro is RenderParagraph) return ro;
    RenderParagraph? found;
    ro.visitChildren((c) => found ??= _paragraphOf(c));
    return found;
  }

  @override
  bool shouldRepaint(_CodeBgPainter old) => old.color != color || !_sameRanges(old.ranges, ranges);

  static bool _sameRanges(List<TextRange> a, List<TextRange> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// 公式：解析失败显示原文。行内公式与文字基线对齐。
class MdMath extends StatelessWidget {
  const MdMath({super.key, required this.tex, required this.display, required this.ctx, required this.fontSize, this.color});

  final String tex;
  final bool display;
  final MdContext ctx;
  final double fontSize;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final s = ctx.style;
    return Math.tex(
      tex,
      mathStyle: display ? MathStyle.display : MathStyle.text,
      textStyle: TextStyle(fontSize: fontSize * 1.21, color: color ?? s.textColor),
      textScaleFactor: 1,
      onErrorFallback: (err) => Text(
        display ? tex : '\$$tex\$',
        textScaler: TextScaler.noScaling,
        style: s.body.merge(s.mono).copyWith(fontSize: fontSize * 0.88, color: s.secondaryTextColor, height: 1.4),
      ),
    );
  }
}

/// 图片：交给调用方的 imageBuilder 画；点击交给调用方打开查看器。
class MdImage extends StatelessWidget {
  const MdImage({super.key, required this.url, required this.alt, required this.ctx, this.inline = false});

  final String url;
  final String alt;
  final MdContext ctx;
  final bool inline;

  @override
  Widget build(BuildContext context) {
    final s = ctx.style;
    Widget child;
    final builder = ctx.imageBuilder;
    if (builder != null) {
      child = builder(url, alt);
    } else {
      child = Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: s.secondaryBackgroundColor,
          border: Border.all(color: s.lineColor),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.image, size: 16, color: s.secondaryTextColor),
            if (alt.isNotEmpty) ...[
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  alt,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textScaler: TextScaler.noScaling,
                  style: s.body.copyWith(fontSize: 13, color: s.secondaryTextColor, height: 1.3),
                ),
              ),
            ],
          ],
        ),
      );
    }
    final open = ctx.onOpenImage;
    if (open == null) return child;
    return MouseRegion(
      cursor: SystemMouseCursors.zoomIn,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => open(LimonMarkdownGraphic.image(url, alt: alt)),
        child: child,
      ),
    );
  }
}
