package cn.lemonit.limon.util

import cn.lemonit.limon.data.UpdateFile
import org.bouncycastle.math.ec.rfc8032.Ed25519
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.security.SecureRandom
import java.util.Base64

class ReleaseTest {
    private val b64 = Base64.getEncoder()

    private fun keypair(): Pair<ByteArray, ByteArray> {
        val sk = ByteArray(Ed25519.SECRET_KEY_SIZE).also { SecureRandom().nextBytes(it) }
        val pk = ByteArray(Ed25519.PUBLIC_KEY_SIZE)
        Ed25519.generatePublicKey(sk, 0, pk, 0)
        return sk to pk
    }

    private fun sign(sk: ByteArray, msg: ByteArray): ByteArray =
        ByteArray(Ed25519.SIGNATURE_SIZE).also { Ed25519.sign(sk, 0, msg, 0, msg.size, it, 0) }

    @Test
    fun versions() {
        assertTrue(Release.newer("0.1.10", "0.1.9"))
        assertTrue(Release.newer("v0.2.0", "0.1.99"))
        assertFalse(Release.newer("0.1.9", "0.1.9"))
        assertFalse(Release.newer("0.1.9", "0.1.10"))
        assertFalse(Release.newer("0.1.0", "0.1.0-debug"))
        assertTrue(Release.newer("0.1.1", "0.1"))
    }

    @Test
    fun sums() {
        val h = "a".repeat(64)
        val m = Release.parseSums("$h  limon-control-0.1.3-android.apk\n${"B".repeat(64)} *limon-worker-0.1.3-linux-x86_64.tar.gz\nbad line\n")
        assertEquals(h, m["limon-control-0.1.3-android.apk"])
        assertEquals("b".repeat(64), m["limon-worker-0.1.3-linux-x86_64.tar.gz"])
        assertEquals(2, m.size)
    }

    @Test
    fun pickApk() {
        val files = listOf(
            UpdateFile("limon-control-0.1.3-macos-universal.zip"),
            UpdateFile("limon-control-0.1.3-android.apk", url = "/x"),
            UpdateFile("limon-control-0.1.3-windows-x86_64.zip"),
        )
        assertEquals("limon-control-0.1.3-android.apk", Release.pickApk(files, "0.1.3")?.name)
        assertNull(Release.pickApk(files, "0.1.4"))
    }

    @Test
    fun verifyAndCheck() {
        val (sk, pk) = keypair()
        val apk = "fake apk bytes".toByteArray()
        val name = "limon-control-0.1.3-android.apk"
        val sums = "${Release.sha256Hex(apk)}  $name\n".toByteArray()
        val sig = b64.encodeToString(sign(sk, sums))
        val pub = b64.encodeToString(pk)
        val f = UpdateFile(name)
        assertTrue(Release.verify(pub, sums, sig))
        assertNull(Release.check(pub, sums, sig, f, "0.1.3", apk))
        // 安装包被改过
        assertEquals("安装包校验失败（SHA-256 不一致）", Release.check(pub, sums, sig, f, "0.1.3", "x".toByteArray()))
        // 清单被改过
        val tampered = sums.copyOf().also { it[0] = if (it[0] == 'a'.code.toByte()) 'b'.code.toByte() else 'a'.code.toByte() }
        assertEquals("发布签名不对，已拒绝安装", Release.check(pub, tampered, sig, f, "0.1.3", apk))
        // 别的公钥
        val other = b64.encodeToString(keypair().second)
        assertFalse(Release.verify(other, sums, sig))
        // 文件名不带版本号
        assertEquals("安装包文件名与版本号不符", Release.check(pub, sums, sig, f, "0.1.4", apk))
        // 坏输入不抛异常
        assertFalse(Release.verify("!!", sums, sig))
        assertFalse(Release.verify(pub, sums, "AAAA"))
    }

    /** 仓库里的 control 公钥能解析成 32 字节（与 crates/limon-update/keys/control.pub 一致）。 */
    @Test
    fun repoControlKey() {
        val f = generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "crates/limon-update/keys/control.pub") }.firstOrNull { it.isFile } ?: return
        assertEquals(32, Release.b64(f.readText()).size)
    }
}
