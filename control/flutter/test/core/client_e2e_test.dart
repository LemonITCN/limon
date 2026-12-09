// 连接层对真服务器的端到端测试（不经 Flutter 绑定，用 `dart test test/core/client_e2e_test.dart` 跑）。
//
// 照 scripts/e2e.py：本机起假大模型（scripts/fake_llm.py）与 limon-server（target/debug，先
// `cargo build -p limon-server -p limon-worker`），走初始化管理员、加供应商、建用户，
// 再用 LimonClient 测登录、请求、上传下载、事件流流式消息、指纹不对时报错。测完停进程、删临时目录。
// 没编服务器时整组跳过；LIMON_BIN 可指定二进制目录。
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:limon/core/client.dart';
import 'package:limon/core/server_addr.dart';
import 'package:test/test.dart';

const port = 18643;
const llmPort = 18998;

Directory _repoRoot() {
  var d = Directory.current.absolute;
  for (var i = 0; i < 6; i++) {
    if (File('${d.path}/scripts/fake_llm.py').existsSync()) return d;
    d = d.parent;
  }
  return Directory.current;
}

final root = _repoRoot();
final binDir = Platform.environment['LIMON_BIN'] ?? '${root.path}/target/debug';
final serverBin = '$binDir/limon-server';

/// 测试用的 TOTP（SHA-1、6 位、30 秒）
String totp(String secretB32) {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
  final clean = secretB32.replaceAll('=', '').toUpperCase();
  final bytes = <int>[];
  var buf = 0, bits = 0;
  for (final ch in clean.split('')) {
    buf = (buf << 5) | alphabet.indexOf(ch);
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      bytes.add((buf >> bits) & 0xff);
    }
  }
  final t = DateTime.now().millisecondsSinceEpoch ~/ 1000 ~/ 30;
  final msg = ByteData(8)..setInt64(0, t);
  final h = Hmac(sha1, bytes).convert(msg.buffer.asUint8List()).bytes;
  final o = h.last & 15;
  final v = ((h[o] & 0x7f) << 24) | (h[o + 1] << 16) | (h[o + 2] << 8) | h[o + 3];
  return (v % 1000000).toString().padLeft(6, '0');
}

/// 管理后台请求（Cookie + CSRF），不校验证书
class Admin {
  final HttpClient http = HttpClient()..badCertificateCallback = (_, _, _) => true;
  String cookie = '';
  String csrf = '';

  Future<dynamic> req(String method, String path, [Object? body]) async {
    final r = await http.openUrl(method, Uri.parse('https://127.0.0.1:$port$path'));
    r.headers.contentType = ContentType.json;
    if (cookie.isNotEmpty) r.headers.set('cookie', cookie);
    if (csrf.isNotEmpty) r.headers.set('x-limon-csrf', csrf);
    if (body != null) r.write(jsonEncode(body));
    final resp = await r.close();
    for (final c in resp.cookies) {
      if (c.name == 'limon_admin') cookie = 'limon_admin=${c.value}';
    }
    final text = await resp.transform(utf8.decoder).join();
    if (resp.statusCode >= 300) throw 'HTTP ${resp.statusCode} $method $path: $text';
    return text.isEmpty ? null : jsonDecode(text);
  }
}

void main() {
  final skip = File(serverBin).existsSync() ? null : '没有 $serverBin（先 cargo build -p limon-server）';

  group('LimonClient 对真服务器', skip: skip, () {
    late Directory tmp;
    final procs = <Process>[];
    late String fingerprint;
    late LimonClient client;
    final admin = Admin();

    setUpAll(() async {
      tmp = Directory.systemTemp.createTempSync('limon-flutter-e2e-');
      procs.add(await Process.start('python3', ['${root.path}/scripts/fake_llm.py', '$llmPort']));
      procs.add(await Process.start(
        serverBin,
        ['--data-dir', '${tmp.path}/srv', '--port', '$port', '--public-host', '127.0.0.1', 'run'],
        environment: {'LIMON_TEST_OPENCODE_MODELS': 'http://127.0.0.1:$llmPort/zen/go/v1/models'},
      ));
      final log = IOSink(File('${tmp.path}/srv.log').openWrite());
      procs.last.stdout.listen(log.add);
      procs.last.stderr.listen(log.add);
      dynamic state;
      for (var i = 0; i < 100; i++) {
        try {
          state = await admin.req('GET', '/api/setup/state');
          break;
        } catch (_) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
      expect(state, isNotNull, reason: '服务器没起来');
      fingerprint = ServerAddr.parse('127.0.0.1:$port#${state['fingerprint']}').fingerprint!;

      final setup = File('${tmp.path}/srv/keys/setup.token').readAsStringSync().trim();
      final r = await admin.req('POST', '/api/setup/admin', {'setup_token': setup, 'username': 'admin', 'password': 'admin-password-1'});
      final r2 = await admin.req('POST', '/api/setup/totp', {'ticket': r['ticket'], 'code': totp(r['secret'] as String)});
      admin.csrf = r2['csrf'] as String;
      final p = await admin.req('POST', '/api/admin/providers', {'name': '本机假模型', 'kind': 'volcengine', 'api_key': 'sk-test-not-real-0000', 'base_url': 'http://127.0.0.1:$llmPort'});
      await admin.req('PUT', '/api/admin/providers/${p['id']}/models/fake-chat', {'model_id': 'fake-chat', 'enabled': true});
      await admin.req('POST', '/api/admin/users', {
        'username': 'alice',
        'password': 'alice-password-1',
        'display_name': 'Alice',
        'models': {'all': true, 'list': []},
      });
      client = LimonClient(ServerAddr.parse('127.0.0.1:$port#sha256-$fingerprint'), clientName: 'test/0.0.0', version: '0.0.0');
    });

    tearDownAll(() async {
      client.close();
      admin.http.close(force: true);
      for (final p in procs) {
        p.kill();
        await p.exitCode.timeout(const Duration(seconds: 5), onTimeout: () {
          p.kill(ProcessSignal.sigkill);
          return -1;
        });
      }
      tmp.deleteSync(recursive: true);
    });

    test('公共接口：/api/info', () async {
      final info = await client.get('/api/info');
      expect(info['product'], 'limon');
    });

    test('登录：错误密码给出服务器的 message；首次登录要改密码', () async {
      try {
        await client.post('/api/auth/login', {'username': 'alice', 'password': 'wrong-password', 'device_name': 'test', 'platform': 'test'});
        fail('错误密码应当失败');
      } on LimonError catch (e) {
        expect(e.status, 401);
        expect(e.message, isNotEmpty);
      }
      final lr = await client.post('/api/auth/login', {'username': 'alice', 'password': 'alice-password-1', 'device_name': 'test', 'platform': 'test'});
      expect(lr['must_change_password'], isTrue);
      client.token = lr['token'] as String;
      try {
        await client.get('/api/workers');
        fail('没改初始密码前不能用');
      } on LimonError catch (e) {
        expect(e.code, 'password_change_required');
      }
      await client.post('/api/me/password', {'old_password': 'alice-password-1', 'new_password': 'alice-password-2'});
      final lr2 = await client.post('/api/auth/login', {'username': 'alice', 'password': 'alice-password-2', 'device_name': 'test', 'platform': 'test'});
      client.token = lr2['token'] as String;
      final me = await client.get('/api/me');
      expect(me['user']['username'], 'alice');
      final models = await client.get('/api/models') as List;
      expect(models.map((m) => m['model_id']), contains('fake-chat'));
    });

    test('上传带进度、下载取回同样内容', () async {
      final data = Uint8List.fromList(List.generate(700 * 1024, (i) => i % 251));
      var last = 0;
      final a = await client.upload('测试 "文件".bin', 'application/octet-stream', data, progress: (sent, total) {
        expect(sent, greaterThanOrEqualTo(last));
        expect(total, greaterThan(data.length));
        last = sent;
      });
      expect(a['size'], data.length);
      expect(last, greaterThan(data.length));
      final back = await client.download('/api/attachments/${a['id']}');
      expect(back, data);
    });

    test('事件流：hello、会话事件、流式文字与落库消息一致', () async {
      final events = <Map<String, dynamic>>[];
      final states = <EventState>[];
      final connected = Completer<void>();
      final finished = Completer<void>();
      client.connectEvents(
        onEvent: (e) {
          events.add(e);
          if (e['type'] == 'event' && e['event']['kind'] == 'run_finished' && !finished.isCompleted) finished.complete();
        },
        onState: (s) {
          states.add(s);
          if (s == EventState.connected && !connected.isCompleted) connected.complete();
        },
      );
      await connected.future.timeout(const Duration(seconds: 10));
      final s = await client.post('/api/sessions', {
        'model': {'provider_id': (await client.get('/api/models') as List).first['provider_id'], 'model_id': 'fake-chat'},
        'permission': 'full',
        'workers': <String>[],
      });
      final sid = s['id'] as String;
      client.subscribe(sid);
      // 订阅消息先到服务器再发消息
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final m = await client.post('/api/sessions/$sid/messages', {'text': '你的角色是什么', 'attachments': <String>[]});
      expect(m['role'], 'user');
      await finished.future.timeout(const Duration(seconds: 30));

      expect(events.first['type'], 'hello');
      final sessionEvents = [for (final e in events) if (e['type'] == 'event' && e['session_id'] == sid) e['event'] as Map<String, dynamic>];
      final kinds = sessionEvents.map((e) => e['kind']).toList();
      expect(kinds, contains('run_started'));
      expect(kinds, contains('text_delta'));
      expect(kinds.last, 'run_finished');
      final streamed = sessionEvents.where((e) => e['kind'] == 'text_delta').map((e) => e['text']).join();
      final done = sessionEvents.where((e) => e['kind'] == 'message' && e['message']['role'] == 'assistant').last['message'];
      expect(streamed, done['text']);
      expect(streamed, startsWith('ROLE:'));
      expect(events.any((e) => e['type'] == 'session' && e['session']['id'] == sid), isTrue);
      client.disconnectEvents();
    });

    test('事件流令牌无效时报 unauthorized', () async {
      final bad = LimonClient(client.addr, clientName: 'test/0.0.0', version: '0.0.0')..token = 'lmn_invalid';
      final done = Completer<EventState>();
      bad.connectEvents(onEvent: (_) {}, onState: (s) {
        if (s == EventState.unauthorized && !done.isCompleted) done.complete(s);
      });
      expect(await done.future.timeout(const Duration(seconds: 10)), EventState.unauthorized);
      bad.close();
    });

    test('指纹不对时报错且说明是指纹问题', () async {
      final wrong = fingerprint.replaceRange(0, 2, fingerprint.startsWith('00') ? '11' : '00');
      final c = LimonClient(ServerAddr.parse('127.0.0.1:$port#sha256-$wrong'), clientName: 'test/0.0.0', version: '0.0.0');
      try {
        await c.get('/api/info');
        fail('指纹不对应当失败');
      } on LimonError catch (e) {
        expect(e.isNetwork, isTrue);
        expect(e.message, contains('指纹'));
      } finally {
        c.close();
      }
    });

    test('没有指纹时按系统根证书校验，自签证书被拒', () async {
      final c = LimonClient(ServerAddr.parse('127.0.0.1:$port'), clientName: 'test/0.0.0', version: '0.0.0');
      try {
        await c.get('/api/info');
        fail('自签证书不该通过系统校验');
      } on LimonError catch (e) {
        expect(e.isNetwork, isTrue);
      } finally {
        c.close();
      }
    });
  });
}
