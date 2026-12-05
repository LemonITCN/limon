package cn.lemonit.limon.ui.components

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.Dp
import cn.lemonit.limon.R
import cn.lemonit.limon.ui.theme.Limon

/**
 * 柠檬宝宝（默认智能体 Limon 的形象，透明底）。浅色界面用带细描边的一版，白底上轮廓清楚。
 * 图形由 control/android/scripts/gen_mascot.py 从 assets/brand/limon-mascot.svg 生成。
 */
@Composable
fun LimonMascot(size: Dp, modifier: Modifier = Modifier, contentDescription: String? = null) {
    val res = if (Limon.colors.dark) R.drawable.limon_mascot else R.drawable.limon_mascot_light
    Image(painterResource(res), contentDescription, modifier.size(size))
}
