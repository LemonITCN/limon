/// 保存与分享：手机存相册（失败时改走系统分享），桌面弹保存对话框；附件文件下载后保存 / 分享。
library;

import 'dart:io';

import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:gal/gal.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../core/client.dart';
import '../platform/ohos.dart';
import '../models/models.dart';
import '../state/app_state.dart';
import '../state/scope.dart';

bool get isPhonePlatform =>
    !kIsWeb && (defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.android || LimonOhos.isOhos);

/// 文件名里不能有的字符换掉
String safeFileName(String name, {String fallback = 'limon'}) {
  final s = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  return s.isEmpty ? fallback : s;
}

/// 保存时的默认文件名：limon-20261209-153000.png
String stampName(String ext) {
  final d = DateTime.now();
  String p(int n) => n.toString().padLeft(2, '0');
  return 'limon-${d.year}${p(d.month)}${p(d.day)}-${p(d.hour)}${p(d.minute)}${p(d.second)}.$ext';
}

Future<File> _temp(String name, Uint8List bytes) async {
  final dir = await getTemporaryDirectory();
  final sub = Directory('${dir.path}/limon-share');
  await sub.create(recursive: true);
  final f = File('${sub.path}/${safeFileName(name)}');
  await f.writeAsBytes(bytes, flush: true);
  return f;
}

/// 查看器里的「保存」：图片 / 视频。手机存相册（不允许或失败时走系统分享），桌面弹保存对话框。
/// 给 [path] 时直接用这个文件（视频），否则用 [bytes]。
Future<void> saveMedia(BuildContext context, {required String name, required String mime, Uint8List? bytes, String? path}) async {
  final app = Scope.read<AppState>(context);
  final video = mime.startsWith('video/');
  if (isPhonePlatform) {
    try {
      if (!await Gal.hasPermission(toAlbum: false)) {
        if (!await Gal.requestPermission(toAlbum: false)) throw const _NoAccess();
      }
      if (video) {
        final p = path ?? (await _temp(name, bytes!)).path;
        await Gal.putVideo(p);
      } else if (path != null) {
        await Gal.putImage(path);
      } else {
        await Gal.putImageBytes(bytes!, name: name.replaceAll(RegExp(r'\.[A-Za-z0-9]+$'), ''));
      }
      app.showToast('已保存到相册');
    } catch (_) {
      // 没有相册权限、格式不支持：改走系统分享，用户自己选「存储」
      if (context.mounted) await shareMedia(context, name: name, mime: mime, bytes: bytes, path: path);
    }
    return;
  }
  try {
    final loc = await fs.getSaveLocation(suggestedName: safeFileName(name));
    if (loc == null) return;
    if (path != null) {
      await File(path).copy(loc.path);
    } else {
      await File(loc.path).writeAsBytes(bytes!, flush: true);
    }
    app.showToast('已保存');
  } catch (e) {
    app.showToast('保存失败：$e');
  }
}

/// 系统分享（手机查看器底部「分享」、存相册失败时）
Future<void> shareMedia(BuildContext context, {required String name, required String mime, Uint8List? bytes, String? path}) async {
  final app = Scope.read<AppState>(context);
  final box = context.findRenderObject() as RenderBox?;
  final origin = box != null && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null;
  try {
    final p = path ?? (await _temp(name, bytes!)).path;
    await SharePlus.instance.share(ShareParams(files: [XFile(p, mimeType: mime)], sharePositionOrigin: origin));
  } catch (e) {
    app.showToast('分享失败：$e');
  }
}

/// 文件条的「下载」：下载完整附件，桌面弹保存对话框，手机走系统分享。
Future<void> downloadAttachment(BuildContext context, Attachment a) async {
  final app = Scope.read<AppState>(context);
  final c = app.client;
  if (c == null) {
    app.showToast('未连接服务器');
    return;
  }
  if (isPhonePlatform) app.showToast('正在下载…');
  try {
    if (!isPhonePlatform) {
      // 桌面先选位置再下载，免得下完了用户取消
      final loc = await fs.getSaveLocation(suggestedName: safeFileName(a.name, fallback: 'file'));
      if (loc == null) return;
      app.showToast('正在下载…');
      final data = await c.download('/api/attachments/${a.id}');
      await File(loc.path).writeAsBytes(data, flush: true);
      app.showToast('已保存');
      return;
    }
    final data = await c.download('/api/attachments/${a.id}');
    if (!context.mounted) return;
    await shareMedia(context, name: a.name.isEmpty ? 'file' : a.name, mime: a.mime, bytes: data);
  } on LimonError catch (e) {
    app.showToast(e.message);
  } catch (e) {
    app.showToast('下载失败：$e');
  }
}

/// 视频附件下载到临时文件（查看器里播放用，不放内存）。同一个只下一次。
final Map<String, Future<File>> _videos = {};

Future<File> videoFile(AppState app, Attachment a) {
  final have = _videos[a.id];
  if (have != null) return have;
  final f = () async {
    final c = app.client;
    if (c == null) throw const LimonError(0, 'network', '未连接服务器');
    final dir = await getTemporaryDirectory();
    final sub = Directory('${dir.path}/limon-video');
    await sub.create(recursive: true);
    final ext = a.name.contains('.') ? a.name.substring(a.name.lastIndexOf('.')) : '.mp4';
    final file = File('${sub.path}/${a.id}$ext');
    if (await file.exists() && await file.length() == a.size && a.size > 0) return file;
    final data = await c.download('/api/attachments/${a.id}');
    await file.writeAsBytes(data, flush: true);
    return file;
  }();
  _videos[a.id] = f;
  f.catchError((_) {
    _videos.remove(a.id);
    return File('');
  });
  return f;
}

class _NoAccess implements Exception {
  const _NoAccess();
}
