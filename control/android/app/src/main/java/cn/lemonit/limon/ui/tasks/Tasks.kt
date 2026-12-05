package cn.lemonit.limon.ui.tasks

import android.app.DatePickerDialog
import android.app.TimePickerDialog
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.app.McpToggle
import cn.lemonit.limon.app.Navigator
import cn.lemonit.limon.app.Route
import cn.lemonit.limon.data.ModelRef
import cn.lemonit.limon.data.Permission
import cn.lemonit.limon.data.Task
import cn.lemonit.limon.data.TaskInput
import cn.lemonit.limon.data.TaskNotify
import cn.lemonit.limon.data.TaskRun
import cn.lemonit.limon.data.WorkerInfo
import cn.lemonit.limon.ui.chat.ModelPickerSheet
import cn.lemonit.limon.ui.chat.WorkerChecklist
import cn.lemonit.limon.ui.components.ConfirmDialog
import cn.lemonit.limon.ui.components.EmptyState
import cn.lemonit.limon.ui.components.ErrorBar
import cn.lemonit.limon.ui.components.Field
import cn.lemonit.limon.ui.components.FieldLabel
import cn.lemonit.limon.ui.components.IconBtn
import cn.lemonit.limon.ui.components.LIcon
import cn.lemonit.limon.ui.components.LSwitch
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.ListRow
import cn.lemonit.limon.ui.components.LoadingBox
import cn.lemonit.limon.ui.components.PrimaryButton
import cn.lemonit.limon.ui.components.RowDivider
import cn.lemonit.limon.ui.components.SecondaryButton
import cn.lemonit.limon.ui.components.Section
import cn.lemonit.limon.ui.components.Segmented
import cn.lemonit.limon.ui.components.Spinner
import cn.lemonit.limon.ui.components.StatusDot
import cn.lemonit.limon.ui.components.SwitchRow
import cn.lemonit.limon.ui.components.TextLink
import cn.lemonit.limon.ui.components.TopBar
import cn.lemonit.limon.ui.components.tap
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.shell.RootTitle
import cn.lemonit.limon.ui.theme.Limon
import cn.lemonit.limon.ui.workers.mcpStateColor
import cn.lemonit.limon.util.CronExpr
import cn.lemonit.limon.util.Plan
import cn.lemonit.limon.util.Schedules
import cn.lemonit.limon.util.TimeFormat
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZonedDateTime

/** 定时任务列表（docs/ui.md 3.7）。 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TaskListScreen(app: AppModel, nav: Navigator) {
    val tasks = remember { mutableStateListOf<Task>() }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    val workers by app.workers.collectAsState()
    val scope = rememberCoroutineScope()
    var refreshing by remember { mutableStateOf(false) }
    suspend fun load() {
        val api = app.api ?: return
        runCatching { api.tasks() }
            .onSuccess { tasks.clear(); tasks.addAll(it.sortedBy { t -> t.createdAt }); error = null }
            .onFailure { error = app.handle(it) }
        loading = false
    }
    LaunchedEffect(nav.top) { load() }
    Column(Modifier.fillMaxSize()) {
        RootTitle("定时任务") {
            IconBtn(Lucide.Plus, "新建", { nav.push(Route.TaskEdit(null)) })
        }
        error?.let { ErrorBar(it, Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) }
        PullToRefreshBox(refreshing, { refreshing = true; scope.launch { load(); refreshing = false } }, Modifier.fillMaxSize()) {
            when {
                loading -> LoadingBox()
                tasks.isEmpty() -> EmptyState(Lucide.CalendarClock, "还没有定时任务") {
                    PrimaryButton("新建任务", { nav.push(Route.TaskEdit(null)) })
                }
                else -> LazyColumn(Modifier.fillMaxSize()) {
                    items(tasks, key = { it.id }) { t ->
                        TaskRow(t, workers, onClick = { nav.push(Route.TaskEdit(t.id)) }, onToggle = { on ->
                            val api = app.api ?: return@TaskRow
                            val i = tasks.indexOfFirst { it.id == t.id }
                            if (i >= 0) tasks[i] = t.copy(enabled = on)
                            scope.launch {
                                runCatching { api.putTask(t.id, t.toInput().copy(enabled = on)) }.onFailure { error = app.handle(it) }
                                load()
                            }
                        })
                    }
                }
            }
        }
    }
}

fun Task.toInput() = TaskInput(name, workers, model, prompt, permission, disabledMcp, schedule, missed, reuseSession, notify, enabled)

@Composable
fun RunResultIcon(status: String?) {
    when (status) {
        "success" -> LIcon(Lucide.CircleCheck, tint = Limon.colors.green, size = 18.dp, desc = "成功")
        "failed" -> LIcon(Lucide.CircleX, tint = Limon.colors.danger, size = 18.dp, desc = "失败")
        "skipped" -> LIcon(Lucide.Ban, tint = Limon.colors.text2, size = 18.dp, desc = "跳过")
        "cancelled" -> LIcon(Lucide.Ban, tint = Limon.colors.text2, size = 18.dp, desc = "已取消")
        "running" -> Spinner(16.dp, Limon.colors.accent)
        else -> {}
    }
}

fun runStatusText(s: String): String = when (s) {
    "success" -> "成功"
    "failed" -> "失败"
    "skipped" -> "跳过"
    "cancelled" -> "已取消"
    "running" -> "运行中"
    else -> s
}

@Composable
private fun TaskRow(t: Task, workers: List<WorkerInfo>, onClick: () -> Unit, onToggle: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().tap(onClick = onClick).padding(horizontal = 20.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                LText(t.name, Modifier.weight(1f, fill = false), style = Limon.type.bodyStrong, maxLines = 1)
                Spacer(Modifier.width(6.dp))
                RunResultIcon(t.lastRun?.status)
            }
            LText(Schedules.describe(t.schedule), style = Limon.type.sub, color = Limon.colors.text2, maxLines = 1)
            val names = t.workers.mapNotNull { id -> workers.firstOrNull { it.id == id }?.name }
            val parts = listOfNotNull(
                names.takeIf { it.isNotEmpty() }?.joinToString("、"),
                t.nextRunAt?.takeIf { t.enabled }?.let { "下次 " + TimeFormat.full(it) },
            )
            if (parts.isNotEmpty()) LText(parts.joinToString(" · "), style = Limon.type.small, color = Limon.colors.text2, maxLines = 1)
        }
        Spacer(Modifier.width(10.dp))
        LSwitch(t.enabled, onToggle)
    }
}

// ---------------- 编辑页 ----------------

/** 任务编辑表单的状态。 */
class TaskForm(t: Task?, defaultModel: ModelRef?, val zone: ZoneId = ZoneId.systemDefault()) {
    var name by mutableStateOf(t?.name.orEmpty())
    val workers = mutableStateListOf<String>().apply { addAll(t?.workers.orEmpty()) }
    var model by mutableStateOf(t?.model?.takeIf { !it.isEmpty } ?: defaultModel)
    val disabledMcp = mutableStateListOf<String>().apply { addAll(t?.disabledMcp.orEmpty()) }
    var prompt by mutableStateOf(t?.prompt.orEmpty())
    var permission by mutableStateOf(t?.permission ?: "full")
    var plan by mutableStateOf(t?.schedule?.let(Schedules::toPlan) ?: Plan.Daily(9, 0))
    var tz: String = t?.schedule?.tz?.takeIf { it.isNotBlank() } ?: zone.id
    var missed by mutableStateOf(t?.missed ?: "catch_up")
    var reuse by mutableStateOf(t?.reuseSession ?: false)
    var onSuccess by mutableStateOf(t?.notify?.onSuccess ?: false)
    var onFailure by mutableStateOf(t?.notify?.onFailure ?: true)
    var enabled by mutableStateOf(t?.enabled ?: true)

    /** 各分段之间切换时保留的数值 */
    var hour by mutableStateOf(9)
    var minute by mutableStateOf(0)
    var days by mutableStateOf(setOf(1, 2, 3, 4, 5))
    var interval by mutableStateOf("30")
    var cron by mutableStateOf("0 9 * * *")
    var onceAt by mutableStateOf(ZonedDateTime.now(zone).plusHours(1).withMinute(0).withSecond(0).withNano(0).toInstant().toEpochMilli())

    init {
        when (val p = plan) {
            is Plan.Daily -> { hour = p.hour; minute = p.minute }
            is Plan.Weekly -> { hour = p.hour; minute = p.minute; days = p.days }
            is Plan.Hourly -> minute = p.minute
            is Plan.Interval -> interval = p.minutes.toString()
            is Plan.Cron -> cron = p.expr
            is Plan.Once -> onceAt = p.at
        }
        if (plan is Plan.Cron) cron = (plan as Plan.Cron).expr
    }

    val segment: Int get() = when (plan) {
        is Plan.Daily -> 0
        is Plan.Weekly -> 1
        is Plan.Hourly -> 2
        is Plan.Interval -> 3
        is Plan.Cron -> 4
        is Plan.Once -> 5
    }

    fun selectSegment(i: Int) {
        plan = current(i)
    }

    /** 按分段与当前数值组装计划。 */
    fun current(i: Int = segment): Plan = when (i) {
        0 -> Plan.Daily(hour, minute)
        1 -> Plan.Weekly(days, hour, minute)
        2 -> Plan.Hourly(minute)
        3 -> Plan.Interval(interval.toLongOrNull() ?: 0)
        4 -> Plan.Cron(cron)
        else -> Plan.Once(onceAt)
    }

    fun refresh() {
        plan = current()
    }

    fun validate(): String? {
        val p = current()
        return when {
            name.isBlank() -> "请填写名字"
            prompt.isBlank() -> "请填写提示词"
            model == null -> "请选择模型"
            p is Plan.Weekly && p.days.isEmpty() -> "请至少选一天"
            p is Plan.Interval && p.minutes < 5 -> "间隔最少 5 分钟"
            p is Plan.Cron && CronExpr.parse(p.expr) == null -> "Cron 表达式不对（5 段：分 时 日 月 周）"
            p is Plan.Once && p.at <= System.currentTimeMillis() -> "执行时间要晚于现在"
            else -> null
        }
    }

    fun input(): TaskInput = TaskInput(
        name = name.trim(),
        workers = workers.toList(),
        model = model ?: ModelRef(),
        prompt = prompt.trim(),
        permission = permission,
        disabledMcp = disabledMcp.toList(),
        schedule = Schedules.toSchedule(current(), tz),
        missed = missed,
        reuseSession = reuse,
        notify = TaskNotify(onSuccess, onFailure),
        enabled = enabled,
    )
}

/** 新建 / 编辑定时任务（docs/ui.md 3.7），含执行记录。 */
@Composable
fun TaskEditScreen(app: AppModel, nav: Navigator, id: String?, onBack: (() -> Unit)?) {
    val workers by app.workers.collectAsState()
    val models by app.models.collectAsState()
    var form by remember { mutableStateOf<TaskForm?>(if (id == null) TaskForm(null, app.settings.value.lastModel ?: models.firstOrNull { it.kind == "chat" }?.ref) else null) }
    val runs = remember { mutableStateListOf<TaskRun>() }
    val mcp = remember { mutableStateListOf<McpToggle>() }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var modelPicker by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current

    LaunchedEffect(id) {
        val api = app.api ?: return@LaunchedEffect
        if (id != null) {
            runCatching { api.task(id) }.onSuccess { form = TaskForm(it, null) }.onFailure { error = app.handle(it) }
            runCatching { api.taskRuns(id) }.onSuccess { runs.clear(); runs.addAll(it) }
        }
    }
    val f = form
    // 可开关的 MCP：服务器的 + 每台引用 worker 的
    LaunchedEffect(f, f?.workers?.toList()) {
        val api = app.api ?: return@LaunchedEffect
        if (f == null) return@LaunchedEffect
        val names = app.workers.value.associate { it.id to it.name }
        val list = runCatching { api.myMcp() }.getOrDefault(emptyList()).map { McpToggle(it.id, it.name, "服务器", it.enabled, it.id !in f.disabledMcp, it.status.state) } +
            f.workers.toList().flatMap { w ->
                runCatching { api.workerMcp(w) }.getOrDefault(emptyList()).map { McpToggle(it.id, it.name, names[w] ?: "Worker", it.enabled, it.id !in f.disabledMcp, it.status.state) }
            }
        mcp.clear()
        mcp.addAll(list)
    }

    fun save() {
        val fm = form ?: return
        val api = app.api ?: return
        error = fm.validate()
        if (error != null || busy) return
        busy = true
        scope.launch {
            try {
                if (id == null) api.createTask(fm.input()) else api.putTask(id, fm.input())
                nav.pop()
            } catch (e: Exception) {
                error = app.handle(e)
            } finally {
                busy = false
            }
        }
    }

    Column(Modifier.fillMaxSize().imePadding()) {
        TopBar(if (id == null) "新建任务" else (f?.name?.ifBlank { null } ?: "定时任务"), onBack = onBack) {
            TextLink("保存", ::save, enabled = f != null && !busy)
        }
        if (f == null) {
            if (error != null) ErrorBar(error!!, Modifier.padding(16.dp)) else LoadingBox()
            return@Column
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(bottom = 24.dp)) {
            Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                FieldLabel("名字")
                Field(f.name, { f.name = it }, Modifier.fillMaxWidth(), placeholder = "例如 每日磁盘检查")
                Spacer(Modifier.height(14.dp))
                FieldLabel("提示词")
                Field(f.prompt, { f.prompt = it }, Modifier.fillMaxWidth(), singleLine = false, minLines = 4, maxLines = 12, placeholder = "每次执行时发给 Limon 的话")
            }
            Section(title = "引用的 Worker", footer = if (workers.isEmpty()) "没有可用的 Worker；不引用时任务总能执行" else null) {
                WorkerChecklist(workers, f.workers) { w -> if (w in f.workers) f.workers.remove(w) else f.workers.add(w) }
            }
            Section(title = "模型与权限") {
                val mi = models.firstOrNull { f.model != null && it.ref == f.model }
                ListRow("模型", icon = Lucide.Sparkles, value = mi?.shownName ?: "选择", chevron = true, onClick = { modelPicker = true })
                RowDivider(48.dp)
                Column(Modifier.padding(16.dp)) {
                    Segmented(Permission.entries.map { it.short }, Permission.entries.indexOf(Permission.of(f.permission)), { f.permission = Permission.entries[it].wire }, Modifier.fillMaxWidth())
                }
            }
            if (mcp.isNotEmpty()) {
                Section(title = "MCP") {
                    mcp.forEachIndexed { i, m ->
                        if (i > 0) RowDivider(36.dp)
                        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                            StatusDot(mcpStateColor(m.state), size = 7.dp)
                            Spacer(Modifier.width(12.dp))
                            Column(Modifier.weight(1f)) {
                                LText(m.name, style = Limon.type.body, maxLines = 1)
                                LText(m.group, style = Limon.type.small, color = Limon.colors.text2, maxLines = 1)
                            }
                            LSwitch(m.enabled, { on ->
                                mcp[i] = m.copy(enabled = on)
                                if (on) f.disabledMcp.remove(m.id) else if (m.id !in f.disabledMcp) f.disabledMcp.add(m.id)
                            }, enabled = m.available)
                        }
                    }
                }
            }
            Section(title = "计划", footer = Schedules.describe(f.current(), f.zone)) {
                Column(Modifier.padding(12.dp)) {
                    Segmented(Plan.SEGMENTS, f.segment, { f.selectSegment(it) }, Modifier.fillMaxWidth())
                }
                PlanEditor(f) { kind ->
                    when (kind) {
                        "time" -> TimePickerDialog(context, { _, h, m -> f.hour = h; f.minute = m; f.refresh() }, f.hour, f.minute, true).show()
                        "onceDate" -> {
                            val z = Instant.ofEpochMilli(f.onceAt).atZone(f.zone)
                            DatePickerDialog(context, { _, y, mo, d ->
                                f.onceAt = z.withYear(y).withMonth(mo + 1).withDayOfMonth(d).toInstant().toEpochMilli()
                                f.refresh()
                            }, z.year, z.monthValue - 1, z.dayOfMonth).apply { datePicker.minDate = System.currentTimeMillis() - 1000 }.show()
                        }
                        "onceTime" -> {
                            val z = Instant.ofEpochMilli(f.onceAt).atZone(f.zone)
                            TimePickerDialog(context, { _, h, m ->
                                f.onceAt = z.withHour(h).withMinute(m).toInstant().toEpochMilli()
                                f.refresh()
                            }, z.hour, z.minute, true).show()
                        }
                    }
                }
            }
            Section(title = "执行") {
                Column(Modifier.padding(16.dp)) {
                    LText("Worker 不在线时", style = Limon.type.sub, color = Limon.colors.text2)
                    Spacer(Modifier.height(6.dp))
                    Segmented(listOf("上线后补跑", "跳过"), if (f.missed == "skip") 1 else 0, { f.missed = if (it == 1) "skip" else "catch_up" }, Modifier.fillMaxWidth())
                    Spacer(Modifier.height(14.dp))
                    LText("会话", style = Limon.type.sub, color = Limon.colors.text2)
                    Spacer(Modifier.height(6.dp))
                    Segmented(listOf("每次新开会话", "沿用同一会话"), if (f.reuse) 1 else 0, { f.reuse = it == 1 }, Modifier.fillMaxWidth())
                }
            }
            Section(title = "通知") {
                SwitchRow("成功时通知", f.onSuccess, { f.onSuccess = it })
                RowDivider()
                SwitchRow("失败时通知", f.onFailure, { f.onFailure = it })
            }
            Section {
                SwitchRow("启用", f.enabled, { f.enabled = it })
            }
            error?.let { ErrorBar(it, Modifier.padding(horizontal = 16.dp, vertical = 6.dp)) }
            Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                PrimaryButton("保存", ::save, Modifier.fillMaxWidth(), loading = busy)
                if (id != null) {
                    SecondaryButton("立即执行一次", {
                        val api = app.api ?: return@SecondaryButton
                        scope.launch {
                            runCatching { api.runTask(id) }
                                .onSuccess { sid -> if (sid != null) nav.openSession(sid) }
                                .onFailure { error = app.handle(it) }
                        }
                    }, Modifier.fillMaxWidth(), icon = Lucide.Play)
                    SecondaryButton("删除", { confirmDelete = true }, Modifier.fillMaxWidth(), danger = true, icon = Lucide.Trash2)
                }
            }
            if (id != null) {
                Section(title = "执行记录") {
                    if (runs.isEmpty()) LText("还没有执行过", Modifier.padding(16.dp), color = Limon.colors.text2)
                    runs.forEachIndexed { i, r ->
                        if (i > 0) RowDivider()
                        Row(
                            Modifier.fillMaxWidth().then(if (r.sessionId != null) Modifier.tap { nav.openSession(r.sessionId) } else Modifier).padding(horizontal = 16.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            RunResultIcon(r.status)
                            Spacer(Modifier.width(10.dp))
                            Column(Modifier.weight(1f)) {
                                LText(TimeFormat.full(r.startedAt) + " · " + runStatusText(r.status), style = Limon.type.body, maxLines = 1)
                                val s = r.error.ifBlank { r.summary }
                                if (s.isNotBlank()) LText(s, style = Limon.type.small, color = if (r.error.isNotBlank()) Limon.colors.danger else Limon.colors.text2, maxLines = 2)
                                if (r.sessionId == null && r.status != "skipped") LText("会话已删除", style = Limon.type.small, color = Limon.colors.text2)
                            }
                            if (r.sessionId != null) LIcon(Lucide.ChevronRight, tint = Limon.colors.text2, size = 18.dp)
                        }
                    }
                }
            }
        }
    }
    if (modelPicker) ModelPickerSheet(models, f?.model, onPick = { f?.model = it; modelPicker = false }, onDismiss = { modelPicker = false })
    if (confirmDelete && id != null) {
        ConfirmDialog("删除这个定时任务？", "执行记录会保留，任务本身不能恢复。", "删除", onConfirm = {
            val api = app.api ?: return@ConfirmDialog
            scope.launch { runCatching { api.deleteTask(id) }.onSuccess { nav.pop() }.onFailure { error = app.handle(it) } }
        }, onDismiss = { confirmDelete = false }, danger = true)
    }
}

/** 计划的分段编辑区。[pick] 打开系统的日期 / 时间选择框。 */
@Composable
private fun PlanEditor(f: TaskForm, pick: (String) -> Unit) {
    val hm = "%02d:%02d".format(f.hour, f.minute)
    when (f.plan) {
        is Plan.Daily -> ListRow("时间", icon = Lucide.Clock, value = hm, chevron = true, onClick = { pick("time") })
        is Plan.Weekly -> {
            Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                Schedules.WEEK_ORDER.forEach { d ->
                    val on = d in f.days
                    Box(
                        Modifier
                            .size(38.dp)
                            .clip(CircleShape)
                            .background(if (on) Limon.colors.primary else Limon.colors.bg3)
                            .tap {
                                f.days = if (on) f.days - d else f.days + d
                                f.refresh()
                            },
                        contentAlignment = Alignment.Center,
                    ) {
                        LText(Schedules.weekdayName(d).removePrefix("周"), style = Limon.type.sub, color = if (on) Limon.colors.onPrimary else Limon.colors.text)
                    }
                }
            }
            ListRow("时间", icon = Lucide.Clock, value = hm, chevron = true, onClick = { pick("time") })
        }
        is Plan.Hourly -> Row(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            LText("每小时的第", style = Limon.type.body)
            Field(f.minute.toString(), { v -> f.minute = (v.filter { it.isDigit() }.take(2).toIntOrNull() ?: 0).coerceIn(0, 59); f.refresh() }, Modifier.width(72.dp).padding(horizontal = 8.dp), keyboardType = KeyboardType.Number)
            LText("分钟", style = Limon.type.body)
        }
        is Plan.Interval -> Row(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            LText("每", style = Limon.type.body)
            Field(f.interval, { v -> f.interval = v.filter { it.isDigit() }.take(5); f.refresh() }, Modifier.width(96.dp).padding(horizontal = 8.dp), keyboardType = KeyboardType.Number)
            LText("分钟（最少 5）", style = Limon.type.body)
        }
        is Plan.Cron -> Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
            Field(f.cron, { f.cron = it; f.refresh() }, Modifier.fillMaxWidth(), placeholder = "分 时 日 月 周，例如 0 9 * * 1-5", mono = true)
            Spacer(Modifier.height(8.dp))
            val next = remember(f.cron) {
                CronExpr.parse(f.cron)?.next(ZonedDateTime.now(runCatching { ZoneId.of(f.tz) }.getOrDefault(f.zone)), 3)
            }
            if (next == null) {
                LText("表达式不对", style = Limon.type.small, color = Limon.colors.danger)
            } else {
                LText("接下来 3 次", style = Limon.type.small, color = Limon.colors.text2)
                next.forEach { t -> LText(TimeFormat.full(t.toInstant().toEpochMilli()), style = Limon.type.sub) }
            }
        }
        is Plan.Once -> {
            val z = Instant.ofEpochMilli(f.onceAt).atZone(f.zone)
            ListRow("日期", icon = Lucide.CalendarClock, value = "${z.year}年${z.monthValue}月${z.dayOfMonth}日", chevron = true, onClick = { pick("onceDate") })
            RowDivider(48.dp)
            ListRow("时间", icon = Lucide.Clock, value = "%02d:%02d".format(z.hour, z.minute), chevron = true, onClick = { pick("onceTime") })
        }
    }
}
