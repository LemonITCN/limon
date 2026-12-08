package cn.lemonit.limon.browser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BrowserLogicTest {
    @Test
    fun schemes() {
        assertTrue(BrowserLogic.allowedUrl("https://example.com/a"))
        assertTrue(BrowserLogic.allowedUrl("http://192.168.1.1"))
        assertTrue(BrowserLogic.allowedUrl("about:blank"))
        assertFalse(BrowserLogic.allowedUrl("file:///etc/passwd"))
        assertFalse(BrowserLogic.allowedUrl("javascript:alert(1)"))
        assertFalse(BrowserLogic.allowedUrl("intent://scan/#Intent;end"))
        assertFalse(BrowserLogic.allowedUrl("https://"))
    }

    @Test
    fun sites() {
        assertEquals("example.com", BrowserLogic.site("https://www.example.com/x?y=1"))
        assertEquals("mail.example.com", BrowserLogic.site("https://Mail.Example.com"))
        assertEquals("192.168.1.1", BrowserLogic.site("http://192.168.1.1:8080/"))
        assertEquals("", BrowserLogic.site("about:blank"))
    }

    @Test
    fun addressBar() {
        assertEquals("https://example.com", BrowserLogic.fromAddressBar("example.com"))
        assertEquals("http://a.com/x", BrowserLogic.fromAddressBar(" http://a.com/x "))
        assertEquals("https://localhost:3000", BrowserLogic.fromAddressBar("localhost:3000"))
        assertNull(BrowserLogic.fromAddressBar("file:///sdcard"))
        assertNull(BrowserLogic.fromAddressBar("javascript:alert(1)"))
        assertNull(BrowserLogic.fromAddressBar("天气 北京"))
    }

    @Test
    fun cmdsAndScale() {
        assertEquals("text", BrowserLogic.agentCmd("get_text"))
        assertEquals("fill", BrowserLogic.agentCmd("fill_form"))
        assertEquals("press", BrowserLogic.agentCmd("press_key"))
        assertEquals("click", BrowserLogic.agentCmd("click"))
        val (w, h, s) = BrowserLogic.shotSize(1080, 2160)
        assertEquals(640, w)
        assertEquals(1280, h)
        assertEquals(1280.0 / 2160, s, 1e-9)
        assertEquals(Triple(800, 600, 1.0), BrowserLogic.shotSize(800, 600))
        // 截图上 (320, 640) → 视图物理像素 (540, 1080) → CSS 像素（2.75 倍屏）
        assertEquals(540 / 2.75, BrowserLogic.shotToCss(320.0, s, 2.75), 1e-6)
    }

    @Test
    fun tabsList() {
        val t = BrowserLogic.tabsText(listOf("首页" to "https://a.com/", "" to ""), 1)
        assertEquals("[1] 首页 — https://a.com/\n[2] （无标题） — about:blank（当前）", t)
        assertEquals("没有打开的标签页", BrowserLogic.tabsText(emptyList(), 0))
    }

    @Test
    fun grants() {
        val always = mutableListOf("a.com")
        val g = SiteGrants { always }
        assertTrue(g.allowed("s1", "a.com"))
        assertTrue(g.allowed("s1", ""))
        assertFalse(g.allowed("s1", "b.com"))
        g.grantSession("s1", "b.com")
        assertTrue(g.allowed("s1", "b.com"))
        assertFalse(g.allowed("s2", "b.com"))
        g.grantCall("c.com")
        assertTrue(g.allowed("s2", "c.com"))
        g.endCall()
        assertFalse(g.allowed("s2", "c.com"))
        g.clear()
        assertFalse(g.allowed("s1", "b.com"))
    }
}
