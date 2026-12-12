// 窗口在手机宽度与宽屏之间切换（拖窗口、平板分屏、转屏、折叠屏展开）时，正在看的东西要跟过去，
// 不能留下一张盖在外壳上的整页（顶栏的侧边栏按钮点了没反应）。
import 'package:flutter_test/flutter_test.dart';
import 'package:limon/app.dart';
import 'package:limon/models/models.dart';
import 'package:limon/pages/settings_page.dart';
import 'package:limon/state/app_state.dart';
import 'package:limon/state/storage.dart';
import 'package:limon/ui/adaptive_shell.dart';
import 'package:material_ui/material_ui.dart';

AppState _state() {
  final s = AppState(storage: MemoryStorage(), appVersion: '1.0.0');
  s.phase = AppPhase.main;
  s.me = const Me(user: User(id: 'u1', username: 'alice', displayName: 'Alice'));
  s.sessions = [
    Session(id: 's1', title: '整理下载文件夹', updatedAt: DateTime(2026, 12, 9).millisecondsSinceEpoch),
    Session(id: 's2', title: '写一封请假邮件', updatedAt: DateTime(2026, 12, 8).millisecondsSinceEpoch),
  ];
  s.sessionsLoaded = true;
  return s;
}

Future<void> _size(WidgetTester t, Size size) async {
  t.view.physicalSize = size;
  await t.pump();
  await t.pump(); // 布局切换在下一帧把页面挪过去
  await t.pump(const Duration(milliseconds: 400));
}

void main() {
  setUp(() => SettingsHome.openSection = null);

  testWidgets('手机里打开的会话，拉成平板宽度后进主区，侧边栏按钮可用；再拉窄回到整页', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.padding = const FakeViewPadding(top: 40, bottom: 20);
    addTearDown(t.view.reset);
    final s = _state();
    await _size(t, const Size(390, 844));
    await t.pumpWidget(TickerMode(enabled: false, child: LimonApp(state: s, desktop: false)));
    await t.pump();

    await t.tap(find.text('写一封请假邮件'));
    await t.pump(const Duration(milliseconds: 500));
    expect(PhoneRoute.active.map((r) => r.session), ['s2']);

    // 平板竖屏宽度：侧边栏是浮层
    await _size(t, const Size(820, 1180));
    expect(PhoneRoute.active.where((r) => r.isActive), isEmpty, reason: '整页收掉');
    expect(s.destination, Destination.chat);
    expect(s.currentKey, 's2', reason: '主区接着显示这个会话');
    final btn = find.byTooltip('显示侧边栏');
    expect(btn, findsOneWidget);
    await t.tap(btn);
    await t.pump(const Duration(milliseconds: 400));
    // 侧边栏顶部让开状态栏
    final newChat = t.getTopLeft(find.text('新会话').last);
    expect(newChat.dy, greaterThanOrEqualTo(40 + 52));

    // 再拉回手机宽度：会话以整页打开
    await _size(t, const Size(390, 844));
    expect(PhoneRoute.active.where((r) => r.isActive).map((r) => r.session), ['s2']);

    // 返回到列表后拉宽：主区是新会话，不是刚才那个
    PhoneRoute.active.lastWhere((r) => r.isActive).navigator!.pop();
    await t.pump(const Duration(milliseconds: 500));
    await _size(t, const Size(1280, 800));
    expect(s.currentKey, startsWith('new:'));
    expect(PhoneRoute.active.where((r) => r.isActive), isEmpty);
  });

  testWidgets('手机里打开的通知整页，拉宽后变成侧边栏的通知页', (t) async {
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final s = _state();
    await _size(t, const Size(390, 844));
    await t.pumpWidget(TickerMode(enabled: false, child: LimonApp(state: s, desktop: false)));
    await t.pump();
    await t.tap(find.byTooltip('通知'));
    await t.pump(const Duration(milliseconds: 500));
    expect(PhoneRoute.active.single.dest, Destination.notifications);
    await _size(t, const Size(1280, 800));
    expect(PhoneRoute.active.where((r) => r.isActive), isEmpty);
    expect(s.destination, Destination.notifications);
  });

  testWidgets('设置的二级页在两种布局之间跟过去', (t) async {
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final s = _state();
    await _size(t, const Size(390, 844));
    await t.pumpWidget(TickerMode(enabled: false, child: LimonApp(state: s, desktop: false)));
    await t.pump();
    await t.tap(find.text('设置').last);
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.text('外观'));
    await t.pump(const Duration(milliseconds: 500));
    expect(SettingsHome.openSection, SettingsSection.appearance);
    await _size(t, const Size(1280, 800));
    expect(s.destination, Destination.settings);
    expect(SettingsHome.openSection, SettingsSection.appearance, reason: '宽屏右栏接着显示外观');
    await _size(t, const Size(390, 844));
    expect(find.text('主题'), findsWidgets, reason: '拉窄后直接回到外观页');
  });
}
