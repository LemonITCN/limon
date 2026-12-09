/// 附件的平台入口（docs/ui.md 3.6、6.2）：
/// - 手机：输入区「+」里的「相册」「拍照」（image_picker）；
/// - 桌面：文件拖进会话页 = 添加附件（拖入时整个会话区显示放下提示层）；输入框里粘贴截图 / 文件 = 添加附件。
/// 选到的数据都走现有的附件上传（SessionController.addFile）。
library;

import 'dart:io' show File, FileSystemEntity;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/foundation.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pasteboard/pasteboard.dart';

import '../chat/composer.dart' show guessMime;
import '../state/session_controller.dart';
import '../ui/widgets.dart';
import 'ohos.dart';

/// 手机（显示「相册」「拍照」）
/// 测试里假装是手机 / 桌面
@visibleForTesting
bool? debugPhonePlatform;

bool get isPhonePlatform => debugPhonePlatform ?? isMobileOs;

/// 按文件头认图片格式（剪贴板、相册给的数据）
String? sniffImageMime(Uint8List d) {
  if (d.length >= 8 && d[0] == 0x89 && d[1] == 0x50 && d[2] == 0x4E && d[3] == 0x47) return 'image/png';
  if (d.length >= 3 && d[0] == 0xFF && d[1] == 0xD8 && d[2] == 0xFF) return 'image/jpeg';
  if (d.length >= 6 && d[0] == 0x47 && d[1] == 0x49 && d[2] == 0x46) return 'image/gif';
  if (d.length >= 12 && d[0] == 0x52 && d[1] == 0x49 && d[2] == 0x46 && d[3] == 0x46 && d[8] == 0x57 && d[9] == 0x45 && d[10] == 0x42 && d[11] == 0x50) return 'image/webp';
  if (d.length >= 2 && d[0] == 0x42 && d[1] == 0x4D) return 'image/bmp';
  if (d.length >= 12 && d[4] == 0x66 && d[5] == 0x74 && d[6] == 0x79 && d[7] == 0x70) {
    final brand = String.fromCharCodes(d.sublist(8, 12));
    if (brand.startsWith('hei') || brand.startsWith('mif') || brand == 'heix') return 'image/heic';
  }
  return null;
}

/// 文件名不带的扩展名按格式补上
String imageName(String base, String mime) {
  final ext = switch (mime) {
    'image/png' => 'png',
    'image/jpeg' => 'jpg',
    'image/gif' => 'gif',
    'image/webp' => 'webp',
    'image/bmp' => 'bmp',
    'image/heic' => 'heic',
    _ => 'png',
  };
  return '$base.$ext';
}

/// 「相册」：多选图片（最多 9 张）
Future<void> pickFromAlbum(SessionController ctl) async {
  try {
    final files = await ImagePicker().pickMultiImage(limit: 9, requestFullMetadata: false);
    for (final f in files) {
      final data = await f.readAsBytes();
      final mime = sniffImageMime(data) ?? f.mimeType ?? guessMime(f.name);
      ctl.addFile(f.name.isEmpty ? imageName('图片', mime) : f.name, mime, data);
    }
  } on PlatformException catch (e) {
    ctl.app.showToast(e.code.contains('denied') ? '没有相册权限，请在系统设置里允许 Limon 访问照片' : '打不开相册');
  } catch (_) {
    ctl.app.showToast('读不了这张图片');
  }
}

/// 「拍照」
Future<void> takePhoto(SessionController ctl) async {
  try {
    final f = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 90, requestFullMetadata: false);
    if (f == null) return;
    final data = await f.readAsBytes();
    ctl.addFile('拍照.jpg', sniffImageMime(data) ?? 'image/jpeg', data);
  } on PlatformException catch (e) {
    ctl.app.showToast(e.code.contains('denied') ? '没有相机权限，请在系统设置里允许 Limon 使用相机' : '打不开相机');
  } catch (_) {
    ctl.app.showToast('拍照失败');
  }
}

/// 加一个本机文件（拖放、粘贴的文件）
Future<void> _addPath(SessionController ctl, String path, {String? name, String? mime}) async {
  try {
    final f = File(path);
    if (await FileSystemEntity.isDirectory(path)) {
      ctl.app.showToast('不能添加文件夹');
      return;
    }
    final data = await f.readAsBytes();
    final n = name ?? path.split(RegExp(r'[/\\]')).lastWhere((e) => e.isNotEmpty, orElse: () => '文件');
    ctl.addFile(n, mime ?? sniffImageMime(data) ?? guessMime(n), data);
  } catch (_) {
    ctl.app.showToast('读不了这个文件');
  }
}

/// 输入框里粘贴（桌面）：剪贴板里有文件就加文件、只有图片（截图）就加图片，返回 true；
/// 是普通文字时返回 false，由调用方按文字粘贴（照旧 Apple 客户端：有文字又没有文件时按文字粘贴）。
Future<bool> pasteAttachments(SessionController ctl) async {
  List<String> files = const [];
  try {
    files = await Pasteboard.files();
  } catch (_) {}
  files = files.where((p) => p.isNotEmpty).toList();
  if (files.isNotEmpty) {
    for (final p in files) {
      await _addPath(ctl, p.startsWith('file://') ? Uri.parse(p).toFilePath() : p);
    }
    return true;
  }
  final text = await Clipboard.getData(Clipboard.kTextPlain);
  if (text?.text?.isNotEmpty == true) return false;
  Uint8List? img;
  try {
    img = await Pasteboard.image;
  } catch (_) {}
  if (img == null || img.isEmpty) return false;
  final mime = sniffImageMime(img) ?? 'image/png';
  ctl.addFile(imageName('粘贴的图片', mime), mime, img);
  return true;
}

/// 按文字粘贴到输入框（替换选中的部分）
Future<void> pastePlainText(TextEditingController input) async {
  final t = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
  if (t == null || t.isEmpty) return;
  final v = input.value;
  final sel = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);
  final text = v.text.replaceRange(sel.start, sel.end, t);
  input.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: sel.start + t.length));
}

/// 测试里一直显示放下提示层（golden）
@visibleForTesting
bool debugShowDropHint = false;

/// 会话区的拖放：拖入时整块显示「松开添加附件」，放下后逐个加附件（桌面）
class AttachmentDropTarget extends StatefulWidget {
  final SessionController ctl;
  final Widget child;
  const AttachmentDropTarget({super.key, required this.ctl, required this.child});

  @override
  State<AttachmentDropTarget> createState() => _AttachmentDropTargetState();
}

class _AttachmentDropTargetState extends State<AttachmentDropTarget> {
  bool _over = debugShowDropHint;

  Future<void> _done(DropDoneDetails d) async {
    setState(() => _over = false);
    for (final f in d.files) {
      if (f.path.isNotEmpty) {
        await _addPath(widget.ctl, f.path, name: f.name.isEmpty ? null : f.name);
      } else {
        try {
          final data = await f.readAsBytes();
          final mime = sniffImageMime(data) ?? f.mimeType ?? guessMime(f.name);
          widget.ctl.addFile(f.name.isEmpty ? imageName('图片', mime) : f.name, mime, data);
        } catch (_) {
          widget.ctl.app.showToast('读不了这个文件');
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || isPhonePlatform) return widget.child;
    return DropTarget(
      onDragEntered: (_) => setState(() => _over = true),
      onDragExited: (_) => setState(() => _over = false),
      onDragDone: _done,
      child: Stack(children: [
        Positioned.fill(child: widget.child),
        if (_over) const Positioned.fill(child: IgnorePointer(child: DropHint())),
      ]),
    );
  }
}

/// 放下提示层：虚线框 + 「松开添加附件」
class DropHint extends StatelessWidget {
  const DropHint({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Padding(
      padding: const EdgeInsets.all(8),
      child: CustomPaint(
        painter: _DashedRRect(color: c.accent, radius: LimonRadius.card),
        child: Container(
          decoration: BoxDecoration(color: c.accent.withValues(alpha: 0.06), borderRadius: BorderRadius.circular(LimonRadius.card)),
          alignment: Alignment.center,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(LucideIcons.upload, size: 28, color: c.accent),
            const SizedBox(height: 10),
            Text('松开添加附件', style: TextStyle(fontSize: c.body, color: c.text, fontWeight: FontWeight.w500)),
          ]),
        ),
      ),
    );
  }
}

class _DashedRRect extends CustomPainter {
  final Color color;
  final double radius;
  _DashedRRect({required this.color, required this.radius});

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final path = Path()..addRRect(RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)));
    for (final m in path.computeMetrics()) {
      var d = 0.0;
      while (d < m.length) {
        canvas.drawPath(m.extractPath(d, (d + 6).clamp(0, m.length)), p);
        d += 12;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedRRect old) => old.color != color || old.radius != radius;
}
