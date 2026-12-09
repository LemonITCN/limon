/// AI 获取位置（docs/location.md）：服务器经事件流发 location_call，这里按精度取一次位置、反查城市，
/// 结果 POST /api/location/calls/{call_id}/result。location_cancel 时停掉、不回结果。
/// 系统定位在 [LocationBackend] 里（location_backends.dart），这里只有不依赖平台的规则，单元测试直接测。
library;

import 'dart:async';

import '../models/json.dart';

/// 失败代码表（docs/location.md 2.3）
enum LocationFail {
  off('off', '用户关闭了「允许 AI 获取位置」'),
  background('background', '设备上的 Limon 在后台，请打开 App'),
  denied('denied', '用户没有允许 Limon 使用位置（可以在系统设置里打开）'),
  restricted('restricted', '系统限制了这台设备使用定位'),
  disabled('disabled', '设备的系统定位服务没有打开'),
  timeout('timeout', '定位超时（可能在室内或信号不好）'),
  unavailable('unavailable', '暂时定位不到'),
  unsupported('unsupported', '这个客户端不支持定位');

  final String code;
  final String error;
  const LocationFail(this.code, this.error);
}

/// 定位失败：带代码与给模型看的原因（可以替换默认文字，例如 Windows 写明到哪里打开）
class LocationFailure implements Exception {
  final String code;
  final String error;
  const LocationFailure(this.code, this.error);
  LocationFailure.of(LocationFail f, [String? error])
      : code = f.code,
        error = error ?? f.error;

  Json toJson() => {'ok': false, 'code': code, 'error': error};

  @override
  String toString() => '$code: $error';
}

/// 一次位置
class LocationFix {
  final double latitude;
  final double longitude;
  final double? accuracyM;

  /// 定位时间（毫秒）；用了系统缓存位置时是缓存的时间
  final int timestamp;
  const LocationFix({required this.latitude, required this.longitude, this.accuracyM, required this.timestamp});
}

/// 反查结果；拿不到的字段留空字符串
class LocationPlace {
  final String country;
  final String province;
  final String city;
  final String district;
  final String address;
  const LocationPlace({this.country = '', this.province = '', this.city = '', this.district = '', this.address = ''});

  /// 系统反查结果 → 回报字段（照旧客户端：直辖市有时只给省级；城市级不带详细地址）
  factory LocationPlace.from({
    String? country,
    String? administrativeArea,
    String? subAdministrativeArea,
    String? locality,
    String? subLocality,
    String? name,
    String? street,
    required bool precise,
  }) {
    String t(String? s) => (s ?? '').trim();
    final province = t(administrativeArea);
    final city = t(locality).isNotEmpty ? t(locality) : (t(subAdministrativeArea).isNotEmpty ? t(subAdministrativeArea) : province);
    final district = t(subLocality);
    var address = '';
    if (precise) {
      final n = t(name);
      address = n.isNotEmpty && ![t(country), province, city, district].contains(n) ? n : t(street);
    }
    return LocationPlace(country: t(country), province: province, city: city, district: district, address: address);
  }
}

/// 回报成功的 JSON（docs/location.md 2.3）
Json locationSuccess(LocationFix fix, LocationPlace? place) {
  final p = place ?? const LocationPlace();
  return {
    'ok': true,
    'latitude': fix.latitude,
    'longitude': fix.longitude,
    if (fix.accuracyM != null && fix.accuracyM!.isFinite && fix.accuracyM! >= 0) 'accuracy_m': fix.accuracyM,
    'coord_system': 'WGS-84',
    'timestamp': fix.timestamp,
    'country': p.country,
    'province': p.province,
    'city': p.city,
    'district': p.district,
    'address': p.address,
  };
}

/// 系统定位（各平台一份）
abstract class LocationBackend {
  /// 权限（只在还没决定时弹系统框）→ 系统开关 → 取位置。城市级可以用 2 分钟内的系统缓存位置。
  /// 失败抛 [LocationFailure]。[cancel] 完成时尽快停下。
  Future<LocationFix> locate({required bool precise, required Future<void> cancel});

  /// 系统反查；没有或失败返回 null
  Future<LocationPlace?> reverse(LocationFix fix, {required bool precise});
}

/// 自己的定位等待（服务器给的总时限里，留给授权框的时间之外）
const locationFixWait = Duration(seconds: 20);

/// 反查最多等
const locationGeocodeWait = Duration(seconds: 5);

/// 城市级可以直接用的系统缓存位置
const locationCacheMaxAge = Duration(minutes: 2);

/// 服务器给的总时限：缺省 90 秒，至少 10 秒
Duration locationTotal(Object? timeoutMs) {
  final v = timeoutMs is num ? timeoutMs.toInt() : 90000;
  return Duration(milliseconds: v < 10000 ? 10000 : v);
}

class _Call {
  final Completer<void> cancel = Completer<void>();
  bool cancelled = false;
}

/// 处理 location_call / location_cancel（整个 App 一份）
class LocationService {
  final LocationBackend? backend;

  /// 本地开关（设置「允许 AI 获取位置」）
  final bool Function() enabled;

  /// App 在后台（只对手机有意义：桌面一律 false）
  final bool Function() inBackground;

  /// 回报结果
  final Future<void> Function(String callId, Json body) post;

  final Map<String, _Call> _calls = {};

  LocationService({required this.backend, required this.enabled, required this.inBackground, required this.post});

  /// 正在定位的请求数（测试用）
  int get running => _calls.length;

  /// 事件流消息：只认 location_call / location_cancel
  void onEvent(Json o) {
    switch (jStr(o['type'])) {
      case 'location_call':
        _start(o);
      case 'location_cancel':
        final c = _calls.remove(jStr(o['call_id']));
        if (c != null) _stop(c);
    }
  }

  /// 本地开关关了：还在定位的请求停下并回 off（照旧 Apple 客户端）
  void switchedOff() {
    final ids = _calls.keys.toList();
    for (final id in ids) {
      _stop(_calls.remove(id)!);
      _post(id, LocationFailure.of(LocationFail.off).toJson());
    }
  }

  /// 退出登录：停掉所有请求，不回结果
  void cancelAll() {
    for (final c in _calls.values) {
      _stop(c);
    }
    _calls.clear();
  }

  void _stop(_Call c) {
    c.cancelled = true;
    if (!c.cancel.isCompleted) c.cancel.complete();
  }

  void _start(Json o) {
    final id = jStr(o['call_id']);
    if (id.isEmpty || _calls.containsKey(id)) return;
    if (!enabled()) return _post(id, LocationFailure.of(LocationFail.off).toJson());
    if (inBackground()) return _post(id, LocationFailure.of(LocationFail.background).toJson());
    final b = backend;
    if (b == null) return _post(id, LocationFailure.of(LocationFail.unsupported).toJson());
    final precise = jStr(o['precision']) == 'precise';
    // 比服务器给的少 2 秒，保证结果先到
    final total = locationTotal(o['timeout_ms']) - const Duration(seconds: 2);
    final call = _Call();
    _calls[id] = call;
    unawaited(() async {
      Json body;
      try {
        body = await _run(b, precise, call).timeout(total, onTimeout: () => LocationFailure.of(LocationFail.timeout).toJson());
      } on LocationFailure catch (e) {
        body = e.toJson();
      } catch (e) {
        body = LocationFailure.of(LocationFail.unavailable).toJson();
      }
      // 被 location_cancel 取消的请求已经从表里删掉，不回结果
      if (_calls[id] != call) return;
      _calls.remove(id);
      _stop(call);
      _post(id, body);
    }());
  }

  Future<Json> _run(LocationBackend b, bool precise, _Call call) async {
    final fix = await b.locate(precise: precise, cancel: call.cancel.future);
    if (call.cancelled) return LocationFailure.of(LocationFail.timeout, '已停止').toJson();
    LocationPlace? place;
    try {
      place = await b.reverse(fix, precise: precise).timeout(locationGeocodeWait, onTimeout: () => null);
    } catch (_) {}
    return locationSuccess(fix, place);
  }

  void _post(String id, Json body) {
    unawaited(post(id, body).catchError((_) {}));
  }
}
