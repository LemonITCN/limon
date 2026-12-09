/// 本地存储：令牌放系统安全存储（flutter_secure_storage），其余偏好放 shared_preferences。
/// 测试里用 [MemoryStorage]，不碰平台插件。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';

/// 登录凭证（服务器地址 + 令牌）
class Credentials {
  final String server;
  final String token;
  final String tokenId;
  final String username;

  const Credentials({
    required this.server,
    required this.token,
    this.tokenId = '',
    this.username = '',
  });

  factory Credentials.fromJson(Json j) => Credentials(
    server: jStr(j['server']),
    token: jStr(j['token']),
    tokenId: jStr(j['token_id']),
    username: jStr(j['username']),
  );

  Json toJson() => {
    'server': server,
    'token': token,
    'token_id': tokenId,
    'username': username,
  };

  Credentials withTokenId(String id) => Credentials(
    server: server,
    token: token,
    tokenId: id,
    username: username,
  );
}

/// 外观
enum ThemePref {
  system('跟随系统'),
  light('浅色'),
  dark('深色');

  final String label;
  const ThemePref(this.label);

  static ThemePref parse(String? v) => ThemePref.values.firstWhere(
    (e) => e.name == v,
    orElse: () => ThemePref.system,
  );
}

/// 桌面发送快捷键
enum SendKey {
  enter('Enter 发送'),
  modEnter('⌘/Ctrl + Enter 发送');

  final String label;
  const SendKey(this.label);

  static SendKey parse(String? v) =>
      v == 'modEnter' ? SendKey.modEnter : SendKey.enter;
}

/// 存储后端
abstract class Storage {
  Future<Credentials?> loadCredentials();
  Future<void> saveCredentials(Credentials? c);
  String? getString(String key);
  Future<void> setString(String key, String? value);
}

/// 系统安全存储是否可用。Linux 上 flutter_secure_storage 走 Secret Service（D-Bus 上的
/// org.freedesktop.secrets），没有密钥环时插件抛 C++ 异常直接让进程退出，Dart 里接不住，
/// 所以先探测；不可用时登录令牌只在这次运行里有效（同旧 Linux 客户端）。
class SecureStoreProbe {
  static Future<bool>? _ok;

  static Future<bool> available() => _ok ??= _probe();

  static Future<bool> _probe() async {
    if (!Platform.isLinux) return true;
    final bus = DBusClient.session();
    try {
      final names = await bus.listNames().timeout(const Duration(seconds: 2));
      if (names.contains('org.freedesktop.secrets')) return true;
      final activatable = await bus.listActivatableNames().timeout(
        const Duration(seconds: 2),
      );
      return activatable.contains('org.freedesktop.secrets');
    } catch (_) {
      return false;
    } finally {
      unawaited(bus.close());
    }
  }
}

/// 平台实现
class PlatformStorage implements Storage {
  static const _secureKey = 'limon.credentials';
  final SharedPreferences _prefs;
  final FlutterSecureStorage _secure;

  PlatformStorage._(this._prefs, this._secure, this._secureOk);

  /// 系统安全存储不可用时（见 [SecureStoreProbe]），令牌只放内存
  final bool _secureOk;
  String? _memCreds;

  static Future<PlatformStorage> open() async {
    final prefs = await SharedPreferences.getInstance();
    const secure = FlutterSecureStorage(
      // 不用数据保护钥匙串：那个要求带团队 ID 的签名与 keychain-access-groups 权限，开发版用不了
      mOptions: MacOsOptions(usesDataProtectionKeychain: false),
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.first_unlock_this_device,
      ),
    );
    return PlatformStorage._(prefs, secure, await SecureStoreProbe.available());
  }

  @override
  Future<Credentials?> loadCredentials() async {
    try {
      final s = _secureOk ? await _secure.read(key: _secureKey) : _memCreds;
      if (s == null || s.isEmpty) return await _migrateLegacy();
      final c = Credentials.fromJson(jMap(jsonDecode(s)));
      return c.token.isEmpty ? null : c;
    } catch (_) {
      return null;
    }
  }

  /// 旧的原生客户端（0.1.8 及以前，SwiftUI）把登录信息存在钥匙串 service「cn.lemonit.limon」、
  /// account「credentials」里，JSON 字段 server / token / tokenId / username。覆盖升级后第一次启动
  /// 接过来，用户不用重新登录；接过来后删掉旧条目。
  Future<Credentials?> _migrateLegacy() async {
    if (!_secureOk || !(Platform.isMacOS || Platform.isIOS)) return null;
    try {
      const legacy = FlutterSecureStorage(
        mOptions: MacOsOptions(accountName: 'cn.lemonit.limon', usesDataProtectionKeychain: false),
        iOptions: IOSOptions(accountName: 'cn.lemonit.limon'),
      );
      final s = await legacy.read(key: 'credentials');
      if (s == null || s.isEmpty) return null;
      final j = jMap(jsonDecode(s));
      final c = Credentials(server: jStr(j['server']), token: jStr(j['token']), tokenId: jStr(j['tokenId']), username: jStr(j['username']));
      if (c.server.isEmpty || c.token.isEmpty) return null;
      await saveCredentials(c);
      await legacy.delete(key: 'credentials');
      return c;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> saveCredentials(Credentials? c) async {
    try {
      if (!_secureOk) {
        _memCreds = c == null ? null : jsonEncode(c.toJson());
      } else if (c == null) {
        await _secure.delete(key: _secureKey);
      } else {
        await _secure.write(key: _secureKey, value: jsonEncode(c.toJson()));
      }
    } catch (_) {}
  }

  @override
  String? getString(String key) => _prefs.getString(key);

  @override
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      await _prefs.remove(key);
    } else {
      await _prefs.setString(key, value);
    }
  }
}

/// 内存实现（测试、golden）
class MemoryStorage implements Storage {
  Credentials? creds;
  final Map<String, String> values = {};

  MemoryStorage({this.creds, Map<String, String>? values}) {
    if (values != null) this.values.addAll(values);
  }

  @override
  Future<Credentials?> loadCredentials() async => creds;

  @override
  Future<void> saveCredentials(Credentials? c) async => creds = c;

  @override
  String? getString(String key) => values[key];

  @override
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

/// 偏好设置（同步读，异步写）
class Prefs {
  final Storage store;
  Prefs(this.store);

  List<String> get servers {
    try {
      return jStrList(jsonDecode(store.getString('servers') ?? '[]'));
    } catch (_) {
      return const [];
    }
  }

  /// 记最近 5 个服务器地址（最新的在前）
  void rememberServer(String s) {
    final l = [s, ...servers.where((e) => e != s)];
    store.setString('servers', jsonEncode(l.take(5).toList()));
  }

  void forgetServer(String s) => store.setString(
    'servers',
    jsonEncode(servers.where((e) => e != s).toList()),
  );

  String get lastUsername => store.getString('last_username') ?? '';
  set lastUsername(String v) => store.setString('last_username', v);

  ThemePref get theme => ThemePref.parse(store.getString('theme'));
  set theme(ThemePref v) => store.setString('theme', v.name);

  SendKey get sendKey => SendKey.parse(store.getString('send_key'));
  set sendKey(SendKey v) => store.setString('send_key', v.name);

  ModelRef? get lastModel {
    try {
      return ModelRef.tryParse(
        jsonDecode(store.getString('last_model') ?? 'null'),
      );
    } catch (_) {
      return null;
    }
  }

  set lastModel(ModelRef? m) =>
      store.setString('last_model', m == null ? null : jsonEncode(m.toJson()));

  List<String> get lastWorkers {
    try {
      return jStrList(jsonDecode(store.getString('last_workers') ?? '[]'));
    } catch (_) {
      return const [];
    }
  }

  set lastWorkers(List<String> v) =>
      store.setString('last_workers', jsonEncode(v));

  Permission get lastPermission =>
      Permission.parse(store.getString('last_permission'));
  set lastPermission(Permission p) =>
      store.setString('last_permission', p.name);

  // 第 3 阶段：设备上的开关（存本地）

  /// 允许 AI 获取位置（默认打开，docs/location.md 1）
  bool get locationEnabled => store.getString('location_enabled') != 'false';
  set locationEnabled(bool v) =>
      store.setString('location_enabled', v ? 'true' : 'false');

  /// 系统通知（默认打开）
  bool get systemNotify => store.getString('system_notify') != 'false';
  set systemNotify(bool v) =>
      store.setString('system_notify', v ? 'true' : 'false');

  /// 内置浏览器开关（默认打开，docs/browser.md 1；开关同时报 PUT /api/me/browser）
  bool get browserEnabled => store.getString('browser_enabled') != 'false';
  set browserEnabled(bool v) =>
      store.setString('browser_enabled', v ? 'true' : 'false');

  /// 内置浏览器「一直允许」的网站（主机名，带端口时带端口）
  List<String> get browserAlwaysSites {
    try {
      return jStrList(
        jsonDecode(store.getString('browser_always_sites') ?? '[]'),
      );
    } catch (_) {
      return const [];
    }
  }

  set browserAlwaysSites(List<String> v) =>
      store.setString('browser_always_sites', jsonEncode(v));
}
