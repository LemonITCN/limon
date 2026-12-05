package cn.lemonit.limon.ui.components

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.ripple
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import cn.lemonit.limon.ui.icons.Lucide
import cn.lemonit.limon.ui.theme.Limon

val RadiusCard = RoundedCornerShape(12.dp)
val RadiusControl = RoundedCornerShape(10.dp)

/** 点按：带水波纹的 clickable。 */
fun Modifier.tap(enabled: Boolean = true, role: Role = Role.Button, onClick: () -> Unit): Modifier =
    this.clickable(enabled = enabled, role = role, onClick = onClick)

@Composable
fun LIcon(icon: ImageVector, modifier: Modifier = Modifier, tint: Color = Limon.colors.text, size: Dp = 20.dp, desc: String? = null) {
    Icon(icon, desc, modifier.size(size), tint = tint)
}

@Composable
fun LText(
    text: String,
    modifier: Modifier = Modifier,
    style: TextStyle = Limon.type.body,
    color: Color = Limon.colors.text,
    maxLines: Int = Int.MAX_VALUE,
    align: TextAlign? = null,
) {
    Text(text, modifier, style = style, color = color, maxLines = maxLines, overflow = TextOverflow.Ellipsis, textAlign = align)
}

/** 主按钮：柠檬黄底。 */
@Composable
fun PrimaryButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true, loading: Boolean = false) {
    val c = Limon.colors
    Box(
        modifier
            .heightIn(min = 46.dp)
            .clip(RadiusControl)
            .background(if (enabled) c.primary else c.bg3)
            .tap(enabled && !loading, onClick = onClick)
            .padding(horizontal = 18.dp),
        contentAlignment = Alignment.Center,
    ) {
        if (loading) Spinner(18.dp, c.onPrimary) else LText(text, style = Limon.type.bodyStrong, color = if (enabled) c.onPrimary else c.text2, maxLines = 1)
    }
}

/** 次按钮：次级背景。[danger] 时文字为红色。 */
@Composable
fun SecondaryButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    danger: Boolean = false,
    loading: Boolean = false,
    icon: ImageVector? = null,
) {
    val c = Limon.colors
    val fg = when {
        !enabled -> c.text2
        danger -> c.danger
        else -> c.text
    }
    Row(
        modifier
            .heightIn(min = 46.dp)
            .clip(RadiusControl)
            .background(c.bg2)
            .tap(enabled && !loading, onClick = onClick)
            .padding(horizontal = 16.dp),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (loading) {
            Spinner(18.dp, fg)
        } else {
            if (icon != null) {
                LIcon(icon, tint = fg, size = 18.dp)
                Spacer(Modifier.width(8.dp))
            }
            LText(text, style = Limon.type.bodyStrong, color = fg, maxLines = 1)
        }
    }
}

@Composable
fun TextLink(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, color: Color = Limon.colors.accent, enabled: Boolean = true) {
    LText(
        text,
        modifier.clip(RoundedCornerShape(6.dp)).tap(enabled, onClick = onClick).padding(horizontal = 6.dp, vertical = 6.dp),
        style = Limon.type.body,
        color = if (enabled) color else Limon.colors.text2,
    )
}

@Composable
fun IconBtn(
    icon: ImageVector,
    desc: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    tint: Color = Limon.colors.text,
    enabled: Boolean = true,
    size: Dp = 40.dp,
    iconSize: Dp = 22.dp,
) {
    Box(
        modifier
            .size(size)
            .clip(CircleShape)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick, interactionSource = remember { MutableInteractionSource() }, indication = ripple(bounded = true)),
        contentAlignment = Alignment.Center,
    ) {
        LIcon(icon, tint = if (enabled) tint else Limon.colors.text2.copy(alpha = 0.5f), size = iconSize, desc = desc)
    }
}

/** 单行 / 多行输入框。 */
@Composable
fun Field(
    value: String,
    onChange: (String) -> Unit,
    modifier: Modifier = Modifier,
    placeholder: String = "",
    singleLine: Boolean = true,
    password: Boolean = false,
    keyboardType: KeyboardType = KeyboardType.Text,
    imeAction: ImeAction = ImeAction.Default,
    onIme: (() -> Unit)? = null,
    minLines: Int = 1,
    maxLines: Int = if (singleLine) 1 else 8,
    enabled: Boolean = true,
    mono: Boolean = false,
    focusRequester: FocusRequester? = null,
    leading: (@Composable () -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null,
) {
    val c = Limon.colors
    val style = (if (mono) Limon.type.mono else Limon.type.body).copy(color = if (enabled) c.text else c.text2)
    BasicTextField(
        value = value,
        onValueChange = onChange,
        modifier = modifier.then(if (focusRequester != null) Modifier.focusRequester(focusRequester) else Modifier),
        enabled = enabled,
        singleLine = singleLine,
        minLines = minLines,
        maxLines = maxLines,
        textStyle = style,
        cursorBrush = SolidColor(c.accent),
        visualTransformation = if (password) PasswordVisualTransformation() else VisualTransformation.None,
        keyboardOptions = KeyboardOptions(keyboardType = if (password) KeyboardType.Password else keyboardType, imeAction = imeAction),
        keyboardActions = KeyboardActions(onAny = { onIme?.invoke() }),
        decorationBox = { inner ->
            Row(
                Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 46.dp)
                    .clip(RadiusControl)
                    .background(c.bg2)
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalAlignment = if (singleLine) Alignment.CenterVertically else Alignment.Top,
            ) {
                if (leading != null) {
                    leading()
                    Spacer(Modifier.width(10.dp))
                }
                Box(Modifier.weight(1f)) {
                    if (value.isEmpty()) LText(placeholder, style = style, color = c.text2, maxLines = if (singleLine) 1 else maxLines)
                    inner()
                }
                if (trailing != null) {
                    Spacer(Modifier.width(8.dp))
                    trailing()
                }
            }
        },
    )
}

/** 字段上方的小标题。 */
@Composable
fun FieldLabel(text: String, modifier: Modifier = Modifier, info: String? = null) {
    Row(modifier.padding(start = 4.dp, bottom = 6.dp, top = 2.dp), verticalAlignment = Alignment.CenterVertically) {
        LText(text, style = Limon.type.sub, color = Limon.colors.text2)
        if (info != null) InfoTip(info, Modifier.padding(start = 2.dp))
    }
}

/** 开关。 */
@Composable
fun LSwitch(checked: Boolean, onChange: (Boolean) -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true) {
    val c = Limon.colors
    val track by animateColorAsState(if (checked) (if (c.dark) c.primary else c.accent) else c.bg3, label = "track")
    val x by animateDpAsState(if (checked) 20.dp else 2.dp, label = "thumb")
    Box(
        modifier
            .alpha(if (enabled) 1f else 0.45f)
            .size(width = 46.dp, height = 28.dp)
            .clip(CircleShape)
            .background(track)
            .clickable(enabled = enabled, role = Role.Switch) { onChange(!checked) },
    ) {
        Box(
            Modifier
                .offset(x = x, y = 2.dp)
                .size(24.dp)
                .clip(CircleShape)
                .background(if (checked && c.dark) c.onPrimary else Color.White),
        )
    }
}

/** 勾选框（多选列表用）。 */
@Composable
fun CheckMark(checked: Boolean, modifier: Modifier = Modifier) {
    val c = Limon.colors
    Box(
        modifier
            .size(22.dp)
            .clip(CircleShape)
            .then(if (checked) Modifier.background(if (c.dark) c.primary else c.accent) else Modifier.border(1.5.dp, c.text2.copy(alpha = 0.6f), CircleShape)),
        contentAlignment = Alignment.Center,
    ) {
        if (checked) LIcon(Lucide.Check, tint = if (c.dark) c.onPrimary else Color.White, size = 15.dp)
    }
}

/** 分段控件。 */
@Composable
fun Segmented(options: List<String>, selected: Int, onSelect: (Int) -> Unit, modifier: Modifier = Modifier) {
    val c = Limon.colors
    Row(
        modifier
            .clip(RadiusControl)
            .background(c.bg3)
            .padding(3.dp),
    ) {
        options.forEachIndexed { i, s ->
            val on = i == selected
            Box(
                Modifier
                    .weight(1f)
                    .height(34.dp)
                    .clip(RoundedCornerShape(8.dp))
                    .background(if (on) (if (c.dark) Color(0xFF3A3F45) else c.bg) else Color.Transparent)
                    .clickable(role = Role.Tab) { onSelect(i) },
                contentAlignment = Alignment.Center,
            ) {
                LText(s, style = if (on) Limon.type.sub.copy(fontWeight = androidx.compose.ui.text.font.FontWeight.SemiBold) else Limon.type.sub, color = if (on) c.text else c.text2, maxLines = 1)
            }
        }
    }
}

@Composable
fun StatusDot(color: Color, modifier: Modifier = Modifier, size: Dp = 8.dp) {
    Box(modifier.size(size).clip(CircleShape).background(color))
}

/** 转圈。 */
@Composable
fun Spinner(size: Dp = 20.dp, color: Color = Limon.colors.text2) {
    val t = rememberInfiniteTransition(label = "spin")
    val a by t.animateFloat(0f, 360f, infiniteRepeatable(tween(900, easing = LinearEasing), RepeatMode.Restart), label = "a")
    LIcon(Lucide.LoaderCircle, Modifier.rotate(a), tint = color, size = size)
}

/** (i) 图标：点开显示说明。 */
@Composable
fun InfoTip(text: String, modifier: Modifier = Modifier) {
    var open by remember { mutableStateOf(false) }
    Box(modifier) {
        IconBtn(Lucide.Info, "说明", { open = true }, size = 28.dp, iconSize = 16.dp, tint = Limon.colors.text2)
        if (open) {
            Popup(alignment = Alignment.TopStart, offset = androidx.compose.ui.unit.IntOffset(0, 80), onDismissRequest = { open = false }, properties = PopupProperties(focusable = true)) {
                Box(
                    Modifier
                        .padding(horizontal = 16.dp)
                        .widthIn(max = 300.dp)
                        .clip(RadiusCard)
                        .background(Limon.colors.bg3)
                        .padding(12.dp),
                ) { LText(text, style = Limon.type.sub, color = Limon.colors.text) }
            }
        }
    }
}

/** 小标签（「看图」「画图」「离线」等）。 */
@Composable
fun Tag(text: String, modifier: Modifier = Modifier, color: Color = Limon.colors.text2) {
    LText(
        text,
        modifier
            .clip(RoundedCornerShape(5.dp))
            .background(color.copy(alpha = 0.14f))
            .padding(horizontal = 6.dp, vertical = 1.dp),
        style = Limon.type.small,
        color = color,
        maxLines = 1,
    )
}

/** 圆角胶囊按钮（输入区下方一行：模型、MCP、档位）。 */
@Composable
fun Chip(modifier: Modifier = Modifier, onClick: () -> Unit, content: @Composable RowScope.() -> Unit) {
    Row(
        modifier
            .height(32.dp)
            .clip(RoundedCornerShape(16.dp))
            .background(Limon.colors.bg2)
            .tap(onClick = onClick)
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
        content = content,
    )
}
