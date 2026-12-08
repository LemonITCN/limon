package cn.lemonit.limon.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.Serializable
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** 本机保存的设置。令牌单独加密保存（[SecureBox]）。 */
@Serializable
data class LocalSettings(
    val server: String = "",
    val username: String = "",
    /** 当前令牌的 ID（GET /api/me/tokens 里 current 那条；锁定时取不到，所以登录后记下来） */
    val tokenId: String = "",
    /** 本机生物识别解锁密钥在服务器上的 ID */
    val biometricKeyId: String = "",
    /** 最近 5 个服务器地址，新的在前 */
    val history: List<String> = emptyList(),
    /** system / light / dark */
    val theme: String = "system",
    val systemNotify: Boolean = true,
    val lastModel: ModelRef? = null,
    val lastWorkers: List<String> = emptyList(),
    val lastPermission: String = "full",
    val lastUpdateCheck: Long = 0,
    /** 用户点过「以后再说」的版本 */
    val skippedVersion: String = "",
    /** 内置浏览器开关（存本机，默认开；docs/browser.md 3.1） */
    val browserEnabled: Boolean = true,
    /** 内置浏览器「一直允许」的网站（主机名去掉 www.） */
    val browserSites: List<String> = emptyList(),
    /** 允许 AI 获取位置（存本机，默认开；docs/location.md 1） */
    val locationEnabled: Boolean = true,
)

/** 加解密小块数据（令牌）。真实现用 Android Keystore 的 AES-GCM 密钥。 */
interface SecureBox {
    fun encrypt(plain: String): String
    fun decrypt(cipher: String): String?
}

/** Android Keystore 里的 AES-256-GCM 密钥（不需要用户验证；密钥不出安全硬件 / TEE）。 */
class KeystoreBox(private val alias: String = "limon_token_key") : SecureBox {
    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(alias, null) as? SecretKey)?.let { return it }
        val g = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        g.init(
            KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return g.generateKey()
    }

    override fun encrypt(plain: String): String {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, key())
        val out = c.iv + c.doFinal(plain.toByteArray())
        return Base64.encodeToString(out, Base64.NO_WRAP)
    }

    override fun decrypt(cipher: String): String? = runCatching {
        val all = Base64.decode(cipher, Base64.NO_WRAP)
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, all, 0, 12))
        String(c.doFinal(all, 12, all.size - 12))
    }.getOrNull()
}

private val Context.limonStore: DataStore<Preferences> by preferencesDataStore(name = "limon")

/** 设置与令牌（DataStore）。启动时同步读一次，之后内存里是最新值，写入异步落盘。 */
class Store(private val ds: DataStore<Preferences>, private val box: SecureBox, private val scope: CoroutineScope) {
    constructor(context: Context, box: SecureBox, scope: CoroutineScope) : this(context.applicationContext.limonStore, box, scope)
    private val kSettings = stringPreferencesKey("settings")
    private val kToken = stringPreferencesKey("token")

    private val _settings: MutableStateFlow<LocalSettings>
    val settings: StateFlow<LocalSettings> get() = _settings

    @Volatile
    var token: String? = null
        private set

    init {
        val p = runBlocking { ds.data.first() }
        _settings = MutableStateFlow(p[kSettings]?.let { runCatching { LimonJson.decodeFromString<LocalSettings>(it) }.getOrNull() } ?: LocalSettings())
        token = p[kToken]?.let(box::decrypt)
    }

    fun update(f: (LocalSettings) -> LocalSettings) {
        val n = f(_settings.value)
        _settings.value = n
        val s = LimonJson.encodeToString(LocalSettings.serializer(), n)
        scope.launch { ds.edit { it[kSettings] = s } }
    }

    fun setToken(t: String?) {
        token = t
        val enc = t?.let(box::encrypt)
        scope.launch { ds.edit { if (enc == null) it.remove(kToken) else it[kToken] = enc } }
    }

    companion object {
        /** 把地址放到历史最前，最多留 5 个。 */
        fun pushHistory(history: List<String>, address: String): List<String> =
            (listOf(address) + history.filter { it != address }).take(5)
    }
}
