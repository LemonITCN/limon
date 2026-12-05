package cn.lemonit.limon.ui.chat

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.data.FileRef
import cn.lemonit.limon.data.FsEntry
import cn.lemonit.limon.data.FsListing
import cn.lemonit.limon.data.WorkerInfo
import cn.lemonit.limon.ui.components.CheckMark
import cn.lemonit.limon.ui.components.EmptyState
import cn.lemonit.limon.ui.components.ErrorBar
import cn.lemonit.limon.ui.components.IconBtn
import cn.lemonit.limon.ui.components.LIcon
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.LoadingBox
import cn.lemonit.limon.ui.components.PrimaryButton
import cn.lemonit.limon.ui.components.TextLink
import cn.lemonit.limon.ui.components.TopBar
import cn.lemonit.limon.ui.components.tap
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.theme.Limon
import cn.lemonit.limon.ui.workers.osIcon
import cn.lemonit.limon.util.TimeFormat

/** 把 worker 上的路径拆成面包屑（兼容 Windows 盘符与 / 开头的路径）。返回（显示名, 完整路径）。 */
fun breadcrumbs(path: String): List<Pair<String, String>> {
    if (path.isEmpty()) return emptyList()
    val win = path.length >= 2 && path[1] == ':'
    val sep = if (win || path.contains('\\')) '\\' else '/'
    val parts = path.split('/', '\\').filter { it.isNotEmpty() }
    val out = ArrayList<Pair<String, String>>()
    var cur = if (win) "" else "/"
    if (!win) out += "/" to "/"
    parts.forEachIndexed { i, p ->
        cur = when {
            win && i == 0 -> "$p$sep"
            cur.endsWith(sep) -> cur + p
            else -> "$cur$sep$p"
        }
        out += p to cur
    }
    return out
}

/**
 * worker 文件浏览器（docs/ui.md 6.2）：选电脑（只列在线的，会话已引用的在前）→ 驱动器 → 逐级进入；
 * 文件夹在前，可多选文件和文件夹，或「选择当前文件夹」。选好回调 [onPick]。
 */
@Composable
fun FileBrowser(app: AppModel, referenced: List<String>, onPick: (List<FileRef>) -> Unit, onDismiss: () -> Unit) {
    val workers by app.workers.collectAsState()
    val online = workers.filter { it.online }.sortedWith(compareByDescending<WorkerInfo> { it.id in referenced }.thenBy { it.name })
    var worker by remember { mutableStateOf(online.singleOrNull()) }
    var listing by remember { mutableStateOf<FsListing?>(null) }
    var path by remember { mutableStateOf("") }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val picked = remember { mutableStateListOf<FileRef>() }

    LaunchedEffect(worker?.id, path) {
        val w = worker ?: return@LaunchedEffect
        val api = app.api ?: return@LaunchedEffect
        loading = true
        error = null
        runCatching { api.workerFs(w.id, path) }
            .onSuccess { listing = it }
            .onFailure { error = app.handle(it) }
        loading = false
    }

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Column(Modifier.fillMaxSize().background(Limon.colors.bg).statusBarsPadding().navigationBarsPadding()) {
            val w = worker
            TopBar(
                w?.name ?: "从电脑选择",
                leading = { IconBtn(Lucide.X, "关闭", onDismiss) },
                subtitle = if (picked.isNotEmpty()) "已选 ${picked.size} 项" else null,
            ) {
                if (w != null && online.size > 1) TextLink("换电脑", { worker = null; path = ""; listing = null })
            }
            if (w == null) {
                if (online.isEmpty()) {
                    EmptyState(Lucide.Monitor, "没有在线的电脑")
                } else {
                    LText("选择电脑", Modifier.padding(start = 20.dp, top = 8.dp, bottom = 4.dp), style = Limon.type.sub, color = Limon.colors.text2)
                    online.forEach { o ->
                        Row(Modifier.fillMaxWidth().tap { worker = o; path = "" }.padding(horizontal = 20.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                            LIcon(osIcon(o.os), size = 22.dp)
                            Spacer(Modifier.width(12.dp))
                            Column(Modifier.weight(1f)) {
                                LText(o.name, style = Limon.type.body)
                                LText(o.hostname, style = Limon.type.small, color = Limon.colors.text2)
                            }
                            if (o.id in referenced) LText("已引用", style = Limon.type.small, color = Limon.colors.text2)
                            LIcon(Lucide.ChevronRight, tint = Limon.colors.text2, size = 18.dp)
                        }
                    }
                }
                return@Column
            }
            // 面包屑
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                TextLink("此电脑", { path = "" }, color = if (path.isEmpty()) Limon.colors.text else Limon.colors.accent)
                breadcrumbs(path).forEach { (name, full) ->
                    LIcon(Lucide.ChevronRight, tint = Limon.colors.text2, size = 14.dp)
                    TextLink(name, { path = full }, color = if (full == path) Limon.colors.text else Limon.colors.accent)
                }
            }
            error?.let { ErrorBar(it, Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) }
            Box(Modifier.weight(1f).fillMaxWidth()) {
                val l = listing
                when {
                    loading && l == null -> LoadingBox()
                    l == null -> {}
                    else -> {
                        val entries = l.entries.sortedWith(compareByDescending<FsEntry> { it.isDir }.thenBy { it.name.lowercase() })
                        LazyColumn(Modifier.fillMaxSize()) {
                            if (l.parent != null || path.isNotEmpty()) item {
                                Row(Modifier.fillMaxWidth().tap { path = l.parent ?: "" }.padding(horizontal = 20.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                                    LIcon(Lucide.ArrowLeft, tint = Limon.colors.text2, size = 20.dp)
                                    Spacer(Modifier.width(12.dp))
                                    LText("返回上级", color = Limon.colors.text2)
                                }
                            }
                            items(entries, key = { it.path }) { e ->
                                val ref = FileRef(w.id, e.path, e.isDir)
                                val on = picked.any { it.path == e.path && it.workerId == w.id }
                                EntryRow(e, l.home, on, onOpen = { if (e.isDir) path = e.path else toggle(picked, ref) }, onToggle = { toggle(picked, ref) })
                            }
                            if (l.truncated) item { LText("内容太多，只显示了一部分", Modifier.padding(20.dp), style = Limon.type.small, color = Limon.colors.text2) }
                            if (entries.isEmpty()) item { LText("空文件夹", Modifier.padding(20.dp), color = Limon.colors.text2) }
                        }
                    }
                }
            }
            Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                if (path.isNotEmpty()) TextLink("选择当前文件夹", { onPick(picked.toList() + FileRef(w.id, path, true)); onDismiss() })
                Spacer(Modifier.weight(1f))
                PrimaryButton(if (picked.isEmpty()) "引用" else "引用 ${picked.size} 项", { onPick(picked.toList()); onDismiss() }, enabled = picked.isNotEmpty())
            }
        }
    }
}

private fun toggle(list: MutableList<FileRef>, r: FileRef) {
    val i = list.indexOfFirst { it.workerId == r.workerId && it.path == r.path }
    if (i >= 0) list.removeAt(i) else list.add(r)
}

@Composable
private fun EntryRow(e: FsEntry, home: String, on: Boolean, onOpen: () -> Unit, onToggle: () -> Unit) {
    Row(Modifier.fillMaxWidth().tap(onClick = onOpen).padding(start = 20.dp, end = 12.dp, top = 9.dp, bottom = 9.dp), verticalAlignment = Alignment.CenterVertically) {
        LIcon(
            when {
                e.isDrive -> Lucide.HardDrive
                e.isDir -> Lucide.Folder
                else -> Lucide.File
            },
            tint = if (e.isDir) Limon.colors.accent else Limon.colors.text2, size = 22.dp,
        )
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            LText(if (e.isDrive && e.path == home) "主目录（${e.name}）" else e.name, style = Limon.type.body, maxLines = 1)
            val meta = listOfNotNull(
                if (!e.isDir) TimeFormat.size(e.size) else null,
                e.modified.takeIf { it > 0 }?.let { TimeFormat.short(it) },
            )
            if (meta.isNotEmpty()) LText(meta.joinToString(" · "), style = Limon.type.small, color = Limon.colors.text2, maxLines = 1)
        }
        Box(Modifier.tap(onClick = onToggle).padding(8.dp)) { CheckMark(on) }
    }
}

