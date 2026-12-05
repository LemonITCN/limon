package cn.lemonit.limon.ui.chat

import android.content.ContentValues
import android.graphics.BitmapFactory
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.rememberTransformableState
import androidx.compose.foundation.gestures.transformable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.app.ChatController
import cn.lemonit.limon.backend.userMessage
import cn.lemonit.limon.data.Api
import cn.lemonit.limon.ui.components.IconBtn
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.Spinner
import cn.lemonit.limon.ui.icons.Lucide
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** 全屏看图（双指缩放、双击放大），可保存到相册或分享。 */
@Composable
fun ImageViewer(app: AppModel, id: String, name: String, onDismiss: () -> Unit, toast: (String) -> Unit) {
    val context = LocalContext.current
    var bytes by remember { mutableStateOf<ByteArray?>(null) }
    var bmp by remember { mutableStateOf<ImageBitmap?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var scale by remember { mutableFloatStateOf(1f) }
    var offset by remember { mutableStateOf(Offset.Zero) }
    LaunchedEffect(id) {
        val api = app.api ?: return@LaunchedEffect
        runCatching { api.backend.download("/api/attachments/${Api.enc(id)}") }
            .onSuccess { b ->
                bytes = b
                bmp = withContext(Dispatchers.Default) { BitmapFactory.decodeByteArray(b, 0, b.size)?.asImageBitmap() }
                if (bmp == null) error = "无法显示这张图片"
            }
            .onFailure { error = it.userMessage() }
    }
    val tf = rememberTransformableState { zoom, pan, _ ->
        scale = (scale * zoom).coerceIn(1f, 6f)
        offset = if (scale == 1f) Offset.Zero else offset + pan
    }
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Box(Modifier.fillMaxSize().background(Color.Black)) {
            val b = bmp
            when {
                b != null -> Image(
                    b, name,
                    Modifier
                        .fillMaxSize()
                        .pointerInput(Unit) {
                            detectTapGestures(onDoubleTap = {
                                if (scale > 1f) { scale = 1f; offset = Offset.Zero } else scale = 2.5f
                            })
                        }
                        .transformable(tf)
                        .graphicsLayer(scaleX = scale, scaleY = scale, translationX = offset.x, translationY = offset.y),
                    contentScale = ContentScale.Fit,
                )
                error != null -> LText(error!!, Modifier.align(Alignment.Center), color = Color.White)
                else -> Box(Modifier.align(Alignment.Center)) { Spinner(28.dp, Color.White) }
            }
            Row(Modifier.fillMaxWidth().statusBarsPadding().padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                IconBtn(Lucide.X, "关闭", onDismiss, tint = Color.White)
                LText(name, Modifier.weight(1f).padding(horizontal = 8.dp), color = Color.White, maxLines = 1)
                val data = bytes
                if (data != null) {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        IconBtn(Lucide.Download, "保存到相册", {
                            val ok = runCatching {
                                val mime = ChatController.mimeOf(name).takeIf { it.startsWith("image/") } ?: "image/png"
                                val values = ContentValues().apply {
                                    put(MediaStore.Images.Media.DISPLAY_NAME, name.ifBlank { "limon-${System.currentTimeMillis()}.png" })
                                    put(MediaStore.Images.Media.MIME_TYPE, mime)
                                    put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/Limon")
                                }
                                val uri = context.contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: error("insert")
                                context.contentResolver.openOutputStream(uri)?.use { it.write(data) }
                            }.isSuccess
                            toast(if (ok) "已保存到相册" else "保存失败")
                        }, tint = Color.White)
                    }
                    IconBtn(Lucide.ExternalLink, "分享", {
                        (app.platform as? cn.lemonit.limon.app.ChatPlatform)?.share(name.ifBlank { "image.png" }, ChatController.mimeOf(name), data)
                    }, tint = Color.White)
                }
            }
        }
    }
}
