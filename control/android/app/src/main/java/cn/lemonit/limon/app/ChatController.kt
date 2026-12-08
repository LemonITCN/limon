package cn.lemonit.limon.app

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import cn.lemonit.limon.backend.userMessage
import cn.lemonit.limon.data.AgentDef
import cn.lemonit.limon.data.Api
import cn.lemonit.limon.data.FileRef
import cn.lemonit.limon.data.AttachmentInfo
import cn.lemonit.limon.data.ConfirmInfo
import cn.lemonit.limon.data.LimonJson
import cn.lemonit.limon.data.Message
import cn.lemonit.limon.data.ModelInfo
import cn.lemonit.limon.data.ModelRef
import cn.lemonit.limon.data.Session
import cn.lemonit.limon.data.obj
import cn.lemonit.limon.data.str
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.put
import java.util.Base64

/** 会话里可开关的一个 MCP。 */
data class McpToggle(val id: String, val name: String, val group: String, val available: Boolean, val enabled: Boolean, val state: String)

/** 输入区里待发送的附件。 */
class PendingAttachment(val localId: Long, val name: String, val mime: String, val preview: ByteArray?, val size: Long = 0) {
    var info by mutableStateOf<AttachmentInfo?>(null)
    var error by mutableStateOf<String?>(null)

    /** 上传进度 0..1 */
    var progress by mutableStateOf(0f)
    val uploading: Boolean get() = info == null && error == null
}

/** 宿主替会话页做的系统操作。 */
interface ChatPlatform {
    fun copy(text: String)
    fun openLink(url: String)
    fun share(name: String, mime: String, data: ByteArray)
    fun toast(text: String)

    /** 保存网页生成的图片（渲染器查看器里的 SVG、流程图 PNG）；默认走系统分享。 */
    fun saveImage(name: String, mime: String, data: ByteArray) = share(name, mime, data)
}

/**
 * 一个会话页的状态与动作（docs/ui.md 3.6）。[sessionId] 为空是新会话：第一次发送时建会话。
 * 消息区交给渲染器显示，这里负责取数据、转发事件、处理渲染器发回的动作。
 */
class ChatController(
    private val app: AppModel,
    initialSessionId: String?,
    presetWorker: String? = null,
) {
    val key: Long = nextKey++

    var sessionId by mutableStateOf(initialSessionId)
        private set
    var session by mutableStateOf<Session?>(app.sessions.value.firstOrNull { it.id == initialSessionId })
        private set

    // 新会话的草稿设置（建会话时带上）
    var draftModel by mutableStateOf(app.settings.value.lastModel)
        private set
    var draftPermission by mutableStateOf(app.settings.value.lastPermission)
        private set
    val draftWorkers = mutableStateListOf<String>().apply {
        if (presetWorker != null) add(presetWorker) else addAll(app.settings.value.lastWorkers.filter { id -> app.workers.value.isEmpty() || app.workers.value.any { it.id == id } })
    }
    private val draftDisabledMcp = mutableStateListOf<String>()

    /** 新会话选的智能体（空 = 默认的 Limon） */
    var draftAgentId by mutableStateOf<String?>(null)
        private set

    /** 新会话的「无痕」：不用也不贡献记忆 */
    var draftIncognito by mutableStateOf(false)

    /** 新会话的「联网搜索」（默认开） */
    var draftWebSearch by mutableStateOf(true)

    /** 新会话的「思考等级」（空 = 模型默认） */
    private var draftEffort by mutableStateOf("")

    /** 引用的 worker 上的文件 / 文件夹（发送时作为 refs） */
    val refs = mutableStateListOf<FileRef>()

    /** 「同时存到 [电脑]」 */
    var deliverOn by mutableStateOf(false)
    var deliverWorker by mutableStateOf<String?>(null)

    var text by mutableStateOf("")
    val attachments = mutableStateListOf<PendingAttachment>()
    var sending by mutableStateOf(false)
        private set
    var busy by mutableStateOf(false)
        private set
    var loading by mutableStateOf(false)
        private set
    var error by mutableStateOf<String?>(null)
    val mcp = mutableStateListOf<McpToggle>()
    var mcpLoading by mutableStateOf(false)
        private set

    /** 已加载的消息（seq 正序）；[hasMore] 表示更早的还有（按 before_seq 往前翻页） */
    private var all: List<Message> = emptyList()
    private var hasMore = false
    private var loadingMore = false
    private var attached = false
    private var eventsJob: Job? = null
    private var lastConn = app.connection.value
    private val images = LinkedHashMap<String, String>()
    var platform: ChatPlatform? = null

    val isNew: Boolean get() = sessionId == null

    val model: ModelRef? get() = session?.model ?: draftModel
    val permission: String get() = session?.permission ?: draftPermission
    val workers: List<String> get() = session?.workers ?: draftWorkers
    val agentId: String? get() = if (sessionId != null) session?.agentId else draftAgentId

    fun agent(agents: List<AgentDef> = app.agents.value): AgentDef? = agentId?.let { id -> agents.firstOrNull { it.id == id } }

    /**
     * 渲染器的回复者（`setAssistant`，docs/renderer.md）：默认智能体 `{name: "Limon"}`（显示柠檬宝宝），
     * 自定义智能体 `{name, color}`（首字色块）；智能体还没取到或已删除时用「智能体」+ 默认颜色。
     */
    fun assistant(agents: List<AgentDef> = app.agents.value): JsonObject = assistantJson(agentId, agent(agents))

    /** 回复者名字（输入框提示「给 … 发消息」用），与 [assistant] 同一口径 */
    fun assistantName(agents: List<AgentDef> = app.agents.value): String = assistantJson(agentId, agent(agents)).str("name").ifEmpty { "Limon" }

    /** 这个智能体能不能操作电脑（关了就不显示 worker 标签行） */
    val canUseComputer: Boolean get() = agent()?.capabilities?.computer ?: true
    val memoryAllowed: Boolean get() = agent()?.capabilities?.memory ?: true
    val useMemory: Boolean get() = memoryAllowed && (session?.useMemory ?: !draftIncognito)
    val contributeMemory: Boolean get() = memoryAllowed && (session?.contributeMemory ?: !draftIncognito)
    /** 「联网搜索」开关只在服务器配了搜索服务、且智能体没关联网能力时显示 */
    val webSearchShown: Boolean get() = (app.me.value?.webSearchAvailable ?: false) && (agent()?.capabilities?.web ?: true)
    val webSearch: Boolean get() = if (sessionId != null) session?.webSearch ?: true else draftWebSearch

    /** 当前模型可调的思考等级（空 = 不显示思考等级选项） */
    val efforts: List<String> get() = model?.let { r -> app.models.value.firstOrNull { it.ref == r }?.efforts }.orEmpty()
    /** 当前思考等级（空 = 模型默认）；不在当前模型档位里的按模型默认算 */
    val reasoningEffort: String get() = (if (sessionId != null) session?.reasoningEffort.orEmpty() else draftEffort).takeIf { it in efforts }.orEmpty()

    fun setReasoningEffort(e: String) {
        val id = sessionId ?: run { draftEffort = e; return }
        session = session?.copy(reasoningEffort = e)
        patch { it.patchSession(id, reasoningEffort = e) }
    }

    /** 实际要「同时存到」的电脑（有附件且引用了 worker 时才有） */
    val effectiveDeliver: String? get() =
        if (deliverOn && attachments.isNotEmpty() && workers.isNotEmpty()) (deliverWorker?.takeIf { it in workers } ?: workers.first()) else null

    /** 新会话选智能体：模型、引用的 worker、档位换成它的默认值（没设的沿用上次）。 */
    fun selectAgent(a: AgentDef?) {
        if (sessionId != null) return
        draftAgentId = a?.id
        val last = app.settings.value
        draftModel = a?.model?.takeIf { !it.isEmpty } ?: last.lastModel ?: draftModel
        draftPermission = a?.permission ?: last.lastPermission
        draftWorkers.clear()
        when {
            a != null && !a.capabilities.computer -> {}
            a != null && a.workers.isNotEmpty() -> draftWorkers.addAll(a.workers)
            else -> draftWorkers.addAll(last.lastWorkers.filter { id -> app.workers.value.isEmpty() || app.workers.value.any { it.id == id } })
        }
        if (a != null && !a.capabilities.computer) refs.clear()
        pickDefaultModel()
        refreshMcp()
    }

    fun selectAgentById(id: String) {
        app.agents.value.firstOrNull { it.id == id }?.let(::selectAgent) ?: run { draftAgentId = id }
    }

    fun setUseMemory(on: Boolean) {
        val id = sessionId ?: return
        session = session?.copy(useMemory = on)
        patch { it.patchSession(id, useMemory = on) }
    }

    fun setWebSearch(on: Boolean) {
        val id = sessionId ?: run { draftWebSearch = on; return }
        session = session?.copy(webSearch = on)
        patch { it.patchSession(id, webSearch = on) }
    }

    fun setContributeMemory(on: Boolean) {
        val id = sessionId ?: return
        session = session?.copy(contributeMemory = on)
        patch { it.patchSession(id, contributeMemory = on) }
    }

    /** 从 worker 文件浏览器选中的文件 / 文件夹。新会话把那台电脑一并加入引用（已有会话由服务器自动加入）。 */
    fun addRefs(list: List<FileRef>) {
        list.forEach { r -> if (refs.none { it.workerId == r.workerId && it.path == r.path }) refs += r }
        if (sessionId == null) list.map { it.workerId }.distinct().forEach { w -> if (w !in draftWorkers) draftWorkers += w }
    }

    fun removeRef(r: FileRef) {
        refs.remove(r)
    }

    fun modelInfo(models: List<ModelInfo> = app.models.value): ModelInfo? {
        val m = model
        return models.firstOrNull { m != null && it.providerId == m.providerId && it.modelId == m.modelId }
    }

    val title: String get() = session?.title?.ifBlank { null } ?: if (isNew) "新会话" else "会话"

    val canSend: Boolean get() = !sending && (text.isNotBlank() || attachments.any { it.info != null } || refs.isNotEmpty()) && attachments.none { it.uploading }

    // ---------------- 接管渲染器 ----------------

    fun attach(bridge: RendererBridge) {
        attached = true
        bridge.handler = { onRenderer(bridge, it) }
        bridge.onReady = { push(bridge) }
        app.viewingSession = sessionId
        sessionId?.let { app.api?.backend?.subscribe(it) }
        eventsJob?.cancel()
        eventsJob = app.scope.launch { app.events.collect { onServer(bridge, it) } }
        app.scope.launch {
            app.connection.collect { c ->
                if (c == "connected" && lastConn != "connected" && attached && sessionId != null) reload(bridge)
                lastConn = c
            }
        }.also { connJob = it }
        if (bridge.ready) push(bridge)
        if (all.isEmpty() && sessionId != null) reload(bridge)
        if (draftModel == null) pickDefaultModel()
        refreshMcp()
    }

    private var connJob: Job? = null

    fun detach(bridge: RendererBridge) {
        attached = false
        if (bridge.handler != null) bridge.handler = null
        bridge.onReady = null
        eventsJob?.cancel()
        connJob?.cancel()
        if (app.viewingSession == sessionId) app.viewingSession = null
        sessionId?.let { app.api?.backend?.unsubscribe(it) }
    }

    /** 把当前状态整体灌进渲染器。 */
    private fun push(bridge: RendererBridge) {
        bridge.run("setWorkers", buildJsonObject { app.workers.value.forEach { put(it.id, it.name) } })
        bridge.run("setAssistant", assistant())
        if (sessionId == null) {
            bridge.run("clear")
            return
        }
        bridge.run("setMessages", JsonArray(all.map { it.raw }), JsonPrimitive(hasMore))
        bridge.run("setBusy", JsonPrimitive(busy))
        val pc = session?.pendingConfirm
        bridge.run("setPendingConfirm", pc?.let { LimonJson.encodeToJsonElement(ConfirmInfo.serializer(), it) } ?: JsonNull)
        bridge.run("scrollToBottom")
    }

    private fun pickDefaultModel() {
        val ms = app.models.value.filter { it.kind == "chat" }
        if (ms.isNotEmpty() && (draftModel == null || app.models.value.none { it.ref == draftModel })) draftModel = ms.first().ref
    }

    /** 重新取会话与最近一页消息（打开会话、重连后）。 */
    fun reload(bridge: RendererBridge) {
        val id = sessionId ?: return
        val api = app.api ?: return
        loading = all.isEmpty()
        app.scope.launch {
            try {
                val s = api.session(id)
                session = s
                busy = s.status == "running" || s.status == "waiting_confirm"
                all = api.messagesBefore(id, Long.MAX_VALUE, PAGE)
                hasMore = all.size >= PAGE
                error = null
                if (attached) push(bridge)
            } catch (e: Exception) {
                error = app.handle(e)
            } finally {
                loading = false
            }
        }
    }

    // ---------------- 事件 ----------------

    private fun onServer(bridge: RendererBridge, o: JsonObject) {
        val id = sessionId ?: return
        when (o.str("type")) {
            "event" -> {
                if (o.str("session_id") != id) return
                val e = o.obj("event") ?: return
                when (e.str("kind")) {
                    "run_started" -> busy = true
                    "run_finished" -> {
                        busy = false
                        session = session?.copy(pendingConfirm = null)
                    }
                    "message" -> e.obj("message")?.let { upsertLocal(Api.parseMessage(it)) }
                }
                bridge.run("event", e)
            }
            "session" -> o.obj("session")?.let { j ->
                val s = runCatching { LimonJson.decodeFromJsonElement<Session>(j) }.getOrNull() ?: return
                if (s.id != id) return
                val wasWorkers = session?.workers
                session = s
                busy = s.status == "running" || s.status == "waiting_confirm"
                if (wasWorkers != null && wasWorkers != s.workers) refreshMcp()
            }
            "session_deleted" -> if (o.str("session_id") == id) error = "这个会话已被删除"
            "worker" -> bridge.run("setWorkers", buildJsonObject { app.workers.value.forEach { put(it.id, it.name) } })
        }
    }

    private fun upsertLocal(m: Message) {
        val i = all.indexOfFirst { it.id == m.id }
        all = if (i >= 0) all.toMutableList().also { it[i] = m } else (all + m).sortedBy { it.seq }
    }

    // ---------------- 渲染器发来的动作 ----------------

    private fun onRenderer(bridge: RendererBridge, o: JsonObject) {
        val id = sessionId
        val api = app.api ?: return
        when (o.str("type")) {
            "needImage" -> {
                val att = o.str("id")
                val thumb = (o["thumb"] as? JsonPrimitive)?.booleanOrNull ?: false
                val k = if (thumb) "$att:t" else att
                images[k]?.let { bridge.run("setImage", JsonPrimitive(att), JsonPrimitive(it)); return }
                app.scope.launch {
                    runCatching { api.backend.download("/api/attachments/${Api.enc(att)}" + if (thumb) "?thumb=1" else "") }
                        .onSuccess { bytes ->
                            val url = dataUrl(bytes)
                            images[k] = url
                            while (images.size > 80) images.remove(images.keys.first())
                            bridge.run("setImage", JsonPrimitive(att), JsonPrimitive(url))
                        }
                }
            }
            // 查看器播放视频：整个下载后按 1 MB 一块 base64 依次送回；视频不缓存
            "needMedia" -> {
                val att = o.str("id")
                app.scope.launch {
                    try {
                        val bytes = api.backend.download("/api/attachments/${Api.enc(att)}")
                        if (bytes.isEmpty()) {
                            bridge.run("mediaChunk", JsonPrimitive(att), JsonPrimitive(""), JsonPrimitive(true))
                            return@launch
                        }
                        var off = 0
                        while (off < bytes.size) {
                            val end = minOf(off + MEDIA_CHUNK, bytes.size)
                            val start = off
                            val b64 = withContext(Dispatchers.Default) { Base64.getEncoder().encodeToString(bytes.copyOfRange(start, end)) }
                            bridge.run("mediaChunk", JsonPrimitive(att), JsonPrimitive(b64), JsonPrimitive(end >= bytes.size))
                            off = end
                        }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        bridge.run("mediaFailed", JsonPrimitive(att), JsonPrimitive(e.userMessage().ifBlank { "视频加载失败" }))
                    }
                }
            }
            "saveImage" -> {
                val name = o.str("name").ifBlank { "image.png" }
                val mime = o.str("mime").ifBlank { mimeOf(name) }
                val data = o.str("data")
                app.scope.launch {
                    val bytes = withContext(Dispatchers.Default) { runCatching { Base64.getMimeDecoder().decode(data) }.getOrNull() }
                    if (bytes == null || bytes.isEmpty()) {
                        platform?.toast("保存失败")
                        return@launch
                    }
                    platform?.saveImage(name, mime, bytes)
                }
            }
            "confirm" -> if (id != null) {
                val approve = (o["approve"] as? JsonPrimitive)?.booleanOrNull ?: false
                val choice = (o["choice"] as? JsonPrimitive)?.contentOrNull
                app.scope.launch { runCatching { api.confirm(id, o.str("id"), approve, choice) }.onFailure { error = app.handle(it) } }
            }
            // 填写登录信息卡片：answer 原样提交（含密码，不记日志、不落盘）
            "secret" -> if (id != null) {
                val answer = o["answer"] as? JsonObject ?: return
                app.scope.launch { runCatching { api.submitSecret(id, answer) }.onFailure { error = app.handle(it) } }
            }
            "uiAnswer" -> {
                val (uiId, value) = parseUiAnswer(o) ?: return
                if (id == null) {
                    bridge.run("uiAnswerFailed", JsonPrimitive(uiId), JsonPrimitive("会话还没有建好"))
                    return
                }
                app.scope.launch {
                    runCatching { api.answerUi(id, uiId, value) }
                        .onFailure { e -> bridge.run("uiAnswerFailed", JsonPrimitive(uiId), JsonPrimitive(app.handle(e) ?: e.userMessage())) }
                }
            }
            "retry" -> retry()
            "loadMore" -> {
                val sid = id ?: return
                val first = all.firstOrNull() ?: return
                if (!hasMore || loadingMore) return
                loadingMore = true
                app.scope.launch {
                    runCatching { api.messagesBefore(sid, first.seq, PAGE) }
                        .onSuccess { older ->
                            val known = all.map { it.id }.toSet()
                            val add = older.filter { it.id !in known }
                            all = add + all
                            hasMore = older.size >= PAGE
                            bridge.run("prependMessages", JsonArray(add.map { it.raw }), JsonPrimitive(hasMore))
                        }
                        .onFailure { error = app.handle(it) }
                    loadingMore = false
                }
            }
            "copy" -> platform?.copy(o.str("text"))
            "openLink" -> {
                val url = o.str("url")
                if (url.startsWith("http://", true) || url.startsWith("https://", true)) platform?.openLink(url)
            }
            "download" -> {
                val att = o.str("id")
                val name = o.str("name").ifBlank { "附件" }
                app.scope.launch {
                    runCatching { api.backend.download("/api/attachments/${Api.enc(att)}") }
                        .onSuccess { platform?.share(name, mimeOf(name), it) }
                        .onFailure { platform?.toast(it.userMessage()) }
                }
            }
        }
    }

    // ---------------- 发送 ----------------

    fun send(bridge: RendererBridge) {
        if (!canSend) return
        val api = app.api ?: return
        val body = text.trim()
        val ids = attachments.mapNotNull { it.info?.id }
        val refList = refs.toList()
        val deliver = effectiveDeliver
        sending = true
        error = null
        app.scope.launch {
            try {
                var id = sessionId
                if (id == null) {
                    val m = draftModel ?: run { error = "没有可用的模型，请联系管理员"; return@launch }
                    val s = api.createSession(
                        m, draftPermission, draftWorkers.toList(), draftDisabledMcp.toList(),
                        agentId = draftAgentId, useMemory = useMemory, contributeMemory = contributeMemory,
                        webSearch = draftWebSearch, reasoningEffort = reasoningEffort,
                    )
                    id = s.id
                    session = s
                    sessionId = id
                    app.upsertSession(s)
                    if (attached) {
                        app.viewingSession = id
                        app.api?.backend?.subscribe(id)
                    }
                    bridge.run("setMessages", JsonArray(emptyList()), JsonPrimitive(false))
                }
                val msg = api.sendMessage(id, body, ids, null, refList, deliver)
                text = ""
                attachments.clear()
                refs.clear()
                deliverOn = false
                upsertLocal(msg)
                bridge.run("upsertMessage", msg.raw)
                bridge.run("scrollToBottom")
                remember()
            } catch (e: Exception) {
                error = app.handle(e)
            } finally {
                sending = false
            }
        }
    }

    private fun remember() {
        val m = model
        app.store.update { it.copy(lastModel = m ?: it.lastModel, lastWorkers = workers, lastPermission = permission) }
    }

    /** 重发最后一条用户消息。 */
    fun retry() {
        val id = sessionId ?: return
        val api = app.api ?: return
        val last = all.lastOrNull { it.role == "user" } ?: return
        app.scope.launch {
            runCatching { api.sendMessage(id, last.text, last.attachments.map { it.id }, null) }
                .onFailure { error = app.handle(it) }
        }
    }

    fun stop() {
        val id = sessionId ?: return
        val api = app.api ?: return
        app.scope.launch { runCatching { api.cancel(id) }.onFailure { error = app.handle(it) } }
    }

    // ---------------- 附件 ----------------

    fun addAttachment(name: String, mime: String, data: ByteArray) {
        val api = app.api ?: return
        // 单个上限由服务器决定（GET /api/me 的 max_upload_mb，默认 100 MB），先在这里提示
        val maxMb = app.me.value?.maxUploadMb?.takeIf { it > 0 } ?: 100
        if (data.size > maxMb * 1024 * 1024) {
            error = "「$name」超过 $maxMb MB，不能上传"
            return
        }
        val p = PendingAttachment(nextKey++, name, mime, if (mime.startsWith("image/") && data.size < 20 * 1024 * 1024) data else null, data.size.toLong())
        attachments += p
        app.scope.launch {
            runCatching {
                api.upload(name, mime, data) { sent, total ->
                    val v = if (total > 0) sent.toFloat() / total else 0f
                    app.scope.launch { p.progress = v.coerceIn(0f, 1f) }
                }
            }
                .onSuccess { p.info = it }
                .onFailure { p.error = app.handle(it) ?: "上传失败" }
        }
    }

    fun removeAttachment(p: PendingAttachment) {
        attachments.remove(p)
    }

    // ---------------- 会话设置 ----------------

    fun setModel(m: ModelRef) {
        val id = sessionId
        if (id == null) {
            draftModel = m
            if (draftEffort !in app.models.value.firstOrNull { it.ref == m }?.efforts.orEmpty()) draftEffort = ""
            return
        }
        patch { it.patchSession(id, model = m) }
        session = session?.copy(model = m)
    }

    fun setPermission(p: String) {
        val id = sessionId
        if (id == null) {
            draftPermission = p
            return
        }
        session = session?.copy(permission = p)
        patch { it.patchSession(id, permission = p) }
    }

    fun toggleWorker(workerId: String) {
        val cur = workers.toMutableList()
        if (workerId in cur) cur.remove(workerId) else cur.add(workerId)
        setWorkers(cur)
    }

    fun setWorkers(list: List<String>) {
        val id = sessionId
        if (id == null) {
            draftWorkers.clear()
            draftWorkers.addAll(list)
            refreshMcp()
            return
        }
        session = session?.copy(workers = list)
        patch { it.patchSession(id, workers = list) }
    }

    fun setMcp(mcpId: String, enabled: Boolean) {
        val i = mcp.indexOfFirst { it.id == mcpId }
        if (i >= 0) mcp[i] = mcp[i].copy(enabled = enabled)
        val disabled = mcp.filter { !it.enabled }.map { it.id }
        val id = sessionId
        if (id == null) {
            draftDisabledMcp.clear()
            draftDisabledMcp.addAll(disabled)
            return
        }
        val keep = (session?.disabledMcp ?: emptyList()).filter { d -> mcp.none { it.id == d } }
        session = session?.copy(disabledMcp = keep + disabled)
        patch { it.patchSession(id, disabledMcp = keep + disabled) }
    }

    fun rename(title: String) {
        val id = sessionId ?: return
        session = session?.copy(title = title)
        patch { it.patchSession(id, title = title) }
    }

    private fun patch(f: suspend (Api) -> Session?) {
        val api = app.api ?: return
        app.scope.launch {
            try {
                f(api)?.let { s ->
                    val oldWorkers = session?.workers
                    session = s
                    app.upsertSession(s)
                    if (oldWorkers != s.workers) refreshMcp()
                }
                remember()
            } catch (e: Exception) {
                error = app.handle(e)
                sessionId?.let { sid -> runCatching { api.session(sid) }.onSuccess { session = it } }
            }
        }
    }

    /** 取这个会话可选的 MCP（新会话：服务器的 + 每台引用 worker 的）。 */
    fun refreshMcp() {
        val api = app.api ?: return
        val id = sessionId
        mcpLoading = true
        app.scope.launch {
            try {
                val names = app.workers.value.associate { it.id to it.name }
                val list: List<McpToggle> = if (id != null) {
                    api.sessionMcp(id).map { m ->
                        McpToggle(m.id, m.name, group(m.scope, m.workerId, names), m.enabled, m.enabledInSession, m.status.state)
                    }
                } else {
                    val server = api.myMcp().map { McpToggle(it.id, it.name, "服务器", it.enabled, it.id !in draftDisabledMcp, it.status.state) }
                    val wk = draftWorkers.toList().flatMap { w ->
                        runCatching { api.workerMcp(w) }.getOrDefault(emptyList()).map {
                            McpToggle(it.id, it.name, names[w] ?: "Worker", it.enabled, it.id !in draftDisabledMcp, it.status.state)
                        }
                    }
                    server + wk
                }
                mcp.clear()
                mcp.addAll(list)
            } catch (e: Exception) {
                app.handle(e)
            } finally {
                mcpLoading = false
            }
        }
    }

    val mcpEnabledCount: Int get() = mcp.count { it.enabled && it.available }

    fun delete(onDone: () -> Unit) {
        val id = sessionId ?: return onDone()
        val api = app.api ?: return
        app.scope.launch {
            runCatching { api.deleteSession(id) }
                .onSuccess {
                    app.removeSession(id)
                    onDone()
                }
                .onFailure { error = app.handle(it) }
        }
    }

    companion object {
        const val PAGE = 200

        /** `mediaChunk` 每块的原始字节数 */
        const val MEDIA_CHUNK = 1 shl 20
        private var nextKey = 1L

        /** 渲染器的 `{type: "uiAnswer", id, value}`：组件 ID 与原样的作答内容；缺 ID 或缺 value 时为空。 */
        fun parseUiAnswer(o: JsonObject): Pair<String, JsonElement>? {
            val uiId = o.str("id").takeIf { it.isNotEmpty() } ?: return null
            val value = o["value"]?.takeIf { it !is JsonNull } ?: return null
            return uiId to value
        }

        /** [assistant] 的纯函数部分（单元测试用）。 */
        fun assistantJson(agentId: String?, agent: AgentDef?): JsonObject = buildJsonObject {
            when {
                agentId.isNullOrEmpty() -> put("name", "Limon")
                agent != null -> {
                    put("name", agent.name.ifBlank { "智能体" })
                    put("color", agent.color.ifBlank { "lemon" })
                }
                else -> {
                    put("name", "智能体")
                    put("color", "lemon")
                }
            }
        }

        private fun group(scope: String, workerId: String?, names: Map<String, String>): String =
            if (scope == "worker") names[workerId] ?: "Worker" else "服务器"

        /** 按文件头判断图片类型，拼成 data URL。 */
        fun dataUrl(bytes: ByteArray): String {
            val mime = when {
                bytes.size > 8 && bytes[0] == 0x89.toByte() && bytes[1] == 'P'.code.toByte() -> "image/png"
                bytes.size > 3 && bytes[0] == 0xFF.toByte() && bytes[1] == 0xD8.toByte() -> "image/jpeg"
                bytes.size > 12 && String(bytes, 0, 4) == "RIFF" && String(bytes, 8, 4) == "WEBP" -> "image/webp"
                bytes.size > 6 && String(bytes, 0, 3) == "GIF" -> "image/gif"
                bytes.size > 5 && String(bytes, 0, 5).let { it.startsWith("<svg") || it.startsWith("<?xml") } -> "image/svg+xml"
                else -> "application/octet-stream"
            }
            return "data:$mime;base64," + Base64.getEncoder().encodeToString(bytes)
        }

        fun mimeOf(name: String): String {
            val ext = name.substringAfterLast('.', "").lowercase()
            return when (ext) {
                "png" -> "image/png"
                "jpg", "jpeg" -> "image/jpeg"
                "gif" -> "image/gif"
                "webp" -> "image/webp"
                "pdf" -> "application/pdf"
                "txt", "log", "md" -> "text/plain"
                "csv" -> "text/csv"
                "json" -> "application/json"
                "zip" -> "application/zip"
                "docx" -> "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
                "xlsx" -> "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
                else -> "application/octet-stream"
            }
        }

        /** 新会话的示例提示（docs/ui.md 3.6）。 */
        fun examples(hasWorkers: Boolean): List<String> =
            if (hasWorkers) listOf("看看这台电脑的磁盘空间", "截个屏告诉我屏幕上有什么", "整理下载文件夹")
            else listOf("帮我写一封简短的请假邮件", "用通俗的话解释什么是 HTTPS", "给我列一个一周的健身计划")
    }
}
