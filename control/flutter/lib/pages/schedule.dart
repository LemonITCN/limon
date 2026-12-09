/// 定时任务计划（docs/ui.md 3.7）：编辑页分段控件的形态与接口 `schedule` 互转、自然语言描述、cron 下几次执行时间。
/// 与旧安卓 util/Schedules.kt、Apple Fmt.swift 同一套规则。
library;

import '../models/models.dart';

/// 分段控件的六种
enum PlanKind {
  daily('每天'),
  weekly('每周'),
  hourly('每小时'),
  interval('间隔'),
  cron('Cron'),
  once('一次');

  final String label;
  const PlanKind(this.label);
}

/// 星期：cron 编号 0 = 周日 … 6 = 周六；界面上周一在前
const weekOrder = [1, 2, 3, 4, 5, 6, 0];
const _weekNames = ['日', '一', '二', '三', '四', '五', '六'];

String weekdayShort(int d) => _weekNames[d % 7];

String _two(int n) => n.toString().padLeft(2, '0');
String hm(int h, int m) => '${_two(h)}:${_two(m)}';

/// 编辑页的计划状态：六种都留着各自的值，切换分段不丢输入
class PlanState {
  PlanKind kind = PlanKind.daily;
  int hour = 9;
  int minute = 0;
  Set<int> weekdays = {1};
  int hourlyMinute = 0;
  String intervalText = '30';
  String cron = '0 9 * * *';
  DateTime onceAt;

  PlanState({DateTime? now}) : onceAt = _nextHour(now ?? DateTime.now());

  static DateTime _nextHour(DateTime n) => DateTime(n.year, n.month, n.day, n.hour).add(const Duration(hours: 1));

  /// 从已有计划还原
  factory PlanState.from(TaskSchedule s, {DateTime? now}) {
    final p = PlanState(now: now);
    switch (s.kind) {
      case 'interval':
        p.kind = PlanKind.interval;
        p.intervalText = '${s.minutes}';
      case 'once':
        p.kind = PlanKind.once;
        p.onceAt = DateTime.fromMillisecondsSinceEpoch(s.at);
      default:
        p.cron = s.expr.trim();
        final pre = CronPreset.parse(s.expr);
        switch (pre) {
          case CronDaily(:final h, :final m):
            p.kind = PlanKind.daily;
            p.hour = h;
            p.minute = m;
          case CronWeekly(:final days, :final h, :final m):
            p.kind = PlanKind.weekly;
            p.weekdays = {...days};
            p.hour = h;
            p.minute = m;
          case CronHourly(:final m):
            p.kind = PlanKind.hourly;
            p.hourlyMinute = m;
          case null:
            p.kind = PlanKind.cron;
        }
    }
    return p;
  }

  /// 转成接口的计划；填得不对返回错误文案
  (TaskSchedule?, String?) build({required String tz}) {
    switch (kind) {
      case PlanKind.daily:
        return (TaskSchedule.cron('$minute $hour * * *', tz: tz), null);
      case PlanKind.weekly:
        if (weekdays.isEmpty) return (null, '请选择星期几');
        final d = weekdays.toList()..sort();
        return (TaskSchedule.cron('$minute $hour * * ${d.join(',')}', tz: tz), null);
      case PlanKind.hourly:
        return (TaskSchedule.cron('$hourlyMinute * * * *', tz: tz), null);
      case PlanKind.interval:
        final n = int.tryParse(intervalText.trim());
        if (n == null || n < 5) return (null, '间隔至少 5 分钟');
        return (TaskSchedule.interval(n), null);
      case PlanKind.cron:
        final e = cron.trim();
        if (e.isEmpty) return (null, '请填写 Cron 表达式');
        if (CronExpr.parse(e) == null) return (null, 'Cron 表达式不对');
        return (TaskSchedule.cron(e, tz: tz), null);
      case PlanKind.once:
        return (TaskSchedule.once(onceAt.millisecondsSinceEpoch), null);
    }
  }
}

/// cron 能还原成「每天 / 每周 / 每小时」的三种
sealed class CronPreset {
  const CronPreset();

  static CronPreset? parse(String expr) {
    final f = expr.trim().split(RegExp(r'\s+'));
    if (f.length != 5) return null;
    final m = int.tryParse(f[0]);
    if (m == null || m < 0 || m > 59 || f[2] != '*' || f[3] != '*') return null;
    if (f[1] == '*' && f[4] == '*') return CronHourly(m);
    final h = int.tryParse(f[1]);
    if (h == null || h < 0 || h > 23) return null;
    if (f[4] == '*') return CronDaily(h, m);
    final parts = f[4].split(',');
    final days = parts.map(int.tryParse).toList();
    if (days.any((d) => d == null || d < 0 || d > 7)) return null;
    return CronWeekly({for (final d in days) d! % 7}, h, m);
  }
}

class CronDaily extends CronPreset {
  final int h, m;
  const CronDaily(this.h, this.m);
}

class CronWeekly extends CronPreset {
  final Set<int> days;
  final int h, m;
  const CronWeekly(this.days, this.h, this.m);
}

class CronHourly extends CronPreset {
  final int m;
  const CronHourly(this.m);
}

/// 计划的自然语言描述：「每天 09:00」「工作日 09:00」「每周一、三 09:00」「每 30 分钟」「12月6日 08:00 一次」
String describeSchedule(TaskSchedule s, {DateTime? now}) {
  switch (s.kind) {
    case 'interval':
      final m = s.minutes;
      if (m >= 60 && m % 60 == 0) return '每 ${m ~/ 60} 小时';
      return '每 $m 分钟';
    case 'once':
      final t = DateTime.fromMillisecondsSinceEpoch(s.at);
      final n = now ?? DateTime.now();
      return '${t.year != n.year ? '${t.year}年' : ''}${t.month}月${t.day}日 ${hm(t.hour, t.minute)} 一次';
    default:
      switch (CronPreset.parse(s.expr)) {
        case CronDaily(:final h, :final m):
          return '每天 ${hm(h, m)}';
        case CronWeekly(:final days, :final h, :final m):
          if (days.length == 7) return '每天 ${hm(h, m)}';
          if (days.length == 5 && days.containsAll(const {1, 2, 3, 4, 5})) return '工作日 ${hm(h, m)}';
          if (days.length == 2 && days.containsAll(const {0, 6})) return '周末 ${hm(h, m)}';
          return '每周${weekOrder.where(days.contains).map(weekdayShort).join('、')} ${hm(h, m)}';
        case CronHourly(:final m):
          return m == 0 ? '每小时整点' : '每小时第 $m 分';
        case null:
          return 'Cron ${s.expr.trim()}';
      }
  }
}

/// 5 段 cron（分 时 日 月 周）：本地预览下几次执行时间（服务器才是准的）
class CronExpr {
  final List<bool> _min, _hour, _dom, _month, _dow;
  final bool _domStar, _dowStar;

  CronExpr._(this._min, this._hour, this._dom, this._month, this._dow, this._domStar, this._dowStar);

  static const _months = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];
  static const _days = ['SUN', 'MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT'];

  /// 解析失败返回 null
  static CronExpr? parse(String expr) {
    final f = expr.trim().split(RegExp(r'\s+'));
    if (f.length != 5) return null;
    final mi = _field(f[0], 0, 59, const []);
    final h = _field(f[1], 0, 23, const []);
    final dm = _field(f[2], 1, 31, const []);
    final mo = _field(f[3], 1, 12, _months, nameBase: 1);
    final dw = _field(f[4], 0, 7, _days);
    if (mi == null || h == null || dm == null || mo == null || dw == null) return null;
    if (dw[7]) dw[0] = true;
    return CronExpr._(mi, h, dm, mo, dw, f[2] == '*' || f[2] == '?', f[4] == '*' || f[4] == '?');
  }

  static List<bool>? _field(String s, int lo, int hi, List<String> names, {int nameBase = 0}) {
    final out = List<bool>.filled(hi + 1, false);
    int? num(String x) {
      final v = int.tryParse(x);
      if (v != null) return v;
      final i = names.indexOf(x.toUpperCase());
      return i >= 0 ? i + nameBase : null;
    }

    for (final part in s.split(',')) {
      if (part.isEmpty) return null;
      final sp = part.split('/');
      if (sp.length > 2) return null;
      final range = sp[0];
      var step = 1;
      if (sp.length == 2) {
        final st = int.tryParse(sp[1]);
        if (st == null || st <= 0) return null;
        step = st;
      }
      int a, b;
      if (range == '*' || range == '?') {
        a = lo;
        b = hi;
      } else if (range.contains('-')) {
        final i = range.indexOf('-');
        final x = num(range.substring(0, i)), y = num(range.substring(i + 1));
        if (x == null || y == null) return null;
        a = x;
        b = y;
      } else {
        final v = num(range);
        if (v == null) return null;
        a = v;
        b = sp.length == 2 ? hi : v;
      }
      if (a < lo || b > hi || a > b) return null;
      for (var v = a; v <= b; v += step) {
        out[v] = true;
      }
    }
    return out;
  }

  bool _dayMatches(DateTime t) {
    final d = _dom[t.day];
    final w = _dow[t.weekday % 7];
    if (_domStar && _dowStar) return true;
    if (_domStar) return w;
    if (_dowStar) return d;
    return d || w;
  }

  /// [after] 之后（不含）的下 [count] 次执行时间（本地时区）
  List<DateTime> next(DateTime after, int count) {
    final out = <DateTime>[];
    var t = DateTime(after.year, after.month, after.day, after.hour, after.minute).add(const Duration(minutes: 1));
    final limit = DateTime(after.year + 5, after.month, after.day);
    while (out.length < count && t.isBefore(limit)) {
      if (!_month[t.month]) {
        t = DateTime(t.year, t.month + 1, 1);
      } else if (!_dayMatches(t)) {
        t = DateTime(t.year, t.month, t.day + 1);
      } else if (!_hour[t.hour]) {
        t = DateTime(t.year, t.month, t.day, t.hour + 1);
      } else if (!_min[t.minute]) {
        t = DateTime(t.year, t.month, t.day, t.hour, t.minute + 1);
      } else {
        out.add(t);
        t = DateTime(t.year, t.month, t.day, t.hour, t.minute + 1);
      }
    }
    return out;
  }
}

/// 本机时区的 IANA 名：系统给的就是 IANA 名时直接用；东八区用 Asia/Shanghai；其他整点偏移用 Etc/GMT±N；都不行留空（按服务器时区）
String localTzName(DateTime now) {
  final n = now.timeZoneName;
  if (n.contains('/')) return n;
  final off = now.timeZoneOffset;
  if (off == const Duration(hours: 8)) return 'Asia/Shanghai';
  if (off.inMinutes % 60 != 0) return '';
  final h = off.inHours;
  if (h == 0) return 'Etc/UTC';
  // Etc/GMT 的符号与通常写法相反：UTC+9 是 Etc/GMT-9
  return 'Etc/GMT${h > 0 ? '-' : '+'}${h.abs()}';
}
