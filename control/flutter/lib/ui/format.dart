/// 时间、大小等显示格式（docs/ui.md 5）。
library;

/// 「现在」（测试里固定，免得 golden 随日期变化）
DateTime Function() limonNow = DateTime.now;

String _two(int n) => n.toString().padLeft(2, '0');

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

/// 今天 `HH:mm`，昨天「昨天 HH:mm」，今年 `M月d日`，更早 `yyyy年M月d日`。
String fmtTime(int ms, {DateTime? now}) {
  if (ms <= 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final n = now ?? limonNow();
  final hm = '${_two(d.hour)}:${_two(d.minute)}';
  final days = _day(n).difference(_day(d)).inDays;
  if (days == 0) return hm;
  if (days == 1) return '昨天 $hm';
  if (d.year == n.year) return '${d.month}月${d.day}日';
  return '${d.year}年${d.month}月${d.day}日';
}

/// 消息时间：比 [fmtTime] 多带时分。
String fmtMsgTime(int ms, {DateTime? now}) {
  if (ms <= 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final n = now ?? limonNow();
  final hm = '${_two(d.hour)}:${_two(d.minute)}';
  final days = _day(n).difference(_day(d)).inDays;
  if (days == 0) return hm;
  if (days == 1) return '昨天 $hm';
  if (d.year == n.year) return '${d.month}月${d.day}日 $hm';
  return '${d.year}年${d.month}月${d.day}日';
}

/// 会话列表分组
enum TimeGroup {
  today('今天'),
  yesterday('昨天'),
  week('7 天内'),
  earlier('更早');

  final String label;
  const TimeGroup(this.label);

  static TimeGroup of(int ms, {DateTime? now}) {
    final n = now ?? limonNow();
    final days = _day(n).difference(_day(DateTime.fromMillisecondsSinceEpoch(ms))).inDays;
    if (days <= 0) return TimeGroup.today;
    if (days == 1) return TimeGroup.yesterday;
    if (days < 7) return TimeGroup.week;
    return TimeGroup.earlier;
  }
}

String fmtSize(int n) {
  if (n >= 1 << 30) return '${(n / (1 << 30)).toStringAsFixed(1)} GB';
  if (n >= 1 << 20) return '${(n / (1 << 20)).toStringAsFixed(1)} MB';
  if (n >= 1024) return '${(n / 1024).toStringAsFixed(0)} KB';
  return '$n B';
}

/// Markdown 原文转成列表摘要用的纯文本：去掉标题井号、粗斜体与删除线记号、行内代码反引号、
/// 引用符号、代码块围栏（保留代码）、表格分隔行与外侧竖线、分隔线；链接只留文字，图片去掉，
/// 无序列表符号改成「· 」。保留换行，连续空行并成一行。
String stripMarkdown(String text) {
  final out = <String>[];
  String? fence;
  for (final raw in text.replaceAll('\r\n', '\n').split('\n')) {
    final t = raw.trimLeft();
    if (fence != null) {
      if (t.startsWith(fence)) {
        fence = null;
      } else {
        out.add(raw);
      }
      continue;
    }
    final f = _fenceRe.firstMatch(t);
    if (f != null) {
      fence = f.group(1)!.substring(0, 3);
      continue;
    }
    var line = raw;
    // 引用（可嵌套）
    line = line.replaceFirst(_quoteRe, '');
    if (_tableSepRe.hasMatch(line) && line.contains('|')) continue;
    if (_hrRe.hasMatch(line)) {
      out.add('');
      continue;
    }
    line = line.replaceFirstMapped(_headingRe, (m) => m.group(1)!);
    line = line.replaceFirstMapped(_bulletRe, (m) => '${m.group(1)}· ');
    if (_tableRowRe.hasMatch(line)) {
      final cells = line.trim();
      final inner = cells.substring(1, cells.endsWith('|') && cells.length > 1 ? cells.length - 1 : cells.length);
      line = inner.split('|').map((e) => e.trim()).join('  ');
    }
    out.add(_inline(line));
  }
  final lines = <String>[];
  for (final l in out) {
    if (l.trim().isEmpty && (lines.isEmpty || lines.last.isEmpty)) continue;
    lines.add(l.trim().isEmpty ? '' : l.trimRight());
  }
  while (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  return lines.join('\n');
}

final _fenceRe = RegExp(r'^(```+|~~~+)');
final _quoteRe = RegExp(r'^\s{0,3}(>\s?)+');
final _hrRe = RegExp(r'^\s{0,3}([-*_])(\s*\1){2,}\s*$');
final _tableSepRe = RegExp(r'^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$');
final _tableRowRe = RegExp(r'^\s*\|.*\|\s*$');
final _headingRe = RegExp(r'^\s{0,3}#{1,6}\s+(.*?)(\s+#+)?\s*$');
final _bulletRe = RegExp(r'^(\s*)[-*+]\s+(\[[ xX]\]\s+)?');

String _inline(String s) {
  // 行内代码先换成占位，里面的记号原样保留
  final codes = <String>[];
  s = s.replaceAllMapped(RegExp(r'(`+)(.+?)\1'), (m) {
    codes.add(m.group(2)!.trim());
    return '\u0000${codes.length - 1}\u0000';
  });
  // 转义字符同样先占位，不参与下面的记号匹配
  s = s.replaceAllMapped(RegExp(r'\\([\\`*_{}\[\]()#+\-.!|>~])'), (m) {
    codes.add(m.group(1)!);
    return '\u0000${codes.length - 1}\u0000';
  });
  s = s.replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), '');
  s = s.replaceAll(RegExp(r'!\[[^\]]*\]\[[^\]]*\]'), '');
  s = s.replaceAllMapped(RegExp(r'\[([^\]]*)\]\([^)]*\)'), (m) => m.group(1)!);
  s = s.replaceAllMapped(RegExp(r'\[([^\]]+)\]\[[^\]]*\]'), (m) => m.group(1)!);
  s = s.replaceAllMapped(RegExp(r'<((?:https?|mailto):[^>\s]+)>'), (m) => m.group(1)!);
  s = s.replaceAllMapped(RegExp(r'(\*\*|__)(?=\S)(.+?)(?<=\S)\1'), (m) => m.group(2)!);
  s = s.replaceAllMapped(RegExp(r'~~(?=\S)(.+?)(?<=\S)~~'), (m) => m.group(1)!);
  s = s.replaceAllMapped(RegExp(r'(?<![*\w])\*(?=\S)(.+?)(?<=\S)\*(?![*\w])'), (m) => m.group(1)!);
  s = s.replaceAllMapped(RegExp(r'(?<![_\w])_(?=\S)(.+?)(?<=\S)_(?![_\w])'), (m) => m.group(1)!);
  return s.replaceAllMapped(RegExp('\u0000(\\d+)\u0000'), (m) => codes[int.parse(m.group(1)!)]);
}
