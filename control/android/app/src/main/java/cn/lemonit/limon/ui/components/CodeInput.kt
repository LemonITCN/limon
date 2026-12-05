package cn.lemonit.limon.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.lemonit.limon.ui.theme.Limon

/** 只保留数字，最多 [len] 位（粘贴整串时用）。 */
fun digitsOnly(s: String, len: Int = 6): String = s.filter { it.isDigit() }.take(len)

/**
 * 6 位验证码输入：自动聚焦，粘贴整串自动提交（满 6 位即回调 [onComplete]）。
 */
@Composable
fun CodeInput(value: String, onChange: (String) -> Unit, onComplete: (String) -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true, autoFocus: Boolean = true) {
    val fr = remember { FocusRequester() }
    val c = Limon.colors
    BasicTextField(
        value = value,
        onValueChange = { raw ->
            val d = digitsOnly(raw)
            onChange(d)
            if (d.length == 6 && d != value) onComplete(d)
        },
        enabled = enabled,
        modifier = modifier.focusRequester(fr),
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword),
        singleLine = true,
        cursorBrush = SolidColor(Color.Transparent),
        textStyle = Limon.type.body.copy(color = Color.Transparent),
        decorationBox = { inner ->
            Box {
                Box(Modifier.size(1.dp)) { inner() }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (i in 0 until 6) {
                        val ch = value.getOrNull(i)?.toString() ?: ""
                        val active = i == value.length && enabled
                        Box(
                            Modifier
                                .size(width = 44.dp, height = 52.dp)
                                .clip(RadiusControl)
                                .background(c.bg2)
                                .then(if (active) Modifier.border(1.5.dp, c.accent, RadiusControl) else Modifier),
                            contentAlignment = Alignment.Center,
                        ) {
                            LText(ch, style = Limon.type.title.copy(fontSize = 22.sp), align = TextAlign.Center)
                        }
                    }
                }
            }
        },
    )
    LaunchedEffect(autoFocus) { if (autoFocus) runCatching { fr.requestFocus() } }
}
