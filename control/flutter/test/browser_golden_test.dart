// 内置浏览器界面 golden（docs/browser.md 2）：桌面会话右侧面板（AI 操作条 + 网站授权条 + 标签条）、
// 手机全屏浏览器页（AI 操作条 + 网页弹窗条）、手机对话页顶部「AI 正在使用浏览器」提示。浅色、深色各一张。
// 网页区在测试里没有 WebView，用一个画出来的示例网页代替。
// 生成：flutter test --update-goldens test/browser_golden_test.dart（图在 test/goldens/phase4_browser/）。
@Tags(['golden'])
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:limon/app.dart';
import 'package:limon/platform/browser/browser_controller.dart';
import 'package:limon/platform/browser/browser_view.dart';
import 'package:limon/state/app_state.dart';
import 'package:limon/state/storage.dart';
import 'package:limon/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

const testFont = 'LimonTestSans';
const phone = Size(390, 844);
const desktop = Size(1280, 800);

Future<void> _loadFonts() async {
  final lucide = FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'));
  await lucide.load();
  for (final p in ['/System/Library/Fonts/Hiragino Sans GB.ttc', '/System/Library/Fonts/STHeiti Medium.ttc']) {
    final f = File(p);
    if (f.existsSync()) {
      final l = FontLoader(testFont)..addFont(f.readAsBytes().then((b) => ByteData.view(b.buffer)));
      await l.load();
      break;
    }
  }
}

class _Tab extends BrowserTab {
  _Tab(String t, String u, {bool loading = false}) {
    title = t;
    url = u;
    canBack = true;
    this.loading = loading;
    progress = 0.6;
  }
  @override
  Future<void> load(String url) async {}
  @override
  Future<void> goBack() async {}
  @override
  Future<void> goForward() async {}
  @override
  Future<void> reload() async {}
  @override
  Future<void> stopLoading() async {}
  @override
  Future<String?> historyUrl(int delta) async => null;
  @override
  Future<String> exec(String json) async => '{"ok":true,"text":""}';
  @override
  Future<Uint8List?> screenshot() async => null;
}

/// 画出来的示例网页（网页本身总是浅色）
class _MockPage extends StatelessWidget {
  const _MockPage();

  @override
  Widget build(BuildContext context) {
    const text = Color(0xFF1F2328);
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.all(24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('北京今日天气', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: text)),
        const SizedBox(height: 12),
        const Text('晴转多云  -3℃ ~ 6℃  北风 3 级', style: TextStyle(fontSize: 16, color: text)),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(border: Border.all(color: const Color(0xFF5AD94C), width: 3), borderRadius: BorderRadius.circular(8)),
          child: const Text('查看未来 7 天', style: TextStyle(fontSize: 15, color: Color(0xFF1A73E8))),
        ),
        const SizedBox(height: 20),
        for (final l in ['空气质量 良  AQI 62', '紫外线 弱', '穿衣 建议穿羽绒服'])
          Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(l, style: const TextStyle(fontSize: 15, color: Color(0xFF6B7280)))),
      ]),
    );
  }
}

AppState _state(bool dark) {
  final s = AppState(storage: MemoryStorage(), appVersion: '1.0.0');
  s.phase = AppPhase.main;
  s.theme = dark ? ThemePref.dark : ThemePref.light;
  return s;
}

BrowserController _browser(AppState s, {bool prompt = false, bool dialog = false}) {
  final b = BrowserController(app: s, mobile: false, createTab: (c, {windowId}) => _Tab('', ''), send: (m, p, body) async => {});
  b.tabs.addAll([_Tab('北京今日天气 - 天气预报', 'https://www.weather.com.cn/weather/101010100.shtml', loading: true), _Tab('百度一下，你就知道', 'https://www.baidu.com/')]);
  b.current = 0;
  b.panelOpen = true;
  b.active = const ActiveCall('c1', 's1', '打开天气网站查看北京今天的天气');
  if (prompt) b.prompt = PermissionPrompt('weather.com.cn', 's1');
  if (dialog) b.dialog = PendingDialog('confirm', '确定要离开此页面吗？你填写的内容可能不会保存。', '');
  BrowserController.instance = b;
  return b;
}

Future<void> _shot(WidgetTester t, AppState s, Widget home, Size size, String name, {required bool isDesktop}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(TickerMode(enabled: false, child: LimonApp(state: s, desktop: isDesktop, fontFamily: testFont, fontFallback: const [testFont], home: home)));
  await t.pump(const Duration(milliseconds: 100));
  await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/phase4_browser/$name.png'));
}

/// 桌面：左边对话（示意）、右边浏览器面板
class _DesktopFrame extends StatelessWidget {
  final BrowserController b;
  const _DesktopFrame(this.b);

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Material(
      color: c.bg,
      child: Row(children: [
        Expanded(
          child: Column(children: [
            LTopBar(titleText: '北京天气', actions: [LIconButton(LIcons.globe, tooltip: '浏览器', selected: true, onPressed: () {}), LIconButton(LIcons.sessionSettings, onPressed: () {})]),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(color: c.bg2, borderRadius: BorderRadius.circular(16)),
                    child: Text('帮我看看北京今天的天气', style: TextStyle(fontSize: c.body, color: c.text)),
                  ),
                ),
              ),
            ),
          ]),
        ),
        VerticalDivider(width: 1, color: c.divider),
        SizedBox(width: 560, child: BrowserPanel(controller: b, onClose: () {}, content: const _MockPage())),
      ]),
    );
  }
}

/// 手机对话页（示意）顶部的提示
class _PhoneChat extends StatelessWidget {
  const _PhoneChat();

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Material(
      color: c.bg,
      child: Column(children: [
        LTopBar(titleText: '北京天气', centerTitle: true, actions: [LIconButton(LIcons.globe, tooltip: '浏览器', onPressed: () {})]),
        const BrowserAiTip(),
        const Expanded(child: SizedBox()),
      ]),
    );
  }
}

void main() {
  setUpAll(_loadFonts);
  tearDown(() => BrowserController.instance = null);

  for (final dark in [false, true]) {
    final suffix = dark ? 'dark' : 'light';

    testWidgets('浏览器面板 桌面 $suffix', (t) async {
      final s = _state(dark);
      final b = _browser(s, prompt: true);
      await _shot(t, s, _DesktopFrame(b), desktop, 'browser_desktop_$suffix', isDesktop: true);
    });

    testWidgets('浏览器页 手机 $suffix', (t) async {
      final s = _state(dark);
      final b = _browser(s, dialog: true);
      b.tabs.removeLast();
      await _shot(
        t,
        s,
        Builder(builder: (context) => Material(color: context.lc.bg, child: BrowserPanel(controller: b, onClose: () {}, closeIcon: LIcons.chevronDown, closeTooltip: '收起', content: const _MockPage()))),
        phone,
        'browser_phone_$suffix',
        isDesktop: false,
      );
    });
  }

  testWidgets('对话页「AI 想访问」提示 手机', (t) async {
    final s = _state(false);
    _browser(s, prompt: true);
    await _shot(t, s, const _PhoneChat(), phone, 'browser_tip_phone_light', isDesktop: false);
  });
}
