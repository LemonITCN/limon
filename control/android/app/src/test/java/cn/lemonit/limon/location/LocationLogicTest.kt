package cn.lemonit.limon.location

import cn.lemonit.limon.location.LocationLogic.Fail
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.double
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LocationLogicTest {
    @Test
    fun successBody() {
        val fix = LocationLogic.Fix(30.274151, 120.155153, 35.0, 1765180800000L)
        val place = LocationLogic.place("中国", "浙江省", "杭州市", null, "西湖区", "文三路 100 号", precise = true)
        val o = LocationLogic.success(fix, place)
        assertTrue(o["ok"]!!.jsonPrimitive.boolean)
        assertEquals(30.274151, o["latitude"]!!.jsonPrimitive.double, 0.0)
        assertEquals(120.155153, o["longitude"]!!.jsonPrimitive.double, 0.0)
        assertEquals(35.0, o["accuracy_m"]!!.jsonPrimitive.double, 0.0)
        assertEquals("WGS-84", o["coord_system"]!!.jsonPrimitive.content)
        assertEquals(1765180800000L, o["timestamp"]!!.jsonPrimitive.long)
        assertEquals("中国", o["country"]!!.jsonPrimitive.content)
        assertEquals("浙江省", o["province"]!!.jsonPrimitive.content)
        assertEquals("杭州市", o["city"]!!.jsonPrimitive.content)
        assertEquals("西湖区", o["district"]!!.jsonPrimitive.content)
        assertEquals("文三路 100 号", o["address"]!!.jsonPrimitive.content)
    }

    @Test
    fun successWithoutGeocodeKeepsEmptyFields() {
        val o = LocationLogic.success(LocationLogic.Fix(1.0, 2.0, null, 5L), null)
        assertNull(o["accuracy_m"])
        for (k in listOf("country", "province", "city", "district", "address")) assertEquals(JsonPrimitive(""), o[k])
    }

    @Test
    fun placeMapping() {
        // locality 为空用 subAdminArea；城市级不带详细地址
        val p = LocationLogic.place("中国", "广东省", "", "深圳市", "南山区", "科技园", precise = false)
        assertEquals("深圳市", p.city)
        assertEquals("", p.address)
        val q = LocationLogic.place(null, null, null, null, null, null, precise = true)
        assertEquals(LocationLogic.Place(), q)
    }

    @Test
    fun failureBodies() {
        val o = LocationLogic.failure(Fail.Denied)
        assertFalse(o["ok"]!!.jsonPrimitive.boolean)
        assertEquals("denied", o["code"]!!.jsonPrimitive.content)
        assertEquals("用户没有允许 Limon 使用位置（可以在系统设置里打开）", o["error"]!!.jsonPrimitive.content)
        val codes = Fail.entries.map { it.code }
        assertEquals(listOf("off", "background", "denied", "restricted", "disabled", "timeout", "unavailable", "unsupported"), codes)
        assertEquals(Fail.Timeout, LocationLogic.noFix(true))
        assertEquals(Fail.Unavailable, LocationLogic.noFix(false))
    }

    @Test
    fun providers() {
        val all = listOf("passive", "gps", "network", "fused")
        assertEquals(listOf("fused", "network", "gps"), LocationLogic.providerOrder(false, all, fine = true))
        assertEquals(listOf("fused", "gps", "network"), LocationLogic.providerOrder(true, all, fine = true))
        assertEquals(listOf("fused", "network"), LocationLogic.providerOrder(true, all, fine = false))
        assertEquals(listOf("gps"), LocationLogic.providerOrder(true, listOf("gps", "passive"), fine = true))
        assertTrue(LocationLogic.providerOrder(false, listOf("passive"), fine = true).isEmpty())
    }

    @Test
    fun budgetsAndTimeout() {
        assertEquals(15_000L, LocationLogic.attemptBudget(0, 3, 20_000L))
        assertEquals(5_000L, LocationLogic.attemptBudget(2, 3, 5_000L))
        assertEquals(90_000L, LocationLogic.timeoutMs(null))
        assertEquals(10_000L, LocationLogic.timeoutMs(1_000L))
        assertTrue(LocationLogic.isPrecise("precise"))
        assertFalse(LocationLogic.isPrecise("city"))
        assertFalse(LocationLogic.isPrecise(""))
    }

    @Test
    fun cache() {
        val min = 60_000L
        assertNull(LocationLogic.pickCached(listOf(Triple("old", 3 * min, 10.0))))
        assertEquals("b", LocationLogic.pickCached(listOf(Triple("a", 30_000L, 500.0), Triple("b", 90_000L, 20.0), Triple("c", 10 * min, 5.0))))
        assertEquals("new", LocationLogic.pickCached(listOf(Triple("old", 100_000L, null), Triple("new", 1_000L, null))))
        assertNull(LocationLogic.pickCached(listOf(Triple("future", -5L, 1.0))))
    }
}
