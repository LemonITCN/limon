package cn.lemonit.limon.app

import cn.lemonit.limon.data.LimonJson
import cn.lemonit.limon.data.str
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put

/**
 * 与对话渲染器（renderer.html，docs/renderer.md）的桥。只有一个网页视图，各会话页轮流接管它：
 * 当前接管的会话页设 [handler]，网页发来的消息交给它；宿主调用 `window.limon.<方法>(…)` 前等网页 `ready`。
 * 纯 Kotlin，不依赖 WebView（[evaluate] 由网页视图那边提供），单元测试可直接用。
 */
class RendererBridge {
    /** 执行一段 JS（网页视图设置；主线程调用） */
    var evaluate: ((String) -> Unit)? = null

    var ready: Boolean = false
        private set

    private val pending = ArrayList<String>()

    /** 当前接管网页的会话页 */
    var handler: ((JsonObject) -> Unit)? = null

    /** 网页 ready 时回调（会话页据此重新灌数据） */
    var onReady: (() -> Unit)? = null

    var theme: JsonObject = theme(dark = false, compact = true)
        private set

    /** 网页发来的一条消息（JSON 字符串，主线程）。 */
    fun receive(json: String) {
        val o = runCatching { LimonJson.parseToJsonElement(json).jsonObject }.getOrNull() ?: return
        if (o.str("type") == "ready") {
            ready = true
            run("setTheme", theme)
            pending.forEach { evaluate?.invoke(it) }
            pending.clear()
            onReady?.invoke()
            return
        }
        handler?.invoke(o)
    }

    /** 网页重新加载（视图重建）：之前排队的调用作废，等新的 ready。 */
    fun reset() {
        ready = false
        pending.clear()
    }

    fun setTheme(dark: Boolean, compact: Boolean, fontSize: Int = 15) {
        val t = theme(dark, compact, fontSize)
        if (t == theme) return
        theme = t
        if (ready) run("setTheme", t)
    }

    /** 调用 `window.limon.<method>(args…)`；没 ready 时排队。 */
    fun run(method: String, vararg args: JsonElement) {
        val js = script(method, *args)
        if (ready) evaluate?.invoke(js) else pending += js
    }

    companion object {
        fun theme(dark: Boolean, compact: Boolean, fontSize: Int = 15): JsonObject = buildJsonObject {
            put("dark", dark)
            put("platform", "android")
            put("fontSize", fontSize)
            put("compact", compact)
        }

        /** 拼出调用脚本：参数用 JSON 序列化后直接拼进去（JSON 是合法的 JS 字面量）。 */
        fun script(method: String, vararg args: JsonElement): String {
            val a = args.joinToString(",") { LimonJson.encodeToString(JsonElement.serializer(), it).replace("\u2028", "\\u2028").replace("\u2029", "\\u2029") }
            return "window.limon&&window.limon.$method($a);"
        }

        fun bool(b: Boolean): JsonElement = JsonPrimitive(b)
        fun str(s: String): JsonElement = JsonPrimitive(s)
    }
}
