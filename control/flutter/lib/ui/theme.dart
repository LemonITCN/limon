/// Limon 主题（docs/ui.md 1）：颜色、字号、圆角，浅深两套；桌面端更紧凑。
library;

import 'dart:io' show Platform;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// 品牌与语义色
abstract final class LimonPalette {
  static const lemon = Color(0xFFFFE73C);
  static const onLemon = Color(0xFF1F2328);
  static const lemonDeep = Color(0xFFC9A800);
  static const green = Color(0xFF5AD94C);
  static const danger = Color(0xFFE5484D);
  static const warning = Color(0xFFF5A524);
}

/// 圆角
abstract final class LimonRadius {
  static const card = 12.0;
  static const control = 10.0;
  static const bubble = 16.0;
}

/// 一套主题里所有界面颜色与尺寸，控件统一从这里取（`context.lc`）。
@immutable
class LimonColors extends ThemeExtension<LimonColors> {
  final bool dark;

  /// 桌面尺寸（行高更紧凑、正文 14）
  final bool desktop;
  final Color bg;
  final Color bg2;

  /// 悬停、按下时的底色
  final Color hover;
  final Color divider;
  final Color text;
  final Color text2;

  /// 强调色（选中、链接、焦点）：深色用柠檬黄，浅色用深一点的黄
  final Color accent;

  /// 主按钮底色与上面的文字
  final Color primary;
  final Color onPrimary;
  final Color success;
  final Color danger;
  final Color warning;

  /// 侧边栏底色
  final Color sidebar;

  /// 等宽字体缺字（中文）时的回退字体
  final List<String> monoFallback;

  const LimonColors({
    required this.dark,
    required this.desktop,
    required this.bg,
    required this.bg2,
    required this.hover,
    required this.divider,
    required this.text,
    required this.text2,
    required this.accent,
    required this.primary,
    required this.onPrimary,
    required this.success,
    required this.danger,
    required this.warning,
    required this.sidebar,
    this.monoFallback = const [],
  });

  factory LimonColors.light({bool desktop = false}) => LimonColors(
        dark: false,
        desktop: desktop,
        bg: const Color(0xFFFFFFFF),
        bg2: const Color(0xFFF5F6F7),
        hover: const Color(0xFFECEEF0),
        divider: const Color(0xFFE6E8EB),
        text: const Color(0xFF1F2328),
        text2: const Color(0xFF6B7280),
        accent: LimonPalette.lemonDeep,
        primary: LimonPalette.lemon,
        onPrimary: LimonPalette.onLemon,
        success: const Color(0xFF2FA82A),
        danger: LimonPalette.danger,
        warning: LimonPalette.warning,
        sidebar: const Color(0xFFF5F6F7),
      );

  factory LimonColors.dark({bool desktop = false}) => LimonColors(
        dark: true,
        desktop: desktop,
        bg: const Color(0xFF141618),
        bg2: const Color(0xFF1C1F22),
        hover: const Color(0xFF24282C),
        divider: const Color(0xFF2A2E33),
        text: const Color(0xFFEDEEF0),
        text2: const Color(0xFF9BA1A8),
        accent: LimonPalette.lemon,
        primary: LimonPalette.lemon,
        onPrimary: LimonPalette.onLemon,
        success: LimonPalette.green,
        danger: LimonPalette.danger,
        warning: LimonPalette.warning,
        sidebar: const Color(0xFF1A1C1F),
      );

  /// 正文字号：手机 15，桌面 14
  double get body => desktop ? 14 : 15;
  double get title => 17;
  double get small => 12;

  /// 列表行最小高度
  double get rowHeight => desktop ? 36 : 48;

  /// 按钮、输入框高度
  double get controlHeight => desktop ? 32 : 44;

  /// 页面左右留白
  double get pagePad => desktop ? 16 : 16;

  @override
  LimonColors copyWith({bool? desktop, List<String>? monoFallback}) => LimonColors(
        dark: dark,
        desktop: desktop ?? this.desktop,
        bg: bg,
        bg2: bg2,
        hover: hover,
        divider: divider,
        text: text,
        text2: text2,
        accent: accent,
        primary: primary,
        onPrimary: onPrimary,
        success: success,
        danger: danger,
        warning: warning,
        sidebar: sidebar,
        monoFallback: monoFallback ?? this.monoFallback,
      );

  @override
  LimonColors lerp(LimonColors? other, double t) => t < 0.5 || other == null ? this : other;
}

extension LimonThemeContext on BuildContext {
  LimonColors get lc => Theme.of(this).extension<LimonColors>()!;
}

/// 是不是桌面平台（决定控件尺寸、悬停、右键菜单、快捷键）。
bool get isDesktopPlatform {
  if (kIsWeb) return false;
  return Platform.isMacOS || Platform.isWindows || Platform.isLinux;
}

bool get isApplePlatform => !kIsWeb && (Platform.isMacOS || Platform.isIOS);

abstract final class LimonTheme {
  /// [fontFamily] 只在测试里指定（golden 加载的中文字体）；平时用系统字体。
  static ThemeData build({required bool dark, required bool desktop, String? fontFamily, List<String>? fontFallback}) {
    final c = (dark ? LimonColors.dark(desktop: desktop) : LimonColors.light(desktop: desktop))
        .copyWith(monoFallback: [?fontFamily, ...?fontFallback, 'SF Mono', 'Consolas', 'DejaVu Sans Mono', 'Roboto Mono', 'monospace']);
    final scheme = ColorScheme(
      brightness: dark ? Brightness.dark : Brightness.light,
      primary: c.accent,
      onPrimary: c.onPrimary,
      secondary: c.success,
      onSecondary: Colors.white,
      error: c.danger,
      onError: Colors.white,
      surface: c.bg,
      onSurface: c.text,
      surfaceContainerHighest: c.bg2,
      outline: c.divider,
      outlineVariant: c.divider,
    );
    final base = TextStyle(fontFamily: fontFamily, fontFamilyFallback: fontFallback, color: c.text, fontSize: c.body, height: 1.45);
    final text = TextTheme(
      bodyLarge: base,
      bodyMedium: base,
      bodySmall: base.copyWith(fontSize: c.small, color: c.text2),
      titleLarge: base.copyWith(fontSize: c.title, fontWeight: FontWeight.w600),
      titleMedium: base.copyWith(fontSize: c.body + 1, fontWeight: FontWeight.w600),
      titleSmall: base.copyWith(fontWeight: FontWeight.w600),
      labelLarge: base.copyWith(fontWeight: FontWeight.w500),
      labelMedium: base.copyWith(fontSize: c.small + 1),
      labelSmall: base.copyWith(fontSize: c.small, color: c.text2),
    );
    return ThemeData(
      useMaterial3: true,
      brightness: dark ? Brightness.dark : Brightness.light,
      colorScheme: scheme,
      scaffoldBackgroundColor: c.bg,
      canvasColor: c.bg,
      dividerColor: c.divider,
      fontFamily: fontFamily,
      fontFamilyFallback: fontFallback,
      textTheme: text,
      primaryTextTheme: text,
      visualDensity: desktop ? VisualDensity.compact : VisualDensity.standard,
      materialTapTargetSize: desktop ? MaterialTapTargetSize.shrinkWrap : MaterialTapTargetSize.padded,
      splashFactory: desktop ? NoSplash.splashFactory : InkRipple.splashFactory,
      hoverColor: c.hover,
      highlightColor: c.hover,
      splashColor: c.hover,
      focusColor: c.accent.withValues(alpha: 0.18),
      iconTheme: IconThemeData(color: c.text, size: desktop ? 18 : 20),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: c.accent,
        selectionColor: LimonPalette.lemon.withValues(alpha: dark ? 0.35 : 0.5),
        selectionHandleColor: c.accent,
      ),
      dividerTheme: DividerThemeData(color: c.divider, thickness: 1, space: 1),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(color: dark ? const Color(0xFF2C3035) : const Color(0xFF1F2328), borderRadius: BorderRadius.circular(6)),
        textStyle: base.copyWith(color: Colors.white, fontSize: c.small),
        waitDuration: const Duration(milliseconds: 500),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStatePropertyAll(c.text2.withValues(alpha: 0.35)),
        thickness: const WidgetStatePropertyAll(6),
        radius: const Radius.circular(3),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: c.accent, linearTrackColor: c.divider),
      popupMenuTheme: PopupMenuThemeData(
        color: dark ? c.bg2 : c.bg,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(LimonRadius.control), side: BorderSide(color: c.divider)),
        textStyle: base,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: c.bg,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(LimonRadius.card)),
      ),
      bottomSheetTheme: BottomSheetThemeData(backgroundColor: c.bg, surfaceTintColor: Colors.transparent, modalBackgroundColor: c.bg),
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
      }),
      extensions: [c],
    );
  }
}
