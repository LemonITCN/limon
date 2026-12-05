package cn.lemonit.limon.ui.icons

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.unit.dp

/** 图标的一笔：路径数据，[filled] 为真时同时填充。 */
class P(val d: String, val filled: Boolean = false)

/** 把 [Lucide] 的路径组装成 24×24 的矢量图标（线宽 1.8，比 Lucide 默认的 2 略细）。 */
object GlyphBuilder {
    const val STROKE = 1.8f

    fun build(name: String, vararg paths: P): ImageVector {
        val b = ImageVector.Builder(name, 24.dp, 24.dp, 24f, 24f)
        paths.forEach { p ->
            b.addPath(
                pathData = addPathNodes(p.d),
                fill = if (p.filled) SolidColor(Color.Black) else null,
                stroke = SolidColor(Color.Black),
                strokeLineWidth = STROKE,
                strokeLineCap = StrokeCap.Round,
                strokeLineJoin = StrokeJoin.Round,
            )
        }
        return b.build()
    }
}
