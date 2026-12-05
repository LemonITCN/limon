package cn.lemonit.limon.ui.components

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.theme.Limon
import kotlinx.coroutines.delay

/** 顶栏：左侧返回或自定义按钮，中间标题（可点），右侧操作。 */
@Composable
fun TopBar(
    title: String,
    modifier: Modifier = Modifier,
    onBack: (() -> Unit)? = null,
    leading: (@Composable () -> Unit)? = null,
    onTitleClick: (() -> Unit)? = null,
    subtitle: String? = null,
    titleIcon: (@Composable () -> Unit)? = null,
    actions: @Composable RowScope.() -> Unit = {},
) {
    Row(
        modifier.fillMaxWidth().height(54.dp).padding(horizontal = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        when {
            onBack != null -> IconBtn(Lucide.ChevronLeft, "返回", onBack, iconSize = 24.dp)
            leading != null -> leading()
            else -> Spacer(Modifier.width(10.dp))
        }
        if (titleIcon != null) {
            Spacer(Modifier.width(4.dp))
            titleIcon()
        }
        Column(
            Modifier
                .weight(1f)
                .padding(horizontal = 4.dp)
                .clip(RoundedCornerShape(8.dp))
                .then(if (onTitleClick != null) Modifier.tap(onClick = onTitleClick) else Modifier)
                .padding(horizontal = 4.dp, vertical = 2.dp),
        ) {
            LText(title, style = Limon.type.title, maxLines = 1)
            if (!subtitle.isNullOrEmpty()) LText(subtitle, style = Limon.type.small, color = Limon.colors.text2, maxLines = 1)
        }
        Row(verticalAlignment = Alignment.CenterVertically, content = actions)
    }
}

/** 大标题（列表页顶部）。 */
@Composable
fun PageTitle(text: String, modifier: Modifier = Modifier, leading: (@Composable () -> Unit)? = null, actions: @Composable RowScope.() -> Unit = {}) {
    Row(modifier.fillMaxWidth().height(56.dp).padding(start = if (leading != null) 6.dp else 20.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        if (leading != null) {
            leading()
            Spacer(Modifier.width(4.dp))
        }
        LText(text, Modifier.weight(1f), style = Limon.type.largeTitle, maxLines = 1)
        Row(verticalAlignment = Alignment.CenterVertically, content = actions)
    }
}

/** 分组卡片。 */
@Composable
fun Section(
    modifier: Modifier = Modifier,
    title: String? = null,
    footer: String? = null,
    info: String? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    Column(modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        if (title != null) {
            Row(Modifier.padding(start = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                LText(title, style = Limon.type.sub, color = Limon.colors.text2)
                if (info != null) InfoTip(info)
            }
        }
        Column(Modifier.fillMaxWidth().clip(RadiusCard).background(Limon.colors.bg2), content = content)
        if (footer != null) LText(footer, Modifier.padding(start = 6.dp, top = 6.dp, end = 6.dp), style = Limon.type.small, color = Limon.colors.text2)
    }
}

@Composable
fun RowDivider(start: Dp = 16.dp) {
    Box(Modifier.padding(start = start).fillMaxWidth().height(0.5.dp).background(Limon.colors.separator))
}

/** 列表行：图标、标题、副标题、右侧值或控件。 */
@Composable
fun ListRow(
    title: String,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    iconTint: Color = Limon.colors.text2,
    subtitle: String? = null,
    value: String? = null,
    titleColor: Color = Limon.colors.text,
    chevron: Boolean = false,
    enabled: Boolean = true,
    onClick: (() -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null,
) {
    Row(
        modifier
            .fillMaxWidth()
            .heightIn(min = 50.dp)
            .then(if (onClick != null) Modifier.tap(enabled, onClick = onClick) else Modifier)
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (icon != null) {
            LIcon(icon, tint = if (enabled) iconTint else Limon.colors.text2.copy(alpha = 0.5f), size = 20.dp)
            Spacer(Modifier.width(12.dp))
        }
        Column(Modifier.weight(1f)) {
            LText(title, style = Limon.type.body, color = if (enabled) titleColor else Limon.colors.text2, maxLines = 2)
            if (!subtitle.isNullOrEmpty()) LText(subtitle, style = Limon.type.small, color = Limon.colors.text2, maxLines = 3)
        }
        if (value != null) {
            Spacer(Modifier.width(8.dp))
            LText(value, Modifier.widthIn(max = 200.dp), style = Limon.type.body, color = Limon.colors.text2, maxLines = 1)
        }
        if (trailing != null) {
            Spacer(Modifier.width(8.dp))
            trailing()
        }
        if (chevron) {
            Spacer(Modifier.width(4.dp))
            LIcon(Lucide.ChevronRight, tint = Limon.colors.text2, size = 18.dp)
        }
    }
}

@Composable
fun SwitchRow(title: String, checked: Boolean, onChange: (Boolean) -> Unit, subtitle: String? = null, icon: ImageVector? = null, enabled: Boolean = true) {
    ListRow(title, icon = icon, subtitle = subtitle, enabled = enabled, onClick = { onChange(!checked) }) {
        LSwitch(checked, onChange, enabled = enabled)
    }
}

/** 空白态。 */
@Composable
fun EmptyState(icon: ImageVector, title: String, modifier: Modifier = Modifier, action: (@Composable () -> Unit)? = null) {
    Column(modifier.fillMaxSize().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        LIcon(icon, tint = Limon.colors.text2.copy(alpha = 0.6f), size = 40.dp)
        Spacer(Modifier.height(12.dp))
        LText(title, style = Limon.type.body, color = Limon.colors.text2, align = TextAlign.Center)
        if (action != null) {
            Spacer(Modifier.height(16.dp))
            action()
        }
    }
}

@Composable
fun LoadingBox(modifier: Modifier = Modifier) {
    Box(modifier.fillMaxSize(), contentAlignment = Alignment.Center) { Spinner(26.dp) }
}

/** 错误提示条。 */
@Composable
fun ErrorBar(text: String, modifier: Modifier = Modifier, action: String? = null, onAction: (() -> Unit)? = null) {
    val c = Limon.colors
    Row(
        modifier
            .fillMaxWidth()
            .clip(RadiusControl)
            .background(c.danger.copy(alpha = 0.12f))
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        LIcon(Lucide.CircleAlert, tint = c.danger, size = 18.dp)
        Spacer(Modifier.width(8.dp))
        LText(text, Modifier.weight(1f), style = Limon.type.sub, color = c.danger)
        if (action != null && onAction != null) TextLink(action, onAction, color = c.danger)
    }
}

// ---------------- 对话框 ----------------

@Composable
fun LDialog(onDismiss: () -> Unit, content: @Composable ColumnScope.() -> Unit) {
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(
            Modifier
                .padding(24.dp)
                .widthIn(max = 420.dp)
                .fillMaxWidth()
                .clip(RoundedCornerShape(16.dp))
                .background(Limon.colors.bg)
                .padding(20.dp),
            content = content,
        )
    }
}

@Composable
fun ConfirmDialog(
    title: String,
    text: String?,
    confirm: String,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
    danger: Boolean = false,
    cancel: String = "取消",
) {
    LDialog(onDismiss) {
        LText(title, style = Limon.type.title)
        if (text != null) {
            Spacer(Modifier.height(8.dp))
            LText(text, style = Limon.type.body, color = Limon.colors.text2)
        }
        Spacer(Modifier.height(20.dp))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            SecondaryButton(cancel, onDismiss, Modifier.weight(1f))
            if (danger) {
                SecondaryButton(confirm, { onDismiss(); onConfirm() }, Modifier.weight(1f), danger = true)
            } else {
                PrimaryButton(confirm, { onDismiss(); onConfirm() }, Modifier.weight(1f))
            }
        }
    }
}

/** 单个输入的对话框（重命名等）。 */
@Composable
fun InputDialog(title: String, initial: String, placeholder: String, onDone: (String) -> Unit, onDismiss: () -> Unit, confirm: String = "确定") {
    var v by remember { mutableStateOf(initial) }
    val fr = remember { FocusRequester() }
    LDialog(onDismiss) {
        LText(title, style = Limon.type.title)
        Spacer(Modifier.height(14.dp))
        Field(v, { v = it }, Modifier.fillMaxWidth(), placeholder = placeholder, focusRequester = fr, onIme = { if (v.isNotBlank()) { onDismiss(); onDone(v.trim()) } })
        Spacer(Modifier.height(18.dp))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            SecondaryButton("取消", onDismiss, Modifier.weight(1f))
            PrimaryButton(confirm, { onDismiss(); onDone(v.trim()) }, Modifier.weight(1f), enabled = v.isNotBlank())
        }
    }
    LaunchedEffect(Unit) { runCatching { fr.requestFocus() } }
}

// ---------------- 底部弹出页 ----------------

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun Sheet(onDismiss: () -> Unit, title: String? = null, scroll: Boolean = true, content: @Composable ColumnScope.() -> Unit) {
    val state = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = state,
        containerColor = Limon.colors.bg,
        contentColor = Limon.colors.text,
        scrimColor = Limon.colors.scrim,
        dragHandle = {
            Box(Modifier.padding(top = 8.dp, bottom = 4.dp).size(width = 36.dp, height = 4.dp).clip(RoundedCornerShape(2.dp)).background(Limon.colors.text2.copy(alpha = 0.4f)))
        },
    ) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(bottom = 12.dp)) {
            if (title != null) LText(title, Modifier.padding(horizontal = 20.dp, vertical = 10.dp), style = Limon.type.title)
            Column(if (scroll) Modifier.verticalScroll(rememberScrollState()) else Modifier, content = content)
        }
    }
}

/** 弹出菜单项。 */
data class MenuItem(val label: String, val icon: ImageVector? = null, val danger: Boolean = false, val onClick: () -> Unit)

@Composable
fun LMenu(expanded: Boolean, onDismiss: () -> Unit, items: List<MenuItem>, offset: DpOffset = DpOffset(0.dp, 0.dp)) {
    DropdownMenu(
        expanded = expanded,
        onDismissRequest = onDismiss,
        offset = offset,
        containerColor = Limon.colors.bg2,
        shape = RadiusCard,
    ) {
        items.forEach { m ->
            val color = if (m.danger) Limon.colors.danger else Limon.colors.text
            DropdownMenuItem(
                text = { LText(m.label, color = color) },
                leadingIcon = m.icon?.let { { LIcon(it, tint = color, size = 18.dp) } },
                onClick = { onDismiss(); m.onClick() },
            )
        }
    }
}

// ---------------- 轻提示 ----------------

class Toaster {
    var text by mutableStateOf<String?>(null)
        private set
    private var seq by mutableStateOf(0)

    fun show(t: String) {
        text = t
        seq++
    }

    @Composable
    fun Host(modifier: Modifier = Modifier) {
        val t = text
        LaunchedEffect(seq) {
            if (t != null) {
                delay(2200)
                text = null
            }
        }
        Box(modifier.fillMaxSize().padding(bottom = 96.dp), contentAlignment = Alignment.BottomCenter) {
            AnimatedVisibility(t != null, enter = fadeIn(), exit = fadeOut()) {
                LText(
                    t ?: "",
                    Modifier
                        .padding(horizontal = 24.dp)
                        .clip(RoundedCornerShape(20.dp))
                        .background(if (Limon.colors.dark) Color(0xFFEDEEF0) else Color(0xFF1F2328))
                        .padding(horizontal = 16.dp, vertical = 10.dp),
                    style = Limon.type.sub.copy(fontWeight = FontWeight.Medium),
                    color = if (Limon.colors.dark) Color(0xFF1F2328) else Color.White,
                )
            }
        }
    }
}

val LocalToaster = staticCompositionLocalOf { Toaster() }
