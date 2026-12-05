package cn.lemonit.limon.ui.agents

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.app.Navigator
import cn.lemonit.limon.app.Route
import cn.lemonit.limon.data.AgentDef
import cn.lemonit.limon.data.AgentInput
import cn.lemonit.limon.data.Capabilities
import cn.lemonit.limon.data.McpServer
import cn.lemonit.limon.data.Permission
import cn.lemonit.limon.data.Skill
import cn.lemonit.limon.ui.chat.ModelPickerSheet
import cn.lemonit.limon.ui.chat.WorkerChecklist
import cn.lemonit.limon.ui.components.CheckMark
import cn.lemonit.limon.ui.components.ConfirmDialog
import cn.lemonit.limon.ui.components.ErrorBar
import cn.lemonit.limon.ui.components.Field
import cn.lemonit.limon.ui.components.FieldLabel
import cn.lemonit.limon.ui.components.IconBtn
import cn.lemonit.limon.ui.components.LIcon
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.LimonMascot
import cn.lemonit.limon.ui.components.ListRow
import cn.lemonit.limon.ui.components.LoadingBox
import cn.lemonit.limon.ui.components.PrimaryButton
import cn.lemonit.limon.ui.components.RowDivider
import cn.lemonit.limon.ui.components.SecondaryButton
import cn.lemonit.limon.ui.components.Section
import cn.lemonit.limon.ui.components.Segmented
import cn.lemonit.limon.ui.components.SwitchRow
import cn.lemonit.limon.ui.components.Tag
import cn.lemonit.limon.ui.components.TextLink
import cn.lemonit.limon.ui.components.TopBar
import cn.lemonit.limon.ui.components.tap
import cn.lemonit.limon.ui.icons.AgentIcons
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.theme.Limon
import kotlinx.coroutines.launch

/** 智能体颜色：存名字（docs/platform.md 1.1，各端同一张表；不认识的名字按 lemon）。深浅色模式用同样的色值。 */
data class AgentColor(val name: String, val label: String, val color: Color)

val AGENT_COLORS = listOf(
    AgentColor("lemon", "柠檬黄", Color(0xFFE0C200)),
    AgentColor("green", "绿", Color(0xFF3DB83A)),
    AgentColor("teal", "青", Color(0xFF14A3A3)),
    AgentColor("blue", "蓝", Color(0xFF2A62D6)),
    AgentColor("indigo", "靛", Color(0xFF5B5BD6)),
    AgentColor("purple", "紫", Color(0xFF9B51E0)),
    AgentColor("pink", "粉", Color(0xFFE5488A)),
    AgentColor("red", "红", Color(0xFFE5484D)),
    AgentColor("orange", "橙", Color(0xFFF08C00)),
    AgentColor("gray", "灰", Color(0xFF6B7280)),
)

fun agentColor(name: String?): Color = (AGENT_COLORS.firstOrNull { it.name == name } ?: AGENT_COLORS.first()).color

/** 智能体小图标：颜色圆角方块 + 白色线条图标。默认智能体 Limon（[a] 为空）显示柠檬宝宝。 */
@Composable
fun AgentBadge(a: AgentDef?, size: Dp = 28.dp) {
    if (a == null) {
        LimonMascot(size)
        return
    }
    Box(Modifier.size(size).clip(RoundedCornerShape(size * 0.28f)).background(agentColor(a?.color)), contentAlignment = Alignment.Center) {
        LIcon(AgentIcons.byName(a.icon), tint = Color.White, size = size * 0.6f)
    }
}

/** 新会话顶部的智能体选择（横向滚动）：默认 Limon + 我能用的智能体。 */
@Composable
fun AgentPickerRow(agents: List<AgentDef>, selected: String?, onSelect: (AgentDef?) -> Unit, modifier: Modifier = Modifier) {
    Row(modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        AgentCard(null, selected == null) { onSelect(null) }
        agents.forEach { a -> AgentCard(a, selected == a.id) { onSelect(a) } }
    }
}

@Composable
private fun AgentCard(a: AgentDef?, on: Boolean, onClick: () -> Unit) {
    val c = Limon.colors
    Column(
        Modifier
            .width(150.dp)
            .clip(RoundedCornerShape(12.dp))
            .background(c.bg2)
            .then(if (on) Modifier.border(1.5.dp, c.accent, RoundedCornerShape(12.dp)) else Modifier)
            .tap(onClick = onClick)
            .padding(10.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            AgentBadge(a, 26.dp)
            Spacer(Modifier.width(8.dp))
            LText(a?.name ?: "Limon", Modifier.weight(1f), style = Limon.type.bodyStrong, maxLines = 1)
        }
        Spacer(Modifier.height(6.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (a?.system == true) {
                Tag("系统")
                Spacer(Modifier.width(4.dp))
            }
            LText(a?.description?.ifBlank { null } ?: if (a == null) "默认助手" else "", style = Limon.type.small, color = c.text2, maxLines = 1)
        }
    }
}

// ---------------- 设置 → 智能体 ----------------

@Composable
fun AgentsScreen(app: AppModel, nav: Navigator, onBack: (() -> Unit)?) {
    val agents by app.agents.collectAsState()
    LaunchedEffect(nav.top) { app.refreshAgents() }
    Column(Modifier.fillMaxSize()) {
        TopBar("智能体", onBack = onBack) {
            IconBtn(Lucide.Plus, "新建智能体", { nav.push(Route.AgentEdit(null)) })
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(bottom = 16.dp)) {
            val sys = agents.filter { it.system }
            val mine = agents.filter { !it.system }
            if (sys.isNotEmpty()) {
                Section(title = "系统") {
                    sys.forEachIndexed { i, a ->
                        if (i > 0) RowDivider(56.dp)
                        AgentRow(a, onOpen = { nav.push(Route.AgentEdit(a.id)) }, onNew = { nav.newChat(agentId = a.id) })
                    }
                }
            }
            Section(title = "我的") {
                if (mine.isEmpty()) LText("还没有自己的智能体", Modifier.padding(16.dp), color = Limon.colors.text2)
                mine.forEachIndexed { i, a ->
                    if (i > 0) RowDivider(56.dp)
                    AgentRow(a, onOpen = { nav.push(Route.AgentEdit(a.id)) }, onNew = { nav.newChat(agentId = a.id) })
                }
            }
        }
    }
}

@Composable
private fun AgentRow(a: AgentDef, onOpen: () -> Unit, onNew: () -> Unit) {
    Row(Modifier.fillMaxWidth().tap(onClick = onOpen).padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        AgentBadge(a, 32.dp)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                LText(a.name, Modifier.weight(1f, fill = false), style = Limon.type.body, maxLines = 1)
                if (a.system) { Spacer(Modifier.width(6.dp)); Tag("系统") }
            }
            if (a.description.isNotBlank()) LText(a.description, style = Limon.type.small, color = Limon.colors.text2, maxLines = 2)
        }
        TextLink("开新会话", onNew)
    }
}

/** 智能体编辑表单。 */
class AgentForm(a: AgentDef?) {
    var name by mutableStateOf(a?.name.orEmpty())
    var icon by mutableStateOf(a?.icon?.ifBlank { null } ?: "bot")
    var color by mutableStateOf(a?.color?.takeIf { c -> AGENT_COLORS.any { it.name == c } } ?: "lemon")
    var description by mutableStateOf(a?.description.orEmpty())
    var prompt by mutableStateOf(a?.prompt.orEmpty())
    var mono by mutableStateOf(false)
    var model by mutableStateOf(a?.model?.takeIf { !it.isEmpty })
    var permission by mutableStateOf(a?.permission)
    var computer by mutableStateOf(a?.capabilities?.computer ?: true)
    var web by mutableStateOf(a?.capabilities?.web ?: true)
    var draw by mutableStateOf(a?.capabilities?.draw ?: true)
    var memory by mutableStateOf(a?.capabilities?.memory ?: true)
    var mcpAll by mutableStateOf(a?.mcp == null)
    val mcp = mutableStateListOf<String>().apply { addAll(a?.mcp.orEmpty()) }
    var skillsAll by mutableStateOf(a?.skills == null)
    val skills = mutableStateListOf<String>().apply { addAll(a?.skills.orEmpty()) }
    val workers = mutableStateListOf<String>().apply { addAll(a?.workers.orEmpty()) }
    var greeting by mutableStateOf(a?.greeting.orEmpty())
    val examples = mutableStateListOf<String>().apply { addAll(a?.examples.orEmpty()) }

    fun input() = AgentInput(
        name = name.trim(), icon = icon, color = color, description = description.trim(), prompt = prompt,
        model = model, permission = permission,
        capabilities = Capabilities(computer, web, draw, memory),
        mcp = if (mcpAll) null else mcp.toList(), skills = if (skillsAll) null else skills.toList(),
        workers = workers.toList(), greeting = greeting.trim(), examples = examples.map { it.trim() }.filter { it.isNotEmpty() }.take(6),
    )
}

/** 新建 / 编辑智能体（docs/ui.md 6.3）。系统智能体只读。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun AgentEditScreen(app: AppModel, nav: Navigator, id: String?, onBack: (() -> Unit)?) {
    val agents by app.agents.collectAsState()
    val models by app.models.collectAsState()
    val workers by app.workers.collectAsState()
    val existing = id?.let { i -> agents.firstOrNull { it.id == i } }
    val readonly = existing != null && !existing.editable
    val f = remember(id, existing != null) { AgentForm(existing) }
    val mcpList = remember { mutableStateListOf<McpServer>() }
    val skillList = remember { mutableStateListOf<Skill>() }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var modelPicker by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(Unit) {
        val api = app.api ?: return@LaunchedEffect
        runCatching { api.myMcp() }.onSuccess { mcpList.clear(); mcpList.addAll(it) }
        runCatching { api.skills() }.onSuccess { skillList.clear(); skillList.addAll(it) }
    }
    if (id != null && existing == null) {
        Column(Modifier.fillMaxSize()) { TopBar("智能体", onBack = onBack); LoadingBox() }
        return
    }
    fun save() {
        val api = app.api ?: return
        if (f.name.isBlank()) { error = "请填写名字"; return }
        busy = true
        error = null
        scope.launch {
            try {
                if (id == null) api.createAgent(f.input()) else api.putAgent(id, f.input())
                app.refreshAgents()
                nav.pop()
            } catch (e: Exception) {
                error = app.handle(e)
            } finally {
                busy = false
            }
        }
    }
    Column(Modifier.fillMaxSize().imePadding()) {
        TopBar(if (id == null) "新建智能体" else f.name.ifBlank { "智能体" }, onBack = onBack) {
            if (!readonly) TextLink("保存", ::save, enabled = !busy)
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(bottom = 24.dp)) {
            if (readonly) LText("系统智能体由管理员配置，只能使用", Modifier.padding(horizontal = 20.dp, vertical = 6.dp), style = Limon.type.sub, color = Limon.colors.text2)
            Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    AgentBadge(AgentDef(icon = f.icon, color = f.color), 44.dp)
                    Spacer(Modifier.width(12.dp))
                    Field(f.name, { f.name = it }, Modifier.weight(1f), placeholder = "名字，例如 翻译官", enabled = !readonly)
                }
                Spacer(Modifier.height(14.dp))
                FieldLabel("图标")
                FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    AgentIcons.NAMES.forEach { n ->
                        val on = n == f.icon
                        Box(
                            Modifier.size(38.dp).clip(RoundedCornerShape(9.dp))
                                .background(if (on) agentColor(f.color) else Limon.colors.bg2)
                                .tap(!readonly) { f.icon = n },
                            contentAlignment = Alignment.Center,
                        ) { LIcon(AgentIcons.byName(n), tint = if (on) Color.White else Limon.colors.text, size = 20.dp, desc = n) }
                    }
                }
                Spacer(Modifier.height(14.dp))
                FieldLabel("颜色")
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    AGENT_COLORS.forEach { ac ->
                        val on = ac.name == f.color
                        Box(
                            Modifier.size(30.dp).clip(CircleShape).background(ac.color)
                                .then(if (on) Modifier.border(2.5.dp, Limon.colors.text, CircleShape) else Modifier)
                                .tap(!readonly) { f.color = ac.name }
                                .semantics { contentDescription = ac.label },
                        )
                    }
                }
                Spacer(Modifier.height(14.dp))
                FieldLabel("简介")
                Field(f.description, { f.description = it }, Modifier.fillMaxWidth(), placeholder = "一句话说明它做什么", enabled = !readonly)
                Spacer(Modifier.height(14.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    FieldLabel("提示词", Modifier.weight(1f), info = "拼在系统提示里，最长 32 KB")
                    TextLink(if (f.mono) "普通字体" else "等宽字体", { f.mono = !f.mono }, color = Limon.colors.text2)
                }
                Field(f.prompt, { f.prompt = it }, Modifier.fillMaxWidth(), singleLine = false, minLines = 6, maxLines = 20, mono = f.mono, enabled = !readonly, placeholder = "你是……")
            }
            Section(title = "默认设置") {
                val mi = models.firstOrNull { f.model != null && it.ref == f.model }
                ListRow("默认模型", icon = Lucide.Sparkles, value = mi?.shownName ?: "沿用上次", chevron = !readonly, onClick = if (readonly) null else ({ modelPicker = true }))
                RowDivider(48.dp)
                Column(Modifier.padding(16.dp)) {
                    LText("默认档位", style = Limon.type.sub, color = Limon.colors.text2)
                    Spacer(Modifier.height(6.dp))
                    val opts = listOf<String?>(null) + Permission.entries.map { it.wire }
                    Segmented(listOf("沿用") + Permission.entries.map { it.short }, opts.indexOf(f.permission).coerceAtLeast(0), { if (!readonly) f.permission = opts[it] }, Modifier.fillMaxWidth())
                }
            }
            Section(title = "能力") {
                SwitchRow("操作电脑", f.computer, { f.computer = it }, icon = Lucide.Monitor, enabled = !readonly)
                RowDivider(48.dp)
                SwitchRow("联网", f.web, { f.web = it }, icon = Lucide.Globe, enabled = !readonly)
                RowDivider(48.dp)
                SwitchRow("画图", f.draw, { f.draw = it }, icon = Lucide.Image, enabled = !readonly)
                RowDivider(48.dp)
                SwitchRow("记忆", f.memory, { f.memory = it }, icon = Lucide.Brain, enabled = !readonly)
            }
            Section(title = "MCP") {
                SwitchRow("我能用的全部", f.mcpAll, { f.mcpAll = it }, enabled = !readonly)
                if (!f.mcpAll) mcpList.forEach { m ->
                    RowDivider()
                    PickRow(m.name, m.id in f.mcp, !readonly) { if (m.id in f.mcp) f.mcp.remove(m.id) else f.mcp.add(m.id) }
                }
            }
            Section(title = "Skills") {
                SwitchRow("我启用的全部", f.skillsAll, { f.skillsAll = it }, enabled = !readonly)
                if (!f.skillsAll) skillList.forEach { s ->
                    RowDivider()
                    PickRow(s.shownName, s.id in f.skills, !readonly) { if (s.id in f.skills) f.skills.remove(s.id) else f.skills.add(s.id) }
                }
            }
            if (!readonly && f.computer && workers.isNotEmpty()) {
                Section(title = "默认引用的 Worker") {
                    WorkerChecklist(workers, f.workers) { w -> if (w in f.workers) f.workers.remove(w) else f.workers.add(w) }
                }
            }
            Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                FieldLabel("开场白")
                Field(f.greeting, { f.greeting = it }, Modifier.fillMaxWidth(), singleLine = false, minLines = 2, enabled = !readonly, placeholder = "新会话空白页显示")
                Spacer(Modifier.height(14.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    FieldLabel("示例问题（最多 6 条）", Modifier.weight(1f))
                    if (!readonly && f.examples.size < 6) IconBtn(Lucide.Plus, "添加示例", { f.examples.add("") }, size = 32.dp, iconSize = 18.dp, tint = Limon.colors.accent)
                }
                f.examples.forEachIndexed { i, e ->
                    Row(Modifier.padding(bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        Field(e, { f.examples[i] = it }, Modifier.weight(1f), enabled = !readonly)
                        if (!readonly) IconBtn(Lucide.X, "删除", { f.examples.removeAt(i) }, size = 32.dp, iconSize = 18.dp, tint = Limon.colors.text2)
                    }
                }
            }
            error?.let { ErrorBar(it, Modifier.padding(horizontal = 16.dp, vertical = 6.dp)) }
            Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (!readonly) PrimaryButton("保存", ::save, Modifier.fillMaxWidth(), loading = busy)
                if (id != null) SecondaryButton("开新会话", { nav.newChat(agentId = id) }, Modifier.fillMaxWidth(), icon = Lucide.MessageSquarePlus)
                if (id != null && !readonly) SecondaryButton("删除", { confirmDelete = true }, Modifier.fillMaxWidth(), danger = true, icon = Lucide.Trash2)
            }
        }
    }
    if (modelPicker) ModelPickerSheet(models, f.model, onPick = { f.model = it; modelPicker = false }, onDismiss = { modelPicker = false })
    if (confirmDelete && id != null) {
        ConfirmDialog("删除这个智能体？", "已有的会话照常可用，按默认智能体处理。", "删除", onConfirm = {
            val api = app.api ?: return@ConfirmDialog
            scope.launch { runCatching { api.deleteAgent(id) }.onSuccess { app.refreshAgents(); nav.pop() }.onFailure { error = app.handle(it) } }
        }, onDismiss = { confirmDelete = false }, danger = true)
    }
}

@Composable
private fun PickRow(title: String, on: Boolean, enabled: Boolean, onToggle: () -> Unit) {
    Row(Modifier.fillMaxWidth().tap(enabled, onClick = onToggle).padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        LText(title, Modifier.weight(1f), maxLines = 1)
        CheckMark(on)
    }
}
