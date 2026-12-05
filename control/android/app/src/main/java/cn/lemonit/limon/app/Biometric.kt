package cn.lemonit.limon.app

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_STRONG
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import kotlin.coroutines.resume
import kotlin.coroutines.suspendCoroutine

/**
 * 生物识别解锁（docs/security.md 2.3）：Android Keystore 里的 EC P-256 密钥，
 * `setUserAuthenticationRequired(true)` + 只认 BIOMETRIC_STRONG，每次签名都要过一次 BiometricPrompt（CryptoObject）。
 */
object Biometric {
    private const val ALIAS = "limon_unlock_key"

    fun available(context: Context): Boolean =
        BiometricManager.from(context).canAuthenticate(BIOMETRIC_STRONG) == BiometricManager.BIOMETRIC_SUCCESS

    /** 不可用的原因（给设置页的说明） */
    fun unavailableReason(context: Context): String = when (BiometricManager.from(context).canAuthenticate(BIOMETRIC_STRONG)) {
        BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED -> "这台设备还没有录入指纹或人脸"
        BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE, BiometricManager.BIOMETRIC_ERROR_HW_UNAVAILABLE -> "这台设备没有可用的强生物识别"
        BiometricManager.BIOMETRIC_ERROR_SECURITY_UPDATE_REQUIRED -> "需要先更新系统安全补丁"
        else -> "这台设备不支持生物识别解锁"
    }

    /** 生成新的密钥对，返回公钥（X.509 SubjectPublicKeyInfo DER 的 base64）。 */
    fun createKey(): String {
        delete()
        val b = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN)
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
            .setDigests(KeyProperties.DIGEST_SHA256)
            .setUserAuthenticationRequired(true)
            .setInvalidatedByBiometricEnrollment(true)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            b.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
        } else {
            @Suppress("DEPRECATION")
            b.setUserAuthenticationValidityDurationSeconds(-1)
        }
        val g = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore")
        g.initialize(b.build())
        val kp = g.generateKeyPair()
        return Base64.encodeToString(kp.public.encoded, Base64.NO_WRAP)
    }

    fun hasKey(): Boolean = runCatching {
        KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.containsAlias(ALIAS)
    }.getOrDefault(false)

    fun delete() {
        runCatching { KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry(ALIAS) }
    }

    class KeyInvalidated : Exception("指纹或人脸有变动，生物识别解锁已失效，请用验证码解锁后在设置里重新开启")
    class Cancelled : Exception("已取消")

    /**
     * 弹出系统生物识别框，通过后用密钥签 [message]，返回 DER 编码签名的 base64。
     * 用户取消抛 [Cancelled]，密钥失效抛 [KeyInvalidated]。
     */
    suspend fun sign(activity: FragmentActivity, message: ByteArray, title: String = "解锁 Limon"): String {
        val sig = Signature.getInstance("SHA256withECDSA")
        try {
            val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            val key = ks.getKey(ALIAS, null) as? PrivateKey ?: throw KeyInvalidated()
            sig.initSign(key)
        } catch (e: KeyPermanentlyInvalidatedException) {
            delete()
            throw KeyInvalidated()
        }
        val result: Result<Signature> = suspendCoroutine { cont ->
            val prompt = BiometricPrompt(
                activity,
                ContextCompat.getMainExecutor(activity),
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(r: BiometricPrompt.AuthenticationResult) {
                        val s = r.cryptoObject?.signature
                        cont.resume(if (s != null) Result.success(s) else Result.failure(Exception("生物识别没有返回签名")))
                    }

                    override fun onAuthenticationError(code: Int, msg: CharSequence) {
                        val cancelled = code == BiometricPrompt.ERROR_USER_CANCELED || code == BiometricPrompt.ERROR_NEGATIVE_BUTTON || code == BiometricPrompt.ERROR_CANCELED
                        cont.resume(Result.failure(if (cancelled) Cancelled() else Exception(msg.toString())))
                    }
                },
            )
            val info = BiometricPrompt.PromptInfo.Builder()
                .setTitle(title)
                .setNegativeButtonText("改用验证码")
                .setAllowedAuthenticators(BIOMETRIC_STRONG)
                .build()
            prompt.authenticate(info, BiometricPrompt.CryptoObject(sig))
        }
        val s = result.getOrThrow()
        s.update(message)
        return Base64.encodeToString(s.sign(), Base64.NO_WRAP)
    }
}
