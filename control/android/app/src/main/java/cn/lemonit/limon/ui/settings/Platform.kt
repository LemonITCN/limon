package cn.lemonit.limon.ui.settings

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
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
import androidx.compose.foundation.shape.RoundedCornerShape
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.app.ChatController
import cn.lemonit.limon.app.ChatPlatform
import cn.lemonit.limon.app.Navigator
import cn.lemonit.limon.app.Route
import cn.lemonit.limon.backend.userMessage
import cn.lemonit.limon.data.Memory
import cn.lemonit.limon.data.MemorySettings
import cn.lemonit.limon.data.MemoryText
import cn.lemonit.limon.data.Skill
import cn.lemonit.limon.data.SkillInput
import cn.lemonit.limon.ui.agents.AgentBadge
import cn.lemonit.limon.ui.chat.readUri
import cn.lemonit.limon.ui.components.Chip
import cn.lemonit.limon.ui.components.ConfirmDialog
import cn.lemonit.limon.ui.components.ErrorBar
import cn.lemonit.limon.ui.components.Field
import cn.lemonit.limon.ui.components.FieldLabel
import cn.lemonit.limon.ui.components.IconBtn
import cn.lemonit.limon.ui.components.LDialog
import cn.lemonit.limon.ui.components.LIcon
import cn.lemonit.limon.ui.components.LMenu
import cn.lemonit.limon.ui.components.LSwitch
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.LoadingBox
import cn.lemonit.limon.ui.components.LocalToaster
import cn.lemonit.limon.ui.components.MenuItem
import cn.lemonit.limon.ui.components.PrimaryButton
import cn.lemonit.limon.ui.components.RadiusCard
import cn.lemonit.limon.ui.components.RowDivider
import cn.lemonit.limon.ui.components.SecondaryButton
import cn.lemonit.limon.ui.components.Section
import cn.lemonit.limon.ui.components.Segmented
import cn.lemonit.limon.ui.components.SwitchRow
import cn.lemonit.limon.ui.components.Tag
import cn.lemonit.limon.ui.components.TextLink
import cn.lemonit.limon.ui.components.TopBar
import cn.lemonit.limon.ui.components.tap
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.theme.Limon
import cn.lemonit.limon.util.TimeFormat
import kotlinx.coroutines.launch

// ---------------- Skills ----------------

/** Skills 列表：系统 / 我的，启用开关（docs/ui.md 6.3）。 */
@Composable
fun SkillsScreen(app: AppModel, nav: Navigator, onBack: (() -> Unit)?) {
    val list = remember { mutableStateListOf<Skill>() }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    suspend fun load() {
        val api = app.api ?: return
        runCatching { api.skills() }.onSuccess { list.clear(); list.addAll(it); error = null }.onFailure { error = app.handle(it) }
        loading = false
    }
    LaunchedEffect(nav.top) { load() }
    val context = LocalContext.current
    val toaster = LocalToaster.current
    val importZip = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        val api = app.api ?: return@rememberLauncherForActivityResult
        uri ?: return@rememberLauncherForActivityResult
        val (_, data) = readUri(context, uri) ?: return@rememberLauncherForActivityResult
        scope.launch {
            runCatching { api.importSkill(data) }
                .onSuccess { id -> toaster.show("已导入"); load(); nav.push(Route.SkillEdit(id)) }
                .onFailure { error = app.handle(it) }
        }
    }
    Column(Modifier.fillMaxSize()) {
        TopBar("Skills", onBack = onBack) {
            IconBtn(Lucide.FileUp, "导入 zip（Claude Code 格式）", { importZip.launch(arrayOf("application/zip", "application/x-zip-compressed", "application/octet-stream")) })
            IconBtn(Lucide.Plus, "新建 Skill", { nav.push(Route.SkillEdit(null)) })
        }
        error?.let { ErrorBar(it, Modifier.padding(horizontal = 16.dp)) }
        if (loading) { LoadingBox(); return@Column }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(bottom = 16.dp)) {
            listOf("系统" to list.filter { it.system }, "我的" to list.filter { !it.system }).forEach { (title, items) ->
                Section(title = title, info = if (title == "系统") "管理员提供的 Skill，可以对自己停用" else null) {
                    if (items.isEmpty()) LText(if (title == "我的") "还没有自己的 Skill" else "没有", Modifier.padding(16.dp), color = Limon.colors.text2)
                    items.forEachIndexed { i, s ->
                        if (i > 0) RowDivider()
                        Row(Modifier.fillMaxWidth().tap { nav.push(Route.SkillEdit(s.id)) }.padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                LText(s.shownName, style = Limon.type.body, maxLines = 1)
                                LText("/" + s.name + (if (s.files.isNotEmpty()) " · ${s.files.size} 个附件" else ""), style = Limon.type.small, color = Limon.colors.text2, maxLines = 1)
                                if (s.description.isNotBlank()) LText(s.description, style = Limon.type.small, color = Limon.colors.text2, maxLines = 2)
                            }
                            Spacer(Modifier.width(10.dp))
                            LSwitch(s.enabled, { on ->
                                val api = app.api ?: return@LSwitch
                                list[list.indexOf(s)] = s.copy(enabled = on)
                                scope.launch { runCatching { api.setSkillEnabled(s.id, on) }.onFailure { error = app.handle(it); load() } }
                            })
                        }
                    }
                }
            }
        }
    }
}

/** Skill 名字：小写字母、数字、-，最长 64。 */
fun validSkillName(n: String): Boolean = n.isNotEmpty() && n.length <= 64 && n.all { it in 'a'..'z' || it in '0'..'9' || it == '-' }

/** 新建 / 编辑 Skill：名字、显示名、描述、正文（Markdown，带预览）、附件、导出。 */
@Composable
fun SkillEditScreen(app: AppModel, nav: Navigator, id: String?, onBack: (() -> Unit)?) {
    var skill by remember { mutableStateOf<Skill?>(null) }
    var loaded by remember { mutableStateOf(id == null) }
    var name by remember { mutableStateOf("") }
    var title by remember { mutableStateOf("") }
    var desc by remember { mutableStateOf("") }
    var body by remember { mutableStateOf("") }
    var preview by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val toaster = LocalToaster.current
    val context = LocalContext.current
    val share = app.platform as? ChatPlatform
    suspend fun load() {
        val api = app.api ?: return
        if (id == null) return
        runCatching { api.skill(id) }.onSuccess { s ->
            if (skill == null) { name = s.name; title = s.title; desc = s.description; body = s.body }
            skill = s
            loaded = true
        }.onFailure { error = app.handle(it) }
    }
    LaunchedEffect(id) { load() }
    val readonly = skill?.editable == false
    val pickFile = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        val api = app.api ?: return@rememberLauncherForActivityResult
        val sid = id ?: return@rememberLauncherForActivityResult
        uri ?: return@rememberLauncherForActivityResult
        val (fname, data) = readUri(context, uri) ?: return@rememberLauncherForActivityResult
        if (data.size > 5 * 1024 * 1024) {
            error = "单个附件最大 5 MB"
        } else {
            scope.launch {
                runCatching { api.putSkillFile(sid, fname, data) }.onSuccess { toaster.show("已上传"); load() }.onFailure { error = app.handle(it) }
            }
        }
    }
    fun save() {
        val api = app.api ?: return
        error = when {
            !validSkillName(name) -> "名字只能用小写字母、数字和 -（最长 64）"
            desc.isBlank() -> "请写清做什么、什么时候用"
            else -> null
        }
        if (error != null) return
        busy = true
        scope.launch {
            try {
                val input = SkillInput(name = name.trim(), title = title.trim(), description = desc.trim(), body = body)
                if (id == null) {
                    val s = api.createSkill(input)
                    nav.replace(Route.SkillEdit(s.id))
                } else {
                    api.putSkill(id, input)
                    toaster.show("已保存")
                    load()
                }
            } catch (e: Exception) {
                error = app.handle(e)
            } finally {
                busy = false
            }
        }
    }
    Column(Modifier.fillMaxSize().imePadding()) {
        TopBar(if (id == null) "新建 Skill" else skill?.shownName ?: "Skill", onBack = onBack) {
            if (!readonly && loaded) TextLink("保存", ::save, enabled = !busy)
        }
        if (!loaded) { if (error != null) ErrorBar(error!!, Modifier.padding(16.dp)) else LoadingBox(); return@Column }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(horizontal = 16.dp, vertical = 8.dp)) {
            if (readonly) LText("系统 Skill 由管理员维护，只能查看与启用 / 停用", Modifier.padding(bottom = 8.dp), style = Limon.type.sub, color = Limon.colors.text2)
            FieldLabel("名字", info = "小写字母、数字、-；也是在消息开头用 /名字 调用的名字")
            Field(name, { name = it.lowercase() }, Modifier.fillMaxWidth(), placeholder = "pdf-report", mono = true, enabled = !readonly)
            Spacer(Modifier.height(12.dp))
            FieldLabel("显示名")
            Field(title, { title = it }, Modifier.fillMaxWidth(), placeholder = "PDF 报告", enabled = !readonly)
            Spacer(Modifier.height(12.dp))
            FieldLabel("描述", info = "写清做什么、什么时候用，模型靠它判断要不要用")
            Field(desc, { desc = it }, Modifier.fillMaxWidth(), singleLine = false, minLines = 2, enabled = !readonly)
            Spacer(Modifier.height(12.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                FieldLabel("正文（Markdown）", Modifier.weight(1f))
                Segmented(listOf("编辑", "预览"), if (preview) 1 else 0, { preview = it == 1 }, Modifier.width(140.dp))
            }
            Spacer(Modifier.height(6.dp))
            if (preview) MarkdownPreview(body) else Field(body, { body = it }, Modifier.fillMaxWidth(), singleLine = false, minLines = 8, maxLines = 30, mono = true, enabled = !readonly)
            val s = skill
            if (s != null) {
                Spacer(Modifier.height(8.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    FieldLabel("附件", Modifier.weight(1f), info = "单个最大 5 MB，合计 20 MB")
                    if (!readonly) IconBtn(Lucide.Upload, "上传附件", { pickFile.launch(arrayOf("*/*")) }, size = 34.dp, iconSize = 18.dp, tint = Limon.colors.accent)
                }
                Column(Modifier.fillMaxWidth().clip(RadiusCard).background(Limon.colors.bg2)) {
                    if (s.files.isEmpty()) LText("没有附件", Modifier.padding(16.dp), color = Limon.colors.text2)
                    s.files.forEachIndexed { i, f ->
                        if (i > 0) RowDivider()
                        Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 6.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                            LIcon(Lucide.File, tint = Limon.colors.text2, size = 18.dp)
                            Spacer(Modifier.width(10.dp))
                            Column(Modifier.weight(1f)) {
                                LText(f.path, style = Limon.type.body, maxLines = 1)
                                LText(TimeFormat.size(f.size), style = Limon.type.small, color = Limon.colors.text2)
                            }
                            IconBtn(Lucide.Download, "下载", {
                                val api = app.api ?: return@IconBtn
                                scope.launch {
                                    runCatching { api.downloadSkillFile(s.id, f.path) }
                                        .onSuccess { share?.share(f.path.substringAfterLast('/'), ChatController.mimeOf(f.path), it) }
                                        .onFailure { error = it.userMessage() }
                                }
                            }, size = 34.dp, iconSize = 18.dp, tint = Limon.colors.text2)
                            if (!readonly) IconBtn(Lucide.Trash2, "删除", {
                                val api = app.api ?: return@IconBtn
                                scope.launch { runCatching { api.deleteSkillFile(s.id, f.path) }.onSuccess { load() }.onFailure { error = app.handle(it) } }
                            }, size = 34.dp, iconSize = 18.dp, tint = Limon.colors.text2)
                        }
                    }
                }
            }
            error?.let { Spacer(Modifier.height(8.dp)); ErrorBar(it) }
            Spacer(Modifier.height(14.dp))
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (!readonly) PrimaryButton("保存", ::save, Modifier.fillMaxWidth(), loading = busy)
                if (s != null) SecondaryButton("导出 zip", {
                    val api = app.api ?: return@SecondaryButton
                    scope.launch {
                        runCatching { api.exportSkill(s.id) }.onSuccess { share?.share("${s.name}.zip", "application/zip", it) }.onFailure { error = it.userMessage() }
                    }
                }, Modifier.fillMaxWidth(), icon = Lucide.Download)
                if (s != null && !readonly) SecondaryButton("删除", { confirmDelete = true }, Modifier.fillMaxWidth(), danger = true, icon = Lucide.Trash2)
            }
            Spacer(Modifier.height(24.dp))
        }
    }
    if (confirmDelete && id != null) {
        ConfirmDialog("删除这个 Skill？", "附件会一起删除。", "删除", onConfirm = {
            val api = app.api ?: return@ConfirmDialog
            scope.launch { runCatching { api.deleteSkill(id) }.onSuccess { nav.pop() }.onFailure { error = app.handle(it) } }
        }, onDismiss = { confirmDelete = false }, danger = true)
    }
}

/** 简单的 Markdown 预览：标题、列表、代码块、粗体行，其余按段落显示。 */
@Composable
fun MarkdownPreview(md: String) {
    Column(Modifier.fillMaxWidth().clip(RadiusCard).background(Limon.colors.bg2).padding(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        var inCode = false
        val code = StringBuilder()
        md.lines().forEach { raw ->
            val l = raw.trimEnd()
            if (l.trimStart().startsWith("```")) {
                if (inCode) {
                    LText(code.toString().trimEnd(), Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(Limon.colors.bg3).horizontalScroll(rememberScrollState()).padding(10.dp), style = Limon.type.mono)
                    code.clear()
                }
                inCode = !inCode
                return@forEach
            }
            if (inCode) { code.appendLine(raw); return@forEach }
            when {
                l.startsWith("#") -> {
                    val level = l.takeWhile { it == '#' }.length
                    LText(l.drop(level).trim(), style = Limon.type.title.copy(fontSize = (22 - level * 2).coerceAtLeast(15).sp), modifier = Modifier.padding(top = 6.dp))
                }
                l.trimStart().startsWith("- ") || l.trimStart().startsWith("* ") -> LText("•  " + l.trimStart().drop(2).replace("**", ""), style = Limon.type.body)
                l.isBlank() -> Spacer(Modifier.height(4.dp))
                else -> LText(l.replace("**", "").replace("`", ""), style = if (l.startsWith("**") && l.endsWith("**")) Limon.type.body.copy(fontWeight = FontWeight.SemiBold) else Limon.type.body)
            }
        }
        if (inCode && code.isNotEmpty()) LText(code.toString(), style = Limon.type.mono)
        if (md.isBlank()) LText("（空）", color = Limon.colors.text2)
    }
}

// ---------------- 记忆 ----------------

/** 记忆（docs/ui.md 6.3）：两个开关、按类型 / 归属筛选、搜索、列表、编辑、清空。 */
@Composable
fun MemoryScreen(app: AppModel, onBack: (() -> Unit)?) {
    val agents by app.agents.collectAsState()
    val list = remember { mutableStateListOf<Memory>() }
    var settings by remember { mutableStateOf<MemorySettings?>(null) }
    var q by remember { mutableStateOf("") }
    var type by remember { mutableStateOf("") }
    var owner by remember { mutableStateOf("") }
    var ownerMenu by remember { mutableStateOf(false) }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    var editing by remember { mutableStateOf<Memory?>(null) }
    var confirmClear by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    suspend fun load() {
        val api = app.api ?: return
        runCatching { api.memories(q.trim(), type, owner) }.onSuccess { list.clear(); list.addAll(it); error = null }.onFailure { error = app.handle(it) }
        loading = false
    }
    LaunchedEffect(Unit) {
        settings = runCatching { app.api?.memorySettings() }.getOrNull()
        app.refreshAgents()
    }
    LaunchedEffect(q, type, owner) { load() }
    fun putSettings(s: MemorySettings) {
        settings = s
        val api = app.api ?: return
        scope.launch { runCatching { api.putMemorySettings(s.auto, s.background) }.onFailure { error = app.handle(it) } }
    }
    Column(Modifier.fillMaxSize()) {
        TopBar("记忆", onBack = onBack) {
            IconBtn(Lucide.Plus, "新增记忆", { editing = Memory(id = "", kind = "user") })
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(bottom = 16.dp)) {
            val st = settings
            Section(footer = when {
                st != null && !st.serverEnabled -> "管理员已关闭记忆功能"
                st != null && !st.serverBackground -> "管理员已关闭后台整理"
                else -> null
            }) {
                SwitchRow("对话中自动记忆", st?.auto ?: true, { st?.let { s -> putSettings(s.copy(auto = it)) } }, subtitle = "模型发现值得长期记住的事时自己记下", enabled = st != null && st.serverEnabled)
                RowDivider()
                SwitchRow("后台整理", st?.background ?: true, { st?.let { s -> putSettings(s.copy(background = it)) } }, subtitle = "会话闲置后从对话里整理记忆", enabled = st != null && st.serverEnabled && st.serverBackground)
            }
            Column(Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) {
                Field(q, { q = it }, Modifier.fillMaxWidth(), placeholder = "搜索记忆", leading = { LIcon(Lucide.Search, tint = Limon.colors.text2, size = 18.dp) })
                Spacer(Modifier.height(8.dp))
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    FilterChip("全部类型", type == "") { type = "" }
                    MemoryText.TYPES.forEach { (k, label) -> FilterChip(label, type == k) { type = k } }
                    Column {
                        Chip(onClick = { ownerMenu = true }) {
                            LText(when (owner) { "" -> "全部归属"; "shared" -> "共享"; else -> agents.firstOrNull { it.id == owner }?.name ?: "智能体" }, style = Limon.type.sub)
                            LIcon(Lucide.ChevronDown, tint = Limon.colors.text2, size = 14.dp)
                        }
                        LMenu(ownerMenu, { ownerMenu = false }, listOf(MenuItem("全部归属") { owner = "" }, MenuItem("共享") { owner = "shared" }) + agents.map { a -> MenuItem(a.name) { owner = a.id } })
                    }
                }
            }
            error?.let { ErrorBar(it, Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) }
            Section {
                if (loading) LText("加载中…", Modifier.padding(16.dp), color = Limon.colors.text2)
                else if (list.isEmpty()) LText("没有记忆", Modifier.padding(16.dp), color = Limon.colors.text2)
                list.forEachIndexed { i, m ->
                    if (i > 0) RowDivider()
                    Column(Modifier.fillMaxWidth().tap { editing = m }.padding(horizontal = 16.dp, vertical = 10.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Tag(MemoryText.type(m.kind))
                            Spacer(Modifier.width(6.dp))
                            if (m.pinned) { LIcon(Lucide.Pin, tint = Limon.colors.accent, size = 13.dp); Spacer(Modifier.width(4.dp)) }
                            LText(m.title, Modifier.weight(1f), style = Limon.type.bodyStrong, maxLines = 1)
                        }
                        if (m.content.isNotBlank()) LText(m.content, style = Limon.type.sub, color = Limon.colors.text2, maxLines = 2)
                        val ownerName = m.agentId?.let { a -> agents.firstOrNull { it.id == a }?.name ?: "智能体" } ?: "共享"
                        LText("$ownerName · ${MemoryText.source(m.source)} · ${TimeFormat.short(m.updatedAt)}", style = Limon.type.small, color = Limon.colors.text2, maxLines = 1)
                    }
                }
            }
            SecondaryButton("清空全部记忆", { confirmClear = true }, Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), danger = true, icon = Lucide.Trash2)
        }
    }
    editing?.let { m ->
        MemoryDialog(app, m, onDone = { editing = null; scope.launch { load() } }, onDismiss = { editing = null })
    }
    if (confirmClear) {
        ConfirmDialog("清空全部记忆？", "所有智能体的记忆都会删除，不能恢复。", "清空", onConfirm = {
            val api = app.api ?: return@ConfirmDialog
            scope.launch { runCatching { api.clearMemories() }.onSuccess { load() }.onFailure { error = app.handle(it) } }
        }, onDismiss = { confirmClear = false }, danger = true)
    }
}

@Composable
private fun FilterChip(label: String, on: Boolean, onClick: () -> Unit) {
    LText(
        label,
        Modifier.clip(RoundedCornerShape(16.dp)).background(if (on) Limon.colors.primary else Limon.colors.bg2).tap(onClick = onClick).padding(horizontal = 12.dp, vertical = 6.dp),
        style = Limon.type.sub,
        color = if (on) Limon.colors.onPrimary else Limon.colors.text,
    )
}

/** 新增 / 编辑一条记忆：类型、标题、正文、归属、置顶、删除。[m] 的 id 为空表示新增。 */
@Composable
private fun MemoryDialog(app: AppModel, m: Memory, onDone: () -> Unit, onDismiss: () -> Unit) {
    val agents by app.agents.collectAsState()
    var kind by remember { mutableStateOf(m.kind) }
    var title by remember { mutableStateOf(m.title) }
    var content by remember { mutableStateOf(m.content) }
    var agentId by remember { mutableStateOf(m.agentId.orEmpty()) }
    var pinned by remember { mutableStateOf(m.pinned) }
    var ownerMenu by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val isNew = m.id.isEmpty()
    LDialog(onDismiss) {
        LText(if (isNew) "新增记忆" else "记忆", style = Limon.type.title)
        if (!isNew) LText("${MemoryText.source(m.source)} · 更新于 ${TimeFormat.full(m.updatedAt)}", style = Limon.type.small, color = Limon.colors.text2)
        Spacer(Modifier.height(12.dp))
        Segmented(MemoryText.TYPES.map { it.second }, MemoryText.TYPES.indexOfFirst { it.first == kind }.coerceAtLeast(0), { kind = MemoryText.TYPES[it].first }, Modifier.fillMaxWidth())
        Spacer(Modifier.height(10.dp))
        Field(title, { title = it }, Modifier.fillMaxWidth(), placeholder = "标题（一行摘要）")
        Spacer(Modifier.height(8.dp))
        Field(content, { content = it }, Modifier.fillMaxWidth(), singleLine = false, minLines = 3, maxLines = 10, placeholder = "详细内容")
        Spacer(Modifier.height(8.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            LText("归属", Modifier.weight(1f), style = Limon.type.body)
            Column {
                Chip(onClick = { ownerMenu = true }) {
                    if (agentId.isNotEmpty()) AgentBadge(agents.firstOrNull { it.id == agentId }, 18.dp)
                    LText(if (agentId.isEmpty()) "共享" else agents.firstOrNull { it.id == agentId }?.name ?: "智能体", style = Limon.type.sub)
                    LIcon(Lucide.ChevronDown, tint = Limon.colors.text2, size = 14.dp)
                }
                LMenu(ownerMenu, { ownerMenu = false }, listOf(MenuItem("共享") { agentId = "" }) + agents.map { a -> MenuItem(a.name) { agentId = a.id } })
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 6.dp)) {
            LText("置顶", Modifier.weight(1f), style = Limon.type.body)
            LSwitch(pinned, { pinned = it })
        }
        error?.let { Spacer(Modifier.height(8.dp)); ErrorBar(it) }
        Spacer(Modifier.height(16.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (!isNew) SecondaryButton("删除", {
                val api = app.api ?: return@SecondaryButton
                scope.launch { runCatching { api.deleteMemory(m.id) }.onSuccess { onDone() }.onFailure { error = app.handle(it) } }
            }, Modifier.weight(1f), danger = true)
            PrimaryButton("保存", {
                val api = app.api ?: return@PrimaryButton
                if (title.isBlank()) { error = "请填写标题"; return@PrimaryButton }
                scope.launch {
                    runCatching {
                        if (isNew) api.createMemory(kind, title.trim(), content.trim(), agentId.ifEmpty { null }, pinned)
                        else api.putMemory(m.id, type = kind, title = title.trim(), content = content.trim(), pinned = pinned, agentId = agentId)
                    }.onSuccess { onDone() }.onFailure { error = app.handle(it) }
                }
            }, Modifier.weight(1f))
        }
    }
}

// ---------------- 指令 ----------------

/** 个人指令：每次对话都会带上，模型不会改它（≤ 20 KB）。 */
@Composable
fun InstructionsScreen(app: AppModel, onBack: (() -> Unit)?) {
    var text by remember { mutableStateOf<String?>(null) }
    var saved by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val toaster = LocalToaster.current
    LaunchedEffect(Unit) {
        runCatching { app.api?.instructions() }.onSuccess { text = it.orEmpty(); saved = it.orEmpty() }.onFailure { error = app.handle(it); text = "" }
    }
    val bytes = text?.toByteArray()?.size ?: 0
    Column(Modifier.fillMaxSize().imePadding()) {
        TopBar("指令", onBack = onBack) {
            TextLink("保存", {
                val api = app.api ?: return@TextLink
                busy = true
                scope.launch {
                    runCatching { api.putInstructions(text.orEmpty()) }.onSuccess { saved = text.orEmpty(); toaster.show("已保存") }.onFailure { error = app.handle(it) }
                    busy = false
                }
            }, enabled = text != null && text != saved && bytes <= MAX_INSTRUCTIONS && !busy)
        }
        val t = text
        if (t == null) { LoadingBox(); return@Column }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(16.dp)) {
            LText("每次对话都会带上，模型不会改它。比如「回答尽量简短」「我在北京，用公制单位」。", style = Limon.type.sub, color = Limon.colors.text2)
            Spacer(Modifier.height(10.dp))
            Field(t, { text = it }, Modifier.fillMaxWidth(), singleLine = false, minLines = 12, maxLines = 40, placeholder = "写给 Limon 的长期指令")
            Spacer(Modifier.height(6.dp))
            LText("${"%.1f".format(bytes / 1024.0)} / 20 KB", Modifier.fillMaxWidth(), style = Limon.type.small, color = if (bytes > MAX_INSTRUCTIONS) Limon.colors.danger else Limon.colors.text2, align = androidx.compose.ui.text.style.TextAlign.End)
            error?.let { Spacer(Modifier.height(8.dp)); ErrorBar(it) }
        }
    }
}

const val MAX_INSTRUCTIONS = 20 * 1024
