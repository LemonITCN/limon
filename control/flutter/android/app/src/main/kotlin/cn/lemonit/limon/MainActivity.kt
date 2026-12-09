package cn.lemonit.limon

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

// FlutterFragmentActivity：生物识别解锁的系统框（BiometricPrompt）要 FragmentActivity
class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 检查更新（lib/platform/update_install.dart）：已验签的 APK 交给系统安装器
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "limon/update").setMethodCallHandler { call, result ->
            when (call.method) {
                "installApk" -> {
                    val path = call.argument<String>("path")
                    if (path == null) {
                        result.error("invalid", "没有安装包路径", null)
                    } else {
                        try {
                            result.success(installApk(File(path)))
                        } catch (e: Exception) {
                            result.error("failed", "无法打开系统安装器：${e.message}", null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    /** 没有「安装未知应用」权限时打开系统设置让用户允许，返回 need_permission；否则打开系统安装器，返回 ok */
    private fun installApk(apk: File): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
            startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
            return "need_permission"
        }
        val uri = FileProvider.getUriForFile(this, "$packageName.update", apk)
        startActivity(
            Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            },
        )
        return "ok"
    }
}
