package cn.lemonit.limon.app

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.Settings
import android.widget.Toast
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import cn.lemonit.limon.BuildConfig
import cn.lemonit.limon.MainActivity
import cn.lemonit.limon.R
import cn.lemonit.limon.data.Notification
import java.io.File

/** 安卓上的系统操作：系统通知、剪贴板、打开链接、分享文件、安装更新。 */
class AndroidPlatform(private val context: Context) : Platform, ChatPlatform, UpdatePlatform {
    override val deviceName: String = run {
        val m = Build.MODEL.orEmpty()
        val brand = Build.MANUFACTURER.orEmpty().replaceFirstChar { it.uppercase() }
        if (m.startsWith(brand, ignoreCase = true)) m else "$brand $m".trim()
    }

    override val clientName: String = "android/${BuildConfig.VERSION_NAME}"

    init {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val ch = NotificationChannel(CHANNEL, "会话与任务通知", NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = "定时任务完成或失败、需要确认、会话出错"
                setShowBadge(true)
            }
            context.getSystemService(NotificationManager::class.java)?.createNotificationChannel(ch)
        }
    }

    fun canNotify(): Boolean =
        Build.VERSION.SDK_INT < 33 || ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    override fun postNotification(n: Notification, unread: Long) {
        if (!canNotify()) return
        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(MainActivity.EXTRA_NOTIFICATION_ID, n.id)
            n.sessionId?.let { putExtra(MainActivity.EXTRA_SESSION_ID, it) }
        }
        val pi = PendingIntent.getActivity(context, n.id.hashCode(), intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val b = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(n.title)
            .setContentText(n.body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(n.body))
            .setAutoCancel(true)
            .setContentIntent(pi)
            .setNumber(unread.toInt())
            .setBadgeIconType(NotificationCompat.BADGE_ICON_SMALL)
            .setWhen(n.createdAt.takeIf { it > 0 } ?: System.currentTimeMillis())
            .setShowWhen(true)
            .setCategory(if (n.kind == "confirm") NotificationCompat.CATEGORY_REMINDER else NotificationCompat.CATEGORY_MESSAGE)
        runCatching { NotificationManagerCompat.from(context).notify(n.id.hashCode(), b.build()) }
    }

    override fun clearNotifications() {
        runCatching { NotificationManagerCompat.from(context).cancelAll() }
    }

    override fun biometricAvailable(): Boolean = Biometric.available(context)

    override fun deleteBiometricKey() = Biometric.delete()

    // ---------------- 会话页 ----------------

    override fun copy(text: String) {
        val cm = context.getSystemService(ClipboardManager::class.java) ?: return
        cm.setPrimaryClip(ClipData.newPlainText("Limon", text))
        // 安卓 13 起系统自己会提示已复制
        if (Build.VERSION.SDK_INT < 33) toast("已复制")
    }

    override fun openLink(url: String) {
        runCatching {
            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }.onFailure { toast("没有可以打开链接的应用") }
    }

    override fun share(name: String, mime: String, data: ByteArray) {
        val dir = File(context.cacheDir, "shared").apply { mkdirs() }
        dir.listFiles()?.forEach { it.delete() }
        val safe = name.replace(Regex("[/\\\\:*?\"<>|]"), "_").ifBlank { "附件" }
        val f = File(dir, safe)
        f.writeBytes(data)
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", f)
        val send = Intent(Intent.ACTION_SEND).apply {
            type = mime
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        context.startActivity(Intent.createChooser(send, safe).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    /** 安卓 10 起用 MediaStore 存到「图片/Limon」（不需要权限）；更早的版本走系统分享。 */
    override fun saveImage(name: String, mime: String, data: ByteArray) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            share(name, mime, data)
            return
        }
        val ok = runCatching {
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, name.replace(Regex("[/\\\\:*?\"<>|]"), "_").ifBlank { "limon-${System.currentTimeMillis()}.png" })
                put(MediaStore.Images.Media.MIME_TYPE, mime.takeIf { it.startsWith("image/") } ?: "image/png")
                put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/Limon")
            }
            val uri = context.contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: error("insert")
            try {
                context.contentResolver.openOutputStream(uri)?.use { it.write(data) } ?: error("open")
            } catch (e: Exception) {
                context.contentResolver.delete(uri, null, null)
                throw e
            }
        }.isSuccess
        toast(if (ok) "已保存到相册" else "保存失败")
    }

    override fun toast(text: String) {
        Toast.makeText(context, text, Toast.LENGTH_SHORT).show()
    }

    // ---------------- 更新 ----------------

    override val currentVersion: String = BuildConfig.VERSION_NAME.removeSuffix("-debug")

    override fun updateDir(): File = File(context.cacheDir, "updates")

    override fun install(apk: File) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !context.packageManager.canRequestPackageInstalls()) {
            toast("请允许 Limon 安装应用，然后回来再点「安装」")
            runCatching {
                context.startActivity(
                    Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
            }
            return
        }
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", apk)
        val i = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        runCatching { context.startActivity(i) }.onFailure { toast("无法打开系统安装器") }
    }

    companion object {
        const val CHANNEL = "limon_notify"
    }
}
