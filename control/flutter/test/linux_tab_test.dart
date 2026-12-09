// Linux 内置浏览器（lib/platform/browser/linux_tab.dart）：原生事件 → 控制器、摆放位置、脚本调用。原生插件用假的通道代替。

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:limon/platform/browser/browser_controller.dart';
import 'package:limon/platform/browser/linux_tab.dart';
import 'package:limon/state/app_state.dart';
import 'package:limon/state/storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const ch = MethodChannel('limon_webview_linux');
  const codec = StandardMethodCodec();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late AppState app;
  late BrowserController b;
  late List<MethodCall> calls;
  late Map<String, Object? Function(MethodCall)> replies;
  var nextId = 100;

  /// 原生发来一条事件，返回 Dart 的回复
  Future<Object?> event(String type, int id, [Map<String, Object?> extra = const {}]) async {
    Object? result;
    await messenger.handlePlatformMessage(
      ch.name,
      codec.encodeMethodCall(MethodCall('event', {'type': type, 'id': id, ...extra})),
      (data) => result = data == null ? null : codec.decodeEnvelope(data),
    );
    return result;
  }

  setUp(() {
    app = AppState(storage: MemoryStorage());
    calls = [];
    replies = {};
    messenger.setMockMethodCallHandler(ch, (c) async {
      calls.add(c);
      return replies[c.method]?.call(c);
    });
    b = BrowserController(
      app: app,
      mobile: false,
      // 测试里不建原生 WebView：每个标签页直接给一个编号
      createTab: (c, {windowId}) => LinuxWebTab(c, windowId: windowId ?? nextId++),
      send: (m, p, body) async => {},
    );
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(ch, null);
    b.dispose();
  });

  LinuxWebTab tab() => b.currentTab! as LinuxWebTab;

  test('加载事件更新标签页状态', () async {
    final t = b.newTab()! as LinuxWebTab;
    final id = t.viewId!;
    final gen = t.navGen;
    await event('started', id, {'url': 'https://example.com/', 'title': '', 'canBack': false, 'canForward': false, 'progress': 0.1});
    expect(t.loading, isTrue);
    expect(t.navGen, gen + 1);
    await event('state', id, {'url': 'https://example.com/', 'title': '示例', 'canBack': true, 'canForward': false, 'progress': 0.5});
    expect(t.title, '示例');
    expect(t.canBack, isTrue);
    expect(t.loading, isTrue);
    await event('finished', id, {'url': 'https://example.com/a', 'title': '示例', 'canBack': true, 'canForward': false, 'progress': 1.0});
    expect(t.loading, isFalse);
    expect(t.url, 'https://example.com/a');
    expect(t.progress, 1);
  });

  test('AI 操作时跳到没授权的网站：原生的响应决定被拦下，记下待授权地址', () async {
    final t = b.newTab()! as LinuxWebTab;
    expect(await event('decide', t.viewId!, {'url': 'https://other.com/x', 'post': false}), isTrue);
    b.active = const ActiveCall('c1', 's1', '点击');
    expect(await event('decide', t.viewId!, {'url': 'https://other.com/x', 'post': true}), isFalse);
    expect(t.blockedNav, 'https://other.com/x');
    expect(t.blockedPost, isTrue);
    b.grants.grantSession('s1', 'other.com');
    expect(await event('decide', t.viewId!, {'url': 'https://www.other.com/y', 'post': false}), isTrue);
  });

  test('新窗口开成新标签页；标签页满了销毁原生 WebView', () async {
    final t = b.newTab()! as LinuxWebTab;
    await event('window', t.viewId!, {'child': 7});
    expect(b.tabs.length, 2);
    expect(tab().viewId, 7);
    expect(tab().windowId, 7);
    while (b.tabs.length < 8) {
      b.newTab();
    }
    calls.clear();
    await event('window', t.viewId!, {'child': 9});
    expect(b.tabs.length, 8);
    expect(calls.where((c) => c.method == 'destroy').map((c) => (c.arguments as Map)['id']), [9]);
  });

  test('JS 弹窗挂起，回答后通知原生', () async {
    final t = b.newTab()! as LinuxWebTab;
    await event('dialog', t.viewId!, {'dialogId': 3, 'kind': 'prompt', 'message': '名字？', 'defaultValue': '小明'});
    expect(b.dialog?.kind, 'prompt');
    expect(b.dialog?.message, '名字？');
    b.answerDialog(true, '小红');
    await Future<void>.delayed(Duration.zero);
    final c = calls.lastWhere((c) => c.method == 'dialog');
    expect(c.arguments, {'dialogId': 3, 'accept': true, 'text': '小红'});
  });

  test('网页进程崩溃关掉标签页，window.close 也关掉', () async {
    final t1 = b.newTab()! as LinuxWebTab;
    final t2 = b.newTab()! as LinuxWebTab;
    await event('crashed', t2.viewId!);
    expect(b.tabs, [t1]);
    await event('close', t1.viewId!);
    expect(b.tabs, isEmpty);
  });

  test('摆放：当前标签页在占位处，其余停在窗口外；AI 操作状态同步给原生', () async {
    final layer = LinuxWebLayer(b);
    addTearDown(layer.dispose);
    final t1 = b.newTab()! as LinuxWebTab;
    final t2 = b.newTab()! as LinuxWebTab;
    b.parkedSize = const Size(800, 600);
    b.slotRect = const Rect.fromLTWH(400, 50, 800, 600);
    calls.clear();
    layer.sync();
    await Future<void>.delayed(Duration.zero);
    Map frameOf(int id) => calls.lastWhere((c) => c.method == 'frame' && (c.arguments as Map)['id'] == id).arguments as Map;
    expect(frameOf(t2.viewId!), {'id': t2.viewId, 'x': 400.0, 'y': 50.0, 'w': 800.0, 'h': 600.0});
    expect(frameOf(t1.viewId!), {'id': t1.viewId, 'x': -864.0, 'y': 0.0, 'w': 800.0, 'h': 600.0});
    // 没变化不重复发
    calls.clear();
    layer.sync();
    await Future<void>.delayed(Duration.zero);
    expect(calls.where((c) => c.method == 'frame'), isEmpty);
    b.active = const ActiveCall('c1', 's1', '点击');
    layer.sync();
    await Future<void>.delayed(Duration.zero);
    expect(calls.lastWhere((c) => c.method == 'aiDriving').arguments, {'on': true});
  });

  test('执行注入脚本：页面里没有就先注入，再 await exec', () async {
    final t = b.newTab()! as LinuxWebTab;
    var injected = false;
    replies['evaluate'] = (c) {
      final s = (c.arguments as Map)['script'] as String;
      if (s.startsWith('typeof')) return injected ? 'true' : 'false';
      injected = true;
      return 'true';
    };
    replies['call'] = (c) => '{"ok":true,"text":"${((c.arguments as Map)['args'] as Map)['json'].length}"}';
    final r = await t.exec('{"cmd":"state"}');
    expect(injected, isTrue);
    expect(r, '{"ok":true,"text":"15"}');
    final call = calls.lastWhere((c) => c.method == 'call');
    expect((call.arguments as Map)['body'], 'return await window.__limonAgent.exec(json);');
  });

  test('下载：用户点的交给系统浏览器，AI 触发的取消', () async {
    final opened = <String>[];
    final b2 = BrowserController(
      app: app,
      mobile: false,
      createTab: (c, {windowId}) => LinuxWebTab(c, windowId: windowId ?? nextId++),
      openExternal: opened.add,
      send: (m, p, body) async => {},
    );
    addTearDown(b2.dispose);
    final t = b2.newTab()! as LinuxWebTab;
    await event('download', t.viewId!, {'url': 'https://example.com/a.zip'});
    expect(opened, ['https://example.com/a.zip']);
    b2.active = const ActiveCall('c1', 's1', '点击');
    await event('download', t.viewId!, {'url': 'https://example.com/b.zip'});
    expect(opened.length, 1);
  });
}
