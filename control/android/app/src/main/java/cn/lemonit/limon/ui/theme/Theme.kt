package cn.lemonit.limon.ui.theme

import androidx.compose.foundation.text.selection.LocalTextSelectionColors
import androidx.compose.foundation.text.selection.TextSelectionColors
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

/** 颜色（docs/ui.md 1）。 */
@Immutable
data class LimonColors(
    val dark: Boolean,
    /** 页面背景 */
    val bg: Color,
    /** 次级背景：卡片、分组列表、用户气泡、输入框 */
    val bg2: Color,
    /** 再深一级：按下、分段控件底 */
    val bg3: Color,
    val separator: Color,
    val text: Color,
    val text2: Color,
    /** 主色柠檬黄（按钮底、选中底） */
    val primary: Color,
    /** 主色上的文字 */
    val onPrimary: Color,
    /** 强调色（文字、图标、开关）：深色下就是主色，浅色下用深一点的黄 */
    val accent: Color,
    val green: Color,
    val danger: Color,
    val warning: Color,
    /** 遮罩 */
    val scrim: Color,
)

val LightColors = LimonColors(
    dark = false,
    bg = Color(0xFFFFFFFF),
    bg2 = Color(0xFFF5F6F7),
    bg3 = Color(0xFFE9EBED),
    separator = Color(0xFFE6E8EB),
    text = Color(0xFF1F2328),
    text2 = Color(0xFF6B7280),
    primary = Color(0xFFFFE73C),
    onPrimary = Color(0xFF1F2328),
    accent = Color(0xFFC9A800),
    green = Color(0xFF5AD94C),
    danger = Color(0xFFE5484D),
    warning = Color(0xFFF5A524),
    scrim = Color(0x66000000),
)

val DarkColors = LimonColors(
    dark = true,
    bg = Color(0xFF141618),
    bg2 = Color(0xFF1C1F22),
    bg3 = Color(0xFF262A2E),
    separator = Color(0xFF2A2E33),
    text = Color(0xFFEDEEF0),
    text2 = Color(0xFF9BA1A8),
    primary = Color(0xFFFFE73C),
    onPrimary = Color(0xFF1F2328),
    accent = Color(0xFFFFE73C),
    green = Color(0xFF5AD94C),
    danger = Color(0xFFE5484D),
    warning = Color(0xFFF5A524),
    scrim = Color(0x99000000),
)

/** 字号：正文 15，标题 17，小字 12。 */
@Immutable
data class LimonType(
    val largeTitle: TextStyle = TextStyle(fontSize = 26.sp, lineHeight = 32.sp, fontWeight = FontWeight.SemiBold),
    val title: TextStyle = TextStyle(fontSize = 17.sp, lineHeight = 24.sp, fontWeight = FontWeight.SemiBold),
    val body: TextStyle = TextStyle(fontSize = 15.sp, lineHeight = 22.sp),
    val bodyStrong: TextStyle = TextStyle(fontSize = 15.sp, lineHeight = 22.sp, fontWeight = FontWeight.Medium),
    val sub: TextStyle = TextStyle(fontSize = 13.sp, lineHeight = 18.sp),
    val small: TextStyle = TextStyle(fontSize = 12.sp, lineHeight = 16.sp),
    val mono: TextStyle = TextStyle(fontSize = 14.sp, lineHeight = 20.sp, fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace),
)

val LocalColors = staticCompositionLocalOf { LightColors }
val LocalType = staticCompositionLocalOf { LimonType() }

object Limon {
    val colors: LimonColors @Composable get() = LocalColors.current
    val type: LimonType @Composable get() = LocalType.current
}

@Composable
fun LimonTheme(dark: Boolean, content: @Composable () -> Unit) {
    val c = if (dark) DarkColors else LightColors
    val scheme = if (dark) {
        darkColorScheme(primary = c.accent, onPrimary = c.onPrimary, background = c.bg, surface = c.bg, onSurface = c.text, onBackground = c.text, surfaceContainerHighest = c.bg2)
    } else {
        lightColorScheme(primary = c.accent, onPrimary = c.onPrimary, background = c.bg, surface = c.bg, onSurface = c.text, onBackground = c.text, surfaceContainerHighest = c.bg2)
    }
    MaterialTheme(colorScheme = scheme) {
        CompositionLocalProvider(
            LocalColors provides c,
            LocalType provides LimonType(),
            LocalTextSelectionColors provides TextSelectionColors(handleColor = c.accent, backgroundColor = c.accent.copy(alpha = 0.3f)),
        ) { content() }
    }
}
