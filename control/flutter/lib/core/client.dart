/// 连接服务器（替代 crates/limon-client，接口说明见 docs/api.md）：
/// 证书指纹固定、JSON 请求、上传下载（带进度）、带自动重连与心跳的事件流。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'server_addr.dart';

/// 错误：`message` 直接给用户看。`code` 为服务器错误码（unauthorized、locked、password_change_required…），网络错误为 network。
class LimonError implements Exception {
  final int status;
  final String code;
  final String message;
  const LimonError(this.status, this.code, this.message);

  bool get isNetwork => code == 'network';

  @override
  String toString() => message;

  static LimonError network(Object e) {
    final s = e.toString();
    String msg;
    if (s.contains('指纹')) {
      msg = '服务器证书与地址里的指纹不一致，请核对服务器地址';
    } else if (e is TimeoutException || s.contains('timed out') || s.contains('超时')) {
      msg = '连接服务器超时';
    } else if (s.contains('Connection refused') || s.contains('errno = 61') || s.contains('errno = 111') || s.contains('errno = 10061')) {
      msg = '连不上服务器（端口没开或服务器没运行）';
    } else if (s.contains('Failed host lookup') || s.contains('nodename nor servname') || s.contains('No address associated')) {
      msg = '找不到服务器（地址写错了？）';
    } else if (s.contains('Network is unreachable') || s.contains('No route to host')) {
      msg = '网络不通，连不上服务器';
    } else if (s.contains('Connection reset') || s.contains('Connection closed') || s.contains('closed before')) {
      msg = '和服务器的连接断开了，请稍后再试';
    } else if (e is HandshakeException || e is TlsException) {
      msg = '服务器证书校验失败，请核对服务器地址';
    } else {
      msg = '网络错误：$s';
    }
    return LimonError(0, 'network', msg);
  }
}

/// 生物识别解锁时要签名的内容。
List<int> unlockMessage(String tokenId, String nonce) => utf8.encode('limon-unlock-v1|$tokenId|$nonce');

String sha256Hex(List<int> data) => sha256.convert(data).toString();

/// 事件流连接状态
enum EventState { connecting, connected, disconnected, locked, unauthorized }

class LimonClient {
  final ServerAddr addr;

  /// 形如 `macos/0.1.9`，放进请求头 X-Limon-Client
  final String clientName;
  final String userAgent;
  String? token;

  late final HttpClient _http = _newHttp(const Duration(seconds: 15));

  /// 最近一次握手时服务器证书与地址里的指纹不一致（报错时给出明确提示）
  bool fingerprintMismatch = false;
  _Events? _events;

  LimonClient(this.addr, {required this.clientName, required String version}) : userAgent = 'Limon/$version';

  HttpClient _newHttp(Duration connectTimeout) {
    final ctx = SecurityContext(withTrustedRoots: addr.fingerprint == null);
    final c = HttpClient(context: ctx)
      ..connectionTimeout = connectTimeout
      ..idleTimeout = const Duration(seconds: 60)
      ..userAgent = userAgent;
    final fp = addr.fingerprint;
    if (fp != null) {
      // 不信任任何根证书：每张证书都走这里，只认指纹一致的
      c.badCertificateCallback = (cert, host, port) {
        final ok = sha256Hex(cert.der) == fp;
        if (!ok) fingerprintMismatch = true;
        return ok;
      };
    }
    return c;
  }

  Uri _uri(String path) => Uri.parse('${addr.baseUrl}$path');

  Future<HttpClientResponse> _send(String method, String path, {List<int>? body, String? contentType, Duration timeout = const Duration(seconds: 60), void Function(int sent, int total)? progress, bool auth = true}) async {
    try {
      final req = await _http.openUrl(method.toUpperCase(), _uri(path)).timeout(const Duration(seconds: 20));
      req.headers.set('x-limon-client', clientName);
      if (auth && token != null) req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      if (body != null) {
        req.headers.contentType = ContentType.parse(contentType ?? 'application/json');
        req.contentLength = body.length;
        if (progress == null) {
          req.add(body);
        } else {
          const chunk = 256 * 1024;
          for (var i = 0; i < body.length; i += chunk) {
            final end = i + chunk < body.length ? i + chunk : body.length;
            req.add(body.sublist(i, end));
            await req.flush();
            progress(end, body.length);
          }
        }
      }
      final resp = await req.close().timeout(timeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw await _apiError(resp);
      }
      return resp;
    } on LimonError {
      rethrow;
    } catch (e) {
      throw _netError(e);
    }
  }

  LimonError _netError(Object e) {
    if (fingerprintMismatch && (e is HandshakeException || e is TlsException)) {
      return const LimonError(0, 'network', '服务器证书与地址里的指纹不一致，请核对服务器地址');
    }
    return LimonError.network(e);
  }

  static Future<LimonError> _apiError(HttpClientResponse resp) async {
    final text = await resp.transform(utf8.decoder).join().catchError((_) => '');
    try {
      final j = jsonDecode(text);
      final err = j['error'];
      return LimonError(resp.statusCode, err['code'] as String? ?? 'http', err['message'] as String? ?? '服务器返回 ${resp.statusCode}');
    } catch (_) {
      return LimonError(resp.statusCode, 'http', '服务器返回 ${resp.statusCode}');
    }
  }

  static Future<Uint8List> _bytes(HttpClientResponse resp) async {
    final b = BytesBuilder(copy: false);
    await for (final c in resp) {
      b.add(c);
    }
    return b.takeBytes();
  }

  /// 通用 JSON 请求，返回解析后的 JSON（空响应返回 null）。
  Future<dynamic> request(String method, String path, [Object? body]) async {
    try {
      final resp = await _send(method, path, body: body == null ? null : utf8.encode(jsonEncode(body)));
      final text = await resp.transform(utf8.decoder).join();
      if (text.trim().isEmpty) return null;
      return jsonDecode(text);
    } on LimonError {
      rethrow;
    } catch (e) {
      throw _netError(e);
    }
  }

  Future<dynamic> get(String path) => request('GET', path);
  Future<dynamic> post(String path, [Object? body]) => request('POST', path, body ?? const {});
  Future<dynamic> put(String path, [Object? body]) => request('PUT', path, body ?? const {});
  Future<dynamic> patch(String path, [Object? body]) => request('PATCH', path, body ?? const {});
  Future<dynamic> delete(String path) => request('DELETE', path);

  /// 原始字节请求（Skill 附件、导入 zip 等）。
  Future<Uint8List> requestBytes(String method, String path, List<int> body, {String contentType = 'application/octet-stream'}) async {
    final resp = await _send(method, path, body: body, contentType: contentType, timeout: const Duration(minutes: 10));
    return _bytes(resp);
  }

  /// 上传附件，返回 `{id, name, mime, size}`。
  Future<Map<String, dynamic>> upload(String fileName, String mime, List<int> data, {void Function(int sent, int total)? progress}) async {
    final boundary = 'limon${DateTime.now().microsecondsSinceEpoch}';
    final head = utf8.encode('--$boundary\r\nContent-Disposition: form-data; name="file"; filename="${_quote(fileName)}"\r\nContent-Type: ${mime.isEmpty ? 'application/octet-stream' : mime}\r\n\r\n');
    final tail = utf8.encode('\r\n--$boundary--\r\n');
    final body = Uint8List(head.length + data.length + tail.length)
      ..setAll(0, head)
      ..setAll(head.length, data)
      ..setAll(head.length + data.length, tail);
    final resp = await _send('POST', '/api/attachments', body: body, contentType: 'multipart/form-data; boundary=$boundary', timeout: const Duration(minutes: 10), progress: progress);
    return jsonDecode(await resp.transform(utf8.decoder).join()) as Map<String, dynamic>;
  }

  static String _quote(String s) => s.replaceAll('"', '%22').replaceAll('\r', '').replaceAll('\n', '');

  /// 下载（附件、缩略图）。
  Future<Uint8List> download(String path) async {
    final resp = await _send('GET', path, timeout: const Duration(minutes: 10));
    return _bytes(resp);
  }

  /// 下载并报告进度（done, total；total 不知道时为 [sizeHint] 或 0）。[cancelled] 返回 true 时中止并抛 [LimonError]。
  Future<Uint8List> downloadWithProgress(String path, void Function(int done, int total) onProgress, {int sizeHint = 0, bool Function()? cancelled}) async {
    final resp = await _send('GET', path, timeout: const Duration(minutes: 2));
    final total = resp.contentLength > 0 ? resp.contentLength : sizeHint;
    final b = BytesBuilder(copy: false);
    var done = 0;
    var last = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      await for (final chunk in resp.timeout(const Duration(seconds: 60))) {
        if (cancelled?.call() ?? false) throw const LimonError(0, 'cancelled', '已取消下载');
        b.add(chunk);
        done += chunk.length;
        final now = DateTime.now();
        if (now.difference(last).inMilliseconds >= 100) {
          last = now;
          onProgress(done, total);
        }
      }
    } on LimonError {
      rethrow;
    } catch (e) {
      throw _netError(e);
    }
    onProgress(done, total);
    return b.takeBytes();
  }

  // ---------------- 事件流 ----------------

  /// 打开事件流（断线自动重连，1 秒起指数退避到 30 秒）。重复调用会先关掉旧的。
  void connectEvents({required void Function(Map<String, dynamic> event) onEvent, required void Function(EventState state) onState}) {
    disconnectEvents();
    final e = _Events(this, onEvent, onState);
    _events = e;
    e.run();
  }

  void disconnectEvents() {
    _events?.stop();
    _events = null;
  }

  /// 订阅会话的流式事件（重连后自动重新订阅）。
  void subscribe(String sessionId) => _events?.subscribe(sessionId);

  void unsubscribe(String sessionId) => _events?.unsubscribe(sessionId);

  /// 立即重连（例如 App 回到前台）
  void reconnectNow() => _events?.kick();

  Future<WebSocket> _openWs() async {
    final fp = addr.fingerprint;
    final ws = await WebSocket.connect(
      addr.wsUrl('/api/ws'),
      headers: {'authorization': 'Bearer $token', 'user-agent': userAgent, 'x-limon-client': clientName},
      customClient: _newHttp(const Duration(seconds: 15)),
    ).timeout(const Duration(seconds: 20));
    assert(fp == null || fp.isNotEmpty);
    return ws;
  }

  void close() {
    disconnectEvents();
    _http.close(force: true);
  }
}

class _Events {
  final LimonClient c;
  final void Function(Map<String, dynamic>) onEvent;
  final void Function(EventState) onState;
  final Set<String> subs = {};
  WebSocket? ws;
  bool stopped = false;
  Completer<void>? _wait;
  int backoff = 1;

  _Events(this.c, this.onEvent, this.onState);

  void stop() {
    stopped = true;
    ws?.close();
    _wait?.complete();
    _wait = null;
  }

  void kick() {
    backoff = 1;
    if (_wait != null && !_wait!.isCompleted) _wait!.complete();
  }

  void subscribe(String id) {
    subs.add(id);
    _send({'type': 'subscribe', 'session_id': id});
  }

  void unsubscribe(String id) {
    subs.remove(id);
    _send({'type': 'unsubscribe', 'session_id': id});
  }

  void _send(Map<String, dynamic> m) {
    try {
      ws?.add(jsonEncode(m));
    } catch (_) {}
  }

  Future<void> run() async {
    if (c.token == null) {
      onState(EventState.unauthorized);
      return;
    }
    while (!stopped) {
      onState(EventState.connecting);
      final end = await _once();
      if (stopped) {
        onState(EventState.disconnected);
        return;
      }
      if (end == _End.locked) {
        onState(EventState.locked);
        return;
      }
      if (end == _End.unauthorized) {
        onState(EventState.unauthorized);
        return;
      }
      onState(EventState.disconnected);
      if (end == _End.retryConnected) backoff = 1;
      _wait = Completer<void>();
      await Future.any([_wait!.future, Future.delayed(Duration(seconds: backoff))]);
      _wait = null;
      backoff = (backoff * 2).clamp(1, 30);
    }
  }

  Future<_End> _once() async {
    WebSocket s;
    try {
      s = await c._openWs();
    } catch (e) {
      final t = e.toString();
      if (t.contains('401')) return _End.unauthorized;
      if (t.contains('423')) return _End.locked;
      return _End.retry;
    }
    if (stopped) {
      s.close();
      return _End.retry;
    }
    ws = s;
    onState(EventState.connected);
    for (final id in subs) {
      _send({'type': 'subscribe', 'session_id': id});
    }
    var last = DateTime.now();
    final ping = Timer.periodic(const Duration(seconds: 30), (_) {
      if (DateTime.now().difference(last) > const Duration(seconds: 90)) {
        s.close();
        return;
      }
      _send({'type': 'ping'});
    });
    var result = _End.retryConnected;
    try {
      await for (final m in s) {
        last = DateTime.now();
        if (m is! String) continue;
        if (m.contains('"type":"locked"')) {
          result = _End.locked;
          break;
        }
        if (m.contains('"type":"pong"')) continue;
        try {
          onEvent(jsonDecode(m) as Map<String, dynamic>);
        } catch (_) {}
      }
    } catch (_) {}
    ping.cancel();
    ws = null;
    try {
      await s.close();
    } catch (_) {}
    return result;
  }
}

enum _End { retry, retryConnected, locked, unauthorized }
