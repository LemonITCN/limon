package cn.lemonit.limon.browser

import android.annotation.SuppressLint
import android.app.DownloadManager
import android.content.Context
import android.content.MutableContextWrapper
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.Message
import android.util.Base64
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.URLUtil
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.data.Api
import cn.lemonit.limon.data.LimonJson
import cn.lemonit.limon.data.obj
import cn.lemonit.limon.data.str
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import java.io.ByteArrayOutputStream
import java.util.UUID
import kotlin.coroutines.resume

/** 一个标签页。 */
class BrowserTab(val webView: WebView) {
    var title by mutableStateOf("")
    var url by mutableStateOf("")
    var progress by mutableIntStateOf(0)
    var loading by mutableStateOf(false)
    var canBack by mutableStateOf(false)
    var canForward by mutableStateOf(false)

    /** 每开始一次主框架导航 +1 */
    internal var navGen = 0

    /** AI 操作时被拦下、等用户授权的导航 */
    internal var blockedNav: String? = null
    internal var blockedPost = false
}

/** 正在执行的一步 */
data class ActiveCall(val callId: String, val sessionId: String, val label: String)

/** 顶部授权条「Limon 想访问 example.com」 */
class PermissionPrompt(val site: String, val sessionId: String, val answer: CompletableDeferred<Grant>)

/** 挂起的 alert / confirm / prompt */
class PendingDialog(val kind: String, val message: String, val defaultValue: String, val result: JsResult, val promptResult: JsPromptResult?) {
    internal var timeout: Job? = null
    val kindLabel: String get() = when (kind) { "confirm" -> "确认框"; "prompt" -> "输入框"; else -> "提示框" }
    fun describe(): String = "$kindLabel「${message.take(200)}」"
}

data class CallResult(val ok: Boolean, val text: String, val image: String? = null, val url: String? = null, val title: String? = null)

/** 最近一张截图：截图像素 → 视图物理像素 → CSS 像素 */
private data class Shot(val scale: Double, val offX: Int, val offY: Int, val pxPerCss: Double)

/**
 * 整个 App 唯一的内置浏览器（docs/browser.md）：多个会话共用，最多 8 个标签页。
 * 收事件流里的 browser_call，串行执行，结果 POST 回服务器。所有方法在主线程调用。
 */
@SuppressLint("SetJavaScriptEnabled")
class BrowserManager(private val context: Context, private val app: AppModel) {
    private val main = Handler(Looper.getMainLooper())

    val tabs = mutableStateListOf<BrowserTab>()
    var current by mutableIntStateOf(0)
        private set

    /** 全屏浏览器页开着 */
    var pageOpen by mutableStateOf(false)

    /** 从哪个会话打开的浏览器页（地址栏打开的网站算这个会话已授权） */
    var contextSession: String? = null

    var active by mutableStateOf<ActiveCall?>(null)
        private set
    var takeover by mutableStateOf(false)
        private set
    var prompt by mutableStateOf<PermissionPrompt?>(null)
        private set
    var dialog by mutableStateOf<PendingDialog?>(null)
        private set

    /** 给界面弹的提示 */
    val toasts = MutableSharedFlow<String>(extraBufferCapacity = 8)

    /** 界面注册：弹系统文件选择（只允许用户自己操作） */
    var fileChooser: ((WebChromeClient.FileChooserParams, ValueCallback<Array<Uri>>) -> Boolean)? = null

    val grants = SiteGrants { app.store.settings.value.browserSites }

    /** 系统 WebView 支持多配置（Profile）：浏览器用独立的 limon-browser 配置 */
    val profileIsolated: Boolean by lazy { runCatching { WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE) }.getOrDefault(false) }
    private val docStartScript: Boolean by lazy { runCatching { WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT) }.getOrDefault(false) }
    private val agentJs: String by lazy { context.assets.open("browser/agent.js").bufferedReader().use { it.readText() } }

    private val pending = HashMap<String, CompletableDeferred<String>>()
    private val queue = Channel<JsonObject>(Channel.UNLIMITED)
    private val cancelled = HashSet<String>()
    private var job: Job? = null
    private var stopReason: String? = null
    private val notes = mutableListOf<String>()
    private var lastShot: Shot? = null

    val enabled: Boolean get() = app.store.settings.value.browserEnabled
    val currentTab: BrowserTab? get() = tabs.getOrNull(current)
    private val aiDriving: Boolean get() = active != null && !takeover

    init {
        app.scope.launch {
            app.events.collect { o ->
                when (o.str("type")) {
                    "browser_call" -> queue.send(o)
                    "browser_cancel" -> cancel(o.str("call_id"))
                }
            }
        }
        app.scope.launch { for (o in queue) runCall(o) }
        // 每次连上事件流都上报开关（服务器记在这台设备的令牌上）
        app.scope.launch { app.connection.collect { if (it == "connected") report() } }
    }

    // ---------------- 设置 ----------------

    fun report() {
        val api = app.api ?: return
        val on = enabled
        app.scope.launch { runCatching { api.backend.request("PUT", "/api/me/browser", buildJsonObject { put("enabled", on) }.toString()) } }
    }

    fun setEnabled(on: Boolean) {
        app.store.update { it.copy(browserEnabled = on) }
        report()
    }

    fun removeSite(site: String) = app.store.update { s -> s.copy(browserSites = s.browserSites - site) }

    private fun cookieManager(): CookieManager =
        if (profileIsolated) ProfileStore.getInstance().getOrCreateProfile(PROFILE).cookieManager else CookieManager.getInstance()

    /** 清除内置浏览器数据：关掉全部标签页，删掉 Cookie、存储、缓存（登录态一起没了） */
    fun clearData() {
        while (tabs.isNotEmpty()) closeTab(tabs.lastIndex)
        grants.clear()
        main.post {
            val deleted = profileIsolated && runCatching { ProfileStore.getInstance().deleteProfile(PROFILE) }.getOrDefault(false)
            if (!deleted) {
                val storage: WebStorage
                val cookies: CookieManager
                if (profileIsolated) {
                    val p = ProfileStore.getInstance().getOrCreateProfile(PROFILE)
                    storage = p.webStorage
                    cookies = p.cookieManager
                } else {
                    storage = WebStorage.getInstance()
                    cookies = CookieManager.getInstance()
                }
                cookies.removeAllCookies(null)
                cookies.flush()
                storage.deleteAllData()
                runCatching {
                    val tmp = WebView(context)
                    if (profileIsolated) WebViewCompat.setProfile(tmp, PROFILE)
                    tmp.clearCache(true)
                    tmp.destroy()
                }
            }
            toasts.tryEmit("已清除内置浏览器数据")
        }
    }

    // ---------------- 标签页 ----------------

    fun newTab(url: String? = null): BrowserTab? {
        if (tabs.size >= BrowserLogic.MAX_TABS) return null
        val t = BrowserTab(createWebView())
        tabs.add(t)
        current = tabs.lastIndex
        if (url != null) t.webView.loadUrl(url)
        return t
    }

    fun selectTab(i: Int) {
        if (i in tabs.indices) current = i
    }

    fun closeTab(i: Int) {
        if (i !in tabs.indices) return
        val t = tabs.removeAt(i)
        (t.webView.parent as? ViewGroup)?.removeView(t.webView)
        t.webView.stopLoading()
        t.webView.destroy()
        current = current.coerceAtMost(tabs.lastIndex).coerceAtLeast(0)
        if (current > i) current--
    }

    private fun tabsText(): String = BrowserLogic.tabsText(tabs.map { it.title to it.url }, current)

    // ---------------- 用户操作 ----------------

    fun openPage(sessionId: String?) {
        if (sessionId != null) contextSession = sessionId
        if (tabs.isEmpty()) newTab()
        pageOpen = true
    }

    /** 地址栏：用户自己打开的网站在本次运行期间对所有会话都算已授权 */
    fun userOpen(input: String) {
        val url = BrowserLogic.fromAddressBar(input) ?: run { toasts.tryEmit("只能打开 http:// 或 https:// 网址"); return }
        grants.grantUser(BrowserLogic.site(url))
        val t = currentTab ?: newTab() ?: return
        t.webView.loadUrl(url)
    }

    fun answerPrompt(g: Grant) {
        prompt?.answer?.complete(g)
    }

    fun answerDialog(accept: Boolean, text: String? = null) = resolveDialog(accept, text)

    /** 〔停止〕：取消这一轮 */
    fun stopAi() {
        val a = active ?: return
        val api = app.api
        app.scope.launch { runCatching { api?.cancel(a.sessionId) } }
        stopReason = "已停止"
        job?.cancel()
    }

    fun takeOver() {
        takeover = true
        stopReason = "用户接管了浏览器，请等用户交还后再操作"
        job?.cancel()
    }

    fun handBack() {
        takeover = false
    }

    // ---------------- 执行 browser_call ----------------

    private fun cancel(callId: String) {
        if (active?.callId == callId) {
            stopReason = "已停止"
            job?.cancel()
        } else {
            cancelled += callId
        }
    }

    private suspend fun runCall(o: JsonObject) {
        val id = o.str("call_id")
        if (id.isEmpty()) return
        if (cancelled.remove(id)) {
            post(id, fail("已停止"))
            return
        }
        val sid = o.str("session_id")
        val tool = o.str("tool")
        val args = o.obj("args") ?: JsonObject(emptyMap())
        val timeout = ((o["timeout_ms"] as? JsonPrimitive)?.longOrNull ?: 30_000L).coerceAtLeast(5_000L)
        val r: CallResult = when {
            !enabled -> fail("当前设备的内置浏览器已关闭（在设置里可以打开）")
            takeover -> fail("用户正在接管浏览器，请等用户交还后再操作")
            !app.foreground -> fail("设备上的 Limon 在后台，请打开 App")
            else -> {
                val summary = args.s("summary")
                active = ActiveCall(id, sid, summary.ifEmpty { TITLES[tool] ?: "浏览器操作" })
                notes.clear()
                stopReason = null
                val d = app.scope.async { withTimeout(timeout - 1_000L) { perform(tool, args, sid) } }
                job = d
                try {
                    withNotes(d.await())
                } catch (e: TimeoutCancellationException) {
                    fail("这一步超时了（可能在等用户授权，或页面太慢）")
                } catch (e: CancellationException) {
                    fail(stopReason ?: "已停止")
                } catch (e: Exception) {
                    fail(e.message?.takeIf { it.isNotBlank() } ?: "浏览器执行出错")
                } finally {
                    active = null
                    job = null
                    grants.endCall()
                    prompt?.answer?.complete(Grant.Deny)
                    prompt = null
                }
            }
        }
        post(id, r)
    }

    private fun withNotes(r: CallResult): CallResult {
        val extra = notes.toMutableList()
        dialog?.let { extra += "页面有一个弹窗：${it.describe()}，用 browser_dialog 处理" }
        val t = currentTab
        val text = if (extra.isEmpty()) r.text else r.text + "\n\n" + extra.joinToString("\n")
        return r.copy(text = text, url = r.url ?: t?.url, title = r.title ?: t?.title)
    }

    private suspend fun post(callId: String, r: CallResult) {
        val api = app.api ?: return
        val body = buildJsonObject {
            put("ok", r.ok)
            put("text", r.text)
            if (r.image != null) {
                put("image", r.image)
                put("image_mime", "image/jpeg")
            }
            r.url?.let { put("url", it) }
            r.title?.let { put("title", it) }
        }
        runCatching { api.backend.request("POST", "/api/browser/calls/${Api.enc(callId)}/result", body.toString()) }
    }

    private suspend fun perform(tool: String, a: JsonObject, sid: String): CallResult = when (tool) {
        "navigate" -> navigate(a, sid)
        "tabs" -> tabsTool(a, sid)
        "screenshot" -> screenshot(a)
        "wait_for" -> waitFor(a)
        "dialog" -> dialogTool(a, sid)
        "snapshot", "find", "get_text", "console", "evaluate" -> {
            val t = needTab()
            val r = exec(t, BrowserLogic.agentCmd(tool), a)
            CallResult(r.ok(), r.s("text"))
        }
        in BrowserLogic.WRITE_TOOLS -> write(tool, a, sid)
        else -> fail("不支持的浏览器工具 $tool")
    }

    private fun needTab(): BrowserTab = currentTab ?: newTab() ?: error("打不开标签页")

    private suspend fun navigate(a: JsonObject, sid: String): CallResult {
        val raw = a.s("url").trim()
        val tab = if (a.b("new_tab")) newTab() ?: return fail("最多只能开 ${BrowserLogic.MAX_TABS} 个标签页，请先关掉一些") else needTab()
        val wv = tab.webView
        val gen = tab.navGen
        when (raw) {
            "back", "forward" -> {
                val list = wv.copyBackForwardList()
                val idx = list.currentIndex + if (raw == "back") -1 else 1
                if (idx !in 0 until list.size) return fail(if (raw == "back") "没有可以后退的页面" else "没有可以前进的页面")
                // 历史记录里的页面不再问授权
                grants.grantCall(BrowserLogic.site(list.getItemAtIndex(idx).url))
                if (raw == "back") wv.goBack() else wv.goForward()
            }
            "reload" -> {
                grants.grantCall(BrowserLogic.site(tab.url))
                wv.reload()
            }
            else -> {
                if (!BrowserLogic.allowedUrl(raw)) return fail("只能打开 http:// 或 https:// 网址")
                val site = BrowserLogic.site(raw)
                if (!ensureAllowed(sid, site)) return fail("用户没有允许访问 $site")
                wv.loadUrl(raw)
            }
        }
        afterAction(tab, sid, gen, startWait = 2_000L)
        if (dialog != null) return CallResult(true, "已打开 ${tab.url}")
        return CallResult(true, snapshotText(currentTab ?: tab))
    }

    private suspend fun tabsTool(a: JsonObject, sid: String): CallResult {
        when (a.s("action")) {
            "list" -> {}
            "new" -> {
                val url = a.s("url").trim()
                if (url.isNotEmpty()) {
                    if (!BrowserLogic.allowedUrl(url)) return fail("只能打开 http:// 或 https:// 网址")
                    val site = BrowserLogic.site(url)
                    if (!ensureAllowed(sid, site)) return fail("用户没有允许访问 $site")
                }
                val t = newTab() ?: return fail("最多只能开 ${BrowserLogic.MAX_TABS} 个标签页，请先关掉一些")
                if (url.isNotEmpty()) {
                    val g = t.navGen
                    t.webView.loadUrl(url)
                    afterAction(t, sid, g, startWait = 2_000L)
                }
            }
            "select" -> {
                val n = a.i("tab") ?: return fail("缺少 tab（标签页编号）")
                if (n - 1 !in tabs.indices) return fail("没有第 $n 个标签页")
                current = n - 1
            }
            "close" -> {
                val n = a.i("tab") ?: (current + 1)
                if (n - 1 !in tabs.indices) return fail("没有第 $n 个标签页")
                closeTab(n - 1)
            }
            else -> return fail("action 只能是 list / new / select / close")
        }
        return CallResult(true, tabsText())
    }

    private suspend fun write(tool: String, a: JsonObject, sid: String): CallResult {
        val tab = needTab()
        var args = a
        if ((tool == "click" || tool == "hover") && a.s("ref").isEmpty()) {
            val x = a.d("x") ?: return fail("需要 ref，或坐标 x、y")
            val y = a.d("y") ?: return fail("需要 ref，或坐标 x、y")
            val shot = lastShot ?: currentShot(tab)
            args = JsonObject(a + mapOf(
                "x" to JsonPrimitive((x / shot.scale + shot.offX) / shot.pxPerCss),
                "y" to JsonPrimitive((y / shot.scale + shot.offY) / shot.pxPerCss),
            ))
        }
        val url0 = tab.url
        val gen = tab.navGen
        val r = exec(tab, BrowserLogic.agentCmd(tool), args)
        if (!r.ok() && dialog == null && tab.navGen == gen) return CallResult(false, r.s("text"))
        afterAction(tab, sid, gen)
        val t2 = currentTab ?: tab
        if (dialog != null) return CallResult(true, r.s("text"))
        val snap = snapshotText(t2)
        val prefix = when {
            t2 !== tab -> "已在新标签页打开 ${t2.url}\n"
            t2.url != url0 -> "页面已跳转到 ${t2.url}\n"
            else -> ""
        }
        return CallResult(true, prefix + r.s("text") + "\n" + snap)
    }

    private suspend fun waitFor(a: JsonObject): CallResult {
        val text = a.s("text")
        val gone = a.s("text_gone")
        val secs = a.d("seconds")
        if (text.isEmpty() && gone.isEmpty()) {
            val s = (secs ?: 1.0).coerceIn(0.0, 30.0)
            delay((s * 1000).toLong())
            return CallResult(true, "已等待 ${fmt(s)} 秒")
        }
        val limit = (secs ?: 10.0).coerceIn(1.0, 30.0)
        val tab = needTab()
        val start = System.currentTimeMillis()
        while (System.currentTimeMillis() - start < limit * 1000) {
            if (!tab.loading) {
                val r = exec(tab, "has_text", buildJsonObject { put("text", text); put("text_gone", gone) }, 5_000L)
                if (dialog != null) return CallResult(true, "等待时页面弹出了弹窗")
                val okText = text.isEmpty() || r.b("found")
                val okGone = gone.isEmpty() || r.b("gone")
                if (okText && okGone) {
                    return CallResult(true, buildList {
                        if (text.isNotEmpty()) add("「$text」已出现")
                        if (gone.isNotEmpty()) add("「$gone」已消失")
                    }.joinToString("，"))
                }
            }
            delay(300)
        }
        return CallResult(false, "等了 ${fmt(limit)} 秒，" + buildList {
            if (text.isNotEmpty()) add("还没出现「$text」")
            if (gone.isNotEmpty()) add("「$gone」还在")
        }.joinToString("，"))
    }

    private suspend fun dialogTool(a: JsonObject, sid: String): CallResult {
        val d = dialog ?: return fail("现在没有弹窗")
        val accept = a.b("accept")
        val tab = needTab()
        val gen = tab.navGen
        resolveDialog(accept, (a["prompt_text"] as? JsonPrimitive)?.contentOrNull)
        val head = (if (accept) "已确定" else "已取消") + d.describe()
        afterAction(tab, sid, gen)
        if (dialog != null) return CallResult(true, head)
        return CallResult(true, head + "\n" + snapshotText(currentTab ?: tab))
    }

    private suspend fun screenshot(a: JsonObject): CallResult {
        val tab = needTab()
        val wv = tab.webView
        ensureLaidOut(wv)
        if (dialog != null) return fail("页面有一个弹窗还没处理：${dialog?.describe()}，请先用 browser_dialog 处理")
        val st = exec(tab, "state", JsonObject(emptyMap()), 5_000L)
        val vw = (st["viewport"] as? JsonObject)?.d("width") ?: 0.0
        val pxPerCss = if (vw > 0) wv.width / vw else context.resources.displayMetrics.density.toDouble()
        var crop = android.graphics.Rect(0, 0, wv.width, wv.height)
        val ref = a.s("ref")
        if (ref.isNotEmpty()) {
            val r = exec(tab, "rect", buildJsonObject { put("ref", ref) })
            if (!r.ok()) return CallResult(false, r.s("text"))
            val rc = r["rect"] as? JsonObject ?: return fail("取不到元素位置")
            val l = ((rc.d("left") ?: 0.0) * pxPerCss).toInt().coerceIn(0, wv.width - 1)
            val t = ((rc.d("top") ?: 0.0) * pxPerCss).toInt().coerceIn(0, wv.height - 1)
            val w = ((rc.d("width") ?: 0.0) * pxPerCss).toInt().coerceIn(1, wv.width - l)
            val h = ((rc.d("height") ?: 0.0) * pxPerCss).toInt().coerceIn(1, wv.height - t)
            crop = android.graphics.Rect(l, t, l + w, t + h)
            delay(150)
        }
        if (wv.width <= 0 || wv.height <= 0) return fail("浏览器还没显示出来，截不了图")
        val full = Bitmap.createBitmap(wv.width, wv.height, Bitmap.Config.ARGB_8888)
        val c = Canvas(full)
        c.translate(-wv.scrollX.toFloat(), -wv.scrollY.toFloat())
        wv.draw(c)
        val (ow, oh, scale) = BrowserLogic.shotSize(crop.width(), crop.height())
        val b64 = withContext(Dispatchers.Default) {
            val part = if (crop.width() == full.width && crop.height() == full.height) full else Bitmap.createBitmap(full, crop.left, crop.top, crop.width(), crop.height())
            val out = if (ow == part.width && oh == part.height) part else Bitmap.createScaledBitmap(part, ow, oh, true)
            val bos = ByteArrayOutputStream()
            out.compress(Bitmap.CompressFormat.JPEG, 82, bos)
            Base64.encodeToString(bos.toByteArray(), Base64.NO_WRAP)
        }
        lastShot = Shot(scale, crop.left, crop.top, pxPerCss)
        val what = if (ref.isNotEmpty()) "元素 $ref 的截图" else "可见区域截图"
        return CallResult(true, "$what，$ow×$oh 像素（${tab.title.ifBlank { "无标题" }} — ${tab.url}）。click / hover 的 x、y 坐标按这张图的像素给。", image = b64)
    }

    /** 还没截过图时按当前视图算（截图 = 整个可见区域） */
    private suspend fun currentShot(tab: BrowserTab): Shot {
        val wv = tab.webView
        val st = exec(tab, "state", JsonObject(emptyMap()), 5_000L)
        val vw = (st["viewport"] as? JsonObject)?.d("width") ?: 0.0
        val pxPerCss = if (vw > 0 && wv.width > 0) wv.width / vw else context.resources.displayMetrics.density.toDouble()
        return Shot(BrowserLogic.shotSize(wv.width, wv.height).third, 0, 0, pxPerCss)
    }

    // ---------------- 授权、等待、注入脚本 ----------------

    private suspend fun ensureAllowed(sid: String, site: String): Boolean {
        if (grants.allowed(sid, site)) return true
        val p = PermissionPrompt(site, sid, CompletableDeferred())
        prompt = p
        val g = try {
            withTimeoutOrNull(BrowserLogic.PERMISSION_WAIT_MS) { p.answer.await() } ?: Grant.Deny
        } finally {
            if (prompt === p) prompt = null
        }
        when (g) {
            Grant.Once -> grants.grantCall(site)
            Grant.Session -> grants.grantSession(sid, site)
            Grant.Always -> app.store.update { s -> if (site in s.browserSites) s else s.copy(browserSites = s.browserSites + site) }
            Grant.Deny -> return false
        }
        return true
    }

    /** 动作之后：等导航（若有）加载完、处理被拦下的跨站跳转、等页面稳定 */
    private suspend fun afterAction(tab: BrowserTab, sid: String, gen: Int, startWait: Long = 400L) {
        awaitLoad(tab, gen, startWait)
        repeat(5) {
            // 点击可能开了新标签页：被拦下的导航在原标签或新标签上
            val bt = listOfNotNull(tab, currentTab).firstOrNull { it.blockedNav != null } ?: return@repeat
            val u = bt.blockedNav ?: return@repeat
            val post = bt.blockedPost
            bt.blockedNav = null
            val s = BrowserLogic.site(u)
            if (ensureAllowed(sid, s)) {
                if (post) {
                    notes += "用户已允许访问 $s，但刚才提交的表单已被拦下，请重新操作一次"
                } else {
                    val g = bt.navGen
                    bt.webView.loadUrl(u)
                    awaitLoad(bt, g, 2_000L)
                }
            } else {
                notes += "页面要跳转到 $s，用户没有允许，已停在原页面"
            }
        }
        val t = currentTab ?: tab
        if (dialog == null) exec(t, "settle", buildJsonObject { put("max", 3000) }, 5_000L)
    }

    private suspend fun awaitLoad(tab: BrowserTab, gen: Int, startWait: Long) {
        val s0 = System.currentTimeMillis()
        while (tab.navGen == gen && !tab.loading && System.currentTimeMillis() - s0 < startWait) delay(50)
        if (tab.navGen == gen && !tab.loading) return
        val s1 = System.currentTimeMillis()
        while (tab.loading && dialog == null) {
            if (System.currentTimeMillis() - s1 > BrowserLogic.LOAD_WAIT_MS) {
                notes += "页面 30 秒还没加载完，下面是目前的内容"
                return
            }
            delay(100)
        }
    }

    private suspend fun snapshotText(tab: BrowserTab): String {
        val r = exec(tab, "snapshot", buildJsonObject { put("max_chars", 8000) })
        return r.s("text")
    }

    private suspend fun evalJs(wv: WebView, js: String, timeout: Long = 3_000L): String? = withTimeoutOrNull(timeout) {
        suspendCancellableCoroutine { cont -> wv.evaluateJavascript(js) { v -> if (cont.isActive) cont.resume(v) } }
    }

    private suspend fun ensureAgent(tab: BrowserTab) {
        if (evalJs(tab.webView, "typeof window.__limonAgent==='object'") == "true") return
        evalJs(tab.webView, "$agentJs\n;true", 5_000L)
    }

    /** 调注入脚本的一个命令，拿 JSON 结果（`run(json, id)` + LimonBridge.result 送回） */
    private suspend fun exec(tab: BrowserTab, cmd: String, args: JsonObject, timeout: Long = 25_000L): JsonObject {
        dialog?.let { return err("页面有一个弹窗还没处理：${it.describe()}，请先用 browser_dialog 处理") }
        ensureAgent(tab)
        val id = UUID.randomUUID().toString()
        val d = CompletableDeferred<String>()
        pending[id] = d
        val json = buildJsonObject { put("cmd", cmd); put("args", args) }.toString()
        val gen = tab.navGen
        tab.webView.evaluateJavascript("window.__limonAgent?window.__limonAgent.run(${q(json)},${q(id)}):false") { v ->
            if (v != "true") pending.remove(id)?.complete(errJson("页面还没准备好，请稍后重试"))
        }
        val start = System.currentTimeMillis()
        try {
            while (!d.isCompleted) {
                dialog?.let { return okJson("页面弹出了${it.describe()}") }
                if (tab.navGen != gen) return okJson("已执行，页面开始跳转")
                if (System.currentTimeMillis() - start > timeout) return err("页面没有响应（${timeout / 1000} 秒）")
                delay(40)
            }
            return runCatching { LimonJson.parseToJsonElement(d.await()).jsonObject }.getOrElse { err("页面返回的结果格式不对") }
        } finally {
            pending.remove(id)
        }
    }

    private fun resolveDialog(accept: Boolean, text: String?) {
        val d = dialog ?: return
        d.timeout?.cancel()
        dialog = null
        if (accept) {
            if (d.promptResult != null) d.promptResult.confirm(text ?: d.defaultValue) else d.result.confirm()
        } else {
            d.result.cancel()
        }
    }

    private fun showDialog(kind: String, message: String?, def: String?, result: JsResult, promptResult: JsPromptResult?): Boolean {
        if (dialog != null) {
            result.cancel()
            return true
        }
        val d = PendingDialog(kind, message.orEmpty(), def.orEmpty(), result, promptResult)
        dialog = d
        d.timeout = app.scope.launch {
            delay(BrowserLogic.DIALOG_WAIT_MS)
            if (dialog === d) resolveDialog(false, null)
        }
        return true
    }

    private fun ensureLaidOut(wv: WebView) {
        if (wv.width > 0 && wv.height > 0) return
        val dm = context.resources.displayMetrics
        wv.measure(View.MeasureSpec.makeMeasureSpec(dm.widthPixels, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(dm.heightPixels, View.MeasureSpec.EXACTLY))
        wv.layout(0, 0, dm.widthPixels, dm.heightPixels)
    }

    // ---------------- WebView ----------------

    private fun tabOf(v: WebView?): BrowserTab? = tabs.firstOrNull { it.webView === v }

    private fun createWebView(): WebView {
        val wv = WebView(MutableContextWrapper(context))
        // 独立配置必须在其他任何调用之前设
        if (profileIsolated) {
            ProfileStore.getInstance().getOrCreateProfile(PROFILE)
            WebViewCompat.setProfile(wv, PROFILE)
        }
        wv.layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        wv.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            @Suppress("DEPRECATION")
            databaseEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            setSupportMultipleWindows(true)
            javaScriptCanOpenWindowsAutomatically = true
            mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
            useWideViewPort = true
            loadWithOverviewMode = true
            builtInZoomControls = true
            displayZoomControls = false
            setSupportZoom(true)
        }
        cookieManager().also {
            it.setAcceptCookie(true)
            it.setAcceptThirdPartyCookies(wv, true)
        }
        wv.addJavascriptInterface(object {
            @JavascriptInterface
            fun result(id: String, json: String) {
                main.post { pending.remove(id)?.complete(json) }
            }
        }, "LimonBridge")
        if (docStartScript) {
            runCatching { WebViewCompat.addDocumentStartJavaScript(wv, agentJs, setOf("*")) }
        }
        wv.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                if (!request.isForMainFrame) return false
                val u = request.url.toString()
                if (!BrowserLogic.allowedUrl(u)) {
                    if (aiDriving) notes += "页面要打开不支持的地址（${request.url.scheme}:），已拒绝"
                    return true
                }
                val a = active
                if (a != null && !takeover && !grants.allowed(a.sessionId, BrowserLogic.site(u))) {
                    tabOf(view)?.let { it.blockedNav = u; it.blockedPost = false }
                    return true
                }
                return false
            }

            override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) {
                val t = tabOf(view) ?: return
                t.loading = true
                t.navGen++
                url?.let { t.url = it }
                val a = active
                val u = url.orEmpty()
                // 兜底：表单 POST 之类不经过 shouldOverrideUrlLoading 的跨站跳转
                if (a != null && !takeover && BrowserLogic.allowedUrl(u) && !grants.allowed(a.sessionId, BrowserLogic.site(u))) {
                    view.stopLoading()
                    t.blockedNav = u
                    t.blockedPost = true
                    t.loading = false
                    return
                }
                if (!docStartScript) view.evaluateJavascript(agentJs, null)
            }

            override fun onPageFinished(view: WebView, url: String?) {
                val t = tabOf(view) ?: return
                t.loading = false
                t.progress = 100
                (view.url ?: url)?.let { t.url = it }
                view.title?.let { t.title = it }
                t.canBack = view.canGoBack()
                t.canForward = view.canGoForward()
            }

            override fun doUpdateVisitedHistory(view: WebView, url: String?, isReload: Boolean) {
                val t = tabOf(view) ?: return
                url?.let { t.url = it }
                t.canBack = view.canGoBack()
                t.canForward = view.canGoForward()
            }

            override fun onRenderProcessGone(view: WebView, detail: android.webkit.RenderProcessGoneDetail?): Boolean {
                val i = tabs.indexOfFirst { it.webView === view }
                if (i >= 0) closeTab(i) else view.destroy()
                if (aiDriving) notes += "网页的渲染进程崩溃了，这个标签页已关闭"
                return true
            }
        }
        wv.webChromeClient = object : WebChromeClient() {
            override fun onProgressChanged(view: WebView, newProgress: Int) {
                tabOf(view)?.progress = newProgress
            }

            override fun onReceivedTitle(view: WebView, title: String?) {
                tabOf(view)?.title = title.orEmpty()
            }

            override fun onJsAlert(view: WebView, url: String?, message: String?, result: JsResult): Boolean =
                showDialog("alert", message, null, result, null)

            override fun onJsConfirm(view: WebView, url: String?, message: String?, result: JsResult): Boolean =
                showDialog("confirm", message, null, result, null)

            override fun onJsPrompt(view: WebView, url: String?, message: String?, defaultValue: String?, result: JsPromptResult): Boolean =
                showDialog("prompt", message, defaultValue, result, result)

            override fun onJsBeforeUnload(view: WebView, url: String?, message: String?, result: JsResult): Boolean {
                result.confirm()
                return true
            }

            override fun onCreateWindow(view: WebView, isDialog: Boolean, isUserGesture: Boolean, resultMsg: Message): Boolean {
                val t = newTab() ?: run {
                    if (aiDriving) notes += "页面要打开新窗口，但标签页已满 ${BrowserLogic.MAX_TABS} 个"
                    return false
                }
                (resultMsg.obj as? WebView.WebViewTransport)?.webView = t.webView
                resultMsg.sendToTarget()
                return true
            }

            override fun onCloseWindow(window: WebView) {
                val i = tabs.indexOfFirst { it.webView === window }
                if (i >= 0) closeTab(i)
            }

            override fun onShowFileChooser(webView: WebView, filePathCallback: ValueCallback<Array<Uri>>, fileChooserParams: FileChooserParams): Boolean {
                if (aiDriving) {
                    notes += "页面要选择文件上传：只能由用户自己在浏览器里操作，请让用户来选"
                    return false
                }
                return fileChooser?.invoke(fileChooserParams, filePathCallback) ?: false
            }
        }
        wv.setDownloadListener { url, ua, cd, mime, _ ->
            val name = URLUtil.guessFileName(url, cd, mime)
            if (aiDriving) notes += "页面触发了下载「$name」，已取消：模型不能下载文件，需要的话请用户自己下载"
            else userDownload(url, ua, mime, name)
        }
        ensureLaidOut(wv)
        return wv
    }

    private fun userDownload(url: String, ua: String?, mime: String?, name: String) {
        if (!url.startsWith("http://") && !url.startsWith("https://")) {
            toasts.tryEmit("这个文件不能在内置浏览器里下载")
            return
        }
        runCatching {
            val req = DownloadManager.Request(Uri.parse(url)).apply {
                cookieManager().getCookie(url)?.let { addRequestHeader("Cookie", it) }
                ua?.let { addRequestHeader("User-Agent", it) }
                mime?.let { setMimeType(it) }
                setTitle(name)
                setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
                if (Build.VERSION.SDK_INT >= 29) setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, name)
                else setDestinationInExternalFilesDir(context, Environment.DIRECTORY_DOWNLOADS, name)
            }
            (context.getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager).enqueue(req)
        }.onSuccess { toasts.tryEmit("开始下载 $name") }.onFailure { toasts.tryEmit("下载失败：${it.message ?: "未知原因"}") }
    }

    companion object {
        const val PROFILE = "limon-browser"

        val TITLES = mapOf(
            "navigate" to "打开网页", "tabs" to "标签页", "snapshot" to "查看网页", "find" to "在网页里查找",
            "get_text" to "读取网页文字", "screenshot" to "网页截图", "click" to "点击网页", "type" to "在网页输入",
            "fill_form" to "填写表单", "select" to "网页下拉选择", "press_key" to "网页按键", "scroll" to "滚动网页",
            "hover" to "鼠标悬停", "wait_for" to "等待网页", "evaluate" to "在网页执行脚本", "console" to "网页控制台",
            "dialog" to "处理网页弹窗",
        )

        private fun fail(text: String) = CallResult(false, text)
        private fun q(s: String): String = JsonPrimitive(s).toString()
        private fun errJson(text: String) = buildJsonObject { put("ok", false); put("text", text) }.toString()
        private fun err(text: String) = buildJsonObject { put("ok", false); put("text", text) }
        private fun okJson(text: String) = buildJsonObject { put("ok", true); put("text", text) }
        private fun fmt(d: Double): String = if (d == d.toLong().toDouble()) d.toLong().toString() else "%.1f".format(d)

        private fun JsonObject.s(k: String): String = (this[k] as? JsonPrimitive)?.contentOrNull ?: ""
        private fun JsonObject.b(k: String): Boolean = (this[k] as? JsonPrimitive)?.booleanOrNull ?: false
        private fun JsonObject.d(k: String): Double? = (this[k] as? JsonPrimitive)?.doubleOrNull
        private fun JsonObject.i(k: String): Int? = (this[k] as? JsonPrimitive)?.doubleOrNull?.toInt()
        private fun JsonObject.ok(): Boolean = b("ok")
    }
}
