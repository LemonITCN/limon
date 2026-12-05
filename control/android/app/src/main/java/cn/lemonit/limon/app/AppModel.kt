package cn.lemonit.limon.app

import cn.lemonit.limon.backend.ApiException
import cn.lemonit.limon.backend.Backend
import cn.lemonit.limon.backend.CoreFunctions
import cn.lemonit.limon.backend.EventSink
import cn.lemonit.limon.backend.userMessage
import cn.lemonit.limon.data.Api
import cn.lemonit.limon.data.LimonJson
import cn.lemonit.limon.data.LocalSettings
import cn.lemonit.limon.data.Me
import cn.lemonit.limon.data.ModelInfo
import cn.lemonit.limon.data.Notification
import cn.lemonit.limon.data.Session
import cn.lemonit.limon.data.Store
import cn.lemonit.limon.data.WorkerInfo
import cn.lemonit.limon.data.obj
import cn.lemonit.limon.data.str
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull

/** 整个 App 处在哪一步。 */
enum class Phase { Loading, Login, ChangePassword, Locked, Ready }

/** 平台相关的副作用（系统通知、设备名等），测试里换成假的。 */
interface Platform {
    val deviceName: String
    val clientName: String
    fun postNotification(n: Notification, unread: Long)
    fun clearNotifications()
    fun biometricAvailable(): Boolean
    /** 删除本机生物识别密钥 */
    fun deleteBiometricKey()
}

/**
 * App 的中心状态：登录状态、会话列表、worker、模型、未读数、事件流。
 * 界面层只读这里的 StateFlow，所有接口调用都在 [scope]（主线程）里发起，内核在自己的线程上执行。
 */
class AppModel(
    val store: Store,
    private val core: CoreFunctions,
    val platform: Platform,
    val scope: CoroutineScope,
) {
    private val _phase = MutableStateFlow(Phase.Loading)
    val phase: StateFlow<Phase> get() = _phase

    var api: Api? = null
        private set

    val me = MutableStateFlow<Me?>(null)
    val sessions = MutableStateFlow<List<Session>>(emptyList())
    val sessionsHasMore = MutableStateFlow(false)
    val sessionsLoading = MutableStateFlow(false)
    val workers = MutableStateFlow<List<WorkerInfo>>(emptyList())
    val models = MutableStateFlow<List<ModelInfo>>(emptyList())
    val unread = MutableStateFlow(0L)

    /** 事件流状态：connecting / connected / disconnected / locked / unauthorized */
    val connection = MutableStateFlow("disconnected")

    /** 列表加载错误（显示在列表页） */
    val loadError = MutableStateFlow<String?>(null)

    private val _events = MutableSharedFlow<JsonObject>(extraBufferCapacity = 512)

    /** 事件流里服务器推来的每一条消息（会话页用） */
    val events: SharedFlow<JsonObject> get() = _events

    /** 通知列表有变化（新通知、已读）时 +1，通知页据此刷新 */
    val notificationsVersion = MutableStateFlow(0)

    val settings: StateFlow<LocalSettings> get() = store.settings

    /** 前台正在看的会话（不弹它的系统通知） */
    @Volatile
    var viewingSession: String? = null

    @Volatile
    var foreground: Boolean = true
        private set
    private var backgroundAt = 0L

    /** 有新版本时由 [Updater] 填 */
    val updater: Updater by lazy { Updater(this) }

    // ---------------- 启动与登录 ----------------

    /** 冷启动：有保存的令牌就直接进，`launch` 模式先锁定。 */
    fun start() {
        val s = store.settings.value
        val token = store.token
        if (s.server.isEmpty() || token.isNullOrEmpty()) {
            _phase.value = Phase.Login
            return
        }
        val b = runCatching { core.create(s.server, platform.clientName) }.getOrElse {
            _phase.value = Phase.Login
            return
        }
        b.setToken(token)
        api = Api(b)
        _phase.value = Phase.Loading
        scope.launch { afterAuth(cold = true) }
    }

    /** 登录页用：按地址建连接（地址不对抛异常，message 给用户看）。 */
    fun connect(server: String): Api {
        val norm = core.normalizeServerAddress(server)
        val b: Backend = core.create(norm, platform.clientName)
        return Api(b)
    }

    fun normalize(server: String): String = core.normalizeServerAddress(server)

    /** 登录成功（拿到令牌）后调用。 */
    fun loggedIn(api: Api, token: String, username: String) {
        api.backend.setToken(token)
        this.api = api
        store.setToken(token)
        store.update {
            it.copy(
                server = api.backend.serverAddress,
                username = username,
                tokenId = "",
                biometricKeyId = "",
                history = Store.pushHistory(it.history, api.backend.serverAddress),
            )
        }
        _phase.value = Phase.Loading
        scope.launch { afterAuth(cold = false) }
    }

    private suspend fun afterAuth(cold: Boolean) {
        val a = api ?: return
        try {
            val m = a.me()
            me.value = m
            when {
                m.mustChangePassword -> _phase.value = Phase.ChangePassword
                cold && m.security.twofaMode == "launch" -> {
                    runCatching { a.lock() }
                    _phase.value = Phase.Locked
                }
                m.locked -> _phase.value = Phase.Locked
                else -> enterReady()
            }
        } catch (e: ApiException) {
            when (e.code) {
                "unauthorized" -> signedOut()
                "locked" -> _phase.value = Phase.Locked
                "password_change_required" -> _phase.value = Phase.ChangePassword
                else -> enterReady(error = e.userMessage())
            }
        } catch (e: Exception) {
            // 连不上服务器：照常进入（事件流会自动重连），列表页显示错误
            enterReady(error = e.userMessage())
        }
    }

    /** 改完初始密码 / 解锁成功后调用。 */
    fun passwordChanged() {
        scope.launch {
            me.value = runCatching { api?.me() }.getOrNull() ?: me.value
            enterReady()
        }
    }

    fun unlocked() {
        scope.launch {
            me.value = runCatching { api?.me() }.getOrNull() ?: me.value
            enterReady()
        }
    }

    private fun enterReady(error: String? = null) {
        _phase.value = Phase.Ready
        loadError.value = error
        if (foreground) connectEvents()
        refreshAll()
    }

    fun refreshAll() {
        scope.launch { refreshSessions() }
        scope.launch { refreshWorkers() }
        scope.launch { refreshModels() }
        scope.launch { refreshUnread() }
        scope.launch { rememberTokenId() }
        scope.launch { updater.checkIfDue() }
    }

    /** 记下当前令牌 ID（生物识别解锁要签它；锁定时 /api/me/tokens 不能调，所以提前记）。 */
    private suspend fun rememberTokenId() {
        val a = api ?: return
        val id = runCatching { a.tokens().firstOrNull { it.current }?.id }.getOrNull() ?: return
        if (id != store.settings.value.tokenId) store.update { it.copy(tokenId = id) }
    }

    suspend fun refreshSessions() {
        val a = api ?: return
        sessionsLoading.value = true
        try {
            val list = a.sessions()
            sessions.value = list
            sessionsHasMore.value = list.size >= 50
            loadError.value = null
        } catch (e: Exception) {
            handle(e)?.let { loadError.value = it }
        } finally {
            sessionsLoading.value = false
        }
    }

    suspend fun loadMoreSessions() {
        val a = api ?: return
        if (sessionsLoading.value || !sessionsHasMore.value) return
        val last = sessions.value.filter { !it.pinned }.minByOrNull { it.updatedAt } ?: return
        sessionsLoading.value = true
        try {
            val more = a.sessions(before = last.updatedAt)
            val known = sessions.value.map { it.id }.toSet()
            sessions.value = sessions.value + more.filter { it.id !in known }
            sessionsHasMore.value = more.size >= 50
        } catch (e: Exception) {
            handle(e)
        } finally {
            sessionsLoading.value = false
        }
    }

    suspend fun refreshWorkers() {
        val a = api ?: return
        runCatching { a.workers() }.onSuccess { workers.value = it }.onFailure { handle(it) }
    }

    suspend fun refreshModels() {
        val a = api ?: return
        runCatching { a.models() }.onSuccess { models.value = it }.onFailure { handle(it) }
    }

    suspend fun refreshUnread() {
        val a = api ?: return
        runCatching { a.notifications(limit = 1) }.onSuccess { unread.value = it.unread }.onFailure { handle(it) }
    }

    suspend fun refreshMe() {
        val a = api ?: return
        runCatching { a.me() }.onSuccess { me.value = it }.onFailure { handle(it) }
    }

    /**
     * 统一处理接口错误：401 回登录页、423 显示解锁页、要求改密码时进改密码页。返回给用户看的文字。
     */
    fun handle(e: Throwable): String? {
        if (e is ApiException) {
            when (e.code) {
                "unauthorized" -> { signedOut(); return null }
                "locked" -> { lockedByServer(); return null }
                "password_change_required" -> { _phase.value = Phase.ChangePassword; return null }
            }
        }
        return e.userMessage()
    }

    fun lockedByServer() {
        if (_phase.value == Phase.Ready || _phase.value == Phase.Loading) {
            _phase.value = Phase.Locked
            api?.backend?.disconnectEvents()
            scope.launch { refreshMe() }
        }
    }

    /** 退出登录（注销令牌）。 */
    fun logout() {
        val a = api
        scope.launch {
            runCatching { a?.logout() }
            signedOut()
        }
    }

    /** 本地清掉登录状态，回登录页。 */
    fun signedOut() {
        api?.backend?.disconnectEvents()
        api = null
        store.setToken(null)
        store.update { it.copy(tokenId = "", biometricKeyId = "") }
        platform.deleteBiometricKey()
        platform.clearNotifications()
        me.value = null
        sessions.value = emptyList()
        workers.value = emptyList()
        models.value = emptyList()
        unread.value = 0
        connection.value = "disconnected"
        _phase.value = Phase.Login
    }

    // ---------------- 前后台 ----------------

    fun onForeground() {
        if (foreground) return
        foreground = true
        val away = System.currentTimeMillis() - backgroundAt
        if (_phase.value != Phase.Ready) return
        val m = me.value
        val lockAfter = (m?.security?.lockAfterS ?: 300) * 1000
        if (m?.security?.twofaMode == "launch" && away >= lockAfter) {
            // 离开超过设定时间（docs/security.md 2.3）：服务器那边令牌已因无活动锁定；
            // 这里再主动锁一次，不依赖服务器时钟，回来一律要解锁
            _phase.value = Phase.Locked
            scope.launch { runCatching { api?.lock() } }
            return
        }
        connectEvents()
        scope.launch { refreshSessions() }
        scope.launch { refreshUnread() }
        scope.launch { refreshWorkers() }
    }

    fun onBackground() {
        if (!foreground) return
        foreground = false
        backgroundAt = System.currentTimeMillis()
        api?.backend?.disconnectEvents()
        connection.value = "disconnected"
    }

    // ---------------- 事件流 ----------------

    fun connectEvents() {
        val a = api ?: return
        a.backend.connectEvents(object : EventSink {
            override fun onEvent(json: String) {
                val o = runCatching { LimonJson.parseToJsonElement(json).jsonObject }.getOrNull() ?: return
                scope.launch { dispatch(o) }
            }

            override fun onState(state: String) {
                scope.launch {
                    connection.value = state
                    when (state) {
                        "locked" -> lockedByServer()
                        "unauthorized" -> if (_phase.value == Phase.Ready) signedOut()
                        "connected" -> {
                            // 重连后补一次列表（断开期间的变化）
                            refreshSessions()
                            refreshUnread()
                        }
                    }
                }
            }
        })
        // 新连接的订阅表是空的：正看着的会话重新订阅（内核连上后统一发出）
        viewingSession?.let { a.backend.subscribe(it) }
    }

    /** 处理一条事件（主线程）。 */
    fun dispatch(o: JsonObject) {
        when (o.str("type")) {
            "hello" -> unread.value = (o["unread"] as? JsonPrimitive)?.longOrNull ?: unread.value
            "session" -> o.obj("session")?.let { j ->
                runCatching { LimonJson.decodeFromJsonElement<Session>(j) }.getOrNull()?.let(::upsertSession)
            }
            "session_deleted" -> {
                val id = o.str("session_id")
                sessions.value = sessions.value.filter { it.id != id }
            }
            "worker" -> o.obj("worker")?.let { j ->
                runCatching { LimonJson.decodeFromJsonElement<WorkerInfo>(j) }.getOrNull()?.let { w ->
                    val list = workers.value
                    workers.value = if (list.any { it.id == w.id }) list.map { if (it.id == w.id) w else it } else list + w
                }
            }
            "notification" -> o.obj("notification")?.let { j ->
                runCatching { LimonJson.decodeFromJsonElement<Notification>(j) }.getOrNull()?.let { n ->
                    if (!n.read) unread.value = unread.value + 1
                    notificationsVersion.value++
                    val viewing = foreground && n.sessionId != null && n.sessionId == viewingSession
                    if (!viewing && store.settings.value.systemNotify) platform.postNotification(n, unread.value)
                }
            }
        }
        _events.tryEmit(o)
    }

    fun upsertSession(s: Session) {
        val list = sessions.value
        val next = if (list.any { it.id == s.id }) list.map { if (it.id == s.id) s else it } else listOf(s) + list
        sessions.value = sortSessions(next)
    }

    fun removeSession(id: String) {
        sessions.value = sessions.value.filter { it.id != id }
    }

    fun setUnread(n: Long) {
        unread.value = n
        notificationsVersion.value++
        if (n == 0L) platform.clearNotifications()
    }

    fun setTheme(t: String) = store.update { it.copy(theme = t) }

    companion object {
        /** 置顶在前，其余按更新时间倒序。 */
        fun sortSessions(list: List<Session>): List<Session> =
            list.sortedWith(compareByDescending<Session> { it.pinned }.thenByDescending { it.updatedAt })
    }
}
