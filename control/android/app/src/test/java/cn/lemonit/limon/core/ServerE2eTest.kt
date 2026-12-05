package cn.lemonit.limon.core

import cn.lemonit.limon.backend.ApiException
import cn.lemonit.limon.backend.Core
import cn.lemonit.limon.backend.EventSink
import cn.lemonit.limon.data.Api
import cn.lemonit.limon.data.LimonJson
import cn.lemonit.limon.data.McpServerInput
import cn.lemonit.limon.data.TaskInput
import cn.lemonit.limon.data.TaskNotify
import cn.lemonit.limon.data.str
import cn.lemonit.limon.util.Plan
import cn.lemonit.limon.util.Schedules
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.jsonObject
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
