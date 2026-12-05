package cn.lemonit.limon.core

import cn.lemonit.limon.backend.ApiException
import cn.lemonit.limon.backend.Core
import cn.lemonit.limon.backend.NetworkException
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assume.assumeFalse
import org.junit.BeforeClass
import org.junit.Test
import java.io.File

/**
 * 真内核冒烟测试：主机 JVM 上用 JNA 加载主机版 limon_client 动态库（target/debug），
 * 核对 uniffi 绑定能用、错误能转成给用户看的中文。-Plimon.skipRust=true 时跳过。
 */
class CoreSmokeTest {
    companion object {
        @JvmStatic
        @BeforeClass
        fun load() {
            assumeFalse(System.getProperty("limon.skipRust") == "true")
            val dir = System.getProperty("limon.hostLibDir") ?: return
            val lib = File(dir).listFiles()?.firstOrNull { it.name.startsWith("liblimon_client.") && (it.name.endsWith(".dylib") || it.name.endsWith(".so")) }
                ?: File(dir, "limon_client.dll").takeIf { it.isFile }
            if (lib != null) System.setProperty("uniffi.component.limon_client.libraryOverride", lib.absolutePath)
        }
    }

    @Test
    fun functions() {
        val fp = "sha256-" + "ab".repeat(32)
        assertEquals("127.0.0.1:8443#$fp", Core.normalizeServerAddress(" 127.0.0.1:8443#$fp "))
        assertEquals("limon-unlock-v1|tok|nonce", String(Core.unlockMessage("tok", "nonce")))
        assertTrue(Core.coreVersion().isNotEmpty())
    }

    @Test
    fun releaseVerify() {
        assertEquals("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", Core.sha256Hex("abc".toByteArray()))
        val sums = "${"ab".repeat(32)}  limon-control-0.1.3-android.apk\n"
        // 随便一个签名：内核用编进去的 control 公钥验，必须拒绝
        val fake = java.util.Base64.getEncoder().encodeToString(ByteArray(64))
        try {
            Core.verifyRelease("control", sums, fake)
            fail("伪造的签名应当被拒绝")
        } catch (e: NetworkException) {
            assertEquals("发布签名不对", e.message)
        }
    }

    @Test
    fun badAddressGivesChinese() {
        try {
            Core.normalizeServerAddress("")
            fail("空地址应当报错")
        } catch (e: NetworkException) {
            assertTrue(e.message!!.isNotBlank())
            assertTrue("错误原文不应带调试前缀：${e.message}", !e.message!!.startsWith("message="))
        }
    }

    @Test
    fun unreachableServer() = runBlocking {
        val fp = "sha256-" + "ab".repeat(32)
        // 1 号端口没人监听：连不上
        val b = Core.create("127.0.0.1:1#$fp", "android-test/0")
        try {
            b.request("GET", "/api/info")
            fail("应当连不上")
        } catch (e: NetworkException) {
            assertTrue(e.message!!.contains("连不上") || e.message!!.contains("网络"))
        } catch (e: ApiException) {
            fail("不应是接口错误：${e.message}")
        }
    }
}
