package cn.lemonit.limon.ui.notifications

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.app.Navigator
import cn.lemonit.limon.data.Notification
import cn.lemonit.limon.ui.components.EmptyState
import cn.lemonit.limon.ui.components.ErrorBar
import cn.lemonit.limon.ui.components.LIcon
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.LoadingBox
import cn.lemonit.limon.ui.components.Spinner
import cn.lemonit.limon.ui.components.TextLink
import cn.lemonit.limon.ui.components.tap
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.shell.RootTitle
import cn.lemonit.limon.ui.theme.Limon
import cn.lemonit.limon.util.TimeFormat
import kotlinx.coroutines.launch

fun notificationIcon(kind: String): ImageVector = when (kind) {
    "task_done" -> Lucide.CircleCheck
    "task_failed" -> Lucide.CircleX
    "confirm" -> Lucide.ShieldAlert
    "session_error" -> Lucide.TriangleAlert
    else -> Lucide.Bell
}

@Composable
fun notificationTint(kind: String): Color = when (kind) {
    "task_done" -> Limon.colors.green
    "task_failed", "session_error" -> Limon.colors.danger
    "confirm" -> Limon.colors.warning
    else -> Limon.colors.text2
}

/** 通知（docs/ui.md 3.8）。 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NotificationsScreen(app: AppModel, nav: Navigator) {
    val items = remember { mutableStateListOf<Notification>() }
    var loading by remember { mutableStateOf(true) }
    var more by remember { mutableStateOf(false) }
    var loadingMore by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var refreshing by remember { mutableStateOf(false) }
    val version by app.notificationsVersion.collectAsState()
    val unread by app.unread.collectAsState()
    val scope = rememberCoroutineScope()

    suspend fun load() {
        val api = app.api ?: return
        runCatching { api.notifications() }
            .onSuccess {
                items.clear()
                items.addAll(it.items)
                more = it.items.size >= 50
                app.unread.value = it.unread
                error = null
            }
            .onFailure { error = app.handle(it) }
        loading = false
    }
    LaunchedEffect(version) { load() }

    fun open(n: Notification) {
        val api = app.api ?: return
        if (!n.read) {
            val i = items.indexOfFirst { it.id == n.id }
            if (i >= 0) items[i] = n.copy(read = true)
            app.unread.value = (app.unread.value - 1).coerceAtLeast(0)
            scope.launch { runCatching { api.markRead(listOf(n.id)) } }
        }
        n.sessionId?.let { nav.openSession(it) }
    }

    Column(Modifier.fillMaxSize()) {
        RootTitle("通知") {
            TextLink("全部已读", {
                val api = app.api ?: return@TextLink
                scope.launch {
                    runCatching { api.markAllRead() }
                        .onSuccess {
                            for (i in items.indices) items[i] = items[i].copy(read = true)
                            app.setUnread(0)
                        }
                        .onFailure { error = app.handle(it) }
                }
            }, enabled = unread > 0)
        }
        error?.let { ErrorBar(it, Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) }
        PullToRefreshBox(refreshing, { refreshing = true; scope.launch { load(); refreshing = false } }, Modifier.fillMaxSize()) {
            when {
                loading -> LoadingBox()
                items.isEmpty() -> EmptyState(Lucide.Bell, "没有通知")
                else -> {
                    val state = rememberLazyListState()
                    val atEnd by remember { derivedStateOf { (state.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0) >= state.layoutInfo.totalItemsCount - 3 } }
                    LaunchedEffect(atEnd, more) {
                        if (atEnd && more && !loadingMore) {
                            val api = app.api ?: return@LaunchedEffect
                            loadingMore = true
                            runCatching { api.notifications(before = items.last().createdAt) }.onSuccess { r ->
                                val known = items.map { it.id }.toSet()
                                items.addAll(r.items.filter { it.id !in known })
                                more = r.items.size >= 50
                            }
                            loadingMore = false
                        }
                    }
                    LazyColumn(Modifier.fillMaxSize(), state = state) {
                        items(items, key = { it.id }) { n -> NotificationRow(n) { open(n) } }
                        if (loadingMore) item { Box(Modifier.fillMaxWidth().padding(16.dp), contentAlignment = Alignment.Center) { Spinner() } }
                    }
                }
            }
        }
    }
}

@Composable
fun NotificationRow(n: Notification, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min).tap(onClick = onClick)) {
        // 未读：左侧主色竖条
        Box(Modifier.width(3.dp).fillMaxHeight().background(if (n.read) Color.Transparent else Limon.colors.primary))
        Row(Modifier.weight(1f).padding(start = 14.dp, end = 16.dp, top = 12.dp, bottom = 12.dp)) {
            LIcon(notificationIcon(n.kind), tint = notificationTint(n.kind), size = 20.dp)
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    LText(n.title, Modifier.weight(1f), style = if (n.read) Limon.type.body else Limon.type.bodyStrong, maxLines = 1)
                    Spacer(Modifier.width(8.dp))
                    LText(TimeFormat.short(n.createdAt), style = Limon.type.small, color = Limon.colors.text2)
                }
                if (n.body.isNotBlank()) LText(n.body, style = Limon.type.sub, color = Limon.colors.text2, maxLines = 3)
            }
        }
    }
}
