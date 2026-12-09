import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:markdown/markdown.dart' as md;

import 'code_block.dart';
import 'context.dart';
import 'cursor.dart';
import 'inline.dart';
import 'selection.dart';
import 'syntax.dart';

/// 一个块级控件和它上下的外边距（相邻块取两者较大值，模仿 CSS 外边距合并）。
class MdBlock {
  const MdBlock(this.widget, this.top, this.bottom, {this.kind = ''});

  final Widget widget;
  final double top;
  final double bottom;

  /// 调试 / 测试用：块的种类（p、h2、ul、table、code、math、mermaid、svg、html…）。
  final String kind;
}

/// 把若干块按外边距排成一列。[trimEdges] 为真时去掉第一块的上边距和最后一块的下边距。
Widget stackBlocks(List<MdBlock> blocks, {bool trimEdges = true}) {
  if (blocks.isEmpty) return const SizedBox.shrink();
  if (blocks.length == 1 && trimEdges) return blocks.first.widget;
  final children = <Widget>[];
  for (var i = 0; i < blocks.length; i++) {
    if (i > 0) {
      final gap = math.max(blocks[i - 1].bottom, blocks[i].top);
      if (gap > 0) children.add(SizedBox(height: gap));
    }
    children.add(blocks[i].widget);
  }
  return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: children);
}

/// Markdown AST → 块级控件。
class MdBuilder {
  MdBuilder(this.ctx, {this.cursor = false, this.openFence = false});

  final MdContext ctx;

  /// 在最后一段文字末尾放闪烁光标。
  final bool cursor;

  /// 最后一个代码块还没闭合（流式中）。
  final bool openFence;

  md.Node? _cursorHost;
  bool _cursorPlaced = false;
  md.Element? _lastPre;

  double get _em => ctx.style.fontSize;

  /// 引用块里的文字用次文字色。
  int _quoteDepth = 0;
  TextStyle get _body => _quoteDepth > 0 ? ctx.style.body.copyWith(color: ctx.style.secondaryTextColor) : ctx.style.body;

  List<MdBlock> build(List<md.Node> nodes) {
    if (cursor) _cursorHost = _findCursorHost(nodes);
    if (openFence) _lastPre = _findLastPre(nodes);
    final blocks = _blocks(nodes, 0);
    if (cursor && !_cursorPlaced) {
      final s = ctx.style;
      blocks.add(MdBlock(
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: BlinkCursor(color: s.cursorColor, height: s.fontSize * 1.1),
          ),
        ),
        4,
        0,
        kind: 'cursor',
      ));
    }
    return blocks;
  }

  // 光标放在哪个节点里：最后一个块往里找到能放文字的段落 / 标题 / 列表项。
  md.Node? _findCursorHost(List<md.Node> nodes) {
    if (nodes.isEmpty) return null;
    final last = nodes.last;
    if (last is! md.Element) return null;
    switch (last.tag) {
      case 'p':
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        return last;
      case 'blockquote':
      case 'ul':
      case 'ol':
        return _findCursorHost(last.children ?? const []);
      case 'li':
        final ch = last.children ?? const [];
        if (ch.any(_isBlockElement)) return _findCursorHost(ch);
        return last;
      default:
        return null;
    }
  }

  md.Element? _findLastPre(List<md.Node> nodes) {
    for (var i = nodes.length - 1; i >= 0; i--) {
      final n = nodes[i];
      if (n is md.Element) {
        if (n.tag == 'pre') return n;
        final inner = _findLastPre(n.children ?? const []);
        if (inner != null) return inner;
        return null;
      }
    }
    return null;
  }

  static const _blockTags = {
    'p', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'ul', 'ol', 'blockquote', 'pre', 'hr', 'table', 'section', kHtmlBlockTag,
  };

  static bool _isBlockElement(md.Node n) =>
      n is md.Element && (_blockTags.contains(n.tag) || (n.tag == kMathTag && n.attributes['block'] == '1'));

  bool _takeCursor(md.Node n) {
    if (identical(n, _cursorHost) && !_cursorPlaced) {
      _cursorPlaced = true;
      return true;
    }
    return false;
  }

  List<MdBlock> _blocks(List<md.Node> nodes, int listDepth) {
    final out = <MdBlock>[];
    final inline = <md.Node>[];

    void flushInline() {
      if (inline.isEmpty) return;
      // 松散文字（列表项里没有 p 的文字等）当一个段落
      final nodesCopy = List<md.Node>.of(inline);
      inline.clear();
      if (nodesCopy.every((n) => n is md.Text && n.text.trim().isEmpty)) return;
      out.add(MdBlock(
        MdInlineText(nodes: nodesCopy, style: _body, ctx: ctx),
        0,
        0,
        kind: 'text',
      ));
    }

    for (final n in nodes) {
      if (n is md.Element && _isBlockElement(n)) {
        flushInline();
        final b = _block(n, listDepth);
        if (b != null) out.add(b);
      } else {
        inline.add(n);
      }
    }
    flushInline();
    return out;
  }

  MdBlock? _block(md.Element e, int listDepth) {
    final s = ctx.style;
    final em = _em;
    switch (e.tag) {
      case 'p':
        return _paragraph(e);
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        final level = int.parse(e.tag.substring(1));
        const scales = [1.4, 1.25, 1.1, 1.0, 0.95, 0.9];
        final fs = em * scales[level - 1];
        final style = _body.copyWith(fontSize: fs, height: 1.35, fontWeight: FontWeight.w600);
        return MdBlock(
          MdInlineText(nodes: e.children ?? const [], style: style, ctx: ctx, cursor: _takeCursor(e)),
          fs * 1.1,
          fs * 0.5,
          kind: e.tag,
        );
      case 'hr':
        return MdBlock(Container(height: 1, color: s.lineColor), em * 1.2, em * 1.2, kind: 'hr');
      case 'blockquote':
        _quoteDepth++;
        final inner = _blocks(e.children ?? const [], listDepth);
        _quoteDepth--;
        return MdBlock(
          Container(
            decoration: BoxDecoration(border: Border(left: BorderSide(color: s.lineColor, width: 3))),
            padding: EdgeInsets.symmetric(horizontal: em * 0.9),
            child: stackBlocks(inner),
          ),
          em * 0.6,
          em * 0.6,
          kind: 'blockquote',
        );
      case 'ul':
      case 'ol':
        return MdBlock(_list(e, listDepth), em * 0.5, em * 0.5, kind: e.tag);
      case 'pre':
        return _pre(e);
      case 'table':
        return MdBlock(_MdTable(ctx: ctx, table: e, builder: this), em * 0.7, em * 0.7, kind: 'table');
      case kMathTag:
        final tex = e.attributes['tex'] ?? '';
        if (e.attributes['open'] == '1') {
          return MdBlock(
            Text(
              '\$\$\n$tex',
              textScaler: TextScaler.noScaling,
              style: s.body.merge(s.mono).copyWith(fontSize: s.codeFontSize, color: s.secondaryTextColor, height: 1.5),
            ),
            em * 0.6,
            em * 0.6,
            kind: 'math',
          );
        }
        return MdBlock(_displayMath(tex), em * 0.6, em * 0.6, kind: 'math');
      case kHtmlBlockTag:
        final text = _stripHtml(e.attributes['raw'] ?? '');
        if (text.isEmpty) return null;
        return MdBlock(
          MdInlineText(nodes: [md.Text(text)], style: _body, ctx: ctx),
          em * 0.6,
          em * 0.6,
          kind: 'htmlblock',
        );
      case 'section':
        // 脚注
        final list = (e.children ?? const []).whereType<md.Element>().where((c) => c.tag == 'ol').toList();
        if (list.isEmpty) return null;
        final small = ctx.style.copyWith(fontSize: em * 0.9, textColor: s.secondaryTextColor);
        final sub = MdBuilder(MdContext(small)
          ..onTapLink = ctx.onTapLink
          ..imageBuilder = ctx.imageBuilder
          ..onOpenImage = ctx.onOpenImage
          ..onCopy = ctx.onCopy);
        return MdBlock(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(height: 1, color: s.lineColor),
              SizedBox(height: em * 0.6),
              sub._list(list.first, 0),
            ],
          ),
          em * 1.2,
          0,
          kind: 'footnotes',
        );
    }
    return null;
  }

  MdBlock _paragraph(md.Element e) {
    final em = _em;
    final ch = e.children ?? const [];
    final meaningful = ch.where((n) => !(n is md.Text && n.text.trim().isEmpty)).toList();
    // 只有图片的段落：图片按块显示
    if (meaningful.isNotEmpty && meaningful.every((n) => n is md.Element && n.tag == 'img')) {
      final imgs = meaningful.cast<md.Element>();
      final cur = _takeCursor(e);
      return MdBlock(
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.end,
          children: [
            for (final img in imgs)
              MdImage(url: img.attributes['src'] ?? '', alt: img.attributes['alt'] ?? img.textContent, ctx: ctx),
            if (cur) BlinkCursor(color: ctx.style.cursorColor, height: em * 1.1),
          ],
        ),
        em * 0.6,
        em * 0.6,
        kind: 'image',
      );
    }
    // 只有一个块级公式的段落
    if (meaningful.length == 1 &&
        meaningful.first is md.Element &&
        (meaningful.first as md.Element).tag == kMathTag &&
        (meaningful.first as md.Element).attributes['display'] == '1' &&
        !identical(e, _cursorHost)) {
      return MdBlock(_displayMath((meaningful.first as md.Element).attributes['tex'] ?? ''), em * 0.6, em * 0.6, kind: 'math');
    }
    return MdBlock(
      MdInlineText(nodes: ch, style: _body, ctx: ctx, cursor: _takeCursor(e)),
      em * 0.6,
      em * 0.6,
      kind: 'p',
    );
  }

  Widget _displayMath(String tex) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Center(
        child: MdHScroll(
          child: MdMath(tex: tex, display: true, ctx: ctx, fontSize: _em),
        ),
      ),
    );
  }

  Widget _list(md.Element list, int depth) {
    final s = ctx.style;
    final em = _em;
    final ordered = list.tag == 'ol';
    var n = int.tryParse(list.attributes['start'] ?? '') ?? 1;
    final items = (list.children ?? const []).whereType<md.Element>().where((c) => c.tag == 'li').toList();
    final rows = <MdBlock>[];
    for (final li in items) {
      final children = List<md.Node>.of(li.children ?? const []);
      // 任务列表的勾选框
      bool? checked;
      md.Element? box = _takeCheckbox(children);
      if (box != null) checked = box.attributes['checked'] != null;

      final hasBlocks = children.any(_isBlockElement);
      List<MdBlock> inner;
      if (!hasBlocks) {
        inner = [
          MdBlock(MdInlineText(nodes: children, style: _body, ctx: ctx, cursor: _takeCursor(li)), 0, 0, kind: 'text'),
        ];
      } else {
        inner = _blocks(children, depth + 1).map((b) {
          // 列表项里的段落外边距是 .2em
          if (b.kind == 'p' || b.kind == 'text') return MdBlock(b.widget, em * 0.2, em * 0.2, kind: b.kind);
          return b;
        }).toList();
      }

      Widget marker;
      final markerStyle = _body;
      if (checked != null) {
        marker = Padding(
          padding: EdgeInsets.only(top: (em * s.lineHeight - em) / 2),
          child: Icon(
            checked ? LucideIcons.squareCheck : LucideIcons.square,
            size: em,
            color: checked ? s.linkColor : s.secondaryTextColor,
          ),
        );
      } else if (ordered) {
        marker = Text('$n.', textScaler: TextScaler.noScaling, style: markerStyle, textAlign: TextAlign.right);
      } else {
        const bullets = ['•', '◦', '▪'];
        marker = Text(bullets[depth % 3], textScaler: TextScaler.noScaling, style: markerStyle, textAlign: TextAlign.center);
      }
      n++;

      final markerWidth = ordered ? math.max(em * 1.5, em * 0.62 * '$n.'.length + em * 0.4) : em * 1.5;
      rows.add(MdBlock(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectionContainer.disabled(
              child: SizedBox(
                width: markerWidth,
                child: Padding(
                  padding: EdgeInsetsDirectional.only(end: ordered || checked != null ? em * 0.4 : 0),
                  child: Align(alignment: ordered ? AlignmentDirectional.topEnd : Alignment.topCenter, child: marker),
                ),
              ),
            ),
            Expanded(child: stackBlocks(inner)),
          ],
        ),
        em * 0.2,
        em * 0.2,
        kind: 'li',
      ));
    }
    return stackBlocks(rows);
  }

  md.Element? _takeCheckbox(List<md.Node> children) {
    if (children.isEmpty) return null;
    final first = children.first;
    if (first is md.Element && first.tag == 'input') {
      children.removeAt(0);
      return first;
    }
    if (first is md.Element && first.tag == 'p') {
      final pc = first.children;
      if (pc != null && pc.isNotEmpty && pc.first is md.Element && (pc.first as md.Element).tag == 'input') {
        return pc.removeAt(0) as md.Element;
      }
    }
    return null;
  }

  MdBlock _pre(md.Element pre) {
    final em = _em;
    final codeEl = (pre.children ?? const []).whereType<md.Element>().firstOrNull;
    var code = codeEl?.textContent ?? pre.textContent;
    if (code.endsWith('\n')) code = code.substring(0, code.length - 1);
    final cls = codeEl?.attributes['class'] ?? '';
    final lang = cls.startsWith('language-') ? cls.substring(9).trim().split(RegExp(r'\s+')).first.toLowerCase() : '';
    final open = identical(pre, _lastPre);
    Widget w;
    var kind = 'code';
    if (lang == 'mermaid' && ctx.mermaidBuilder != null) {
      final builder = ctx.mermaidBuilder!;
      kind = 'mermaid';
      w = MdGraphicBlock(
        ctx: ctx,
        title: '流程图',
        code: code,
        sourceLang: 'plaintext',
        graphic: LimonMarkdownGraphic.mermaid(code),
        builder: (_) => builder(code),
        open: open,
      );
    } else if (lang == 'svg' || (lang == 'xml' && code.trimLeft().startsWith('<svg'))) {
      kind = 'svg';
      w = MdGraphicBlock(
        ctx: ctx,
        title: 'SVG',
        code: code,
        sourceLang: 'xml',
        graphic: LimonMarkdownGraphic.svg(code),
        builder: (_) => MdSvg(ctx: ctx, code: code),
        open: open,
      );
    } else if (lang == 'html' && ctx.onOpenHtml != null) {
      kind = 'html';
      w = MdHtmlBlock(ctx: ctx, code: code, open: open);
    } else {
      w = MdCodeBlock(ctx: ctx, code: code, lang: lang, open: open);
    }
    return MdBlock(w, em * 0.7, em * 0.7, kind: kind);
  }

  static String _stripHtml(String raw) {
    var t = raw.replaceAll(RegExp(r'<!--[^]*?-->'), '');
    t = t.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n');
    t = t.replaceAll(RegExp(r'</(p|div|li|tr|h[1-6])>', caseSensitive: false), '\n');
    t = t.replaceAll(RegExp(r'<[^>]+>'), '');
    t = t
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&amp;', '&');
    return t.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).join('\n');
  }
}

/// 表格：列按内容宽度，单元格最宽不超过一个上限（长文字折行），总宽超出时横向滚动。
class _MdTable extends StatelessWidget {
  const _MdTable({required this.ctx, required this.table, required this.builder});

  final MdContext ctx;
  final md.Element table;
  final MdBuilder builder;

  @override
  Widget build(BuildContext context) {
    final s = ctx.style;
    final rows = <md.Element>[];
    final headerRows = <md.Element>{};
    for (final part in (table.children ?? const []).whereType<md.Element>()) {
      for (final tr in (part.children ?? const []).whereType<md.Element>()) {
        if (tr.tag != 'tr') continue;
        rows.add(tr);
        if (part.tag == 'thead') headerRows.add(tr);
      }
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    final cols = rows.map((r) => (r.children ?? const []).whereType<md.Element>().length).reduce(math.max);
    if (cols == 0) return const SizedBox.shrink();

    return LayoutBuilder(builder: (context, c) {
      final cap = math.max(160.0, math.min(360.0, c.maxWidth * 0.7));
      var bodyIndex = 0;
      final tableRows = <TableRow>[];
      for (final tr in rows) {
        final isHead = headerRows.contains(tr);
        final cells = (tr.children ?? const []).whereType<md.Element>().toList();
        Color? bg;
        if (isHead) {
          bg = s.secondaryBackgroundColor;
        } else {
          if (bodyIndex.isOdd) bg = s.zebraColor;
          bodyIndex++;
        }
        tableRows.add(TableRow(
          decoration: bg == null ? null : BoxDecoration(color: bg),
          children: [
            for (var i = 0; i < cols; i++)
              _cell(i < cells.length ? cells[i] : null, isHead, cap),
          ],
        ));
      }
      return MdHScroll(
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          defaultVerticalAlignment: TableCellVerticalAlignment.top,
          border: TableBorder.all(color: s.lineColor, width: 1),
          children: tableRows,
        ),
      );
    });
  }

  Widget _cell(md.Element? cell, bool head, double cap) {
    final s = ctx.style;
    final align = switch (cell?.attributes['align']) {
      'center' => TextAlign.center,
      'right' => TextAlign.right,
      _ => TextAlign.left,
    };
    final style = head ? s.body.copyWith(fontWeight: FontWeight.w600) : s.body;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: cap),
        child: MdInlineText(nodes: cell?.children ?? const [], style: style, ctx: ctx, textAlign: align),
      ),
    );
  }
}
