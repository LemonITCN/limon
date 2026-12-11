/// 登录令牌等小块机密的存放处。
///
/// macOS 上不放钥匙串：Limon 用自签证书签名（没有团队 ID），系统给这类应用的钥匙串条目按
/// 每次构建的代码摘要分区，每次升级后第一次读都会弹「Limon 想要访问你的钥匙串」要输登录密码。
/// 做法同 LemonGalaxy（LocalSecureStore）：改存数据目录下 `secrets/<键>`，目录 0700、文件 0600，
/// 只有本机这个用户能读；第一次用时从钥匙串接过来一次（最后弹一次），之后不再碰钥匙串。
/// 其他平台照旧用系统安全存储（flutter_secure_storage）。
library;

import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

class SecretStore {
  SecretStore._();

  static const _keychain = FlutterSecureStorage(
    // 不用数据保护钥匙串：那个要求带团队 ID 的签名与 keychain-access-groups 权限
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  static bool get _fileMode => Platform.isMacOS;

  static Future<Directory>? _dir;

  static Future<Directory> _secretsDir() => _dir ??= () async {
        final base = await getApplicationSupportDirectory();
        final d = Directory('${base.path}/secrets');
        if (!await d.exists()) await d.create(recursive: true);
        await _chmod('700', d.path);
        return d;
      }();

  static Future<void> _chmod(String mode, String path) async {
    try {
      await Process.run('/bin/chmod', [mode, path]);
    } catch (_) {}
  }

  static String _safe(String key) => key.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');

  static Future<String?> read(String key) async {
    if (!_fileMode) return _keychain.read(key: key);
    final d = await _secretsDir();
    final f = File('${d.path}/${_safe(key)}');
    if (await f.exists()) return f.readAsString();
    // 从钥匙串接过来一次：做过标记的键不再读钥匙串（读一次就会弹一次授权框）
    final mark = File('${d.path}/.from-keychain.${_safe(key)}');
    if (await mark.exists()) return null;
    String? v;
    try {
      v = await _keychain.read(key: key);
    } catch (_) {}
    await mark.writeAsString('');
    if (v == null || v.isEmpty) return null;
    await write(key, v);
    return v;
  }

  static Future<void> write(String key, String value) async {
    if (!_fileMode) return _keychain.write(key: key, value: value);
    final d = await _secretsDir();
    final f = File('${d.path}/${_safe(key)}');
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(value, flush: true);
    await _chmod('600', tmp.path);
    await tmp.rename(f.path);
    // 写过就不需要再从钥匙串接
    final mark = File('${d.path}/.from-keychain.${_safe(key)}');
    if (!await mark.exists()) await mark.writeAsString('');
  }

  static Future<void> delete(String key) async {
    if (!_fileMode) return _keychain.delete(key: key);
    final d = await _secretsDir();
    final f = File('${d.path}/${_safe(key)}');
    if (await f.exists()) await f.delete();
    // 不去删钥匙串里的旧条目：删也会弹授权框；标记过就再也不读它
    final mark = File('${d.path}/.from-keychain.${_safe(key)}');
    if (!await mark.exists()) await mark.writeAsString('');
  }
}
