package cn.lemonit.limon.app

import cn.lemonit.limon.backend.userMessage
import cn.lemonit.limon.data.UpdateFile
import cn.lemonit.limon.util.Release
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import java.io.File

/** 检查更新的状态。 */
sealed class UpdateState {
    data object Idle : UpdateState()
    data object Checking : UpdateState()
    data object UpToDate : UpdateState()
    data class Available(val version: String, val notes: String, val file: UpdateFile, val sumsUrl: String, val sigUrl: String) : UpdateState()
    data class Downloading(val version: String) : UpdateState()
    data class Ready(val version: String, val apk: File) : UpdateState()
    data class Failed(val message: String) : UpdateState()
}

/** 平台部分：当前版本、公钥、存安装包的目录、交给系统安装器。 */
interface UpdatePlatform {
    val currentVersion: String
    fun updateDir(): File
    fun install(apk: File)
}

/**
 * 检查更新（docs/spec.md 10）：`GET /api/update/latest?component=control&os=android`，
 * 有新版本时经服务器下载 APK，用内核验发布签名清单（Ed25519，编进内核的 control 公钥）与 SHA-256 后交给系统安装器。
 */
class Updater(private val app: AppModel) {
    var platform: UpdatePlatform? = null

    private val _state = MutableStateFlow<UpdateState>(UpdateState.Idle)
    val state: StateFlow<UpdateState> get() = _state

    /** 启动与每 6 小时最多自动查一次。 */
    suspend fun checkIfDue() {
        val last = app.store.settings.value.lastUpdateCheck
        if (System.currentTimeMillis() - last < 6 * 3600_000L) return
        check(manual = false)
    }

    suspend fun check(manual: Boolean) {
        val api = app.api ?: return
        val p = platform ?: return
        if (_state.value is UpdateState.Checking || _state.value is UpdateState.Downloading) return
        _state.value = UpdateState.Checking
        try {
            val l = api.latestUpdate()
            app.store.update { it.copy(lastUpdateCheck = System.currentTimeMillis()) }
            val v = l.version
            val f = v?.let { Release.pickApk(l.files, it) }
            _state.value = if (v != null && f != null && Release.newer(v, p.currentVersion) && (manual || app.store.settings.value.skippedVersion != v)) {
                UpdateState.Available(v, l.notes, f, l.sumsUrl, l.sigUrl)
            } else if (manual) {
                UpdateState.UpToDate
            } else {
                UpdateState.Idle
            }
        } catch (e: Exception) {
            _state.value = if (manual) UpdateState.Failed(e.userMessage()) else UpdateState.Idle
        }
    }

    fun skip() {
        (state.value as? UpdateState.Available)?.let { a -> app.store.update { it.copy(skippedVersion = a.version) } }
        _state.value = UpdateState.Idle
    }

    fun dismiss() {
        _state.value = UpdateState.Idle
    }

    suspend fun download() {
        val a = _state.value as? UpdateState.Available ?: return
        val api = app.api ?: return
        val p = platform ?: return
        _state.value = UpdateState.Downloading(a.version)
        try {
            val sums = String(api.backend.download(a.sumsUrl))
            val sig = String(api.backend.download(a.sigUrl)).trim()
            val verified = try {
                app.core.verifyRelease("control", sums, sig)
            } catch (e: Exception) {
                _state.value = UpdateState.Failed("发布签名不对，已拒绝安装")
                return
            }
            val data = api.backend.download(a.file.url)
            Release.check(verified, a.file, a.version, app.core.sha256Hex(data))?.let {
                _state.value = UpdateState.Failed(it)
                return
            }
            val dir = p.updateDir().apply { mkdirs() }
            dir.listFiles()?.forEach { it.delete() }
            val f = File(dir, a.file.name)
            f.writeBytes(data)
            _state.value = UpdateState.Ready(a.version, f)
            p.install(f)
        } catch (e: Exception) {
            _state.value = UpdateState.Failed(e.userMessage())
        }
    }

    fun install() {
        val r = _state.value as? UpdateState.Ready ?: return
        platform?.install(r.apk)
    }
}
