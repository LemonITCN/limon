import { theme, Density } from '../theme/Theme';

/**
 * Lucide 线条图标（theme/Lucide.ets 的 24×24 路径）。Shape 的视口按 px 换算：路径坐标是 px，
 * 视口取 24/密度 才能铺满整个图标；线宽同样按视口缩放，也要除以密度。
 */
@ComponentV2
export struct Icon {
  @Param @Require d: string;
  @Param iconSize: number = 22;
  @Param color: ResourceColor | undefined = undefined;
  @Param weight: number = 1.8;

  private unit(px: number): number {
    return px / Density.value;
  }

  build() {
    Shape() {
      Path().commands(this.d).width(this.iconSize).height(this.iconSize)
    }
    .viewPort({ x: 0, y: 0, width: this.unit(24), height: this.unit(24) })
    .width(this.iconSize)
    .height(this.iconSize)
    .fill(Color.Transparent)
    .stroke(this.color ?? theme.c.text)
    .strokeWidth(this.unit(this.weight))
    .strokeLineCap(LineCapStyle.Round)
    .strokeLineJoin(LineJoinStyle.Round)
  }
}

/** 圆形图标按钮（顶栏、输入区）。 */
@ComponentV2
export struct IconButton {
  @Param @Require d: string;
  @Param iconSize: number = 22;
  @Param btnSize: number = 40;
  @Param color: ResourceColor | undefined = undefined;
  @Param bg: ResourceColor = Color.Transparent;
  @Param active: boolean = true;
  @Event onTap: () => void = () => {};

  build() {
    Stack() {
      Icon({ d: this.d, iconSize: this.iconSize, color: this.color ?? theme.c.text })
    }
    .width(this.btnSize)
    .height(this.btnSize)
    .borderRadius(this.btnSize / 2)
    .backgroundColor(this.bg)
    .opacity(this.active ? 1 : 0.35)
    .stateStyles({ pressed: { .backgroundColor(theme.c.pressed) } })
    .onClick(() => {
      if (this.active) {
        this.onTap();
      }
    })
  }
}

/** 智能体的小图标：主题色圆角方块 + 白色线条图标。 */
@ComponentV2
export struct AgentBadge {
  @Param @Require d: string;
  @Param @Require tint: string;
  @Param badgeSize: number = 20;

  build() {
    Stack() {
      Icon({ d: this.d, iconSize: this.badgeSize * 0.62, color: Color.White, weight: 2 })
    }
    .width(this.badgeSize)
    .height(this.badgeSize)
    .borderRadius(this.badgeSize * 0.28)
    .backgroundColor(this.tint)
  }
}

/** 吉祥物柠檬宝宝（透明底 PNG，深浅色背景都直接放）。32 及以下用小图，免得列表里解码大图。 */
@ComponentV2
export struct Mascot {
  @Param mascotSize: number = 24;

  build() {
    Image(this.mascotSize <= 32 ? $r('app.media.mascot_small') : $r('app.media.mascot'))
      .width(this.mascotSize)
      .height(this.mascotSize)
      .objectFit(ImageFit.Contain)
      .interpolation(ImageInterpolation.High)
      .draggable(false)
      .accessibilityText('Limon')
  }
}
