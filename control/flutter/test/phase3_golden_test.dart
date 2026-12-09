// 第 3 阶段页面 golden：Worker、定时任务、通知、设置（各栏目）、智能体、Skills、记忆、指令、MCP、两步验证、
// 会话设置面板、文件浏览器、新会话的智能体选择。手机 390×844 与桌面 1280×800 浅色各一张，另有 3 页深色。
// 生成：flutter test --update-goldens test/phase3_golden_test.dart（图在 test/goldens/phase3/）。
// 字体同 golden_test.dart：Lucide 从包里加载，中文与等宽用 macOS 系统字体。
@Tags(['golden'])
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:limon/app.dart';
import 'package:limon/models/models.dart';
import 'package:limon/pages/agents_page.dart';
import 'package:limon/pages/file_browser.dart';
import 'package:limon/pages/kit.dart';
import 'package:limon/pages/memory_page.dart';
import 'package:limon/pages/notifications_page.dart';
import 'package:limon/pages/session_settings.dart';
import 'package:limon/pages/settings_page.dart';
import 'package:limon/pages/skills_page.dart';
import 'package:limon/pages/tasks_page.dart';
import 'package:limon/pages/workers_page.dart';
import 'package:limon/state/app_state.dart';
import 'package:limon/state/storage.dart';
import 'package:limon/ui/adaptive_shell.dart';
import 'package:limon/ui/widgets.dart';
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
int later({int days = 0, int minutes = 0}) => now.add(Duration(days: days, minutes: minutes)).millisecondsSinceEpoch;

const pid = 'p1';
const phone = Size(390, 844);
const desktop = Size(1280, 800);

final agents = [
  AgentDef(id: 'g1', scope: 'global', input: AgentInput(name: '翻译', icon: 'languages', color: 'blue', description: '中英日互译，保留格式')),
  AgentDef(
    id: 'a1',
    editable: true,
    input: AgentInput(
      name: '运维助手',
      icon: 'server',
      color: 'green',
      description: '巡检磁盘、清理镜像、看日志',
      prompt: '你是我的运维助手。操作前先说明要做什么，删除类操作一律先列清单。',
      model: const ModelRef(pid, 'kimi-k2'),
      permission: Permission.confirm,
      workers: ['w1'],
      greeting: '今天要检查哪台机器？',
      examples: ['看看 MacBook 的磁盘空间', '清理 30 天前的 Docker 镜像'],
    ),
  ),
  AgentDef(id: 'a2', editable: true, input: AgentInput(name: '读书笔记', icon: 'book-open', color: 'orange', description: '整理摘录，生成卡片')),
];

AppState _state() {
  final s = AppState(storage: MemoryStorage(), appVersion: '1.0.0');
  s.phase = AppPhase.main;
  s.me = const Me(
    user: User(id: 'u1', username: 'alice', displayName: 'Alice', email: 'alice@example.com'),
    security: SecurityInfo(totpEnabled: true, twofaMode: 'launch', launchMethod: 'totp', lockAfterS: 300),
    webSearchAvailable: true,
  );
  s.serverInfo = const ServerInfo(product: 'limon', version: '0.9.3');
  s.unread = 2;
  s.workers = [
    WorkerInfo(id: 'w1', name: 'MacBook Pro', online: true, os: 'macos', hostname: 'alice-mbp', arch: 'arm64', version: '0.9.3', hasGui: true, mcpCount: 2, lastSeen: ago()),
    WorkerInfo(id: 'w2', name: '办公室台式机', online: false, os: 'windows', hostname: 'DESKTOP-7K2', arch: 'amd64', version: '0.9.1', hasGui: true, lastSeen: ago(days: 2)),
    WorkerInfo(id: 'w3', name: 'NAS', online: true, os: 'linux', hostname: 'nas', arch: 'amd64', version: '0.9.3', maxPermission: Permission.confirm, lastSeen: ago()),
  ];
  s.models = const [
    ModelInfo(providerId: pid, providerName: 'OpenCode Go', modelId: 'kimi-k2', name: 'Kimi K2', reasoning: true, efforts: ['low', 'medium', 'high']),
    ModelInfo(providerId: pid, providerName: 'OpenCode Go', modelId: 'glm-4.6v', name: 'GLM 4.6V', vision: true),
  ];
  s.agents = agents;
  s.agentsLoaded = true;
  s.sessionsLoaded = true;
  return s;
}

const mcpWorker = [
  McpServer(
    id: 'm1',
    scope: 'worker',
    workerId: 'w1',
    name: 'filesystem',
    command: 'npx',
    args: ['-y', '@modelcontextprotocol/server-filesystem', '/Users/alice'],
    status: McpStatus(state: 'running', tools: [McpTool('read_file', ''), McpTool('write_file', ''), McpTool('list_directory', '')]),
  ),
  McpServer(id: 'm2', scope: 'worker', workerId: 'w1', name: 'playwright', command: 'npx', args: ['@playwright/mcp'], status: McpStatus(state: 'error', error: '找不到命令 npx')),
  McpServer(id: 'm3', scope: 'worker', workerId: 'w1', name: 'sqlite', enabled: false, command: 'uvx', args: ['mcp-server-sqlite']),
];

const mcpServer = [
  McpServer(id: 's1', scope: 'global', name: '高德地图', transport: 'http', url: 'https://mcp.amap.com/mcp', status: McpStatus(state: 'running', tools: [McpTool('geo', ''), McpTool('weather', '')])),
  McpServer(id: 's2', scope: 'user', name: 'Notion', transport: 'http', url: 'https://mcp.notion.com/mcp', status: McpStatus(state: 'running', tools: [McpTool('search', '')])),
];

final tasks = [
  LimonTask(
    id: 't1',
    name: '每周磁盘巡检',
    workers: const ['w1', 'w3'],
    schedule: const {'kind': 'cron', 'expr': '0 9 * * 1', 'tz': 'Asia/Shanghai'},
    nextRunAt: later(days: 6),
    lastRun: TaskRun(id: 'r1', status: 'success', startedAt: ago(days: 1), finishedAt: ago(days: 1), sessionId: 's9'),
    raw: const {
      'id': 't1',
      'name': '每周磁盘巡检',
      'workers': ['w1', 'w3'],
      'model': {'provider_id': pid, 'model_id': 'kimi-k2'},
      'prompt': '检查每台电脑的磁盘剩余空间，低于 15% 的列出占用最大的 10 个目录。',
      'permission': 'confirm',
      'disabled_mcp': ['m3'],
      'schedule': {'kind': 'cron', 'expr': '0 9 * * 1', 'tz': 'Asia/Shanghai'},
      'missed': 'catch_up',
      'reuse_session': false,
      'notify': {'on_success': false, 'on_failure': true},
      'enabled': true,
    },
  ),
  LimonTask(id: 't2', name: '每天备份 Notion', workers: const [], schedule: const {'kind': 'cron', 'expr': '30 23 * * *'}, nextRunAt: later(minutes: 480), lastRun: TaskRun(id: 'r2', status: 'failed', startedAt: ago(days: 1), error: '连接超时')),
  LimonTask(id: 't3', name: '清理下载文件夹', workers: const ['w1'], enabled: false, schedule: const {'kind': 'interval', 'minutes': 360}),
];

final runs = [
  TaskRun(id: 'r1', status: 'success', startedAt: ago(days: 1), finishedAt: ago(days: 1), sessionId: 's9', summary: '2 台电脑空间充足，NAS 剩余 12%'),
  TaskRun(id: 'r0', status: 'failed', startedAt: ago(days: 8), finishedAt: ago(days: 8), error: 'NAS 不在线'),
  TaskRun(id: 'rx', status: 'skipped', startedAt: ago(days: 15)),
];

final notifications = [
  LimonNotification(id: 'n1', kind: 'confirm', title: '「清理 Docker 镜像」需要确认', body: 'docker image prune -a', sessionId: 's2', createdAt: ago(minutes: 3)),
  LimonNotification(id: 'n2', kind: 'task_failed', title: '每天备份 Notion 失败', body: '连接超时', sessionId: 's8', createdAt: ago(minutes: 400)),
  LimonNotification(id: 'n3', kind: 'task_done', title: '每周磁盘巡检完成', body: '2 台电脑空间充足，NAS 剩余 12%', sessionId: 's9', read: true, createdAt: ago(days: 1)),
  LimonNotification(id: 'n4', kind: 'session_error', title: '「部署脚本报错排查」出错', body: '模型服务暂时不可用', sessionId: 's4', read: true, createdAt: ago(days: 3)),
];

final skills = [
  const Skill(id: 'k1', scope: 'global', name: 'pdf', title: 'PDF 处理', description: '读取、合并、拆分 PDF，提取表格', files: [SkillFile('scripts/merge.py', 2048)]),
  const Skill(id: 'k2', name: 'weekly-report', title: '周报', description: '按「本周完成 / 下周计划 / 风险」三段写周报', editable: true, body: _skillBody, files: [SkillFile('template.md', 812), SkillFile('examples/2026-w48.md', 3400)]),
  const Skill(id: 'k3', name: 'invoice', title: '发票整理', description: '把发票 PDF 重命名为 日期-金额-抬头', enabled: false, editable: true),
];

const _skillBody = '''# 周报

按下面三段写，每段不超过 5 条：

1. **本周完成**：带上链接或文件路径
2. **下周计划**
3. **风险**：没有就写「无」

```markdown
## 本周完成
- ...
```
''';

final memories = [
  MemoryItem(id: 'e1', type: 'user', title: '常用语言是中文', content: '回答默认用中文，代码注释也用中文。', pinned: true, source: 'manual', updatedAt: ago(days: 10)),
  MemoryItem(id: 'e2', type: 'project', title: 'limon 的服务器在家里 NAS 上', content: '地址 192.168.1.20:8443，Docker 部署，数据目录 /volume1/limon。', agentId: 'a1', source: 'model', updatedAt: ago(days: 2)),
  MemoryItem(id: 'e3', type: 'feedback', title: '删除文件前先列清单', content: '任何删除操作先列出要删的文件和总大小，等确认。', source: 'background', updatedAt: ago(minutes: 90)),
];

class _Host extends StatelessWidget {
  final bool phone;
  final Widget child;
  const _Host(this.child, {required this.phone});

  @override
  Widget build(BuildContext context) => Material(
        child: ShellScope(
          info: ShellInfo(width: MediaQuery.sizeOf(context).width, phone: phone, sidebarDocked: !phone),
          child: SubNavigator(root: (_) => child),
        ),
      );
}

LimonApp _app(AppState s, {required bool desktop, bool dark = false, Widget? home}) {
  s.theme = dark ? ThemePref.dark : ThemePref.light;
  return LimonApp(state: s, desktop: desktop, fontFamily: testFont, fontFallback: const [testFont], home: home);
}

Future<void> _pump(WidgetTester t, Widget app, Size size, {bool tickers = false}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(TickerMode(enabled: tickers, child: app));
  await t.runAsync(() async {
    for (final e in find.byType(Image).evaluate()) {
      await precacheImage((e.widget as Image).image, e);
    }
  });
  await t.pump(const Duration(milliseconds: 50));
}

Future<void> _match(WidgetTester t, String name) async {
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 400));
  await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/phase3/$name.png'));
}

/// 页面截图（[body] 放进带栏目导航的宿主）
Future<void> _page(WidgetTester t, String name, Widget body, {required bool isPhone, bool dark = false, AppState? s}) async {
  final st = s ?? _state();
  await _pump(t, _app(st, desktop: !isPhone, dark: dark, home: _Host(body, phone: isPhone)), isPhone ? phone : desktop);
  await _match(t, '${name}_${isPhone ? 'phone' : 'desktop'}${dark ? '_dark' : ''}');
}

/// 编辑页截图：先显示 [under]，再用 openEditor 打开（手机全屏、宽屏对话框）
Future<void> _editor(WidgetTester t, String name, Widget under, WidgetBuilder editor, {required bool isPhone, bool dark = false, double width = 640}) async {
  final st = _state();
  await _pump(t, _app(st, desktop: !isPhone, dark: dark, home: _Host(under, phone: isPhone)), isPhone ? phone : desktop, tickers: true);
  final ctx = t.element(find.byType(SubPage).first);
  openEditor<void>(ctx, editor, width: width);
  // 打开动画走完
  for (var i = 0; i < 12; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  await t.runAsync(() async {
    for (final e in find.byType(Image).evaluate()) {
      await precacheImage((e.widget as Image).image, e);
    }
  });
  await _match(t, '${name}_${isPhone ? 'phone' : 'desktop'}${dark ? '_dark' : ''}');
}

void main() {
  setUpAll(() async {
    limonNow = () => now;
    await _loadFonts();
  });

  for (final isPhone in [true, false]) {
    final d = isPhone ? '手机' : '桌面';

    // ---------------- Worker ----------------
    testWidgets('Worker 列表 $d', (t) async {
      final s = _state()..destination = Destination.workers;
      await _pump(t, _app(s, desktop: !isPhone), isPhone ? phone : desktop);
      await _match(t, 'workers_${isPhone ? 'phone' : 'desktop'}');
    });

    testWidgets('Worker 详情 $d', (t) async {
      await _page(t, 'worker_detail', const WorkerDetailView(id: 'w1', initialMcp: mcpWorker), isPhone: isPhone);
    });

    testWidgets('MCP 表单 $d', (t) async {
      await _editor(t, 'mcp_form', const WorkerDetailView(id: 'w1', initialMcp: mcpWorker),
          (_) => McpForm(title: '编辑 MCP', httpOnly: false, initial: mcpWorker.first, onSave: (_) async {}),
          isPhone: isPhone, width: 560);
    });

    testWidgets('我的 MCP $d', (t) async {
      await _page(t, 'my_mcp', const MyMcpView(initial: mcpServer), isPhone: isPhone);
    });

    // ---------------- 定时任务 ----------------
    testWidgets('定时任务列表 $d', (t) async {
      await _page(t, 'tasks', TaskListView(initial: tasks), isPhone: isPhone);
    });

    testWidgets('定时任务编辑 $d', (t) async {
      await _editor(
        t,
        'task_edit',
        TaskListView(initial: tasks),
        (_) => TaskEditView(task: tasks.first, initialRuns: runs, initialMcp: const [McpChoice('s1', '高德地图', null, true), McpChoice('m1', 'filesystem', 'w1', true), McpChoice('m3', 'sqlite', 'w1', true)]),
        isPhone: isPhone,
        width: 680,
      );
    });

    // ---------------- 通知 ----------------
    testWidgets('通知 $d', (t) async {
      await _page(t, 'notifications', NotificationListView(initial: notifications), isPhone: isPhone);
    });

    // ---------------- 设置 ----------------
    testWidgets('设置 $d', (t) async {
      if (isPhone) {
        final s = _state()..destination = Destination.settings;
        await _pump(t, _app(s, desktop: false), phone);
        await _match(t, 'settings_phone');
      } else {
        final s = _state()..destination = Destination.settings;
        await _pump(t, _app(s, desktop: true), desktop);
        await _match(t, 'settings_desktop');
      }
    });

    testWidgets('智能体 $d', (t) async {
      await _page(t, 'agents', const AgentsView(), isPhone: isPhone);
    });

    testWidgets('智能体编辑 $d', (t) async {
      await _editor(t, 'agent_edit', const AgentsView(), (_) => AgentEditView(agent: agents[1], initialMcp: mcpServer, initialSkills: skills), isPhone: isPhone, width: 680);
    });

    testWidgets('Skills $d', (t) async {
      await _page(t, 'skills', SkillsView(initial: skills), isPhone: isPhone);
    });

    testWidgets('Skill 编辑（预览）$d', (t) async {
      await _editor(t, 'skill_edit', SkillsView(initial: skills), (_) => SkillEditView(skill: skills[1], preview: true), isPhone: isPhone, width: 720);
    });

    testWidgets('记忆 $d', (t) async {
      await _page(t, 'memories', MemoriesView(initial: memories, initialSettings: const MemorySettingsInfo(serverBackground: false)), isPhone: isPhone);
    });

    testWidgets('记忆编辑 $d', (t) async {
      await _editor(t, 'memory_edit', MemoriesView(initial: memories, initialSettings: const MemorySettingsInfo()), (_) => MemoryEditView(item: memories[1]), isPhone: isPhone, width: 560);
    });

    testWidgets('指令 $d', (t) async {
      await _page(t, 'instructions', const InstructionsView(initial: '回答尽量简短，先给结论。\n我在北京，用公制单位和 24 小时制。\n代码用 Go 和 Dart，注释写中文。'), isPhone: isPhone);
    });

    testWidgets('两步验证 二维码 $d', (t) async {
      await _editor(t, 'totp_setup', const SubPage(title: '账号与安全', children: [AccountGroup(), SecurityGroup()]),
          (_) => const TotpSetupEditor(secret: 'JBSWY3DPEHPK3PXPJBSWY3DP', otpauthUrl: 'otpauth://totp/Limon:alice?secret=JBSWY3DPEHPK3PXPJBSWY3DP&issuer=Limon'),
          isPhone: isPhone, width: 480);
    });

    testWidgets('两步验证 恢复码 $d', (t) async {
      await _editor(t, 'totp_codes', const SubPage(title: '账号与安全', children: [AccountGroup(), SecurityGroup()]),
          (_) => const TotpSetupEditor(recoveryCodes: ['7KQ2-M9XD', 'P4TR-8WZN', 'H6VJ-3CYB', 'D2LF-Q7GS', 'X9NE-5RKA', 'B3WU-6HTM', 'R8ZC-2PDV', 'F5YQ-9JLE', 'K1MS-4XGN', 'T6PB-7EWR']),
          isPhone: isPhone, width: 480);
    });

    testWidgets('登录的设备 $d', (t) async {
      await _page(
        t,
        'devices',
        DevicesView(initial: [
          TokenInfo(id: 'tk1', deviceName: 'Alice 的 MacBook Pro', platform: 'macos', lastIp: '192.168.1.8', lastSeen: ago(), current: true),
          TokenInfo(id: 'tk2', deviceName: 'iPhone 17', platform: 'ios', lastIp: '10.0.0.3', lastSeen: ago(minutes: 200)),
          TokenInfo(id: 'tk3', deviceName: 'Pixel 10', platform: 'android', lastIp: '10.0.0.9', lastSeen: ago(days: 12)),
        ]),
        isPhone: isPhone,
      );
    });

    testWidgets('网站密码 $d', (t) async {
      await _page(
        t,
        'credentials',
        CredentialsView(initial: [
          SavedCredential(id: 'c1', origin: 'https://github.com', username: 'alice', lastUsedAt: ago(days: 1)),
          const SavedCredential(id: 'c2', origin: 'https://mail.example.com', username: 'alice@example.com'),
        ]),
        isPhone: isPhone,
      );
    });

    testWidgets('邮件通知 $d', (t) async {
      await _page(t, 'email_prefs', const EmailPrefsView(initial: EmailPrefs(taskFailed: true, confirm: true)), isPhone: isPhone);
    });

    testWidgets('浏览器与位置、关于 $d', (t) async {
      await _page(t, 'settings_misc', const SubPage(title: '浏览器与位置', children: [BrowserGroup(), CredentialsGroup(), LocationGroup(), NotifyGroup(), AppearanceGroup(), AboutGroup(), LogoutGroup()]), isPhone: isPhone);
    });

    // ---------------- 会话 ----------------
    testWidgets('会话设置 $d', (t) async {
      final s = _state();
      final c = s.controller(s.newKey())
        ..workers = ['w1']
        ..model = const ModelRef(pid, 'kimi-k2')
        ..reasoningEffort = 'high'
        ..disabledMcp = ['m3'];
      final panel = SessionSettingsPanel(ctl: c, initialMcp: [...mcpServer, ...mcpWorker.where((m) => m.enabled), const McpServer(id: 'm3', scope: 'worker', workerId: 'w1', name: 'sqlite')]);
      final body = isPhone
          ? Material(child: Column(children: [const LTopBar(titleText: '会话设置'), Expanded(child: panel)]))
          : Material(child: Row(children: [const Spacer(), SizedBox(width: 300, child: panel)]));
      await _pump(t, _app(s, desktop: !isPhone, home: body), isPhone ? phone : desktop);
      await _match(t, 'session_settings_${isPhone ? 'phone' : 'desktop'}');
    });

    testWidgets('文件浏览器 $d', (t) async {
      final listing = FsListing(path: '/Users/alice/Documents', parent: '/Users/alice', home: '/Users/alice', entries: [
        FsEntry(name: '合同', path: '/Users/alice/Documents/合同', isDir: true, modified: ago(days: 3)),
        FsEntry(name: '照片导出', path: '/Users/alice/Documents/照片导出', isDir: true, modified: ago(days: 20)),
        FsEntry(name: '报价单.pdf', path: '/Users/alice/Documents/报价单.pdf', size: 482000, modified: ago(minutes: 30)),
        FsEntry(name: '会议纪要.docx', path: '/Users/alice/Documents/会议纪要.docx', size: 31000, modified: ago(days: 1)),
        FsEntry(name: '预算.xlsx', path: '/Users/alice/Documents/预算.xlsx', size: 88000, modified: ago(days: 2)),
      ]);
      await _editor(t, 'file_browser', const SubPage(title: '会话', children: []), (_) => WorkerFileBrowser(initialWorker: 'w1', initialListing: listing), isPhone: isPhone, width: 720);
      await t.tap(find.text('报价单.pdf'));
      await t.tap(find.text('预算.xlsx'));
      await _match(t, 'file_browser_selected_${isPhone ? 'phone' : 'desktop'}');
    });

    testWidgets('新会话 智能体选择与无痕 $d', (t) async {
      final s = _state();
      final c = s.controller(s.newKey());
      c.selectAgent(agents[1]);
      final body = Material(
        child: Column(children: [
          const LTopBar(titleText: '新会话'),
          const SizedBox(height: 12),
          AgentPickerRow(ctl: c),
          const SizedBox(height: 12),
          Center(child: IncognitoSwitch(ctl: c)),
        ]),
      );
      await _pump(t, _app(s, desktop: !isPhone, home: body), isPhone ? phone : desktop);
      await _match(t, 'agent_picker_${isPhone ? 'phone' : 'desktop'}');
    });
  }

  // ---------------- 深色 3 页 ----------------
  testWidgets('设置 桌面 深色', (t) async {
    final s = _state()..destination = Destination.settings;
    await _pump(t, _app(s, desktop: true, dark: true), desktop);
    await _match(t, 'settings_desktop_dark');
  });

  testWidgets('定时任务编辑 手机 深色', (t) async {
    await _editor(t, 'task_edit', TaskListView(initial: tasks), (_) => TaskEditView(task: tasks.first, initialRuns: runs, initialMcp: const []), isPhone: true, dark: true);
  });

  testWidgets('Worker 详情 桌面 深色', (t) async {
    await _page(t, 'worker_detail', const WorkerDetailView(id: 'w1', initialMcp: mcpWorker), isPhone: false, dark: true);
  });
}
