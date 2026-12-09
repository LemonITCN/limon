/// Apple 上的生物识别解锁密钥（Secure Enclave P-256，docs/security.md 2.3）。
/// 只有 iOS / macOS 有原生实现；其他平台调用会抛 [MissingPluginException]。
library;

import 'package:flutter/services.dart';

/// 设备状态：[kind] 为 faceID / touchID / opticID / none，不可用时 [reason] 是给用户看的原因。
class AppleBiometricStatus {
  final String kind;
  final String reason;
  const AppleBiometricStatus(this.kind, this.reason);
}

/// 签名失败：[code] 为 cancel / lockout / unavailable / failed / invalidated。
class AppleBiometricException implements Exception {
  final String code;
  final String? message;
  const AppleBiometricException(this.code, this.message);

  @override
  String toString() => message ?? code;
}

abstract final class AppleBiometric {
  static const _ch = MethodChannel('limon/biometric');

  static Future<AppleBiometricStatus> status() async {
    final m = await _ch.invokeMapMethod<String, Object?>('status') ?? const {};
    return AppleBiometricStatus(m['kind'] as String? ?? 'none', m['reason'] as String? ?? '');
  }

  /// 生成新密钥：返回（硬件加密过的私钥句柄, 65 字节公钥）
  static Future<(Uint8List, Uint8List)> createKey() async {
    try {
      final m = await _ch.invokeMapMethod<String, Object?>('createKey') ?? const {};
      return (m['keyData'] as Uint8List, m['publicKey'] as Uint8List);
    } on PlatformException catch (e) {
      throw AppleBiometricException(e.code, e.message);
    }
  }

  /// 弹生物识别并签名，返回 DER 编码的 ECDSA 签名
  static Future<Uint8List> sign(Uint8List message, Uint8List keyData, {required String reason}) async {
    try {
      final r = await _ch.invokeMethod<Uint8List>('sign', {'message': message, 'keyData': keyData, 'reason': reason});
      if (r == null) throw const AppleBiometricException('failed', '没有通过验证');
      return r;
    } on PlatformException catch (e) {
      throw AppleBiometricException(e.code, e.message);
    }
  }
}
