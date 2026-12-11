/// 鸿蒙端的平台能力（原生侧是 packages/limon_ohos 的 ArkTS，只在鸿蒙构建时加进依赖：control/flutter/ohos/pubspec_overlay.yaml）。
///
/// 原生侧除了自己的通道 `cn.lemonit.limon/ohos`，还直接实现了几个插件的默认通道，Dart 侧不用改：
/// - `plugins.it_nomads.com/flutter_secure_storage`（flutter_secure_storage）：HUKS 里不可导出的 AES-256-GCM 密钥加密后存 Preferences；
/// - `dev.fluttercommunity.plus/package_info`（package_info_plus）；
/// - `dev.fluttercommunity.plus/share`（share_plus）：系统分享面板（ShareKit）；
/// - `gal`（gal）：系统「保存到图库」确认框（showAssetsCreationDialog，不用相册权限）。
///
/// 自己的通道给 lib/platform 用：生物识别（HUKS P-256 签名密钥绑定指纹 / 人脸）、定位与反地理编码、系统通知。
/// 别的平台上这些方法都不该被调用（调用方先看 [LimonOhos.isOhos]）。
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 这台设备的系统名（登录时报给服务器、客户端标识）：鸿蒙报 harmony（与旧 ArkTS 客户端、网页后台一致）
String get platformOsName => kIsWeb ? 'web' : (LimonOhos.isOhos ? 'harmony' : Platform.operatingSystem);

/// 手机 / 平板系统：iOS、安卓、鸿蒙（进后台断开事件流、回前台重连，手机界面）
bool get isMobileOs => !kIsWeb && (Platform.isIOS || Platform.isAndroid || LimonOhos.isOhos);

/// 生物识别（userAuth）一种方式的状态
enum OhosBioState {
  /// 可用（ATL3：强生物识别）
  ok,

  /// 硬件支持但没有录入
  notEnrolled,

  /// 被锁定（失败次数太多）
  locked,

  /// 不支持
  unsupported,
}

class OhosBioStatus {
  final OhosBioState face;
  final OhosBioState fingerprint;
  const OhosBioStatus({required this.face, required this.fingerprint});

  bool get available => face == OhosBioState.ok || fingerprint == OhosBioState.ok;
}

/// 原生侧报的错：[code] 见各方法说明
class OhosException implements Exception {
  final String code;
  final String message;
  const OhosException(this.code, this.message);

  @override
  String toString() => '$code: $message';
}

class LimonOhos {
  LimonOhos._();

  static const MethodChannel _ch = MethodChannel('cn.lemonit.limon/ohos');

  /// 运行在鸿蒙上（鸿蒙分支的 Flutter，dart:io 的 operatingSystem 是 ohos）
  static bool get isOhos => !kIsWeb && Platform.operatingSystem == 'ohos';

  static Future<T?> _call<T>(String method, [Map<String, Object?>? args]) async {
    try {
      return await _ch.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      throw OhosException(e.code, e.message ?? e.code);
    }
  }

  // ---------------- 生物识别 ----------------

  static OhosBioState _state(Object? v) => switch (v) {
        'ok' => OhosBioState.ok,
        'notEnrolled' => OhosBioState.notEnrolled,
        'locked' => OhosBioState.locked,
        _ => OhosBioState.unsupported,
      };

  static Future<OhosBioStatus> bioStatus() async {
    final m = await _call<Map<Object?, Object?>>('bioStatus') ?? const {};
    return OhosBioStatus(face: _state(m['face']), fingerprint: _state(m['fingerprint']));
  }

  /// 生成 P-256 签名密钥（已有同名的先删），访问控制绑定指纹 / 人脸、新录入生物特征后作废。
  /// 返回公钥（X.509 SubjectPublicKeyInfo DER）base64。
  static Future<String> bioCreateKey(String alias) async => await _call<String>('bioCreateKey', {'alias': alias}) ?? '';

  /// 弹系统生物识别框后签名，返回 DER 编码的 ECDSA 签名 base64。
  /// 出错时 [OhosException.code]：cancel（用户取消）、invalidated（密钥没了或生物特征变过）、locked、unavailable、failed。
  static Future<String> bioSign(String alias, Uint8List data, String title) async =>
      await _call<String>('bioSign', {'alias': alias, 'data': data, 'title': title}) ?? '';

  static Future<void> bioDeleteKey(String alias) => _call<void>('bioDeleteKey', {'alias': alias});

  // ---------------- 定位 ----------------

  /// 定位一次（先查系统定位开关、要「使用期间」的位置权限）。返回 latitude、longitude、accuracy（米）、timestamp（毫秒）。
  /// 出错时 [OhosException.code]：denied、disabled、timeout、unavailable。
  static Future<Map<String, Object?>> locate({required bool precise, required int timeoutMs}) async {
    final m = await _call<Map<Object?, Object?>>('locate', {'precise': precise, 'timeoutMs': timeoutMs}) ?? const {};
    return m.map((k, v) => MapEntry('$k', v));
  }

  /// 系统反地理编码（中文）：country、province、city、district、address；查不到返回 null
  static Future<Map<String, String>?> reverseGeocode(double latitude, double longitude) async {
    final m = await _call<Map<Object?, Object?>>('reverseGeocode', {'latitude': latitude, 'longitude': longitude});
    if (m == null) return null;
    return m.map((k, v) => MapEntry('$k', v is String ? v : ''));
  }

  // ---------------- 系统通知 ----------------

  static void Function(String sessionId)? _onOpen;

  /// 点了系统通知：打开会话。启动时若是点通知拉起的，设置时立刻回调一次。
  static Future<void> setOnOpenSession(void Function(String sessionId) f) async {
    _onOpen = f;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'openSession') {
        final s = call.arguments;
        if (s is String && s.isNotEmpty) _onOpen?.call(s);
      }
      return null;
    });
    final launch = await _call<String>('takeLaunchSession');
    if (launch != null && launch.isNotEmpty) f(launch);
  }

  /// 要通知权限（系统弹框，拒绝也不影响使用）
  /// 系统扫码界面扫二维码：返回内容，用户取消返回 null
  static Future<String?> scanQr() => _call<String>('scanQr');

  static Future<void> requestNotificationPermission() => _call<void>('notifyPermission');

  /// 发一条本地通知；点击打开 [sessionId] 对应的会话
  static Future<void> notify({required int id, required String title, required String body, String? sessionId}) =>
      _call<void>('notify', {'id': id, 'title': title, 'body': body, 'sessionId': sessionId ?? ''});
}
