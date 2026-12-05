package cn.lemonit.limon.util

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit

/** 时间显示（docs/ui.md 5）：今天 `HH:mm`，昨天「昨天 HH:mm」，今年 `M月d日`，更早 `yyyy年M月d日`。 */
object TimeFormat {
    /** 测试里固定「现在」 */
    @Volatile
    var fixedNow: Long? = null

    fun now(): Long = fixedNow ?: System.currentTimeMillis()

    fun short(ms: Long, nowMs: Long = now(), zone: ZoneId = ZoneId.systemDefault()): String {
        if (ms <= 0) return ""
        val t = Instant.ofEpochMilli(ms).atZone(zone)
        val today = Instant.ofEpochMilli(nowMs).atZone(zone).toLocalDate()
        val d = t.toLocalDate()
        return when {
            d == today -> hm(t)
            d == today.minusDays(1) -> "昨天 ${hm(t)}"
            d.year == today.year -> "${t.monthValue}月${t.dayOfMonth}日"
            else -> "${t.year}年${t.monthValue}月${t.dayOfMonth}日"
        }
    }

    /** 带时间的完整写法（执行记录、下次执行）：今天 / 昨天 / 明天 HH:mm，其他 M月d日 HH:mm（跨年带年份）。 */
    fun full(ms: Long, nowMs: Long = now(), zone: ZoneId = ZoneId.systemDefault()): String {
        if (ms <= 0) return ""
        val t = Instant.ofEpochMilli(ms).atZone(zone)
        val today = Instant.ofEpochMilli(nowMs).atZone(zone).toLocalDate()
        val d = t.toLocalDate()
        return when {
            d == today -> "今天 ${hm(t)}"
            d == today.minusDays(1) -> "昨天 ${hm(t)}"
            d == today.plusDays(1) -> "明天 ${hm(t)}"
            d.year == today.year -> "${t.monthValue}月${t.dayOfMonth}日 ${hm(t)}"
            else -> "${t.year}年${t.monthValue}月${t.dayOfMonth}日 ${hm(t)}"
        }
    }

    fun hm(t: ZonedDateTime): String = "%02d:%02d".format(t.hour, t.minute)

    /** 会话分组（侧边栏）：今天 / 昨天 / 7 天内 / 更早。 */
    fun group(ms: Long, nowMs: Long = now(), zone: ZoneId = ZoneId.systemDefault()): String {
        val today = Instant.ofEpochMilli(nowMs).atZone(zone).toLocalDate()
        val d: LocalDate = Instant.ofEpochMilli(ms).atZone(zone).toLocalDate()
        val days = ChronoUnit.DAYS.between(d, today)
        return when {
            days <= 0 -> "今天"
            days == 1L -> "昨天"
            days < 7 -> "7 天内"
            else -> "更早"
        }
    }

    /** 文件大小 */
    fun size(bytes: Long): String = when {
        bytes < 1024 -> "$bytes B"
        bytes < 1024 * 1024 -> "%.0f KB".format(bytes / 1024.0)
        else -> "%.1f MB".format(bytes / 1024.0 / 1024.0)
    }
}
