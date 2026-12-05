package cn.lemonit.limon.screenshots

import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.app.ChatPlatform
import cn.lemonit.limon.app.Platform
import cn.lemonit.limon.backend.ApiException
import cn.lemonit.limon.backend.Backend
import cn.lemonit.limon.backend.CoreFunctions
import cn.lemonit.limon.backend.EventSink
import cn.lemonit.limon.data.LocalSettings
import cn.lemonit.limon.data.ModelRef
import cn.lemonit.limon.data.Notification
import cn.lemonit.limon.data.SecureBox
import cn.lemonit.limon.data.Store
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import java.io.File
import java.time.ZoneId
import java.time.ZonedDateTime

/** 截图用的假服务器：按「方法 路径」返回固定 JSON（结构同 docs/api.md）。 */
class FakeBackend(private val f: Fixtures) : Backend {
    override val serverAddress = "limon.example.com:8443#sha256-" + "ab".repeat(32)
    val calls = mutableListOf<String>()
    override fun setToken(token: String?) {}

    override suspend fun request(method: String, path: String, body: String?): String {
        calls += "$method $path"
        val p = path.substringBefore('?')
        return when {
            method == "GET" && p == "/api/me" -> f.me
            method == "POST" && p == "/api/auth/lock" -> "{}"
            method == "GET" && p == "/api/me/tokens" -> f.tokens
            method == "GET" && p == "/api/me/notify-prefs" -> """{"email":{"task_done":false,"task_failed":true,"confirm":true,"session_error":false}}"""
            method == "GET" && p == "/api/models" -> f.models
            method == "GET" && p == "/api/workers" -> f.workers
            method == "GET" && p.matches(Regex("/api/workers/[^/]+/mcp")) -> f.workerMcp
            method == "GET" && p == "/api/mcp" -> f.serverMcp
            method == "GET" && p == "/api/sessions" -> f.sessions
            method == "GET" && p.matches(Regex("/api/sessions/[^/]+/mcp")) -> f.sessionMcp
            method == "GET" && p.matches(Regex("/api/sessions/[^/]+/messages")) -> "[]"
            method == "GET" && p.startsWith("/api/sessions/") -> f.sessionJson(p.removePrefix("/api/sessions/"))
            method == "GET" && p == "/api/notifications" -> f.notifications
            method == "GET" && p == "/api/tasks" -> f.tasks
            method == "GET" && p.matches(Regex("/api/tasks/[^/]+/runs")) -> f.runs
            method == "GET" && p.startsWith("/api/tasks/") -> f.taskJson(p.removePrefix("/api/tasks/"))
            method == "GET" && p == "/api/info" -> """{"product":"limon","version":"0.1.42","time":0}"""
            method == "GET" && p == "/api/update/latest" -> """{"version":null}"""
            method == "POST" && p == "/api/me/totp/setup" -> """{"secret":"JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP","otpauth_url":"otpauth://totp/Limon:amy?secret=JBSWY3DPEHPK3PXP&issuer=Limon"}"""
            else -> throw ApiException(404, "not_found", "没有这个接口：$method $p")
        }
    }

    override suspend fun upload(fileName: String, mime: String, data: ByteArray) = """{"id":"att","name":"$fileName","mime":"$mime","size":${data.size}}"""
    override suspend fun download(path: String): ByteArray = ByteArray(0)
    override fun connectEvents(sink: EventSink) = sink.onState("connected")
    override fun disconnectEvents() {}
    override fun subscribe(sessionId: String) {}
    override fun unsubscribe(sessionId: String) {}
}

class FakeCore(private val f: Fixtures) : CoreFunctions {
    val backend = FakeBackend(f)
    override fun normalizeServerAddress(address: String) = address.trim()
    override fun unlockMessage(tokenId: String, nonce: String) = "limon-unlock-v1|$tokenId|$nonce".toByteArray()
    override fun coreVersion() = "0.1.42"
    override fun create(server: String, clientName: String): Backend = backend
}

class FakePlatform : Platform, ChatPlatform {
    override val deviceName = "Pixel 9"
    override val clientName = "android/0.1.42"
    override fun postNotification(n: Notification, unread: Long) {}
    override fun clearNotifications() {}
    override fun biometricAvailable() = true
    override fun deleteBiometricKey() {}
    override fun copy(text: String) {}
    override fun openLink(url: String) {}
    override fun share(name: String, mime: String, data: ByteArray) {}
    override fun toast(text: String) {}
}

object PlainBox : SecureBox {
    override fun encrypt(plain: String) = plain
    override fun decrypt(cipher: String) = cipher
}

/** 截图用的示例数据。时间都相对「现在」= 2026-12-05 15:30（上海）。 */
class Fixtures(twofaMode: String = "login", launchMethod: String = "totp") {
    val zone: ZoneId = ZoneId.of("Asia/Shanghai")
    val now: Long = ZonedDateTime.of(2026, 12, 5, 15, 30, 0, 0, zone).toInstant().toEpochMilli()
    private fun ago(min: Long) = now - min * 60_000

    val me = """{"user":{"id":"u1","username":"amy","display_name":"林艾米","email":"amy@example.com","role":"user","disabled":false},
        "security":{"totp_enabled":true,"twofa_mode":"$twofaMode","launch_method":"$launchMethod","lock_after_s":300,"biometric_keys":[]},
        "locked":false,"must_change_password":false}"""

    val tokens = """[{"id":"t1","device_name":"Pixel 9","platform":"android/0.1.42","last_ip":"10.0.0.8","last_seen":$now,"created_at":1,"current":true},
        {"id":"t2","device_name":"MacBook Pro","platform":"macos/0.1.42","last_ip":"10.0.0.3","last_seen":${ago(90)},"created_at":1,"current":false}]"""

    val models = """[{"provider_id":"go","provider_name":"Go 主账号","model_id":"kimi-k2","name":"Kimi K2","vision":false,"context":131072,"reasoning":false,"kind":"chat"},
        {"provider_id":"go","provider_name":"Go 主账号","model_id":"qwen3-vl","name":"Qwen3 VL","vision":true,"context":131072,"reasoning":true,"kind":"chat"},
        {"provider_id":"ark","provider_name":"方舟","model_id":"doubao-seed","name":"豆包 Seed 1.6","vision":true,"context":262144,"reasoning":true,"kind":"chat"},
        {"provider_id":"ark","provider_name":"方舟","model_id":"seedream","name":"Seedream 4","vision":false,"context":0,"reasoning":false,"kind":"image"}]"""

    val workers = """[{"id":"w1","name":"办公室 Mac","online":true,"hostname":"amy-mbp","os":"macos","arch":"aarch64","version":"0.1.42","has_gui":true,"max_permission":"full","last_seen":$now,"mcp_count":2},
        {"id":"w2","name":"家里台式机","online":false,"hostname":"DESKTOP-7Q2","os":"windows","arch":"x86_64","version":"0.1.40","has_gui":true,"max_permission":"confirm","last_seen":${ago(60 * 26)},"mcp_count":0},
        {"id":"w3","name":"构建服务器","online":true,"hostname":"build-01","os":"linux","arch":"x86_64","version":"0.1.42","has_gui":false,"max_permission":"readonly","last_seen":$now,"mcp_count":1}]"""

    val workerMcp = """[{"id":"m1","scope":"worker","worker_id":"w1","name":"filesystem","enabled":true,"trusted":false,"transport":"stdio","command":"npx","args":["-y","@modelcontextprotocol/server-filesystem","/Users/amy"],"env":[],"cwd":"","url":"","headers":[],"status":{"state":"connected","error":"","tools":[{"name":"read_file","description":""},{"name":"write_file","description":""}]}},
        {"id":"m2","scope":"worker","worker_id":"w1","name":"github","enabled":true,"trusted":true,"transport":"http","command":"","args":[],"env":[],"cwd":"","url":"https://api.githubcopilot.com/mcp/","headers":[{"key":"Authorization","value":"Bear••••"}],"status":{"state":"error","error":"401 Unauthorized: token expired","tools":[]}}]"""

    val serverMcp = """[{"id":"g1","scope":"global","name":"网页搜索","enabled":true,"trusted":true,"transport":"http","url":"https://search.internal/mcp","status":{"state":"connected","error":"","tools":[{"name":"search","description":""}]}},
        {"id":"g2","scope":"global","name":"公司知识库","enabled":true,"trusted":false,"transport":"stdio","status":{"state":"connecting","error":"","tools":[]}},
        {"id":"u1","scope":"user","name":"我的笔记","enabled":true,"trusted":false,"transport":"http","url":"https://notes.example.com/mcp","status":{"state":"connected","error":"","tools":[{"name":"find","description":""}]}}]"""

    val sessionMcp = """[{"id":"g1","scope":"global","name":"网页搜索","enabled":true,"status":{"state":"connected","error":"","tools":[]},"enabled_in_session":true},
        {"id":"m1","scope":"worker","worker_id":"w1","name":"filesystem","enabled":true,"status":{"state":"connected","error":"","tools":[]},"enabled_in_session":true},
        {"id":"m2","scope":"worker","worker_id":"w1","name":"github","enabled":true,"status":{"state":"error","error":"","tools":[]},"enabled_in_session":false}]"""

    private val sessionList = listOf(
        s("s1", "整理下载文件夹", "已把 132 个文件按类型移进 6 个子文件夹", ago(3), listOf("w1"), status = "running"),
        s("s2", "清理构建缓存", "要删除 /var/cache/build（12.4 GB），需要你确认", ago(40), listOf("w3"), status = "waiting_confirm", pinned = true),
        s("s3", "每日磁盘检查 · 12月5日 09:00", "三台电脑的磁盘空间都正常", ago(390), listOf("w1", "w2", "w3"), source = "task"),
        s("s4", "周报润色", "改好了，语气更正式一些，另外把第三段拆成了两段", ago(60 * 20)),
        s("s5", "截图看看屏幕", "worker 不在线", ago(60 * 24 * 3), listOf("w2"), status = "error"),
        s("s6", "解释 TCP 三次握手", "第一次握手：客户端发送 SYN…", ago(60 * 24 * 12)),
    )

    private fun s(id: String, title: String, preview: String, updated: Long, workers: List<String> = emptyList(), status: String = "idle", source: String = "chat", pinned: Boolean = false) =
        """{"id":"$id","title":"$title","model":{"provider_id":"go","model_id":"kimi-k2"},"permission":"confirm","workers":${workers.joinToString(",", "[", "]") { "\"$it\"" }},
        "disabled_mcp":["m2"],"status":"$status","source":"$source","pinned":$pinned,"created_at":$updated,"updated_at":$updated,"last_message_preview":"$preview"}"""

    val sessions = sessionList.joinToString(",", "[", "]")
    fun sessionJson(id: String) = sessionList.firstOrNull { it.contains("\"id\":\"$id\"") } ?: throw ApiException(404, "not_found", "会话不存在")

    val notifications = """{"items":[
        {"id":"n1","kind":"confirm","title":"需要确认：清理构建缓存","body":"构建服务器 上要删除 /var/cache/build（12.4 GB）","session_id":"s2","read":false,"created_at":${ago(40)}},
        {"id":"n2","kind":"task_done","title":"每日磁盘检查 已完成","body":"三台电脑的磁盘空间都正常","session_id":"s3","task_id":"t1","read":false,"created_at":${ago(390)}},
        {"id":"n3","kind":"session_error","title":"会话出错","body":"家里台式机 不在线","session_id":"s5","read":true,"created_at":${ago(60 * 24 * 3)}},
        {"id":"n4","kind":"task_failed","title":"同步照片 失败","body":"NAS 连接超时","session_id":null,"read":true,"created_at":${ago(60 * 24 * 40)}}],"unread":2}"""

    private val taskList = listOf(
        t("t1", "每日磁盘检查", """{"kind":"cron","expr":"0 9 * * *","tz":"Asia/Shanghai"}""", listOf("w1", "w2", "w3"), true, "success", ago(390), now + 17 * 3600_000),
        t("t2", "工作日站会提醒", """{"kind":"cron","expr":"45 9 * * 1,2,3,4,5","tz":"Asia/Shanghai"}""", emptyList(), true, "failed", ago(60 * 30), now + 66 * 3600_000),
        t("t3", "构建缓存巡检", """{"kind":"interval","minutes":30}""", listOf("w3"), false, "skipped", ago(80), null),
        t("t4", "年底备份", """{"kind":"once","at":${ZonedDateTime.of(2026, 12, 31, 22, 0, 0, 0, zone).toInstant().toEpochMilli()}}""", listOf("w1"), true, null, 0, null),
    )

    private fun t(id: String, name: String, schedule: String, workers: List<String>, enabled: Boolean, last: String?, lastAt: Long, next: Long?) =
        """{"id":"$id","name":"$name","workers":${workers.joinToString(",", "[", "]") { "\"$it\"" }},"model":{"provider_id":"go","model_id":"kimi-k2"},
        "prompt":"检查各台电脑的磁盘空间，低于 10% 的告诉我","permission":"readonly","disabled_mcp":[],"schedule":$schedule,"missed":"catch_up","reuse_session":false,
        "notify":{"on_success":false,"on_failure":true},"enabled":$enabled,"next_run_at":${next ?: "null"},
        "last_run":${if (last == null) "null" else """{"id":"r","task_id":"$id","session_id":"s3","started_at":$lastAt,"finished_at":$lastAt,"status":"$last","summary":"","error":""}"""},"created_at":1}"""

    val tasks = taskList.joinToString(",", "[", "]")
    fun taskJson(id: String) = taskList.firstOrNull { it.contains("\"id\":\"$id\"") } ?: throw ApiException(404, "not_found", "任务不存在")

    val runs = """[{"id":"r1","task_id":"t1","session_id":"s3","started_at":${ago(390)},"finished_at":${ago(388)},"status":"success","summary":"三台电脑的磁盘空间都正常","error":""},
        {"id":"r2","task_id":"t1","session_id":null,"started_at":${ago(390 + 1440)},"finished_at":${ago(389 + 1440)},"status":"failed","summary":"","error":"家里台式机 不在线"},
        {"id":"r3","task_id":"t1","session_id":null,"started_at":${ago(390 + 2880)},"finished_at":null,"status":"skipped","summary":"","error":""}]"""

    fun store(scope: CoroutineScope, dir: File, loggedIn: Boolean = true): Store {
        val ds = PreferenceDataStoreFactory.create(scope = CoroutineScope(Dispatchers.IO + SupervisorJob())) { File(dir, "limon-${System.nanoTime()}.preferences_pb") }
        val st = Store(ds, PlainBox, scope)
        st.update {
            LocalSettings(
                server = if (loggedIn) FakeBackend(this).serverAddress else "",
                username = "amy",
                tokenId = "t1",
                history = listOf("limon.example.com:8443#sha256-" + "ab".repeat(32), "192.168.1.20:8443#sha256-" + "cd".repeat(32)),
                lastModel = ModelRef("go", "kimi-k2"),
                lastWorkers = listOf("w1"),
                lastPermission = "confirm",
                lastUpdateCheck = Long.MAX_VALUE / 2,
            )
        }
        if (loggedIn) st.setToken("lmn_test")
        return st
    }
}

fun newApp(f: Fixtures, scope: CoroutineScope, dir: File, loggedIn: Boolean = true): AppModel =
    AppModel(f.store(scope, dir, loggedIn), FakeCore(f), FakePlatform(), scope)
