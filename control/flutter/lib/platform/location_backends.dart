/// 各平台的系统定位（docs/location.md 3）：
/// - iOS / macOS / 安卓 / Windows：geolocator（安卓强制用系统 LocationManager，不依赖 Google Play 服务）；
///   iOS / macOS / 安卓用系统反地理编码（geocoding，中文），Windows 反查要地图 Key，不查。
/// - Linux：GeoClue2（D-Bus），DesktopId cn.lemonit.Limon；没有 GeoClue 或桌面没运行授权代理时回 unsupported。
/// - 鸿蒙：系统 LocationKit 与反地理编码（packages/limon_ohos，照旧 ArkTS 客户端）。
library;

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';
import 'package:geoclue/geoclue.dart';
import 'package:geocoding/geocoding.dart' as gc;
import 'package:geolocator/geolocator.dart';

import 'location.dart';
import 'ohos.dart';

/// 真窗口测试里换成假定位（不弹系统授权框）
@visibleForTesting
LocationBackend? debugLocationBackend;

/// 这个平台的系统定位；不支持的平台（网页）返回 null
LocationBackend? platformLocationBackend() {
  if (debugLocationBackend != null) return debugLocationBackend;
  if (kIsWeb) return null;
  if (LimonOhos.isOhos) return OhosLocationBackend();
  if (Platform.isLinux) return GeoClueBackend();
  if (Platform.isIOS || Platform.isAndroid || Platform.isMacOS || Platform.isWindows) return GeolocatorBackend();
  return null;
}

class GeolocatorBackend implements LocationBackend {
  static const _winHint = '（可以在 Windows 设置 → 隐私和安全性 → 位置 里打开）';

  bool get _win => Platform.isWindows;

  LocationFailure _denied() => _win
      ? const LocationFailure('denied', '用户没有允许 Limon 使用位置$_winHint')
      : LocationFailure.of(LocationFail.denied);

  LocationFailure _disabled() => _win
      ? const LocationFailure('disabled', '设备的系统定位服务没有打开$_winHint')
      : LocationFailure.of(LocationFail.disabled);

  LocationSettings _settings(bool precise) {
    final accuracy = precise ? LocationAccuracy.best : LocationAccuracy.low;
    if (Platform.isAndroid) {
      return AndroidSettings(accuracy: precise ? LocationAccuracy.high : LocationAccuracy.medium, forceLocationManager: true, timeLimit: locationFixWait);
    }
    if (Platform.isIOS || Platform.isMacOS) {
      // 只申请使用期间的定位：不开后台更新（没有 UIBackgroundModes location 时打开会崩）
      return AppleSettings(accuracy: accuracy, timeLimit: locationFixWait, allowBackgroundLocationUpdates: false);
    }
    return LocationSettings(accuracy: precise ? LocationAccuracy.high : LocationAccuracy.medium, timeLimit: locationFixWait);
  }

  @override
  Future<LocationFix> locate({required bool precise, required Future<void> cancel}) async {
    try {
      // 系统定位总开关
      if (!await Geolocator.isLocationServiceEnabled()) throw _disabled();
      // 授权：只在还没决定时请求（安卓「拒绝过一次」也还能再弹）；永久拒绝不弹框
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      switch (perm) {
        case LocationPermission.denied:
        case LocationPermission.deniedForever:
          throw _denied();
        default:
          break;
      }
      // 城市级先用 2 分钟内的系统缓存
      if (!precise) {
        try {
          final last = await Geolocator.getLastKnownPosition(forceAndroidLocationManager: true);
          if (last != null && DateTime.now().difference(last.timestamp) <= locationCacheMaxAge && last.accuracy >= 0) {
            return _fix(last);
          }
        } catch (_) {}
      }
      final pos = await Geolocator.getCurrentPosition(locationSettings: _settings(precise));
      return _fix(pos);
    } on LocationFailure {
      rethrow;
    } on TimeoutException {
      throw LocationFailure.of(LocationFail.timeout);
    } on PermissionDeniedException {
      throw _denied();
    } on LocationServiceDisabledException {
      throw _disabled();
    } on PermissionRequestInProgressException {
      throw LocationFailure.of(LocationFail.timeout, '等待系统定位授权超时');
    } catch (e) {
      debugPrint('定位失败：$e');
      throw LocationFailure.of(LocationFail.unavailable);
    }
  }

  LocationFix _fix(Position p) => LocationFix(
        latitude: p.latitude,
        longitude: p.longitude,
        accuracyM: p.accuracy,
        timestamp: p.timestamp.millisecondsSinceEpoch,
      );

  @override
  Future<LocationPlace?> reverse(LocationFix fix, {required bool precise}) async {
    if (!(Platform.isIOS || Platform.isMacOS || Platform.isAndroid)) return null;
    try {
      final g = gc.Geocoding(locale: const Locale('zh', 'CN'));
      final list = await g.placemarkFromCoordinates(fix.latitude, fix.longitude);
      if (list.isEmpty) return null;
      final p = list.first;
      return LocationPlace.from(
        country: p.country,
        administrativeArea: p.administrativeArea,
        subAdministrativeArea: p.subAdministrativeArea,
        locality: p.locality,
        subLocality: p.subLocality,
        name: p.name,
        street: p.street,
        precise: precise,
      );
    } catch (_) {
      // 国内很多安卓设备没有反查后端：只回经纬度
      return null;
    }
  }
}

/// 鸿蒙：LocationKit（只申请使用期间的位置权限）。城市级先用 2 分钟内的系统缓存位置。
class OhosLocationBackend implements LocationBackend {
  @override
  Future<LocationFix> locate({required bool precise, required Future<void> cancel}) async {
    try {
      final m = await Future.any<Map<String, Object?>?>([
        LimonOhos.locate(precise: precise, timeoutMs: locationFixWait.inMilliseconds),
        cancel.then((_) => null),
      ]);
      if (m == null) throw LocationFailure.of(LocationFail.timeout, '已停止');
      final lat = m['latitude'], lon = m['longitude'], acc = m['accuracy'], ts = m['timestamp'];
      if (lat is! num || lon is! num) throw LocationFailure.of(LocationFail.unavailable);
      return LocationFix(
        latitude: lat.toDouble(),
        longitude: lon.toDouble(),
        accuracyM: acc is num && acc >= 0 ? acc.roundToDouble() : null,
        timestamp: ts is num && ts > 0 ? ts.toInt() : DateTime.now().millisecondsSinceEpoch,
      );
    } on LocationFailure {
      rethrow;
    } on OhosException catch (e) {
      final known = LocationFail.values.where((f) => f.code == e.code).firstOrNull;
      throw known == null ? LocationFailure.of(LocationFail.unavailable) : LocationFailure(known.code, e.message.isEmpty ? known.error : e.message);
    } catch (e) {
      debugPrint('定位失败：$e');
      throw LocationFailure.of(LocationFail.unavailable);
    }
  }

  @override
  Future<LocationPlace?> reverse(LocationFix fix, {required bool precise}) async {
    try {
      final m = await LimonOhos.reverseGeocode(fix.latitude, fix.longitude).timeout(locationGeocodeWait);
      if (m == null) return null;
      return LocationPlace.from(
        country: m['country'],
        administrativeArea: m['province'],
        subAdministrativeArea: m['subAdministrativeArea'],
        locality: m['city'],
        subLocality: m['district'],
        name: m['address'],
        street: m['street'],
        precise: precise,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Linux：GeoClue2。照旧 Linux 客户端：CreateClient（旧版只有 GetClient）→ DesktopId、精度 → Start → 等位置 → Stop。
class GeoClueBackend implements LocationBackend {
  static const desktopId = 'cn.lemonit.Limon';
  static const _noService = '这台电脑没有安装 GeoClue 定位服务，这个客户端不支持定位';
  static const _noAgent = '这台电脑没有运行 GeoClue 定位授权代理，这个客户端暂时不能定位';

  /// D-Bus 报错 → 失败代码（AccessDenied 里写 disabled 的是系统定位总开关关着）
  static LocationFailure classify(String err) {
    if (err.contains('ServiceUnknown') || err.contains('NameHasNoOwner') || err.contains('ServiceNotFound') || err.contains('SpawnFailed')) {
      return const LocationFailure('unsupported', _noService);
    }
    if (err.contains('AccessDenied')) {
      return err.contains('disabled') ? LocationFailure.of(LocationFail.disabled) : LocationFailure.of(LocationFail.denied);
    }
    if (err.contains('Timeout') || err.contains('NoReply')) return LocationFailure.of(LocationFail.timeout);
    return LocationFailure.of(LocationFail.unavailable);
  }

  @override
  Future<LocationFix> locate({required bool precise, required Future<void> cancel}) async {
    final manager = GeoClueManager();
    GeoClueClient? client;
    var created = false;
    var started = false;
    try {
      await manager.connect().timeout(const Duration(seconds: 10));
      // 桌面没有运行定位代理时 GeoClue 会一直挂着这一步：10 秒后按不支持处理
      try {
        client = await manager.createClient().timeout(const Duration(seconds: 10));
        created = true;
      } on TimeoutException {
        throw const LocationFailure('unsupported', _noAgent);
      } catch (e) {
        if (!'$e'.contains('UnknownMethod')) rethrow;
        client = await manager.getClient().timeout(const Duration(seconds: 10), onTimeout: () => throw const LocationFailure('unsupported', _noAgent));
      }
      await client.setDesktopId(desktopId);
      await client.setRequestedAccuracyLevel(precise ? GeoClueAccuracyLevel.exact : GeoClueAccuracyLevel.city);
      // Start 时 GeoClue 问桌面的定位代理要授权，第一次会弹系统框
      await client.start();
      started = true;
      final c = client;
      final loc = c.location ??
          await Future.any<GeoClueLocation?>([
            c.locationUpdated.first,
            cancel.then((_) => null),
          ]).timeout(locationFixWait, onTimeout: () => throw LocationFailure.of(LocationFail.timeout));
      if (loc == null) throw LocationFailure.of(LocationFail.timeout, '已停止');
      final lat = loc.latitude, lon = loc.longitude;
      if (!lat.isFinite || !lon.isFinite || lat.abs() > 90 || lon.abs() > 180) throw LocationFailure.of(LocationFail.unavailable);
      return LocationFix(
        latitude: lat,
        longitude: lon,
        accuracyM: loc.accuracy.isFinite && loc.accuracy > 0 ? loc.accuracy.roundToDouble() : null,
        timestamp: (loc.timestamp ?? DateTime.now()).millisecondsSinceEpoch,
      );
    } on LocationFailure {
      rethrow;
    } on TimeoutException {
      throw LocationFailure.of(LocationFail.timeout);
    } catch (e) {
      throw classify('$e');
    } finally {
      // 无论成功、失败还是取消，都把 GeoClue 客户端停掉
      final c = client;
      if (c != null) {
        if (started) await c.stop().catchError((_) {});
        if (created) await manager.deleteClient(c).catchError((_) {});
      }
      await manager.close().catchError((_) {});
    }
  }

  /// Linux 没有系统反地理编码：只回经纬度
  @override
  Future<LocationPlace?> reverse(LocationFix fix, {required bool precise}) async => null;
}
