package cn.lemonit.limon.browser

import android.app.Activity
import android.content.MutableContextWrapper
import android.net.Uri
import android.view.ViewGroup
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.widget.FrameLayout
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import cn.lemonit.limon.ui.components.ConfirmDialog
import cn.lemonit.limon.ui.components.Field
import cn.lemonit.limon.ui.components.IconBtn
import cn.lemonit.limon.ui.components.LIcon
import cn.lemonit.limon.ui.components.LText
import cn.lemonit.limon.ui.components.ListRow
import cn.lemonit.limon.ui.components.LocalToaster
import cn.lemonit.limon.ui.components.RadiusControl
import cn.lemonit.limon.ui.components.RowDivider
import cn.lemonit.limon.ui.components.Section
import cn.lemonit.limon.ui.components.Sheet
import cn.lemonit.limon.ui.components.SwitchRow
import cn.lemonit.limon.ui.components.TextLink
import cn.lemonit.limon.ui.components.TopBar
import cn.lemonit.limon.ui.components.tap
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.theme.Limon

val LocalBrowser = staticCompositionLocalOf<BrowserManager?> { null }

/** 吃掉落在这一层上的触摸，不让它漏到下面那层（被盖住的浏览器网页） */
fun Modifier.blockTouchesBelow(): Modifier = this.pointerInput(Unit) {
    awaitPointerEventScope { while (true) awaitPointerEvent() }
}

/**
 * 全屏浏览器页。整个 App 只组合一份：关着时放在主界面下面（被盖住但仍挂在窗口上，网页照常渲染、可截图），
 * 打开时提到最上层（见 LimonRoot）。
 */
@Composable
fun BrowserLayer(m: BrowserManager, modifier: Modifier = Modifier) {
    val toaster = LocalToaster.current
    LaunchedEffect(m) { m.toasts.collect { toaster.show(it) } }
    // 文件选择：只有用户自己点网页里的「选择文件」才会走到这里
    var fileCallback by remember { mutableStateOf<ValueCallback<Array<Uri>>?>(null) }
    val chooser = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { r ->
        fileCallback?.onReceiveValue(WebChromeClient.FileChooserParams.parseResult(r.resultCode, r.data))
        fileCallback = null
    }
    LaunchedEffect(m) {
        m.fileChooser = { params, cb ->
            fileCallback?.onReceiveValue(null)
            fileCallback = cb
            runCatching { chooser.launch(params.createIntent()) }.isSuccess.also { if (!it) { cb.onReceiveValue(null); fileCallback = null } }
        }
    }
    val tab = m.currentTab
    BackHandler(enabled = m.pageOpen) {
        if (tab != null && tab.webView.canGoBack()) tab.webView.goBack() else m.pageOpen = false
    }
    Column(
        modifier
            .background(Limon.colors.bg)
            .blockTouchesBelow()
            .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom))
            .imePadding(),
    ) {
        Toolbar(m, tab)
        if (tab != null && tab.loading) {
            Box(Modifier.fillMaxWidth().height(2.dp).background(Limon.colors.bg2)) {
                Box(Modifier.fillMaxWidth(tab.progress.coerceIn(5, 100) / 100f).fillMaxHeight().background(Limon.colors.accent))
            }
        } else {
            Box(Modifier.fillMaxWidth().height(0.5.dp).background(Limon.colors.separator))
        }
        StatusBars(m)
        Box(Modifier.weight(1f).fillMaxWidth()) {
            if (tab != null) {
                AndroidView(
                    factory = { ctx -> FrameLayout(ctx).apply { layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT) } },
                    modifier = Modifier.fillMaxSize(),
                    update = { box ->
                        val wv = tab.webView
                        if (wv.parent !== box) {
                            box.removeAllViews()
                            (wv.parent as? ViewGroup)?.removeView(wv)
                            // 网页里的下拉框、长按菜单要用 Activity 的 Context
                            (wv.context as? MutableContextWrapper)?.let { w -> (box.context as? Activity ?: findActivity(box.context))?.let { w.baseContext = it } }
                            box.addView(wv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
                        }
                    },
                )
            } else {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    LText("没有打开的网页", style = Limon.type.body, color = Limon.colors.text2)
                }
            }
        }
    }
}

private fun findActivity(c: android.content.Context): Activity? {
    var x: android.content.Context? = c
    while (x is android.content.ContextWrapper) {
        if (x is Activity) return x
        x = x.baseContext
    }
    return null
}

@Composable
private fun Toolbar(m: BrowserManager, tab: BrowserTab?) {
    var editing by remember { mutableStateOf(false) }
    var text by remember { mutableStateOf("") }
    var tabsSheet by remember { mutableStateOf(false) }
    LaunchedEffect(tab?.url, editing) { if (!editing) text = tab?.url?.takeIf { it != "about:blank" }.orEmpty() }
    Row(Modifier.fillMaxWidth().height(54.dp).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        IconBtn(Lucide.X, "关闭浏览器", { m.pageOpen = false }, size = 36.dp)
        IconBtn(Lucide.ChevronLeft, "后退", { tab?.webView?.goBack() }, enabled = tab?.canBack == true, size = 36.dp)
        IconBtn(Lucide.ChevronRight, "前进", { tab?.webView?.goForward() }, enabled = tab?.canForward == true, size = 36.dp)
        IconBtn(if (tab?.loading == true) Lucide.X else Lucide.RotateCw, if (tab?.loading == true) "停止加载" else "刷新", {
            val wv = tab?.webView ?: return@IconBtn
            if (tab.loading) wv.stopLoading() else wv.reload()
        }, enabled = tab != null, size = 36.dp, iconSize = 19.dp)
        Field(
            text, { text = it },
            Modifier.weight(1f).padding(horizontal = 4.dp).onFocusChanged { editing = it.isFocused },
            placeholder = "输入网址",
            keyboardType = KeyboardType.Uri,
            imeAction = ImeAction.Go,
            onIme = { m.userOpen(text) },
        )
        Box(
            Modifier.size(36.dp).clip(RadiusControl).tap { tabsSheet = true },
            contentAlignment = Alignment.Center,
        ) {
            Box(Modifier.size(22.dp).border(1.6.dp, Limon.colors.text, RoundedCornerShape(5.dp)), contentAlignment = Alignment.Center) {
                LText(m.tabs.size.toString(), style = Limon.type.small, color = Limon.colors.text, maxLines = 1)
            }
        }
    }
    if (tabsSheet) {
        Sheet({ tabsSheet = false }, title = "标签页") {
            m.tabs.forEachIndexed { i, t ->
                ListRow(
                    t.title.ifBlank { t.url.ifBlank { "新标签页" } },
                    subtitle = t.url.takeIf { it.isNotBlank() && it != "about:blank" },
                    icon = Lucide.Globe,
                    iconTint = if (i == m.current) Limon.colors.accent else Limon.colors.text2,
                    onClick = { m.selectTab(i); tabsSheet = false },
                    trailing = { IconBtn(Lucide.X, "关闭标签页", { m.closeTab(i) }, size = 32.dp, iconSize = 18.dp) },
                )
                RowDivider(48.dp)
            }
            ListRow(
                "新建标签页", icon = Lucide.Plus, enabled = m.tabs.size < BrowserLogic.MAX_TABS,
                onClick = { m.newTab(); tabsSheet = false },
            )
        }
    }
}

/** 浏览器顶部的条：授权、弹窗、AI 正在操作 / 接管中 */
@Composable
private fun StatusBars(m: BrowserManager) {
    val c = Limon.colors
    m.prompt?.let { p ->
        Bar(c.accent.copy(alpha = 0.12f)) {
            LText("Limon 想访问 ${p.site}", style = Limon.type.bodyStrong, maxLines = 2)
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                TextLink("仅这次", { m.answerPrompt(Grant.Once) })
                TextLink("本会话", { m.answerPrompt(Grant.Session) })
                TextLink("一直允许", { m.answerPrompt(Grant.Always) })
                TextLink("拒绝", { m.answerPrompt(Grant.Deny) }, color = c.danger)
            }
        }
    }
    m.dialog?.let { d ->
        var input by remember(d) { mutableStateOf(d.defaultValue) }
        Bar(c.warning.copy(alpha = 0.14f)) {
            LText("网页${d.kindLabel}", style = Limon.type.small, color = c.text2)
            LText(d.message.ifBlank { "（没有内容）" }, Modifier.padding(top = 2.dp), style = Limon.type.body, maxLines = 6)
            if (d.kind == "prompt") {
                Spacer(Modifier.height(6.dp))
                Field(input, { input = it }, Modifier.fillMaxWidth())
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                if (d.kind != "alert") TextLink("取消", { m.answerDialog(false) }, color = c.text2)
                TextLink("确定", { m.answerDialog(true, if (d.kind == "prompt") input else null) })
            }
        }
    }
    val a = m.active
    if (m.takeover) {
        Bar(c.bg2) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                LIcon(Lucide.User, tint = c.text2, size = 16.dp)
                Spacer(Modifier.width(8.dp))
                LText("你正在操作浏览器，AI 已暂停", Modifier.weight(1f), style = Limon.type.sub, maxLines = 2)
                TextLink("交还", { m.handBack() })
            }
        }
    } else if (a != null) {
        Bar(c.accent.copy(alpha = 0.10f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                LIcon(Lucide.Bot, tint = c.accent, size = 16.dp)
                Spacer(Modifier.width(8.dp))
                LText("AI 正在操作：${a.label}", Modifier.weight(1f), style = Limon.type.sub, maxLines = 2)
                TextLink("接管", { m.takeOver() })
                TextLink("停止", { m.stopAi() }, color = c.danger)
            }
        }
    }
}

@Composable
private fun Bar(bg: androidx.compose.ui.graphics.Color, content: @Composable () -> Unit) {
    Column(Modifier.fillMaxWidth().background(bg).padding(horizontal = 14.dp, vertical = 8.dp)) { content() }
    Box(Modifier.fillMaxWidth().height(0.5.dp).background(Limon.colors.separator))
}

/** 对话页顶部的可点提示：「AI 正在使用浏览器」（浏览器页没打开时） */
@Composable
fun ChatBrowserBar(m: BrowserManager, sessionId: String?) {
    if (m.pageOpen) return
    val a = m.active
    val p = m.prompt
    val d = m.dialog
    val text = when {
        p != null -> "Limon 想访问 ${p.site}，点这里处理"
        d != null && a != null -> "网页弹出了${d.kindLabel}，点这里处理"
        a != null -> "AI 正在使用浏览器：${a.label}"
        else -> return
    }
    val c = Limon.colors
    Row(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 4.dp)
            .clip(RadiusControl)
            .background(c.accent.copy(alpha = 0.12f))
            .tap { m.openPage(sessionId ?: a?.sessionId) }
            .padding(horizontal = 12.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        LIcon(Lucide.Globe, tint = c.accent, size = 16.dp)
        Spacer(Modifier.width(8.dp))
        LText(text, Modifier.weight(1f), style = Limon.type.sub, maxLines = 1)
        LIcon(Lucide.ChevronRight, tint = c.text2, size = 16.dp)
    }
}

/** 设置 → 内置浏览器 */
@Composable
fun BrowserSettingsScreen(app: cn.lemonit.limon.app.AppModel, m: BrowserManager?, onBack: (() -> Unit)?) {
    val settings by app.settings.collectAsState()
    var confirmClear by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize()) {
        TopBar("内置浏览器", onBack = onBack)
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 16.dp)) {
            Section {
                SwitchRow("内置浏览器", settings.browserEnabled, { m?.setEnabled(it) ?: app.store.update { s -> s.copy(browserEnabled = it) } }, icon = Lucide.Globe)
            }
            Section(title = "已允许的网站") {
                if (settings.browserSites.isEmpty()) {
                    ListRow("没有一直允许的网站", titleColor = Limon.colors.text2)
                }
                settings.browserSites.forEachIndexed { i, s ->
                    if (i > 0) RowDivider(16.dp)
                    ListRow(s, trailing = {
                        IconBtn(Lucide.Trash2, "删除", { m?.removeSite(s) ?: app.store.update { st -> st.copy(browserSites = st.browserSites - s) } }, tint = Limon.colors.text2, size = 32.dp, iconSize = 18.dp)
                    })
                }
            }
            Section {
                ListRow("清除内置浏览器数据", icon = Lucide.Trash2, iconTint = Limon.colors.danger, titleColor = Limon.colors.danger, enabled = m != null, onClick = { confirmClear = true })
            }
        }
    }
    if (confirmClear) {
        ConfirmDialog(
            "清除内置浏览器数据？", "Cookie、缓存和网站的登录状态都会删除，打开的标签页会关闭。", "清除",
            onConfirm = { m?.clearData() }, onDismiss = { confirmClear = false }, danger = true,
        )
    }
}
