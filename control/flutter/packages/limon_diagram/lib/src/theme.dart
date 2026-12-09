// 配色：Limon 浅色 / 深色两套（docs/ui.md），另可套用 mermaid 自带的 default / dark / neutral / forest。
import 'dart:ui' show Color;

import 'package:flutter/painting.dart' show TextStyle;

import 'style.dart';

class DiagramTheme {
  /// 文字样式（字体族跟随调用方）；字号取 fontSize。
  final TextStyle textStyle;
  final double fontSize;
  final bool isDark;

  final Color background;
  final Color text;
  final Color textMuted;
  final Color nodeFill;
  final Color nodeStroke;
  final Color nodeText;
  final Color line;
  final Color edgeLabelBg;
  final Color clusterFill;
  final Color clusterStroke;
  final Color clusterText;
  final Color accent;
  final Color accentText;
  final Color noteFill;
  final Color noteStroke;
  final Color noteText;
  final Color activationFill;
  final Color gridLine;
  final Color danger;

  /// 分类色（饼图、甘特图分区、思维导图分支、时间线、gitGraph 分支等）。
  final List<Color> palette;

  /// 分类色上的文字颜色。
  final Color paletteText;

  const DiagramTheme({
    required this.textStyle,
    required this.fontSize,
    required this.isDark,
    required this.background,
    required this.text,
    required this.textMuted,
    required this.nodeFill,
    required this.nodeStroke,
    required this.nodeText,
    required this.line,
    required this.edgeLabelBg,
    required this.clusterFill,
    required this.clusterStroke,
    required this.clusterText,
    required this.accent,
    required this.accentText,
    required this.noteFill,
    required this.noteStroke,
    required this.noteText,
    required this.activationFill,
    required this.gridLine,
    required this.danger,
    required this.palette,
    required this.paletteText,
  });

  static double _size(TextStyle s) => s.fontSize ?? 14;

  /// Limon 浅色。
  factory DiagramTheme.light([TextStyle textStyle = const TextStyle()]) => DiagramTheme(
        textStyle: textStyle,
        fontSize: _size(textStyle),
        isDark: false,
        background: const Color(0xFFFFFFFF),
        text: const Color(0xFF1F2328),
        textMuted: const Color(0xFF6B7280),
        nodeFill: const Color(0xFFF5F6F7),
        nodeStroke: const Color(0xFFB9BEC5),
        nodeText: const Color(0xFF1F2328),
        line: const Color(0xFF6B7280),
        edgeLabelBg: const Color(0xFFFFFFFF),
        clusterFill: const Color(0xFFFBFBFC),
        clusterStroke: const Color(0xFFD5D8DC),
        clusterText: const Color(0xFF4B5260),
        accent: const Color(0xFFC9A800),
        accentText: const Color(0xFF1F2328),
        noteFill: const Color(0xFFFFF8C4),
        noteStroke: const Color(0xFFE2CF5A),
        noteText: const Color(0xFF1F2328),
        activationFill: const Color(0xFFE6E8EB),
        gridLine: const Color(0xFFE6E8EB),
        danger: const Color(0xFFE5484D),
        palette: const [
          Color(0xFFFFE066),
          Color(0xFF9FDC8E),
          Color(0xFF9CCBF7),
          Color(0xFFC9B8F5),
          Color(0xFFF7B48F),
          Color(0xFF86D9CF),
          Color(0xFFF4A9C8),
          Color(0xFFD9CBA3),
          Color(0xFFB4BDC8),
          Color(0xFFE6D86C),
        ],
        paletteText: const Color(0xFF1F2328),
      );

  /// Limon 深色。
  factory DiagramTheme.dark([TextStyle textStyle = const TextStyle()]) => DiagramTheme(
        textStyle: textStyle,
        fontSize: _size(textStyle),
        isDark: true,
        background: const Color(0xFF141618),
        text: const Color(0xFFEDEEF0),
        textMuted: const Color(0xFF9BA1A8),
        nodeFill: const Color(0xFF1C1F22),
        nodeStroke: const Color(0xFF4A5058),
        nodeText: const Color(0xFFEDEEF0),
        line: const Color(0xFF9BA1A8),
        edgeLabelBg: const Color(0xFF141618),
        clusterFill: const Color(0xFF181B1E),
        clusterStroke: const Color(0xFF33383E),
        clusterText: const Color(0xFFB4BAC1),
        accent: const Color(0xFFFFE73C),
        accentText: const Color(0xFF1F2328),
        noteFill: const Color(0xFF3A3520),
        noteStroke: const Color(0xFF8A7A2A),
        noteText: const Color(0xFFEDEEF0),
        activationFill: const Color(0xFF2A2E33),
        gridLine: const Color(0xFF2A2E33),
        danger: const Color(0xFFE5484D),
        palette: const [
          Color(0xFFE8CF2E),
          Color(0xFF63B957),
          Color(0xFF5C9FE0),
          Color(0xFF9B83E3),
          Color(0xFFE08A5C),
          Color(0xFF45B3A6),
          Color(0xFFD9779F),
          Color(0xFFB8A473),
          Color(0xFF8A95A3),
          Color(0xFFC4B53F),
        ],
        paletteText: const Color(0xFF15171A),
      );

  /// mermaid 自带主题：default / dark / neutral / forest / base。未知名字返回 null。
  static DiagramTheme? mermaid(String name, [TextStyle textStyle = const TextStyle()]) {
    final fs = _size(textStyle);
    switch (name.trim().toLowerCase()) {
      case 'default':
        return DiagramTheme(
          textStyle: textStyle,
          fontSize: fs,
          isDark: false,
          background: const Color(0xFFFFFFFF),
          text: const Color(0xFF333333),
          textMuted: const Color(0xFF666666),
          nodeFill: const Color(0xFFECECFF),
          nodeStroke: const Color(0xFF9370DB),
          nodeText: const Color(0xFF333333),
          line: const Color(0xFF333333),
          edgeLabelBg: const Color(0xFFE8E8E8),
          clusterFill: const Color(0xFFFFFFDE),
          clusterStroke: const Color(0xFFAAAA33),
          clusterText: const Color(0xFF333333),
          accent: const Color(0xFF9370DB),
          accentText: const Color(0xFFFFFFFF),
          noteFill: const Color(0xFFFFF5AD),
          noteStroke: const Color(0xFFAAAA33),
          noteText: const Color(0xFF333333),
          activationFill: const Color(0xFFF4F4F4),
          gridLine: const Color(0xFFDDDDDD),
          danger: const Color(0xFFFF0000),
          palette: const [
            Color(0xFFECECFF), Color(0xFFFFFFDE), Color(0xFFB9B9FF), Color(0xFFFFFF9E), Color(0xFFDEDEFF),
            Color(0xFFE5FFB3), Color(0xFFFFD8B3), Color(0xFFB3E5FF), Color(0xFFFFB3DE), Color(0xFFC6FFB3),
          ],
          paletteText: const Color(0xFF333333),
        );
      case 'dark':
        return DiagramTheme(
          textStyle: textStyle,
          fontSize: fs,
          isDark: true,
          background: const Color(0xFF333333),
          text: const Color(0xFFCCCCCC),
          textMuted: const Color(0xFFAAAAAA),
          nodeFill: const Color(0xFF1F2020),
          nodeStroke: const Color(0xFF81B1DB),
          nodeText: const Color(0xFFE0DFDF),
          line: const Color(0xFFD3D3D3),
          edgeLabelBg: const Color(0xFF585858),
          clusterFill: const Color(0xFF474949),
          clusterStroke: const Color(0x40FFFFFF),
          clusterText: const Color(0xFFF9FFFE),
          accent: const Color(0xFF81B1DB),
          accentText: const Color(0xFF1F2020),
          noteFill: const Color(0xFF666666),
          noteStroke: const Color(0xFF999999),
          noteText: const Color(0xFFFFFFFF),
          activationFill: const Color(0xFF555555),
          gridLine: const Color(0xFF555555),
          danger: const Color(0xFFE5484D),
          palette: const [
            Color(0xFF1F2020), Color(0xFF0B4D7A), Color(0xFF7A5C0B), Color(0xFF2E6B2B), Color(0xFF6B2B5E),
            Color(0xFF2B6B66), Color(0xFF6B3B2B), Color(0xFF3B2B6B), Color(0xFF5E6B2B), Color(0xFF4D4D4D),
          ],
          paletteText: const Color(0xFFE0DFDF),
        );
      case 'neutral':
        return DiagramTheme(
          textStyle: textStyle,
          fontSize: fs,
          isDark: false,
          background: const Color(0xFFFFFFFF),
          text: const Color(0xFF333333),
          textMuted: const Color(0xFF666666),
          nodeFill: const Color(0xFFEEEEEE),
          nodeStroke: const Color(0xFF999999),
          nodeText: const Color(0xFF111111),
          line: const Color(0xFF666666),
          edgeLabelBg: const Color(0xFFFFFFFF),
          clusterFill: const Color(0xFFF4F4F4),
          clusterStroke: const Color(0xFF999999),
          clusterText: const Color(0xFF333333),
          accent: const Color(0xFF666666),
          accentText: const Color(0xFFFFFFFF),
          noteFill: const Color(0xFFFFFFFF),
          noteStroke: const Color(0xFF999999),
          noteText: const Color(0xFF333333),
          activationFill: const Color(0xFFF4F4F4),
          gridLine: const Color(0xFFDDDDDD),
          danger: const Color(0xFFCC3333),
          palette: const [
            Color(0xFFEEEEEE), Color(0xFFDDDDDD), Color(0xFFCCCCCC), Color(0xFFBBBBBB), Color(0xFFE6E6E6),
            Color(0xFFD4D4D4), Color(0xFFC2C2C2), Color(0xFFF2F2F2), Color(0xFFAAAAAA), Color(0xFFD9D9D9),
          ],
          paletteText: const Color(0xFF111111),
        );
      case 'forest':
        return DiagramTheme(
          textStyle: textStyle,
          fontSize: fs,
          isDark: false,
          background: const Color(0xFFFFFFFF),
          text: const Color(0xFF000000),
          textMuted: const Color(0xFF333333),
          nodeFill: const Color(0xFFCDE498),
          nodeStroke: const Color(0xFF13540C),
          nodeText: const Color(0xFF000000),
          line: const Color(0xFF008000),
          edgeLabelBg: const Color(0xFFE8E8E8),
          clusterFill: const Color(0xFFCDFFB2),
          clusterStroke: const Color(0xFF6EAA49),
          clusterText: const Color(0xFF000000),
          accent: const Color(0xFF13540C),
          accentText: const Color(0xFFFFFFFF),
          noteFill: const Color(0xFFFFF5AD),
          noteStroke: const Color(0xFF6EAA49),
          noteText: const Color(0xFF000000),
          activationFill: const Color(0xFFCDE498),
          gridLine: const Color(0xFFD5E8C8),
          danger: const Color(0xFFCC0000),
          palette: const [
            Color(0xFFCDE498), Color(0xFFCDFFB2), Color(0xFF9ACD32), Color(0xFFB8DF7F), Color(0xFFE4F2C6),
            Color(0xFF8FBC8F), Color(0xFFD8F0B0), Color(0xFFA9D08E), Color(0xFFC1E1A6), Color(0xFF7FB77E),
          ],
          paletteText: const Color(0xFF000000),
        );
      case 'base':
        return DiagramTheme.light(textStyle);
    }
    return null;
  }

  DiagramTheme copyWith({
    TextStyle? textStyle,
    double? fontSize,
    Color? background,
    Color? text,
    Color? textMuted,
    Color? nodeFill,
    Color? nodeStroke,
    Color? nodeText,
    Color? line,
    Color? edgeLabelBg,
    Color? clusterFill,
    Color? clusterStroke,
    Color? clusterText,
    Color? accent,
    Color? noteFill,
    Color? noteStroke,
    Color? noteText,
    List<Color>? palette,
  }) =>
      DiagramTheme(
        textStyle: textStyle ?? this.textStyle,
        fontSize: fontSize ?? this.fontSize,
        isDark: isDark,
        background: background ?? this.background,
        text: text ?? this.text,
        textMuted: textMuted ?? this.textMuted,
        nodeFill: nodeFill ?? this.nodeFill,
        nodeStroke: nodeStroke ?? this.nodeStroke,
        nodeText: nodeText ?? this.nodeText,
        line: line ?? this.line,
        edgeLabelBg: edgeLabelBg ?? this.edgeLabelBg,
        clusterFill: clusterFill ?? this.clusterFill,
        clusterStroke: clusterStroke ?? this.clusterStroke,
        clusterText: clusterText ?? this.clusterText,
        accent: accent ?? this.accent,
        accentText: accentText,
        noteFill: noteFill ?? this.noteFill,
        noteStroke: noteStroke ?? this.noteStroke,
        noteText: noteText ?? this.noteText,
        activationFill: activationFill,
        gridLine: gridLine,
        danger: danger,
        palette: palette ?? this.palette,
        paletteText: paletteText,
      );

  /// 套用 `%%{init: {theme, themeVariables}}%%`。
  DiagramTheme applyInit(String? themeName, Map<String, String> vars) {
    var t = this;
    if (themeName != null) {
      final m = DiagramTheme.mermaid(themeName, textStyle);
      if (m != null && themeName.toLowerCase() != 'base') {
        t = m.copyWith(fontSize: fontSize);
      }
    }
    if (vars.isEmpty) return t;
    Color? c(String k) => parseColor(vars[k]);
    double? fs;
    final rawFs = vars['fontSize'];
    if (rawFs != null) fs = double.tryParse(rawFs.replaceAll('px', '').trim());
    final pal = [...t.palette];
    for (var i = 0; i < 12; i++) {
      final pc = c('pie${i + 1}') ?? c('cScale$i');
      if (pc != null && i < pal.length) pal[i] = pc;
    }
    final primary = c('primaryColor') ?? c('mainBkg');
    final primaryText = c('primaryTextColor') ?? c('nodeTextColor');
    final textColor = c('textColor');
    return t.copyWith(
      fontSize: fs,
      background: c('background'),
      nodeFill: primary,
      nodeStroke: c('primaryBorderColor') ?? c('nodeBorder'),
      nodeText: primaryText,
      text: textColor ?? primaryText,
      line: c('lineColor'),
      edgeLabelBg: c('edgeLabelBackground'),
      clusterFill: c('clusterBkg') ?? c('tertiaryColor'),
      clusterStroke: c('clusterBorder') ?? c('tertiaryBorderColor'),
      clusterText: c('titleColor') ?? textColor,
      noteFill: c('noteBkgColor'),
      noteStroke: c('noteBorderColor'),
      noteText: c('noteTextColor'),
      palette: pal,
    );
  }

  List<Object?> get _props => [
        textStyle, fontSize, isDark, background, text, textMuted, nodeFill, nodeStroke, nodeText, line,
        edgeLabelBg, clusterFill, clusterStroke, clusterText, accent, accentText, noteFill, noteStroke, noteText,
        activationFill, gridLine, danger, paletteText, ...palette,
      ];

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! DiagramTheme) return false;
    final a = _props, b = other._props;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(_props);

  Color paletteAt(int i) => palette[i % palette.length];
}
