/// 生物识别解锁（docs/security.md 2.3）：安全硬件里的密钥只能在生物识别通过后签名。
/// - iOS / macOS：Secure Enclave P-256（packages/limon_biometric，照旧 Apple 客户端，不需要钥匙串权限）；
/// - 安卓：Keystore P-256，只认强生物识别，换了指纹 / 人脸即失效（biometric_signature）；
/// - Windows：Windows Hello RSA-2048（biometric_signature）；
/// - 鸿蒙：HUKS P-256，访问控制绑定指纹 / 人脸、新录入即失效，签名前先过 userAuth（packages/limon_ohos，照旧 ArkTS 客户端）；
/// - Linux：没有，设置里显示不可用。
///
/// 开启：生成密钥 → 登记公钥 → 立刻走一遍挑战签名确认服务器能验过 → 切换方式（照旧安卓客户端）。
/// 解锁：POST /api/auth/unlock/challenge → 签 `limon-unlock-v1|<令牌ID>|<挑战>` → POST /api/auth/unlock/biometric。
library;

import 'dart:convert';
import 'dart:io' show Platform;

import 'package:biometric_signature/biometric_signature.dart' as bs;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:limon_biometric/limon_biometric.dart';

import '../core/client.dart';
import '../models/json.dart';
import '../state/app_state.dart';
import 'ohos.dart';
import '../state/storage.dart' show SecureStoreProbe;

/// 设备上的生物识别
class BiometricInfo {
  final bool available;

  /// Face ID / 触控 ID / Optic ID / 指纹 / Windows Hello / 生物识别
  final String name;

  /// 面容类（解锁按钮用 scan-face 图标，否则 fingerprint）
  final bool face;

  /// 不可用的原因
  final String reason;

  const BiometricInfo({this.available = false, this.name = '生物识别', this.face = false, this.reason = '这台设备没有可用的生物识别，只能用验证码解锁。'});
}

/// 用户取消（不提示，转去验证码）
class BiometricCancelled implements Exception {
  const BiometricCancelled();
}

/// 生物识别失败：[message] 直接给用户看
class BiometricError implements Exception {
  final String message;

  /// 密钥已失效（换过指纹 / 面容）：本机记录要清掉
  final bool invalidated;
  const BiometricError(this.message, {this.invalidated = false});

  @override
  String toString() => message;
}

/// 平台实现
abstract class BiometricBackend {
  Future<BiometricInfo> probe();

  /// 生成新密钥：返回（公钥 base64，本机句柄）。句柄只在 Apple 上有内容（硬件加密过的私钥），其他平台用固定别名。
  Future<(String, String)> createKey({required String reason});

  /// 弹系统生物识别框并签名，返回签名 base64
  Future<String> sign(Uint8List message, String handle, {required String reason});

  Future<void> deleteKey(String handle);
}

BiometricBackend? platformBiometricBackend() {
  if (kIsWeb) return null;
  if (Platform.isIOS || Platform.isMacOS) return AppleBiometricBackend();
  if (Platform.isAndroid || Platform.isWindows) return KeystoreBiometricBackend();
  if (LimonOhos.isOhos) return OhosBiometricBackend();
  return null;
}

class AppleBiometricBackend implements BiometricBackend {
  @override
  Future<BiometricInfo> probe() async {
    final s = await AppleBiometric.status();
    return switch (s.kind) {
      'faceID' => const BiometricInfo(available: true, name: 'Face ID', face: true, reason: ''),
      'touchID' => const BiometricInfo(available: true, name: '触控 ID', reason: ''),
      'opticID' => const BiometricInfo(available: true, name: 'Optic ID', face: true, reason: ''),
      _ => BiometricInfo(reason: s.reason.isEmpty ? const BiometricInfo().reason : s.reason),
    };
  }

  @override
  Future<(String, String)> createKey({required String reason}) async {
    try {
      final (data, pub) = await AppleBiometric.createKey();
      return (base64.encode(pub), base64.encode(data));
    } on AppleBiometricException catch (e) {
      throw BiometricError(e.message ?? '生成密钥失败');
    }
  }

  @override
  Future<String> sign(Uint8List message, String handle, {required String reason}) async {
    try {
      final sig = await AppleBiometric.sign(message, base64.decode(handle), reason: reason);
      return base64.encode(sig);
    } on AppleBiometricException catch (e) {
      if (e.code == 'cancel') throw const BiometricCancelled();
      throw BiometricError(e.message ?? '没有通过验证', invalidated: e.code == 'invalidated');
    }
  }

  /// Secure Enclave 私钥只有句柄在本机记录里：删掉记录即作废
  @override
  Future<void> deleteKey(String handle) async {}
}

/// 安卓 Keystore / Windows Hello（biometric_signature）
class KeystoreBiometricBackend implements BiometricBackend {
  static const alias = 'limon_unlock_key';
  final _b = bs.BiometricSignature();

  bool get _win => !kIsWeb && Platform.isWindows;

  @override
  Future<BiometricInfo> probe() async {
    final a = await _b.biometricAuthAvailable();
    final types = a.availableBiometrics ?? const [];
    final face = types.contains(bs.BiometricType.face) && !types.contains(bs.BiometricType.fingerprint);
    final name = _win ? 'Windows Hello' : (face ? '人脸' : '指纹');
    if (a.canAuthenticate == true) return BiometricInfo(available: true, name: name, face: face, reason: '');
    final reason = _win
        ? '这台电脑没有设置 Windows Hello，只能用验证码解锁。'
        : (a.hasEnrolledBiometrics == false ? '这台设备还没有录入指纹或人脸。' : '这台设备没有可用的强生物识别，只能用验证码解锁。');
    return BiometricInfo(name: name, face: face, reason: reason);
  }

  @override
  Future<(String, String)> createKey({required String reason}) async {
    await _b.deleteKeys(keyAlias: alias);
    final r = await _b.createKeys(
      keyAlias: alias,
      promptMessage: reason,
      config: bs.CreateKeysConfig(
        keyTypes: [_win ? bs.KeyType.rsa2048 : bs.KeyType.ecdsaP256],
        enforceBiometric: false,
        setInvalidatedByBiometricEnrollment: true,
        useDeviceCredentials: false,
        cancelButtonText: '取消',
      ),
    );
    final pub = r.publicKey;
    if (pub == null || pub.isEmpty) throw _error(r.code, r.error);
    return (pub, alias);
  }

  @override
  Future<String> sign(Uint8List message, String handle, {required String reason}) async {
    final r = await _b.createSignatureFromBytes(
      payload: message,
      keyAlias: alias,
      promptMessage: reason,
      config: bs.CreateSignatureConfig(cancelButtonText: '改用验证码', allowDeviceCredentials: false),
    );
    final sig = r.signature;
    if (sig != null && sig.isNotEmpty) return sig;
    throw _error(r.code, r.error);
  }

  @override
  Future<void> deleteKey(String handle) async {
    try {
      await _b.deleteKeys(keyAlias: alias);
    } catch (_) {}
  }

  Exception _error(bs.BiometricError? code, String? error) => switch (code) {
        bs.BiometricError.userCanceled || bs.BiometricError.systemCanceled => const BiometricCancelled(),
        bs.BiometricError.keyInvalidated || bs.BiometricError.keyNotFound =>
          const BiometricError('指纹或人脸有变动，生物识别解锁已失效，请用验证码解锁后在设置里重新开启', invalidated: true),
        bs.BiometricError.lockedOut || bs.BiometricError.lockedOutPermanent => const BiometricError('生物识别已被锁定，请改用验证码'),
        bs.BiometricError.notAvailable || bs.BiometricError.notEnrolled || bs.BiometricError.notSupported => const BiometricError('生物识别不可用，请改用验证码'),
        bs.BiometricError.securityUpdateRequired => const BiometricError('需要先更新系统安全补丁'),
        _ => BiometricError(error == null || error.isEmpty ? '没有通过验证' : error),
      };
}

/// 鸿蒙：HUKS P-256 签名密钥（公钥 SPKI DER，签名 DER），签名前系统弹指纹 / 人脸框
class OhosBiometricBackend implements BiometricBackend {
  static const alias = 'limon_unlock_key';

  @override
  Future<BiometricInfo> probe() async {
    final s = await LimonOhos.bioStatus();
    final faceOk = s.face == OhosBioState.ok, fpOk = s.fingerprint == OhosBioState.ok;
    // 两种都能用时按指纹显示（与安卓一致）；只有人脸时按人脸
    final face = faceOk && !fpOk;
    final name = faceOk && fpOk ? '生物识别' : (face ? '人脸' : '指纹');
    if (s.available) return BiometricInfo(available: true, name: name, face: face, reason: '');
    if (s.face == OhosBioState.locked || s.fingerprint == OhosBioState.locked) {
      return BiometricInfo(name: name, face: face, reason: '生物识别已被锁定，请稍后再试或改用验证码。');
    }
    if (s.face == OhosBioState.notEnrolled || s.fingerprint == OhosBioState.notEnrolled) {
      return BiometricInfo(name: name, face: face, reason: '这台设备还没有录入指纹或人脸。');
    }
    return BiometricInfo(name: name, face: face, reason: '这台设备没有可用的强生物识别，只能用验证码解锁。');
  }

  @override
  Future<(String, String)> createKey({required String reason}) async {
    try {
      final pub = await LimonOhos.bioCreateKey(alias);
      if (pub.isEmpty) throw const BiometricError('生成密钥失败');
      return (pub, alias);
    } on OhosException catch (e) {
      throw BiometricError(e.message);
    }
  }

  @override
  Future<String> sign(Uint8List message, String handle, {required String reason}) async {
    try {
      final sig = await LimonOhos.bioSign(alias, message, reason);
      if (sig.isEmpty) throw const BiometricError('没有通过验证');
      return sig;
    } on OhosException catch (e) {
      throw switch (e.code) {
        'cancel' => const BiometricCancelled(),
        'invalidated' => const BiometricError('指纹或人脸有变动，生物识别解锁已失效，请用验证码解锁后在设置里重新开启', invalidated: true),
        'locked' => const BiometricError('生物识别已被锁定，请改用验证码'),
        'unavailable' => const BiometricError('生物识别不可用，请改用验证码'),
        _ => BiometricError(e.message.isEmpty ? '没有通过验证' : e.message),
      };
    }
  }

  @override
  Future<void> deleteKey(String handle) async {
    try {
      await LimonOhos.bioDeleteKey(alias);
    } catch (_) {}
  }
}

/// 本机登记的生物识别密钥（绑定当前令牌）
class BioKeyRecord {
  final String tokenId;
  final String keyId;
  final String handle;
  const BioKeyRecord({required this.tokenId, required this.keyId, required this.handle});

  factory BioKeyRecord.fromJson(Json j) => BioKeyRecord(tokenId: jStr(j['token_id']), keyId: jStr(j['key_id']), handle: jStr(j['handle']));
  Json toJson() => {'token_id': tokenId, 'key_id': keyId, 'handle': handle};
}

/// 记录存放处（系统安全存储；测试用内存）
abstract class BioKeyStore {
  Future<BioKeyRecord?> load();
  Future<void> save(BioKeyRecord? r);
}

class SecureBioKeyStore implements BioKeyStore {
  static const _key = 'limon.biometric';
  static const _s = FlutterSecureStorage(
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  @override
  Future<BioKeyRecord?> load() async {
    try {
      if (!await SecureStoreProbe.available()) return null;
      final s = await _s.read(key: _key);
      if (s == null || s.isEmpty) return null;
      final r = BioKeyRecord.fromJson(jMap(jsonDecode(s)));
      return r.keyId.isEmpty ? null : r;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> save(BioKeyRecord? r) async {
    try {
      if (!await SecureStoreProbe.available()) return;
      if (r == null) {
        await _s.delete(key: _key);
      } else {
        await _s.write(key: _key, value: jsonEncode(r.toJson()));
      }
    } catch (_) {}
  }
}

class MemoryBioKeyStore implements BioKeyStore {
  BioKeyRecord? record;
  MemoryBioKeyStore([this.record]);
  @override
  Future<BioKeyRecord?> load() async => record;
  @override
  Future<void> save(BioKeyRecord? r) async => record = r;
}

/// 签名内容（与服务器 server/src/auth.rs 一致）
Uint8List unlockMessage(String tokenId, String nonce) => Uint8List.fromList(utf8.encode('limon-unlock-v1|$tokenId|$nonce'));

/// 解锁的结果
enum BioUnlockResult { ok, cancelled, failed }

/// 生物识别解锁的业务流程（整个 App 一份）
class BiometricUnlock {
  final AppState app;
  final BiometricBackend? backend;
  final BioKeyStore store;

  BiometricInfo info = const BiometricInfo();
  BioKeyRecord? record;

  BiometricUnlock(this.app, this.backend, this.store);

  /// 查设备能力、读本机记录（启动时、回到前台时）
  Future<void> refresh() async {
    final b = backend;
    if (b != null) {
      try {
        info = await b.probe();
      } catch (_) {
        info = const BiometricInfo();
      }
    }
    record = await store.load();
  }

  String get _tokenId => app.me?.tokenId.isNotEmpty == true ? app.me!.tokenId : (app.creds?.tokenId ?? '');

  /// 解锁页能不能用生物识别：方式选了生物识别、本机有这个令牌的密钥、设备可用
  bool get canUnlock {
    final r = record;
    return backend != null &&
        info.available &&
        app.me?.security.launchMethod == 'biometric' &&
        r != null &&
        (r.tokenId.isEmpty || _tokenId.isEmpty || r.tokenId == _tokenId);
  }

  /// 解锁：成功后进主界面；失败时 [onError] 收到给用户看的话
  Future<BioUnlockResult> unlock({void Function(String message)? onError}) async {
    final c = app.client, r = record, b = backend;
    if (c == null || r == null || b == null) return BioUnlockResult.failed;
    try {
      final ch = jMap(await c.post('/api/auth/unlock/challenge'));
      final nonce = jStr(ch['nonce']);
      // 挑战里带回当前令牌 ID（锁定时也能拿到）
      final tid = jStr(ch['token_id']).isNotEmpty ? jStr(ch['token_id']) : _tokenId;
      if (tid.isEmpty || nonce.isEmpty) {
        onError?.call('取不到本机的登录信息，请改用验证码');
        return BioUnlockResult.failed;
      }
      final sig = await b.sign(unlockMessage(tid, nonce), r.handle, reason: '解锁 Limon');
      await c.post('/api/auth/unlock/biometric', {'key_id': r.keyId, 'nonce': nonce, 'signature': sig});
      await app.resume(cold: false);
      return BioUnlockResult.ok;
    } on BiometricCancelled {
      return BioUnlockResult.cancelled;
    } on BiometricError catch (e) {
      if (e.invalidated) await _forget();
      onError?.call(e.message);
      return BioUnlockResult.failed;
    } on LimonError catch (e) {
      onError?.call(e.message);
      return BioUnlockResult.failed;
    } catch (e) {
      onError?.call('没有通过验证');
      return BioUnlockResult.failed;
    }
  }

  Future<void> _forget() async {
    final r = record;
    record = null;
    await store.save(null);
    if (r != null) await backend?.deleteKey(r.handle);
  }

  /// 设置「进入 App 的验证方式」：返回出错文字（取消时 null）
  Future<String?> setLaunchMethod(String method) async {
    final c = app.client, s = app.me?.security, b = backend;
    if (c == null || s == null) return null;
    if (method == s.launchMethod) return null;
    if (method == 'biometric') {
      if (b == null || !info.available) return info.reason;
      String? keyId;
      try {
        final (pub, handle) = await b.createKey(reason: '开启${info.name}解锁');
        final k = jMap(await c.post('/api/me/biometric-keys', {'public_key': pub, 'label': _deviceName()}));
        keyId = jStr(k['key_id']);
        // 立刻验证一次：确认这台设备的生物识别能签名、服务器能验过
        final ch = jMap(await c.post('/api/auth/unlock/challenge'));
        final nonce = jStr(ch['nonce']);
        final tid = jStr(ch['token_id']).isNotEmpty ? jStr(ch['token_id']) : _tokenId;
        final sig = await b.sign(unlockMessage(tid, nonce), handle, reason: '开启${info.name}解锁');
        await c.post('/api/auth/unlock/biometric', {'key_id': keyId, 'nonce': nonce, 'signature': sig});
        await c.put('/api/me/security', {'twofa_mode': s.twofaMode, 'launch_method': 'biometric', 'lock_after_s': s.lockAfterS});
        // 换掉这台设备以前登记的密钥
        final old = record?.keyId;
        if (old != null && old.isNotEmpty && old != keyId) {
          try {
            await c.delete('/api/me/biometric-keys/$old');
          } catch (_) {}
        }
        record = BioKeyRecord(tokenId: tid, keyId: keyId, handle: handle);
        await store.save(record);
        return null;
      } catch (e) {
        if (keyId != null && keyId.isNotEmpty) {
          try {
            await c.delete('/api/me/biometric-keys/$keyId');
          } catch (_) {}
        }
        if (record == null) await b.deleteKey('');
        if (e is BiometricCancelled) return null;
        if (e is BiometricError) return e.message;
        if (e is LimonError) return e.message;
        return '开启失败';
      }
    }
    // 改回验证码：删掉这台设备的密钥
    try {
      await c.put('/api/me/security', {'twofa_mode': s.twofaMode, 'launch_method': method, 'lock_after_s': s.lockAfterS});
    } on LimonError catch (e) {
      return e.message;
    }
    final key = record?.keyId ?? s.biometricKeys.where((k) => k.currentDevice).firstOrNull?.id;
    if (key != null && key.isNotEmpty) {
      try {
        await c.delete('/api/me/biometric-keys/$key');
      } catch (_) {}
    }
    await _forget();
    return null;
  }

  String _deviceName() {
    if (kIsWeb) return 'Web';
    try {
      final h = Platform.localHostname;
      if (h.isNotEmpty) return h;
    } catch (_) {}
    return platformOsName;
  }
}
