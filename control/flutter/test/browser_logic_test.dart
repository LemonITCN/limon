// 内置浏览器逻辑（docs/browser.md）：网址与网站、地址栏、命令名与截图换算、标签列表、授权表（对照旧安卓 BrowserLogicTest），
// 以及用假标签页跑 BrowserController 的步骤分发：授权条、写操作后的快照、跨站跳转拦截、标签页、弹窗、停止、坐标点击。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:limon/models/json.dart';
import 'package:limon/platform/browser/browser_controller.dart';
import 'package:limon/platform/browser/browser_logic.dart';
import 'package:limon/state/app_state.dart';
import 'package:limon/state/storage.dart';

/// 假标签页：load 立刻「加载」20 毫秒；exec 按命令名找处理函数
class FakeTab extends BrowserTab {
  final BrowserController c;
  final List<String> cmds = [];
  final List<Json> argsLog = [];
  final Map<String, FutureOr<Json> Function(Json args)> handlers;
  final List<String> history = [];
  FakeTab(this.c, this.handlers);

  @override
  Future<void> load(String url) async {
    if (!c.loadStarted(this, url)) return;
    history.add(url);
    title = '页面 ${BrowserLogic.site(url)}';
    changed();
    Timer(const Duration(milliseconds: 20), () {
      loading = false;
      changed();
    });
  }

  @override
  Future<void> goBack() async {}
  @override
  Future<void> goForward() async {}
  @override
  Future<void> reload() async => load(url);
  @override
  Future<void> stopLoading() async {
    loading = false;
  }

  @override
  Future<String?> historyUrl(int delta) async {
    final i = history.length - 1 + delta;
    return i >= 0 && i < history.length ? history[i] : null;
  }

  @override
  Future<String> exec(String json) async {
    final o = jMap(jsonDecode(json));
    final cmd = jStr(o['cmd']);
    final args = jMap(o['args']);
    cmds.add(cmd);
    argsLog.add(args);
    final h = handlers[cmd];
    if (h != null) return jsonEncode(await h(args));
    return jsonEncode(switch (cmd) {
      'snapshot' => {'ok': true, 'text': '页面：$title — $url\n- button "提交" [ref=e1]'},
      'state' => {
          'ok': true,
          'viewport': {'width': 400, 'height': 300, 'dpr': 2},
        },
      _ => {'ok': true, 'text': '$cmd 完成'},
    });
  }

  @override
  Future<Uint8List?> screenshot() async => Uint8List.fromList(img.encodePng(img.Image(width: 800, height: 600)));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BrowserLogic', () {
    test('协议', () {
      expect(BrowserLogic.allowedUrl('https://example.com/a'), isTrue);
      expect(BrowserLogic.allowedUrl('http://192.168.1.1'), isTrue);
      expect(BrowserLogic.allowedUrl('about:blank'), isTrue);
      expect(BrowserLogic.allowedUrl('file:///etc/passwd'), isFalse);
      expect(BrowserLogic.allowedUrl('javascript:alert(1)'), isFalse);
      expect(BrowserLogic.allowedUrl('intent://scan/#Intent;end'), isFalse);
      expect(BrowserLogic.allowedUrl('https://'), isFalse);
    });

    test('网站', () {
      expect(BrowserLogic.site('https://www.example.com/x?y=1'), 'example.com');
      expect(BrowserLogic.site('https://Mail.Example.com'), 'mail.example.com');
      expect(BrowserLogic.site('http://192.168.1.1:8080/'), '192.168.1.1');
      expect(BrowserLogic.site('about:blank'), '');
    });

    test('地址栏', () {
      expect(BrowserLogic.fromAddressBar('example.com'), 'https://example.com');
      expect(BrowserLogic.fromAddressBar(' http://a.com/x '), 'http://a.com/x');
      expect(BrowserLogic.fromAddressBar('localhost:3000'), 'https://localhost:3000');
      expect(BrowserLogic.fromAddressBar('file:///sdcard'), isNull);
      expect(BrowserLogic.fromAddressBar('javascript:alert(1)'), isNull);
      expect(BrowserLogic.fromAddressBar('天气 北京'), isNull);
    });

    test('命令名与截图换算', () {
      expect(BrowserLogic.agentCmd('get_text'), 'text');
      expect(BrowserLogic.agentCmd('fill_form'), 'fill');
      expect(BrowserLogic.agentCmd('press_key'), 'press');
      expect(BrowserLogic.agentCmd('click'), 'click');
      final (w, h, s) = BrowserLogic.shotSize(1080, 2160);
      expect(w, 640);
      expect(h, 1280);
      expect(s, closeTo(1280 / 2160, 1e-9));
      expect(BrowserLogic.shotSize(800, 600), (800, 600, 1.0));
      // 截图上 (320, 640) → 原图 (540, 1080) → CSS 像素（2.75 倍屏）
      expect(BrowserLogic.shotToCss(320, s, 2.75), closeTo(540 / 2.75, 1e-6));
    });

    test('标签列表', () {
      expect(BrowserLogic.tabsText([('首页', 'https://a.com/'), ('', '')], 1), '[1] 首页 — https://a.com/\n[2] （无标题） — about:blank（当前）');
      expect(BrowserLogic.tabsText([], 0), '没有打开的标签页');
    });

    test('授权表', () {
      final always = ['a.com'];
      final g = SiteGrants(() => always);
      expect(g.allowed('s1', 'a.com'), isTrue);
      expect(g.allowed('s1', ''), isTrue);
      expect(g.allowed('s1', 'b.com'), isFalse);
      g.grantSession('s1', 'b.com');
      expect(g.allowed('s1', 'b.com'), isTrue);
      expect(g.allowed('s2', 'b.com'), isFalse);
      g.grantCall('c.com');
      expect(g.allowed('s2', 'c.com'), isTrue);
      g.endCall();
      expect(g.allowed('s2', 'c.com'), isFalse);
      g.grantUser('d.com');
      expect(g.allowed('s9', 'd.com'), isTrue);
      g.clear();
      expect(g.allowed('s1', 'b.com'), isFalse);
      expect(g.allowed('s9', 'd.com'), isFalse);
    });

    test('注入脚本副本与 control/shared/browser/agent.js 一致', () {
      final a = File('assets/browser/agent.js').readAsStringSync();
      final b = File('../shared/browser/agent.js').readAsStringSync();
      expect(a == b, isTrue, reason: '共享脚本改过了，请复制一份：cp control/shared/browser/agent.js control/flutter/assets/browser/agent.js');
    });
  });

  group('BrowserController 步骤分发', () {
    late AppState app;
    late BrowserController b;
    late List<(String, String, Json)> sent;
    late Map<String, FutureOr<Json> Function(Json args)> handlers;

    FakeTab tab() => b.currentTab! as FakeTab;

    setUp(() {
      app = AppState(storage: MemoryStorage());
      sent = [];
      handlers = {};
      b = BrowserController(
        app: app,
        mobile: false,
        createTab: (c, {windowId}) => FakeTab(c, handlers),
        send: (m, p, body) async {
          sent.add((m, p, body));
          return {};
        },
      );
    });

    Json call(String id, String tool, Json args) => {'type': 'browser_call', 'call_id': id, 'session_id': 's1', 'tool': tool, 'args': args, 'timeout_ms': 30000};

    Future<void> until(bool Function() f) async {
      for (var i = 0; i < 200 && !f(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(f(), isTrue);
    }

    test('打开没授权的网站：弹授权条，本会话允许后打开并回快照', () async {
      final f = b.runCall(call('c1', 'navigate', {'url': 'https://www.example.com/a'}));
      await until(() => b.prompt != null);
      expect(b.prompt!.site, 'example.com');
      expect(b.active?.label, '打开网页');
      b.answerPrompt(Grant.session);
      final r = (await f)!;
      expect(r.ok, isTrue);
      expect(r.text, startsWith('页面：页面 example.com — https://www.example.com/a'));
      expect(r.url, 'https://www.example.com/a');
      expect(b.active, isNull);
      expect(b.grants.allowed('s1', 'example.com'), isTrue);
      expect(b.grants.allowed('s2', 'example.com'), isFalse);
      expect(sent.last.$2, '/api/browser/calls/c1/result');
      expect(sent.last.$3['ok'], isTrue);
      // 同一会话再开不用再问
      final r2 = (await b.runCall(call('c2', 'navigate', {'url': 'https://example.com/b'})))!;
      expect(r2.ok, isTrue);
    });

    test('拒绝、一直允许、不支持的协议', () async {
      var f = b.runCall(call('c1', 'navigate', {'url': 'https://b.com'}));
      await until(() => b.prompt != null);
      b.answerPrompt(Grant.deny);
      var r = (await f)!;
      expect(r.ok, isFalse);
      expect(r.text, '用户没有允许访问 b.com');

      f = b.runCall(call('c2', 'navigate', {'url': 'https://c.com'}));
      await until(() => b.prompt != null);
      b.answerPrompt(Grant.always);
      r = (await f)!;
      expect(r.ok, isTrue);
      expect(app.prefs.browserAlwaysSites, ['c.com']);

      r = (await b.runCall(call('c3', 'navigate', {'url': 'file:///etc/passwd'})))!;
      expect(r.ok, isFalse);
      expect(r.text, contains('http'));
    });

    test('关了开关 / 接管中 / 不支持的工具', () async {
      app.prefs.browserEnabled = false;
      var r = (await b.runCall(call('c1', 'snapshot', {})))!;
      expect(r.text, contains('已关闭'));
      app.prefs.browserEnabled = true;
      b.takeOver();
      r = (await b.runCall(call('c2', 'snapshot', {})))!;
      expect(r.text, '用户正在接管浏览器，请等用户交还后再操作');
      b.handBack();
      r = (await b.runCall(call('c3', 'nope', {})))!;
      expect(r.ok, isFalse);
      expect(r.text, '不支持的浏览器工具 nope');
    });

    test('读操作直接转给注入脚本', () async {
      app.prefs.browserAlwaysSites = ['a.com'];
      await b.runCall(call('c0', 'navigate', {'url': 'https://a.com'}));
      handlers['text'] = (a) => {'ok': true, 'text': '正文 start=${a['start']}'};
      final r = (await b.runCall(call('c1', 'get_text', {'start': 5})))!;
      expect(r.text, '正文 start=5');
      expect(tab().cmds.last, 'text');
    });

    test('点击：动作结果 + 等稳定 + 新快照；跳到没授权的网站被拦下', () async {
      app.prefs.browserAlwaysSites = ['a.com'];
      await b.runCall(call('c0', 'navigate', {'url': 'https://a.com/'}));
      handlers['click'] = (a) => {'ok': true, 'text': '已点击 ${a['ref']}「提交」'};
      var r = (await b.runCall(call('c1', 'click', {'ref': 'e1', 'summary': '点提交'})))!;
      expect(r.ok, isTrue);
      expect(r.text, startsWith('已点击 e1「提交」\n页面：'));
      expect(tab().cmds.sublist(tab().cmds.length - 3), ['click', 'settle', 'snapshot']);
      expect(tab().argsLog[tab().cmds.lastIndexOf('settle')]['max'], 3000);

      // 点击后页面要跳到 b.com：先拦下，弹授权条，拒绝就停在原页面
      handlers['click'] = (a) {
        final ok = b.allowNavigation(tab(), 'https://b.com/x');
        expect(ok, isFalse);
        return {'ok': true, 'text': '已点击 e1'};
      };
      final f = b.runCall(call('c2', 'click', {'ref': 'e1'}));
      await until(() => b.prompt != null);
      expect(b.prompt!.site, 'b.com');
      b.answerPrompt(Grant.deny);
      r = (await f)!;
      expect(r.ok, isTrue);
      expect(r.text, contains('页面要跳转到 b.com，用户没有允许，已停在原页面'));
      expect(tab().url, 'https://a.com/');

      // 允许：继续打开，结果里说明页面已跳转
      final f2 = b.runCall(call('c3', 'click', {'ref': 'e1'}));
      await until(() => b.prompt != null);
      b.answerPrompt(Grant.once);
      r = (await f2)!;
      expect(r.text, startsWith('页面已跳转到 https://b.com/x'));
      // 「仅这次」用完作废
      expect(b.grants.allowed('s1', 'b.com'), isFalse);
    });

    test('标签页：新建、列表、切换、关闭', () async {
      app.prefs.browserAlwaysSites = ['a.com', 'b.com'];
      await b.runCall(call('c0', 'navigate', {'url': 'https://a.com/'}));
      var r = (await b.runCall(call('c1', 'tabs', {'action': 'new', 'url': 'https://b.com/'})))!;
      expect(r.text, '[1] 页面 a.com — https://a.com/\n[2] 页面 b.com — https://b.com/（当前）');
      r = (await b.runCall(call('c2', 'tabs', {'action': 'select', 'tab': 1})))!;
      expect(b.current, 0);
      r = (await b.runCall(call('c3', 'tabs', {'action': 'close', 'tab': 2})))!;
      expect(r.text, '[1] 页面 a.com — https://a.com/（当前）');
      r = (await b.runCall(call('c4', 'tabs', {'action': 'select', 'tab': 5})))!;
      expect(r.ok, isFalse);
      for (var i = 0; i < 7; i++) {
        b.newTab();
      }
      r = (await b.runCall(call('c5', 'tabs', {'action': 'new'})))!;
      expect(r.text, contains('最多只能开 8 个标签页'));
    });

    test('网页弹窗：挂起，模型用 dialog 处理', () async {
      app.prefs.browserAlwaysSites = ['a.com'];
      await b.runCall(call('c0', 'navigate', {'url': 'https://a.com/'}));
      final answer = b.showDialog('confirm', '确定删除吗？', '');
      expect(b.dialog?.describe(), '确认框「确定删除吗？」');
      var r = (await b.runCall(call('c1', 'snapshot', {})))!;
      expect(r.text, contains('用 browser_dialog 处理'));
      r = (await b.runCall(call('c2', 'dialog', {'accept': false})))!;
      expect(r.text, startsWith('已取消确认框「确定删除吗？」'));
      expect(await answer, (false, null));
      expect(b.dialog, isNull);
      r = (await b.runCall(call('c3', 'dialog', {'accept': true})))!;
      expect(r.text, '现在没有弹窗');
    });

    test('停止：等授权时收到 browser_cancel', () async {
      final f = b.runCall(call('c1', 'navigate', {'url': 'https://z.com'}));
      await until(() => b.prompt != null);
      b.handleEvent({'type': 'browser_cancel', 'call_id': 'c1'});
      final r = (await f)!;
      expect(r.ok, isFalse);
      expect(r.text, '已停止');
      expect(b.prompt, isNull);
      expect(tab().history, isEmpty);
    });

    test('事件流里的 browser_call 排队串行执行并回报', () async {
      app.prefs.browserAlwaysSites = ['a.com'];
      b.handleEvent(call('q1', 'navigate', {'url': 'https://a.com/'}));
      b.handleEvent(call('q2', 'snapshot', {}));
      await until(() => sent.where((e) => e.$2.startsWith('/api/browser/calls/')).length == 2);
      final ids = sent.map((e) => e.$2).where((p) => p.startsWith('/api/browser/calls/')).toList();
      expect(ids, ['/api/browser/calls/q1/result', '/api/browser/calls/q2/result']);
    });

    test('截图与坐标点击：截图像素换算成 CSS 像素', () async {
      app.prefs.browserAlwaysSites = ['a.com'];
      await b.runCall(call('c0', 'navigate', {'url': 'https://a.com/'}));
      final r = (await b.runCall(call('c1', 'screenshot', {})))!;
      expect(r.ok, isTrue);
      expect(r.image, isNotNull);
      expect(r.text, startsWith('可见区域截图，800×600 像素'));
      expect(r.toJson()['image_mime'], 'image/jpeg');
      handlers['click'] = (a) => {'ok': true, 'text': '已点击 (${a['x']}, ${a['y']})'};
      // 截图 800 像素宽，视口 400 CSS 像素：每 CSS 像素 2 个截图像素
      final r2 = (await b.runCall(call('c2', 'click', {'x': 100, 'y': 60})))!;
      expect(r2.text, startsWith('已点击 (50.0, 30.0)'));
    });

    test('开关上报', () async {
      await b.report();
      expect((sent.last.$1, sent.last.$2), ('PUT', '/api/me/browser'));
      expect(sent.last.$3, {'enabled': true});
      b.setEnabled(false);
      await Future<void>.delayed(Duration.zero);
      expect(sent.last.$3, {'enabled': false});
    });
  });
}
