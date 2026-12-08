package cn.lemonit.limon.data

import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.ui.sessions.groupSessions
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 接口 JSON 解析（结构照 crates/limon-proto/src/api.rs 的 serde 输出）。 */
class JsonTest {
    @Test
    fun messageKeepsUiFields() {
        // 组件消息与作答后的用户消息：ui / ui_answer 以及不认识的字段都要原样交给渲染器
        val json = """[{"id":"m1","session_id":"s","seq":3,"role":"tool","tool_name":"show_ui","text":"已显示",
            "ui":{"id":"ui_1","key":"","component":{"type":"choice","options":[{"value":"wed","label":"周三下午"}]},"interactive":true,"answer":{"selected":["wed"],"other":""},"answer_text":"选了：周三下午","answered_at":5},
            "future_field":{"x":[1,2]},"created_at":1},
            {"id":"m2","seq":4,"role":"user","text":"选了：周三下午","ui_answer":{"ui_id":"ui_1","value":{"selected":["wed"],"other":""}},"created_at":2}]"""
        val src = LimonJson.parseToJsonElement(json).jsonArray
        val msgs = cn.lemonit.limon.data.Api.parseMessages(json)
        assertEquals(2, msgs.size)
        assertEquals(src[0], msgs[0].raw)
        assertEquals(src[1], msgs[1].raw)
        // 编码给渲染器（setMessages 的参数）后字段不丢
        val out = LimonJson.parseToJsonElement(kotlinx.serialization.json.JsonArray(msgs.map { it.raw }).toString()).jsonArray
        assertEquals("选了：周三下午", out[0].jsonObject["ui"]!!.jsonObject.str("answer_text"))
        assertEquals("ui_1", out[1].jsonObject["ui_answer"]!!.jsonObject.str("ui_id"))
        assertEquals(src, out)
    }

    @Test
    fun loginResults() {
        val a = LimonJson.decodeFromString<LoginResult>("""{"token":"lmn_x","user":{"id":"u1","username":"amy","display_name":"","email":"","role":"user","disabled":false},"must_change_password":true,"need_totp":false}""")
        assertEquals("lmn_x", a.token)
        assertEquals("amy", a.user?.shownName)
        assertTrue(a.mustChangePassword)
        val b = LimonJson.decodeFromString<LoginResult>("""{"must_change_password":false,"need_totp":true,"ticket":"t1"}""")
        assertTrue(b.needTotp)
        assertNull(b.token)
        assertEquals("t1", b.ticket)
    }

    @Test
    fun me() {
        val m = LimonJson.decodeFromString<Me>(
            """{"user":{"id":"u","username":"amy","display_name":"Amy","email":"a@b.c","role":"admin","disabled":false},
               "security":{"totp_enabled":true,"twofa_mode":"launch","launch_method":"biometric","lock_after_s":300,
               "biometric_keys":[{"id":"k1","label":"Pixel","created_at":1,"current_device":true}]},"locked":true,"must_change_password":false}""",
        )
        assertEquals("Amy", m.user.shownName)
        assertEquals("launch", m.security.twofaMode)
        assertTrue(m.locked)
        assertEquals("k1", m.security.biometricKeys.single { it.currentDevice }.id)
    }

    @Test
    fun sessionWithConfirmAndNulls() {
        val s = LimonJson.decodeFromString<Session>(
            """{"id":"s1","title":"磁盘","model":{"provider_id":"p","model_id":"m"},"permission":"confirm","workers":["w1"],"disabled_mcp":[],
               "status":"waiting_confirm","source":"task","task_id":null,"pinned":true,"created_at":1,"updated_at":2,"last_message_preview":"hi",
               "pending_confirm":{"id":"c1","kind":"danger","tool":"run_command","worker_id":"w1","summary":"rm -rf x","reason":"删除","expires_at":9},"user_id":"u"}""",
        )
        assertEquals("waiting_confirm", s.status)
        assertEquals("c1", s.pendingConfirm?.id)
        assertNull(s.taskId)
        assertEquals(ModelRef("p", "m"), s.model)
    }

    @Test
    fun reasoningEffortFields() {
        // 新服务器：模型带 efforts、会话带 reasoning_effort
        val models = LimonJson.decodeFromString<List<ModelInfo>>(
            """[{"provider_id":"p","provider_name":"P","model_id":"m1","name":"M1","vision":false,"context":0,"reasoning":true,"kind":"chat","efforts":["low","high","max"]},
               {"provider_id":"p","model_id":"m2","efforts":[]}]""",
        )
        assertEquals(listOf("low", "high", "max"), models[0].efforts)
        assertTrue(models[1].efforts.isEmpty())
        val s = LimonJson.decodeFromString<Session>("""{"id":"s1","model":{"provider_id":"p","model_id":"m1"},"reasoning_effort":"high"}""")
        assertEquals("high", s.reasoningEffort)
        // 老服务器：两个字段都不带
        val old = LimonJson.decodeFromString<List<ModelInfo>>("""[{"provider_id":"p","model_id":"m1","name":"M1"}]""")
        assertTrue(old[0].efforts.isEmpty())
        assertEquals("", LimonJson.decodeFromString<Session>("""{"id":"s1"}""").reasoningEffort)
    }

    @Test
    fun mcpFlattened() {
        val list = LimonJson.decodeFromString<List<McpServer>>(
            """[{"id":"m1","scope":"worker","worker_id":"w1","name":"fs","enabled":true,"trusted":false,"transport":"stdio","command":"npx",
                "args":["-y","x"],"env":[{"key":"TOKEN","value":"abcd••••"}],"cwd":"","url":"","headers":[],
                "status":{"state":"error","error":"spawn failed","tools":[{"name":"read","description":"读"}]}}]""",
        )
        val m = list.single()
        assertEquals("fs", m.name)
        assertEquals("abcd••••", m.env.single().value)
        assertEquals("spawn failed", m.status.error)
        assertEquals(1, m.status.tools.size)
    }

    @Test
    fun taskAndInput() {
        val t = LimonJson.decodeFromString<Task>(
            """{"id":"t1","name":"巡检","workers":[],"model":{"provider_id":"p","model_id":"m"},"prompt":"看看","permission":"readonly",
               "disabled_mcp":[],"schedule":{"kind":"interval","minutes":30},"missed":"skip","reuse_session":true,
               "notify":{"on_success":true,"on_failure":true},"enabled":false,"next_run_at":null,
               "last_run":{"id":"r","task_id":"t1","session_id":null,"started_at":1,"finished_at":2,"status":"skipped","summary":"","error":""},"created_at":3}""",
        )
        assertEquals("interval", t.schedule.kind)
        assertEquals(30L, t.schedule.minutes)
        assertEquals("skipped", t.lastRun?.status)
        // 编码：null 字段省略，schedule 的 kind 带上
        val input = TaskInput("x", emptyList(), ModelRef("p", "m"), "go", "full", emptyList(), Schedule(kind = "once", at = 5), "catch_up", false, TaskNotify(), true)
        val o = LimonJson.encodeToJsonElement(TaskInput.serializer(), input).jsonObject
        val sch = o["schedule"]!!.jsonObject
        assertEquals("\"once\"", sch["kind"].toString())
        assertEquals("5", sch["at"].toString())
        assertFalse(sch.containsKey("expr"))
        assertFalse(sch.containsKey("minutes"))
        assertTrue(o.containsKey("reuse_session"))
    }

    @Test
    fun messagesKeepRaw() {
        val list = Api.parseMessages(
            """[{"id":"a","session_id":"s","seq":1,"role":"user","text":"hi","reasoning":"","tool_calls":[],"tool_call_id":"","tool_name":"",
                 "ok":false,"attachments":[{"id":"f1","name":"a.png","mime":"image/png","size":3}],"model":null,"usage":null,"created_at":1},
                {"id":"b","session_id":"s","seq":2,"role":"assistant","text":"yo","queued":true,"extra_field":42}]""",
        )
        assertEquals(2, list.size)
        assertEquals("f1", list[0].attachments.single().id)
        assertTrue(list[1].queued)
        // 原样交给渲染器（包括不认识的字段）
        assertEquals("42", (list[1].raw as JsonObject)["extra_field"].toString())
    }

    @Test
    fun notifications() {
        val n = LimonJson.decodeFromString<NotificationList>(
            """{"items":[{"id":"n","kind":"confirm","title":"需要确认","body":"x","session_id":"s","task_id":null,"read":false,"created_at":1}],"unread":4}""",
        )
        assertEquals(4, n.unread)
        assertEquals("s", n.items.single().sessionId)
    }

    @Test
    fun mcpInputEncodesEverything() {
        val o = LimonJson.encodeToJsonElement(McpServerInput.serializer(), McpServerInput(name = "x", transport = "http", url = "https://a")).jsonObject
        assertEquals(setOf("name", "enabled", "trusted", "transport", "command", "args", "env", "cwd", "url", "headers"), o.keys)
    }

    @Test
    fun updateLatestEmpty() {
        val u = LimonJson.decodeFromString<UpdateLatest>("""{"version":null}""")
        assertNull(u.version)
        assertTrue(u.files.isEmpty())
    }

    @Test
    fun sortingAndGrouping() {
        val now = 1_000_000_000_000L
        val list = listOf(
            Session(id = "a", updatedAt = now - 10),
            Session(id = "b", updatedAt = now - 5, pinned = true),
            Session(id = "c", updatedAt = now - 1),
            Session(id = "d", updatedAt = now - 30L * 86400_000),
        )
        assertEquals(listOf("b", "c", "a", "d"), AppModel.sortSessions(list).map { it.id })
        val g = groupSessions(list, now)
        assertEquals("置顶", g.first().first)
        assertEquals(listOf("b"), g.first().second.map { it.id })
        assertEquals("更早", g.last().first)
    }

    @Test
    fun history() {
        var h = emptyList<String>()
        for (i in 1..7) h = Store.pushHistory(h, "h$i")
        assertEquals(listOf("h7", "h6", "h5", "h4", "h3"), h)
        assertEquals(listOf("h5", "h7", "h6", "h4", "h3"), Store.pushHistory(h, "h5"))
    }

    @Test
    fun urlEncoding() {
        assertEquals("a%20b%2Fc", Api.enc("a b/c"))
    }
}
