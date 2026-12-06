package cn.lemonit.limon.app

import cn.lemonit.limon.ui.components.digitsOnly
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BridgeAndNavTest {
    @Test
    fun bridgeQueuesUntilReady() {
        val b = RendererBridge()
        val ran = mutableListOf<String>()
        b.evaluate = { ran += it }
        var readyCalls = 0
        b.onReady = { readyCalls++ }
        b.run("setBusy", JsonPrimitive(true))
        assertTrue(ran.isEmpty())
        b.receive("""{"type":"ready"}""")
        assertTrue(b.ready)
        assertEquals(1, readyCalls)
        assertTrue(ran[0].startsWith("window.limon&&window.limon.setTheme({"))
        assertEquals("window.limon&&window.limon.setBusy(true);", ran[1])
        b.run("setPendingConfirm", JsonNull)
        assertEquals("window.limon&&window.limon.setPendingConfirm(null);", ran.last())
        // 重新加载后要等新的 ready
        b.reset()
        b.run("clear")
        assertEquals(3, ran.size)
    }

    @Test
    fun bridgeScriptEscapesLineSeparators() {
        val s = RendererBridge.script("upsertMessage", buildJsonObject { put("text", "a b</script>\"") })
        assertFalse(s.contains(' '))
        assertTrue(s.contains("\\u2028"))
        assertTrue(s.contains("\\\""))
        assertEquals("window.limon&&window.limon.setMessages([],false);", RendererBridge.script("setMessages", JsonArray(emptyList()), JsonPrimitive(false)))
    }

    @Test
    fun bridgeRoutesMessagesToHandler() {
        val b = RendererBridge()
        val got = mutableListOf<String>()
        b.handler = { got += it["type"].toString() }
        b.receive("""{"type":"needImage","id":"x","thumb":true}""")
        b.receive("not json")
        assertEquals(listOf("\"needImage\""), got)
    }

    @Test
    fun themeChangeOnlyWhenDifferent() {
        val b = RendererBridge()
        val ran = mutableListOf<String>()
        b.evaluate = { ran += it }
        b.receive("""{"type":"ready"}""")
        ran.clear()
        b.setTheme(dark = false, compact = true)
        assertTrue(ran.isEmpty())
        b.setTheme(dark = true, compact = false)
        assertTrue(ran.single().contains("\"dark\":true"))
        assertTrue(ran.single().contains("\"platform\":\"android\""))
    }

    @Test
    fun codeInputDigits() {
        assertEquals("123456", digitsOnly(" 123 456 789"))
        assertEquals("12", digitsOnly("1a2"))
    }

    @Test
    fun dataUrlSniff() {
        assertTrue(ChatController.dataUrl(byteArrayOf(0x89.toByte(), 'P'.code.toByte(), 'N'.code.toByte(), 'G'.code.toByte(), 1, 2, 3, 4, 5)).startsWith("data:image/png;base64,"))
        assertTrue(ChatController.dataUrl(byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0)).startsWith("data:image/jpeg;base64,"))
        assertEquals("application/pdf", ChatController.mimeOf("报告.PDF"))
        assertEquals(3, ChatController.examples(true).size)
        assertEquals("看看这台电脑的磁盘空间", ChatController.examples(true)[0])
    }

    @Test
    fun uiAnswerFromRenderer() {
        // 渲染器 post 的消息：value 原样取出（任意结构）
        val o = cn.lemonit.limon.data.LimonJson.parseToJsonElement(
            """{"type":"uiAnswer","id":"ui_abc","value":{"values":{"city":"上海","days":2,"hotel":true,"tags":[]}}}""",
        ).jsonObject
        val (id, value) = ChatController.parseUiAnswer(o)!!
        assertEquals("ui_abc", id)
        assertEquals("""{"values":{"city":"上海","days":2,"hotel":true,"tags":[]}}""", value.toString())
        // 请求路径与请求体 {value}
        assertEquals("/api/sessions/s%201/ui/ui_abc/answer", cn.lemonit.limon.data.Api.uiAnswerPath("s 1", "ui_abc"))
        assertEquals("""{"value":{"values":{"city":"上海","days":2,"hotel":true,"tags":[]}}}""", cn.lemonit.limon.data.Api.uiAnswerBody(value).toString())
        // 缺 id 或缺 value 不处理
        assertEquals(null, ChatController.parseUiAnswer(buildJsonObject { put("type", "uiAnswer"); put("value", 1) }))
        assertEquals(null, ChatController.parseUiAnswer(buildJsonObject { put("type", "uiAnswer"); put("id", "ui_x") }))
        // 失败回调脚本
        assertEquals(
            """window.limon&&window.limon.uiAnswerFailed("ui_abc","这个选项不存在");""",
            RendererBridge.script("uiAnswerFailed", JsonPrimitive("ui_abc"), JsonPrimitive("这个选项不存在")),
        )
    }

    @Test
    fun assistantForRenderer() {
        assertEquals("""{"name":"Limon"}""", ChatController.assistantJson(null, null).toString())
        assertEquals("""{"name":"Limon"}""", ChatController.assistantJson("", null).toString())
        val a = cn.lemonit.limon.data.AgentDef(id = "a2", name = "翻译官", color = "blue")
        assertEquals("""{"name":"翻译官","color":"blue"}""", ChatController.assistantJson("a2", a).toString())
        // 智能体没取到：不能误显示成柠檬宝宝
        assertEquals("""{"name":"智能体","color":"lemon"}""", ChatController.assistantJson("gone", null).toString())
        assertEquals(
            """window.limon&&window.limon.setAssistant({"name":"Limon"});""",
            RendererBridge.script("setAssistant", ChatController.assistantJson(null, null)),
        )
    }
}
