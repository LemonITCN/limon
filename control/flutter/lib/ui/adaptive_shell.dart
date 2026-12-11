/// 自适应外壳（docs/ui.md 2）：
/// - 宽度 < 600：手机布局，底部三个标签（对话、任务、设置），会话页压栈打开；Worker 在设置里，
///   通知是对话首页右上角的铃铛（带未读角标），旁边「+」菜单有新会话与扫一扫；
/// - 600–1000：侧边栏默认收起，顶栏按钮展开为浮层；
/// - ≥ 1000：侧边栏 280 常驻（可收起）+ 主区；
/// - ≥ 1200：会话页可开右侧「会话设置」面板（会话页自己处理）。
/// 同一窗口拖动大小时实时切换。
library;

import 'package:material_ui/material_ui.dart';

import '../pages/notifications_page.dart' show NotificationListView;
import '../pages/other_pages.dart';
import '../pages/scan_login.dart' show openScanner;
import '../pages/settings_page.dart' show SettingsHooks;
import '../pages/session_list.dart';
import '../pages/session_page.dart';
import '../platform/ohos.dart' show isMobileOs;
import '../platform/window.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import 'widgets.dart';

const sidebarWidth = 280.0;

/// 外壳给页面的信息：布局、顶栏左侧该放什么
class ShellInfo {
  final double width;
  final bool phone;

  /// 侧边栏当前是否显示在左边（常驻）
  final bool sidebarDocked;
  final VoidCallback? toggleSidebar;

  const ShellInfo({required this.width, required this.phone, this.sidebarDocked = false, this.toggleSidebar});

  /// 主区顶栏左侧要给 macOS 红绿灯让出的宽度
  double get mainLeftInset => !phone && !sidebarDocked && LimonWindow.unifiedTitleBar ? LimonWindow.macTrafficLightsWidth - 8 : 0;

  /// 顶栏左侧按钮：手机上能返回时是返回；宽屏侧边栏收起时是「展开侧边栏」「新会话」
  List<Widget> leading(BuildContext context, {bool showNew = false}) {
    if (phone) {
      final nav = Navigator.of(context);
      if (!nav.canPop()) return const [];
      return [LIconButton(LIcons.chevronLeft, tooltip: '返回', size: 22, onPressed: () => nav.maybePop())];
    }
    if (sidebarDocked) return const [];
    return [
      LIconButton(LIcons.sidebar, tooltip: '显示侧边栏', onPressed: toggleSidebar),
      if (showNew) LIconButton(LIcons.newChat, tooltip: '新会话', onPressed: () => Scope.read<AppState>(context).newSession()),
    ];
  }
}

class ShellScope extends InheritedWidget {
  final ShellInfo info;
  const ShellScope({super.key, required this.info, required super.child});

  /// 没有外壳（手机上压栈打开的页面在外壳之外）时按窗口宽度推算
  static ShellInfo of(BuildContext context) {
    final s = context.dependOnInheritedWidgetOfExactType<ShellScope>();
    if (s != null) return s.info;
    final w = MediaQuery.sizeOf(context).width;
    return ShellInfo(width: w, phone: w < 600);
  }

  @override
  bool updateShouldNotify(ShellScope old) =>
      old.info.width != info.width || old.info.phone != info.phone || old.info.sidebarDocked != info.sidebarDocked;
}

/// 打开会话：宽屏在主区显示，手机压栈
void openSessionUi(BuildContext context, String key) {
  final app = Scope.read<AppState>(context);
  if (MediaQuery.sizeOf(context).width < 600) {
    app.destination = Destination.chat;
    Navigator.of(context, rootNavigator: true).push(phoneRoute((_) => SessionPage(sessionKey: key)));
  } else if (key.startsWith('new:')) {
    app.currentKey = key;
    app.go(Destination.chat);
  } else {
    app.openSession(key);
  }
}

/// 开新会话
void newSessionUi(BuildContext context) {
  final app = Scope.read<AppState>(context);
  if (MediaQuery.sizeOf(context).width < 600) {
    openSessionUi(context, app.newKey());
  } else {
    app.newSession();
  }
}

PageRoute<T> phoneRoute<T>(WidgetBuilder builder) => MaterialPageRoute<T>(builder: (ctx) => Material(color: ctx.lc.bg, child: SafeArea(top: false, child: builder(ctx))));

class AdaptiveShell extends StatelessWidget {
  const AdaptiveShell({super.key});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, cons) {
      final w = cons.maxWidth;
      if (w < 600) return _PhoneShell(width: w);
      return _WideShell(width: w);
    });
  }
}

// ---------------- 手机 ----------------

class _PhoneShell extends StatelessWidget {
  final double width;
  const _PhoneShell({required this.width});

  static const _tabs = [
    (Destination.chat, LIcons.chat, '对话'),
    (Destination.tasks, LIcons.task, '任务'),
    (Destination.settings, LIcons.settings, '设置'),
  ];

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    // Worker 在设置里，通知从对话首页的铃铛进：从宽屏切回手机时落到对应标签
    final index = switch (app.destination) {
      Destination.chat || Destination.notifications => 0,
      Destination.tasks => 1,
      Destination.settings || Destination.workers => 2,
    };
    final upd = SettingsHooks.updateStatus;
    return ShellScope(
      info: ShellInfo(width: width, phone: true),
      child: Column(children: [
        Expanded(
          child: IndexedStack(index: index, children: const [
            _ChatTab(),
            TasksPage(),
            SettingsPage(),
          ]),
        ),
        Container(
          decoration: BoxDecoration(color: c.bg, border: Border(top: BorderSide(color: c.divider))),
          padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
          height: 54 + MediaQuery.paddingOf(context).bottom,
          child: Row(children: [
            for (final (i, t) in _tabs.indexed)
              Expanded(
                child: Pressable(
                  onTap: () => app.go(t.$1),
                  semanticLabel: t.$3,
                  builder: (context, hovered, pressed) {
                    final sel = index == i;
                    final fg = sel ? c.text : c.text2;
                    return AnimatedScale(
                      scale: pressed ? 0.92 : 1,
                      duration: const Duration(milliseconds: 120),
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        Stack(clipBehavior: Clip.none, children: [
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 160),
                            child: Icon(t.$2, key: ValueKey(sel), size: 22, color: fg),
                          ),
                          if (t.$1 == Destination.settings && upd != null)
                            ListenableBuilder(
                              listenable: upd,
                              builder: (context, _) => upd.hasUpdate
                                  ? Positioned(right: -3, top: -2, child: Container(width: 8, height: 8, decoration: BoxDecoration(color: c.danger, shape: BoxShape.circle, border: Border.all(color: c.bg, width: 1.5))))
                                  : const SizedBox.shrink(),
                            ),
                        ]),
                        const SizedBox(height: 3),
                        AnimatedDefaultTextStyle(
                          duration: const Duration(milliseconds: 160),
                          // 在继承的样式上改：直接给 TextStyle 会丢掉主题里的字体与中文回退
                          style: DefaultTextStyle.of(context).style.merge(TextStyle(fontSize: 10.5, color: fg, fontWeight: sel ? FontWeight.w600 : FontWeight.w400)),
                          child: Text(t.$3),
                        ),
                      ]),
                    );
                  },
                ),
              ),
          ]),
        ),
      ]),
    );
  }
}

class _ChatTab extends StatelessWidget {
  const _ChatTab();

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    return Column(children: [
      LTopBar(
        titleText: '对话',
        actions: [
          Stack(clipBehavior: Clip.none, children: [
            LIconButton(
              LIcons.bell,
              tooltip: '通知',
              onPressed: () => Navigator.of(context, rootNavigator: true).push(phoneRoute((_) => const NotificationListView())),
            ),
            if (app.unread > 0) Positioned(right: 2, top: 2, child: IgnorePointer(child: Badge0(app.unread))),
          ]),
          Builder(
            builder: (ctx) => LIconButton(
              LIcons.plus,
              tooltip: '更多',
              size: 22,
              onPressed: () async {
                final v = await showMenuBelow<String>(ctx, [
                  const LMenuItem('new', '创建新会话', icon: LIcons.newChat),
                  // 扫一扫只在手机上（电脑窗口拉窄时也是手机布局，但没有相机）
                  if (isMobileOs) const LMenuItem('scan', '扫一扫', icon: LIcons.scan),
                ]);
                if (!context.mounted) return;
                if (v == 'new') newSessionUi(context);
                if (v == 'scan') openScanner(context);
              },
            ),
          ),
        ],
      ),
      Expanded(child: SessionList(onOpen: (id) => openSessionUi(context, id))),
    ]);
  }
}

// ---------------- 宽屏 ----------------

class _WideShell extends StatefulWidget {
  final double width;
  const _WideShell({required this.width});

  @override
  State<_WideShell> createState() => _WideShellState();
}

class _WideShellState extends State<_WideShell> {
  /// ≥ 1000 时用户手动收起了侧边栏
  bool _collapsed = false;

  /// 600–1000 时浮层是否展开
  bool _overlay = false;

  bool get _dockable => widget.width >= 1000;

  void _toggle() {
    setState(() {
      if (_dockable) {
        _collapsed = !_collapsed;
      } else {
        _overlay = !_overlay;
      }
    });
  }

  @override
  void didUpdateWidget(_WideShell old) {
    super.didUpdateWidget(old);
    if (_dockable && _overlay) _overlay = false;
  }

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    final docked = _dockable && !_collapsed;
    if (app.destination == Destination.chat && app.currentKey == null) {
      // 主区没有会话时显示新会话（只改字段，不通知）
      app.currentKey = app.newKey();
    }
    final main = switch (app.destination) {
      Destination.chat => SessionPage(key: ValueKey(app.currentKey), sessionKey: app.currentKey!),
      Destination.workers => const WorkersPage(),
      Destination.tasks => const TasksPage(),
      Destination.notifications => const NotificationsPage(),
      Destination.settings => const SettingsPage(),
    };
    final sidebar = Sidebar(
      onToggle: _toggle,
      onNavigate: () {
        if (_overlay) setState(() => _overlay = false);
      },
    );
    return ShellScope(
      info: ShellInfo(width: widget.width, phone: false, sidebarDocked: docked, toggleSidebar: _toggle),
      child: Stack(children: [
        Row(children: [
          // 常驻侧边栏收起 / 展开：宽度动画
          TweenAnimationBuilder<double>(
            tween: Tween(end: docked ? 1 : 0),
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            builder: (context, t, child) => t == 0
                ? const SizedBox.shrink()
                : ClipRect(
                    child: SizedBox(
                      width: (sidebarWidth + 1) * t,
                      child: OverflowBox(alignment: Alignment.centerRight, minWidth: sidebarWidth + 1, maxWidth: sidebarWidth + 1, child: child),
                    ),
                  ),
            child: Row(children: [
              SizedBox(width: sidebarWidth, child: sidebar),
              VerticalDivider(width: 1, color: c.divider),
            ]),
          ),
          Expanded(child: Material(color: c.bg, child: main)),
        ]),
        if (!_dockable) ...[
          Positioned.fill(
            child: IgnorePointer(
              ignoring: !_overlay,
              child: AnimatedOpacity(
                opacity: _overlay ? 1 : 0,
                duration: const Duration(milliseconds: 200),
                child: GestureDetector(onTap: _toggle, child: ColoredBox(color: Colors.black.withValues(alpha: 0.25))),
              ),
            ),
          ),
          AnimatedPositioned(
            duration: const Duration(milliseconds: 240),
            curve: _overlay ? Curves.easeOutCubic : Curves.easeInCubic,
            left: _overlay ? 0 : -sidebarWidth - 32,
            top: 0,
            bottom: 0,
            width: sidebarWidth,
            child: DecoratedBox(
              decoration: BoxDecoration(boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.2), blurRadius: 24)]),
              child: sidebar,
            ),
          ),
        ],
      ]),
    );
  }
}

/// 侧边栏：新会话、会话列表、底部四个入口
class Sidebar extends StatelessWidget {
  final VoidCallback onToggle;

  /// 点了任何入口（浮层模式下用来收起）
  final VoidCallback? onNavigate;

  /// 固定的「现在」（golden 测试用）
  final DateTime? now;

  const Sidebar({super.key, required this.onToggle, this.onNavigate, this.now});

  @override
  Widget build(BuildContext context) {
    final app = Scope.of<AppState>(context);
    final c = context.lc;
    final mac = LimonWindow.unifiedTitleBar;
    void nav(Destination d) {
      app.go(d);
      onNavigate?.call();
    }

    return Material(
      color: c.sidebar,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        WindowDragArea(
          child: Container(
            height: 52,
            padding: EdgeInsets.only(left: mac ? LimonWindow.macTrafficLightsWidth : 14, right: 8),
            child: Row(children: [
              if (!mac) Text('Limon', style: TextStyle(fontSize: c.body + 1, fontWeight: FontWeight.w700, color: c.text)),
              const Spacer(),
              LIconButton(LIcons.sidebar, tooltip: '收起侧边栏', onPressed: onToggle),
            ]),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
          child: _NavRow(
            icon: LIcons.newChat,
            label: '新会话',
            strong: true,
            onTap: () {
              app.newSession();
              onNavigate?.call();
            },
          ),
        ),
        Expanded(
          child: SessionList(
            inSidebar: true,
            now: now,
            selectedId: app.destination == Destination.chat ? app.currentKey : null,
            onOpen: (id) {
              app.openSession(id);
              onNavigate?.call();
            },
          ),
        ),
        Divider(height: 1, color: c.divider),
        Padding(
          padding: const EdgeInsets.all(8),
          child: Column(children: [
            _NavRow(icon: LIcons.worker, label: 'Worker', selected: app.destination == Destination.workers, onTap: () => nav(Destination.workers)),
            _NavRow(icon: LIcons.task, label: '定时任务', selected: app.destination == Destination.tasks, onTap: () => nav(Destination.tasks)),
            _NavRow(icon: LIcons.bell, label: '通知', badge: app.unread, selected: app.destination == Destination.notifications, onTap: () => nav(Destination.notifications)),
            _NavRow(icon: LIcons.settings, label: '设置', selected: app.destination == Destination.settings, onTap: () => nav(Destination.settings)),
          ]),
        ),
      ]),
    );
  }
}

class _NavRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final bool strong;
  final int badge;
  final VoidCallback onTap;
  const _NavRow({required this.icon, required this.label, required this.onTap, this.selected = false, this.strong = false, this.badge = 0});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Pressable(
      onTap: onTap,
      builder: (context, hovered, pressed) => Container(
        height: c.desktop ? 32 : 40,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: selected ? (c.dark ? c.hover : const Color(0xFFE9EBEE)) : (hovered || pressed ? c.hover.withValues(alpha: 0.7) : Colors.transparent),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(children: [
          Icon(icon, size: c.desktop ? 16 : 18, color: selected || strong ? c.text : c.text2),
          const SizedBox(width: 10),
          Expanded(child: Text(label, style: TextStyle(fontSize: c.body, color: c.text, fontWeight: strong || selected ? FontWeight.w500 : FontWeight.w400))),
          Badge0(badge),
        ]),
      ),
    );
  }
}
