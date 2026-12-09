import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// 消息正文的全部样式（docs/ui.md 1）。浅色、深色各有一套默认值。
@immutable
class LimonMarkdownStyle {
  const LimonMarkdownStyle({
    required this.brightness,
    required this.fontSize,
    required this.lineHeight,
    required this.textColor,
    required this.secondaryTextColor,
    required this.linkColor,
    required this.cursorColor,
    required this.lineColor,
    required this.backgroundColor,
    required this.secondaryBackgroundColor,
    required this.codeBackgroundColor,
    required this.dangerColor,
    required this.fontFamily,
    required this.fontFamilyFallback,
    required this.monoFontFamily,
    required this.monoFontFamilyFallback,
    required this.codeFontSize,
    required this.radius,
    required this.codeTheme,
  });

  /// 浅色默认值。[fontSize] 手机 15、桌面 14。
  factory LimonMarkdownStyle.light({
    double fontSize = 15,
    String? fontFamily,
    List<String>? fontFamilyFallback,
    String? monoFontFamily,
    List<String>? monoFontFamilyFallback,
    double radius = 12,
  }) {
    return LimonMarkdownStyle(
      brightness: Brightness.light,
      fontSize: fontSize,
      lineHeight: 1.6,
      textColor: const Color(0xFF1F2328),
      secondaryTextColor: const Color(0xFF6B7280),
      linkColor: const Color(0xFFC9A800),
      cursorColor: const Color(0xFFC9A800),
      lineColor: const Color(0xFFE6E8EB),
      backgroundColor: const Color(0xFFFFFFFF),
      secondaryBackgroundColor: const Color(0xFFF5F6F7),
      codeBackgroundColor: const Color(0xFFF6F8FA),
      dangerColor: const Color(0xFFE5484D),
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback ?? defaultFontFallback,
      monoFontFamily: monoFontFamily ?? defaultMonoFamily(),
      monoFontFamilyFallback: monoFontFamilyFallback ?? defaultMonoFallback,
      codeFontSize: 13,
      radius: radius,
      codeTheme: lightCodeTheme,
    );
  }

  /// 深色默认值。
  factory LimonMarkdownStyle.dark({
    double fontSize = 15,
    String? fontFamily,
    List<String>? fontFamilyFallback,
    String? monoFontFamily,
    List<String>? monoFontFamilyFallback,
    double radius = 12,
  }) {
    return LimonMarkdownStyle(
      brightness: Brightness.dark,
      fontSize: fontSize,
      lineHeight: 1.6,
      textColor: const Color(0xFFEDEEF0),
      secondaryTextColor: const Color(0xFF9BA1A8),
      linkColor: const Color(0xFFFFE73C),
      cursorColor: const Color(0xFFFFE73C),
      lineColor: const Color(0xFF2A2E33),
      backgroundColor: const Color(0xFF141618),
      secondaryBackgroundColor: const Color(0xFF1C1F22),
      codeBackgroundColor: const Color(0xFF1A1D20),
      dangerColor: const Color(0xFFE5484D),
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback ?? defaultFontFallback,
      monoFontFamily: monoFontFamily ?? defaultMonoFamily(),
      monoFontFamilyFallback: monoFontFamilyFallback ?? defaultMonoFallback,
      codeFontSize: 13,
      radius: radius,
      codeTheme: darkCodeTheme,
    );
  }

  final Brightness brightness;

  /// 正文字号（手机 15，桌面 14）。
  final double fontSize;

  /// 正文行高倍数。
  final double lineHeight;

  final Color textColor;
  final Color secondaryTextColor;
  final Color linkColor;
  final Color cursorColor;
  final Color lineColor;
  final Color backgroundColor;
  final Color secondaryBackgroundColor;
  final Color codeBackgroundColor;
  final Color dangerColor;

  final String? fontFamily;
  final List<String>? fontFamilyFallback;
  final String? monoFontFamily;
  final List<String>? monoFontFamilyFallback;

  /// 代码块字号。
  final double codeFontSize;

  /// 代码块等卡片的圆角。
  final double radius;

  /// 语法高亮配色：键是 highlight.js 的作用域名（keyword、string…）。
  final Map<String, TextStyle> codeTheme;

  bool get isDark => brightness == Brightness.dark;

  /// 正文基础字体样式。
  TextStyle get body => TextStyle(
    fontSize: fontSize,
    height: lineHeight,
    color: textColor,
    fontFamily: fontFamily,
    fontFamilyFallback: fontFamilyFallback,
    fontWeight: FontWeight.w400,
    fontStyle: FontStyle.normal,
    decoration: TextDecoration.none,
    leadingDistribution: TextLeadingDistribution.even,
  );

  /// 等宽字体样式（不带字号）。
  TextStyle get mono => TextStyle(
    fontFamily: monoFontFamily,
    fontFamilyFallback: monoFontFamilyFallback,
  );

  /// 斑马纹行底色。
  Color get zebraColor => Color.lerp(backgroundColor, secondaryBackgroundColor, 0.6)!;

  LimonMarkdownStyle copyWith({
    double? fontSize,
    double? lineHeight,
    Color? textColor,
    Color? secondaryTextColor,
    Color? linkColor,
    Color? cursorColor,
    Color? lineColor,
    Color? backgroundColor,
    Color? secondaryBackgroundColor,
    Color? codeBackgroundColor,
    Color? dangerColor,
    String? fontFamily,
    List<String>? fontFamilyFallback,
    String? monoFontFamily,
    List<String>? monoFontFamilyFallback,
    double? codeFontSize,
    double? radius,
    Map<String, TextStyle>? codeTheme,
  }) {
    return LimonMarkdownStyle(
      brightness: brightness,
      fontSize: fontSize ?? this.fontSize,
      lineHeight: lineHeight ?? this.lineHeight,
      textColor: textColor ?? this.textColor,
      secondaryTextColor: secondaryTextColor ?? this.secondaryTextColor,
      linkColor: linkColor ?? this.linkColor,
      cursorColor: cursorColor ?? this.cursorColor,
      lineColor: lineColor ?? this.lineColor,
      backgroundColor: backgroundColor ?? this.backgroundColor,
      secondaryBackgroundColor: secondaryBackgroundColor ?? this.secondaryBackgroundColor,
      codeBackgroundColor: codeBackgroundColor ?? this.codeBackgroundColor,
      dangerColor: dangerColor ?? this.dangerColor,
      fontFamily: fontFamily ?? this.fontFamily,
      fontFamilyFallback: fontFamilyFallback ?? this.fontFamilyFallback,
      monoFontFamily: monoFontFamily ?? this.monoFontFamily,
      monoFontFamilyFallback: monoFontFamilyFallback ?? this.monoFontFamilyFallback,
      codeFontSize: codeFontSize ?? this.codeFontSize,
      radius: radius ?? this.radius,
      codeTheme: codeTheme ?? this.codeTheme,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is LimonMarkdownStyle &&
        other.brightness == brightness &&
        other.fontSize == fontSize &&
        other.lineHeight == lineHeight &&
        other.textColor == textColor &&
        other.secondaryTextColor == secondaryTextColor &&
        other.linkColor == linkColor &&
        other.cursorColor == cursorColor &&
        other.lineColor == lineColor &&
        other.backgroundColor == backgroundColor &&
        other.secondaryBackgroundColor == secondaryBackgroundColor &&
        other.codeBackgroundColor == codeBackgroundColor &&
        other.dangerColor == dangerColor &&
        other.fontFamily == fontFamily &&
        listEquals(other.fontFamilyFallback, fontFamilyFallback) &&
        other.monoFontFamily == monoFontFamily &&
        listEquals(other.monoFontFamilyFallback, monoFontFamilyFallback) &&
        other.codeFontSize == codeFontSize &&
        other.radius == radius &&
        identical(other.codeTheme, codeTheme);
  }

  @override
  int get hashCode => Object.hash(
    brightness,
    fontSize,
    lineHeight,
    textColor,
    linkColor,
    lineColor,
    backgroundColor,
    codeBackgroundColor,
    fontFamily,
    monoFontFamily,
    codeFontSize,
    radius,
    identityHashCode(codeTheme),
  );

  /// 正文中文字体回退（与旧渲染器 body 字体栈一致）。
  static const List<String> defaultFontFallback = [
    'PingFang SC',
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'HarmonyOS Sans SC',
    'Noto Sans CJK SC',
    'Noto Sans SC',
    'Source Han Sans SC',
  ];

  static const List<String> defaultMonoFallback = [
    'SF Mono',
    'Menlo',
    'Consolas',
    'Cascadia Mono',
    'Roboto Mono',
    'DejaVu Sans Mono',
    'monospace',
    'PingFang SC',
    'Microsoft YaHei UI',
    'Noto Sans CJK SC',
  ];

  /// 按平台选等宽字体：主字体必须是等宽的（回退列表只在缺字时才用）。
  /// 安卓、Fuchsia 与其余平台（鸿蒙分支的 Flutter 多一个 TargetPlatform.ohos）用 monospace。
  static String defaultMonoFamily() => switch (defaultTargetPlatform) {
        TargetPlatform.iOS || TargetPlatform.macOS => 'Menlo',
        TargetPlatform.windows => 'Consolas',
        TargetPlatform.linux => 'DejaVu Sans Mono',
        _ => 'monospace',
      };

  /// 浅色高亮配色（与旧渲染器 style.css 的 .hljs-* 一致）。
  static const Map<String, TextStyle> lightCodeTheme = {
    'comment': TextStyle(color: Color(0xFF6A737D), fontStyle: FontStyle.italic),
    'quote': TextStyle(color: Color(0xFF6A737D), fontStyle: FontStyle.italic),
    'keyword': TextStyle(color: Color(0xFFCF222E)),
    'selector-tag': TextStyle(color: Color(0xFFCF222E)),
    'literal': TextStyle(color: Color(0xFFCF222E)),
    'type': TextStyle(color: Color(0xFFCF222E)),
    'string': TextStyle(color: Color(0xFF0A3069)),
    'regexp': TextStyle(color: Color(0xFF0A3069)),
    'addition': TextStyle(color: Color(0xFF0A3069)),
    'number': TextStyle(color: Color(0xFF0550AE)),
    'built_in': TextStyle(color: Color(0xFF0550AE)),
    'attr': TextStyle(color: Color(0xFF0550AE)),
    'variable': TextStyle(color: Color(0xFF0550AE)),
    'template-variable': TextStyle(color: Color(0xFF0550AE)),
    'title': TextStyle(color: Color(0xFF8250DF)),
    'section': TextStyle(color: Color(0xFF8250DF)),
    'deletion': TextStyle(color: Color(0xFF82071E)),
    'meta': TextStyle(color: Color(0xFF953800)),
    'emphasis': TextStyle(fontStyle: FontStyle.italic),
    'strong': TextStyle(fontWeight: FontWeight.w600),
  };

  /// 深色高亮配色。
  static const Map<String, TextStyle> darkCodeTheme = {
    'comment': TextStyle(color: Color(0xFF8B949E), fontStyle: FontStyle.italic),
    'quote': TextStyle(color: Color(0xFF8B949E), fontStyle: FontStyle.italic),
    'keyword': TextStyle(color: Color(0xFFFF7B72)),
    'selector-tag': TextStyle(color: Color(0xFFFF7B72)),
    'literal': TextStyle(color: Color(0xFFFF7B72)),
    'type': TextStyle(color: Color(0xFFFF7B72)),
    'string': TextStyle(color: Color(0xFFA5D6FF)),
    'regexp': TextStyle(color: Color(0xFFA5D6FF)),
    'addition': TextStyle(color: Color(0xFFA5D6FF)),
    'number': TextStyle(color: Color(0xFF79C0FF)),
    'built_in': TextStyle(color: Color(0xFF79C0FF)),
    'attr': TextStyle(color: Color(0xFF79C0FF)),
    'variable': TextStyle(color: Color(0xFF79C0FF)),
    'template-variable': TextStyle(color: Color(0xFF79C0FF)),
    'title': TextStyle(color: Color(0xFFD2A8FF)),
    'section': TextStyle(color: Color(0xFFD2A8FF)),
    'deletion': TextStyle(color: Color(0xFFFFA198)),
    'meta': TextStyle(color: Color(0xFFFFA657)),
    'emphasis': TextStyle(fontStyle: FontStyle.italic),
    'strong': TextStyle(fontWeight: FontWeight.w600),
  };
}
