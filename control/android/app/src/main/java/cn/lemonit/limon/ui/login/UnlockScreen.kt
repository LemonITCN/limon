package cn.lemonit.limon.ui.login

import android.content.Context
import android.content.ContextWrapper
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.fragment.app.FragmentActivity
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.app.Biometric
import cn.lemonit.limon.backend.Core
import cn.lemonit.limon.backend.userMessage
import cn.lemonit.limon.ui.components.CodeInput
import cn.lemonit.limon.ui.components.ErrorBar
import cn.lemonit.limon.ui.components.Field
import cn.lemonit.limon.ui.components.FieldLabel
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.LimonMascot
import cn.lemonit.limon.ui.components.PrimaryButton
import cn.lemonit.limon.ui.components.SecondaryButton
import cn.lemonit.limon.ui.components.TextLink
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.theme.Limon
import kotlinx.coroutines.launch

fun Context.findActivity(): FragmentActivity? {
    var c: Context? = this
    while (c is ContextWrapper) {
        if (c is FragmentActivity) return c
        c = c.baseContext
    }
    return null
}

/** 解锁（两步验证模式为「每次进入 App」时，docs/ui.md 3.2）：全屏遮罩。 */
@Composable
fun UnlockScreen(app: AppModel) {
    val me by app.me.collectAsState()
    val settings by app.settings.collectAsState()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val keyId = settings.biometricKeyId.ifEmpty { me?.security?.biometricKeys?.firstOrNull { it.currentDevice }?.id.orEmpty() }
    val bioReady = me?.security?.launchMethod == "biometric" && keyId.isNotEmpty() &&
        Biometric.hasKey() && app.platform.biometricAvailable()
    var useCode by remember { mutableStateOf(!bioReady) }
    var code by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }

    fun unlockCode(c: String) {
        val api = app.api ?: return
        if (busy) return
        busy = true
        error = null
        scope.launch {
            try {
                api.unlock(c)
                app.unlocked()
            } catch (e: Exception) {
                error = app.handle(e)
                code = ""
            } finally {
                busy = false
            }
        }
    }

    fun unlockBio() {
        val api = app.api ?: return
        val act = context.findActivity() ?: return
        if (busy) return
        busy = true
        error = null
        scope.launch {
            try {
                // 挑战接口同时返回当前令牌 ID（锁定时也能取），签 limon-unlock-v1|令牌ID|挑战
                val (nonce, tokenId) = api.unlockChallenge()
                val sig = Biometric.sign(act, Core.unlockMessage(tokenId.ifEmpty { me?.tokenId.orEmpty() }, nonce))
                api.unlockBiometric(keyId, nonce, sig)
                app.unlocked()
            } catch (e: Biometric.Cancelled) {
                // 用户取消：留在本页，可改用验证码
            } catch (e: Biometric.KeyInvalidated) {
                error = e.message
                useCode = true
            } catch (e: Exception) {
                error = app.handle(e) ?: e.userMessage()
            } finally {
                busy = false
            }
        }
    }

    // 打开即自动弹一次生物识别
    LaunchedEffect(bioReady) { if (bioReady && !useCode) unlockBio() }

    Box(Modifier.fillMaxSize().background(Limon.colors.bg).safeDrawingPadding().imePadding(), contentAlignment = Alignment.Center) {
        Column(
            Modifier.widthIn(max = 420.dp).fillMaxWidth().verticalScroll(rememberScrollState()).padding(24.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            LimonMascot(80.dp)
            Spacer(Modifier.height(14.dp))
            LText(me?.user?.shownName ?: settings.username, style = Limon.type.title)
            Spacer(Modifier.height(4.dp))
            LText("Limon 已锁定", style = Limon.type.sub, color = Limon.colors.text2)
            Spacer(Modifier.height(28.dp))
            if (!useCode && bioReady) {
                PrimaryButton("使用指纹或人脸解锁", ::unlockBio, Modifier.fillMaxWidth(), loading = busy)
                Spacer(Modifier.height(8.dp))
                TextLink("改用验证码", { useCode = true; error = null })
            } else {
                CodeInput(code, { code = it }, ::unlockCode, enabled = !busy)
                Spacer(Modifier.height(18.dp))
                PrimaryButton("解锁", { unlockCode(code) }, Modifier.fillMaxWidth(), enabled = code.length == 6, loading = busy)
                if (bioReady) {
                    Spacer(Modifier.height(8.dp))
                    TextLink("使用指纹或人脸", { useCode = false; unlockBio() })
                }
            }
            error?.let {
                Spacer(Modifier.height(14.dp))
                ErrorBar(it)
            }
            Spacer(Modifier.height(24.dp))
            TextLink("退出登录", { app.logout() }, color = Limon.colors.danger)
        }
    }
}

/** 修改密码（被管理员要求改初始密码时 [forced]，没有返回，只能改或退出登录）。 */
@Composable
fun ChangePasswordScreen(app: AppModel, forced: Boolean, onDone: () -> Unit, onBack: (() -> Unit)? = null) {
    var old by remember { mutableStateOf("") }
    var new by remember { mutableStateOf("") }
    var again by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    fun submit() {
        val api = app.api ?: return
        error = when {
            new.length < 10 -> "新密码至少 10 位"
            new != again -> "两次输入的新密码不一样"
            else -> null
        }
        if (error != null || busy) return
        busy = true
        scope.launch {
            try {
                api.changePassword(old, new)
                onDone()
            } catch (e: Exception) {
                error = app.handle(e)
            } finally {
                busy = false
            }
        }
    }

    Column(Modifier.fillMaxSize().background(Limon.colors.bg).then(if (forced) Modifier.safeDrawingPadding() else Modifier).imePadding()) {
        if (!forced && onBack != null) cn.lemonit.limon.ui.components.TopBar("修改密码", onBack = onBack)
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
            Column(
                Modifier.widthIn(max = 420.dp).fillMaxWidth().verticalScroll(rememberScrollState()).padding(24.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                if (forced) {
                    LimonMascot(72.dp)
                    Spacer(Modifier.height(12.dp))
                    LText("请先修改密码", style = Limon.type.title)
                    Spacer(Modifier.height(4.dp))
                    LText("管理员要求你登录后修改初始密码", style = Limon.type.sub, color = Limon.colors.text2)
                    Spacer(Modifier.height(24.dp))
                }
                Column(Modifier.fillMaxWidth()) {
                    FieldLabel("当前密码")
                    Field(old, { old = it }, Modifier.fillMaxWidth(), password = true, imeAction = ImeAction.Next)
                    Spacer(Modifier.height(14.dp))
                    FieldLabel("新密码", info = "至少 10 位。修改后其他设备会退出登录")
                    Field(new, { new = it }, Modifier.fillMaxWidth(), password = true, imeAction = ImeAction.Next)
                    Spacer(Modifier.height(14.dp))
                    FieldLabel("再输一次新密码")
                    Field(again, { again = it }, Modifier.fillMaxWidth(), password = true, imeAction = ImeAction.Done, onIme = ::submit)
                    Spacer(Modifier.height(20.dp))
                    error?.let {
                        ErrorBar(it)
                        Spacer(Modifier.height(14.dp))
                    }
                    PrimaryButton("修改密码", ::submit, Modifier.fillMaxWidth(), enabled = old.isNotEmpty() && new.isNotEmpty(), loading = busy)
                    if (forced) {
                        Spacer(Modifier.height(10.dp))
                        SecondaryButton("退出登录", { app.logout() }, Modifier.fillMaxWidth(), danger = true, icon = Lucide.LogOut)
                    }
                }
            }
        }
    }
}
