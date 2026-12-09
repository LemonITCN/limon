// CSS 颜色与 mermaid 的 style / classDef 属性解析。
import 'dart:ui' show Color;

Color? parseColor(String? raw) {
  if (raw == null) return null;
  var s = raw.trim().toLowerCase();
  if (s.isEmpty || s == 'none') return null;
  if (s == 'transparent') return const Color(0x00000000);
  if (s.startsWith('#')) {
    s = s.substring(1);
    if (s.length == 3 || s.length == 4) s = s.split('').map((c) => '$c$c').join();
    if (s.length == 6) {
      final v = int.tryParse(s, radix: 16);
      return v == null ? null : Color(0xFF000000 | v);
    }
    if (s.length == 8) {
      final v = int.tryParse(s, radix: 16);
      if (v == null) return null;
      return Color(((v & 0xFF) << 24) | (v >> 8));
    }
    return null;
  }
  final fm = RegExp(r'^(rgba?|hsla?)\(([^)]*)\)$').firstMatch(s);
  if (fm != null) {
    final parts = fm[2]!.split(RegExp(r'[\s,/]+')).where((e) => e.isNotEmpty).toList();
    if (parts.length < 3) return null;
    double num(String p, double scale) {
      if (p.endsWith('%')) return (double.tryParse(p.substring(0, p.length - 1)) ?? 0) / 100 * scale;
      return double.tryParse(p.replaceAll('deg', '')) ?? 0;
    }

    final a = parts.length > 3 ? (parts[3].endsWith('%') ? num(parts[3], 1) : double.tryParse(parts[3]) ?? 1) : 1.0;
    if (fm[1]!.startsWith('rgb')) {
      return Color.fromARGB((a * 255).round().clamp(0, 255), num(parts[0], 255).round().clamp(0, 255),
          num(parts[1], 255).round().clamp(0, 255), num(parts[2], 255).round().clamp(0, 255));
    }
    return hsl(num(parts[0], 360), num(parts[1], 1), num(parts[2], 1), a);
  }
  final named = _named[s];
  return named == null ? null : Color(0xFF000000 | named);
}

Color hsl(double h, double s, double l, [double a = 1]) {
  h = (h % 360 + 360) % 360 / 360;
  double hue2rgb(double p, double q, double t) {
    if (t < 0) t += 1;
    if (t > 1) t -= 1;
    if (t < 1 / 6) return p + (q - p) * 6 * t;
    if (t < 1 / 2) return q;
    if (t < 2 / 3) return p + (q - p) * (2 / 3 - t) * 6;
    return p;
  }

  double r, g, b;
  if (s == 0) {
    r = g = b = l;
  } else {
    final q = l < 0.5 ? l * (1 + s) : l + s - l * s;
    final p = 2 * l - q;
    r = hue2rgb(p, q, h + 1 / 3);
    g = hue2rgb(p, q, h);
    b = hue2rgb(p, q, h - 1 / 3);
  }
  return Color.fromARGB((a * 255).round(), (r * 255).round(), (g * 255).round(), (b * 255).round());
}

/// 相对亮度，用于判断前景用深色还是浅色字。
double luminance(Color c) => c.computeLuminance();

Color readableOn(Color bg, {Color dark = const Color(0xFF1F2328), Color light = const Color(0xFFF5F6F7)}) =>
    luminance(bg) > 0.4 ? dark : light;

String colorToCss(Color c) {
  final r = (c.r * 255).round(), g = (c.g * 255).round(), b = (c.b * 255).round();
  final hex = '#${r.toRadixString(16).padLeft(2, '0')}${g.toRadixString(16).padLeft(2, '0')}${b.toRadixString(16).padLeft(2, '0')}';
  return hex;
}

double colorOpacity(Color c) => c.a;

/// 节点 / 连线的自定义样式（classDef、style、linkStyle）。
class NodeStyle {
  final Color? fill;
  final Color? stroke;
  final double? strokeWidth;
  final Color? color;
  final List<double>? dash;
  final bool? bold;
  final bool? italic;

  const NodeStyle({this.fill, this.stroke, this.strokeWidth, this.color, this.dash, this.bold, this.italic});

  static const empty = NodeStyle();

  bool get isEmpty =>
      fill == null && stroke == null && strokeWidth == null && color == null && dash == null && bold == null && italic == null;

  /// other 覆盖 this。
  NodeStyle merge(NodeStyle? other) {
    if (other == null) return this;
    return NodeStyle(
      fill: other.fill ?? fill,
      stroke: other.stroke ?? stroke,
      strokeWidth: other.strokeWidth ?? strokeWidth,
      color: other.color ?? color,
      dash: other.dash ?? dash,
      bold: other.bold ?? bold,
      italic: other.italic ?? italic,
    );
  }

  /// 解析 `fill:#f9f,stroke:#333,stroke-width:4px` 这样的声明串。
  static NodeStyle parse(String decl) {
    Color? fill, stroke, color;
    double? sw;
    List<double>? dash;
    bool? bold, italic;
    for (final part in _splitDecl(decl)) {
      final i = part.indexOf(':');
      if (i < 0) continue;
      final k = part.substring(0, i).trim().toLowerCase();
      final v = part.substring(i + 1).trim().replaceAll(RegExp(r'\s*!important$'), '');
      switch (k) {
        case 'fill':
        case 'background':
        case 'background-color':
          fill = parseColor(v) ?? fill;
        case 'stroke':
        case 'border-color':
          stroke = parseColor(v) ?? stroke;
        case 'stroke-width':
          sw = double.tryParse(v.replaceAll('px', '').trim());
        case 'color':
          color = parseColor(v);
        case 'stroke-dasharray':
          final d = v.split(RegExp(r'[\s,]+')).map((e) => double.tryParse(e.replaceAll('px', ''))).whereType<double>().toList();
          if (d.isNotEmpty) dash = d.length.isOdd ? [...d, ...d] : d;
        case 'font-weight':
          bold = v == 'bold' || (int.tryParse(v) ?? 400) >= 600;
        case 'font-style':
          italic = v == 'italic';
      }
    }
    return NodeStyle(fill: fill, stroke: stroke, strokeWidth: sw, color: color, dash: dash, bold: bold, italic: italic);
  }

  static List<String> _splitDecl(String s) {
    // 逗号分隔，但 rgb(...) 里的逗号不拆
    final out = <String>[];
    var depth = 0;
    var buf = StringBuffer();
    for (final ch in s.split('')) {
      if (ch == '(') depth++;
      if (ch == ')') depth--;
      if ((ch == ',' || ch == ';') && depth == 0) {
        out.add(buf.toString());
        buf = StringBuffer();
      } else {
        buf.write(ch);
      }
    }
    if (buf.isNotEmpty) out.add(buf.toString());
    return out;
  }
}

const _named = <String, int>{
  'black': 0x000000, 'white': 0xFFFFFF, 'red': 0xFF0000, 'green': 0x008000, 'blue': 0x0000FF,
  'yellow': 0xFFFF00, 'orange': 0xFFA500, 'purple': 0x800080, 'pink': 0xFFC0CB, 'gray': 0x808080,
  'grey': 0x808080, 'lightgray': 0xD3D3D3, 'lightgrey': 0xD3D3D3, 'darkgray': 0xA9A9A9, 'darkgrey': 0xA9A9A9,
  'silver': 0xC0C0C0, 'maroon': 0x800000, 'olive': 0x808000, 'lime': 0x00FF00, 'aqua': 0x00FFFF,
  'cyan': 0x00FFFF, 'teal': 0x008080, 'navy': 0x000080, 'fuchsia': 0xFF00FF, 'magenta': 0xFF00FF,
  'brown': 0xA52A2A, 'gold': 0xFFD700, 'beige': 0xF5F5DC, 'coral': 0xFF7F50, 'crimson': 0xDC143C,
  'darkblue': 0x00008B, 'darkgreen': 0x006400, 'darkred': 0x8B0000, 'darkorange': 0xFF8C00,
  'lightblue': 0xADD8E6, 'lightgreen': 0x90EE90, 'lightyellow': 0xFFFFE0, 'lightpink': 0xFFB6C1,
  'skyblue': 0x87CEEB, 'steelblue': 0x4682B4, 'tomato': 0xFF6347, 'violet': 0xEE82EE, 'indigo': 0x4B0082,
  'khaki': 0xF0E68C, 'salmon': 0xFA8072, 'orchid': 0xDA70D6, 'plum': 0xDDA0DD, 'tan': 0xD2B48C,
  'wheat': 0xF5DEB3, 'ivory': 0xFFFFF0, 'lavender': 0xE6E6FA, 'mintcream': 0xF5FFFA, 'honeydew': 0xF0FFF0,
  'aliceblue': 0xF0F8FF, 'whitesmoke': 0xF5F5F5, 'gainsboro': 0xDCDCDC, 'chocolate': 0xD2691E,
  'firebrick': 0xB22222, 'forestgreen': 0x228B22, 'seagreen': 0x2E8B57, 'royalblue': 0x4169E1,
  'slateblue': 0x6A5ACD, 'slategray': 0x708090, 'dimgray': 0x696969, 'turquoise': 0x40E0D0,
  'lightcoral': 0xF08080, 'lightsalmon': 0xFFA07A, 'palegreen': 0x98FB98, 'peachpuff': 0xFFDAB9,
  'mistyrose': 0xFFE4E1, 'lemonchiffon': 0xFFFACD, 'lightcyan': 0xE0FFFF, 'powderblue': 0xB0E0E6,
  'deepskyblue': 0x00BFFF, 'dodgerblue': 0x1E90FF, 'hotpink': 0xFF69B4, 'deeppink': 0xFF1493,
  'mediumpurple': 0x9370DB, 'darkviolet': 0x9400D3, 'yellowgreen': 0x9ACD32, 'olivedrab': 0x6B8E23,
  'goldenrod': 0xDAA520, 'sienna': 0xA0522D, 'peru': 0xCD853F, 'linen': 0xFAF0E6, 'snow': 0xFFFAFA,
};
