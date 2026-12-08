package cn.lemonit.limon.ui.chat

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.app.ChatController
import cn.lemonit.limon.app.McpToggle
import cn.lemonit.limon.data.ModelInfo
import cn.lemonit.limon.data.ModelRef
import cn.lemonit.limon.data.Permission
import cn.lemonit.limon.data.WorkerInfo
import cn.lemonit.limon.ui.components.CheckMark
import cn.lemonit.limon.ui.components.LIcon
import cn.lemonit.limon.ui.components.LSwitch
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.ListRow
import cn.lemonit.limon.ui.components.RowDivider
import cn.lemonit.limon.ui.components.Section
import cn.lemonit.limon.ui.components.Sheet
import cn.lemonit.limon.ui.components.Spinner
import cn.lemonit.limon.ui.components.SwitchRow
import cn.lemonit.limon.ui.components.StatusDot
import cn.lemonit.limon.ui.components.Tag
import cn.lemonit.limon.ui.components.tap
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.theme.Limon
import cn.lemonit.limon.ui.workers.mcpStateColor
import cn.lemonit.limon.ui.workers.onlineText
import cn.lemonit.limon.ui.workers.osIcon

/** 选择引用的 worker（多选，显示在线状态）。 */
@Composable
fun WorkerPickerSheet(all: List<WorkerInfo>, selected: List<String>, onToggle: (String) -> Unit, onDismiss: () -> Unit) {
    Sheet(onDismiss, title = "引用 Worker") {
        if (all.isEmpty()) {
            LText("管理员还没有给你分配 Worker", Modifier.padding(20.dp), color = Limon.colors.text2)
        }
        WorkerChecklist(all, selected, onToggle)
    }
}

@Composable
fun WorkerChecklist(all: List<WorkerInfo>, selected: List<String>, onToggle: (String) -> Unit) {
    all.sortedWith(compareByDescending<WorkerInfo> { it.online }.thenBy { it.name }).forEach { w ->
        Row(Modifier.fillMaxWidth().tap { onToggle(w.id) }.padding(horizontal = 20.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            LIcon(osIcon(w.os), tint = if (w.online) Limon.colors.text else Limon.colors.text2, size = 20.dp)
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                LText(w.name, style = Limon.type.body, maxLines = 1)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    StatusDot(if (w.online) Limon.colors.green else Limon.colors.text2.copy(alpha = 0.5f), size = 6.dp)
                    Spacer(Modifier.width(5.dp))
                    LText(onlineText(w), style = Limon.type.small, color = Limon.colors.text2, maxLines = 1)
                }
            }
            CheckMark(w.id in selected)
        }
    }
}

/** 选择模型：按供应商分组，带「看图」「画图」标记。 */
@Composable
fun ModelPickerSheet(
    models: List<ModelInfo>,
    current: ModelRef?,
    onPick: (ModelRef) -> Unit,
    onDismiss: () -> Unit,
    effort: String = "",
    onEffort: ((String) -> Unit)? = null,
) {
    Sheet(onDismiss, title = "选择模型") {
        if (models.isEmpty()) LText("没有可用的模型，请联系管理员", Modifier.padding(20.dp), color = Limon.colors.text2)
        ModelList(models, current, onPick, effort, onEffort)
    }
}

/** 思考等级档位的中文名；不认识的原样显示 */
fun effortLabel(e: String): String = when (e) {
    "" -> "模型默认"
    "none" -> "关闭"
    "minimal" -> "最少"
    "low" -> "低"
    "medium" -> "中"
    "high" -> "高"
    "xhigh" -> "很高"
    "max" -> "最高"
    else -> e
}

/** 模型列表；传了 [onEffort] 且当前模型可调思考等级时，下面加「思考等级」小节。 */
@Composable
fun ModelList(
    models: List<ModelInfo>,
    current: ModelRef?,
    onPick: (ModelRef) -> Unit,
    effort: String = "",
    onEffort: ((String) -> Unit)? = null,
) {
    models.groupBy { it.providerName.ifBlank { it.providerId } }.forEach { (provider, list) ->
        LText(provider, Modifier.padding(start = 20.dp, top = 12.dp, bottom = 4.dp), style = Limon.type.small, color = Limon.colors.text2)
        list.forEach { m ->
            val on = current != null && current.providerId == m.providerId && current.modelId == m.modelId
            Row(Modifier.fillMaxWidth().tap { onPick(m.ref) }.padding(horizontal = 20.dp, vertical = 11.dp), verticalAlignment = Alignment.CenterVertically) {
                Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                    LText(m.shownName, Modifier.weight(1f, fill = false), style = Limon.type.body, maxLines = 1)
                    if (m.vision) { Spacer(Modifier.width(8.dp)); Tag("看图") }
                    if (m.kind == "image") { Spacer(Modifier.width(8.dp)); Tag("画图", color = Limon.colors.accent) }
                }
                if (on) LIcon(Lucide.Check, tint = Limon.colors.accent, size = 20.dp)
            }
        }
    }
    val efforts = models.firstOrNull { current != null && it.providerId == current.providerId && it.modelId == current.modelId }?.efforts.orEmpty()
    if (onEffort != null && efforts.isNotEmpty()) {
        Section(title = "思考等级") {
            (listOf("") + efforts).forEachIndexed { i, e ->
                if (i > 0) RowDivider()
                ListRow(effortLabel(e), onClick = { onEffort(e) }, trailing = {
                    if (effort == e) LIcon(Lucide.Check, tint = Limon.colors.accent, size = 20.dp)
                })
            }
        }
    }
}

/** MCP 开关：按「服务器」与每台引用的 worker 分组。 */
@Composable
fun McpSheet(c: ChatController, onDismiss: () -> Unit) {
    Sheet(onDismiss, title = "MCP") { McpToggles(c) }
}

@Composable
fun McpToggles(c: ChatController) {
    if (c.mcpLoading && c.mcp.isEmpty()) {
        Row(Modifier.fillMaxWidth().padding(20.dp)) { Spinner() }
        return
    }
    if (c.mcp.isEmpty()) {
        LText("没有可用的 MCP", Modifier.padding(horizontal = 20.dp, vertical = 12.dp), color = Limon.colors.text2)
        return
    }
    c.mcp.groupBy { it.group }.forEach { (g, list) ->
        LText(g, Modifier.padding(start = 20.dp, top = 12.dp, bottom = 4.dp), style = Limon.type.small, color = Limon.colors.text2)
        list.forEach { m -> McpToggleRow(m) { c.setMcp(m.id, it) } }
    }
}

@Composable
private fun McpToggleRow(m: McpToggle, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        StatusDot(mcpStateColor(m.state), size = 7.dp)
        Spacer(Modifier.width(10.dp))
        LText(m.name, Modifier.weight(1f), style = Limon.type.body, color = if (m.available) Limon.colors.text else Limon.colors.text2, maxLines = 1)
        if (!m.available) { Tag("已停用"); Spacer(Modifier.width(8.dp)) }
        LSwitch(m.enabled && m.available, onChange, enabled = m.available)
    }
}

/** 会话设置（手机为底部弹出页，宽屏为右侧面板）：引用的 worker、MCP、模型、档位。 */
@Composable
fun SessionSettings(app: AppModel, c: ChatController) {
    val workers by app.workers.collectAsState()
    val models by app.models.collectAsState()
    Column(Modifier.fillMaxWidth().padding(bottom = 16.dp)) {
        if (c.canUseComputer) {
            LText("引用的 Worker", Modifier.padding(start = 20.dp, top = 8.dp, bottom = 2.dp), style = Limon.type.sub, color = Limon.colors.text2)
            if (workers.isEmpty()) LText("没有可用的 Worker", Modifier.padding(horizontal = 20.dp, vertical = 8.dp), color = Limon.colors.text2)
            WorkerChecklist(workers, c.workers) { c.toggleWorker(it) }
        }
        // 会话级联网搜索开关：服务器没配搜索服务或智能体关了联网能力时不显示
        if (c.webSearchShown) {
            Section(title = "联网") {
                SwitchRow("联网搜索", c.webSearch, { c.setWebSearch(it) }, subtitle = "需要时上网搜索最新信息，回答会注明来源；关闭后你发来的网址仍可打开")
            }
        }
        // 会话级记忆开关（docs/platform.md 4.4）
        Section(title = "记忆", footer = if (!c.memoryAllowed) "这个智能体关闭了记忆" else null) {
            if (c.isNew) {
                SwitchRow("无痕", c.draftIncognito || !c.memoryAllowed, { c.draftIncognito = it }, subtitle = "不使用、也不贡献记忆", enabled = c.memoryAllowed)
            } else {
                SwitchRow("使用记忆", c.useMemory, { c.setUseMemory(it) }, subtitle = "对话时参考已有的记忆", enabled = c.memoryAllowed)
                RowDivider()
                SwitchRow("贡献记忆", c.contributeMemory, { c.setContributeMemory(it) }, subtitle = "这个会话里的内容可以被记下", enabled = c.memoryAllowed)
            }
        }
        LText("MCP", Modifier.padding(start = 20.dp, top = 16.dp, bottom = 0.dp), style = Limon.type.sub, color = Limon.colors.text2)
        McpToggles(c)
        LText("模型", Modifier.padding(start = 20.dp, top = 16.dp), style = Limon.type.sub, color = Limon.colors.text2)
        ModelList(models.filter { it.kind == "chat" || it.kind == "image" }, c.model, { c.setModel(it) }, c.reasoningEffort, { c.setReasoningEffort(it) })
        Section(title = "权限档位", info = "完全信任：不弹确认；危险操作需确认：删除、结束进程等先确认；只读：只能查看。实际不会高于 Worker 的权限上限") {
            Permission.entries.forEachIndexed { i, p ->
                if (i > 0) RowDivider(48.dp)
                ListRow(p.label, icon = permissionIcon(p), onClick = { c.setPermission(p.wire) }, trailing = {
                    if (c.permission == p.wire) LIcon(Lucide.Check, tint = Limon.colors.accent, size = 20.dp)
                })
            }
        }
    }
}
