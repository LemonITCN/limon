package cn.lemonit.limon.ui.workers

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.SnapshotStateList
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.data.KeyValue
import cn.lemonit.limon.data.McpServer
import cn.lemonit.limon.data.McpServerInput
import cn.lemonit.limon.ui.components.ConfirmDialog
import cn.lemonit.limon.ui.components.ErrorBar
import cn.lemonit.limon.ui.components.Field
import cn.lemonit.limon.ui.components.FieldLabel
import cn.lemonit.limon.ui.components.IconBtn
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.LoadingBox
import cn.lemonit.limon.ui.components.PrimaryButton
import cn.lemonit.limon.ui.components.SecondaryButton
import cn.lemonit.limon.ui.components.Section
import cn.lemonit.limon.ui.components.Segmented
import cn.lemonit.limon.ui.components.SwitchRow
import cn.lemonit.limon.ui.components.TextLink
import cn.lemonit.limon.ui.components.TopBar
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.theme.Limon
import kotlinx.coroutines.launch

/** MCP 表单的状态。 */
class McpForm(m: McpServer?, httpOnly: Boolean) {
    var name by mutableStateOf(m?.name.orEmpty())
    var http by mutableStateOf(httpOnly || m?.transport == "http")
    var command by mutableStateOf(m?.command.orEmpty())
    var args by mutableStateOf(m?.args?.joinToString("\n").orEmpty())
    val env = mutableStateListOf<KeyValue>().apply { addAll(m?.env.orEmpty()) }
    var cwd by mutableStateOf(m?.cwd.orEmpty())
    var url by mutableStateOf(m?.url.orEmpty())
    val headers = mutableStateListOf<KeyValue>().apply { addAll(m?.headers.orEmpty()) }
    var trusted by mutableStateOf(m?.trusted ?: false)
    var enabled by mutableStateOf(m?.enabled ?: true)

    fun validate(): String? = when {
        name.isBlank() -> "请填写名字"
        http && url.isBlank() -> "请填写 URL"
        http && !(url.startsWith("http://") || url.startsWith("https://")) -> "URL 要以 http:// 或 https:// 开头"
        !http && command.isBlank() -> "请填写命令"
        else -> null
    }

    fun input(): McpServerInput = McpServerInput(
        name = name.trim(),
        enabled = enabled,
        trusted = trusted,
        transport = if (http) "http" else "stdio",
        command = if (http) "" else command.trim(),
        args = if (http) emptyList() else args.lines().map { it.trim() }.filter { it.isNotEmpty() },
        env = if (http) emptyList() else env.filter { it.key.isNotBlank() }.map { KeyValue(it.key.trim(), it.value) },
        cwd = if (http) "" else cwd.trim(),
        url = if (http) url.trim() else "",
        headers = if (http) headers.filter { it.key.isNotBlank() }.map { KeyValue(it.key.trim(), it.value) } else emptyList(),
    )
}

/**
 * 新增 / 编辑 MCP（docs/ui.md 3.4）。[workerId] 为空时是「我的」私有 MCP（只能 HTTP）。
 */
@Composable
fun McpEditScreen(app: AppModel, workerId: String?, mcpId: String?, onDone: () -> Unit, onBack: (() -> Unit)?) {
    val httpOnly = workerId == null
    var form by remember { mutableStateOf<McpForm?>(if (mcpId == null) McpForm(null, httpOnly) else null) }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(mcpId) {
        if (mcpId == null) return@LaunchedEffect
        val api = app.api ?: return@LaunchedEffect
        runCatching { if (workerId != null) api.workerMcp(workerId) else api.myMcp() }
            .onSuccess { list -> form = McpForm(list.firstOrNull { it.id == mcpId }, httpOnly) }
            .onFailure { error = app.handle(it) }
    }

    fun save() {
        val f = form ?: return
        val api = app.api ?: return
        error = f.validate()
        if (error != null || busy) return
        busy = true
        scope.launch {
            try {
                val input = f.input()
                when {
                    workerId != null && mcpId != null -> api.putWorkerMcp(workerId, mcpId, input)
                    workerId != null -> api.addWorkerMcp(workerId, input)
                    mcpId != null -> api.putMyMcp(mcpId, input)
                    else -> api.addMyMcp(input)
                }
                onDone()
            } catch (e: Exception) {
                error = app.handle(e)
            } finally {
                busy = false
            }
        }
    }

    fun delete() {
        val api = app.api ?: return
        val id = mcpId ?: return
        scope.launch {
            runCatching { if (workerId != null) api.deleteWorkerMcp(workerId, id) else api.deleteMyMcp(id) }
                .onSuccess { onDone() }
                .onFailure { error = app.handle(it) }
        }
    }

    Column(Modifier.fillMaxSize().imePadding()) {
        TopBar(if (mcpId == null) "添加 MCP" else "编辑 MCP", onBack = onBack) {
            TextLink("保存", ::save, enabled = !busy && form != null)
        }
        val f = form
        if (f == null) {
            if (error != null) ErrorBar(error!!, Modifier.padding(16.dp)) else LoadingBox()
            return@Column
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(horizontal = 16.dp, vertical = 8.dp)) {
            FieldLabel("名字")
            Field(f.name, { f.name = it }, Modifier.fillMaxWidth(), placeholder = "例如 filesystem")
            Spacer(Modifier.height(14.dp))
            if (!httpOnly) {
                FieldLabel("传输方式")
                Segmented(listOf("stdio", "HTTP"), if (f.http) 1 else 0, { f.http = it == 1 }, Modifier.fillMaxWidth())
                Spacer(Modifier.height(14.dp))
            }
            if (f.http) {
                FieldLabel("URL", info = if (httpOnly) "服务器会从自己那里连接这个地址，不能是内网或本机地址" else null)
                Field(f.url, { f.url = it }, Modifier.fillMaxWidth(), placeholder = "https://…", keyboardType = KeyboardType.Uri, mono = true)
                Spacer(Modifier.height(14.dp))
                KvEditor("请求头", f.headers, "名称", "值")
            } else {
                FieldLabel("命令")
                Field(f.command, { f.command = it }, Modifier.fillMaxWidth(), placeholder = "npx", mono = true)
                Spacer(Modifier.height(14.dp))
                FieldLabel("参数", info = "每行一个参数")
                Field(f.args, { f.args = it }, Modifier.fillMaxWidth(), singleLine = false, minLines = 3, placeholder = "-y\n@modelcontextprotocol/server-filesystem", mono = true)
                Spacer(Modifier.height(14.dp))
                KvEditor("环境变量", f.env, "名称", "值")
                Spacer(Modifier.height(14.dp))
                FieldLabel("工作目录")
                Field(f.cwd, { f.cwd = it }, Modifier.fillMaxWidth(), placeholder = "可不填", mono = true)
            }
            Spacer(Modifier.height(14.dp))
            McpEditBottom(f, error, busy, mcpId != null, ::save) { confirmDelete = true }
            Spacer(Modifier.height(16.dp))
        }
    }
    if (confirmDelete) {
        ConfirmDialog("删除这个 MCP？", null, "删除", onConfirm = ::delete, onDismiss = { confirmDelete = false }, danger = true)
    }
}

/** 键值对列表编辑（环境变量、请求头）。已遮蔽的值（`abcd••••`）原样提交，服务器保持原值。 */
@Composable
fun KvEditor(title: String, list: SnapshotStateList<KeyValue>, keyHint: String, valueHint: String) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        FieldLabel(title, Modifier.weight(1f))
        IconBtn(Lucide.Plus, "添加", { list.add(KeyValue()) }, size = 32.dp, iconSize = 18.dp, tint = Limon.colors.accent)
    }
    if (list.isEmpty()) LText("无", Modifier.padding(start = 4.dp), style = Limon.type.sub, color = Limon.colors.text2)
    list.forEachIndexed { i, kv ->
        Row(Modifier.fillMaxWidth().padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Field(kv.key, { list[i] = kv.copy(key = it) }, Modifier.weight(1f), placeholder = keyHint, mono = true)
            Field(kv.value, { list[i] = kv.copy(value = it) }, Modifier.weight(1.3f), placeholder = valueHint, mono = true)
            IconBtn(Lucide.X, "删除", { list.removeAt(i) }, size = 32.dp, iconSize = 18.dp, tint = Limon.colors.text2)
        }
    }
}

/** 表单末尾：信任开关、启用开关、错误、保存与删除按钮。 */
@Composable
fun McpEditBottom(f: McpForm, error: String?, busy: Boolean, existing: Boolean, onSave: () -> Unit, onDelete: () -> Unit) {
    Column(Modifier.fillMaxWidth().clip(cn.lemonit.limon.ui.components.RadiusCard).background(Limon.colors.bg2)) {
        SwitchRow("信任，不用确认", f.trusted, { f.trusted = it }, subtitle = "档位为「危险操作需确认」时，这个 MCP 的工具也直接执行")
        SwitchRow("启用", f.enabled, { f.enabled = it })
    }
    error?.let { ErrorBar(it, Modifier.padding(vertical = 8.dp)) }
    PrimaryButton("保存", onSave, Modifier.fillMaxWidth().padding(vertical = 6.dp), loading = busy)
    if (existing) SecondaryButton("删除", onDelete, Modifier.fillMaxWidth().padding(vertical = 6.dp), danger = true, icon = Lucide.Trash2)
}
