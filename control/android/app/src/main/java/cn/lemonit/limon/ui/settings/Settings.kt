package cn.lemonit.limon.ui.settings

import android.Manifest
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import cn.lemonit.limon.BuildConfig
import cn.lemonit.limon.app.AndroidPlatform
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.app.Navigator
import cn.lemonit.limon.app.Route
import cn.lemonit.limon.app.UpdateState
import cn.lemonit.limon.backend.Core
import cn.lemonit.limon.data.McpServer
import cn.lemonit.limon.data.NotifyPrefs
import cn.lemonit.limon.data.SavedCredential
import cn.lemonit.limon.data.TokenInfo
import cn.lemonit.limon.ui.components.ConfirmDialog
import cn.lemonit.limon.ui.components.EmptyState
import cn.lemonit.limon.ui.components.ErrorBar
import cn.lemonit.limon.ui.components.Field
import cn.lemonit.limon.ui.components.FieldLabel
import cn.lemonit.limon.ui.components.IconBtn
import cn.lemonit.limon.ui.components.LIcon
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.ListRow
import cn.lemonit.limon.ui.components.LoadingBox
import cn.lemonit.limon.ui.components.LocalToaster
import cn.lemonit.limon.ui.components.PrimaryButton
import cn.lemonit.limon.ui.components.RowDivider
import cn.lemonit.limon.ui.components.Section
import cn.lemonit.limon.ui.components.Segmented
import cn.lemonit.limon.ui.components.Spinner
import cn.lemonit.limon.ui.components.SwitchRow
import cn.lemonit.limon.ui.components.Tag
import cn.lemonit.limon.ui.components.TextLink
import cn.lemonit.limon.ui.components.TopBar
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.login.LimonLogo
import cn.lemonit.limon.ui.components.LimonMascot
import cn.lemonit.limon.ui.shell.RootTitle
import cn.lemonit.limon.ui.theme.Limon
import cn.lemonit.limon.ui.workers.McpRow
import cn.lemonit.limon.util.TimeFormat
import kotlinx.coroutines.launch

/** 设置首页（docs/ui.md 3.9）。 */
@Composable
fun SettingsScreen(app: AppModel, nav: Navigator) {
    val me by app.me.collectAsState()
    val settings by app.settings.collectAsState()
    val update by app.updater.state.collectAsState()
    var confirmLogout by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { app.refreshMe() }
    Column(Modifier.fillMaxSize()) {
        RootTitle("设置")
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 16.dp)) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                LimonLogo(48.dp)
                Spacer(Modifier.width(14.dp))
                Column(Modifier.weight(1f)) {
                    LText(me?.user?.shownName ?: settings.username, style = Limon.type.title, maxLines = 1)
                    LText(settings.server.substringBefore('#'), style = Limon.type.sub, color = Limon.colors.text2, maxLines = 1)
                }
            }
            Section(title = "AI") {
                ListRow("智能体", icon = Lucide.Bot, chevron = true, onClick = { nav.push(Route.Agents) })
                RowDivider(48.dp)
                ListRow("Skills", icon = Lucide.BookOpen, chevron = true, onClick = { nav.push(Route.Skills) })
                RowDivider(48.dp)
                ListRow("记忆", icon = Lucide.Brain, chevron = true, onClick = { nav.push(Route.Memory) })
                RowDivider(48.dp)
                ListRow("指令", icon = Lucide.FileText, chevron = true, onClick = { nav.push(Route.Instructions) })
                RowDivider(48.dp)
                ListRow("MCP 插件", icon = Lucide.Plug, chevron = true, onClick = { nav.push(Route.McpPlugins) })
            }
            Section {
                ListRow("账号", icon = Lucide.User, value = me?.user?.username, chevron = true, onClick = { nav.push(Route.Account) })
                RowDivider(48.dp)
                ListRow("安全", icon = Lucide.Shield, value = twofaLabel(me?.security?.twofaMode), chevron = true, onClick = { nav.push(Route.Security) })
                RowDivider(48.dp)
                ListRow("通知", icon = Lucide.Bell, chevron = true, onClick = { nav.push(Route.NotifyPrefs) })
                RowDivider(48.dp)
                ListRow("外观", icon = Lucide.Palette, value = themeLabel(settings.theme), chevron = true, onClick = { nav.push(Route.Appearance) })
                RowDivider(48.dp)
                ListRow("内置浏览器", icon = Lucide.Globe, value = if (settings.browserEnabled) "已开启" else "已关闭", chevron = true, onClick = { nav.push(Route.BrowserSettings) })
                RowDivider(48.dp)
                SwitchRow("允许 AI 获取位置", settings.locationEnabled, { on -> app.store.update { it.copy(locationEnabled = on) } }, icon = Lucide.Map)
                RowDivider(48.dp)
                ListRow("已保存的网站密码", icon = Lucide.KeyRound, chevron = true, onClick = { nav.push(Route.SavedPasswords) })
                RowDivider(48.dp)
                ListRow("关于", icon = Lucide.Info, chevron = true, onClick = { nav.push(Route.About) }, trailing = {
                    if (update is UpdateState.Available) Tag("有新版本", color = Limon.colors.accent)
                })
            }
            Section {
                ListRow("退出登录", icon = Lucide.LogOut, iconTint = Limon.colors.danger, titleColor = Limon.colors.danger, onClick = { confirmLogout = true })
            }
        }
    }
    if (confirmLogout) ConfirmDialog("退出登录？", "这台设备会从服务器注销。", "退出登录", onConfirm = { app.logout() }, onDismiss = { confirmLogout = false }, danger = true)
}

fun twofaLabel(mode: String?): String = when (mode) {
    "login" -> "登录时验证"
    "launch" -> "每次进入验证"
    else -> "未开启验证"
}

fun themeLabel(t: String): String = when (t) {
    "light" -> "浅色"
    "dark" -> "深色"
    else -> "跟随系统"
}

/** 账号：显示名、用户名、邮箱、修改密码。 */
@Composable
fun AccountScreen(app: AppModel, nav: Navigator, onBack: (() -> Unit)?) {
    val me by app.me.collectAsState()
    val u = me?.user
    var name by remember(u?.id) { mutableStateOf(u?.displayName.orEmpty()) }
    var email by remember(u?.id) { mutableStateOf(u?.email.orEmpty()) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val toaster = LocalToaster.current
    val scope = rememberCoroutineScope()
    val dirty = u != null && (name != u.displayName || email != u.email)
    Column(Modifier.fillMaxSize().imePadding()) {
        TopBar("账号", onBack = onBack) {
            TextLink("保存", {
                val api = app.api ?: return@TextLink
                busy = true
                scope.launch {
                    runCatching { api.patchMe(displayName = name.trim(), email = email.trim()) }
                        .onSuccess { app.refreshMe(); error = null; toaster.show("已保存") }
                        .onFailure { error = app.handle(it) }
                    busy = false
                }
            }, enabled = dirty && !busy)
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(16.dp)) {
            FieldLabel("显示名")
            Field(name, { name = it }, Modifier.fillMaxWidth(), placeholder = u?.username.orEmpty())
            Spacer(Modifier.height(14.dp))
            FieldLabel("用户名")
            Field(u?.username.orEmpty(), {}, Modifier.fillMaxWidth(), enabled = false)
            Spacer(Modifier.height(14.dp))
            FieldLabel("邮箱", info = "用于接收邮件通知")
            Field(email, { email = it }, Modifier.fillMaxWidth(), placeholder = "name@example.com", keyboardType = KeyboardType.Email)
            error?.let {
                Spacer(Modifier.height(12.dp))
                ErrorBar(it)
            }
            Spacer(Modifier.height(20.dp))
            Column(Modifier.fillMaxWidth()) {
                Section(Modifier.padding(horizontal = 0.dp)) {
                    ListRow("修改密码", icon = Lucide.KeyRound, chevron = true, onClick = { nav.push(Route.ChangePassword) })
                }
            }
        }
    }
}

/** 登录的设备：本机标注，其他可注销。 */
@Composable
fun DevicesScreen(app: AppModel, onBack: (() -> Unit)?) {
    val list = remember { mutableStateListOf<TokenInfo>() }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    var revoking by remember { mutableStateOf<TokenInfo?>(null) }
    val scope = rememberCoroutineScope()
    suspend fun load() {
        val api = app.api ?: return
        runCatching { api.tokens() }.onSuccess { list.clear(); list.addAll(it.sortedByDescending { t -> t.current }) ; error = null }.onFailure { error = app.handle(it) }
        loading = false
    }
    LaunchedEffect(Unit) { load() }
    Column(Modifier.fillMaxSize()) {
        TopBar("登录的设备", onBack = onBack)
        error?.let { ErrorBar(it, Modifier.padding(16.dp)) }
        if (loading) {
            LoadingBox()
            return@Column
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding()) {
            Section {
                list.forEachIndexed { i, t ->
                    if (i > 0) RowDivider(48.dp)
                    ListRow(
                        t.deviceName.ifBlank { t.platform.ifBlank { "设备" } },
                        icon = if (t.platform.startsWith("android") || t.platform.startsWith("ios") || t.platform.startsWith("harmony")) Lucide.Smartphone else Lucide.Laptop,
                        subtitle = listOf(t.platform.substringBefore('/'), t.lastIp, if (t.lastSeen > 0) "最近 " + TimeFormat.short(t.lastSeen) else "").filter { it.isNotBlank() }.joinToString(" · "),
                        trailing = {
                            if (t.current) Tag("本机", color = Limon.colors.accent) else TextLink("注销", { revoking = t }, color = Limon.colors.danger)
                        },
                    )
                }
            }
        }
    }
    revoking?.let { t ->
        ConfirmDialog("注销「${t.deviceName.ifBlank { "设备" }}」？", "那台设备需要重新登录。", "注销", onConfirm = {
            val api = app.api ?: return@ConfirmDialog
            scope.launch { runCatching { api.revokeToken(t.id) }.onFailure { error = app.handle(it) }; load() }
        }, onDismiss = { revoking = null }, danger = true)
    }
}

/** 已保存的网站密码：worker 内置浏览器「填写登录信息」时保存的账号（docs/worker-browser.md 3.5），只能查看和删除。 */
@Composable
fun SavedPasswordsScreen(app: AppModel, onBack: (() -> Unit)?) {
    val list = remember { mutableStateListOf<SavedCredential>() }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    var deleting by remember { mutableStateOf<SavedCredential?>(null) }
    val scope = rememberCoroutineScope()
    suspend fun load() {
        val api = app.api ?: return
        runCatching { api.credentials() }.onSuccess { list.clear(); list.addAll(it); error = null }.onFailure { error = app.handle(it) }
        loading = false
    }
    LaunchedEffect(Unit) { load() }
    Column(Modifier.fillMaxSize()) {
        TopBar("已保存的网站密码", onBack = onBack)
        error?.let { ErrorBar(it, Modifier.padding(16.dp)) }
        if (loading) {
            LoadingBox()
            return@Column
        }
        if (list.isEmpty()) {
            EmptyState("没有保存的网站密码")
            return@Column
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(bottom = 16.dp)) {
            Section {
                list.forEachIndexed { i, c ->
                    if (i > 0) RowDivider(48.dp)
                    ListRow(
                        c.origin,
                        icon = Lucide.Globe,
                        subtitle = listOf(c.username, if (c.lastUsedAt > 0) "上次使用 " + TimeFormat.short(c.lastUsedAt) else "").filter { it.isNotBlank() }.joinToString(" · "),
                        trailing = {
                            IconBtn(Lucide.Trash2, "删除", { deleting = c }, tint = Limon.colors.text2, size = 32.dp, iconSize = 18.dp)
                        },
                    )
                }
            }
        }
    }
    deleting?.let { c ->
        ConfirmDialog("删除「${c.origin}」的密码？", c.username.ifBlank { null }, "删除", onConfirm = {
            val api = app.api ?: return@ConfirmDialog
            scope.launch { runCatching { api.deleteCredential(c.id) }.onFailure { error = app.handle(it) }; load() }
        }, onDismiss = { deleting = null }, danger = true)
    }
}

/** MCP 插件：服务器提供（只读）+ 我的（可增删改，只能 HTTP）。 */
@Composable
fun McpPluginsScreen(app: AppModel, nav: Navigator, onBack: (() -> Unit)?) {
    val list = remember { mutableStateListOf<McpServer>() }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(nav.top) {
        val api = app.api ?: return@LaunchedEffect
        runCatching { api.myMcp() }.onSuccess { list.clear(); list.addAll(it); error = null }.onFailure { error = app.handle(it) }
        loading = false
    }
    Column(Modifier.fillMaxSize()) {
        TopBar("MCP 插件", onBack = onBack)
        error?.let { ErrorBar(it, Modifier.padding(16.dp)) }
        if (loading) {
            LoadingBox()
            return@Column
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(bottom = 16.dp)) {
            val global = list.filter { it.scope == "global" }
            val mine = list.filter { it.scope != "global" }
            Section(title = "服务器提供", info = "管理员在服务器上配置的 MCP，在这里只能查看") {
                if (global.isEmpty()) LText("没有", Modifier.padding(16.dp), color = Limon.colors.text2)
                global.forEachIndexed { i, m ->
                    if (i > 0) RowDivider(36.dp)
                    McpRow(m, onClick = null, onToggle = null)
                }
            }
            Row(Modifier.fillMaxWidth().padding(start = 22.dp, end = 12.dp, top = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                LText("我的", Modifier.weight(1f), style = Limon.type.sub, color = Limon.colors.text2)
                IconBtn(Lucide.Plus, "添加 MCP", { nav.push(Route.McpEdit(null, null)) }, size = 34.dp, iconSize = 20.dp, tint = Limon.colors.accent)
            }
            Section {
                if (mine.isEmpty()) LText("还没有添加私有 MCP（只支持 HTTP）", Modifier.padding(16.dp), color = Limon.colors.text2)
                mine.forEachIndexed { i, m ->
                    if (i > 0) RowDivider(36.dp)
                    McpRow(m, onClick = { nav.push(Route.McpEdit(null, m.id)) }, onToggle = null)
                }
            }
        }
    }
}

/** 通知：系统通知开关、邮件通知按种类。 */
@Composable
fun NotifyPrefsScreen(app: AppModel, onBack: (() -> Unit)?) {
    val context = LocalContext.current
    val me by app.me.collectAsState()
    val settings by app.settings.collectAsState()
    var prefs by remember { mutableStateOf<NotifyPrefs?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var granted by remember { mutableStateOf((app.platform as? AndroidPlatform)?.canNotify() ?: true) }
    val scope = rememberCoroutineScope()
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        granted = ok
        if (ok) app.store.update { it.copy(systemNotify = true) }
    }
    LaunchedEffect(Unit) {
        val api = app.api ?: return@LaunchedEffect
        runCatching { api.notifyPrefs() }.onSuccess { prefs = it }.onFailure { error = app.handle(it) }
    }
    fun put(p: NotifyPrefs) {
        prefs = p
        val api = app.api ?: return
        scope.launch { runCatching { api.putNotifyPrefs(p) }.onFailure { error = app.handle(it) } }
    }
    val hasEmail = !me?.user?.email.isNullOrBlank()
    Column(Modifier.fillMaxSize()) {
        TopBar("通知", onBack = onBack)
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding()) {
            Section(footer = if (!granted && settings.systemNotify) "系统没有允许 Limon 发通知" else null) {
                SwitchRow("系统通知", settings.systemNotify && granted, { on ->
                    if (on && !granted) {
                        if (Build.VERSION.SDK_INT >= 33) {
                            launcher.launch(Manifest.permission.POST_NOTIFICATIONS)
                        } else {
                            context.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        }
                    } else {
                        app.store.update { it.copy(systemNotify = on) }
                    }
                }, subtitle = "App 在前台但不在对应会话页时也会提示")
            }
            error?.let { ErrorBar(it, Modifier.padding(horizontal = 16.dp)) }
            val p = prefs
            Section(title = "邮件通知", footer = if (!hasEmail) "账号没有邮箱，请在「账号」里填写或联系管理员" else null) {
                if (p == null) {
                    Row(Modifier.padding(16.dp)) { Spinner() }
                } else {
                    SwitchRow("定时任务完成", p.email.taskDone, { put(p.copy(email = p.email.copy(taskDone = it))) }, enabled = hasEmail)
                    RowDivider()
                    SwitchRow("定时任务失败", p.email.taskFailed, { put(p.copy(email = p.email.copy(taskFailed = it))) }, enabled = hasEmail)
                    RowDivider()
                    SwitchRow("需要确认", p.email.confirm, { put(p.copy(email = p.email.copy(confirm = it))) }, enabled = hasEmail)
                    RowDivider()
                    SwitchRow("会话出错", p.email.sessionError, { put(p.copy(email = p.email.copy(sessionError = it))) }, enabled = hasEmail)
                }
            }
        }
    }
}

/** 外观：跟随系统 / 浅色 / 深色。 */
@Composable
fun AppearanceScreen(app: AppModel, onBack: (() -> Unit)?) {
    val settings by app.settings.collectAsState()
    val opts = listOf("system", "light", "dark")
    Column(Modifier.fillMaxSize()) {
        TopBar("外观", onBack = onBack)
        Column(Modifier.padding(16.dp)) {
            FieldLabel("主题")
            Segmented(opts.map(::themeLabel), opts.indexOf(settings.theme).coerceAtLeast(0), { app.setTheme(opts[it]) }, Modifier.fillMaxWidth())
        }
    }
}

/** 关于：版本、服务器、检查更新、开源许可。 */
@Composable
fun AboutScreen(app: AppModel, nav: Navigator, onBack: (() -> Unit)?) {
    val settings by app.settings.collectAsState()
    val update by app.updater.state.collectAsState()
    var serverVersion by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val toaster = LocalToaster.current
    LaunchedEffect(Unit) { serverVersion = runCatching { app.api?.info()?.version }.getOrNull() }
    Column(Modifier.fillMaxSize()) {
        TopBar("关于", onBack = onBack)
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding()) {
            Column(Modifier.fillMaxWidth().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                LimonMascot(96.dp)
                Spacer(Modifier.height(8.dp))
                LText("Limon", style = Limon.type.title)
                LText("版本 ${BuildConfig.VERSION_NAME}", style = Limon.type.sub, color = Limon.colors.text2)
            }
            Section {
                ListRow("服务器地址", value = settings.server.substringBefore('#'), onClick = {
                    (app.platform as? AndroidPlatform)?.copy(settings.server)
                    if (Build.VERSION.SDK_INT >= 33) Unit else toaster.show("已复制")
                })
                RowDivider()
                ListRow("服务器版本", value = serverVersion ?: "—")
                RowDivider()
                ListRow("内核版本", value = runCatching { Core.coreVersion() }.getOrDefault("—"))
            }
            Section {
                val (label, busy) = when (val u = update) {
                    UpdateState.Checking -> "正在检查…" to true
                    UpdateState.UpToDate -> "已是最新版本" to false
                    is UpdateState.Available -> "有新版本 ${u.version}" to false
                    is UpdateState.Downloading -> "正在下载 ${u.version}…" to true
                    is UpdateState.Ready -> "已下载 ${u.version}，点击安装" to false
                    is UpdateState.Failed -> u.message to false
                    UpdateState.Idle -> "" to false
                }
                ListRow("检查更新", icon = Lucide.RefreshCw, subtitle = label.ifEmpty { null }, onClick = {
                    when (update) {
                        is UpdateState.Available -> scope.launch { app.updater.download() }
                        is UpdateState.Ready -> app.updater.install()
                        else -> scope.launch { app.updater.check(manual = true) }
                    }
                }, trailing = { if (busy) Spinner(18.dp) })
                RowDivider(48.dp)
                ListRow("开源许可", icon = Lucide.ListChecks, chevron = true, onClick = { nav.push(Route.Licenses) })
                RowDivider(48.dp)
                ListRow("项目主页", icon = Lucide.ExternalLink, onClick = {
                    runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://github.com/LemonITCN/limon"))) }
                })
            }
        }
    }
}

private data class License(val name: String, val license: String)

private val LICENSES = listOf(
    License("Limon", "MIT"),
    License("Lucide 图标", "ISC"),
    License("Kotlin、kotlinx.coroutines、kotlinx.serialization", "Apache-2.0"),
    License("AndroidX、Jetpack Compose、CameraX、DataStore、WebKit", "Apache-2.0"),
    License("JNA", "Apache-2.0 / LGPL-2.1"),
    License("Bouncy Castle", "MIT"),
    License("ZXing", "Apache-2.0"),
    License("UniFFI", "MPL-2.0"),
    License("tokio、reqwest、serde、tokio-tungstenite", "MIT / Apache-2.0"),
    License("rustls", "Apache-2.0 / MIT / ISC"),
    License("ring", "ISC 风格（含 OpenSSL / BoringSSL 部分）"),
    License("markdown-it、markdown-it-texmath", "MIT"),
    License("KaTeX", "MIT"),
    License("highlight.js", "BSD-3-Clause"),
    License("Mermaid", "MIT"),
    License("DOMPurify", "Apache-2.0 / MPL-2.0"),
)

@Composable
fun LicensesScreen(onBack: (() -> Unit)?) {
    Column(Modifier.fillMaxSize()) {
        TopBar("开源许可", onBack = onBack)
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(bottom = 16.dp)) {
            Section {
                LICENSES.forEachIndexed { i, l ->
                    if (i > 0) RowDivider()
                    ListRow(l.name, subtitle = l.license)
                }
            }
        }
    }
}
