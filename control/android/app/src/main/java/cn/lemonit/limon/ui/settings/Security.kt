package cn.lemonit.limon.ui.settings

import android.graphics.Bitmap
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
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import cn.lemonit.limon.app.AndroidPlatform
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.app.Biometric
import cn.lemonit.limon.app.Navigator
import cn.lemonit.limon.app.Route
import cn.lemonit.limon.backend.Core
import cn.lemonit.limon.data.Me
import cn.lemonit.limon.ui.components.CodeInput
import cn.lemonit.limon.ui.components.ErrorBar
import cn.lemonit.limon.ui.components.Field
import cn.lemonit.limon.ui.components.FieldLabel
import cn.lemonit.limon.ui.components.LDialog
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.ListRow
import cn.lemonit.limon.ui.components.LoadingBox
import cn.lemonit.limon.ui.components.PrimaryButton
import cn.lemonit.limon.ui.components.RadiusCard
import cn.lemonit.limon.ui.components.RowDivider
import cn.lemonit.limon.ui.components.SecondaryButton
import cn.lemonit.limon.ui.components.Section
import cn.lemonit.limon.ui.components.Segmented
import cn.lemonit.limon.ui.components.Tag
import cn.lemonit.limon.ui.components.TextLink
import cn.lemonit.limon.ui.components.TopBar
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.login.findActivity
import cn.lemonit.limon.ui.theme.Limon
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import kotlinx.coroutines.launch

private val MODES = listOf("off", "login", "launch")
private val MODE_LABELS = listOf("关闭", "登录时", "每次进入 App")
private val LOCK_AFTER = listOf(60L, 300L, 900L, 3600L)

/** 安全：两步验证、验证时机、进入 App 的验证方式、离开多久后重新验证、登录的设备（docs/ui.md 3.9）。 */
@Composable
fun SecurityScreen(app: AppModel, nav: Navigator, onBack: (() -> Unit)?) {
    val me by app.me.collectAsState()
    val context = LocalContext.current
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var disabling by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(nav.top) { app.refreshMe() }
    val m = me
    val bioAvailable = remember { (app.platform as? AndroidPlatform)?.biometricAvailable() ?: false }

    fun put(mode: String, method: String, lock: Long, after: (suspend () -> Unit)? = null) {
        val api = app.api ?: return
        busy = true
        error = null
        scope.launch {
            try {
                api.putSecurity(mode, method, lock)
                after?.invoke()
                app.refreshMe()
            } catch (e: Exception) {
                error = app.handle(e)
            } finally {
                busy = false
            }
        }
    }

    /** 开启生物识别：生成密钥、先验证一次指纹 / 人脸、登记公钥、切换方式。 */
    fun enableBiometric(cur: Me) {
        val api = app.api ?: return
        val act = context.findActivity() ?: return
        busy = true
        error = null
        scope.launch {
            try {
                val pub = Biometric.createKey()
                val keyId = api.addBiometricKey(pub, app.platform.deviceName)
                app.store.update { it.copy(biometricKeyId = keyId) }
                // 立刻验证一次：确认这台设备的生物识别能签名、服务器能验过
                val tokenId = app.settings.value.tokenId.ifEmpty { api.tokens().firstOrNull { it.current }?.id.orEmpty() }
                if (tokenId.isNotEmpty()) {
                    app.store.update { it.copy(tokenId = tokenId) }
                    val nonce = api.unlockChallenge()
                    val sig = Biometric.sign(act, Core.unlockMessage(tokenId, nonce), title = "开启生物识别解锁")
                    api.unlockBiometric(keyId, nonce, sig)
                }
                api.putSecurity(cur.security.twofaMode, "biometric", cur.security.lockAfterS)
                app.refreshMe()
            } catch (e: Biometric.Cancelled) {
                Biometric.delete()
            } catch (e: Exception) {
                Biometric.delete()
                error = app.handle(e) ?: e.message
            } finally {
                busy = false
            }
        }
    }

    fun useTotp(cur: Me) {
        put(cur.security.twofaMode, "totp", cur.security.lockAfterS) {
            val api = app.api ?: return@put
            val key = app.settings.value.biometricKeyId.ifEmpty { cur.security.biometricKeys.firstOrNull { it.currentDevice }?.id.orEmpty() }
            if (key.isNotEmpty()) runCatching { api.deleteBiometricKey(key) }
            Biometric.delete()
            app.store.update { it.copy(biometricKeyId = "") }
        }
    }

    Column(Modifier.fillMaxSize()) {
        TopBar("安全", onBack = onBack)
        if (m == null) {
            LoadingBox()
            return@Column
        }
        val s = m.security
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(bottom = 16.dp)) {
            Section(title = "两步验证", info = "用身份验证器（如 Google Authenticator、1Password）生成 6 位动态验证码") {
                if (s.totpEnabled) {
                    ListRow("身份验证器", icon = Lucide.ShieldCheck, iconTint = Limon.colors.green, trailing = { Tag("已启用", color = Limon.colors.green) })
                    RowDivider(48.dp)
                    ListRow("关闭两步验证", icon = Lucide.ShieldAlert, titleColor = Limon.colors.danger, iconTint = Limon.colors.danger, onClick = { disabling = true })
                } else {
                    ListRow("启用", icon = Lucide.Shield, subtitle = "绑定身份验证器后才能设置验证时机", chevron = true, onClick = { nav.push(Route.TotpSetup) })
                }
            }
            if (s.totpEnabled) {
                Section(title = "验证时机") {
                    Column(Modifier.padding(12.dp)) {
                        Segmented(MODE_LABELS, MODES.indexOf(s.twofaMode).coerceAtLeast(0), { i -> put(MODES[i], s.launchMethod, s.lockAfterS) }, Modifier.fillMaxWidth())
                    }
                }
                if (s.twofaMode == "launch") {
                    Section(title = "进入 App 的验证方式", footer = if (!bioAvailable) Biometric.unavailableReason(context) else null) {
                        Column(Modifier.padding(12.dp)) {
                            Segmented(listOf("验证码", "生物识别"), if (s.launchMethod == "biometric") 1 else 0, { i ->
                                if (i == 1 && s.launchMethod != "biometric") {
                                    if (bioAvailable) enableBiometric(m) else error = Biometric.unavailableReason(context)
                                } else if (i == 0 && s.launchMethod != "totp") {
                                    useTotp(m)
                                }
                            }, Modifier.fillMaxWidth())
                        }
                    }
                    Section(title = "离开多久后要重新验证") {
                        Column(Modifier.padding(12.dp)) {
                            Segmented(LOCK_AFTER.map { "${it / 60} 分钟" }, LOCK_AFTER.indexOf(s.lockAfterS).coerceAtLeast(0), { i -> put(s.twofaMode, s.launchMethod, LOCK_AFTER[i]) }, Modifier.fillMaxWidth())
                        }
                    }
                }
            }
            error?.let { ErrorBar(it, Modifier.padding(horizontal = 16.dp, vertical = 6.dp)) }
            Section {
                ListRow("登录的设备", icon = Lucide.Smartphone, chevron = true, onClick = { nav.push(Route.Devices) })
            }
            if (busy) Box(Modifier.fillMaxWidth().padding(8.dp), contentAlignment = Alignment.Center) { cn.lemonit.limon.ui.components.Spinner() }
        }
    }
    if (disabling) DisableTotpDialog(app, onDismiss = { disabling = false })
}

@Composable
private fun DisableTotpDialog(app: AppModel, onDismiss: () -> Unit) {
    var password by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LDialog(onDismiss) {
        LText("关闭两步验证", style = Limon.type.title)
        Spacer(Modifier.height(6.dp))
        LText("关闭后登录只需要密码", style = Limon.type.sub, color = Limon.colors.text2)
        Spacer(Modifier.height(14.dp))
        FieldLabel("密码")
        Field(password, { password = it }, Modifier.fillMaxWidth(), password = true, imeAction = ImeAction.Next)
        Spacer(Modifier.height(10.dp))
        FieldLabel("验证码")
        Field(code, { code = it.filter { c -> c.isLetterOrDigit() || c == '-' } }, Modifier.fillMaxWidth(), placeholder = "6 位验证码", mono = true)
        error?.let { Spacer(Modifier.height(10.dp)); ErrorBar(it) }
        Spacer(Modifier.height(18.dp))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            SecondaryButton("取消", onDismiss, Modifier.weight(1f))
            SecondaryButton("关闭", {
                val api = app.api ?: return@SecondaryButton
                busy = true
                scope.launch {
                    runCatching { api.totpDisable(password, code.trim()) }
                        .onSuccess { app.refreshMe(); onDismiss() }
                        .onFailure { error = app.handle(it) }
                    busy = false
                }
            }, Modifier.weight(1f), danger = true, loading = busy, enabled = password.isNotEmpty() && code.isNotBlank())
        }
    }
}

/** 把 otpauth 地址画成二维码。 */
fun qrBitmap(text: String, size: Int = 512): ImageBitmap? = runCatching {
    val m = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, size, size, mapOf(EncodeHintType.MARGIN to 1))
    val px = IntArray(size * size) { i -> if (m.get(i % size, i / size)) android.graphics.Color.BLACK else android.graphics.Color.WHITE }
    Bitmap.createBitmap(px, size, size, Bitmap.Config.ARGB_8888).asImageBitmap()
}.getOrNull()

/** 启用两步验证：二维码与密钥 → 输入验证码 → 显示 10 个恢复码并要求「我已保存」。 */
@Composable
fun TotpSetupScreen(app: AppModel, onDone: () -> Unit, onBack: (() -> Unit)?) {
    var secret by remember { mutableStateOf<String?>(null) }
    var qr by remember { mutableStateOf<ImageBitmap?>(null) }
    var code by remember { mutableStateOf("") }
    var codes by remember { mutableStateOf<List<String>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(Unit) {
        val api = app.api ?: return@LaunchedEffect
        runCatching { api.totpSetup() }
            .onSuccess { secret = it.secret; qr = qrBitmap(it.otpauthUrl) }
            .onFailure { error = app.handle(it) }
    }
    fun enable(c: String) {
        val api = app.api ?: return
        if (busy) return
        busy = true
        error = null
        scope.launch {
            runCatching { api.totpEnable(c) }
                .onSuccess { codes = it }
                .onFailure { error = app.handle(it); code = "" }
            busy = false
        }
    }
    Column(Modifier.fillMaxSize().imePadding()) {
        TopBar("启用两步验证", onBack = if (codes == null) onBack else null)
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(20.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            val rc = codes
            if (rc == null) {
                LText("用身份验证器扫描二维码", style = Limon.type.title)
                Spacer(Modifier.height(16.dp))
                Box(Modifier.size(220.dp).clip(RadiusCard).background(Color.White).padding(10.dp), contentAlignment = Alignment.Center) {
                    val b = qr
                    if (b != null) Image(b, "两步验证二维码", Modifier.fillMaxSize(), filterQuality = FilterQuality.None) else cn.lemonit.limon.ui.components.Spinner()
                }
                Spacer(Modifier.height(14.dp))
                LText("或手动输入密钥", style = Limon.type.sub, color = Limon.colors.text2)
                secret?.let { s ->
                    Spacer(Modifier.height(4.dp))
                    LText(s.chunked(4).joinToString(" "), Modifier.clip(RadiusCard).background(Limon.colors.bg2).padding(horizontal = 12.dp, vertical = 8.dp), style = Limon.type.mono)
                    TextLink("复制密钥", { (app.platform as? AndroidPlatform)?.copy(s) })
                }
                Spacer(Modifier.height(20.dp))
                LText("输入验证器里显示的 6 位验证码", style = Limon.type.sub, color = Limon.colors.text2)
                Spacer(Modifier.height(10.dp))
                CodeInput(code, { code = it }, ::enable, enabled = !busy && secret != null, autoFocus = false)
                error?.let { Spacer(Modifier.height(12.dp)); ErrorBar(it) }
                Spacer(Modifier.height(18.dp))
                PrimaryButton("启用", { enable(code) }, Modifier.widthIn(max = 420.dp).fillMaxWidth(), enabled = code.length == 6, loading = busy)
            } else {
                LText("保存恢复码", style = Limon.type.title)
                Spacer(Modifier.height(6.dp))
                LText("手机丢了或验证器不可用时，用恢复码登录。每个只能用一次，只显示这一次。", style = Limon.type.sub, color = Limon.colors.text2)
                Spacer(Modifier.height(16.dp))
                Column(
                    Modifier.widthIn(max = 420.dp).fillMaxWidth().clip(RadiusCard).background(Limon.colors.bg2).padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    rc.chunked(2).forEach { pair ->
                        Row(Modifier.fillMaxWidth()) {
                            pair.forEach { c -> LText(c, Modifier.weight(1f), style = Limon.type.mono) }
                        }
                    }
                }
                Spacer(Modifier.height(8.dp))
                TextLink("复制全部", { (app.platform as? AndroidPlatform)?.copy(rc.joinToString("\n")) })
                Spacer(Modifier.height(16.dp))
                PrimaryButton("我已保存", { scope.launch { app.refreshMe(); onDone() } }, Modifier.widthIn(max = 420.dp).fillMaxWidth())
            }
        }
    }
}
