package cn.lemonit.limon.ui.shell

import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.app.Navigator
import cn.lemonit.limon.app.Phase
import cn.lemonit.limon.app.UpdateState
import cn.lemonit.limon.browser.BrowserLayer
import cn.lemonit.limon.browser.BrowserManager
import cn.lemonit.limon.browser.LocalBrowser
import cn.lemonit.limon.browser.blockTouchesBelow
import androidx.compose.ui.zIndex
import cn.lemonit.limon.ui.chat.LocalRendererHost
import cn.lemonit.limon.ui.chat.RendererHost
import cn.lemonit.limon.ui.components.LDialog
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.LimonMascot
import cn.lemonit.limon.ui.components.LocalToaster
import cn.lemonit.limon.ui.components.PrimaryButton
import cn.lemonit.limon.ui.components.SecondaryButton
import cn.lemonit.limon.ui.components.Spinner
import cn.lemonit.limon.ui.components.Toaster
import cn.lemonit.limon.ui.login.ChangePasswordScreen
import cn.lemonit.limon.ui.login.LoginScreen
import cn.lemonit.limon.ui.login.UnlockScreen
import cn.lemonit.limon.ui.theme.Limon
import cn.lemonit.limon.ui.theme.LimonTheme
import kotlinx.coroutines.launch

/** 整个界面的根：按 [Phase] 显示登录、改密码、解锁或主界面。 */
@Composable
fun LimonRoot(app: AppModel, nav: Navigator, rendererHost: RendererHost?, toaster: Toaster = remember { Toaster() }, browser: BrowserManager? = null) {
    val phase by app.phase.collectAsState()
    val settings by app.settings.collectAsState()
    val dark = when (settings.theme) {
        "light" -> false
        "dark" -> true
        else -> isSystemInDarkTheme()
    }
    LaunchedEffect(phase) { if (phase == Phase.Login) nav.reset() }
    LimonTheme(dark) {
        CompositionLocalProvider(LocalToaster provides toaster, LocalRendererHost provides rendererHost, LocalBrowser provides browser) {
            Box(Modifier.fillMaxSize().background(Limon.colors.bg)) {
                when (phase) {
                    Phase.Loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { LimonMascot(96.dp) }
                    Phase.Login -> LoginScreen(app)
                    Phase.ChangePassword -> ChangePasswordScreen(app, forced = true, onDone = { app.passwordChanged() })
                    Phase.Locked -> UnlockScreen(app)
                    Phase.Ready -> {
                        // 内置浏览器关着时垫在主界面下面（仍挂在窗口上，AI 能在后面操作、截图），打开时提到最上层
                        Box(Modifier.fillMaxSize().zIndex(1f).blockTouchesBelow()) { MainShell(app, nav) }
                        if (browser != null && (browser.pageOpen || browser.tabs.isNotEmpty())) {
                            BrowserLayer(browser, Modifier.fillMaxSize().zIndex(if (browser.pageOpen) 2f else 0f))
                        }
                        UpdatePrompt(app)
                    }
                }
                toaster.Host()
            }
        }
    }
}

/** 自动检查发现新版本时的提示（安卓下载 APK 交给系统安装器）。 */
@Composable
private fun UpdatePrompt(app: AppModel) {
    val state by app.updater.state.collectAsState()
    val scope = rememberCoroutineScope()
    val s = state
    if (s !is UpdateState.Available && s !is UpdateState.Downloading && s !is UpdateState.Ready && s !is UpdateState.Failed) return
    LDialog(onDismiss = { if (s is UpdateState.Available || s is UpdateState.Failed) app.updater.dismiss() }) {
        when (s) {
            is UpdateState.Available -> {
                LText("发现新版本 ${s.version}", style = Limon.type.title)
                if (s.notes.isNotBlank()) {
                    Spacer(Modifier.height(8.dp))
                    Box(Modifier.heightIn(max = 240.dp).verticalScroll(rememberScrollState())) {
                        LText(s.notes, style = Limon.type.sub, color = Limon.colors.text2)
                    }
                }
                Spacer(Modifier.height(18.dp))
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    SecondaryButton("以后再说", { app.updater.skip() }, Modifier.weight(1f))
                    PrimaryButton("下载并安装", { scope.launch { app.updater.download() } }, Modifier.weight(1f))
                }
            }
            is UpdateState.Downloading -> {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Spinner()
                    Spacer(Modifier.height(0.dp))
                    LText("  正在下载 ${s.version}…", style = Limon.type.body)
                }
            }
            is UpdateState.Ready -> {
                LText("新版本 ${s.version} 已下载", style = Limon.type.title)
                Spacer(Modifier.height(18.dp))
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    SecondaryButton("稍后", { app.updater.dismiss() }, Modifier.weight(1f))
                    PrimaryButton("安装", { app.updater.install() }, Modifier.weight(1f))
                }
            }
            is UpdateState.Failed -> {
                LText("没有更新成功", style = Limon.type.title)
                Spacer(Modifier.height(8.dp))
                LText(s.message, style = Limon.type.sub, color = Limon.colors.text2)
                Spacer(Modifier.height(18.dp))
                PrimaryButton("关闭", { app.updater.dismiss() }, Modifier.fillMaxWidth())
            }
            else -> {}
        }
    }
}
