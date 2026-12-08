package cn.lemonit.limon.ui.chat

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.app.ChatController
import cn.lemonit.limon.app.Navigator
import cn.lemonit.limon.ui.components.ConfirmDialog
import cn.lemonit.limon.ui.components.ErrorBar
import cn.lemonit.limon.ui.components.IconBtn
import cn.lemonit.limon.ui.components.InputDialog
import cn.lemonit.limon.ui.components.LMenu
import cn.lemonit.limon.ui.components.LIcon
import cn.lemonit.limon.ui.components.LSwitch
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.LocalToaster
import cn.lemonit.limon.ui.components.MenuItem
import cn.lemonit.limon.ui.components.RadiusCard
import cn.lemonit.limon.ui.components.Spinner
import cn.lemonit.limon.ui.components.TopBar
import cn.lemonit.limon.ui.components.tap
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.components.LimonMascot
import cn.lemonit.limon.ui.shell.LocalShell
import cn.lemonit.limon.ui.theme.Limon

/** 会话页（docs/ui.md 3.6）。 */
@Composable
fun ChatScreen(app: AppModel, nav: Navigator, c: ChatController, onBack: (() -> Unit)?) {
    val shell = LocalShell.current
    val host = LocalRendererHost.current
    val toaster = LocalToaster.current
    val colors = Limon.colors
    var panelOpen by rememberSaveable { mutableStateOf(true) }
    var sheet by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    val models by app.models.collectAsState()
    val workers by app.workers.collectAsState()
    val agents by app.agents.collectAsState()

    if (host != null) {
        LaunchedEffect(colors.dark, shell.phone) { host.bridge.setTheme(colors.dark, compact = shell.phone) }
        DisposableEffect(c, host) {
            c.attach(host.bridge)
            onDispose { c.detach(host.bridge) }
        }
        // 回复者的头像与名字：打开 / 切换会话、新会话换智能体、智能体列表取到后都重新告诉渲染器
        val assistant = c.assistant(agents)
        LaunchedEffect(c, host, assistant) { host.bridge.run("setAssistant", assistant) }
    }
    LaunchedEffect(models) { if (c.isNew && (c.draftModel == null || models.none { it.ref == c.draftModel })) models.firstOrNull { it.kind == "chat" }?.let { c.setModel(it.ref) } }

    val showPanel = shell.wide && panelOpen
    Row(Modifier.fillMaxSize()) {
        Column(Modifier.weight(1f).fillMaxHeight()) {
            TopBar(
                c.title,
                onBack = onBack,
                leading = shell.toggleSidebar?.let { t -> { IconBtn(Lucide.PanelLeft, "展开侧边栏", t) } },
                onTitleClick = if (c.isNew) null else ({ renaming = true }),
                subtitle = c.modelInfo(models)?.shownName,
                titleIcon = {
                    // 智能体还没取到（或已删除）时不显示，免得误显示成默认的柠檬宝宝
                    val a = c.agent(agents)
                    if (a != null || c.agentId.isNullOrEmpty()) cn.lemonit.limon.ui.agents.AgentBadge(a, 26.dp)
                },
            ) {
                val browser = cn.lemonit.limon.browser.LocalBrowser.current
                val browserOn by app.settings.collectAsState()
                if (browser != null && browserOn.browserEnabled) IconBtn(Lucide.Globe, "浏览器", { browser.openPage(c.sessionId) })
                IconBtn(Lucide.SlidersHorizontal, "会话设置", { if (shell.wide) panelOpen = !panelOpen else sheet = true })
                if (!c.isNew) {
                    Box {
                        IconBtn(Lucide.Ellipsis, "更多", { menu = true })
                        LMenu(
                            menu, { menu = false },
                            listOf(
                                MenuItem("重命名", Lucide.Pencil) { renaming = true },
                                MenuItem("删除会话", Lucide.Trash2, danger = true) { deleting = true },
                            ),
                        )
                    }
                }
            }
            cn.lemonit.limon.browser.LocalBrowser.current?.let { cn.lemonit.limon.browser.ChatBrowserBar(it, c.sessionId) }
            Box(Modifier.weight(1f).fillMaxWidth().background(colors.bg)) {
                if (host != null) RendererView(host, colors.bg, Modifier.fillMaxSize())
                if (c.isNew) NewChatEmpty(c, agents, workers.isNotEmpty() && c.workers.isNotEmpty() && c.canUseComputer) { c.text = it }
                if (c.loading) Box(Modifier.fillMaxSize().background(colors.bg), contentAlignment = Alignment.Center) { Spinner(26.dp) }
            }
            c.error?.let { ErrorBar(it, Modifier.padding(horizontal = 12.dp, vertical = 6.dp), action = "关闭", onAction = { c.error = null }) }
            Composer(app, c, onSend = { host?.let { c.send(it.bridge) } })
        }
        if (showPanel) {
            Box(Modifier.width(0.5.dp).fillMaxHeight().background(colors.separator))
            Column(Modifier.width(320.dp).fillMaxHeight().verticalScroll(rememberScrollState())) {
                Row(Modifier.fillMaxWidth().height(54.dp).padding(start = 16.dp, end = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    LText("会话设置", Modifier.weight(1f), style = Limon.type.title)
                    IconBtn(Lucide.X, "关闭", { panelOpen = false })
                }
                SessionSettings(app, c)
            }
        }
    }

    if (sheet) {
        cn.lemonit.limon.ui.components.Sheet({ sheet = false }, title = "会话设置") { SessionSettings(app, c) }
    }
    if (renaming) InputDialog("重命名", c.session?.title.orEmpty(), "会话标题", onDone = c::rename, onDismiss = { renaming = false })
    if (deleting) {
        ConfirmDialog("删除会话？", "消息和附件会一起删除，不能恢复。", "删除", onConfirm = {
            val id = c.sessionId
            c.delete { if (id != null) nav.closeSession(id) }
        }, onDismiss = { deleting = false }, danger = true)
    }
    c.viewer?.let { (id, name) -> ImageViewer(app, id, name, onDismiss = { c.viewer = null }, toast = toaster::show) }
}

/** 新会话的空白态：中间 3 个示例提示，点了填入输入框。 */
@Composable
private fun NewChatEmpty(c: ChatController, agents: List<cn.lemonit.limon.data.AgentDef>, hasWorkers: Boolean, onPick: (String) -> Unit) {
    val a = c.agent(agents)
    Column(Modifier.fillMaxSize().background(Limon.colors.bg).verticalScroll(rememberScrollState())) {
        // 智能体选择（docs/ui.md 6.1）
        Spacer(Modifier.height(8.dp))
        cn.lemonit.limon.ui.agents.AgentPickerRow(agents, c.draftAgentId, { c.selectAgent(it) })
        Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            LIcon(Lucide.EyeOff, tint = Limon.colors.text2, size = 16.dp)
            Spacer(Modifier.width(8.dp))
            LText(if (c.memoryAllowed) "无痕（不用也不留下记忆）" else "这个智能体不使用记忆", Modifier.weight(1f), style = Limon.type.sub, color = Limon.colors.text2)
            LSwitch(c.draftIncognito || !c.memoryAllowed, { c.draftIncognito = it }, enabled = c.memoryAllowed)
        }
        Box(Modifier.fillMaxWidth().weight(1f, fill = false).padding(top = 24.dp), contentAlignment = Alignment.Center) {
            Column(Modifier.widthIn(max = 460.dp).padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                if (a == null) LimonMascot(if (LocalShell.current.phone) 96.dp else 112.dp) else cn.lemonit.limon.ui.agents.AgentBadge(a, 52.dp)
                Spacer(Modifier.height(if (a == null) 10.dp else 14.dp))
                val greeting = a?.greeting?.ifBlank { null } ?: if (hasWorkers) "要在这台电脑上做什么？" else "有什么可以帮你？"
                LText(greeting, style = Limon.type.title, align = TextAlign.Center)
                Spacer(Modifier.height(20.dp))
                val examples = a?.examples?.filter { it.isNotBlank() }?.takeIf { it.isNotEmpty() } ?: ChatController.examples(hasWorkers)
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    examples.forEach { e ->
                        LText(
                            e,
                            Modifier
                                .fillMaxWidth()
                                .clip(RadiusCard)
                                .background(Limon.colors.bg2)
                                .tap { onPick(e) }
                                .padding(horizontal = 16.dp, vertical = 12.dp),
                            style = Limon.type.body,
                        )
                    }
                }
            }
        }
    }
}
