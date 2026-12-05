package cn.lemonit.limon.util

import cn.lemonit.limon.data.UpdateFile
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 版本比较与安装包核对（验签本身在内核 verify_release，见 CoreSmokeTest）。 */
class ReleaseTest {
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
    fun check() {
        val name = "limon-control-0.1.3-android.apk"
        val h = "ab".repeat(32)
        val verified = mapOf(name to h)
        val f = UpdateFile(name)
        assertNull(Release.check(verified, f, "0.1.3", h.uppercase()))
        assertEquals("安装包校验失败（SHA-256 不一致）", Release.check(verified, f, "0.1.3", "cd".repeat(32)))
        assertEquals("签名清单里没有这个安装包", Release.check(emptyMap(), f, "0.1.3", h))
        assertEquals("安装包文件名与版本号不符", Release.check(verified, f, "0.1.4", h))
    }
}
