import 'package:markdown/markdown.dart' as md;

/// 公式与 HTML 的自定义语法，和旧渲染器 markdown-it-texmath（dollars + brackets）一致：
/// 行内 `$…$`、`\(…\)`，块级 `$$…$$`、`\[…\]`（行内出现的 `$$…$$` 也按块级样式显示）。

/// 生成的元素：
/// - `math`：属性 tex、display（'1' 表示块级样式）、open（'1' 表示还没闭合，流式时出现）
/// - `html`：属性 raw（一段行内 HTML 标签）
/// - `htmlblock`：属性 raw（一段 HTML 块）
const String kMathTag = 'math';
const String kHtmlTag = 'html';
const String kHtmlBlockTag = 'htmlblock';

/// 块级公式：`$$` 或 `\[` 开头的行，到 `$$` / `\]` 结尾的行为止。
class MathBlockSyntax extends md.BlockSyntax {
  const MathBlockSyntax();

  static final RegExp _open = RegExp(r'^ {0,3}(\$\$|\\\[)(.*)$');

  @override
  RegExp get pattern => _open;

  @override
  bool canParse(md.BlockParser parser) {
    final m = _open.firstMatch(parser.current.content);
    if (m == null) return false;
    // 「$$x$$ 后面还有字」这种是段落里的行内公式，不当块处理
    final closer = m.group(1) == r'$$' ? r'$$' : r'\]';
    final rest = m.group(2)!.trimRight();
    final at = rest.indexOf(closer);
    return at < 0 || at == rest.length - closer.length;
  }

  @override
  md.Node? parse(md.BlockParser parser) {
    final first = _open.firstMatch(parser.current.content)!;
    final opener = first.group(1)!;
    final closer = opener == r'$$' ? r'$$' : r'\]';
    var rest = first.group(2)!;
    parser.advance();

    // 单行：$$ x $$
    final trimmedRest = rest.trimRight();
    if (trimmedRest.endsWith(closer) && trimmedRest.length >= closer.length) {
      final tex = trimmedRest.substring(0, trimmedRest.length - closer.length);
      return _math(tex, open: false);
    }

    final lines = <String>[];
    if (rest.trim().isNotEmpty) lines.add(rest);
    var closed = false;
    while (!parser.isDone) {
      final line = parser.current.content;
      parser.advance();
      final t = line.trimRight();
      if (t.endsWith(closer)) {
        final head = t.substring(0, t.length - closer.length);
        if (head.trim().isNotEmpty) lines.add(head);
        closed = true;
        break;
      }
      lines.add(line);
    }
    return _math(lines.join('\n'), open: !closed);
  }

  md.Element _math(String tex, {required bool open}) {
    final e = md.Element.empty(kMathTag);
    e.attributes['tex'] = tex.trim();
    e.attributes['display'] = '1';
    e.attributes['block'] = '1';
    if (open) e.attributes['open'] = '1';
    return e;
  }
}

/// 行内 `$$…$$`（块级样式）。
class DisplayDollarSyntax extends md.InlineSyntax {
  DisplayDollarSyntax() : super(r'\$\$((?:\\.|[^$\\])+?)\$\$', startCharacter: 0x24);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(_inlineMath(match.group(1)!, display: true));
    return true;
  }
}

/// 行内 `$…$`：开头后、结尾前不能是空白，结尾 `$` 后不能紧跟数字（避免把「$5 和 $10」当公式）。
class InlineDollarSyntax extends md.InlineSyntax {
  InlineDollarSyntax()
    : super(r'\$(?![\s$])((?:\\.|[^$\\\n])+?)(?<!\s)\$(?!\d)', startCharacter: 0x24);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(_inlineMath(match.group(1)!, display: false));
    return true;
  }
}

/// 行内 `\(…\)` 与行内出现的 `\[…\]`。
class BracketMathSyntax extends md.InlineSyntax {
  BracketMathSyntax() : super(r'\\\(([^]+?)\\\)|\\\[([^]+?)\\\]', startCharacter: 0x5C);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    if (match.group(1) != null) {
      parser.addNode(_inlineMath(match.group(1)!, display: false));
    } else {
      parser.addNode(_inlineMath(match.group(2)!, display: true));
    }
    return true;
  }
}

md.Element _inlineMath(String tex, {required bool display}) {
  final e = md.Element.empty(kMathTag);
  e.attributes['tex'] = tex.trim();
  if (display) e.attributes['display'] = '1';
  return e;
}

/// 行内 HTML：保留成独立元素，渲染时 `<br>` 换行，其余标签不显示（标签之间的文字照常显示）。
class HtmlInlineSyntax extends md.InlineSyntax {
  HtmlInlineSyntax()
    : super(
        r'</?[A-Za-z][A-Za-z0-9-]*(?:\s+[A-Za-z_:][A-Za-z0-9_.:-]*(?:\s*=\s*(?:[^\s"' "'" r'=<>`]+|' "'" r"[^']*'" r'|"[^"]*"))?)*\s*/?>|<!--[^]*?-->',
        startCharacter: 0x3C,
      );

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final e = md.Element.empty(kHtmlTag);
    e.attributes['raw'] = match.group(0)!;
    parser.addNode(e);
    return true;
  }
}

/// HTML 块：markdown 包原本输出纯文本节点，这里包成独立元素，便于和普通文字区分。
class HtmlBlockSyntaxWrapper extends md.HtmlBlockSyntax {
  const HtmlBlockSyntaxWrapper();

  @override
  md.Node parse(md.BlockParser parser) {
    final node = super.parse(parser);
    final e = md.Element.empty(kHtmlBlockTag);
    e.attributes['raw'] = node.textContent;
    return e;
  }
}

/// 解析整段 Markdown。
List<md.Node> parseMarkdown(String text) {
  final doc = md.Document(
    extensionSet: md.ExtensionSet.none,
    encodeHtml: false,
    withDefaultBlockSyntaxes: true,
    withDefaultInlineSyntaxes: true,
    blockSyntaxes: const [
      MathBlockSyntax(),
      HtmlBlockSyntaxWrapper(),
      md.FencedCodeBlockSyntax(),
      md.TableSyntax(),
      md.UnorderedListWithCheckboxSyntax(),
      md.OrderedListWithCheckboxSyntax(),
      md.FootnoteDefSyntax(),
    ],
    inlineSyntaxes: [
      DisplayDollarSyntax(),
      InlineDollarSyntax(),
      BracketMathSyntax(),
      HtmlInlineSyntax(),
      md.StrikethroughSyntax(),
      md.AutolinkExtensionSyntax(),
    ],
  );
  return doc.parse(text);
}
