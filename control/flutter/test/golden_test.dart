// 页面 golden：登录、会话列表、会话页（各种消息块）、新会话空白页；手机 390×844 与桌面 1280×800，浅深各一张。
// 生成：flutter test --update-goldens test/golden_test.dart（图在 test/goldens/）。
// 字体：Lucide 从包里加载，中文与等宽用 macOS 系统字体（只在 macOS 上生成 / 比对）。
@Tags(['golden'])
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:limon/app.dart';
import 'package:limon/models/models.dart';
import 'package:limon/pages/session_page.dart';
import 'package:limon/state/app_state.dart';
import 'package:limon/state/session_controller.dart';
import 'package:limon/state/storage.dart';
import 'package:limon/ui/format.dart';
import 'package:material_ui/material_ui.dart';

const testFont = 'LimonTestSans';

Future<void> _loadFonts() async {
  final lucide = FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'));
  await lucide.load();
  Future<void> sys(String family, List<String> paths) async {
    for (final p in paths) {
      final f = File(p);
      if (f.existsSync()) {
        final l = FontLoader(family)..addFont(f.readAsBytes().then((b) => ByteData.view(b.buffer)));
        await l.load();
        return;
      }
    }
  }

  await sys(testFont, ['/System/Library/Fonts/Hiragino Sans GB.ttc', '/System/Library/Fonts/STHeiti Medium.ttc']);
  await sys('Menlo', ['/System/Library/Fonts/Menlo.ttc']);
}

final now = DateTime(2026, 12, 9, 15, 30);
int ago({int days = 0, int minutes = 0}) => now.subtract(Duration(days: days, minutes: minutes)).millisecondsSinceEpoch;

const pid = 'p1';

AppState _state() {
  final s = AppState(storage: MemoryStorage(), appVersion: '1.0.0');
  s.phase = AppPhase.main;
  s.me = const Me(user: User(id: 'u1', username: 'alice', displayName: 'Alice'));
  s.serverInfo = const ServerInfo(product: 'limon', version: '0.9.3');
  s.unread = 3;
  s.workers = const [
    WorkerInfo(id: 'w1', name: 'MacBook Pro', online: true, os: 'macos'),
    WorkerInfo(id: 'w2', name: '办公室台式机', online: false, os: 'windows'),
  ];
  s.models = const [
    ModelInfo(providerId: pid, providerName: 'OpenCode Go', modelId: 'kimi-k2', name: 'Kimi K2', vision: false),
    ModelInfo(providerId: pid, providerName: 'OpenCode Go', modelId: 'glm-4.6v', name: 'GLM 4.6V', vision: true),
  ];
  s.sessions = [
    Session(id: 's0', title: '每周磁盘巡检', pinned: true, updatedAt: ago(days: 3), workers: const ['w1'], source: 'task', model: const ModelRef(pid, 'kimi-k2')),
    Session(id: 's1', title: '整理下载文件夹并按类型归档', updatedAt: ago(minutes: 5), workers: const ['w1', 'w2'], status: SessionStatus.running, model: const ModelRef(pid, 'kimi-k2')),
    Session(id: 's2', title: '清理 Docker 镜像', updatedAt: ago(minutes: 90), workers: const ['w1'], status: SessionStatus.waitingConfirm, model: const ModelRef(pid, 'kimi-k2')),
    Session(id: 's3', title: '写一封请假邮件', updatedAt: ago(days: 1, minutes: 30), model: const ModelRef(pid, 'kimi-k2')),
    Session(id: 's4', title: '部署脚本报错排查', updatedAt: ago(days: 3), workers: const ['w2'], status: SessionStatus.error, model: const ModelRef(pid, 'kimi-k2')),
    Session(id: 's5', title: '翻译产品说明', updatedAt: ago(days: 20), agentId: 'a1', model: const ModelRef(pid, 'kimi-k2')),
  ];
  s.sessionsLoaded = true;
  return s;
}

/// 会话页：用户消息、notice、工具步骤组（展开一个）、流式中的回复、确认卡片、出错条
SessionController _chat(AppState s) {
  s.currentKey = 's1';
  final c = s.controller('s1');
  c.loaded = true;
  c.busy = true;
  c.messages = [
    Message(id: 'm1', seq: 1, role: MsgRole.user, text: '帮我整理一下下载文件夹，按类型归档', createdAt: ago(minutes: 8)),
    Message(id: 'm3', seq: 3, role: MsgRole.notice, text: '已引用 worker MacBook Pro', createdAt: ago(minutes: 8)),
    Message(id: 'm4', seq: 4, role: MsgRole.assistant, toolCalls: const [
      ToolCall(id: 'c1', name: 'list_dir', arguments: '{"worker":"MacBook Pro","path":"~/Downloads"}', summary: '列出目录 ~/Downloads', workerId: 'w1'),
      ToolCall(id: 'c2', name: 'run_command', arguments: '{"worker":"MacBook Pro","command":"mkdir -p ~/Downloads/{图片,文档,安装包}"}', summary: 'mkdir -p ~/Downloads/{图片,文档,安装包}', workerId: 'w1'),
      ToolCall(id: 'c3', name: 'move_path', arguments: '{"from":"~/Downloads/*.dmg","to":"~/Downloads/安装包"}', summary: '~/Downloads/*.dmg → 安装包', workerId: 'w1'),
    ], createdAt: ago(minutes: 7)),
    Message(id: 'm5', seq: 5, role: MsgRole.tool, toolCallId: 'c1', toolName: 'list_dir', ok: true, text: '报价单.pdf\n截图 2026-12-08.png\nDocker.dmg\n会议纪要.docx', createdAt: ago(minutes: 7)),
    Message(id: 'm6', seq: 6, role: MsgRole.tool, toolCallId: 'c2', toolName: 'run_command', ok: true, text: '', createdAt: ago(minutes: 7)),
    Message(id: 'q1', role: MsgRole.user, text: '安装包先别删，放到「旧版本」里', createdAt: ago(minutes: 1), queued: true, steer: true),
  ];
  c.running['c3'] = StepStatus.running;
  c.live
    ..runId = 'r1'
    ..text = '图片和文档已经建好了文件夹，正在移动安装包';
  c.confirms.add(ConfirmEntry(const ConfirmInfo(id: 'cf1', kind: 'danger', tool: 'delete_path', workerId: 'w1', summary: 'rm ~/Downloads/旧版本/*.dmg', reason: '删除 3 个旧版本安装包，共 1.2 GB')));
  c.error = '模型服务暂时不可用，请稍后再试';
  c.workers = const ['w1', 'w2'];
  c.model = const ModelRef(pid, 'kimi-k2');
  c.permission = Permission.confirm;
  return c;
}

Future<void> _shot(WidgetTester t, {required Widget app, required Size size, required String name, Future<void> Function(WidgetTester t)? before, bool animate = false}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(TickerMode(enabled: animate, child: app));
  if (before != null) await before(t);
  // 图片（柠檬宝宝）要在真实异步里解码
  await t.runAsync(() async {
    for (final e in find.byType(Image).evaluate()) {
      await precacheImage((e.widget as Image).image, e);
    }
  });
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 50));
  await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/$name.png'));
}

LimonApp _app(AppState s, {required bool desktop, required bool dark, Widget? home}) {
  s.theme = dark ? ThemePref.dark : ThemePref.light;
  return LimonApp(state: s, desktop: desktop, fontFamily: testFont, fontFallback: const [testFont], home: home);
}

void main() {
  setUpAll(() async {
    limonNow = () => now;
    await _loadFonts();
  });

  const phone = Size(390, 844);
  const desktop = Size(1280, 800);

  for (final dark in [false, true]) {
    final mode = dark ? 'dark' : 'light';

    testWidgets('登录 手机 $mode', (t) async {
      final s = AppState(storage: MemoryStorage(values: {'servers': '["192.168.1.20:8443#sha256-9f2c"]', 'last_username': 'alice'}));
      s.phase = AppPhase.login;
      await _shot(t, app: _app(s, desktop: false, dark: dark), size: phone, name: 'login_phone_$mode');
    });

    testWidgets('登录 桌面 $mode', (t) async {
      final s = AppState(storage: MemoryStorage());
      s.phase = AppPhase.login;
      await _shot(t, app: _app(s, desktop: true, dark: dark), size: desktop, name: 'login_desktop_$mode');
    });

    testWidgets('会话列表 手机 $mode', (t) async {
      final s = _state();
      await _shot(t, app: _app(s, desktop: false, dark: dark), size: phone, name: 'session_list_phone_$mode');
    });

    testWidgets('会话页 手机 $mode', (t) async {
      final s = _state();
      _chat(s);
      await _shot(t, app: _app(s, desktop: false, dark: dark, home: _PhoneSession(s)), size: phone, name: 'session_phone_$mode');
    });

    testWidgets('会话页（含侧边栏会话列表）桌面 $mode', (t) async {
      final s = _state();
      _chat(s);
      await _shot(t, app: _app(s, desktop: true, dark: dark), size: desktop, name: 'session_desktop_$mode');
    });

    testWidgets('新会话 手机 $mode', (t) async {
      final s = _state();
      final k = s.newKey();
      await _shot(t, app: _app(s, desktop: false, dark: dark, home: _PhoneSession(s, key0: k)), size: phone, name: 'new_session_phone_$mode');
    });

    testWidgets('平板竖屏 侧边栏浮层 有状态栏 $mode', (t) async {
      // 安卓平板：状态栏 32、底部手势条 20 盖在窗口上，侧边栏顶部与底部都要让开
      t.view.padding = const FakeViewPadding(top: 32, bottom: 20);
      final s = _state();
      _chat(s);
      await _shot(t, app: _app(s, desktop: false, dark: dark), size: const Size(820, 1180), name: 'tablet_sidebar_$mode', animate: true, before: (t) async {
        await t.tap(find.byTooltip('显示侧边栏'));
        for (var i = 0; i < 20; i++) {
          await t.pump(const Duration(milliseconds: 30));
        }
      });
    });

    testWidgets('新会话 桌面 $mode', (t) async {
      final s = _state();
      s.currentKey = s.newKey();
      await _shot(t, app: _app(s, desktop: true, dark: dark), size: desktop, name: 'new_session_desktop_$mode');
    });
  }
}

/// 手机上压栈打开的会话页（外壳之外单独显示）
class _PhoneSession extends StatelessWidget {
  final AppState s;
  final String? key0;
  const _PhoneSession(this.s, {this.key0});

  @override
  Widget build(BuildContext context) => Material(child: SessionPage(sessionKey: key0 ?? 's1'));
}
