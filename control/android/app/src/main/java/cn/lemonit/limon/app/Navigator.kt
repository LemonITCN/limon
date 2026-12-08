package cn.lemonit.limon.app

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.SnapshotStateList

/** 五个主入口（手机底部标签栏；平板侧边栏）。 */
enum class Tab(val label: String) {
    Chats("对话"),
    Workers("Worker"),
    Tasks("任务"),
    Notifications("通知"),
    Settings("设置"),
}

/** 页面。 */
sealed interface Route {
    data object Sessions : Route
    data class Chat(val controller: ChatController) : Route
    data object Workers : Route
    data class WorkerDetail(val id: String) : Route

    /** [workerId] 为空：我的私有 MCP（只能 HTTP）；[mcpId] 为空：新增 */
    data class McpEdit(val workerId: String?, val mcpId: String?) : Route
    data object Tasks : Route
    data class TaskEdit(val id: String?) : Route
    data object Notifications : Route
    data object Settings : Route
    data object Account : Route
    data object Security : Route
    data object TotpSetup : Route
    data object Devices : Route
    data object McpPlugins : Route
    data object NotifyPrefs : Route
    data object Appearance : Route
    data object About : Route
    data object Licenses : Route
    data object ChangePassword : Route
    data object Agents : Route
    data class AgentEdit(val id: String?) : Route
    data object Skills : Route
    data class SkillEdit(val id: String?) : Route
    data object Memory : Route
    data object Instructions : Route
    data object BrowserSettings : Route
    data object SavedPasswords : Route
}

/**
 * 每个入口一条导航栈。手机：底部标签切换栈，栈顶是当前页；
 * 平板：侧边栏常驻会话列表，「对话」入口的主区显示栈里的会话页（栈里只有列表时显示新会话）。
 */
class Navigator(private val factory: (sessionId: String?, presetWorker: String?) -> ChatController) {
    var tab by mutableStateOf(Tab.Chats)
        private set

    private val stacks: Map<Tab, SnapshotStateList<Route>> = Tab.entries.associateWith { t -> mutableStateListOf(root(t)) }

    fun stack(t: Tab = tab): List<Route> = stacks.getValue(t)

    val top: Route get() = stacks.getValue(tab).last()

    val canPop: Boolean get() = stacks.getValue(tab).size > 1

    fun select(t: Tab) {
        if (t == tab) {
            // 再点一次当前标签：回到根页面
            val s = stacks.getValue(t)
            while (s.size > 1) s.removeAt(s.lastIndex)
        }
        tab = t
    }

    fun push(r: Route) {
        stacks.getValue(tab).add(r)
    }

    fun pop(): Boolean {
        val s = stacks.getValue(tab)
        if (s.size <= 1) return false
        s.removeAt(s.lastIndex)
        return true
    }

    /** 替换栈顶 */
    fun replace(r: Route) {
        val s = stacks.getValue(tab)
        if (s.size <= 1) s.add(r) else s[s.lastIndex] = r
    }

    /** 打开会话：切到「对话」，栈为 列表 → 会话页（已经开着同一个会话就不动）。 */
    fun openSession(id: String) {
        tab = Tab.Chats
        val s = stacks.getValue(Tab.Chats)
        val cur = s.lastOrNull() as? Route.Chat
        if (cur != null && cur.controller.sessionId == id) return
        while (s.size > 1) s.removeAt(s.lastIndex)
        s.add(Route.Chat(factory(id, null)))
    }

    /** 新会话（可带预选的 worker 或智能体）。 */
    fun newChat(presetWorker: String? = null, agentId: String? = null) {
        tab = Tab.Chats
        val s = stacks.getValue(Tab.Chats)
        while (s.size > 1) s.removeAt(s.lastIndex)
        val c = factory(null, presetWorker)
        if (agentId != null) c.selectAgentById(agentId)
        s.add(Route.Chat(c))
    }

    /** 当前显示的会话 ID（侧边栏高亮） */
    val currentSessionId: String?
        get() = (stacks.getValue(Tab.Chats).lastOrNull { it is Route.Chat } as? Route.Chat)?.controller?.sessionId

    /** 会话被删：关掉对应的会话页。 */
    fun closeSession(id: String) {
        val s = stacks.getValue(Tab.Chats)
        s.removeAll { it is Route.Chat && it.controller.sessionId == id }
    }

    fun reset() {
        Tab.entries.forEach { t ->
            val s = stacks.getValue(t)
            s.clear()
            s.add(root(t))
        }
        tab = Tab.Chats
    }

    companion object {
        fun root(t: Tab): Route = when (t) {
            Tab.Chats -> Route.Sessions
            Tab.Workers -> Route.Workers
            Tab.Tasks -> Route.Tasks
            Tab.Notifications -> Route.Notifications
            Tab.Settings -> Route.Settings
        }
    }
}
