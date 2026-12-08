package cn.lemonit.limon.location

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.Address
import android.location.Geocoder
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.location.LocationRequest
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Looper
import android.os.SystemClock
import android.os.UserManager
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.data.Api
import cn.lemonit.limon.data.str
import cn.lemonit.limon.location.LocationLogic.Fail
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import java.util.Locale
import kotlin.coroutines.resume

/** 定位失败，带失败代码 */
private class LocationFail(val fail: Fail) : Exception(fail.error)

/**
 * AI 获取位置（docs/location.md）：收事件流里的 location_call，用系统 LocationManager 定位（不依赖 Google Play 服务），
 * Geocoder 反查，结果 POST 回服务器。整个 App 一份；状态只在主线程上改。
 */
class LocationService(private val context: Context, private val app: AppModel) {
    private val lm: LocationManager? = context.getSystemService(LocationManager::class.java)
    private val jobs = HashMap<String, Job>()
    private val permissionLock = Mutex()

    /** 前台 Activity 登记的「弹系统权限框」：返回申请结果。没有前台 Activity 时为 null。 */
    @Volatile
    var permissionAsker: (suspend (Array<String>) -> Map<String, Boolean>)? = null

    val enabled: Boolean get() = app.store.settings.value.locationEnabled

    init {
        app.scope.launch {
            app.events.collect { o ->
                when (o.str("type")) {
                    "location_call" -> start(o)
                    "location_cancel" -> jobs.remove(o.str("call_id"))?.cancel()
                }
            }
        }
        // 每次连上事件流、用户改开关时上报（服务器记在这台设备的令牌上）
        app.scope.launch { app.connection.collect { if (it == "connected") report() } }
        app.scope.launch { app.settings.map { it.locationEnabled }.distinctUntilChanged().drop(1).collect { report() } }
    }

    fun report() {
        val api = app.api ?: return
        val on = enabled
        app.scope.launch { runCatching { api.backend.request("PUT", "/api/me/location", buildJsonObject { put("enabled", on) }.toString()) } }
    }

    private fun start(o: JsonObject) {
        val id = o.str("call_id")
        if (id.isEmpty()) return
        val precise = LocationLogic.isPrecise(o.str("precision"))
        val total = LocationLogic.timeoutMs((o["timeout_ms"] as? JsonPrimitive)?.longOrNull)
        jobs[id]?.cancel()
        val job = app.scope.launch {
            val body = try {
                withTimeoutOrNull(total - 2_000L) { handle(precise) } ?: LocationLogic.failure(Fail.Timeout)
            } catch (e: CancellationException) {
                throw e
            } catch (e: LocationFail) {
                LocationLogic.failure(e.fail)
            } catch (e: SecurityException) {
                LocationLogic.failure(Fail.Denied)
            } catch (e: Exception) {
                LocationLogic.failure(Fail.Unavailable.code, e.message?.takeIf { it.isNotBlank() }?.let { "定位出错：$it" } ?: Fail.Unavailable.error)
            }
            post(id, body)
        }
        jobs[id] = job
        job.invokeOnCompletion { app.scope.launch { if (jobs[id] === job) jobs.remove(id) } }
    }

    private suspend fun post(callId: String, body: JsonObject) {
        val api = app.api ?: return
        runCatching { api.backend.request("POST", "/api/location/calls/${Api.enc(callId)}/result", body.toString()) }
    }

    private suspend fun handle(precise: Boolean): JsonObject {
        if (!enabled) throw LocationFail(Fail.Off)
        if (!app.foreground) throw LocationFail(Fail.Background)
        val m = lm ?: throw LocationFail(Fail.Unsupported)
        if (restricted()) throw LocationFail(Fail.Restricted)
        ensurePermission()
        if (!systemEnabled(m)) throw LocationFail(Fail.Disabled)
        val loc = locate(m, precise)
        val fix = LocationLogic.Fix(
            latitude = loc.latitude,
            longitude = loc.longitude,
            accuracyM = if (loc.hasAccuracy()) loc.accuracy.toDouble() else null,
            timestamp = loc.time.takeIf { it > 0 } ?: System.currentTimeMillis(),
        )
        val place = geocode(loc)?.let {
            LocationLogic.place(
                countryName = it.countryName,
                adminArea = it.adminArea,
                locality = it.locality,
                subAdminArea = it.subAdminArea,
                subLocality = it.subLocality,
                addressLine = if (it.maxAddressLineIndex >= 0) it.getAddressLine(0) else null,
                precise = precise,
            )
        }
        return LocationLogic.success(fix, place)
    }

    // ---------------- 权限 ----------------

    private fun granted(p: String) = context.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED
    private fun hasCoarse() = granted(Manifest.permission.ACCESS_COARSE_LOCATION) || granted(Manifest.permission.ACCESS_FINE_LOCATION)
    private fun hasFine() = granted(Manifest.permission.ACCESS_FINE_LOCATION)

    /** 企业策略 / 家长控制禁止共享位置 */
    private fun restricted(): Boolean = runCatching {
        context.getSystemService(UserManager::class.java)?.hasUserRestriction(UserManager.DISALLOW_SHARE_LOCATION) == true
    }.getOrDefault(false)

    /**
     * 没有授权就弹系统权限框（只申请使用期间的大致 + 精确位置）。永久拒绝时系统直接返回拒绝、不弹框，按结果回 denied。
     * 用户只给了大致位置也照样定位。
     */
    private suspend fun ensurePermission() {
        if (hasCoarse()) return
        permissionLock.withLock {
            if (hasCoarse()) return
            if (!app.foreground) throw LocationFail(Fail.Background)
            val ask = permissionAsker ?: throw LocationFail(Fail.Background)
            ask(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION))
        }
        if (!hasCoarse()) throw LocationFail(Fail.Denied)
    }

    // ---------------- 定位 ----------------

    private fun systemEnabled(m: LocationManager): Boolean =
        if (Build.VERSION.SDK_INT >= 28) m.isLocationEnabled
        else runCatching { m.isProviderEnabled(LocationManager.GPS_PROVIDER) || m.isProviderEnabled(LocationManager.NETWORK_PROVIDER) }.getOrDefault(false)

    @SuppressLint("MissingPermission")
    private suspend fun locate(m: LocationManager, precise: Boolean): Location {
        val enabledProviders = runCatching { m.getProviders(true) }.getOrDefault(emptyList())
        val fine = hasFine()
        val order = LocationLogic.providerOrder(precise, enabledProviders, fine)
        if (!precise) {
            val now = SystemClock.elapsedRealtimeNanos()
            val cached = order.mapNotNull { p ->
                runCatching { m.getLastKnownLocation(p) }.getOrNull()?.let { l ->
                    Triple(l, (now - l.elapsedRealtimeNanos) / 1_000_000L, if (l.hasAccuracy()) l.accuracy.toDouble() else null)
                }
            }
            LocationLogic.pickCached(cached)?.let { return it }
        }
        if (order.isEmpty()) throw LocationFail(Fail.Unavailable)
        val deadline = SystemClock.elapsedRealtime() + LocationLogic.FIX_WAIT_MS
        var sawTimeout = false
        for ((i, p) in order.withIndex()) {
            val remaining = deadline - SystemClock.elapsedRealtime()
            if (remaining <= 0) {
                sawTimeout = true
                break
            }
            val wait = LocationLogic.attemptBudget(i, order.size, remaining)
            val got = withTimeoutOrNull(wait) { current(m, p, precise, wait) }
            if (got == null) sawTimeout = true
            got?.getOrNull()?.let { return it }
        }
        throw LocationFail(LocationLogic.noFix(sawTimeout))
    }

    /** 向一个来源要一次当前位置。返回 Result：成功为位置，来源报失败为 null。 */
    @SuppressLint("MissingPermission")
    private suspend fun current(m: LocationManager, provider: String, precise: Boolean, waitMs: Long): Result<Location?> =
        suspendCancellableCoroutine { c ->
            fun done(l: Location?) {
                if (c.isActive) c.resume(Result.success(l))
            }
            try {
                if (Build.VERSION.SDK_INT >= 30) {
                    val signal = CancellationSignal()
                    c.invokeOnCancellation { runCatching { signal.cancel() } }
                    if (Build.VERSION.SDK_INT >= 31) {
                        val req = LocationRequest.Builder(0L)
                            .setQuality(if (precise) LocationRequest.QUALITY_HIGH_ACCURACY else LocationRequest.QUALITY_BALANCED_POWER_ACCURACY)
                            .setDurationMillis(waitMs.coerceAtLeast(1L))
                            .build()
                        m.getCurrentLocation(provider, req, signal, context.mainExecutor) { done(it) }
                    } else {
                        m.getCurrentLocation(provider, signal, context.mainExecutor) { done(it) }
                    }
                } else {
                    val listener = SingleListener(provider) { done(it) }
                    c.invokeOnCancellation { runCatching { m.removeUpdates(listener) } }
                    @Suppress("DEPRECATION")
                    m.requestSingleUpdate(provider, listener, Looper.getMainLooper())
                }
            } catch (e: SecurityException) {
                if (c.isActive) c.resume(Result.success(null))
            } catch (e: IllegalArgumentException) {
                if (c.isActive) c.resume(Result.success(null))
            }
        }

    /** 低版本 requestSingleUpdate 用；API 30 以前接口里这些方法没有默认实现，必须全部覆盖 */
    private class SingleListener(private val provider: String, private val cb: (Location?) -> Unit) : LocationListener {
        override fun onLocationChanged(location: Location) = cb(location)
        override fun onProviderEnabled(provider: String) {}
        override fun onProviderDisabled(provider: String) {
            if (provider == this.provider) cb(null)
        }
        @Deprecated("API 29 以前会调用")
        override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
    }

    // ---------------- 反查 ----------------

    /** 系统反地理编码，最多等 5 秒；没有后端（很多国内设备）或失败返回 null，只回经纬度 */
    private suspend fun geocode(loc: Location): Address? {
        if (!runCatching { Geocoder.isPresent() }.getOrDefault(false)) return null
        val g = Geocoder(context, Locale.getDefault())
        return if (Build.VERSION.SDK_INT >= 33) {
            withTimeoutOrNull(LocationLogic.GEOCODE_WAIT_MS) {
                suspendCancellableCoroutine { c ->
                    try {
                        g.getFromLocation(loc.latitude, loc.longitude, 1, object : Geocoder.GeocodeListener {
                            override fun onGeocode(addresses: MutableList<Address>) {
                                if (c.isActive) c.resume(addresses.firstOrNull())
                            }

                            override fun onError(errorMessage: String?) {
                                if (c.isActive) c.resume(null)
                            }
                        })
                    } catch (e: Exception) {
                        if (c.isActive) c.resume(null)
                    }
                }
            }
        } else {
            // 同步接口会阻塞，放 IO 线程；超时不等它
            val d = app.scope.async(Dispatchers.IO) {
                @Suppress("DEPRECATION")
                runCatching { g.getFromLocation(loc.latitude, loc.longitude, 1)?.firstOrNull() }.getOrNull()
            }
            withTimeoutOrNull(LocationLogic.GEOCODE_WAIT_MS) { d.await() }
        }
    }
}
