// 文字测量与折行：用 Flutter TextPainter 测量，CJK 逐字可断，拉丁文按词断。
import 'dart:math' as math;

import 'package:flutter/painting.dart';

import 'scene.dart';

class TextMeasurer {
  final TextStyle base;
  final Map<String, double> _widthCache = {};
  final Map<String, double> _lineHeightCache = {};

  TextMeasurer(this.base);

  TextStyle styleFor(double size, {bool bold = false, bool italic = false, Color? color}) => base.copyWith(
        fontSize: size,
        fontWeight: bold ? FontWeight.w600 : (base.fontWeight ?? FontWeight.w400),
        fontStyle: italic ? FontStyle.italic : FontStyle.normal,
        color: color,
        height: 1.0,
        decoration: TextDecoration.none,
        letterSpacing: 0,
      );

  double width(String s, double size, {bool bold = false, bool italic = false}) {
    if (s.isEmpty) return 0;
    final key = '$size|${bold ? 1 : 0}${italic ? 1 : 0}|$s';
    final hit = _widthCache[key];
    if (hit != null) return hit;
    final tp = TextPainter(
      text: TextSpan(text: s, style: styleFor(size, bold: bold, italic: italic)),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final w = tp.width;
    tp.dispose();
    if (_widthCache.length > 20000) _widthCache.clear();
    _widthCache[key] = w;
    return w;
  }

  /// 行高：字号 * 1.0 的排版高度再留一点行距。
  double lineHeight(double size, {bool bold = false}) {
    final key = '$size|$bold';
    final hit = _lineHeightCache[key];
    if (hit != null) return hit;
    final tp = TextPainter(
      text: TextSpan(text: 'Ag汉', style: styleFor(size, bold: bold)),
      textDirection: TextDirection.ltr,
    )..layout();
    final h = math.max(tp.height, size) * 1.25;
    tp.dispose();
    _lineHeightCache[key] = h;
    return h;
  }

  /// 折行：先按显式换行拆段，再按 maxWidth 贪心折行。maxWidth <= 0 表示不折。
  List<String> wrap(String text, double size, double maxWidth, {bool bold = false, bool italic = false}) {
    final out = <String>[];
    for (final para in text.split('\n')) {
      if (maxWidth <= 0 || width(para, size, bold: bold, italic: italic) <= maxWidth) {
        out.add(para);
        continue;
      }
      final tokens = _tokens(para);
      var line = StringBuffer();
      var lineW = 0.0;
      for (final t in tokens) {
        final tw = width(t, size, bold: bold, italic: italic);
        if (lineW + tw > maxWidth && line.isNotEmpty) {
          out.add(line.toString().trimRight());
          line = StringBuffer();
          lineW = 0;
          if (t.trim().isEmpty) continue;
        }
        if (tw > maxWidth && t.length > 1 && !_isCjk(t.codeUnitAt(0))) {
          // 超长单词：逐字符硬断
          for (final ch in t.split('')) {
            final cw = width(ch, size, bold: bold, italic: italic);
            if (lineW + cw > maxWidth && line.isNotEmpty) {
              out.add(line.toString());
              line = StringBuffer();
              lineW = 0;
            }
            line.write(ch);
            lineW += cw;
          }
          continue;
        }
        line.write(t);
        lineW += tw;
      }
      if (line.isNotEmpty) out.add(line.toString().trimRight());
    }
    return out;
  }

  /// 拆分为可断开的片段：CJK 单字成片（行首禁则标点粘到前一片），拉丁词带尾随空格。
  static List<String> _tokens(String s) {
    final out = <String>[];
    final buf = StringBuffer();
    final runes = s.runes.toList();
    for (var i = 0; i < runes.length; i++) {
      final r = runes[i];
      final ch = String.fromCharCode(r);
      if (_isCjk(r)) {
        if (buf.isNotEmpty) {
          out.add(buf.toString());
          buf.clear();
        }
        if (_noLineStart(r) && out.isNotEmpty) {
          out[out.length - 1] = out.last + ch;
        } else {
          out.add(ch);
        }
      } else if (r == 0x20) {
        buf.write(ch);
        out.add(buf.toString());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    if (buf.isNotEmpty) out.add(buf.toString());
    return out;
  }

  static bool _isCjk(int r) =>
      (r >= 0x2E80 && r <= 0x9FFF) || (r >= 0xAC00 && r <= 0xD7AF) || (r >= 0xF900 && r <= 0xFAFF) ||
      (r >= 0xFF00 && r <= 0xFFEF) || (r >= 0x3000 && r <= 0x303F) || (r >= 0x20000 && r <= 0x2FFFF);

  static bool _noLineStart(int r) => '，。、；：？！）》」』】,.;:?!)'.runes.contains(r);
}

/// 一块排好版的文字。
class TextBlock {
  final List<String> lines;
  final double fontSize;
  final bool bold;
  final bool italic;
  final double lineHeight;
  final double width;

  const TextBlock(this.lines, this.fontSize, this.bold, this.italic, this.lineHeight, this.width);

  double get height => lines.isEmpty ? 0 : lines.length * lineHeight;
  Size get size => Size(width, height);
  bool get isEmpty => lines.isEmpty || (lines.length == 1 && lines.first.isEmpty);

  TextItem at(double x, double y, Color color,
          {TextAlignH align = TextAlignH.center, TextAnchorV anchor = TextAnchorV.middle, bool underline = false}) =>
      TextItem(
        lines: lines,
        x: x,
        y: y,
        fontSize: fontSize,
        color: color,
        lineHeight: lineHeight,
        align: align,
        anchor: anchor,
        bold: bold,
        italic: italic,
        underline: underline,
      );
}

extension TextMeasurerBlock on TextMeasurer {
  TextBlock block(String text, double size, {double maxWidth = 0, bool bold = false, bool italic = false}) {
    if (text.isEmpty) return TextBlock(const [], size, bold, italic, lineHeight(size, bold: bold), 0);
    final lines = wrap(text, size, maxWidth, bold: bold, italic: italic);
    var w = 0.0;
    for (final l in lines) {
      w = math.max(w, width(l, size, bold: bold, italic: italic));
    }
    return TextBlock(lines, size, bold, italic, lineHeight(size, bold: bold), w);
  }
}

/// 把 mermaid 标签里的 HTML / 实体 / Markdown 记号降级为纯文字。
String cleanLabel(String s, {bool markdown = false}) {
  var t = s;
  t = t.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n');
  // Font Awesome 图标写法 fa:fa-car 直接去掉
  t = t.replaceAll(RegExp(r'\bfa[bsrkl]?:fa-[a-z0-9\-]+\s*'), '');
  t = t.replaceAll(RegExp(r'</?(b|i|u|em|strong|span|small|sub|sup|code|font|p|div)\b[^>]*>', caseSensitive: false), '');
  t = t.replaceAllMapped(RegExp(r'#(\d+);'), (m) => String.fromCharCode(int.parse(m[1]!)));
  t = t.replaceAllMapped(RegExp(r'#([a-zA-Z]+);'), (m) => _entities[m[1]!.toLowerCase()] ?? m[0]!);
  t = t.replaceAllMapped(RegExp(r'&(#?)([a-zA-Z0-9]+);'), (m) {
    if (m[1] == '#') {
      final v = m[2]!;
      final code = v.startsWith('x') || v.startsWith('X') ? int.tryParse(v.substring(1), radix: 16) : int.tryParse(v);
      return code == null ? m[0]! : String.fromCharCode(code);
    }
    return _entities[m[2]!.toLowerCase()] ?? m[0]!;
  });
  if (markdown) {
    t = t.replaceAllMapped(RegExp(r'\*\*(.+?)\*\*|__(.+?)__'), (m) => m[1] ?? m[2] ?? '');
    t = t.replaceAllMapped(RegExp(r'\*(.+?)\*|_(.+?)_'), (m) => m[1] ?? m[2] ?? '');
    // Markdown 字符串里的单个换行视为空格，空行才是换行
    t = t.split(RegExp(r'\n[ \t]*\n')).map((p) => p.replaceAll(RegExp(r'\s*\n\s*'), ' ')).join('\n');
  }
  return t.trim();
}

const _entities = {
  'quot': '"',
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'nbsp': ' ',
  'apos': "'",
  'copy': '©',
  'hellip': '…',
  'mdash': '—',
  'ndash': '–',
  'rarr': '→',
  'larr': '←',
  'harr': '↔',
};
