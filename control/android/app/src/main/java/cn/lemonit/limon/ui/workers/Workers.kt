package cn.lemonit.limon.ui.workers

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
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
import cn.lemonit.limon.app.Route
import cn.lemonit.limon.data.McpServer
import cn.lemonit.limon.data.McpServerInput
import cn.lemonit.limon.data.Permission
import cn.lemonit.limon.data.WorkerInfo
import cn.lemonit.limon.ui.components.EmptyState
import cn.lemonit.limon.ui.components.ErrorBar
import cn.lemonit.limon.ui.components.IconBtn
import cn.lemonit.limon.ui.components.LIcon
import cn.lemonit.limon.ui.components.LSwitch
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.ListRow
import cn.lemonit.limon.ui.components.LoadingBox
import cn.lemonit.limon.ui.components.PrimaryButton
import cn.lemonit.limon.ui.components.RowDivider
import cn.lemonit.limon.ui.components.Section
import cn.lemonit.limon.ui.components.StatusDot
import cn.lemonit.limon.ui.components.TopBar
import cn.lemonit.limon.ui.components.tap
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.shell.RootTitle
import cn.lemonit.limon.ui.theme.Limon
import cn.lemonit.limon.util.TimeFormat
import kotlinx.coroutines.launch

/** 按系统区分的电脑图标。 */
fun osIcon(os: String): ImageVector = when (os.lowercase()) {
    "macos", "darwin" -> Lucide.Laptop
    "windows" -> Lucide.Monitor
    else -> Lucide.SquareTerminal
}

fun osName(os: String): String = when (os.lowercase()) {
    "macos", "darwin" -> "macOS"
    "windows" -> "Windows"
    "linux" -> "Linux"
    else -> os
}

fun onlineText(w: WorkerInfo): String = if (w.online) "在线" else "离线" + (if (w.lastSeen > 0) " · ${TimeFormat.short(w.lastSeen)}" else "")

@Composable
fun mcpStateColor(state: String): Color = when (state) {
    "connected" -> Limon.colors.green
    "connecting" -> Limon.colors.warning
    "error" -> Limon.colors.danger
    else -> Limon.colors.text2.copy(alpha = 0.5f)
}

fun mcpStateText(state: String): String = when (state) {
    "connected" -> "已连接"
    "connecting" -> "连接中"
    "error" -> "出错"
    "disabled" -> "已停用"
    "offline" -> "离线"
    else -> state
}

/** Worker 列表（docs/ui.md 3.3）。 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun WorkerListScreen(app: AppModel, nav: Navigator) {
    val workers by app.workers.collectAsState()
    val scope = rememberCoroutineScope()
    var refreshing by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { app.refreshWorkers() }
    Column(Modifier.fillMaxSize()) {
        RootTitle("Worker")
        PullToRefreshBox(refreshing, { refreshing = true; scope.launch { app.refreshWorkers(); refreshing = false } }, Modifier.fillMaxSize()) {
            if (workers.isEmpty()) {
                EmptyState(Lucide.Monitor, "管理员还没有给你分配 Worker")
            } else {
                LazyColumn(Modifier.fillMaxSize()) {
                    items(workers.sortedWith(compareByDescending<WorkerInfo> { it.online }.thenBy { it.name }), key = { it.id }) { w ->
                        WorkerRow(w) { nav.push(Route.WorkerDetail(w.id)) }
                    }
                }
            }
        }
    }
}

@Composable
fun WorkerRow(w: WorkerInfo, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().tap(onClick = onClick).padding(horizontal = 20.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(40.dp).background(Limon.colors.bg2, cn.lemonit.limon.ui.components.RadiusControl), contentAlignment = Alignment.Center) {
            LIcon(osIcon(w.os), tint = if (w.online) Limon.colors.text else Limon.colors.text2, size = 22.dp)
        }
        Spacer(Modifier.width(14.dp))
        Column(Modifier.weight(1f)) {
            LText(w.name, style = Limon.type.bodyStrong, maxLines = 1)
            Row(verticalAlignment = Alignment.CenterVertically) {
                StatusDot(if (w.online) Limon.colors.green else Limon.colors.text2.copy(alpha = 0.5f), size = 7.dp)
                Spacer(Modifier.width(6.dp))
                LText(onlineText(w), style = Limon.type.sub, color = Limon.colors.text2, maxLines = 1)
            }
            LText(listOf(osName(w.os), w.hostname).filter { it.isNotBlank() }.joinToString(" · "), style = Limon.type.small, color = Limon.colors.text2, maxLines = 1)
        }
        if (w.mcpCount > 0) LText("${w.mcpCount} 个 MCP", style = Limon.type.small, color = Limon.colors.text2)
        Spacer(Modifier.width(4.dp))
        LIcon(Lucide.ChevronRight, tint = Limon.colors.text2, size = 18.dp)
    }
}

/** Worker 详情（docs/ui.md 3.4）：信息 + MCP。 */
@Composable
fun WorkerDetailScreen(app: AppModel, nav: Navigator, id: String, onBack: (() -> Unit)?) {
    val workers by app.workers.collectAsState()
    val w = workers.firstOrNull { it.id == id }
    val mcp = remember { mutableStateListOf<McpServer>() }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    suspend fun load() {
        val api = app.api ?: return
        runCatching { api.workerMcp(id) }
            .onSuccess { mcp.clear(); mcp.addAll(it); error = null }
            .onFailure { error = app.handle(it) }
        loading = false
    }
    LaunchedEffect(id) { load() }
    Column(Modifier.fillMaxSize()) {
        TopBar(w?.name ?: "Worker", onBack = onBack)
        if (w == null) {
            LoadingBox()
            return@Column
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(bottom = 16.dp)) {
            Section {
                ListRow("状态", icon = osIcon(w.os), value = onlineText(w), trailing = { StatusDot(if (w.online) Limon.colors.green else Limon.colors.text2.copy(alpha = 0.5f)) })
                RowDivider(48.dp)
                ListRow("主机名", value = w.hostname.ifBlank { "—" })
                RowDivider()
                ListRow("系统 / 架构", value = listOf(osName(w.os), w.arch).filter { it.isNotBlank() }.joinToString(" / "))
                RowDivider()
                ListRow("版本", value = w.version.ifBlank { "—" })
                RowDivider()
                ListRow("图形界面", value = if (w.hasGui) "有" else "无")
                RowDivider()
                ListRow("权限上限", value = Permission.of(w.maxPermission).label)
            }
            PrimaryButton("用它开新会话", { nav.newChat(w.id) }, Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp))
            Row(Modifier.fillMaxWidth().padding(start = 22.dp, end = 12.dp, top = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                LText("MCP 服务器", Modifier.weight(1f), style = Limon.type.sub, color = Limon.colors.text2)
                IconBtn(Lucide.Plus, "添加 MCP", { nav.push(Route.McpEdit(w.id, null)) }, size = 34.dp, iconSize = 20.dp, tint = Limon.colors.accent)
            }
            error?.let { ErrorBar(it, Modifier.padding(horizontal = 16.dp)) }
            when {
                loading -> Box(Modifier.fillMaxWidth().height(80.dp)) { LoadingBox() }
                mcp.isEmpty() -> LText("这台 Worker 还没有配置 MCP", Modifier.padding(horizontal = 22.dp, vertical = 8.dp), style = Limon.type.sub, color = Limon.colors.text2)
                else -> Section {
                    mcp.forEachIndexed { i, m ->
                        if (i > 0) RowDivider()
                        McpRow(m, onClick = { nav.push(Route.McpEdit(w.id, m.id)) }, onToggle = { on ->
                            val api = app.api ?: return@McpRow
                            mcp[i] = m.copy(enabled = on)
                            scope.launch {
                                runCatching { api.putWorkerMcp(w.id, m.id, m.toInput().copy(enabled = on)) }
                                    .onFailure { error = app.handle(it) }
                                load()
                            }
                        })
                    }
                }
            }
        }
    }
}

fun McpServer.toInput() = McpServerInput(
    name = name, enabled = enabled, trusted = trusted, transport = transport, command = command, args = args, env = env, cwd = cwd, url = url, headers = headers,
)

/** MCP 行：名字、传输方式、状态点、工具数；出错时显示错误原文。 */
@Composable
fun McpRow(m: McpServer, onClick: (() -> Unit)?, onToggle: ((Boolean) -> Unit)?) {
    Row(
        Modifier.fillMaxWidth().then(if (onClick != null) Modifier.tap(onClick = onClick) else Modifier).padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        StatusDot(mcpStateColor(m.status.state))
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            LText(m.name, style = Limon.type.body, maxLines = 1)
            val tools = m.status.tools.size
            LText(
                listOf(if (m.transport == "http") "HTTP" else "stdio", mcpStateText(m.status.state), if (tools > 0) "$tools 个工具" else "").filter { it.isNotEmpty() }.joinToString(" · "),
                style = Limon.type.small, color = Limon.colors.text2, maxLines = 1,
            )
            if (m.status.state == "error" && m.status.error.isNotBlank()) {
                LText(m.status.error, style = Limon.type.small, color = Limon.colors.danger, maxLines = 4)
            }
        }
        if (onToggle != null) {
            Spacer(Modifier.width(8.dp))
            LSwitch(m.enabled, onToggle)
        }
    }
}
