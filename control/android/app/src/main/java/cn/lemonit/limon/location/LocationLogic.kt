package cn.lemonit.limon.location

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** 定位里不依赖安卓的规则（docs/location.md 2.3、3），单元测试直接测。 */
object LocationLogic {
    /** 自己的定位等待 */
    const val FIX_WAIT_MS = 20_000L
    /** 反查最多等 */
    const val GEOCODE_WAIT_MS = 5_000L
    /** 城市级可以直接用的系统缓存位置 */
    const val CACHE_MAX_AGE_MS = 2 * 60_000L
    const val DEFAULT_TIMEOUT_MS = 90_000L

    const val FUSED = "fused"
    const val NETWORK = "network"
    const val GPS = "gps"

    /** 失败代码表（docs/location.md 2.3） */
    enum class Fail(val code: String, val error: String) {
        Off("off", "用户关闭了「允许 AI 获取位置」"),
        Background("background", "设备上的 Limon 在后台，请打开 App"),
        Denied("denied", "用户没有允许 Limon 使用位置（可以在系统设置里打开）"),
        Restricted("restricted", "系统限制了这台设备使用定位"),
        Disabled("disabled", "设备的系统定位服务没有打开"),
        Timeout("timeout", "定位超时（可能在室内或信号不好）"),
        Unavailable("unavailable", "暂时定位不到"),
        Unsupported("unsupported", "这个客户端不支持定位"),
    }

    data class Fix(val latitude: Double, val longitude: Double, val accuracyM: Double?, val timestamp: Long)

    data class Place(
        val country: String = "",
        val province: String = "",
        val city: String = "",
        val district: String = "",
        val address: String = "",
    )

    /** 安卓 Address → 回报字段；城市级不带详细地址 */
    fun place(
        countryName: String?,
        adminArea: String?,
        locality: String?,
        subAdminArea: String?,
        subLocality: String?,
        addressLine: String?,
        precise: Boolean,
    ): Place = Place(
        country = countryName.orEmpty().trim(),
        province = adminArea.orEmpty().trim(),
        city = locality?.trim()?.takeIf { it.isNotEmpty() } ?: subAdminArea.orEmpty().trim(),
        district = subLocality.orEmpty().trim(),
        address = if (precise) addressLine.orEmpty().trim() else "",
    )

    fun success(fix: Fix, place: Place?): JsonObject {
        val p = place ?: Place()
        return buildJsonObject {
            put("ok", true)
            put("latitude", fix.latitude)
            put("longitude", fix.longitude)
            fix.accuracyM?.let { put("accuracy_m", it) }
            put("coord_system", "WGS-84")
            put("timestamp", fix.timestamp)
            put("country", p.country)
            put("province", p.province)
            put("city", p.city)
            put("district", p.district)
            put("address", p.address)
        }
    }

    fun failure(f: Fail): JsonObject = failure(f.code, f.error)

    fun failure(code: String, error: String): JsonObject = buildJsonObject {
        put("ok", false)
        put("code", code)
        put("error", error)
    }

    /** 服务器给的总时限：缺省 90 秒，至少 10 秒 */
    fun timeoutMs(raw: Long?): Long = (raw ?: DEFAULT_TIMEOUT_MS).coerceAtLeast(10_000L)

    fun isPrecise(precision: String): Boolean = precision == "precise"

    /**
     * 按顺序试的定位来源：只取系统里开着的；没有精确定位权限时不用 gps（低版本会抛 SecurityException）。
     * 城市级先 fused / network（快），精确先 fused / gps。
     */
    fun providerOrder(precise: Boolean, enabled: Collection<String>, fine: Boolean): List<String> {
        val order = if (precise) listOf(FUSED, GPS, NETWORK) else listOf(FUSED, NETWORK, GPS)
        return order.filter { it in enabled && (it != GPS || fine) }
    }

    /** 第 [index] 个来源（共 [count] 个）能用的等待时间：不是最后一个时留四分之一给后面的 */
    fun attemptBudget(index: Int, count: Int, remainingMs: Long): Long =
        if (index >= count - 1) remainingMs else remainingMs * 3 / 4

    /** 从各来源的缓存位置里挑：只要 2 分钟内的，精度高的优先，一样时新的优先。[ageMs] 为位置的年龄。 */
    fun <T> pickCached(candidates: List<Triple<T, Long, Double?>>): T? =
        candidates
            .filter { it.second in 0..CACHE_MAX_AGE_MS }
            .sortedWith(compareBy<Triple<T, Long, Double?>> { it.third ?: Double.MAX_VALUE }.thenBy { it.second })
            .firstOrNull()?.first

    /** 所有来源都没给位置：有一个是等超时的算超时，否则算系统报定位失败 */
    fun noFix(sawTimeout: Boolean): Fail = if (sawTimeout) Fail.Timeout else Fail.Unavailable
}
