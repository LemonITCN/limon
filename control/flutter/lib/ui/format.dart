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
