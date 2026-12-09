import 'json.dart';

/// 用户（docs/api.md 2）
class User {
  final String id;
  final String username;
  final String displayName;
  final String email;
  final String role;

  const User({required this.id, required this.username, this.displayName = '', this.email = '', this.role = 'user'});

  factory User.fromJson(Json j) => User(
        id: jStr(j['id']),
        username: jStr(j['username']),
        displayName: jStr(j['display_name']),
        email: jStr(j['email']),
        role: jStr(j['role'], 'user'),
      );

  /// 显示名（没有就用用户名）
  String get name => displayName.isEmpty ? username : displayName;
}

class BiometricKeyInfo {
  final String id;
  final String label;
  final int createdAt;
  final bool currentDevice;

  const BiometricKeyInfo({required this.id, this.label = '', this.createdAt = 0, this.currentDevice = false});

  factory BiometricKeyInfo.fromJson(Json j) =>
      BiometricKeyInfo(id: jStr(j['id']), label: jStr(j['label']), createdAt: jInt(j['created_at']), currentDevice: jBool(j['current_device']));
}

/// 两步验证与锁定设置
class SecurityInfo {
  final bool totpEnabled;

  /// off / login / launch
  final String twofaMode;

  /// totp / biometric
  final String launchMethod;
  final int lockAfterS;
  final List<BiometricKeyInfo> biometricKeys;

  const SecurityInfo({this.totpEnabled = false, this.twofaMode = 'off', this.launchMethod = 'totp', this.lockAfterS = 300, this.biometricKeys = const []});

  factory SecurityInfo.fromJson(Json j) => SecurityInfo(
        totpEnabled: jBool(j['totp_enabled']),
        twofaMode: jStr(j['twofa_mode'], 'off'),
        launchMethod: jStr(j['launch_method'], 'totp'),
        lockAfterS: jInt(j['lock_after_s'], 300),
        biometricKeys: jList(j['biometric_keys'], BiometricKeyInfo.fromJson),
      );
}

/// GET /api/me
class Me {
  final User user;
  final SecurityInfo security;
  final bool locked;
  final bool mustChangePassword;
  final String tokenId;
  final int maxUploadMb;
  final bool webSearchAvailable;
  final bool browser;

  const Me({
    required this.user,
    this.security = const SecurityInfo(),
    this.locked = false,
    this.mustChangePassword = false,
    this.tokenId = '',
    this.maxUploadMb = 100,
    this.webSearchAvailable = false,
    this.browser = false,
  });

  factory Me.fromJson(Json j) => Me(
        user: User.fromJson(jMap(j['user'])),
        security: SecurityInfo.fromJson(jMap(j['security'])),
        locked: jBool(j['locked']),
        mustChangePassword: jBool(j['must_change_password']),
        tokenId: jStr(j['token_id']),
        maxUploadMb: jInt(j['max_upload_mb'], 100),
        webSearchAvailable: jBool(j['web_search_available']),
        browser: jBool(j['browser']),
      );
}

/// POST /api/auth/login 与 /login/totp 的结果：要么有令牌，要么要验证码。
class LoginResult {
  final String? token;
  final User? user;
  final bool mustChangePassword;
  final bool needTotp;
  final String? ticket;

  const LoginResult({this.token, this.user, this.mustChangePassword = false, this.needTotp = false, this.ticket});

  factory LoginResult.fromJson(Json j) => LoginResult(
        token: jStrOrNull(j['token']),
        user: jMapOrNull(j['user']) == null ? null : User.fromJson(jMap(j['user'])),
        mustChangePassword: jBool(j['must_change_password']),
        needTotp: jBool(j['need_totp']),
        ticket: jStrOrNull(j['ticket']),
      );
}

/// GET /api/info
class ServerInfo {
  final String product;
  final String version;
  final int time;

  const ServerInfo({this.product = '', this.version = '', this.time = 0});

  factory ServerInfo.fromJson(Json j) => ServerInfo(product: jStr(j['product']), version: jStr(j['version']), time: jInt(j['time']));
}
