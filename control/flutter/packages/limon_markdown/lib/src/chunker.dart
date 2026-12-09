/// 把正文切成互不影响的若干段，分别解析、分别缓存控件。
///
/// 流式时每来一段文字只有最后一段在变，前面的段直接复用上次的控件，几千字的消息也不卡。
/// 切分点：代码块 / 公式块之外的空行，且下一行顶格（不是缩进的续行）。
/// 正文里有链接引用定义或脚注定义时整篇一起解析（它们跨段生效）。
library;

class MdChunk {
  const MdChunk(this.text, {this.openFence = false});

  /// 这一段的原文（去掉了首尾空行）。
  final String text;

  /// 这一段以没闭合的代码块结尾（流式中）。
  final bool openFence;
}

final RegExp _fenceOpen = RegExp(r'^ *(`{3,}|~{3,})(.*)$');
final RegExp _refDef = RegExp(r'^ {0,3}\[[^\]]+\]:', multiLine: true);

List<MdChunk> splitChunks(String text) {
  final lines = text.split('\n');
  final whole = _refDef.hasMatch(text);
  final chunks = <MdChunk>[];
  final buf = <String>[];

  String? fenceChar;
  var fenceLen = 0;
  String? mathCloser;

  void flush() {
    // 去掉首尾空行
    var s = 0, e = buf.length;
    while (s < e && buf[s].trim().isEmpty) {
      s++;
    }
    while (e > s && buf[e - 1].trim().isEmpty) {
      e--;
    }
    if (s < e) chunks.add(MdChunk(buf.sublist(s, e).join('\n')));
    buf.clear();
  }

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final t = line.trimLeft();
    if (fenceChar != null) {
      buf.add(line);
      final tt = t.trimRight();
      if (tt.length >= fenceLen && tt.startsWith(fenceChar * fenceLen) && tt.replaceAll(fenceChar, '').isEmpty) {
        fenceChar = null;
      }
      continue;
    }
    if (mathCloser != null) {
      buf.add(line);
      if (line.trimRight().endsWith(mathCloser)) mathCloser = null;
      continue;
    }
    final fm = _fenceOpen.firstMatch(line);
    if (fm != null && !(fm.group(1)!.startsWith('`') && fm.group(2)!.contains('`'))) {
      fenceChar = fm.group(1)![0];
      fenceLen = fm.group(1)!.length;
      buf.add(line);
      continue;
    }
    if (t.startsWith(r'$$') || t.startsWith(r'\[')) {
      final closer = t.startsWith(r'$$') ? r'$$' : r'\]';
      final rest = t.substring(2).trimRight();
      if (!rest.endsWith(closer) || rest.length < closer.length) mathCloser = closer;
      buf.add(line);
      continue;
    }
    if (!whole && t.isEmpty && buf.isNotEmpty) {
      // 空行：看下一段非空行是不是顶格
      var j = i + 1;
      while (j < lines.length && lines[j].trim().isEmpty) {
        j++;
      }
      if (j < lines.length) {
        final next = lines[j];
        final c = next.codeUnitAt(0);
        if (c != 0x20 && c != 0x09) {
          flush();
          i = j - 1;
          continue;
        }
      }
    }
    buf.add(line);
  }
  final open = fenceChar != null;
  flush();
  if (open && chunks.isNotEmpty) {
    chunks[chunks.length - 1] = MdChunk(chunks.last.text, openFence: true);
  }
  return chunks;
}

/// 流式时整理正文末尾还没写完的部分，避免一闪而过的半成品：
/// - 还没换行的表格行先不显示；
/// - 只有表头、分隔行还没来时先不显示表头；
/// - 刚打出一两个反引号 / 波浪号（代码块开头还没写完）时先不显示。
String tidyStreamingTail(String text) {
  var lines = text.split('\n');
  final endsWithNewline = text.endsWith('\n');
  if (!endsWithNewline && lines.isNotEmpty) {
    final last = lines.last.trim();
    if (last.startsWith('|') || RegExp(r'^(`{1,2}|~{1,2})$').hasMatch(last)) {
      lines = lines.sublist(0, lines.length - 1);
    }
  }
  // 去掉末尾空行后，看最后一行是不是孤零零的表头
  var end = lines.length;
  while (end > 0 && lines[end - 1].trim().isEmpty) {
    end--;
  }
  if (end > 0) {
    final last = lines[end - 1].trim();
    final prev = end > 1 ? lines[end - 2].trim() : '';
    if (last.startsWith('|') && !prev.startsWith('|') && !_inFence(lines.sublist(0, end - 1))) {
      lines = lines.sublist(0, end - 1);
    }
  }
  return lines.join('\n');
}

bool _inFence(List<String> lines) {
  String? ch;
  var len = 0;
  for (final line in lines) {
    final t = line.trim();
    if (ch != null) {
      if (t.length >= len && t.startsWith(ch * len) && t.replaceAll(ch, '').isEmpty) ch = null;
      continue;
    }
    final m = _fenceOpen.firstMatch(line);
    if (m != null) {
      ch = m.group(1)![0];
      len = m.group(1)!.length;
    }
  }
  return ch != null;
}
