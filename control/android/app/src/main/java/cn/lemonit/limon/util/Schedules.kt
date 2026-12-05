package cn.lemonit.limon.util

import cn.lemonit.limon.data.Schedule
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit

/** 定时任务计划的界面形态（docs/ui.md 3.7 的分段控件），与接口的 `Schedule` 互转。 */
sealed class Plan {
    data class Daily(val hour: Int, val minute: Int) : Plan()

    /** [days] 用 cron 的星期编号：0 = 周日，1 = 周一 … 6 = 周六 */
    data class Weekly(val days: Set<Int>, val hour: Int, val minute: Int) : Plan()
    data class Hourly(val minute: Int) : Plan()
    data class Interval(val minutes: Long) : Plan()
    data class Cron(val expr: String) : Plan()
    data class Once(val at: Long) : Plan()

    val label: String
        get() = when (this) {
            is Daily -> "每天"
            is Weekly -> "每周"
            is Hourly -> "每小时"
            is Interval -> "间隔"
            is Cron -> "Cron"
            is Once -> "一次"
        }

    companion object {
        val SEGMENTS = listOf("每天", "每周", "每小时", "间隔", "Cron", "一次")
    }
}

object Schedules {
    private val WEEK = arrayOf("日", "一", "二", "三", "四", "五", "六")

    /** 周一在前的显示顺序 */
    val WEEK_ORDER = listOf(1, 2, 3, 4, 5, 6, 0)

    fun weekdayName(d: Int): String = "周" + WEEK[d % 7]

    fun toPlan(s: Schedule): Plan = when (s.kind) {
        "interval" -> Plan.Interval(s.minutes ?: 30)
        "once" -> Plan.Once(s.at ?: 0)
        else -> fromCron(s.expr.orEmpty())
    }

    fun fromCron(expr: String): Plan {
        val f = expr.trim().split(Regex("\\s+"))
        if (f.size == 5) {
            val m = f[0].toIntOrNull()
            val h = f[1].toIntOrNull()
            if (m != null && m in 0..59 && f[2] == "*" && f[3] == "*") {
                if (h != null && h in 0..23) {
                    if (f[4] == "*") return Plan.Daily(h, m)
                    val days = f[4].split(',').map { it.toIntOrNull() }
                    if (days.all { it != null && it in 0..7 }) return Plan.Weekly(days.map { it!! % 7 }.toSet(), h, m)
                } else if (f[1] == "*" && f[4] == "*") {
                    return Plan.Hourly(m)
                }
            }
        }
        return Plan.Cron(expr.trim())
    }

    fun toSchedule(p: Plan, tz: String): Schedule = when (p) {
        is Plan.Daily -> Schedule(kind = "cron", expr = "${p.minute} ${p.hour} * * *", tz = tz)
        is Plan.Weekly -> Schedule(kind = "cron", expr = "${p.minute} ${p.hour} * * ${p.days.sorted().joinToString(",")}", tz = tz)
        is Plan.Hourly -> Schedule(kind = "cron", expr = "${p.minute} * * * *", tz = tz)
        is Plan.Cron -> Schedule(kind = "cron", expr = p.expr.trim(), tz = tz)
        is Plan.Interval -> Schedule(kind = "interval", minutes = p.minutes)
        is Plan.Once -> Schedule(kind = "once", at = p.at)
    }

    /** 自然语言描述：「每天 09:00」「每 30 分钟」「12月6日 08:00 一次」 */
    fun describe(s: Schedule, zone: ZoneId = ZoneId.systemDefault(), nowMs: Long = TimeFormat.now()): String =
        describe(toPlan(s), zone, nowMs)

    fun describe(p: Plan, zone: ZoneId = ZoneId.systemDefault(), nowMs: Long = TimeFormat.now()): String = when (p) {
        is Plan.Daily -> "每天 ${hm(p.hour, p.minute)}"
        is Plan.Weekly -> when {
            p.days.size == 7 -> "每天 ${hm(p.hour, p.minute)}"
            p.days == setOf(1, 2, 3, 4, 5) -> "工作日 ${hm(p.hour, p.minute)}"
            p.days == setOf(0, 6) -> "周末 ${hm(p.hour, p.minute)}"
            else -> "每周" + WEEK_ORDER.filter { it in p.days }.joinToString("、") { WEEK[it] } + " " + hm(p.hour, p.minute)
        }
        is Plan.Hourly -> if (p.minute == 0) "每小时整点" else "每小时第 ${p.minute} 分"
        is Plan.Interval -> when {
            p.minutes >= 60 && p.minutes % 60 == 0L -> "每 ${p.minutes / 60} 小时"
            else -> "每 ${p.minutes} 分钟"
        }
        is Plan.Cron -> "Cron ${p.expr}"
        is Plan.Once -> {
            val t = Instant.ofEpochMilli(p.at).atZone(zone)
            val year = Instant.ofEpochMilli(nowMs).atZone(zone).year
            (if (t.year != year) "${t.year}年" else "") + "${t.monthValue}月${t.dayOfMonth}日 ${hm(t.hour, t.minute)} 一次"
        }
    }

    private fun hm(h: Int, m: Int) = "%02d:%02d".format(h, m)
}

/** 5 段 cron 表达式（分 时 日 月 周），用来在编辑页实时显示下 3 次执行时间。 */
class CronExpr private constructor(
    private val minutes: BooleanArray,
    private val hours: BooleanArray,
    private val dom: BooleanArray,
    private val months: BooleanArray,
    private val dow: BooleanArray,
    private val domStar: Boolean,
    private val dowStar: Boolean,
) {
    /** [after] 之后（不含）的下 [count] 次执行时间。 */
    fun next(after: ZonedDateTime, count: Int): List<ZonedDateTime> {
        val out = ArrayList<ZonedDateTime>(count)
        var t = after.truncatedTo(ChronoUnit.MINUTES).plusMinutes(1)
        val limit = after.plusYears(5)
        while (out.size < count && t.isBefore(limit)) {
            when {
                !months[t.monthValue] -> t = t.withDayOfMonth(1).truncatedTo(ChronoUnit.DAYS).plusMonths(1)
                !dayMatches(t) -> t = t.truncatedTo(ChronoUnit.DAYS).plusDays(1)
                !hours[t.hour] -> t = t.truncatedTo(ChronoUnit.HOURS).plusHours(1)
                !minutes[t.minute] -> t = t.plusMinutes(1)
                else -> {
                    out += t
                    t = t.plusMinutes(1)
                }
            }
        }
        return out
    }

    private fun dayMatches(t: ZonedDateTime): Boolean {
        val d = dom[t.dayOfMonth]
        val w = dow[t.dayOfWeek.value % 7]
        // 标准 cron：日与周都限定时，满足其一即可
        return when {
            domStar && dowStar -> true
            domStar -> w
            dowStar -> d
            else -> d || w
        }
    }

    companion object {
        private val MONTHS = listOf("JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC")
        private val DAYS = listOf("SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT")

        /** 解析失败返回 null。 */
        fun parse(expr: String): CronExpr? {
            val f = expr.trim().split(Regex("\\s+"))
            if (f.size != 5) return null
            val min = field(f[0], 0, 59, emptyList()) ?: return null
            val hr = field(f[1], 0, 23, emptyList()) ?: return null
            val dm = field(f[2], 1, 31, emptyList()) ?: return null
            val mo = field(f[3], 1, 12, MONTHS, nameBase = 1) ?: return null
            val dw = field(f[4], 0, 7, DAYS) ?: return null
            if (dw[7]) dw[0] = true
            return CronExpr(min, hr, dm, mo, dw, f[2] == "*" || f[2] == "?", f[4] == "*" || f[4] == "?")
        }

        private fun field(s: String, lo: Int, hi: Int, names: List<String>, nameBase: Int = 0): BooleanArray? {
            val out = BooleanArray(hi + 1)
            fun num(x: String): Int? {
                x.toIntOrNull()?.let { return it }
                val i = names.indexOf(x.uppercase())
                return if (i >= 0) i + nameBase else null
            }
            for (part in s.split(',')) {
                if (part.isEmpty()) return null
                val (range, stepS) = part.split('/').let { if (it.size == 2) it[0] to it[1] else if (it.size == 1) it[0] to null else return null }
                val step = stepS?.let { it.toIntOrNull()?.takeIf { v -> v > 0 } ?: return null } ?: 1
                val (a, b) = when {
                    range == "*" || range == "?" -> lo to hi
                    range.contains('-') -> {
                        val (x, y) = range.split('-', limit = 2)
                        (num(x) ?: return null) to (num(y) ?: return null)
                    }
                    else -> {
                        val v = num(range) ?: return null
                        v to (if (stepS != null) hi else v)
                    }
                }
                if (a < lo || b > hi || a > b) return null
                var v = a
                while (v <= b) {
                    out[v] = true
                    v += step
                }
            }
            return out
        }
    }
}
