/// 日期计算：一律按「本地日期 + 分钟」处理，不带时区；日期用「自 1970-01-01 起的天数」表示。
library;

import '../../ui/format.dart' show limonNow;

const weekNames = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];

int dayNum(int y, int m, int d) => DateTime.utc(y, m, d).millisecondsSinceEpoch ~/ 86400000;

({int y, int m, int d}) ymd(int n) {
  final t = DateTime.fromMillisecondsSinceEpoch(n * 86400000, isUtc: true);
  return (y: t.year, m: t.month, d: t.day);
}

/// 0 = 周日
int weekday(int n) => ((n + 4) % 7 + 7) % 7;

/// 本周一
int weekStart(int n) => n - (weekday(n) + 6) % 7;

int monthStart(int n) {
  final t = ymd(n);
  return dayNum(t.y, t.m, 1);
}

int addMonths(int n, int k) {
  final t = ymd(n);
  final idx = t.y * 12 + (t.m - 1) + k;
  final ny = idx ~/ 12, nm = idx % 12 + 1;
  final last = ymd(dayNum(ny, nm + 1, 1) - 1).d;
  return dayNum(ny, nm, t.d < last ? t.d : last);
}

int today() {
  final t = limonNow();
  return dayNum(t.year, t.month, t.day);
}

String _p(int v) => v.toString().padLeft(2, '0');

String fmtDate(int n) {
  final t = ymd(n);
  return '${t.y}-${_p(t.m)}-${_p(t.d)}';
}

String fmtHM(int min) => '${_p(min ~/ 60)}:${_p(min % 60)}';

final _dtRe = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})(?:[T ](\d{1,2}):(\d{2}))?');

/// 解析 YYYY-MM-DD 或 YYYY-MM-DDTHH:MM；min 没有时刻时为 null
({int day, int? min})? parseDT(Object? s) {
  if (s is! String) return null;
  final m = _dtRe.firstMatch(s.trim());
  if (m == null) return null;
  final day = dayNum(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  return (day: day, min: m[4] != null ? int.parse(m[4]!) * 60 + int.parse(m[5]!) : null);
}

int parseHM(Object? s, int def) {
  final m = s is String ? RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(s.trim()) : null;
  if (m == null) return def;
  final v = int.parse(m[1]!) * 60 + int.parse(m[2]!);
  return v > 1440 ? 1440 : v;
}

/// 12月9日（周三）
String cnDay(int n, {bool withYear = false}) {
  final t = ymd(n);
  return '${withYear ? '${t.y}年' : ''}${t.m}月${t.d}日（${weekNames[weekday(n)]}）';
}

/// 表格、时间线里的日期时间：同年省略年份
String fmtDTShort(String s) {
  final p = parseDT(s);
  if (p == null) return s;
  final t = ymd(p.day);
  final date = t.y == limonNow().year ? '${t.m}月${t.d}日' : '${t.y}年${t.m}月${t.d}日';
  return p.min == null ? date : '$date ${fmtHM(p.min!)}';
}

String fmtDTFull(String s) {
  final p = parseDT(s);
  if (p == null) return s;
  return p.min == null ? fmtDate(p.day) : '${fmtDate(p.day)} ${fmtHM(p.min!)}';
}
