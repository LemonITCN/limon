package cn.lemonit.limon.ui.login

import androidx.compose.foundation.Image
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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import cn.lemonit.limon.R
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.backend.userMessage
import cn.lemonit.limon.data.Api
import cn.lemonit.limon.ui.components.CodeInput
import cn.lemonit.limon.ui.components.ErrorBar
import cn.lemonit.limon.ui.components.Field
import cn.lemonit.limon.ui.components.FieldLabel
import cn.lemonit.limon.ui.components.IconBtn
import cn.lemonit.limon.ui.components.LMenu
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.LimonMascot
import cn.lemonit.limon.ui.components.MenuItem
import cn.lemonit.limon.ui.components.PrimaryButton
import cn.lemonit.limon.ui.components.TextLink
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.theme.Limon
import kotlinx.coroutines.launch

/** Limon 图标（深色圆角底 + 前景图形）。 */
@Composable
fun LimonLogo(size: Dp = 72.dp) {
    Box(Modifier.size(size).clip(RoundedCornerShape(size * 0.24f)).background(Color(0xFF1F2328)), contentAlignment = Alignment.Center) {
        Image(painterResource(R.drawable.ic_launcher_foreground), null, Modifier.requiredSize(size * 1.5f))
    }
}

/** 登录页的状态（便于截图测试直接构造）。 */
class LoginState(server: String, username: String) {
    enum class Step { Credentials, Totp, Recovery }

    var server by mutableStateOf(server)
    var username by mutableStateOf(username)
    var password by mutableStateOf("")
    var step by mutableStateOf(Step.Credentials)
    var code by mutableStateOf("")
    var recovery by mutableStateOf("")
    var error by mutableStateOf<String?>(null)
    var busy by mutableStateOf(false)
    var ticket: String? = null
    var api: Api? = null
}

@Composable
fun LoginScreen(app: AppModel) {
    val s0 = app.settings.value
    val st = remember { LoginState(s0.server, s0.username) }
    val scope = rememberCoroutineScope()

    fun submitCredentials() {
        if (st.busy) return
        if (st.server.isBlank() || st.username.isBlank() || st.password.isEmpty()) {
            st.error = "请填写服务器地址、用户名和密码"
            return
        }
        st.busy = true
        st.error = null
        scope.launch {
            try {
                val api = app.connect(st.server.trim())
                st.api = api
                st.server = api.backend.serverAddress
                val r = api.login(st.username.trim(), st.password, app.platform.deviceName)
                when {
                    r.needTotp && r.ticket != null -> {
                        st.ticket = r.ticket
                        st.code = ""
                        st.step = LoginState.Step.Totp
                    }
                    r.token != null -> app.loggedIn(api, r.token, st.username.trim())
                    else -> st.error = "服务器返回的结果不对"
                }
            } catch (e: Exception) {
                st.error = e.userMessage()
            } finally {
                st.busy = false
            }
        }
    }

    fun submitCode(code: String) {
        val api = st.api ?: return
        val ticket = st.ticket ?: return
        if (st.busy || code.isBlank()) return
        st.busy = true
        st.error = null
        scope.launch {
            try {
                val r = api.loginTotp(ticket, code.trim())
                if (r.token != null) app.loggedIn(api, r.token, st.username.trim()) else st.error = "验证没有通过"
            } catch (e: Exception) {
                st.error = e.userMessage()
                st.code = ""
            } finally {
                st.busy = false
            }
        }
    }

    LoginContent(st, app.settings.value.history, ::submitCredentials, ::submitCode)
}

@Composable
fun LoginContent(st: LoginState, history: List<String>, onLogin: () -> Unit, onCode: (String) -> Unit) {
    var scanning by remember { mutableStateOf(false) }
    var historyOpen by remember { mutableStateOf(false) }
    Box(Modifier.fillMaxSize().background(Limon.colors.bg).safeDrawingPadding().imePadding(), contentAlignment = Alignment.TopCenter) {
        Column(
            Modifier
                .widthIn(max = 420.dp)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 24.dp, vertical = 32.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Spacer(Modifier.height(16.dp))
            LimonMascot(88.dp)
            Spacer(Modifier.height(12.dp))
            LText("Limon", style = Limon.type.largeTitle)
            Spacer(Modifier.height(28.dp))
            when (st.step) {
                LoginState.Step.Credentials -> {
                    Column(Modifier.fillMaxWidth()) {
                        FieldLabel("服务器地址", info = "管理后台「服务器信息」里的客户端地址，形如 limon.example.com:8443#sha256-…，可以直接粘贴或扫码")
                        Field(
                            st.server, { st.server = it }, Modifier.fillMaxWidth(),
                            placeholder = "host:8443#sha256-…",
                            keyboardType = KeyboardType.Uri, imeAction = ImeAction.Next,
                            trailing = {
                                Row {
                                    if (history.isNotEmpty()) {
                                        Box {
                                            IconBtn(Lucide.History, "最近的服务器", { historyOpen = true }, size = 32.dp, iconSize = 18.dp, tint = Limon.colors.text2)
                                            LMenu(historyOpen, { historyOpen = false }, history.map { h -> MenuItem(h.substringBefore('#')) { st.server = h } })
                                        }
                                    }
                                    IconBtn(Lucide.ScanLine, "扫码", { scanning = true }, size = 32.dp, iconSize = 18.dp, tint = Limon.colors.text2)
                                }
                            },
                        )
                        Spacer(Modifier.height(14.dp))
                        FieldLabel("用户名")
                        Field(st.username, { st.username = it }, Modifier.fillMaxWidth(), placeholder = "用户名", imeAction = ImeAction.Next)
                        Spacer(Modifier.height(14.dp))
                        FieldLabel("密码")
                        Field(st.password, { st.password = it }, Modifier.fillMaxWidth(), placeholder = "密码", password = true, imeAction = ImeAction.Done, onIme = onLogin)
                        Spacer(Modifier.height(22.dp))
                        st.error?.let {
                            ErrorBar(it)
                            Spacer(Modifier.height(14.dp))
                        }
                        PrimaryButton("登录", onLogin, Modifier.fillMaxWidth(), loading = st.busy)
                    }
                }
                LoginState.Step.Totp -> {
                    LText("输入验证码", style = Limon.type.title)
                    Spacer(Modifier.height(6.dp))
                    LText("打开身份验证器，输入 Limon 的 6 位验证码", style = Limon.type.sub, color = Limon.colors.text2, align = TextAlign.Center)
                    Spacer(Modifier.height(22.dp))
                    CodeInput(st.code, { st.code = it }, onCode, enabled = !st.busy)
                    Spacer(Modifier.height(18.dp))
                    st.error?.let {
                        ErrorBar(it)
                        Spacer(Modifier.height(14.dp))
                    }
                    PrimaryButton("验证", { onCode(st.code) }, Modifier.fillMaxWidth(), enabled = st.code.length == 6, loading = st.busy)
                    Spacer(Modifier.height(8.dp))
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        TextLink("返回", { st.step = LoginState.Step.Credentials; st.error = null }, color = Limon.colors.text2)
                        TextLink("使用恢复码", { st.step = LoginState.Step.Recovery; st.error = null })
                    }
                }
                LoginState.Step.Recovery -> {
                    LText("使用恢复码", style = Limon.type.title)
                    Spacer(Modifier.height(6.dp))
                    LText("每个恢复码只能用一次", style = Limon.type.sub, color = Limon.colors.text2)
                    Spacer(Modifier.height(22.dp))
                    Field(st.recovery, { st.recovery = it }, Modifier.fillMaxWidth(), placeholder = "恢复码", mono = true, imeAction = ImeAction.Done, onIme = { onCode(st.recovery) })
                    Spacer(Modifier.height(18.dp))
                    st.error?.let {
                        ErrorBar(it)
                        Spacer(Modifier.height(14.dp))
                    }
                    PrimaryButton("验证", { onCode(st.recovery) }, Modifier.fillMaxWidth(), enabled = st.recovery.isNotBlank(), loading = st.busy)
                    Spacer(Modifier.height(8.dp))
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        TextLink("返回", { st.step = LoginState.Step.Totp; st.error = null }, color = Limon.colors.text2)
                    }
                }
            }
        }
    }
    if (scanning) {
        QrScanner(onResult = { st.server = it; scanning = false }, onDismiss = { scanning = false })
    }
}
