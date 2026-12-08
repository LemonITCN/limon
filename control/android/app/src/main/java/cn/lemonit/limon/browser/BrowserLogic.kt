package cn.lemonit.limon.browser

import java.net.URI

/** 内置浏览器里不依赖安卓的规则（docs/browser.md 3），单元测试直接测。 */
object BrowserLogic {
    const val MAX_TABS = 8
    const val SHOT_MAX = 1280
    const val PERMISSION_WAIT_MS = 5 * 60 * 1000L
    const val DIALOG_WAIT_MS = 60 * 1000L
    const val LOAD_WAIT_MS = 30 * 1000L

    /** 只允许 http / https / about:blank */
    fun allowedUrl(url: String): Boolean {
        val u = url.trim()
        if (u == "about:blank") return true
        val scheme = u.substringBefore(':', "").lowercase()
        return (scheme == "http" || scheme == "https") && host(u).isNotEmpty()
    }

    fun host(url: String): String = runCatching { URI(url.trim()).host?.lowercase().orEmpty() }.getOrDefault("")

    /** 授权用的「网站」：主机名去掉 www.；about:blank 等没有主机的返回空串（不用授权） */
    fun site(url: String): String {
        val h = host(url).trimEnd('.')
        return if (h.startsWith("www.")) h.removePrefix("www.") else h
    }

    /** 地址栏输入 → 网址：没写协议补 https://。不合法返回 null。 */
    fun fromAddressBar(input: String): String? {
        val t = input.trim()
        if (t.isEmpty()) return null
        if (t == "about:blank") return t
        val lower = t.lowercase()
        if (lower.startsWith("http://") || lower.startsWith("https://")) return t.takeIf { allowedUrl(it) }
        if (Regex("^[a-z][a-z0-9+.-]*:").containsMatchIn(lower) && !Regex("^[^/]+:\\d+").containsMatchIn(lower)) return null
        if (t.any { it.isWhitespace() }) return null
        return "https://$t".takeIf { allowedUrl(it) }
    }

    /** 工具名 → 注入脚本命令名 */
    fun agentCmd(tool: String): String = when (tool) {
        "get_text" -> "text"
        "fill_form" -> "fill"
        "press_key" -> "press"
        else -> tool
    }

    /** 做完要回快照的写操作 */
    val WRITE_TOOLS = setOf("click", "type", "fill_form", "select", "press_key", "hover", "scroll")

    /** 截图缩放：长边不超过 [max]，返回 (宽, 高, 缩放比 = 截图像素 / 视图像素) */
    fun shotSize(w: Int, h: Int, max: Int = SHOT_MAX): Triple<Int, Int, Double> {
        if (w <= 0 || h <= 0) return Triple(0, 0, 1.0)
        val longSide = maxOf(w, h)
        val s = if (longSide > max) max.toDouble() / longSide else 1.0
        return Triple(maxOf(1, (w * s).toInt()), maxOf(1, (h * s).toInt()), s)
    }

    /** 截图像素 → 页面 CSS 像素：[shotScale] 是截图像素 / 视图物理像素，[density] 是物理像素 / CSS 像素 */
    fun shotToCss(v: Double, shotScale: Double, density: Double): Double =
        v / (if (shotScale > 0) shotScale else 1.0) / (if (density > 0) density else 1.0)

    /** 标签列表文字：「[编号] 标题 — 网址（当前）」，编号从 1 开始 */
    fun tabsText(tabs: List<Pair<String, String>>, current: Int): String =
        if (tabs.isEmpty()) "没有打开的标签页"
        else tabs.mapIndexed { i, (title, url) ->
            "[${i + 1}] ${title.ifBlank { "（无标题）" }} — ${url.ifBlank { "about:blank" }}" + if (i == current) "（当前）" else ""
        }.joinToString("\n")
}

/** 逐站授权的选项 */
enum class Grant { Once, Session, Always, Deny }

/** 授权表：「一直允许」存本机（由外部持久化），「本会话」按 session_id 存内存。 */
class SiteGrants(private val always: () -> Collection<String>) {
    private val session = HashMap<String, MutableSet<String>>()
    /** 「仅这次」：只在当前这一步（browser_call）内有效 */
    private val call = HashSet<String>()

    @Synchronized
    fun allowed(sessionId: String?, site: String): Boolean {
        if (site.isEmpty()) return true
        if (site in always() || site in user) return true
        if (session[sessionId.orEmpty()]?.contains(site) == true) return true
        return site in call
    }

    @Synchronized
    fun grantCall(site: String) { call += site }

    /** 一步做完：「仅这次」的授权作废 */
    @Synchronized
    fun endCall() = call.clear()

    @Synchronized
    fun grantSession(sessionId: String?, site: String) {
        if (site.isNotEmpty()) session.getOrPut(sessionId.orEmpty()) { HashSet() } += site
    }

    /** 用户自己在地址栏打开的网站：浏览器整个 App 共用，本次运行期间对所有会话都算已授权 */
    private val user = HashSet<String>()

    @Synchronized
    fun grantUser(site: String) {
        if (site.isNotEmpty()) user += site
    }

    @Synchronized
    fun clear() {
        user.clear()
        session.clear()
        call.clear()
    }
}
