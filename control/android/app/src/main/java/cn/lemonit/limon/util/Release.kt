package cn.lemonit.limon.util

import cn.lemonit.limon.data.UpdateFile
import org.bouncycastle.math.ec.rfc8032.Ed25519
import java.security.MessageDigest
import java.util.Base64

/** 发布清单验签与安装包挑选（docs/security.md 5；与 crates/limon-update 同样的规则）。 */
object Release {
    /** 版本号比较：按点分段的数字比较（`0.1.10` > `0.1.9`）。 */
    fun newer(a: String, b: String): Boolean {
        fun p(s: String) = s.trim().removePrefix("v").substringBefore('-').split('.').map { it.toLongOrNull() ?: 0 }
        val x = p(a)
        val y = p(b)
        for (i in 0 until maxOf(x.size, y.size)) {
            val c = (x.getOrElse(i) { 0 }).compareTo(y.getOrElse(i) { 0 })
            if (c != 0) return c > 0
        }
        return false
    }

    /** 解析 `SHA256SUMS.txt`：`<hex>  <文件名>` → 文件名 → 小写 hex。 */
    fun parseSums(text: String): Map<String, String> = text.lineSequence().mapNotNull { l ->
        val t = l.trim()
        val i = t.indexOfFirst { it.isWhitespace() }
        if (i <= 0) return@mapNotNull null
        val h = t.substring(0, i)
        val n = t.substring(i).trim().trimStart('*')
        if (h.length == 64 && n.isNotEmpty()) n to h.lowercase() else null
    }.toMap()

    fun b64(s: String): ByteArray = try {
        Base64.getDecoder().decode(s.trim())
    } catch (_: IllegalArgumentException) {
        Base64.getUrlDecoder().decode(s.trim().trimEnd('='))
    }

    /** Ed25519 验签：[publicKeyB64] 为 32 字节公钥的 base64，[sigB64] 为 64 字节签名的 base64。 */
    fun verify(publicKeyB64: String, data: ByteArray, sigB64: String): Boolean = runCatching {
        val pk = b64(publicKeyB64)
        val sig = b64(sigB64)
        pk.size == Ed25519.PUBLIC_KEY_SIZE && sig.size == Ed25519.SIGNATURE_SIZE &&
            Ed25519.verify(sig, 0, pk, 0, data, 0, data.size)
    }.getOrDefault(false)

    fun sha256Hex(data: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }

    /** 从 `limon-control-<v>-android.apk` 这类文件里挑出这个版本的安卓安装包。 */
    fun pickApk(files: List<UpdateFile>, version: String): UpdateFile? =
        files.firstOrNull { it.name == "limon-control-$version-android.apk" }
            ?: files.firstOrNull { it.name.startsWith("limon-control-$version-android") && it.name.endsWith(".apk") }

    /**
     * 核对下载的安装包：签名清单验签通过、清单里有这个文件且 SHA-256 一致、文件名带新版本号。
     * 返回 null 表示通过，否则是给用户看的原因。
     */
    fun check(publicKeyB64: String, sums: ByteArray, sigB64: String, file: UpdateFile, version: String, data: ByteArray): String? {
        if (!verify(publicKeyB64, sums, sigB64)) return "发布签名不对，已拒绝安装"
        if (!file.name.contains(version)) return "安装包文件名与版本号不符"
        val want = parseSums(String(sums))[file.name] ?: return "签名清单里没有这个安装包"
        if (sha256Hex(data) != want) return "安装包校验失败（SHA-256 不一致）"
        return null
    }
}
