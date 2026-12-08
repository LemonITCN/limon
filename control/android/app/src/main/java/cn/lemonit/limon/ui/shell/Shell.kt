package cn.lemonit.limon.ui.shell

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.app.Navigator
import cn.lemonit.limon.app.Route
import cn.lemonit.limon.app.Tab
import cn.lemonit.limon.ui.chat.ChatScreen
import cn.lemonit.limon.ui.components.LIcon
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.login.ChangePasswordScreen
import cn.lemonit.limon.ui.notifications.NotificationsScreen
import cn.lemonit.limon.ui.sessions.SessionListScreen
import cn.lemonit.limon.ui.sessions.Sidebar
import cn.lemonit.limon.ui.settings.AboutScreen
import cn.lemonit.limon.ui.settings.AccountScreen
import cn.lemonit.limon.ui.settings.AppearanceScreen
import cn.lemonit.limon.ui.settings.DevicesScreen
import cn.lemonit.limon.ui.settings.LicensesScreen
import cn.lemonit.limon.ui.settings.McpPluginsScreen
import cn.lemonit.limon.ui.settings.NotifyPrefsScreen
import cn.lemonit.limon.ui.settings.SecurityScreen
import cn.lemonit.limon.ui.settings.SettingsScreen
import cn.lemonit.limon.ui.settings.TotpSetupScreen
import cn.lemonit.limon.ui.tasks.TaskEditScreen
import cn.lemonit.limon.ui.tasks.TaskListScreen
import cn.lemonit.limon.ui.theme.Limon
import cn.lemonit.limon.ui.workers.McpEditScreen
import cn.lemonit.limon.ui.workers.WorkerDetailScreen
import cn.lemonit.limon.ui.workers.WorkerListScreen

/** 布局信息（docs/ui.md 2 的断点）：< 600 手机，600–1000 平板竖屏 / 小窗口（侧边栏收起），≥ 1000 宽屏。 */
data class ShellInfo(
    val phone: Boolean,
    /** 主区左上角显示「展开侧边栏」按钮（侧边栏收起时） */
    val toggleSidebar: (() -> Unit)?,
    /** ≥ 1200：会话页可开右侧「会话设置」面板 */
    val wide: Boolean,
)

val LocalShell = staticCompositionLocalOf { ShellInfo(phone = true, toggleSidebar = null, wide = false) }

@Composable
fun MainShell(app: AppModel, nav: Navigator) {
    BoxWithConstraints(Modifier.fillMaxSize().background(Limon.colors.bg)) {
        val w = maxWidth
        if (w < 600.dp) PhoneShell(app, nav) else TabletShell(app, nav, docked = w >= 1000.dp, wide = w >= 1200.dp)
    }
}

@Composable
private fun PhoneShell(app: AppModel, nav: Navigator) {
    BackHandler(enabled = nav.canPop) { nav.pop() }
    val top = nav.top
    val showTabs = top !is Route.Chat
    CompositionLocalProvider(LocalShell provides ShellInfo(phone = true, toggleSidebar = null, wide = false)) {
        Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))) {
            Box(Modifier.weight(1f).fillMaxWidth()) { RouteContent(app, nav, top) }
            if (showTabs) TabBar(app, nav)
        }
    }
}

@Composable
private fun TabBar(app: AppModel, nav: Navigator) {
    val unread by app.unread.collectAsState()
    Column(Modifier.fillMaxWidth().background(Limon.colors.bg).navigationBarsPadding()) {
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(Limon.colors.separator))
        Row(Modifier.fillMaxWidth().height(56.dp), horizontalArrangement = Arrangement.SpaceEvenly) {
            Tab.entries.forEach { t ->
                val on = nav.tab == t
                Column(
                    Modifier
                        .weight(1f)
                        .fillMaxHeight()
                        .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { nav.select(t) },
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center,
                ) {
                    val tint = if (on) Limon.colors.accent else Limon.colors.text2
                    Box {
                        LIcon(tabIcon(t), tint = tint, size = 23.dp)
                        if (t == Tab.Notifications && unread > 0) Badge(unread, Modifier.align(Alignment.TopEnd).offset(x = 10.dp, y = (-4).dp))
                    }
                    LText(t.label, style = Limon.type.small, color = tint, maxLines = 1)
                }
            }
        }
    }
}

@Composable
fun Badge(n: Long, modifier: Modifier = Modifier) {
    Box(
        modifier
            .background(Limon.colors.danger, androidx.compose.foundation.shape.RoundedCornerShape(9.dp))
            .padding(horizontal = 5.dp),
        contentAlignment = Alignment.Center,
    ) {
        LText(if (n > 99) "99+" else n.toString(), style = Limon.type.small.copy(fontSize = androidx.compose.ui.unit.TextUnit(10f, androidx.compose.ui.unit.TextUnitType.Sp)), color = androidx.compose.ui.graphics.Color.White, maxLines = 1)
    }
}

fun tabIcon(t: Tab): ImageVector = when (t) {
    Tab.Chats -> Lucide.MessageSquare
    Tab.Workers -> Lucide.Monitor
    Tab.Tasks -> Lucide.CalendarClock
    Tab.Notifications -> Lucide.Bell
    Tab.Settings -> Lucide.Settings
}

@Composable
private fun TabletShell(app: AppModel, nav: Navigator, docked: Boolean, wide: Boolean) {
    var collapsed by rememberSaveable { mutableStateOf(false) }
    var overlay by remember { mutableStateOf(false) }
    val sidebarVisible = docked && !collapsed
    BackHandler(enabled = overlay) { overlay = false }
    BackHandler(enabled = !overlay && nav.canPop && nav.top !is Route.Chat) { nav.pop() }
    // 平板上「对话」入口的主区总显示会话页：栈里只有列表时开一个新会话
    LaunchedEffect(nav.tab, nav.top) {
        if (nav.tab == Tab.Chats && nav.top is Route.Sessions) nav.newChat()
    }
    val toggle: () -> Unit = { if (docked) collapsed = !collapsed else overlay = !overlay }
    CompositionLocalProvider(LocalShell provides ShellInfo(phone = false, toggleSidebar = if (sidebarVisible) null else toggle, wide = wide)) {
        Box(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))) {
            Row(Modifier.fillMaxSize()) {
                if (sidebarVisible) {
                    Sidebar(app, nav, Modifier.width(280.dp).fillMaxHeight(), onCollapse = { collapsed = true }, onNavigate = {})
                    Box(Modifier.width(0.5.dp).fillMaxHeight().background(Limon.colors.separator))
                }
                Box(Modifier.weight(1f).fillMaxHeight()) {
                    val top = nav.top
                    if (top !is Route.Sessions) RouteContent(app, nav, top)
                }
            }
            AnimatedVisibility(overlay, enter = fadeIn(), exit = fadeOut()) {
                Box(Modifier.fillMaxSize().background(Limon.colors.scrim).clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { overlay = false })
            }
            AnimatedVisibility(overlay, enter = slideInHorizontally { -it }, exit = slideOutHorizontally { -it }) {
                Sidebar(
                    app, nav,
                    Modifier.width(300.dp).fillMaxHeight().background(Limon.colors.bg),
                    onCollapse = { overlay = false },
                    onNavigate = { overlay = false },
                )
            }
        }
    }
}

/** 按路由显示页面。 */
@Composable
fun RouteContent(app: AppModel, nav: Navigator, r: Route) {
    val back: (() -> Unit)? = if (nav.canPop && !(r is Route.Chat && !LocalShell.current.phone)) ({ nav.pop() }) else null
    when (r) {
        Route.Sessions -> SessionListScreen(app, nav)
        is Route.Chat -> ChatScreen(app, nav, r.controller, onBack = back)
        Route.Workers -> WorkerListScreen(app, nav)
        is Route.WorkerDetail -> WorkerDetailScreen(app, nav, r.id, onBack = back)
        is Route.McpEdit -> McpEditScreen(app, r.workerId, r.mcpId, onDone = { nav.pop() }, onBack = back)
        Route.Tasks -> TaskListScreen(app, nav)
        is Route.TaskEdit -> TaskEditScreen(app, nav, r.id, onBack = back)
        Route.Notifications -> NotificationsScreen(app, nav)
        Route.Settings -> SettingsScreen(app, nav)
        Route.Account -> AccountScreen(app, nav, onBack = back)
        Route.Security -> SecurityScreen(app, nav, onBack = back)
        Route.TotpSetup -> TotpSetupScreen(app, onDone = { nav.pop() }, onBack = back)
        Route.Devices -> DevicesScreen(app, onBack = back)
        Route.McpPlugins -> McpPluginsScreen(app, nav, onBack = back)
        Route.NotifyPrefs -> NotifyPrefsScreen(app, onBack = back)
        Route.Appearance -> AppearanceScreen(app, onBack = back)
        Route.About -> AboutScreen(app, nav, onBack = back)
        Route.Licenses -> LicensesScreen(onBack = back)
        Route.ChangePassword -> ChangePasswordScreen(app, forced = false, onDone = { nav.pop() }, onBack = back)
        Route.Agents -> cn.lemonit.limon.ui.agents.AgentsScreen(app, nav, onBack = back)
        is Route.AgentEdit -> cn.lemonit.limon.ui.agents.AgentEditScreen(app, nav, r.id, onBack = back)
        Route.Skills -> cn.lemonit.limon.ui.settings.SkillsScreen(app, nav, onBack = back)
        is Route.SkillEdit -> cn.lemonit.limon.ui.settings.SkillEditScreen(app, nav, r.id, onBack = back)
        Route.Memory -> cn.lemonit.limon.ui.settings.MemoryScreen(app, onBack = back)
        Route.Instructions -> cn.lemonit.limon.ui.settings.InstructionsScreen(app, onBack = back)
        Route.BrowserSettings -> cn.lemonit.limon.browser.BrowserSettingsScreen(app, cn.lemonit.limon.browser.LocalBrowser.current, onBack = back)
        Route.SavedPasswords -> cn.lemonit.limon.ui.settings.SavedPasswordsScreen(app, onBack = back)
    }
}

/** 入口页的大标题：平板侧边栏收起时左侧带「展开侧边栏」按钮。 */
@Composable
fun RootTitle(text: String, actions: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit = {}) {
    val toggle = LocalShell.current.toggleSidebar
    cn.lemonit.limon.ui.components.PageTitle(
        text,
        leading = toggle?.let { t -> { cn.lemonit.limon.ui.components.IconBtn(Lucide.PanelLeft, "展开侧边栏", t) } },
        actions = actions,
    )
}
