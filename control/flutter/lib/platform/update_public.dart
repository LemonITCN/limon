/// 直接查官网与 GitHub 的 control 新版本、下载官网 / GitHub 上的文件（服务器镜像之外的另两处，docs/spec.md 10）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'update_core.dart';

HttpClient _http(String version) => HttpClient()
  ..connectionTimeout = const Duration(seconds: 15)
  ..userAgent = 'Limon/$version';

Future<dynamic> _json(HttpClient c, String url, {Map<String, String> headers = const {}}) async {
  final req = await c.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 20));
  req.headers.set('cache-control', 'no-cache');
  headers.forEach(req.headers.set);
  final resp = await req.close().timeout(const Duration(seconds: 20));
  if (resp.statusCode == 404) {
    await resp.drain<void>();
    return null;
  }
  if (resp.statusCode != 200) {
    await resp.drain<void>();
    throw HttpException('HTTP ${resp.statusCode}', uri: Uri.parse(url));
  }
  return jsonDecode(await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 30)));
}

/// 同时查官网与 GitHub，合并取新的。两边都查不了时抛错。
Future<UpdateLatest?> fetchPublicLatest(String appVersion) async {
  final c = _http(appVersion);
  try {
    Object? pe, ge;
    final results = await Future.wait([
      _json(c, '${defaultPortal}current.json').then((v) => v is Map<String, dynamic> ? parsePortal(v) : null, onError: (Object e) {
        pe = e;
        return null;
      }),
      _json(c, githubApi, headers: {'accept': 'application/vnd.github+json'}).then((v) => v is List ? parseGithub(v) : null, onError: (Object e) {
        ge = e;
        return null;
      }),
    ]);
    if (pe != null && ge != null) throw Exception('官网（$pe）与 GitHub（$ge）都查不了');
    return mergePublic(results[0], results[1]);
  } finally {
    c.close(force: true);
  }
}

/// 下载一个完整地址，失败再试 [fallback]。
Future<Uint8List> downloadPublic(String url, String fallback, String appVersion, {void Function(int done, int total)? onProgress, int sizeHint = 0, bool Function()? cancelled}) async {
  try {
    return await _download(url, appVersion, onProgress, sizeHint, cancelled);
  } catch (e) {
    if (fallback.isEmpty || (cancelled?.call() ?? false)) rethrow;
    return _download(fallback, appVersion, onProgress, sizeHint, cancelled);
  }
}

Future<Uint8List> _download(String url, String appVersion, void Function(int, int)? onProgress, int sizeHint, bool Function()? cancelled) async {
  final c = _http(appVersion);
  try {
    final req = await c.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 30));
    final resp = await req.close().timeout(const Duration(seconds: 60));
    if (resp.statusCode != 200) {
      await resp.drain<void>();
      throw HttpException('HTTP ${resp.statusCode}', uri: Uri.parse(url));
    }
    final total = resp.contentLength > 0 ? resp.contentLength : sizeHint;
    final b = BytesBuilder(copy: false);
    var done = 0;
    var last = DateTime.fromMillisecondsSinceEpoch(0);
    await for (final chunk in resp.timeout(const Duration(seconds: 60))) {
      if (cancelled?.call() ?? false) throw Exception('已取消下载');
      b.add(chunk);
      done += chunk.length;
      final now = DateTime.now();
      if (onProgress != null && now.difference(last).inMilliseconds >= 100) {
        last = now;
        onProgress(done, total);
      }
    }
    onProgress?.call(done, total);
    return b.takeBytes();
  } finally {
    c.close(force: true);
  }
}
