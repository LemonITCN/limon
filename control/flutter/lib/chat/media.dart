/// 一条消息里能在查看器里看的东西：Markdown 里的图片、SVG、流程图（按出现顺序），再加附件图片与视频。
library;

import 'package:flutter/widgets.dart';

import '../models/models.dart';
import '../viewer/viewer_item.dart';
import 'diagram_block.dart';

final _fence = RegExp(r'^ {0,3}(`{3,}|~{3,})\s*([^\s`]*)');
final _image = RegExp(r'!\[([^\]]*)\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"]*")?\s*\)');

/// Markdown 里的图形（图片、```svg、```mermaid），按出现顺序；画不出来的流程图不算
List<ViewerItem> markdownMedia(String text) {
  final out = <ViewerItem>[];
  if (!text.contains('![') && !text.contains('```') && !text.contains('~~~')) return out;
  final lines = text.split('\n');
  String? fence;
  String lang = '';
  final buf = StringBuffer();
  for (final line in lines) {
    if (fence == null) {
      final m = _fence.firstMatch(line);
      if (m != null) {
        fence = m.group(1);
        lang = (m.group(2) ?? '').toLowerCase();
        buf.clear();
        continue;
      }
      for (final im in _image.allMatches(line)) {
        final it = ViewerItem.image(im.group(2)!, alt: im.group(1) ?? '');
        if (it != null) out.add(it);
      }
    } else {
      final t = line.trimLeft();
      if (t.startsWith(fence[0] * fence.length) && t.replaceAll(fence[0], '').trim().isEmpty) {
        final code = buf.toString();
        if (lang == 'mermaid') {
          if (parseDiagram(code).$1 != null) out.add(ViewerItem.diagram(code));
        } else if (lang == 'svg' || (lang == 'xml' && code.trimLeft().startsWith('<svg'))) {
          out.add(ViewerItem.svg(code));
        }
        fence = null;
        continue;
      }
      if (buf.isNotEmpty) buf.write('\n');
      buf.write(line);
    }
  }
  return out;
}

/// 附件缩略图在屏幕上的位置（查看器从这里放大、缩回）：缩略图控件挂上时登记
abstract final class ThumbRegistry {
  static final Map<String, BuildContext> _ctx = {};

  static void put(String key, BuildContext c) => _ctx[key] = c;

  static void remove(String key, BuildContext c) {
    if (identical(_ctx[key], c)) _ctx.remove(key);
  }

  static Rect? rect(String key) => globalRectOf(_ctx[key]);
}

/// 附件的查看项（图片、可在查看器里播放的视频）；[scope] 区分同一个附件出现在不同消息里
List<ViewerItem> attachmentMedia(String scope, List<Attachment> list) => [
      for (final a in list)
        if (a.isImage || (a.isVideo && a.size > 0 && a.size <= videoInlineMax)) ViewerItem.attachment(a, source: () => ThumbRegistry.rect('$scope:${a.id}')),
    ];
