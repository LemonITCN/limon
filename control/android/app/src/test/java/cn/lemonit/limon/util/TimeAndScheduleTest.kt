package cn.lemonit.limon.util

import cn.lemonit.limon.data.Schedule
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.ZoneId
import java.time.ZonedDateTime

class TimeAndScheduleTest {
    private val zone = ZoneId.of("Asia/Shanghai")
    private val now = ZonedDateTime.of(2026, 12, 5, 15, 30, 0, 0, zone).toInstant().toEpochMilli()

    private fun at(y: Int, mo: Int, d: Int, h: Int, mi: Int) = ZonedDateTime.of(y, mo, d, h, mi, 0, 0, zone).toInstant().toEpochMilli()

    @Test
    fun shortFormat() {
        assertEquals("09:05", TimeFormat.short(at(2026, 12, 5, 9, 5), now, zone))
        assertEquals("昨天 23:59", TimeFormat.short(at(2026, 12, 4, 23, 59), now, zone))
        assertEquals("3月1日", TimeFormat.short(at(2026, 3, 1, 8, 0), now, zone))
        assertEquals("2025年12月31日", TimeFormat.short(at(2025, 12, 31, 8, 0), now, zone))
        assertEquals("", TimeFormat.short(0, now, zone))
    }

    @Test
    fun fullFormat() {
        assertEquals("今天 09:05", TimeFormat.full(at(2026, 12, 5, 9, 5), now, zone))
        assertEquals("明天 08:00", TimeFormat.full(at(2026, 12, 6, 8, 0), now, zone))
        assertEquals("12月20日 08:00", TimeFormat.full(at(2026, 12, 20, 8, 0), now, zone))
        assertEquals("2027年1月2日 08:00", TimeFormat.full(at(2027, 1, 2, 8, 0), now, zone))
    }

    @Test
    fun groups() {
        assertEquals("今天", TimeFormat.group(at(2026, 12, 5, 0, 1), now, zone))
        assertEquals("昨天", TimeFormat.group(at(2026, 12, 4, 12, 0), now, zone))
        assertEquals("7 天内", TimeFormat.group(at(2026, 11, 29, 12, 0), now, zone))
        assertEquals("更早", TimeFormat.group(at(2026, 11, 20, 12, 0), now, zone))
    }

    @Test
    fun sizes() {
        assertEquals("512 B", TimeFormat.size(512))
        assertEquals("2 KB", TimeFormat.size(2048))
        assertEquals("1.5 MB", TimeFormat.size(1572864))
    }

    @Test
    fun describeSchedules() {
        assertEquals("每天 09:00", Schedules.describe(Schedule("cron", "0 9 * * *", "Asia/Shanghai"), zone, now))
        assertEquals("工作日 08:30", Schedules.describe(Schedule("cron", "30 8 * * 1,2,3,4,5"), zone, now))
        assertEquals("周末 10:00", Schedules.describe(Schedule("cron", "0 10 * * 0,6"), zone, now))
        assertEquals("每周一、三 07:15", Schedules.describe(Schedule("cron", "15 7 * * 3,1"), zone, now))
        assertEquals("每天 07:15", Schedules.describe(Schedule("cron", "15 7 * * 0,1,2,3,4,5,6"), zone, now))
        assertEquals("每小时整点", Schedules.describe(Schedule("cron", "0 * * * *"), zone, now))
        assertEquals("每小时第 15 分", Schedules.describe(Schedule("cron", "15 * * * *"), zone, now))
        assertEquals("每 30 分钟", Schedules.describe(Schedule(kind = "interval", minutes = 30), zone, now))
        assertEquals("每 2 小时", Schedules.describe(Schedule(kind = "interval", minutes = 120), zone, now))
        assertEquals("12月6日 08:00 一次", Schedules.describe(Schedule(kind = "once", at = at(2026, 12, 6, 8, 0)), zone, now))
        assertEquals("2027年1月2日 08:00 一次", Schedules.describe(Schedule(kind = "once", at = at(2027, 1, 2, 8, 0)), zone, now))
        assertEquals("Cron 0 9 1 * *", Schedules.describe(Schedule("cron", "0 9 1 * *"), zone, now))
    }

    @Test
    fun planRoundTrip() {
        val plans = listOf(
            Plan.Daily(9, 0),
            Plan.Weekly(setOf(1, 3, 5), 18, 45),
            Plan.Hourly(5),
            Plan.Interval(45),
            Plan.Cron("*/10 9-18 * * 1-5"),
            Plan.Once(at(2026, 12, 6, 8, 0)),
        )
        plans.forEach { p ->
            val s = Schedules.toSchedule(p, "Asia/Shanghai")
            assertEquals(p, Schedules.toPlan(s))
        }
        assertEquals("cron", Schedules.toSchedule(Plan.Daily(9, 0), "Asia/Shanghai").kind)
        assertEquals("0 9 * * *", Schedules.toSchedule(Plan.Daily(9, 0), "Asia/Shanghai").expr)
        // 周日写 7 也认
        assertEquals(Plan.Weekly(setOf(0), 9, 0), Schedules.fromCron("0 9 * * 7"))
    }

    @Test
    fun cronNext() {
        val start = ZonedDateTime.of(2026, 12, 5, 15, 30, 0, 0, zone) // 周六
        val daily = CronExpr.parse("0 9 * * *")!!.next(start, 3)
        assertEquals(listOf(6, 7, 8), daily.map { it.dayOfMonth })
        assertTrue(daily.all { it.hour == 9 && it.minute == 0 })

        val weekdays = CronExpr.parse("30 8 * * 1-5")!!.next(start, 3)
        assertEquals(listOf(7, 8, 9), weekdays.map { it.dayOfMonth }) // 下周一到周三

        val every10 = CronExpr.parse("*/10 * * * *")!!.next(start, 3)
        assertEquals(listOf(40, 50, 0), every10.map { it.minute })

        val monthly = CronExpr.parse("0 0 1 JAN,JUL *")!!.next(start, 2)
        assertEquals(listOf(2027 to 1, 2027 to 7), monthly.map { it.year to it.monthValue })

        // 日与周都限定：满足其一
        val either = CronExpr.parse("0 12 25 * MON")!!.next(start, 3)
        assertEquals(listOf(7, 14, 21), either.map { it.dayOfMonth })

        val sunday7 = CronExpr.parse("0 9 * * 7")!!.next(start, 1)
        assertEquals(6, sunday7.single().dayOfMonth)
    }

    @Test
    fun cronInvalid() {
        assertNull(CronExpr.parse("0 9 * *"))
        assertNull(CronExpr.parse("60 9 * * *"))
        assertNull(CronExpr.parse("0 24 * * *"))
        assertNull(CronExpr.parse("0 9 * * 8"))
        assertNull(CronExpr.parse("a b c d e"))
        assertNull(CronExpr.parse("*/0 * * * *"))
        assertNotNull(CronExpr.parse("0,15,30,45 * * * *"))
    }
}
