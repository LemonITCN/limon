/// 消息里的附件：图片缩略图网格、视频封面条（不超过 50 MB 点了在查看器里播放）、文件条（点了下载）。
library;

import 'package:flutter/foundation.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../state/scope.dart';
import '../ui/widgets.dart';
import '../viewer/save.dart';
import '../viewer/viewer.dart';
import 'media.dart';

/// 附件列表。[scope] 是所在消息（或工具步骤）的 ID；[group] 是点开查看器时一起看的全部项（不给时只看附件）。
class AttachmentView extends StatelessWidget {
  final String scope;
  final List<Attachment> list;

  /// 助手生成的图片：大图显示
  final bool large;
  final List<ViewerItem> Function()? group;

  const AttachmentView(this.scope, this.list, {super.key, this.large = false, this.group});

  void _open(BuildContext context, Attachment a) {
    final items = group?.call() ?? attachmentMedia(scope, list);
    final i = items.indexWhere((x) => x.att?.id == a.id);
    if (i < 0) return;
    openViewer(context, items, i);
  }

  @override
  Widget build(BuildContext context) {
    final images = list.where((a) => a.isImage).toList();
    final others = list.where((a) => !a.isImage).toList();
    final children = <Widget>[];
    if (images.isNotEmpty) {
      if (images.length == 1 || large) {
        children.add(Wrap(spacing: 8, runSpacing: 8, children: [
          for (final a in images) AttachmentThumb(scope: scope, att: a, maxSize: large ? 520 : 240, natural: true, full: large, onTap: () => _open(context, a)),
        ]));
      } else {
        final side = context.lc.desktop ? 104.0 : 92.0;
        children.add(Wrap(spacing: 6, runSpacing: 6, children: [
          for (final a in images) AttachmentThumb(scope: scope, att: a, maxSize: side, onTap: () => _open(context, a)),
        ]));
      }
    }
    for (final a in others) {
      if (children.isNotEmpty) children.add(const SizedBox(height: 6));
      if (a.isVideo && a.size > 0 && a.size <= videoInlineMax) {
        children.add(VideoBar(scope: scope, att: a, onTap: () => _open(context, a)));
      } else {
        children.add(FileBar(a));
      }
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: children);
  }
}

/// 一张附件缩略图；登记自己的位置，查看器从这里放大
class AttachmentThumb extends StatefulWidget {
  final String scope;
  final Attachment att;

  /// [natural] 为真时按图片比例显示、长边不超过 [maxSize]；否则是边长 [maxSize] 的方块
  final double maxSize;
  final bool natural;

  /// 用原图（大图显示时）
  final bool full;
  final VoidCallback? onTap;

  const AttachmentThumb({super.key, required this.scope, required this.att, this.maxSize = 120, this.natural = false, this.full = false, this.onTap});

  @override
  State<AttachmentThumb> createState() => _AttachmentThumbState();
}

class _AttachmentThumbState extends State<AttachmentThumb> {
  String get _key => '${widget.scope}:${widget.att.id}';

  @override
  void dispose() {
    ThumbRegistry.remove(_key, context);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ThumbRegistry.put(_key, context);
    final c = context.lc;
    final m = widget.maxSize;
    final img = AttachmentImage(
      widget.att.id,
      size: widget.natural ? null : m,
      thumb: !widget.full,
      fit: BoxFit.cover,
      placeholder: Size(widget.natural ? math0(m) : m, widget.natural ? math0(m) * 0.75 : m),
    );
    return Pressable(
      onTap: widget.onTap,
      semanticLabel: widget.att.name.isEmpty ? '图片' : widget.att.name,
      builder: (context, hovered, pressed) => Container(
        constraints: widget.natural ? BoxConstraints(maxWidth: m, maxHeight: m) : null,
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), border: Border.all(color: c.divider)),
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: hovered ? Colors.black.withValues(alpha: 0.06) : null,
        ),
        child: ClipRRect(borderRadius: BorderRadius.circular(9), child: img),
      ),
    );
  }

  static double math0(double m) => m > 240 ? 240 : m;
}

/// 附件图片（从服务器下载，有缓存）。[size] 为空时按图片本身尺寸（外面限制最大宽高）。
class AttachmentImage extends StatelessWidget {
  final String id;
  final double? size;
  final bool thumb;
  final BoxFit fit;

  /// 还没下载好时占位的尺寸（[size] 为空时用）
  final Size? placeholder;
  const AttachmentImage(this.id, {super.key, this.size = 120, this.thumb = true, this.fit = BoxFit.cover, this.placeholder});

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    final app = Scope.read<AppState>(context);
    return FutureBuilder<Uint8List>(
      future: app.attachmentBytes(id, thumb: thumb),
      builder: (context, snap) {
        final d = snap.data;
        if (d != null && d.isNotEmpty) {
          return Image.memory(d, width: size, height: size, fit: size == null ? BoxFit.contain : fit, gaplessPlayback: true, errorBuilder: (_, _, _) => _ph(c, LIcons.image));
        }
        return _ph(c, snap.hasError ? LIcons.alert : LIcons.image);
      },
    );
  }

  Widget _ph(LimonColors c, IconData icon) => Container(
        width: size ?? placeholder?.width ?? 120,
        height: size ?? placeholder?.height ?? 90,
        color: c.bg2,
        alignment: Alignment.center,
        child: Icon(icon, size: 20, color: c.text2),
      );
}

/// 视频封面条：深色底 + 播放按钮 + 名字与大小；点了在查看器里播放
class VideoBar extends StatefulWidget {
  final String scope;
  final Attachment att;
  final VoidCallback onTap;
  const VideoBar({super.key, required this.scope, required this.att, required this.onTap});

  @override
  State<VideoBar> createState() => _VideoBarState();
}

class _VideoBarState extends State<VideoBar> {
  String get _key => '${widget.scope}:${widget.att.id}';

  @override
  void dispose() {
    ThumbRegistry.remove(_key, context);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ThumbRegistry.put(_key, context);
    final c = context.lc;
    return Pressable(
      onTap: widget.onTap,
      semanticLabel: '播放 ${widget.att.name}',
      builder: (context, hovered, pressed) => Container(
        constraints: const BoxConstraints(maxWidth: 300),
        padding: const EdgeInsets.fromLTRB(8, 8, 14, 8),
        decoration: BoxDecoration(
          color: hovered ? const Color(0xFF2A2E33) : const Color(0xFF1F2328),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.dark ? c.divider : Colors.transparent),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(8)),
            child: const Icon(LucideIcons.play, size: 18, color: Colors.white),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(widget.att.name.isEmpty ? '视频' : widget.att.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body - 1, color: Colors.white)),
              Text(fmtSize(widget.att.size), style: TextStyle(fontSize: c.small, color: Colors.white60)),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// 文件条：类型图标 + 名字 + 大小；点了下载（桌面弹保存对话框，手机走系统分享）
class FileBar extends StatelessWidget {
  final Attachment att;
  const FileBar(this.att, {super.key});

  static IconData iconOf(Attachment a) {
    final n = a.name.toLowerCase();
    if (a.isVideo) return LucideIcons.fileVideo;
    if (a.mime.startsWith('audio/')) return LucideIcons.fileAudio;
    if (a.isImage) return LucideIcons.fileImage;
    if (RegExp(r'\.(zip|rar|7z|tar|gz|tgz|xz|bz2)$').hasMatch(n)) return LucideIcons.fileArchive;
    if (RegExp(r'\.(xlsx?|csv|numbers)$').hasMatch(n)) return LucideIcons.fileSpreadsheet;
    if (RegExp(r'\.(json|js|ts|py|go|rs|java|kt|swift|c|cpp|h|sh|dart|html|css|yaml|yml|toml|xml)$').hasMatch(n)) return LucideIcons.fileCode;
    if (RegExp(r'\.(pdf|docx?|txt|md|rtf|pages|pptx?)$').hasMatch(n)) return LucideIcons.fileText;
    return LucideIcons.file;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lc;
    return Pressable(
      onTap: () => downloadAttachment(context, att),
      tooltip: '下载',
      builder: (context, hovered, pressed) => Container(
        constraints: const BoxConstraints(maxWidth: 300),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(color: hovered ? c.hover : (c.dark ? c.bg : c.bg), borderRadius: BorderRadius.circular(10), border: Border.all(color: c.divider)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(iconOf(att), size: 18, color: c.text2),
          const SizedBox(width: 8),
          Flexible(child: Text(att.name.isEmpty ? '文件' : att.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: c.body - 1, color: c.text))),
          const SizedBox(width: 8),
          Text(fmtSize(att.size), style: TextStyle(fontSize: c.small, color: c.text2)),
          const SizedBox(width: 6),
          Icon(LucideIcons.download, size: 14, color: hovered ? c.text : c.text2),
        ]),
      ),
    );
  }
}
