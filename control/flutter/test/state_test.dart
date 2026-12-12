// 不联网的单元测试：模型解析容错、消息分块、时间格式、会话控制器处理事件、事件分发。
import 'package:flutter_test/flutter_test.dart';
import 'package:limon/chat/blocks.dart';
import 'package:limon/core/server_addr.dart';
import 'package:limon/models/models.dart';
import 'package:limon/state/app_state.dart';
import 'package:limon/state/session_controller.dart';
import 'package:limon/state/storage.dart';
import 'package:limon/ui/format.dart';

void main() {
  test('模型解析：缺字段、类型不对不抛异常', () {
    final s = Session.fromJson({'id': 's1', 'status': 'waiting_confirm', 'pinned': 1, 'workers': ['w1', 3], 'model': null});
    expect(s.status, SessionStatus.waitingConfirm);
    expect(s.pinned, isTrue);
    expect(s.workers, ['w1']);
    expect(s.displayTitle, '新会话');
    final m = Message.fromJson({'id': 'm', 'role': 'tool', 'tool_calls': 'oops', 'attachments': [{'id': 'a', 'mime': 'image/png'}, 'x']});
    expect(m.role, MsgRole.tool);
    expect(m.toolCalls, isEmpty);
    expect(m.attachments.single.isImage, isTrue);
    expect(SessionEvent.parse({'kind': 'unknown'}), isNull);
    expect(SessionEvent.parse({'kind': 'text_delta', 'run_id': 'r', 'text': 'hi'}), isA<TextDelta>());
  });

  test('服务器地址解析', () {
    final a = ServerAddr.parse('https://example.com:9443/#sha256-${'AB' * 32}');
    expect(a.host, 'example.com');
    expect(a.port, 9443);
    expect(a.fingerprint, 'ab' * 32);
    expect(ServerAddr.parse('[::1]').baseUrl, 'https://[::1]:8443');
    expect(() => ServerAddr.parse('h#sha256-12'), throwsFormatException);
  });

  test('分块：连续工具调用合成一组，结果挂到调用上，show_ui 单独成块', () {
    final msgs = [
      Message.fromJson({'id': '1', 'seq': 1, 'role': 'user', 'text': 'q'}),
      Message.fromJson({'id': '2', 'seq': 2, 'role': 'assistant', 'text': '看看', 'tool_calls': [{'id': 'c1', 'name': 'run_command'}]}),
      Message.fromJson({'id': '3', 'seq': 3, 'role': 'tool', 'tool_call_id': 'c1', 'ok': true, 'text': 'out'}),
      Message.fromJson({'id': '4', 'seq': 4, 'role': 'assistant', 'tool_calls': [{'id': 'c2', 'name': 'read_file'}, {'id': 'c3', 'name': 'show_ui'}]}),
      Message.fromJson({'id': '5', 'seq': 5, 'role': 'tool', 'tool_call_id': 'c3', 'tool_name': 'show_ui', 'ui': {'id': 'u', 'component': {}}}),
      Message.fromJson({'id': '6', 'seq': 6, 'role': 'notice', 'text': '已停止'}),
    ];
    final b = buildBlocks(msgs);
    expect(b.map((e) => e.runtimeType).toList(), [UserBlock, TextBlock, StepsBlock, UiBlock, NoticeBlock]);
    final steps = (b[2] as StepsBlock).steps;
    expect(steps.map((s) => s.call.id), ['c1', 'c2']);
    expect(steps.first.result?.text, 'out');
    expect(steps.last.result, isNull);
  });

  test('时间格式与分组', () {
    final now = DateTime(2026, 12, 9, 15, 30);
    int at(DateTime d) => d.millisecondsSinceEpoch;
    expect(fmtTime(at(DateTime(2026, 12, 9, 8, 5)), now: now), '08:05');
    expect(fmtTime(at(DateTime(2026, 12, 8, 23, 1)), now: now), '昨天 23:01');
    expect(fmtTime(at(DateTime(2026, 3, 1)), now: now), '3月1日');
    expect(fmtTime(at(DateTime(2025, 3, 1)), now: now), '2025年3月1日');
    expect(TimeGroup.of(at(DateTime(2026, 12, 4)), now: now), TimeGroup.week);
    expect(TimeGroup.of(at(DateTime(2026, 11, 1)), now: now), TimeGroup.earlier);
  });

  test('会话控制器：流式增量、工具状态、确认、结束与出错', () {
    final app = AppState(storage: MemoryStorage());
    final c = SessionController(app, sessionId: 's1');
    c.handle(const RunStarted('r1'));
    expect(c.busy, isTrue);
    c.handle(const TextDelta('r1', '你'));
    c.handle(const TextDelta('r1', '好'));
    expect(c.live.text, '你好');
    c.handle(const ToolCallEvent('r1', ToolCall(id: 'c1', name: 'run_command')));
    expect(c.running['c1'], StepStatus.running);
    c.handle(MessageEvent(Message.fromJson({'id': 'm1', 'seq': 2, 'role': 'assistant', 'text': '你好'})));
    expect(c.live.text, isEmpty, reason: '落库消息替换流式内容');
    c.handle(MessageEvent(Message.fromJson({'id': 'm0', 'seq': 1, 'role': 'user', 'text': '在吗'})));
    expect(c.messages.map((m) => m.id), ['m0', 'm1'], reason: '按 seq 排序');
    c.handle(const ConfirmEvent('r1', ConfirmInfo(id: 'cf')));
    c.handle(const ConfirmResolved('cf', true, 'alice'));
    expect(c.confirms.single.approved, isTrue);
    expect(c.confirms.single.anchor, 'm1', reason: '卡片挂在出现时最后一条消息之后');
    c.handle(const ConfirmEvent('r1', ConfirmInfo(id: 'cf2')));
    c.handle(const RunFinished('r1', 'error', '模型出错'));
    expect(c.busy, isFalse);
    expect(c.error, '模型出错');
    expect(c.confirms.map((e) => e.info.id), ['cf'], reason: '处理过的卡片留在消息流里，没处理的随这一轮结束清掉');
    c.dispose();
  });

  test('插话与排队：落库前单独标出，落库后进消息流；停止时去掉', () {
    final app = AppState(storage: MemoryStorage());
    final c = SessionController(app, sessionId: 's1');
    c.handle(const RunStarted('r1'));
    c.upsertMessage(Message.fromJson({'id': 'q1', 'role': 'user', 'text': '换成 B 方案', 'queued': true, 'steer': true}));
    c.upsertMessage(Message.fromJson({'id': 'q2', 'role': 'user', 'text': '做完再帮我看看日志', 'queued': true}));
    expect(c.messages.where((m) => m.queued).map((m) => (m.id, m.steer)), [('q1', true), ('q2', false)]);
    // 服务器把插话放进对话：同 id 再推一次，有 seq、不再 queued
    c.handle(MessageEvent(Message.fromJson({'id': 'q1', 'seq': 5, 'role': 'user', 'text': '换成 B 方案'})));
    expect(c.messages.firstWhere((m) => m.id == 'q1').queued, isFalse);
    c.handle(const RunFinished('r1', 'cancelled', ''));
    expect(c.messages.map((m) => m.id), ['q1'], reason: '停止后排队的去掉，已进对话的留着');
    c.dispose();
  });

  test('事件分发：会话更新与删除、worker 上线、未读', () {
    final app = AppState(storage: MemoryStorage());
    app.handleEvent({'type': 'hello', 'unread': 2});
    expect(app.unread, 2);
    app.handleEvent({'type': 'session', 'session': {'id': 'a', 'title': 'A', 'updated_at': 1}});
    app.handleEvent({'type': 'session', 'session': {'id': 'b', 'title': 'B', 'updated_at': 2}});
    app.handleEvent({'type': 'session', 'session': {'id': 'a', 'title': 'A', 'updated_at': 1, 'pinned': true}});
    expect(app.sessions.map((s) => s.id), ['a', 'b'], reason: '置顶在前');
    app.handleEvent({'type': 'session_deleted', 'session_id': 'a'});
    expect(app.sessions.map((s) => s.id), ['b']);
    app.handleEvent({'type': 'worker', 'worker': {'id': 'w', 'name': 'PC', 'online': true}});
    expect(app.worker('w')?.online, isTrue);
    app.handleEvent({'type': 'notification', 'notification': {'id': 'n'}});
    expect(app.unread, 3);
  });

  test('偏好：服务器地址只记最近 5 个', () {
    final p = Prefs(MemoryStorage());
    for (var i = 0; i < 7; i++) {
      p.rememberServer('h$i:8443');
    }
    p.rememberServer('h3:8443');
    expect(p.servers, ['h3:8443', 'h6:8443', 'h5:8443', 'h4:8443', 'h2:8443']);
  });
}
