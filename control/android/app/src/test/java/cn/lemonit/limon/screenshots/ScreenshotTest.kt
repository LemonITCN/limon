package cn.lemonit.limon.screenshots

import android.os.Looper
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onRoot
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.app.ChatController
import cn.lemonit.limon.app.Navigator
import cn.lemonit.limon.app.Phase
import cn.lemonit.limon.app.Route
import cn.lemonit.limon.app.Tab
import cn.lemonit.limon.ui.shell.LimonRoot
import cn.lemonit.limon.util.TimeFormat
import com.github.takahirom.roborazzi.ExperimentalRoborazziApi
import com.github.takahirom.roborazzi.captureRoboImage
import com.github.takahirom.roborazzi.captureScreenRoboImage
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.util.TimeZone

private const val PHONE = "zh-rCN-w400dp-h860dp-port-xhdpi"
private const val PHONE_NIGHT = "zh-rCN-w400dp-h860dp-port-night-xhdpi"
private const val TABLET = "zh-rCN-w1280dp-h800dp-land-mdpi"
private const val TABLET_PORT = "zh-rCN-w800dp-h1280dp-port-mdpi"
private const val FOLD = "zh-rCN-w673dp-h841dp-port-xhdpi"

/**
 * 主要页面截图（JVM 上用 Robolectric 渲染 Compose，Roborazzi 存 PNG，只生成不比对）。
 * 运行：scripts/gradle-serial.sh :app:testDebugUnitTest --tests '*ScreenshotTest*'
 * 产物：app/build/outputs/roborazzi/<页面>.png。对话区的网页渲染器在 JVM 上不运行（空白）。
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [35], qualifiers = PHONE, application = android.app.Application::class)
class ScreenshotTest {
    @get:Rule
    val compose = createComposeRule()

    @get:Rule
    val tmp = TemporaryFolder()

    private val scope = MainScope()

    @Before
    fun setUp() {
        TimeZone.setDefault(TimeZone.getTimeZone("Asia/Shanghai"))
        TimeFormat.fixedNow = Fixtures().now
    }

    @After
    fun tearDown() {
        TimeFormat.fixedNow = null
        scope.cancel()
    }

    private fun idle() {
        repeat(5) {
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(20)
        }
    }

    private fun ready(f: Fixtures = Fixtures(), loggedIn: Boolean = true): Pair<AppModel, Navigator> {
        val app = newApp(f, scope, tmp.newFolder(), loggedIn)
        val nav = Navigator { sid, w -> ChatController(app, sid, w) }
        app.start()
        idle()
        return app to nav
    }

    @OptIn(ExperimentalRoborazziApi::class)
    private fun shot(name: String, app: AppModel, nav: Navigator, screen: Boolean = false, before: () -> Unit = {}) {
        before()
        compose.mainClock.autoAdvance = false
        compose.setContent { LimonRoot(app, nav, null) }
        idle()
        compose.mainClock.advanceTimeBy(1200)
        idle()
        compose.mainClock.advanceTimeBy(600)
        val file = "build/outputs/roborazzi/$name.png"
        if (screen) captureScreenRoboImage(file) else compose.onRoot().captureRoboImage(file)
    }

    @Test
    fun login() {
        val (app, nav) = ready(loggedIn = false)
        assertEquals(Phase.Login, app.phase.value)
        shot("01_login", app, nav)
    }

    @Test
    @Config(qualifiers = PHONE_NIGHT)
    fun loginDark() {
        val (app, nav) = ready(loggedIn = false)
        shot("01_login_dark", app, nav)
    }

    @Test
    fun unlock() {
        val (app, nav) = ready(Fixtures(twofaMode = "launch"))
        assertEquals(Phase.Locked, app.phase.value)
        shot("02_unlock", app, nav)
    }

    @Test
    fun sessions() {
        val (app, nav) = ready()
        assertEquals(Phase.Ready, app.phase.value)
        assertEquals(6, app.sessions.value.size)
        shot("03_sessions", app, nav)
    }

    @Test
    @Config(qualifiers = PHONE_NIGHT)
    fun sessionsDark() {
        val (app, nav) = ready()
        shot("03_sessions_dark", app, nav)
    }

    @Test
    fun newChat() {
        val (app, nav) = ready()
        shot("04_chat_new", app, nav) { nav.newChat() }
    }

    @Test
    fun chat() {
        val (app, nav) = ready()
        shot("05_chat", app, nav) { nav.openSession("s2") }
    }

    @Test
    fun workers() {
        val (app, nav) = ready()
        shot("06_workers", app, nav) { nav.select(Tab.Workers) }
    }

    @Test
    fun workerDetail() {
        val (app, nav) = ready()
        shot("07_worker_detail", app, nav) { nav.select(Tab.Workers); nav.push(Route.WorkerDetail("w1")) }
    }

    @Test
    fun mcpEdit() {
        val (app, nav) = ready()
        shot("08_mcp_edit", app, nav) { nav.select(Tab.Workers); nav.push(Route.WorkerDetail("w1")); nav.push(Route.McpEdit("w1", "m1")) }
    }

    @Test
    fun tasks() {
        val (app, nav) = ready()
        shot("09_tasks", app, nav) { nav.select(Tab.Tasks) }
    }

    @Test
    fun taskEdit() {
        val (app, nav) = ready()
        shot("10_task_edit", app, nav) { nav.select(Tab.Tasks); nav.push(Route.TaskEdit("t2")) }
    }

    @Test
    fun notifications() {
        val (app, nav) = ready()
        shot("11_notifications", app, nav) { nav.select(Tab.Notifications) }
    }

    @Test
    fun settings() {
        val (app, nav) = ready()
        shot("12_settings", app, nav) { nav.select(Tab.Settings) }
    }

    @Test
    fun security() {
        val (app, nav) = ready(Fixtures(twofaMode = "launch", launchMethod = "totp"))
        app.unlocked()
        idle()
        shot("13_security", app, nav) { nav.select(Tab.Settings); nav.push(Route.Security) }
    }

    @Test
    fun totpSetup() {
        val (app, nav) = ready()
        shot("14_totp_setup", app, nav) { nav.select(Tab.Settings); nav.push(Route.TotpSetup) }
    }

    @Test
    fun mcpPlugins() {
        val (app, nav) = ready()
        shot("15_mcp_plugins", app, nav) { nav.select(Tab.Settings); nav.push(Route.McpPlugins) }
    }

    // ---------------- 智能体、Skills、记忆、文件（docs/ui.md 6） ----------------

    @Test
    fun newChatAgents() {
        val (app, nav) = ready()
        shot("30_chat_new_agent", app, nav) { nav.newChat(agentId = "a1") }
    }

    @Test
    fun chatRefsAndFiles() {
        val (app, nav) = ready()
        shot("31_chat_refs_files", app, nav) {
            nav.newChat()
            val c = (nav.top as Route.Chat).controller
            c.addRefs(listOf(cn.lemonit.limon.data.FileRef("w1", "/Users/amy/Documents", true), cn.lemonit.limon.data.FileRef("w1", "/Users/amy/notes.md", false)))
            c.addAttachment("季度报告.pdf", "application/pdf", ByteArray(2048))
            c.deliverOn = true
            c.text = "把这些整理成一页摘要"
            idle()
        }
    }

    @Test
    fun agentNoComputer() {
        val (app, nav) = ready()
        shot("32_chat_new_translator", app, nav) { nav.newChat(agentId = "a2") }
    }

    @Test
    fun agents() {
        val (app, nav) = ready()
        shot("33_agents", app, nav) { nav.select(Tab.Settings); nav.push(Route.Agents) }
    }

    @Test
    fun agentEdit() {
        val (app, nav) = ready()
        shot("34_agent_edit", app, nav) { nav.select(Tab.Settings); nav.push(Route.Agents); nav.push(Route.AgentEdit("a2")) }
    }

    @Test
    fun skills() {
        val (app, nav) = ready()
        shot("35_skills", app, nav) { nav.select(Tab.Settings); nav.push(Route.Skills) }
    }

    @Test
    fun skillEdit() {
        val (app, nav) = ready()
        shot("36_skill_edit", app, nav) { nav.select(Tab.Settings); nav.push(Route.Skills); nav.push(Route.SkillEdit("k1")) }
    }

    @Test
    fun memory() {
        val (app, nav) = ready()
        shot("37_memory", app, nav) { nav.select(Tab.Settings); nav.push(Route.Memory) }
    }

    @Test
    fun instructions() {
        val (app, nav) = ready()
        shot("38_instructions", app, nav) { nav.select(Tab.Settings); nav.push(Route.Instructions) }
    }

    @Test
    fun settingsAi() {
        val (app, nav) = ready()
        shot("39_settings", app, nav) { nav.select(Tab.Settings) }
    }

    @OptIn(ExperimentalRoborazziApi::class)
    @Test
    fun fileBrowser() {
        val (app, _) = ready()
        compose.mainClock.autoAdvance = false
        compose.setContent {
            cn.lemonit.limon.ui.theme.LimonTheme(false) {
                cn.lemonit.limon.ui.chat.FileBrowser(app, listOf("w1"), onPick = {}, onDismiss = {})
            }
        }
        idle()
        compose.mainClock.advanceTimeBy(1200)
        idle()
        captureScreenRoboImage("build/outputs/roborazzi/40_file_browser_drives.png")
    }

    @Test
    @Config(qualifiers = TABLET)
    fun tabletChat() {
        val (app, nav) = ready()
        shot("20_tablet_chat", app, nav) { nav.openSession("s1") }
    }

    @Test
    @Config(qualifiers = TABLET)
    fun tabletWorkers() {
        val (app, nav) = ready()
        shot("21_tablet_workers", app, nav) { nav.select(Tab.Workers); nav.push(Route.WorkerDetail("w1")) }
    }

    @Test
    @Config(qualifiers = TABLET_PORT)
    fun tabletPortrait() {
        val (app, nav) = ready()
        shot("22_tablet_portrait_new_chat", app, nav)
    }

    @Test
    @Config(qualifiers = FOLD)
    fun foldTasks() {
        val (app, nav) = ready()
        shot("23_fold_tasks", app, nav) { nav.select(Tab.Tasks) }
    }
}
