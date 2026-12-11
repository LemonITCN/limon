/// 应用外层：主题切换（跟随系统 / 浅 / 深）、按登录阶段切换页面、窗口菜单与快捷键、前后台。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'pages/auth_pages.dart';
import 'platform/browser/browser_host.dart';
import 'state/app_state.dart';
import 'state/scope.dart';
import 'state/storage.dart';
import 'ui/adaptive_shell.dart';
import 'ui/keyboard_inset.dart';
import 'ui/theme.dart';
import 'ui/widgets/feedback.dart';

class LimonApp extends StatefulWidget {
  final AppState state;

  /// 测试用：指定字体（golden 里加载的中文字体）、是否桌面尺寸、直接显示的页面
  final String? fontFamily;
  final List<String>? fontFallback;
  final bool? desktop;
  final Widget? home;

  /// 平台能力（系统通知点开会话等）要用的导航键；不给就自己建
  final GlobalKey<NavigatorState>? navigatorKey;

  const LimonApp({super.key, required this.state, this.fontFamily, this.fontFallback, this.desktop, this.home, this.navigatorKey});

  @override
  State<LimonApp> createState() => _LimonAppState();
}

class _LimonAppState extends State<LimonApp> {
  late final _nav = widget.navigatorKey ?? GlobalKey<NavigatorState>();
  late final AppLifecycleListener _life;

  AppState get app => widget.state;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(
      onResume: app.enteredForeground,
      onHide: app.enteredBackground,
    );
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  BuildContext? get _ctx => _nav.currentContext;

  void _newSession() {
    final c = _ctx;
    if (c == null || app.phase != AppPhase.main) return;
    _nav.currentState?.popUntil((r) => r.isFirst);
    newSessionUi(c);
  }

  void _settings() {
    if (app.phase != AppPhase.main) return;
    _nav.currentState?.popUntil((r) => r.isFirst);
    app.go(Destination.settings);
  }

  @override
  Widget build(BuildContext context) {
    final desktop = widget.desktop ?? isDesktopPlatform;
    return Scope<AppState>(
      value: app,
      child: ListenableBuilder(
        listenable: app,
        builder: (context, _) {
          Widget root = MaterialApp(
            title: 'Limon',
            debugShowCheckedModeBanner: false,
            navigatorKey: _nav,
            theme: LimonTheme.build(dark: false, desktop: desktop, fontFamily: widget.fontFamily, fontFallback: widget.fontFallback),
            darkTheme: LimonTheme.build(dark: true, desktop: desktop, fontFamily: widget.fontFamily, fontFallback: widget.fontFallback),
            themeMode: switch (app.theme) {
              ThemePref.system => ThemeMode.system,
              ThemePref.light => ThemeMode.light,
              ThemePref.dark => ThemeMode.dark,
            },
            builder: (context, child) {
              final c = child ?? const SizedBox.shrink();
              // 内置浏览器的 WebView 常驻在页面之上（测试直接给页面时不放）
              return KeyboardInset(child: ToastHost(controller: app.toast, child: widget.home == null ? BrowserHost(app: app, child: c) : c));
            },
            home: widget.home ?? const _Root(),
          );
          if (desktop && widget.home == null) root = _menus(root);
          return root;
        },
      ),
    );
  }

  /// 窗口菜单（macOS 原生菜单栏）与快捷键（Windows / Linux）
  Widget _menus(Widget child) {
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      return PlatformMenuBar(
        menus: [
          PlatformMenu(label: 'Limon', menus: [
            const PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.about),
            PlatformMenuItemGroup(members: [
              PlatformMenuItem(label: '设置…', shortcut: const SingleActivator(LogicalKeyboardKey.comma, meta: true), onSelected: _settings),
            ]),
            const PlatformMenuItemGroup(members: [
              PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.hide),
              PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.hideOtherApplications),
              PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.showAllApplications),
            ]),
            const PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.quit),
          ]),
          PlatformMenu(label: '文件', menus: [
            PlatformMenuItem(label: '新会话', shortcut: const SingleActivator(LogicalKeyboardKey.keyN, meta: true), onSelected: _newSession),
          ]),
          const PlatformMenu(label: '窗口', menus: [
            PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.minimizeWindow),
            PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.zoomWindow),
            PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.toggleFullScreen),
          ]),
        ],
        child: child,
      );
    }
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): _newSession,
        const SingleActivator(LogicalKeyboardKey.comma, control: true): _settings,
      },
      child: child,
    );
  }
}

/// 按登录阶段显示页面
class _Root extends StatelessWidget {
  const _Root();

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    if (app.phase != AppPhase.main) {
      // 退出 / 锁定时把压栈的页面（手机会话页、弹窗）收起
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final nav = Navigator.maybeOf(context);
        if (nav != null && nav.canPop()) nav.popUntil((r) => r.isFirst);
      });
    }
    final page = switch (app.phase) {
      AppPhase.launching => const LaunchPage(),
      AppPhase.login => const LoginPage(),
      AppPhase.changePassword => const ChangePasswordPage(),
      AppPhase.locked => const UnlockPage(),
      AppPhase.offline => const OfflinePage(),
      AppPhase.main => const AdaptiveShell(),
    };
    return Material(color: context.lc.bg, child: page);
  }
}
