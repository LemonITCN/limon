package cn.lemonit.limon.ui.chat

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.app.ChatController
import cn.lemonit.limon.app.PendingAttachment
import cn.lemonit.limon.data.FileRef
import cn.lemonit.limon.data.Permission
import cn.lemonit.limon.ui.components.LSwitch
import cn.lemonit.limon.util.TimeFormat
import cn.lemonit.limon.data.WorkerInfo
import cn.lemonit.limon.ui.components.Chip
import cn.lemonit.limon.ui.components.IconBtn
import cn.lemonit.limon.ui.components.LIcon
import cn.lemonit.limon.ui.components.LMenu
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.MenuItem
import cn.lemonit.limon.ui.components.Spinner
import cn.lemonit.limon.ui.components.StatusDot
import cn.lemonit.limon.ui.components.tap
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.theme.Limon
import cn.lemonit.limon.ui.workers.osIcon
import java.io.File

fun permissionIcon(p: Permission): ImageVector = when (p) {
    Permission.Full -> Lucide.ShieldCheck
    Permission.Confirm -> Lucide.ShieldAlert
    Permission.Readonly -> Lucide.Eye
}

/** 输入区（docs/ui.md 3.6）。 */
@Composable
fun Composer(app: AppModel, c: ChatController, onSend: () -> Unit) {
    val context = LocalContext.current
    val workers by app.workers.collectAsState()
    val models by app.models.collectAsState()
    val agents by app.agents.collectAsState()
    var workerPicker by remember { mutableStateOf(false) }
    var modelPicker by remember { mutableStateOf(false) }
    var mcpSheet by remember { mutableStateOf(false) }
    var permMenu by remember { mutableStateOf(false) }
    var addMenu by remember { mutableStateOf(false) }
    var browsing by remember { mutableStateOf(false) }
    var deliverMenu by remember { mutableStateOf(false) }
    var cameraFile by remember { mutableStateOf<Pair<File, Uri>?>(null) }

    fun addUris(uris: List<Uri>) {
        uris.forEach { u ->
            val (name, data) = readUri(context, u) ?: return@forEach
            val mime = context.contentResolver.getType(u) ?: ChatController.mimeOf(name)
            c.addAttachment(name, mime, data)
        }
    }
    val pickMedia = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(9)) { addUris(it) }
    val pickFiles = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { addUris(it) }
    val takePicture = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { ok ->
        val f = cameraFile
        if (ok && f != null && f.first.length() > 0) c.addAttachment("照片-${System.currentTimeMillis() / 1000}.jpg", "image/jpeg", f.first.readBytes())
        f?.first?.delete()
        cameraFile = null
    }
    fun launchCamera() {
        val dir = File(context.cacheDir, "camera").apply { mkdirs() }
        val f = File(dir, "photo-${System.currentTimeMillis()}.jpg")
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", f)
        cameraFile = f to uri
        runCatching { takePicture.launch(uri) }.onFailure { c.error = "无法打开相机" }
    }
    val cameraPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        if (ok) launchCamera() else c.error = "没有相机权限"
    }

    Column(
        Modifier
            .fillMaxWidth()
            .background(Limon.colors.bg)
            .navigationBarsPadding()
            .imePadding()
            .padding(start = 10.dp, end = 10.dp, top = 6.dp, bottom = 8.dp),
    ) {
        // worker 标签行
        // 关闭了「操作电脑」的智能体不显示 worker 标签行
        if (c.canUseComputer) WorkerTags(c.workers, workers, onRemove = { c.toggleWorker(it) }, onAdd = { workerPicker = true })
        // 引用的电脑文件
        if (c.refs.isNotEmpty()) {
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(top = 6.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                c.refs.forEach { r -> RefTag(r, workers.firstOrNull { it.id == r.workerId }?.name ?: "电脑") { c.removeRef(r) } }
            }
        }
        // 附件缩略图 +「同时存到 [电脑]」
        if (c.attachments.isNotEmpty()) {
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                c.attachments.forEach { a -> AttachmentThumb(a) { c.removeAttachment(a) } }
            }
            if (c.workers.isNotEmpty() && c.canUseComputer) {
                val target = c.deliverWorker?.takeIf { it in c.workers } ?: c.workers.first()
                val targetName = workers.firstOrNull { it.id == target }?.name ?: "电脑"
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    LIcon(Lucide.Download, tint = Limon.colors.text2, size = 16.dp)
                    Spacer(Modifier.width(6.dp))
                    LText("同时存到", style = Limon.type.sub, color = Limon.colors.text2)
                    Spacer(Modifier.width(4.dp))
                    Box {
                        LText(
                            targetName + if (c.workers.size > 1) " ▾" else "",
                            Modifier.clip(RoundedCornerShape(6.dp)).tap(c.workers.size > 1) { deliverMenu = true }.padding(horizontal = 4.dp, vertical = 2.dp),
                            style = Limon.type.sub, color = Limon.colors.text, maxLines = 1,
                        )
                        LMenu(deliverMenu, { deliverMenu = false }, c.workers.map { id -> MenuItem(workers.firstOrNull { it.id == id }?.name ?: id) { c.deliverWorker = id } })
                    }
                    Spacer(Modifier.weight(1f))
                    LSwitch(c.deliverOn, { c.deliverOn = it })
                }
            }
        }
        // 输入框
        Row(
            Modifier
                .fillMaxWidth()
                .padding(top = 6.dp)
                .clip(RoundedCornerShape(22.dp))
                .background(Limon.colors.bg2)
                .padding(4.dp),
            verticalAlignment = Alignment.Bottom,
        ) {
            Box {
                IconBtn(Lucide.Plus, "添加附件", { addMenu = true }, tint = Limon.colors.text2)
                LMenu(
                    addMenu, { addMenu = false },
                    listOf(
                        MenuItem("上传文件", Lucide.Paperclip) { pickFiles.launch(arrayOf("*/*")) },
                    ) + (if (c.canUseComputer) listOf(MenuItem("从电脑选择", Lucide.Monitor) { browsing = true }) else emptyList()) + listOf(
                        MenuItem("相册", Lucide.Image) { pickMedia.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) },
                        MenuItem("拍照", Lucide.Camera) {
                            if (ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) launchCamera()
                            else cameraPermission.launch(Manifest.permission.CAMERA)
                        },
                    ),
                )
            }
            Box(Modifier.weight(1f).heightIn(min = 40.dp).padding(horizontal = 4.dp, vertical = 9.dp)) {
                if (c.text.isEmpty()) LText("给 ${c.assistantName(agents)} 发消息", style = Limon.type.body, color = Limon.colors.text2, maxLines = 1)
                BasicTextField(
                    value = c.text,
                    onValueChange = { v ->
                        // 打 @ 弹出 worker 选择
                        if (v.length == c.text.length + 1 && v.endsWith("@") && workers.isNotEmpty()) {
                            c.text = v.dropLast(1)
                            workerPicker = true
                        } else {
                            c.text = v
                        }
                    },
                    modifier = Modifier.fillMaxWidth(),
                    textStyle = Limon.type.body.copy(color = Limon.colors.text),
                    cursorBrush = SolidColor(Limon.colors.accent),
                    maxLines = 8,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                )
            }
            SendButton(c, onSend)
        }
        // 模型、MCP、档位
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            val mi = c.modelInfo(models)
            Chip(onClick = { modelPicker = true }) {
                LIcon(Lucide.Sparkles, tint = Limon.colors.text2, size = 15.dp)
                LText(mi?.shownName ?: (if (models.isEmpty()) "没有可用模型" else "选择模型"), Modifier.widthIn(max = 160.dp), style = Limon.type.sub, maxLines = 1)
                LIcon(Lucide.ChevronDown, tint = Limon.colors.text2, size = 14.dp)
            }
            Chip(onClick = { mcpSheet = true; c.refreshMcp() }) {
                LIcon(Lucide.Plug, tint = Limon.colors.text2, size = 15.dp)
                LText("MCP ${c.mcpEnabledCount}", style = Limon.type.sub, maxLines = 1)
            }
            val p = Permission.of(c.permission)
            Box {
                Chip(onClick = { permMenu = true }) {
                    LIcon(permissionIcon(p), tint = if (p == Permission.Full) Limon.colors.text2 else Limon.colors.accent, size = 15.dp)
                    LText(p.short, style = Limon.type.sub, maxLines = 1)
                }
                LMenu(permMenu, { permMenu = false }, Permission.entries.map { e -> MenuItem(e.label, permissionIcon(e)) { c.setPermission(e.wire) } })
            }
        }
    }

    if (browsing) FileBrowser(app, c.workers, onPick = { c.addRefs(it) }, onDismiss = { browsing = false })
    if (workerPicker) WorkerPickerSheet(workers, c.workers, onToggle = { c.toggleWorker(it) }, onDismiss = { workerPicker = false })
    if (modelPicker) ModelPickerSheet(
        models, c.model, onPick = { c.setModel(it); modelPicker = false }, onDismiss = { modelPicker = false },
        effort = c.reasoningEffort, onEffort = { c.setReasoningEffort(it); modelPicker = false },
    )
    if (mcpSheet) McpSheet(c, onDismiss = { mcpSheet = false })
}

@Composable
private fun SendButton(c: ChatController, onSend: () -> Unit) {
    val colors = Limon.colors
    if (c.busy && c.text.isBlank() && c.attachments.isEmpty()) {
        // 运行中：停止（方形）
        Box(Modifier.size(40.dp).clip(CircleShape).background(colors.text).tap(onClick = c::stop), contentAlignment = Alignment.Center) {
            Box(Modifier.size(13.dp).clip(RoundedCornerShape(3.dp)).background(colors.bg))
        }
    } else {
        val on = c.canSend
        Box(
            Modifier.size(40.dp).clip(CircleShape).background(if (on) colors.primary else colors.bg3).tap(on, onClick = onSend),
            contentAlignment = Alignment.Center,
        ) {
            if (c.sending) Spinner(18.dp, colors.onPrimary) else LIcon(Lucide.ArrowUp, tint = if (on) colors.onPrimary else colors.text2, size = 20.dp, desc = if (c.busy) "排队发送" else "发送")
        }
    }
}

/** 输入框上方的 worker 标签：图标 + 名字 + 在线点 + ×；末尾「+ Worker」。 */
@Composable
fun WorkerTags(selected: List<String>, all: List<WorkerInfo>, onRemove: (String) -> Unit, onAdd: () -> Unit) {
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
        selected.forEach { id ->
            val w = all.firstOrNull { it.id == id }
            val online = w?.online ?: false
            val fg = if (online) Limon.colors.text else Limon.colors.text2
            Row(
                Modifier.clip(RoundedCornerShape(14.dp)).background(Limon.colors.bg2).padding(start = 10.dp, end = 2.dp).heightIn(min = 28.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                LIcon(osIcon(w?.os.orEmpty()), tint = fg, size = 14.dp)
                Spacer(Modifier.width(5.dp))
                LText(w?.name ?: "Worker", Modifier.widthIn(max = 140.dp), style = Limon.type.sub, color = fg, maxLines = 1)
                Spacer(Modifier.width(5.dp))
                if (online) StatusDot(Limon.colors.green, size = 6.dp) else LText("离线", style = Limon.type.small, color = Limon.colors.text2)
                IconBtn(Lucide.X, "移除", { onRemove(id) }, size = 26.dp, iconSize = 14.dp, tint = Limon.colors.text2)
            }
        }
        Row(
            Modifier.clip(RoundedCornerShape(14.dp)).border(1.dp, Limon.colors.separator, RoundedCornerShape(14.dp)).tap(onClick = onAdd).padding(horizontal = 10.dp).heightIn(min = 28.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            LIcon(Lucide.Plus, tint = Limon.colors.text2, size = 14.dp)
            Spacer(Modifier.width(4.dp))
            LText("Worker", style = Limon.type.sub, color = Limon.colors.text2)
        }
    }
}

@Composable
private fun AttachmentThumb(a: PendingAttachment, onRemove: () -> Unit) {
    val bmp: ImageBitmap? = remember(a.localId) {
        a.preview?.let { bytes ->
            runCatching {
                val o = BitmapFactory.Options().apply { inSampleSize = 8 }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, o)?.asImageBitmap()
            }.getOrNull()
        }
    }
    Box(Modifier.size(60.dp)) {
        Box(
            Modifier
                .padding(top = 4.dp, end = 4.dp)
                .size(56.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(Limon.colors.bg2)
                .then(if (a.error != null) Modifier.border(1.5.dp, Limon.colors.danger, RoundedCornerShape(10.dp)) else Modifier),
            contentAlignment = Alignment.Center,
        ) {
            if (bmp != null) {
                Image(bmp, a.name, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            } else {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    LIcon(Lucide.File, tint = Limon.colors.text2, size = 18.dp)
                    LText(a.name.substringAfterLast('.', "").uppercase().take(4), style = Limon.type.small, color = Limon.colors.text2, maxLines = 1)
                }
            }
            if (a.uploading) {
                // 上传进度（内核 upload_with_progress 回调）
                Column(Modifier.fillMaxSize().background(Limon.colors.scrim), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                    LText("${(a.progress * 100).toInt()}%", style = Limon.type.small, color = androidx.compose.ui.graphics.Color.White, maxLines = 1)
                    Spacer(Modifier.height(4.dp))
                    Box(Modifier.width(40.dp).height(3.dp).clip(RoundedCornerShape(2.dp)).background(androidx.compose.ui.graphics.Color.White.copy(alpha = 0.3f))) {
                        Box(Modifier.fillMaxHeight().fillMaxWidth(a.progress.coerceIn(0.02f, 1f)).background(androidx.compose.ui.graphics.Color.White))
                    }
                }
            }
        }
        Box(
            Modifier.align(Alignment.TopEnd).size(20.dp).clip(CircleShape).background(Limon.colors.text).tap(onClick = onRemove),
            contentAlignment = Alignment.Center,
        ) { LIcon(Lucide.X, tint = Limon.colors.bg, size = 12.dp, desc = "移除附件") }
    }
}

/** 读出选中文件的名字与内容（超过 10 MB 的照样读出，由上层提示）。 */
fun readUri(context: Context, uri: Uri): Pair<String, ByteArray>? = runCatching {
    var name = "附件"
    context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cur ->
        if (cur.moveToFirst()) cur.getString(0)?.let { name = it }
    }
    val data = context.contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: return null
    name to data
}.getOrNull()

/** 引用标签：文件 / 文件夹图标 + 电脑名 + 路径，可删除。 */
@Composable
fun RefTag(r: FileRef, workerName: String, onRemove: () -> Unit) {
    Row(
        Modifier.clip(RoundedCornerShape(14.dp)).background(Limon.colors.bg2).padding(start = 10.dp, end = 2.dp).heightIn(min = 28.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        LIcon(if (r.isDir) Lucide.Folder else Lucide.File, tint = Limon.colors.accent, size = 14.dp)
        Spacer(Modifier.width(5.dp))
        LText("$workerName · ", style = Limon.type.sub, color = Limon.colors.text2, maxLines = 1)
        LText(r.path.trimEnd('/', '\\').substringAfterLast('/').substringAfterLast('\\').ifEmpty { r.path }, Modifier.widthIn(max = 180.dp), style = Limon.type.sub, maxLines = 1)
        IconBtn(Lucide.X, "移除引用", onRemove, size = 26.dp, iconSize = 14.dp, tint = Limon.colors.text2)
    }
}
