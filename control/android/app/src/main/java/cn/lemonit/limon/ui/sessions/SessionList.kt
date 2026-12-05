package cn.lemonit.limon.ui.sessions

import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.app.Navigator
import cn.lemonit.limon.app.Route
import cn.lemonit.limon.app.Tab
import cn.lemonit.limon.data.AgentDef
import cn.lemonit.limon.data.Session
import cn.lemonit.limon.ui.agents.AgentBadge
import cn.lemonit.limon.data.WorkerInfo
import cn.lemonit.limon.ui.components.ConfirmDialog
import cn.lemonit.limon.ui.components.EmptyState
import cn.lemonit.limon.ui.components.ErrorBar
import cn.lemonit.limon.ui.components.IconBtn
import cn.lemonit.limon.ui.components.InputDialog
import cn.lemonit.limon.ui.components.LIcon
import cn.lemonit.limon.ui.components.LMenu
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.MenuItem
import cn.lemonit.limon.ui.components.PageTitle
import cn.lemonit.limon.ui.components.Spinner
import cn.lemonit.limon.ui.components.StatusDot
import cn.lemonit.limon.ui.components.tap
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.shell.Badge
import cn.lemonit.limon.ui.shell.tabIcon
import cn.lemonit.limon.ui.theme.Limon
import cn.lemonit.limon.ui.workers.osIcon
import cn.lemonit.limon.util.TimeFormat
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/** 会话行上的操作（置顶、重命名、删除），列表与侧边栏共用。 */
class SessionActions(private val app: AppModel, private val nav: Navigator) {
    var renaming by mutableStateOf<Session?>(null)
    var deleting by mutableStateOf<Session?>(null)

    fun pin(s: Session) {
        val api = app.api ?: return
        app.upsertSession(s.copy(pinned = !s.pinned))
        app.scope.launch {
            runCatching { api.patchSession(s.id, pinned = !s.pinned) }.onSuccess { it?.let(app::upsertSession) }.onFailure { app.handle(it); app.refreshSessions() }
        }
    }

    fun rename(s: Session, title: String) {
        val api = app.api ?: return
        app.upsertSession(s.copy(title = title))
        app.scope.launch { runCatching { api.patchSession(s.id, title = title) }.onFailure { app.handle(it); app.refreshSessions() } }
    }

    fun delete(s: Session) {
        val api = app.api ?: return
        app.scope.launch {
            runCatching { api.deleteSession(s.id) }
                .onSuccess {
                    app.removeSession(s.id)
                    nav.closeSession(s.id)
                }
                .onFailure { app.handle(it) }
        }
    }

    @Composable
    fun Dialogs() {
        renaming?.let { s ->
            InputDialog("重命名", s.title, "会话标题", onDone = { rename(s, it) }, onDismiss = { renaming = null })
        }
        deleting?.let { s ->
            ConfirmDialog("删除会话？", "「${s.title.ifBlank { "会话" }}」的消息和附件会一起删除，不能恢复。", "删除", onConfirm = { delete(s) }, onDismiss = { deleting = null }, danger = true)
        }
    }

    fun menu(s: Session): List<MenuItem> = listOf(
        MenuItem(if (s.pinned) "取消置顶" else "置顶", if (s.pinned) Lucide.PinOff else Lucide.Pin) { pin(s) },
        MenuItem("重命名", Lucide.Pencil) { renaming = s },
        MenuItem("删除", Lucide.Trash2, danger = true) { deleting = s },
    )
}

/** 手机布局的会话列表（docs/ui.md 3.5）。 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SessionListScreen(app: AppModel, nav: Navigator) {
    val sessions by app.sessions.collectAsState()
    val workers by app.workers.collectAsState()
    val loading by app.sessionsLoading.collectAsState()
    val hasMore by app.sessionsHasMore.collectAsState()
    val error by app.loadError.collectAsState()
    val actions = remember(app, nav) { SessionActions(app, nav) }
    val scope = rememberCoroutineScope()
    var refreshing by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize()) {
        cn.lemonit.limon.ui.shell.RootTitle("对话") {
            IconBtn(Lucide.SquarePen, "新会话", { nav.newChat() })
        }
        PullToRefreshBox(
            isRefreshing = refreshing,
            onRefresh = {
                refreshing = true
                scope.launch {
                    app.refreshSessions()
                    app.refreshWorkers()
                    refreshing = false
                }
            },
            modifier = Modifier.fillMaxSize(),
        ) {
            if (sessions.isEmpty() && !loading) {
                Column(Modifier.fillMaxSize()) {
                    error?.let { ErrorBar(it, Modifier.padding(16.dp)) }
                    EmptyState("还没有会话")
                }
            } else {
                SessionLazyList(app, sessions, workers, hasMore, loading, error, selected = null, compact = false, actions = actions, onOpen = { nav.openSession(it.id) })
            }
        }
    }
    actions.Dialogs()
}

@Composable
fun SessionLazyList(
    app: AppModel,
    sessions: List<Session>,
    workers: List<WorkerInfo>,
    hasMore: Boolean,
    loading: Boolean,
    error: String?,
    selected: String?,
    compact: Boolean,
    actions: SessionActions,
    onOpen: (Session) -> Unit,
    modifier: Modifier = Modifier,
) {
    val state = rememberLazyListState()
    val atEnd by remember { derivedStateOf { state.layoutInfo.visibleItemsInfo.lastOrNull()?.index?.let { it >= state.layoutInfo.totalItemsCount - 3 } ?: false } }
    LaunchedEffect(atEnd, hasMore) { if (atEnd && hasMore) app.loadMoreSessions() }
    val groups = remember(sessions) { groupSessions(sessions) }
    val agents by app.agents.collectAsState()
    LazyColumn(modifier.fillMaxSize(), state = state) {
        if (error != null) item { ErrorBar(error, Modifier.padding(horizontal = 12.dp, vertical = 8.dp)) }
        groups.forEach { (label, list) ->
            item(key = "h:$label") {
                LText(label, Modifier.padding(start = if (compact) 16.dp else 20.dp, top = 14.dp, bottom = 4.dp), style = Limon.type.small, color = Limon.colors.text2)
            }
            items(list, key = { it.id }) { s ->
                if (compact) {
                    SidebarSessionRow(s, workers, s.id == selected, actions, onOpen, agents.agentOf(s))
                } else {
                    SwipeRow(
                        actions = listOf(
                            SwipeAction(if (s.pinned) "取消置顶" else "置顶", if (s.pinned) Lucide.PinOff else Lucide.Pin, Limon.colors.bg3, Limon.colors.text) { actions.pin(s) },
                            SwipeAction("重命名", Lucide.Pencil, Limon.colors.bg3, Limon.colors.text) { actions.renaming = s },
                            SwipeAction("删除", Lucide.Trash2, Limon.colors.danger, Color.White) { actions.deleting = s },
                        ),
                    ) { SessionRow(s, workers, onClick = { onOpen(s) }, menu = actions.menu(s), agent = agents.agentOf(s)) }
                }
            }
        }
        if (loading || hasMore) {
            item(key = "more") { Box(Modifier.fillMaxWidth().padding(16.dp), contentAlignment = Alignment.Center) { if (loading) Spinner() } }
        }
    }
}

/** 按时间分组：置顶 / 今天 / 昨天 / 7 天内 / 更早。 */
fun groupSessions(list: List<Session>, nowMs: Long = TimeFormat.now()): List<Pair<String, List<Session>>> {
    val out = LinkedHashMap<String, MutableList<Session>>()
    list.filter { it.pinned }.takeIf { it.isNotEmpty() }?.let { out["置顶"] = it.toMutableList() }
    list.filter { !it.pinned }.sortedByDescending { it.updatedAt }.forEach { s ->
        out.getOrPut(TimeFormat.group(s.updatedAt, nowMs)) { mutableListOf() }.add(s)
    }
    return out.map { it.key to it.value }
}

/** 会话行：标题、预览（前面是引用的 worker）、时间、状态。 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun SessionRow(s: Session, workers: List<WorkerInfo>, onClick: () -> Unit, menu: List<MenuItem>, agent: AgentDef? = null) {
    var menuOpen by remember { mutableStateOf(false) }
    Box {
        Row(
            Modifier
                .fillMaxWidth()
                .background(Limon.colors.bg)
                .combinedClickable(onClick = onClick, onLongClick = { menuOpen = true })
                .padding(horizontal = 20.dp, vertical = 11.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    StatusMark(s)
                    if (agent != null || s.agentId.isNullOrEmpty()) { AgentBadge(agent, 18.dp); Spacer(Modifier.width(6.dp)) }
                    LText(s.title.ifBlank { "新会话" }, Modifier.weight(1f), style = Limon.type.bodyStrong, maxLines = 1)
                    Spacer(Modifier.width(8.dp))
                    LText(TimeFormat.short(s.updatedAt), style = Limon.type.small, color = Limon.colors.text2, maxLines = 1)
                }
                Spacer(Modifier.height(3.dp))
                PreviewLine(s, workers)
            }
        }
        LMenu(menuOpen, { menuOpen = false }, menu)
    }
}

@Composable
fun StatusMark(s: Session) {
    when {
        s.status == "running" -> { Spinner(14.dp, Limon.colors.accent); Spacer(Modifier.width(6.dp)) }
        s.status == "waiting_confirm" -> { StatusDot(Limon.colors.warning); Spacer(Modifier.width(6.dp)) }
        s.status == "error" -> { StatusDot(Limon.colors.danger); Spacer(Modifier.width(6.dp)) }
    }
    if (s.source == "task") {
        LIcon(Lucide.Clock, tint = Limon.colors.text2, size = 14.dp)
        Spacer(Modifier.width(5.dp))
    }
    if (s.pinned) {
        LIcon(Lucide.Pin, tint = Limon.colors.text2, size = 13.dp)
        Spacer(Modifier.width(5.dp))
    }
}

@Composable
private fun PreviewLine(s: Session, workers: List<WorkerInfo>) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        val refs = s.workers.mapNotNull { id -> workers.firstOrNull { it.id == id } }
        refs.take(2).forEach { w ->
            LIcon(osIcon(w.os), tint = Limon.colors.text2, size = 13.dp)
            Spacer(Modifier.width(3.dp))
            LText(abbrev(w.name), style = Limon.type.small, color = Limon.colors.text2, maxLines = 1)
            Spacer(Modifier.width(8.dp))
        }
        if (refs.size > 2) {
            LText("+${refs.size - 2}", style = Limon.type.small, color = Limon.colors.text2)
            Spacer(Modifier.width(8.dp))
        }
        LText(s.lastMessagePreview.replace('\n', ' '), Modifier.weight(1f), style = Limon.type.sub, color = Limon.colors.text2, maxLines = 1)
    }
}

/** worker 名字缩写：最多 6 个字符。 */
fun abbrev(name: String): String = if (name.length <= 6) name else name.take(6) + "…"

// ---------------- 左滑操作 ----------------

data class SwipeAction(val label: String, val icon: ImageVector, val bg: Color, val fg: Color, val onClick: () -> Unit)

@Composable
fun SwipeRow(actions: List<SwipeAction>, content: @Composable () -> Unit) {
    val density = LocalDensity.current
    val width = with(density) { (72.dp * actions.size).toPx() }
    val offset = remember { Animatable(0f) }
    val scope = rememberCoroutineScope()
    Box(Modifier.fillMaxWidth()) {
        Row(Modifier.matchParentSize(), horizontalArrangement = Arrangement.End) {
            actions.forEach { a ->
                Column(
                    Modifier
                        .width(72.dp)
                        .fillMaxHeight()
                        .background(a.bg)
                        .tap {
                            scope.launch { offset.animateTo(0f) }
                            a.onClick()
                        },
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center,
                ) {
                    LIcon(a.icon, tint = a.fg, size = 18.dp)
                    LText(a.label, style = Limon.type.small, color = a.fg, maxLines = 1)
                }
            }
        }
        Box(
            Modifier
                .offset { IntOffset(offset.value.roundToInt(), 0) }
                .draggable(
                    orientation = Orientation.Horizontal,
                    state = rememberDraggableState { d -> scope.launch { offset.snapTo((offset.value + d).coerceIn(-width, 0f)) } },
                    onDragStopped = { v ->
                        val open = offset.value < -width / 2 || v < -800f
                        offset.animateTo(if (open && v < 800f) -width else 0f)
                    },
                ),
        ) { content() }
    }
}

// ---------------- 平板侧边栏 ----------------

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun SidebarSessionRow(s: Session, workers: List<WorkerInfo>, selected: Boolean, actions: SessionActions, onOpen: (Session) -> Unit, agent: AgentDef?) {
    var menuOpen by remember { mutableStateOf(false) }
    Box(Modifier.padding(horizontal = 8.dp)) {
        Column(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(10.dp))
                .background(if (selected) Limon.colors.bg2 else Color.Transparent)
                .combinedClickable(onClick = { onOpen(s) }, onLongClick = { menuOpen = true })
                .padding(horizontal = 10.dp, vertical = 8.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                StatusMark(s)
                if (agent != null || s.agentId.isNullOrEmpty()) { AgentBadge(agent, 16.dp); Spacer(Modifier.width(6.dp)) }
                LText(s.title.ifBlank { "新会话" }, Modifier.weight(1f), style = Limon.type.body, maxLines = 1)
            }
            PreviewLine(s, workers)
        }
        LMenu(menuOpen, { menuOpen = false }, actions.menu(s))
    }
}

/** 平板 / 宽屏左侧边栏：新会话、会话列表、底部四个入口。 */
@Composable
fun Sidebar(app: AppModel, nav: Navigator, modifier: Modifier, onCollapse: () -> Unit, onNavigate: () -> Unit) {
    val sessions by app.sessions.collectAsState()
    val workers by app.workers.collectAsState()
    val loading by app.sessionsLoading.collectAsState()
    val hasMore by app.sessionsHasMore.collectAsState()
    val error by app.loadError.collectAsState()
    val unread by app.unread.collectAsState()
    val actions = remember(app, nav) { SessionActions(app, nav) }
    Column(modifier.background(Limon.colors.bg).navigationBarsPadding()) {
        Row(Modifier.fillMaxWidth().height(54.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            IconBtn(Lucide.PanelLeft, "收起侧边栏", onCollapse)
            Spacer(Modifier.weight(1f))
        }
        Row(
            Modifier
                .padding(horizontal = 12.dp)
                .fillMaxWidth()
                .height(42.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(Limon.colors.primary)
                .tap { nav.newChat(); onNavigate() }
                .padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            LIcon(Lucide.SquarePen, tint = Limon.colors.onPrimary, size = 18.dp)
            Spacer(Modifier.width(8.dp))
            LText("新会话", style = Limon.type.bodyStrong, color = Limon.colors.onPrimary)
        }
        Box(Modifier.weight(1f)) {
            SessionLazyList(
                app, sessions, workers, hasMore, loading, error,
                selected = if (nav.tab == Tab.Chats) nav.currentSessionId else null,
                compact = true, actions = actions,
                onOpen = { nav.openSession(it.id); onNavigate() },
            )
        }
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(Limon.colors.separator))
        Column(Modifier.padding(8.dp)) {
            listOf(Tab.Workers, Tab.Tasks, Tab.Notifications, Tab.Settings).forEach { t ->
                val on = nav.tab == t
                Row(
                    Modifier
                        .fillMaxWidth()
                        .height(42.dp)
                        .clip(RoundedCornerShape(10.dp))
                        .background(if (on) Limon.colors.bg2 else Color.Transparent)
                        .tap {
                            nav.select(t)
                            onNavigate()
                        }
                        .padding(horizontal = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    LIcon(tabIcon(t), tint = if (on) Limon.colors.accent else Limon.colors.text2, size = 20.dp)
                    Spacer(Modifier.width(12.dp))
                    LText(if (t == Tab.Tasks) "定时任务" else t.label, Modifier.weight(1f), style = Limon.type.body)
                    if (t == Tab.Notifications && unread > 0) Badge(unread)
                }
            }
        }
    }
    actions.Dialogs()
}

/** 顶栏左侧：手机无；平板侧边栏收起时显示「展开侧边栏」。 */
@Composable
fun SidebarToggle(toggle: (() -> Unit)?) {
    if (toggle != null) IconBtn(Lucide.PanelLeft, "展开侧边栏", toggle)
}

private fun List<AgentDef>.agentOf(s: Session): AgentDef? = s.agentId?.let { id -> firstOrNull { it.id == id } }
