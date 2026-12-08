package cn.lemonit.limon

import android.Manifest
import android.content.Intent
import android.os.Build
import android.os.Bundle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.fragment.app.FragmentActivity
import kotlinx.coroutines.CompletableDeferred
import cn.lemonit.limon.app.ChatController
import cn.lemonit.limon.app.Navigator
import cn.lemonit.limon.app.Phase
import cn.lemonit.limon.ui.chat.RendererHost
import cn.lemonit.limon.ui.shell.LimonRoot
import kotlinx.coroutines.launch

/** 唯一的界面。FragmentActivity 是 BiometricPrompt 要求的。旋转、分屏、折叠屏展开都不重建（manifest configChanges）。 */
class MainActivity : FragmentActivity() {
    private var pendingSession by mutableStateOf<Pair<String, String?>?>(null)

    private val notifyPermission = registerForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        if (!ok) app().model.store.update { it.copy(systemNotify = false) }
    }

    /** 定位权限框：AI 获取位置时由 LocationService 通过 [askLocation] 弹出 */
    private var locationWait: CompletableDeferred<Map<String, Boolean>>? = null
    private val locationPermission = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { r ->
        locationWait?.complete(r)
        locationWait = null
    }
    private val askLocation: suspend (Array<String>) -> Map<String, Boolean> = { perms ->
        val d = CompletableDeferred<Map<String, Boolean>>()
        locationWait?.complete(emptyMap())
        locationWait = d
        locationPermission.launch(perms)
        d.await()
    }

    private fun app() = application as LimonApplication

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        handle(intent)
        app().location.permissionAsker = askLocation
        val model = app().model
        val platform = app().platform
        setContent {
            val host = remember { RendererHost(applicationContext) }
            val nav = remember {
                Navigator { sid, worker -> ChatController(model, sid, worker).also { it.platform = platform } }
            }
            val phase by model.phase.collectAsState()
            // 通知点进来：打开对应会话并标为已读
            LaunchedEffect(phase, pendingSession) {
                val p = pendingSession ?: return@LaunchedEffect
                if (phase != Phase.Ready) return@LaunchedEffect
                pendingSession = null
                nav.openSession(p.first)
                p.second?.let { nid ->
                    model.scope.launch {
                        runCatching { model.api?.markRead(listOf(nid)) }
                        model.refreshUnread()
                    }
                }
            }
            // 第一次进入主界面时申请通知权限（安卓 13+）
            LaunchedEffect(phase) {
                if (phase == Phase.Ready && Build.VERSION.SDK_INT >= 33 && model.settings.value.systemNotify && !platform.canNotify()) {
                    notifyPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
                }
            }
            LimonRoot(model, nav, host, browser = app().browser)
        }
    }

    override fun onDestroy() {
        if (app().location.permissionAsker === askLocation) app().location.permissionAsker = null
        locationWait?.complete(emptyMap())
        locationWait = null
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent)
    }

    private fun handle(i: Intent?) {
        val sid = i?.getStringExtra(EXTRA_SESSION_ID) ?: return
        pendingSession = sid to i.getStringExtra(EXTRA_NOTIFICATION_ID)
    }

    companion object {
        const val EXTRA_SESSION_ID = "session_id"
        const val EXTRA_NOTIFICATION_ID = "notification_id"
    }
}
