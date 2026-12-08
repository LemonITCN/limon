package cn.lemonit.limon.core

import cn.lemonit.limon.backend.ApiException
import cn.lemonit.limon.backend.Core
import cn.lemonit.limon.backend.EventSink
import cn.lemonit.limon.data.Api
import cn.lemonit.limon.data.LimonJson
import cn.lemonit.limon.data.AgentInput
import cn.lemonit.limon.data.Capabilities
import cn.lemonit.limon.data.FileRef
import cn.lemonit.limon.data.McpServerInput
import cn.lemonit.limon.data.SkillInput
import cn.lemonit.limon.data.TaskInput
import cn.lemonit.limon.data.TaskNotify
import cn.lemonit.limon.data.str
import cn.lemonit.limon.util.Plan
import cn.lemonit.limon.util.Schedules
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList

/**
 * 对真服务器走一遍客户端用到的接口（真内核 + Api 层）。只在给了环境变量时运行：
 *   LIMON_E2E_SERVER=127.0.0.1:18543#sha256-…  LIMON_E2E_USER=alice  LIMON_E2E_PASS=…
 * 服务器要有一个能用的模型（scripts/fake_llm.py 假模型即可）。准备方法照 scripts/e2e.py。
 */
class ServerE2eTest {
    private val server = System.getenv("LIMON_E2E_SERVER")
    private val user = System.getenv("LIMON_E2E_USER")
    private val pass = System.getenv("LIMON_E2E_PASS")

    @Test
    fun clientFlow() = runBlocking {
        assumeTrue(!server.isNullOrBlank() && !user.isNullOrBlank() && !pass.isNullOrBlank())
        System.getProperty("limon.hostLibDir")?.let { dir ->
            File(dir).listFiles()?.firstOrNull { it.name.startsWith("liblimon_client.") && (it.name.endsWith(".dylib") || it.name.endsWith(".so")) }
                ?.let { System.setProperty("uniffi.component.limon_client.libraryOverride", it.absolutePath) }
        }
        val api = Api(Core.create(Core.normalizeServerAddress(server!!), "android-test/0.1.0"))
        assertEquals("limon", api.info().product)

        // 密码错：中文原文
        try {
            api.login(user!!, "wrong-password-x", "test")
            error("错误密码应当失败")
        } catch (e: ApiException) {
            assertEquals("用户名或密码错误", e.message)
        }
        val r = api.login(user!!, pass!!, "JVM 测试")
        val token = assertNotNull(r.token).let { r.token!! }
        api.backend.setToken(token)

        if (r.mustChangePassword) {
            // 管理员建的账号首次登录要改密码；改之前其他接口都返回 password_change_required
            try {
                api.models()
                error("改密码前应当被拒绝")
            } catch (e: ApiException) {
                assertEquals("password_change_required", e.code)
            }
            api.changePassword(pass!!, pass + "-new")
        }
        val me = api.me()
        assertEquals(user, me.user.username)
        val tokens = api.tokens()
        assertTrue(tokens.any { it.current && it.deviceName == "JVM 测试" })
        val models = api.models()
        assertTrue("服务器上要有可用模型", models.isNotEmpty())
        val chat = models.first { it.kind == "chat" }
        api.workers()
        api.notifyPrefs().let { api.putNotifyPrefs(it) }

        // 私有 MCP（只能 HTTP；服务器拒绝内网地址时返回中文原因也算通过）
        try {
            val m = api.addMyMcp(McpServerInput(name = "测试", transport = "http", url = "https://example.com/mcp"))
            assertTrue(api.myMcp().any { it.id == m.id })
            api.deleteMyMcp(m.id)
        } catch (e: ApiException) {
            assertTrue(e.message!!.isNotBlank())
        }

        // 事件流 + 会话
        val events = CopyOnWriteArrayList<String>()
        val finished = CompletableDeferred<Unit>()
        val connected = CompletableDeferred<Unit>()
        api.backend.connectEvents(object : EventSink {
            override fun onEvent(json: String) {
                events += json
                if (json.contains("\"run_finished\"")) finished.complete(Unit)
            }
            override fun onState(state: String) {
                if (state == "connected") connected.complete(Unit)
            }
        })
        withTimeout(15_000) { connected.await() }
        val s = api.createSession(chat.ref, "confirm", emptyList(), emptyList())
        api.backend.subscribe(s.id)
        val sent = api.sendMessage(s.id, "1+1 等于几", emptyList(), null)
        assertEquals("user", sent.role)
        withTimeout(60_000) { finished.await() }
        assertTrue(events.any { LimonJson.parseToJsonElement(it).jsonObject.str("type") == "event" })
        val msgs = api.messages(s.id, 0)
        assertTrue(msgs.any { it.role == "assistant" })
        val p = api.patchSession(s.id, title = "改个名", pinned = true)
        assertEquals("改个名", (p ?: api.session(s.id)).title)
        api.sessionMcp(s.id)
        assertTrue(api.sessions().any { it.id == s.id && it.pinned })

        // ---------- 交互组件 show_ui（docs/ui-components.md）：假模型对「帮我选个时间」出一道选择题 ----------
        val su = api.createSession(chat.ref, "confirm", emptyList(), emptyList())
        api.sendMessage(su.id, "帮我选个时间", emptyList(), null)
        suspend fun waitIdle() {
            withTimeout(60_000) {
                while (api.session(su.id).status !in setOf("idle", "error")) kotlinx.coroutines.delay(300)
            }
        }
        waitIdle()
        val comp = api.messages(su.id, 0).first { it.role == "tool" && it.raw["ui"] is JsonObject }
        val ui = comp.raw["ui"]!!.jsonObject
        assertEquals("choice", ui["component"]!!.jsonObject.str("type"))
        val uiId = ui.str("id")
        // 不存在的选项：服务器拒绝，返回中文原因（渲染器 uiAnswerFailed 显示这句）
        try {
            api.answerUi(su.id, uiId, buildJsonObject { put("selected", JsonArray(listOf(JsonPrimitive("fri")))) })
            error("不存在的选项应当被拒绝")
        } catch (e: ApiException) {
            assertTrue(e.message!!.isNotBlank())
        }
        api.answerUi(su.id, uiId, buildJsonObject { put("selected", JsonArray(listOf(JsonPrimitive("wed")))) })
        try {
            api.answerUi(su.id, uiId, buildJsonObject { put("selected", JsonArray(listOf(JsonPrimitive("thu")))) })
            error("同一个组件不能作答两次")
        } catch (e: ApiException) {
            assertTrue(e.message!!.isNotBlank())
        }
        waitIdle()
        val after = api.messages(su.id, 0)
        val answered = after.first { it.id == comp.id }.raw["ui"]!!.jsonObject
        assertEquals("选了：周三下午", answered.str("answer_text"))
        val um = after.first { it.role == "user" && it.raw["ui_answer"] is JsonObject }
        assertEquals(uiId, um.raw["ui_answer"]!!.jsonObject.str("ui_id"))
        assertEquals("选了：周三下午", um.text)
        api.deleteSession(su.id)

        // 附件
        val att = api.upload("a.txt", "text/plain", "hello".toByteArray())
        assertEquals("hello", String(api.backend.download("/api/attachments/${att.id}")))

        // 定时任务
        val input = TaskInput("测试任务", emptyList(), chat.ref, "说一句话", "readonly", emptyList(),
            Schedules.toSchedule(Plan.Weekly(setOf(1, 3), 9, 30), "Asia/Shanghai"), "skip", false, TaskNotify(true, true), false)
        val t = api.createTask(input)
        assertEquals("30 9 * * 1,3", t.schedule.expr)
        api.putTask(t.id, input.copy(name = "测试任务 2", schedule = Schedules.toSchedule(Plan.Interval(30), "")))
        assertEquals(30L, api.task(t.id).schedule.minutes)
        api.taskRuns(t.id)
        api.deleteTask(t.id)

        // ---------- 智能体、Skills、记忆、指令（docs/api.md 11） ----------
        val agent = api.createAgent(AgentInput(name = "测试智能体", icon = "languages", color = "orange", description = "e2e", prompt = "只说中文",
            capabilities = Capabilities(computer = false, web = false, draw = false, memory = true), examples = listOf("你好")))
        assertTrue(api.agents().any { it.id == agent.id && it.editable && it.name == "测试智能体" })
        api.putAgent(agent.id, AgentInput(name = "测试智能体 2", icon = "code", color = "green"))
        assertEquals("测试智能体 2", api.agent(agent.id).name)
        // 不认识的图标 / 颜色由服务器改成 bot / lemon（docs/platform.md 1.1）
        api.putAgent(agent.id, AgentInput(name = "测试智能体 2", icon = "no-such-icon", color = "#123456"))
        api.agent(agent.id).let { assertEquals("bot", it.icon); assertEquals("lemon", it.color) }
        val s2 = api.createSession(chat.ref, "full", emptyList(), emptyList(), agentId = agent.id, useMemory = false, contributeMemory = false)
        assertEquals(agent.id, s2.agentId)
        assertTrue(!s2.useMemory && !s2.contributeMemory)
        val s2p = api.patchSession(s2.id, useMemory = true) ?: api.session(s2.id)
        assertTrue(s2p.useMemory)
        // 联网搜索：新会话默认开，可在创建时关、再 PATCH 打开
        val sw = api.createSession(chat.ref, "full", emptyList(), emptyList(), webSearch = false)
        assertTrue(!sw.webSearch)
        val swp = api.patchSession(sw.id, webSearch = true) ?: api.session(sw.id)
        assertTrue(swp.webSearch)
        api.deleteSession(sw.id)
        // 翻页：before_seq
        val latest = api.messagesBefore(s.id, Long.MAX_VALUE, 1)
        assertEquals(1, latest.size)
        assertEquals(msgs.last().seq, latest.single().seq)
        val older = api.messagesBefore(s.id, latest.single().seq, 200)
        assertTrue(older.all { it.seq < latest.single().seq })

        val sk = api.createSkill(SkillInput(name = "e2e-skill", title = "测试", description = "测试用", body = "# 标题\n正文"))
        api.putSkillFile(sk.id, "docs/readme.md", "附件内容 ✓".toByteArray())
        val bin = ByteArray(300_000) { (it * 7 % 256).toByte() }
        api.putSkillFile(sk.id, "bin/data.bin", bin)
        assertEquals("附件内容 ✓", String(api.downloadSkillFile(sk.id, "docs/readme.md")))
        assertTrue(bin.contentEquals(api.downloadSkillFile(sk.id, "bin/data.bin")))
        assertEquals(setOf("docs/readme.md", "bin/data.bin"), api.skill(sk.id).files.map { it.path }.toSet())
        api.setSkillEnabled(sk.id, false)
        assertTrue(api.skills().any { it.id == sk.id && !it.enabled })
        val zip = api.exportSkill(sk.id)
        assertTrue(zip.size > 4 && zip[0] == 'P'.code.toByte() && zip[1] == 'K'.code.toByte())
        api.deleteSkill(sk.id)
        // 导入刚导出的 zip：同名同附件
        val imported = api.skill(api.importSkill(zip))
        assertEquals("e2e-skill", imported.name)
        assertEquals(2, imported.files.size)
        api.deleteSkill(imported.id)
        val sk2 = api.createSkill(SkillInput(name = "e2e-skill", description = "再建一个"))
        api.putSkillFile(sk2.id, "a.txt", "x".toByteArray())
        api.deleteSkillFile(sk2.id, "a.txt")
        assertTrue(api.skill(sk2.id).files.isEmpty())
        api.deleteSkill(sk2.id)

        val ms = api.memorySettings()
        api.putMemorySettings(!ms.auto, ms.background)
        assertEquals(!ms.auto, api.memorySettings().auto)
        val mem = api.createMemory("feedback", "删除前先确认", "批量删除前先列清单", agent.id, false)
        api.putMemory(mem.id, pinned = true, agentId = "")
        val mems = api.memories(type = "feedback")
        assertTrue(mems.any { it.id == mem.id && it.pinned && it.agentId.isNullOrEmpty() && it.source == "manual" })
        assertTrue(api.memories(q = "清单").any { it.id == mem.id })
        api.deleteMemory(mem.id)
        api.createMemory("user", "在上海", "", null, false)
        api.clearMemories()
        assertTrue(api.memories().isEmpty())
        api.putInstructions("回答尽量简短")
        assertEquals("回答尽量简短", api.instructions())
        api.deleteSession(s2.id)
        api.deleteAgent(agent.id)

        // ---------- worker 文件、refs、附件存到电脑（docs/api.md 12） ----------
        val dir = System.getenv("LIMON_E2E_DIR")
        val w = api.workers().firstOrNull { it.online }
        if (dir != null && w != null) {
            val drives = api.workerFs(w.id, "")
            assertTrue(drives.path.isEmpty() && drives.entries.any { it.isDrive })
            val l = api.workerFs(w.id, dir)
            assertTrue(l.entries.any { it.name == "hello.txt" && !it.isDir && it.size > 0 })
            assertTrue(l.entries.any { it.name == "sub" && it.isDir })
            val s3 = api.createSession(chat.ref, "full", emptyList(), emptyList())
            val progress = CopyOnWriteArrayList<Long>()
            val big = api.upload("e2e.bin", "application/octet-stream", ByteArray(3 * 1024 * 1024) { (it % 251).toByte() }) { sent, _ -> progress += sent }
            assertTrue("上传应当有进度回调", progress.isNotEmpty() && progress.last() == 3L * 1024 * 1024)
            assertTrue(api.me().maxUploadMb > 0)
            val m3 = api.sendMessage(s3.id, "看看这个文件", listOf(big.id), null, listOf(FileRef(w.id, "$dir/hello.txt", false)), w.id)
            assertEquals("user", m3.role)
            // 引用的电脑自动加入会话
            assertTrue(w.id in api.session(s3.id).workers)
            // 转存结果写进消息的 delivered（可能稍后才完成）
            var delivered = false
            repeat(60) {
                if (!delivered) {
                    val um = api.messages(s3.id, 0).firstOrNull { it.id == m3.id }
                    val d = um?.raw?.get("delivered")
                    if (d != null && d.toString().contains("\"ok\":true")) delivered = true else kotlinx.coroutines.delay(500)
                }
            }
            assertTrue("附件应当存到了 worker", delivered)
            api.deleteSession(s3.id)
        }

        api.notifications().let { api.markAllRead() }
        api.latestUpdate()
        api.deleteSession(s.id)
        api.backend.disconnectEvents()
        api.logout()
        try {
            api.me()
            error("注销后应当 401")
        } catch (e: ApiException) {
            assertEquals("unauthorized", e.code)
        }
    }
}
