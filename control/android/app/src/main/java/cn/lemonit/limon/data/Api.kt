package cn.lemonit.limon.data

import cn.lemonit.limon.backend.Backend
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import java.net.URLEncoder

/** 服务器接口（docs/api.md），把 JSON 解析成数据类。 */
class Api(val backend: Backend) {
    private suspend inline fun <reified T> get(path: String): T = LimonJson.decodeFromString(backend.request("GET", path, null))

    private suspend fun send(method: String, path: String, body: JsonElement? = null): String =
        backend.request(method, path, body?.toString())

    // ---------------- 登录与账号 ----------------

    suspend fun login(username: String, password: String, deviceName: String): LoginResult =
        LimonJson.decodeFromString(
            send("POST", "/api/auth/login", buildJsonObject {
                put("username", username)
                put("password", password)
                put("device_name", deviceName)
                put("platform", "android")
            }),
        )

    suspend fun loginTotp(ticket: String, code: String): LoginResult =
        LimonJson.decodeFromString(send("POST", "/api/auth/login/totp", buildJsonObject { put("ticket", ticket); put("code", code) }))

    suspend fun logout() { send("POST", "/api/auth/logout") }
    suspend fun lock() { send("POST", "/api/auth/lock") }
    suspend fun unlock(code: String) { send("POST", "/api/auth/unlock", buildJsonObject { put("code", code) }) }

    /** → (nonce, 当前令牌 ID) */
    suspend fun unlockChallenge(): Pair<String, String> =
        LimonJson.parseToJsonElement(send("POST", "/api/auth/unlock/challenge")).jsonObject.let { it.str("nonce") to it.str("token_id") }

    suspend fun unlockBiometric(keyId: String, nonce: String, signatureB64: String) {
        send("POST", "/api/auth/unlock/biometric", buildJsonObject {
            put("key_id", keyId)
            put("nonce", nonce)
            put("signature", signatureB64)
        })
    }

    suspend fun me(): Me = get("/api/me")

    suspend fun patchMe(displayName: String? = null, email: String? = null) {
        send("PATCH", "/api/me", buildJsonObject {
            displayName?.let { put("display_name", it) }
            email?.let { put("email", it) }
        })
    }

    suspend fun changePassword(old: String, new: String) {
        send("POST", "/api/me/password", buildJsonObject { put("old_password", old); put("new_password", new) })
    }

    suspend fun totpSetup(): TotpSetup = LimonJson.decodeFromString(send("POST", "/api/me/totp/setup"))

    suspend fun totpEnable(code: String): List<String> =
        LimonJson.decodeFromString<RecoveryCodes>(send("POST", "/api/me/totp/enable", buildJsonObject { put("code", code) })).recoveryCodes

    suspend fun totpDisable(password: String, code: String) {
        send("POST", "/api/me/totp/disable", buildJsonObject { put("password", password); put("code", code) })
    }

    suspend fun putSecurity(mode: String, method: String, lockAfterS: Long) {
        send("PUT", "/api/me/security", buildJsonObject {
            put("twofa_mode", mode)
            put("launch_method", method)
            put("lock_after_s", lockAfterS)
        })
    }

    suspend fun addBiometricKey(publicKeyB64: String, label: String): String =
        LimonJson.parseToJsonElement(
            send("POST", "/api/me/biometric-keys", buildJsonObject { put("public_key", publicKeyB64); put("label", label) }),
        ).jsonObject.str("key_id")

    suspend fun deleteBiometricKey(id: String) { send("DELETE", "/api/me/biometric-keys/${enc(id)}") }

    /** 保存的网站账号（worker 内置浏览器填写登录信息时保存；不含密码） */
    suspend fun credentials(): List<SavedCredential> = get("/api/me/credentials")
    suspend fun deleteCredential(id: String) { send("DELETE", "/api/me/credentials/${enc(id)}") }

    suspend fun tokens(): List<TokenInfo> = get("/api/me/tokens")
    suspend fun revokeToken(id: String) { send("DELETE", "/api/me/tokens/${enc(id)}") }

    suspend fun notifyPrefs(): NotifyPrefs = get("/api/me/notify-prefs")
    suspend fun putNotifyPrefs(p: NotifyPrefs) { send("PUT", "/api/me/notify-prefs", LimonJson.encodeToJsonElement(NotifyPrefs.serializer(), p)) }

    suspend fun info(): ServerInfo = get("/api/info")

    // ---------------- 模型、worker、MCP ----------------

    suspend fun models(): List<ModelInfo> = get("/api/models")
    suspend fun workers(): List<WorkerInfo> = get("/api/workers")
    suspend fun worker(id: String): WorkerInfo = get("/api/workers/${enc(id)}")
    suspend fun workerMcp(id: String): List<McpServer> = get("/api/workers/${enc(id)}/mcp")

    suspend fun addWorkerMcp(workerId: String, input: McpServerInput): McpServer =
        LimonJson.decodeFromString(send("POST", "/api/workers/${enc(workerId)}/mcp", mcpJson(input)))

    suspend fun putWorkerMcp(workerId: String, mcpId: String, input: McpServerInput) {
        send("PUT", "/api/workers/${enc(workerId)}/mcp/${enc(mcpId)}", mcpJson(input))
    }

    suspend fun deleteWorkerMcp(workerId: String, mcpId: String) { send("DELETE", "/api/workers/${enc(workerId)}/mcp/${enc(mcpId)}") }

    suspend fun myMcp(): List<McpServer> = get("/api/mcp")
    suspend fun addMyMcp(input: McpServerInput): McpServer = LimonJson.decodeFromString(send("POST", "/api/mcp", mcpJson(input)))
    suspend fun putMyMcp(id: String, input: McpServerInput) { send("PUT", "/api/mcp/${enc(id)}", mcpJson(input)) }
    suspend fun deleteMyMcp(id: String) { send("DELETE", "/api/mcp/${enc(id)}") }

    private fun mcpJson(i: McpServerInput) = LimonJson.encodeToJsonElement(McpServerInput.serializer(), i)

    // ---------------- 会话 ----------------

    suspend fun sessions(before: Long? = null, limit: Int = 50): List<Session> =
        get("/api/sessions?limit=$limit" + (before?.let { "&before=$it" } ?: ""))

    suspend fun session(id: String): Session = get("/api/sessions/${enc(id)}")

    suspend fun createSession(
        model: ModelRef,
        permission: String,
        workers: List<String>,
        disabledMcp: List<String>,
        agentId: String? = null,
        useMemory: Boolean = true,
        contributeMemory: Boolean = true,
        webSearch: Boolean = true,
        reasoningEffort: String = "",
    ): Session =
        LimonJson.decodeFromString(
            send("POST", "/api/sessions", buildJsonObject {
                agentId?.let { put("agent_id", it) }
                put("use_memory", useMemory)
                put("contribute_memory", contributeMemory)
                put("web_search", webSearch)
                if (reasoningEffort.isNotEmpty()) put("reasoning_effort", reasoningEffort)
                put("model", LimonJson.encodeToJsonElement(ModelRef.serializer(), model))
                put("permission", permission)
                putJsonArray("workers") { workers.forEach { add(JsonPrimitive(it)) } }
                putJsonArray("disabled_mcp") { disabledMcp.forEach { add(JsonPrimitive(it)) } }
            }),
        )

    suspend fun patchSession(
        id: String,
        title: String? = null,
        model: ModelRef? = null,
        permission: String? = null,
        pinned: Boolean? = null,
        workers: List<String>? = null,
        disabledMcp: List<String>? = null,
        useMemory: Boolean? = null,
        contributeMemory: Boolean? = null,
        webSearch: Boolean? = null,
        reasoningEffort: String? = null,
    ): Session? {
        val r = send("PATCH", "/api/sessions/${enc(id)}", buildJsonObject {
            useMemory?.let { put("use_memory", it) }
            contributeMemory?.let { put("contribute_memory", it) }
            webSearch?.let { put("web_search", it) }
            reasoningEffort?.let { put("reasoning_effort", it) }
            title?.let { put("title", it) }
            model?.let { put("model", LimonJson.encodeToJsonElement(ModelRef.serializer(), it)) }
            permission?.let { put("permission", it) }
            pinned?.let { put("pinned", it) }
            workers?.let { w -> putJsonArray("workers") { w.forEach { add(JsonPrimitive(it)) } } }
            disabledMcp?.let { d -> putJsonArray("disabled_mcp") { d.forEach { add(JsonPrimitive(it)) } } }
        })
        return runCatching { LimonJson.decodeFromString<Session>(r) }.getOrNull()?.takeIf { it.id.isNotEmpty() }
    }

    suspend fun deleteSession(id: String) { send("DELETE", "/api/sessions/${enc(id)}") }

    suspend fun sessionMcp(id: String): List<SessionMcp> = get("/api/sessions/${enc(id)}/mcp")

    suspend fun messages(sessionId: String, afterSeq: Long, limit: Int = 1000): List<Message> =
        parseMessages(backend.request("GET", "/api/sessions/${enc(sessionId)}/messages?after_seq=$afterSeq&limit=$limit", null))

    /** seq 小于 [beforeSeq] 的最后 [limit] 条（正序）；取最新一页时 [beforeSeq] 传 Long.MAX_VALUE。 */
    suspend fun messagesBefore(sessionId: String, beforeSeq: Long, limit: Int = 200): List<Message> =
        parseMessages(backend.request("GET", "/api/sessions/${enc(sessionId)}/messages?before_seq=$beforeSeq&limit=$limit", null))

    suspend fun sendMessage(
        sessionId: String,
        text: String,
        attachments: List<String>,
        model: ModelRef?,
        refs: List<FileRef> = emptyList(),
        deliverWorker: String? = null,
    ): Message =
        parseMessage(
            LimonJson.parseToJsonElement(
                send("POST", "/api/sessions/${enc(sessionId)}/messages", buildJsonObject {
                    put("text", text)
                    putJsonArray("attachments") { attachments.forEach { add(JsonPrimitive(it)) } }
                    if (refs.isNotEmpty()) put("refs", LimonJson.encodeToJsonElement(ListSerializer(FileRef.serializer()), refs))
                    deliverWorker?.let { put("deliver_worker", it) }
                    model?.let { put("model", LimonJson.encodeToJsonElement(ModelRef.serializer(), it)) }
                }),
            ).jsonObject,
        )

    suspend fun cancel(sessionId: String) { send("POST", "/api/sessions/${enc(sessionId)}/cancel") }

    /** [choice]：确认卡片带选项时选中的那个 value（docs/api.md），没有就不带。 */
    suspend fun confirm(sessionId: String, confirmId: String, approve: Boolean, choice: String? = null) {
        send("POST", "/api/sessions/${enc(sessionId)}/confirm", buildJsonObject {
            put("confirm_id", confirmId)
            put("approve", approve)
            choice?.let { put("choice", it) }
        })
    }

    /** 提交「填写登录信息」卡片（docs/worker-browser.md 3.4）：[answer] 是渲染器给的对象，原样作为请求体。含密码，不记日志。 */
    suspend fun submitSecret(sessionId: String, answer: JsonObject) {
        send("POST", "/api/sessions/${enc(sessionId)}/secret", answer)
    }

    /** 交互组件作答（docs/ui-components.md 1）：[value] 原样转发；成功后服务器推送组件更新与新的用户消息。 */
    suspend fun answerUi(sessionId: String, uiId: String, value: JsonElement) {
        send("POST", uiAnswerPath(sessionId, uiId), uiAnswerBody(value))
    }

    suspend fun upload(name: String, mime: String, data: ByteArray): AttachmentInfo =
        LimonJson.decodeFromString(backend.upload(name, mime, data))

    suspend fun upload(name: String, mime: String, data: ByteArray, progress: (Long, Long) -> Unit): AttachmentInfo =
        LimonJson.decodeFromString(backend.uploadWithProgress(name, mime, data, progress))

    // ---------------- 定时任务 ----------------

    suspend fun tasks(): List<Task> = get("/api/tasks")
    suspend fun task(id: String): Task = get("/api/tasks/${enc(id)}")

    suspend fun createTask(t: TaskInput): Task = LimonJson.decodeFromString(send("POST", "/api/tasks", taskJson(t)))
    suspend fun putTask(id: String, t: TaskInput) { send("PUT", "/api/tasks/${enc(id)}", taskJson(t)) }
    suspend fun deleteTask(id: String) { send("DELETE", "/api/tasks/${enc(id)}") }

    suspend fun runTask(id: String): String? =
        LimonJson.parseToJsonElement(send("POST", "/api/tasks/${enc(id)}/run")).jsonObject.strOrNull("session_id")

    suspend fun taskRuns(id: String, limit: Int = 50): List<TaskRun> = get("/api/tasks/${enc(id)}/runs?limit=$limit")

    private fun taskJson(t: TaskInput) = LimonJson.encodeToJsonElement(TaskInput.serializer(), t)

    // ---------------- 通知 ----------------

    suspend fun notifications(before: Long? = null, limit: Int = 50): NotificationList =
        get("/api/notifications?limit=$limit" + (before?.let { "&before=$it" } ?: ""))

    suspend fun markRead(ids: List<String>) {
        send("POST", "/api/notifications/read", buildJsonObject { putJsonArray("ids") { ids.forEach { add(JsonPrimitive(it)) } } })
    }

    suspend fun markAllRead() { send("POST", "/api/notifications/read", buildJsonObject { put("all", true) }) }

    // ---------------- 智能体、Skills、记忆、指令（docs/api.md 11） ----------------

    suspend fun agents(): List<AgentDef> = get("/api/agents")
    suspend fun agent(id: String): AgentDef = get("/api/agents/${enc(id)}")
    suspend fun createAgent(i: AgentInput): AgentDef = LimonJson.decodeFromString(send("POST", "/api/agents", LimonJson.encodeToJsonElement(AgentInput.serializer(), i)))
    suspend fun putAgent(id: String, i: AgentInput) { send("PUT", "/api/agents/${enc(id)}", LimonJson.encodeToJsonElement(AgentInput.serializer(), i)) }
    suspend fun deleteAgent(id: String) { send("DELETE", "/api/agents/${enc(id)}") }

    suspend fun skills(): List<Skill> = get("/api/skills")
    suspend fun skill(id: String): Skill = get("/api/skills/${enc(id)}")
    suspend fun createSkill(i: SkillInput): Skill = LimonJson.decodeFromString(send("POST", "/api/skills", LimonJson.encodeToJsonElement(SkillInput.serializer(), i)))
    suspend fun putSkill(id: String, i: SkillInput) { send("PUT", "/api/skills/${enc(id)}", LimonJson.encodeToJsonElement(SkillInput.serializer(), i)) }
    suspend fun deleteSkill(id: String) { send("DELETE", "/api/skills/${enc(id)}") }
    suspend fun setSkillEnabled(id: String, enabled: Boolean) { send("PUT", "/api/skills/${enc(id)}/enabled", buildJsonObject { put("enabled", enabled) }) }

    /** 附件路径按段编码（保留 /）。 */
    fun skillFilePath(id: String, path: String) = "/api/skills/${enc(id)}/files/" + path.split('/').joinToString("/") { enc(it) }

    /** 上传 Skill 附件（单个 ≤ 5 MB，合计 ≤ 20 MB）。 */
    suspend fun putSkillFile(id: String, path: String, data: ByteArray) {
        backend.requestBytes("PUT", skillFilePath(id, path), data, "application/octet-stream")
    }

    /** 导入 Claude Code 格式的 zip（含 SKILL.md）→ 新 Skill 的 id。 */
    suspend fun importSkill(zip: ByteArray): String =
        LimonJson.parseToJsonElement(String(backend.requestBytes("POST", "/api/skills/import", zip, "application/zip"))).jsonObject.str("id")

    suspend fun deleteSkillFile(id: String, path: String) { send("DELETE", skillFilePath(id, path)) }
    suspend fun downloadSkillFile(id: String, path: String): ByteArray = backend.download(skillFilePath(id, path))
    suspend fun exportSkill(id: String): ByteArray = backend.requestBytes("GET", "/api/skills/${enc(id)}/export", ByteArray(0), "")

    suspend fun memories(q: String = "", type: String = "", agentId: String = ""): List<Memory> =
        get("/api/memories?q=${enc(q)}&type=${enc(type)}&agent_id=${enc(agentId)}")

    suspend fun createMemory(type: String, title: String, content: String, agentId: String?, pinned: Boolean): Memory =
        LimonJson.decodeFromString(send("POST", "/api/memories", buildJsonObject {
            put("type", type); put("title", title); put("content", content); put("pinned", pinned)
            agentId?.takeIf { it.isNotEmpty() }?.let { put("agent_id", it) }
        }))

    /** [agentId] 传 "" 表示改为共享。 */
    suspend fun putMemory(id: String, type: String? = null, title: String? = null, content: String? = null, pinned: Boolean? = null, agentId: String? = null) {
        send("PUT", "/api/memories/${enc(id)}", buildJsonObject {
            type?.let { put("type", it) }
            title?.let { put("title", it) }
            content?.let { put("content", it) }
            pinned?.let { put("pinned", it) }
            agentId?.let { put("agent_id", it) }
        })
    }

    suspend fun deleteMemory(id: String) { send("DELETE", "/api/memories/${enc(id)}") }
    suspend fun clearMemories() { send("POST", "/api/memories/clear") }

    suspend fun memorySettings(): MemorySettings = get("/api/me/memory-settings")
    suspend fun putMemorySettings(auto: Boolean, background: Boolean) {
        send("PUT", "/api/me/memory-settings", buildJsonObject { put("auto", auto); put("background", background) })
    }

    suspend fun instructions(): String = LimonJson.parseToJsonElement(backend.request("GET", "/api/me/instructions", null)).jsonObject.str("instructions")
    suspend fun putInstructions(text: String) { send("PUT", "/api/me/instructions", buildJsonObject { put("instructions", text) }) }

    // ---------------- worker 文件（docs/api.md 12） ----------------

    /** [path] 为空列驱动器。 */
    suspend fun workerFs(workerId: String, path: String): FsListing = get("/api/workers/${enc(workerId)}/fs?path=${enc(path)}")

    // ---------------- 升级 ----------------

    suspend fun latestUpdate(): UpdateLatest = get("/api/update/latest?component=control&os=android&arch=universal&format=apk")

    companion object {
        fun enc(s: String): String = URLEncoder.encode(s, "UTF-8").replace("+", "%20")

        fun uiAnswerPath(sessionId: String, uiId: String): String = "/api/sessions/${enc(sessionId)}/ui/${enc(uiId)}/answer"

        fun uiAnswerBody(value: JsonElement): JsonObject = JsonObject(mapOf("value" to value))

        fun parseMessages(json: String): List<Message> =
            LimonJson.parseToJsonElement(json).jsonArray.mapNotNull { (it as? JsonObject)?.let(::parseMessage) }

        fun parseMessage(o: JsonObject): Message = Message(
            id = o.str("id"),
            seq = (o["seq"] as? JsonPrimitive)?.longOrNull ?: 0,
            role = o.str("role").ifEmpty { "user" },
            text = o.str("text"),
            attachments = (o["attachments"] as? JsonArray)?.mapNotNull {
                runCatching { LimonJson.decodeFromJsonElement<AttachmentInfo>(it) }.getOrNull()
            } ?: emptyList(),
            queued = (o["queued"] as? JsonPrimitive)?.booleanOrNull ?: false,
            raw = o,
        )
    }
}

fun JsonObject.str(key: String): String = (this[key] as? JsonPrimitive)?.contentOrNull ?: ""
fun JsonObject.strOrNull(key: String): String? = (this[key] as? JsonPrimitive)?.contentOrNull
fun JsonObject.obj(key: String): JsonObject? = this[key] as? JsonObject
