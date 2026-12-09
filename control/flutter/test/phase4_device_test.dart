// 第 4 阶段平台能力 A 的逻辑测试：定位请求处理（docs/location.md）、系统通知该不该弹、生物识别签名内容与可用判断、
// 粘贴图片的格式识别、事件流接到平台能力。
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:limon/models/models.dart';
import 'package:limon/platform/attach_input.dart';
import 'package:limon/platform/biometric.dart';
import 'package:limon/platform/device.dart';
import 'package:limon/platform/location.dart';
import 'package:limon/platform/location_backends.dart' show GeoClueBackend;
import 'package:limon/platform/notifier.dart';
import 'package:limon/state/app_state.dart';
import 'package:limon/state/storage.dart';

class FakeBackend implements LocationBackend {
  Object? fail;
  LocationPlace? place;
  Duration delay = Duration.zero;
  Duration reverseDelay = Duration.zero;
  int calls = 0;
  bool? lastPrecise;

  @override
  Future<LocationFix> locate({required bool precise, required Future<void> cancel}) async {
    calls++;
    lastPrecise = precise;
    if (delay > Duration.zero) await Future.any([Future.delayed(delay), cancel]);
    if (fail != null) throw fail!;
    return const LocationFix(latitude: 30.274151, longitude: 120.155153, accuracyM: 35, timestamp: 1765180800000);
  }

  @override
  Future<LocationPlace?> reverse(LocationFix fix, {required bool precise}) async {
    if (reverseDelay > Duration.zero) await Future.delayed(reverseDelay);
    return place;
  }
}

class Posts {
  final List<(String, Json)> items = [];
  Future<void> post(String id, Json body) async => items.add((id, body));
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

class FakeNotifier extends SystemNotifier {
  final List<LimonNotification> shown = [];
  @override
  Future<void> show(LimonNotification n) async => shown.add(n);
}

class FakeBio implements BiometricBackend {
  @override
  Future<BiometricInfo> probe() async => const BiometricInfo(available: true, name: 'Face ID', face: true, reason: '');
  @override
  Future<(String, String)> createKey({required String reason}) async => ('pub', 'handle');
  @override
  Future<String> sign(Uint8List message, String handle, {required String reason}) async => 'sig';
  @override
  Future<void> deleteKey(String handle) async {}
}

void main() {
  group('定位请求', () {
    late FakeBackend backend;
    late Posts posts;
    late bool enabled;
    late bool background;
    late LocationService svc;

    setUp(() {
      backend = FakeBackend();
      posts = Posts();
      enabled = true;
      background = false;
      svc = LocationService(backend: backend, enabled: () => enabled, inBackground: () => background, post: posts.post);
    });

    test('城市级成功：带反查字段，城市级不带详细地址', () async {
      backend.place = LocationPlace.from(country: '中国', administrativeArea: '浙江省', locality: '杭州市', subLocality: '西湖区', name: '文三路 100 号', precise: false);
      svc.onEvent({'type': 'location_call', 'call_id': 'c1', 'precision': 'city', 'timeout_ms': 90000});
      await settle();
      expect(posts.items, hasLength(1));
      final (id, body) = posts.items.single;
      expect(id, 'c1');
      expect(body['ok'], true);
      expect(body['latitude'], 30.274151);
      expect(body['accuracy_m'], 35);
      expect(body['coord_system'], 'WGS-84');
      expect(body['timestamp'], 1765180800000);
      expect(body['city'], '杭州市');
      expect(body['province'], '浙江省');
      expect(body['district'], '西湖区');
      expect(body['address'], '');
      expect(backend.lastPrecise, false);
      expect(svc.running, 0);
    });

    test('精确：带详细地址；反查失败只回经纬度', () async {
      backend.place = LocationPlace.from(country: '中国', administrativeArea: '上海市', name: '人民广场', street: '人民大道', precise: true);
      svc.onEvent({'type': 'location_call', 'call_id': 'c1', 'precision': 'precise'});
      await settle();
      final body = posts.items.single.$2;
      expect(body['address'], '人民广场');
      // 直辖市只给省级时城市用省级
      expect(body['city'], '上海市');
      expect(backend.lastPrecise, true);

      backend.place = null;
      svc.onEvent({'type': 'location_call', 'call_id': 'c2', 'precision': 'precise'});
      await settle();
      final b2 = posts.items.last.$2;
      expect(b2['ok'], true);
      expect(b2['city'], '');
      expect(b2['address'], '');
    });

    test('开关关着回 off，后台回 background，没有定位能力回 unsupported', () async {
      enabled = false;
      svc.onEvent({'type': 'location_call', 'call_id': 'a'});
      enabled = true;
      background = true;
      svc.onEvent({'type': 'location_call', 'call_id': 'b'});
      await settle();
      expect(posts.items.map((e) => e.$2['code']), ['off', 'background']);
      expect(backend.calls, 0);

      final none = LocationService(backend: null, enabled: () => true, inBackground: () => false, post: posts.post);
      none.onEvent({'type': 'location_call', 'call_id': 'c'});
      await settle();
      expect(posts.items.last.$2, {'ok': false, 'code': 'unsupported', 'error': '这个客户端不支持定位'});
    });

    test('定位失败按代码回报；其他异常回 unavailable', () async {
      backend.fail = LocationFailure.of(LocationFail.denied);
      svc.onEvent({'type': 'location_call', 'call_id': 'a'});
      await settle();
      expect(posts.items.last.$2['code'], 'denied');
      expect(posts.items.last.$2['error'], contains('系统设置'));
      backend.fail = StateError('x');
      svc.onEvent({'type': 'location_call', 'call_id': 'b'});
      await settle();
      expect(posts.items.last.$2['code'], 'unavailable');
    });

    test('location_cancel：停掉，不回结果；同一个请求不重复处理', () async {
      backend.delay = const Duration(seconds: 5);
      svc.onEvent({'type': 'location_call', 'call_id': 'a'});
      svc.onEvent({'type': 'location_call', 'call_id': 'a'});
      expect(svc.running, 1);
      svc.onEvent({'type': 'location_cancel', 'call_id': 'a'});
      await settle();
      expect(svc.running, 0);
      expect(posts.items, isEmpty);
      expect(backend.calls, 1);
    });

    test('开关关掉时还在定位的请求回 off', () async {
      backend.delay = const Duration(seconds: 5);
      svc.onEvent({'type': 'location_call', 'call_id': 'a'});
      svc.switchedOff();
      await settle();
      expect(posts.items.single.$2['code'], 'off');
      expect(svc.running, 0);
    });

    testWidgets('超过服务器给的时限（少 2 秒）回 timeout；反查最多等 5 秒', (t) async {
      backend.delay = const Duration(minutes: 5);
      svc.onEvent({'type': 'location_call', 'call_id': 'a', 'timeout_ms': 12000});
      await t.pump(const Duration(seconds: 9));
      expect(posts.items, isEmpty);
      await t.pump(const Duration(seconds: 2));
      expect(posts.items.single.$2['code'], 'timeout');

      backend
        ..delay = Duration.zero
        ..reverseDelay = const Duration(seconds: 30)
        ..place = const LocationPlace(city: '杭州市');
      svc.onEvent({'type': 'location_call', 'call_id': 'b'});
      await t.pump(const Duration(seconds: 6));
      expect(posts.items.last.$1, 'b');
      expect(posts.items.last.$2['ok'], true);
      expect(posts.items.last.$2['city'], '');
      // 走完假定位与假反查留下的计时器
      await t.pump(const Duration(minutes: 5));
    });

    test('总时限：缺省 90 秒，至少 10 秒', () {
      expect(locationTotal(null), const Duration(seconds: 90));
      expect(locationTotal(3000), const Duration(seconds: 10));
      expect(locationTotal(60000), const Duration(seconds: 60));
    });

    test('GeoClue 报错分类', () {
      expect(GeoClueBackend.classify('org.freedesktop.DBus.Error.ServiceUnknown: x').code, 'unsupported');
      expect(GeoClueBackend.classify('org.freedesktop.DBus.Error.AccessDenied: Geolocation disabled for UID 1000').code, 'disabled');
      expect(GeoClueBackend.classify('org.freedesktop.DBus.Error.AccessDenied: not allowed').code, 'denied');
      expect(GeoClueBackend.classify('org.freedesktop.DBus.Error.NoReply').code, 'timeout');
      expect(GeoClueBackend.classify('boom').code, 'unavailable');
    });
  });

  group('系统通知', () {
    test('设置关着不弹；在前台看着这个会话不弹；其他情况都弹', () {
      expect(shouldNotify(enabled: false, foreground: false, activeSessionId: null, sessionId: 's1'), false);
      expect(shouldNotify(enabled: true, foreground: true, activeSessionId: 's1', sessionId: 's1'), false);
      expect(shouldNotify(enabled: true, foreground: true, activeSessionId: 's2', sessionId: 's1'), true);
      expect(shouldNotify(enabled: true, foreground: false, activeSessionId: 's1', sessionId: 's1'), true);
      expect(shouldNotify(enabled: true, foreground: true, activeSessionId: null, sessionId: null), true);
    });

    test('通知 ID 稳定且非负', () {
      expect(notificationIntId('n1'), notificationIntId('n1'));
      expect(notificationIntId('abc') >= 0, true);
    });
  });

  group('生物识别', () {
    test('签名内容与服务器一致', () {
      expect(utf8.decode(unlockMessage('tok', 'nonce')), 'limon-unlock-v1|tok|nonce');
    });

    test('能不能用生物识别解锁：方式、本机密钥、令牌、设备', () async {
      final app = AppState(storage: MemoryStorage());
      app.me = const Me(user: User(id: 'u', username: 'a'), tokenId: 't1', security: SecurityInfo(totpEnabled: true, twofaMode: 'launch', launchMethod: 'biometric'));
      final store = MemoryBioKeyStore(const BioKeyRecord(tokenId: 't1', keyId: 'k1', handle: 'h'));
      final b = BiometricUnlock(app, FakeBio(), store);
      expect(b.canUnlock, false);
      await b.refresh();
      expect(b.info.name, 'Face ID');
      expect(b.canUnlock, true);
      // 换了令牌（重新登录过）：旧密钥不能用
      app.me = const Me(user: User(id: 'u', username: 'a'), tokenId: 't2', security: SecurityInfo(twofaMode: 'launch', launchMethod: 'biometric'));
      expect(b.canUnlock, false);
      // 方式是验证码
      app.me = const Me(user: User(id: 'u', username: 'a'), tokenId: 't1', security: SecurityInfo(twofaMode: 'launch', launchMethod: 'totp'));
      expect(b.canUnlock, false);
      // 没有平台实现（Linux）
      final none = BiometricUnlock(app, null, store);
      await none.refresh();
      expect(none.canUnlock, false);
    });

    test('本机记录序列化', () {
      const r = BioKeyRecord(tokenId: 't', keyId: 'k', handle: 'h');
      final r2 = BioKeyRecord.fromJson(jsonDecode(jsonEncode(r.toJson())) as Map<String, dynamic>);
      expect((r2.tokenId, r2.keyId, r2.handle), ('t', 'k', 'h'));
    });
  });

  group('附件', () {
    test('按文件头认图片格式', () {
      expect(sniffImageMime(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])), 'image/png');
      expect(sniffImageMime(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0])), 'image/jpeg');
      expect(sniffImageMime(Uint8List.fromList(utf8.encode('GIF89a'))), 'image/gif');
      expect(sniffImageMime(Uint8List.fromList([...utf8.encode('RIFF'), 0, 0, 0, 0, ...utf8.encode('WEBP')])), 'image/webp');
      expect(sniffImageMime(Uint8List.fromList(utf8.encode('hello'))), isNull);
      expect(imageName('粘贴的图片', 'image/png'), '粘贴的图片.png');
    });
  });

  group('接到事件流', () {
    testWidgets('notification 事件按规则弹通知；location_call 交给定位', (t) async {
      final app = AppState(storage: MemoryStorage());
      final n = FakeNotifier();
      final backend = FakeBackend();
      final d = DevicePlatform.forTest(app, biometric: BiometricUnlock(app, FakeBio(), MemoryBioKeyStore()), locationBackend: backend, notifier: n);
      d.attach();
      addTearDown(d.detach);
      app.handleEvent({
        'type': 'notification',
        'notification': {'id': 'n1', 'kind': 'task_done', 'title': '任务完成', 'body': '每周磁盘巡检', 'session_id': 's1'},
      });
      expect(n.shown.single.title, '任务完成');
      expect(app.unread, 1);
      app.prefs.systemNotify = false;
      app.handleEvent({'type': 'notification', 'notification': {'id': 'n2', 'title': 'x'}});
      expect(n.shown, hasLength(1));

      // 没登录时没有 client：回报丢掉，但定位照样跑完
      app.handleEvent({'type': 'location_call', 'call_id': 'c1'});
      await t.runAsync(settle);
      expect(backend.calls, 1);
      expect(d.location.running, 0);

      // 关掉「允许 AI 获取位置」：正在定位的请求停下
      backend.delay = const Duration(minutes: 1);
      app.handleEvent({'type': 'location_call', 'call_id': 'c2'});
      expect(d.location.running, 1);
      await app.setLocationEnabled(false);
      expect(d.location.running, 0);
      await t.pump(const Duration(minutes: 2));
    });
  });

}
