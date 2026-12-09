// 第 2 阶段 golden：会话页（Markdown、流程图、图片附件、视频条、文件条、工具步骤组、截图结果、交互组件）、
// 全屏查看器打开状态、15 种交互组件。手机 390 宽与桌面 1280 宽，浅深各一张。
// 生成：flutter test --update-goldens test/phase2_golden_test.dart（图在 test/goldens/phase2/）。
// 字体：Lucide 从包里加载，中文与等宽用 macOS 系统字体（只在 macOS 上生成 / 比对）。
@Tags(['golden'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:limon/app.dart';
import 'package:limon/chat/message_widgets.dart';
import 'package:limon/chat/ui_components/ui_view.dart';
import 'package:limon/models/models.dart';
import 'package:limon/pages/session_page.dart';
import 'package:limon/state/app_state.dart';
import 'package:limon/state/session_controller.dart';
import 'package:limon/state/storage.dart';
import 'package:limon/ui/format.dart';
import 'package:limon/ui/theme.dart';
import 'package:limon/viewer/viewer.dart';
import 'package:material_ui/material_ui.dart';

const testFont = 'LimonTestSans';

Future<void> _loadFonts() async {
  // 依赖包里的字体（Lucide、公式用的 KaTeX）
  final manifest = jsonDecode(await rootBundle.loadString('FontManifest.json')) as List<dynamic>;
  for (final f in manifest) {
    final loader = FontLoader(f['family'] as String);
    for (final a in f['fonts'] as List<dynamic>) {
      loader.addFont(rootBundle.load(a['asset'] as String));
    }
    await loader.load();
  }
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

/// 附件图片：按 ID 生成的渐变图（不走网络）
final Map<String, Uint8List> _images = {};

Future<Uint8List> _png(int w, int h, Color a, Color b) async {
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  final r = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
  canvas.drawRect(r, Paint()..shader = ui.Gradient.linear(r.topLeft, r.bottomRight, [a, b]));
  final p = Paint()..color = const Color(0x33FFFFFF);
  canvas.drawCircle(Offset(w * 0.7, h * 0.35), h * 0.22, p);
  canvas.drawRect(Rect.fromLTWH(w * 0.1, h * 0.65, w * 0.5, h * 0.12), p);
  final img = await rec.endRecording().toImage(w, h);
  final bd = await img.toByteData(format: ui.ImageByteFormat.png);
  return bd!.buffer.asUint8List();
}

class _TestState extends AppState {
  _TestState() : super(storage: MemoryStorage(), appVersion: '1.0.0');

  @override
  Future<Uint8List> attachmentBytes(String id, {bool thumb = true}) {
    final b = _images[id];
    return b == null ? Future.error('没有') : SynchronousFuture(b);
  }
}

const pid = 'p1';

AppState _state() {
  final s = _TestState();
  s.phase = AppPhase.main;
  s.me = const Me(user: User(id: 'u1', username: 'alice', displayName: 'Alice'));
  s.serverInfo = const ServerInfo(product: 'limon', version: '0.9.3');
  s.workers = const [WorkerInfo(id: 'w1', name: 'MacBook Pro', online: true, os: 'macos')];
  s.models = const [ModelInfo(providerId: pid, providerName: 'OpenCode Go', modelId: 'kimi-k2', name: 'Kimi K2', vision: true)];
  s.sessions = [
    Session(id: 's1', title: '整理会议照片并出周报', updatedAt: ago(minutes: 5), workers: const ['w1'], model: const ModelRef(pid, 'kimi-k2')),
    Session(id: 's2', title: '清理 Docker 镜像', updatedAt: ago(minutes: 90), workers: const ['w1'], model: const ModelRef(pid, 'kimi-k2')),
  ];
  s.sessionsLoaded = true;
  return s;
}

const _md = '''## 本周会议整理结果

共找到 **3 张照片**、1 段录屏，已按日期归档到 `~/Documents/周报/2026-W50`。详细说明见 [整理规则](https://example.com/rules)。

- 照片按拍摄时间重命名
- 录屏压缩到 1080p
  - 原文件保留 7 天

| 文件 | 大小 | 状态 |
|:--|--:|:-:|
| 白板.png | 2.1 MB | 已归档 |
| 录屏.mp4 | 12.4 MB | 已压缩 |

```python
for f in files:
    move(f, target / f.name)
```

数量合计 \$n = \\sum_{i=1}^{4} f_i\$。

```mermaid
flowchart LR
  A[收集照片] --> B{按日期分组}
  B --> C[重命名]
  B --> D[压缩录屏]
  C --> E[写周报]
  D --> E
```
''';

Json _uiMsg(String id, Json component, {Object? answer, String answerText = ''}) => {
      'ui': {
        'id': id,
        'component': component,
        'answer': ?answer,
        if (answer != null) 'answer_text': answerText,
        if (answer != null) 'answered_at': ago(minutes: 1),
      },
    };

SessionController _chat(AppState s) {
  s.currentKey = 's1';
  final c = s.controller('s1');
  c.loaded = true;
  const imgs = [
    Attachment(id: 'a1', name: '白板.png', mime: 'image/png', size: 2100000),
    Attachment(id: 'a2', name: '合影.png', mime: 'image/png', size: 1800000),
    Attachment(id: 'a3', name: '投影.png', mime: 'image/png', size: 900000),
  ];
  c.messages = [
    Message(
      id: 'm1',
      seq: 1,
      role: MsgRole.user,
      text: '把这周会议的照片和录屏整理一下，出一份周报',
      attachments: const [
        ...imgs,
        Attachment(id: 'v1', name: '会议录屏.mp4', mime: 'video/mp4', size: 12400000),
        Attachment(id: 'f1', name: '上周周报.pdf', mime: 'application/pdf', size: 356000),
      ],
      refs: const [FileRef(workerId: 'w1', path: '~/Documents/周报', isDir: true)],
      delivered: const [
        Delivered(attachmentId: 'f1', workerId: 'w1', path: '~/Downloads/上周周报.pdf', ok: true),
        Delivered(attachmentId: 'v1', workerId: 'w1', error: '磁盘空间不足'),
      ],
      createdAt: ago(minutes: 9),
    ),
    Message(id: 'm2', seq: 2, role: MsgRole.assistant, toolCalls: const [
      ToolCall(id: 'c1', name: 'screenshot', arguments: '{"worker":"MacBook Pro"}', summary: '截屏', workerId: 'w1'),
      ToolCall(id: 'c2', name: 'run_command', arguments: '{"worker":"MacBook Pro","command":"ls ~/Documents/周报"}', summary: 'ls ~/Documents/周报', workerId: 'w1'),
    ], createdAt: ago(minutes: 8)),
    Message(id: 'm3', seq: 3, role: MsgRole.tool, toolCallId: 'c1', toolName: 'screenshot', ok: true, attachments: const [Attachment(id: 'sc1', name: '截屏.png', mime: 'image/png')], createdAt: ago(minutes: 8)),
    Message(id: 'm4', seq: 4, role: MsgRole.tool, toolCallId: 'c2', toolName: 'run_command', ok: true, text: '2026-W48\n2026-W49\n模板.docx', createdAt: ago(minutes: 8)),
    Message(id: 'm5', seq: 5, role: MsgRole.assistant, reasoning: '先按日期分组，再压缩录屏。', text: _md, createdAt: ago(minutes: 6)),
    Message(id: 'm6', seq: 6, role: MsgRole.tool, toolName: 'show_ui', toolCallId: 'u1', ok: true, raw: _uiMsg('ui1', {
      'type': 'stats',
      'title': '本周整理',
      'items': [
        {'label': '照片', 'value': '3', 'delta': '+2', 'trend': 'up'},
        {'label': '录屏', 'value': '12.4 MB', 'delta': '-60%', 'trend': 'down', 'hint': '已压缩'},
      ],
    }), createdAt: ago(minutes: 5)),
    Message(id: 'm7', seq: 7, role: MsgRole.tool, toolName: 'show_ui', toolCallId: 'u2', ok: true, raw: _uiMsg('ui2', {
      'type': 'choice',
      'title': '周报发给谁？',
      'question': '选一个收件人，我来起草邮件。',
      'options': [
        {'value': 'team', 'label': '项目组', 'description': '6 人'},
        {'value': 'boss', 'label': '直属领导'},
      ],
    }, answer: {'selected': ['team'], 'other': ''}, answerText: '项目组'), createdAt: ago(minutes: 4)),
    Message(id: 'm8', seq: 8, role: MsgRole.user, text: '项目组', raw: const {'ui_answer': {'ui_id': 'ui2', 'value': {}}}, createdAt: ago(minutes: 3)),
    Message(id: 'm9', seq: 9, role: MsgRole.tool, toolName: 'show_ui', toolCallId: 'u3', ok: true, raw: _uiMsg('ui3', {
      'type': 'confirm',
      'title': '发送邮件',
      'message': '确认把周报发送给 **项目组**（6 人）？',
      'confirm_label': '发送',
    }), createdAt: ago(minutes: 2)),
  ];
  c.expanded.add('c2');
  c.workers = const ['w1'];
  c.model = const ModelRef(pid, 'kimi-k2');
  return c;
}

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() async {
    for (var i = 0; i < 2; i++) {
      for (final e in find.byType(Image).evaluate()) {
        await precacheImage((e.widget as Image).image, e);
      }
      await Future<void>.delayed(const Duration(milliseconds: 60));
    }
  });
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 500));
}

Future<void> _shot(WidgetTester t, {required Widget app, required Size size, required String name}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(TickerMode(enabled: false, child: app));
  await _settle(t);
  await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/phase2/$name.png'));
}

LimonApp _app(AppState s, {required bool desktop, required bool dark, Widget? home}) {
  s.theme = dark ? ThemePref.dark : ThemePref.light;
  return LimonApp(state: s, desktop: desktop, fontFamily: testFont, fontFallback: const [testFont], home: home);
}

class _PhoneSession extends StatelessWidget {
  const _PhoneSession();

  @override
  Widget build(BuildContext context) => const Material(child: SessionPage(sessionKey: 's1'));
}

// ---------------- 交互组件 ----------------

final _groups = <String, List<(Json, Object?, String)>>{
  'a': [
    (
      {
        'type': 'choice',
        'title': '想先看哪部分？',
        'question': '可以多选，最多 2 项。',
        'multiple': true,
        'max': 2,
        'allow_other': true,
        'options': [
          {'value': 'cost', 'label': '费用', 'description': '按月汇总'},
          {'value': 'risk', 'label': '风险'},
          {'value': 'plan', 'label': '排期'},
        ],
      },
      null,
      ''
    ),
    (
      {
        'type': 'form',
        'title': '出差申请',
        'description': '填好后我会提交审批。',
        'fields': [
          {'name': 'city', 'label': '目的地', 'required': true, 'placeholder': '城市'},
          {'name': 'days', 'label': '天数', 'kind': 'number', 'min': 1, 'max': 30, 'default': 3},
          {'name': 'type', 'label': '交通', 'kind': 'select', 'options': [{'value': 'train', 'label': '高铁'}, {'value': 'plane', 'label': '飞机'}], 'default': 'train'},
          {'name': 'tags', 'label': '事由', 'kind': 'multiselect', 'options': [{'value': 'a', 'label': '客户拜访'}, {'value': 'b', 'label': '培训'}], 'default': ['a']},
          {'name': 'date', 'label': '出发日期', 'kind': 'date', 'default': '2026-12-14'},
          {'name': 'at', 'label': '出发时间', 'kind': 'datetime', 'default': '2026-12-14T08:30'},
          {'name': 'budget', 'label': '预算（千元）', 'kind': 'slider', 'min': 0, 'max': 20, 'default': 6},
          {'name': 'hotel', 'label': '需要订酒店', 'kind': 'switch', 'default': true},
          {'name': 'note', 'label': '备注', 'kind': 'textarea', 'description': '选填'},
        ],
      },
      null,
      ''
    ),
    ({'type': 'confirm', 'title': '删除旧备份', 'message': '将删除 **12 个**超过 90 天的备份，删除后不能恢复。', 'danger': true, 'confirm_label': '删除'}, null, ''),
    (
      {
        'type': 'card',
        'title': '上海 · 静安店',
        'subtitle': '评分 4.8 · 人均 ¥120',
        'icon': 'map-pin',
        'color': 'teal',
        'body': '靠近地铁 2 号线，**周末需要排队**。',
        'fields': [
          {'label': '营业时间', 'value': '10:00–22:00'},
          {'label': '电话', 'value': '021-5555 0101'},
        ],
        'links': [{'label': '地图', 'url': 'https://example.com/map'}],
        'buttons': [{'value': 'book', 'label': '预订', 'primary': true}, {'value': 'skip', 'label': '换一家'}],
      },
      {'button': 'book', 'card': 0},
      '预订'
    ),
    (
      {
        'type': 'cards',
        'title': '推荐方案',
        'cards': [
          {'title': '基础版', 'icon': 'package', 'color': 'blue', 'body': '适合 5 人以内', 'buttons': [{'value': 'a', 'label': '选这个'}]},
          {'title': '专业版', 'icon': 'rocket', 'color': 'purple', 'body': '含审计日志', 'buttons': [{'value': 'b', 'label': '选这个', 'primary': true}]},
          {'title': '企业版', 'icon': 'building', 'color': 'orange', 'body': '私有部署', 'buttons': [{'value': 'c', 'label': '选这个'}]},
        ],
      },
      null,
      ''
    ),
  ],
  'b': [
    (
      {
        'type': 'stats',
        'title': '本月概览',
        'items': [
          {'label': '收入', 'value': '¥128,400', 'delta': '+12%', 'trend': 'up'},
          {'label': '支出', 'value': '¥86,200', 'delta': '+3%', 'trend': 'flat'},
          {'label': '退款', 'value': '¥2,100', 'delta': '-40%', 'trend': 'down', 'hint': '比上月'},
        ],
      },
      null,
      ''
    ),
    ({'type': 'kv', 'title': '服务器信息', 'items': [{'key': '主机名', 'value': 'limon-prod-1'}, {'key': '系统', 'value': 'Ubuntu 24.04'}, {'key': '内存', 'value': '32 GB'}]}, null, ''),
    ({'type': 'callout', 'level': 'info', 'title': '提示', 'text': '备份会在每天 **03:00** 自动运行。'}, null, ''),
    ({'type': 'callout', 'level': 'success', 'text': '已全部同步完成。'}, null, ''),
    ({'type': 'callout', 'level': 'warning', 'title': '磁盘空间不足', 'text': '剩余 4 GB。'}, null, ''),
    ({'type': 'callout', 'level': 'error', 'text': '连接数据库失败。'}, null, ''),
    (
      {
        'type': 'progress',
        'title': '导出进度',
        'items': [
          {'label': '照片', 'value': 100, 'detail': '128 / 128'},
          {'label': '视频', 'value': 42, 'detail': '剩余约 3 分钟'},
          {'label': '文档', 'status': 'error', 'value': 10, 'detail': '权限不足'},
          {'label': '索引'},
        ],
      },
      null,
      ''
    ),
    (
      {
        'type': 'steps',
        'title': '部署流程',
        'steps': [
          {'title': '构建', 'status': 'done', 'description': '2 分钟'},
          {'title': '测试', 'status': 'done'},
          {'title': '发布', 'status': 'active', 'description': '进行中'},
          {'title': '通知', 'status': 'pending'},
        ],
      },
      null,
      ''
    ),
    (
      {
        'type': 'steps',
        'direction': 'vertical',
        'steps': [
          {'title': '下载安装包', 'status': 'done'},
          {'title': '校验签名', 'status': 'error', 'description': '证书已过期'},
          {'title': '安装', 'status': 'skipped'},
        ],
      },
      null,
      ''
    ),
    ({'type': 'checklist', 'title': '出行清单', 'items': [{'text': '身份证', 'done': true}, {'text': '充电器', 'done': true}, {'text': '雨伞'}]}, null, ''),
    ({'type': 'checklist', 'title': '上线前检查', 'interactive': true, 'items': [{'text': '数据库已备份', 'done': true}, {'text': '回滚脚本已准备'}, {'text': '通知已发出'}]}, null, ''),
    (
      {
        'type': 'timeline',
        'title': '订单进度',
        'items': [
          {'time': '2026-12-08T10:20', 'title': '已下单', 'status': 'done'},
          {'time': '2026-12-08T15:02', 'title': '已发货', 'status': 'done', 'icon': 'package', 'description': '顺丰 SF1234'},
          {'time': '2026-12-09T09:00', 'title': '派送中', 'status': 'active'},
          {'title': '已签收', 'status': 'pending'},
        ],
      },
      null,
      ''
    ),
  ],
  'c': [
    (
      {
        'type': 'table',
        'title': '服务器列表',
        'select': 'multiple',
        'page_size': 4,
        'columns': [
          {'key': 'name', 'label': '名称'},
          {'key': 'cpu', 'label': 'CPU', 'kind': 'percent'},
          {'key': 'mem', 'label': '内存 GB', 'kind': 'number'},
          {'key': 'state', 'label': '状态', 'kind': 'tag'},
        ],
        'rows': [
          {'name': 'web-1', 'cpu': 0.42, 'mem': 16, 'state': {'label': '运行中', 'color': 'green'}},
          {'name': 'web-2', 'cpu': 0.87, 'mem': 16, 'state': {'label': '高负载', 'color': 'orange'}},
          {'name': 'db-1', 'cpu': 0.31, 'mem': 64, 'state': {'label': '运行中', 'color': 'green'}},
          {'name': 'cache-1', 'cpu': 0.05, 'mem': 8, 'state': {'label': '已停止', 'color': 'gray'}},
          {'name': 'job-1', 'cpu': 0.66, 'mem': 32, 'state': {'label': '运行中', 'color': 'green'}},
        ],
      },
      null,
      ''
    ),
    (
      {
        'type': 'chart',
        'title': '月度营收',
        'kind': 'bar',
        'unit': '万元',
        'x': ['1月', '2月', '3月', '4月', '5月', '6月'],
        'series': [
          {'name': '线上', 'data': [12, 15, 18, 14, 22, 26]},
          {'name': '线下', 'data': [8, 9, 7, 11, 10, 12]},
        ],
      },
      null,
      ''
    ),
    (
      {
        'type': 'chart',
        'title': '访问量',
        'kind': 'area',
        'x': ['周一', '周二', '周三', '周四', '周五', '周六', '周日'],
        'series': [
          {'name': 'PV', 'data': [1200, 1800, 1500, 2200, 2600, 3100, 2800]},
          {'name': 'UV', 'data': [600, 900, 800, 1100, 1300, 1700, 1500], 'color': 'orange'},
        ],
      },
      null,
      ''
    ),
    (
      {
        'type': 'chart',
        'title': '支出构成',
        'kind': 'donut',
        'unit': '元',
        'x': ['房租', '餐饮', '交通', '娱乐'],
        'series': [{'data': [4500, 2100, 600, 900]}],
      },
      null,
      ''
    ),
    (
      {
        'type': 'chart',
        'title': '各部门人数',
        'kind': 'bar',
        'horizontal': true,
        'x': ['研发', '产品', '市场', '运营'],
        'series': [{'name': '人数', 'data': [42, 12, 18, 9]}],
      },
      null,
      ''
    ),
  ],
  'd': [
    (
      {
        'type': 'calendar',
        'title': '十二月安排',
        'view': 'month',
        'date': '2026-12-09',
        'select': 'day',
        'events': [
          {'title': '周会', 'start': '2026-12-07T10:00', 'end': '2026-12-07T11:00', 'color': 'blue'},
          {'title': '产品评审', 'start': '2026-12-09T14:00', 'end': '2026-12-09T15:30', 'color': 'purple'},
          {'title': '出差上海', 'start': '2026-12-15', 'end': '2026-12-17', 'all_day': true, 'color': 'teal'},
          {'title': '体检', 'start': '2026-12-22T08:30', 'color': 'green'},
        ],
      },
      null,
      ''
    ),
    (
      {
        'type': 'calendar',
        'title': '选个时间开会',
        'view': 'week',
        'date': '2026-12-09',
        'select': 'slot',
        'slot_minutes': 60,
        'day_start': '09:00',
        'day_end': '18:00',
        'events': [
          {'title': '周会', 'start': '2026-12-07T10:00', 'end': '2026-12-07T11:00', 'color': 'blue', 'location': '3 楼'},
          {'title': '产品评审', 'start': '2026-12-09T14:00', 'end': '2026-12-09T15:30', 'color': 'purple'},
          {'title': '面试', 'start': '2026-12-09T14:30', 'end': '2026-12-09T15:00', 'color': 'orange'},
          {'title': '年假', 'start': '2026-12-11', 'all_day': true, 'color': 'green'},
        ],
      },
      {'start': '2026-12-10T10:00', 'end': '2026-12-10T11:00'},
      '12月10日（周四） 10:00–11:00'
    ),
    (
      {
        'type': 'calendar',
        'title': '本周日程',
        'view': 'agenda',
        'date': '2026-12-09',
        'select': 'event',
        'events': [
          {'title': '产品评审', 'start': '2026-12-09T14:00', 'end': '2026-12-09T15:30', 'color': 'purple', 'location': '大会议室', 'description': '带上原型'},
          {'title': '体检', 'start': '2026-12-22T08:30', 'color': 'green'},
        ],
      },
      null,
      ''
    ),
  ],
};

/// 定时任务：新建确认卡片、修改确认卡片（已确认）、执行结果卡片（成功 / 失败）
class _TaskCards extends StatelessWidget {
  final SessionController ctl;
  const _TaskCards(this.ctl);

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final create = ConfirmEntry(ConfirmInfo.fromJson({
      'id': 'c1',
      'kind': 'task',
      'tool': '定时任务',
      'summary': '新建定时任务「每日追剧」',
      'details': [
        {'label': '名字', 'value': '每日追剧'},
        {'label': '计划', 'value': '每天 09:00'},
        {'label': '电脑', 'value': 'Mac mini'},
        {'label': '档位', 'value': '危险操作要确认'},
        {'label': '模型', 'value': 'deepseek-chat'},
        {'label': '电脑不在线时', 'value': '上线后补跑'},
        {'label': '要求', 'value': '去影视库搜索今天更新的剧集，挑出和片单里名字、年份都对得上的那一部，用网盘 MCP 存到「追剧/剧名」文件夹；存过的集数记在「剧集」表里，不要重复存。'},
      ],
    }));
    final update = ConfirmEntry(ConfirmInfo.fromJson({
      'id': 'c2',
      'kind': 'task',
      'summary': '修改定时任务「每日追剧」',
      'details': [
        {'label': '名字', 'value': '每日追剧'},
        {'label': '计划', 'value': '每周一、三 08:30', 'old': '每天 09:00'},
        {'label': '状态', 'value': '暂停', 'old': '启用'},
      ],
    }))
      ..approved = true;
    return Material(
      color: c.bg,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ConfirmCard(create, ctl),
          ConfirmCard(update, ctl),
          TaskReportCard(TaskReport.fromJson({
            'task_id': 't1',
            'task_name': '每日追剧',
            'run_id': 'r1',
            'status': 'success',
            'session_id': 's9',
            'summary': '今天《三体》更新了第 4 集，已存到网盘「追剧/三体」；《漫长的季节》没有更新。',
            'started_at': now.millisecondsSinceEpoch,
          })),
          TaskReportCard(TaskReport.fromJson({
            'task_id': 't1',
            'task_name': '每日追剧',
            'run_id': 'r2',
            'status': 'failed',
            'session_id': 's10',
            'error': 'Mac mini 不在线',
            'started_at': now.millisecondsSinceEpoch,
          })),
        ]),
      ),
    );
  }
}

class _Components extends StatelessWidget {
  final SessionController ctl;
  final List<(Json, Object?, String)> list;
  final String group;
  const _Components(this.ctl, this.list, this.group);

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Material(
      color: c.bg,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (var i = 0; i < list.length; i++)
            UiComponentView(
              ui: {
                'id': '$group$i',
                'component': list[i].$1,
                'answer': ?list[i].$2,
                if (list[i].$2 != null) 'answer_text': list[i].$3,
              },
              ctl: ctl,
              scope: 'g$group',
            ),
        ]),
      ),
    );
  }
}

void main() {
  setUpAll(() async {
    limonNow = () => now;
    await _loadFonts();
    const colors = [
      (Color(0xFF2A62D6), Color(0xFF14A3A3)),
      (Color(0xFFE5488A), Color(0xFFF08C00)),
      (Color(0xFF5B5BD6), Color(0xFF9B51E0)),
      (Color(0xFF3DB83A), Color(0xFFE0C200)),
    ];
    _images['a1'] = await _png(800, 600, colors[0].$1, colors[0].$2);
    _images['a2'] = await _png(600, 800, colors[1].$1, colors[1].$2);
    _images['a3'] = await _png(800, 450, colors[2].$1, colors[2].$2);
    _images['sc1'] = await _png(1280, 800, colors[3].$1, colors[3].$2);
  });

  const phone = Size(390, 844);
  const desktop = Size(1280, 800);

  for (final dark in [false, true]) {
    final mode = dark ? 'dark' : 'light';

    testWidgets('会话页 手机 $mode', (t) async {
      final s = _state();
      _chat(s);
      await _shot(t, app: _app(s, desktop: false, dark: dark, home: const _PhoneSession()), size: phone, name: 'session_phone_$mode');
    });

    testWidgets('会话页 桌面 $mode', (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final s = _state();
      _chat(s);
      await _shot(t, app: _app(s, desktop: true, dark: dark), size: desktop, name: 'session_desktop_$mode');
      debugDefaultTargetPlatformOverride = null;
    });

    // 整条消息流（不受窗口高度限制）
    testWidgets('会话页全文 手机 $mode', (t) async {
      final s = _state();
      _chat(s);
      await _shot(t, app: _app(s, desktop: false, dark: dark, home: const _PhoneSession()), size: const Size(390, 3400), name: 'session_full_phone_$mode');
    });

    testWidgets('会话页全文 桌面 $mode', (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final s = _state();
      _chat(s);
      await _shot(t, app: _app(s, desktop: true, dark: dark), size: const Size(1280, 2700), name: 'session_full_desktop_$mode');
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('定时任务卡片 $mode', (t) async {
      final s = _state();
      await _shot(t, app: _app(s, desktop: true, dark: dark, home: _TaskCards(s.controller('s1'))), size: const Size(640, 1000), name: 'task_cards_$mode');
    });

    for (final g in _groups.keys) {
      testWidgets('交互组件 $g $mode', (t) async {
        final s = _state();
        final ctl = s.controller('s1');
        await _shot(t, app: _app(s, desktop: true, dark: dark, home: _Components(ctl, _groups[g]!, g)), size: Size(760, g == 'a' ? 1900 : g == 'b' ? 2050 : g == 'c' ? 1650 : 1500), name: 'components_${g}_$mode');
      });
    }
  }

  testWidgets('交互组件 手机（日历、表格紧凑布局）', (t) async {
    final s = _state();
    final ctl = s.controller('s1');
    await _shot(t, app: _app(s, desktop: false, dark: false, home: _Components(ctl, [..._groups['d']!, _groups['c']![0]], 'd')), size: const Size(390, 1500), name: 'components_phone_light');
  });

  final viewerItems = [
    ViewerItem.attachment(const Attachment(id: 'a1', name: '白板.png', mime: 'image/png', size: 2100000)),
    ViewerItem.attachment(const Attachment(id: 'a2', name: '合影.png', mime: 'image/png', size: 1800000)),
    ViewerItem.attachment(const Attachment(id: 'a3', name: '投影.png', mime: 'image/png', size: 900000)),
    ViewerItem.diagram('flowchart LR\n  A --> B'),
  ];

  testWidgets('查看器 手机', (t) async {
    final s = _state();
    await _shot(
      t,
      app: _app(s, desktop: false, dark: false, home: ViewerPage(items: viewerItems, initial: 1, animation: kAlwaysCompleteAnimation)),
      size: phone,
      name: 'viewer_phone',
    );
  });

  testWidgets('查看器 桌面', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final s = _state();
    await _shot(
      t,
      app: _app(s, desktop: true, dark: true, home: ViewerPage(items: viewerItems, initial: 0, animation: kAlwaysCompleteAnimation)),
      size: desktop,
      name: 'viewer_desktop',
    );
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('查看器 流程图', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final s = _state();
    await _shot(
      t,
      app: _app(s, desktop: true, dark: false, home: ViewerPage(items: viewerItems, initial: 3, animation: kAlwaysCompleteAnimation)),
      size: desktop,
      name: 'viewer_diagram_desktop',
    );
    debugDefaultTargetPlatformOverride = null;
  });

  test('JSON 示例可编码', () => expect(jsonEncode(_groups.map((k, v) => MapEntry(k, v.map((e) => e.$1).toList()))), isNotEmpty));
}
