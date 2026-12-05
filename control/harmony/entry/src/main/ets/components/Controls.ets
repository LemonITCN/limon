import { theme, Type, Metrics } from '../theme/Theme';
import { Lucide } from '../theme/Lucide';
import { Icon, IconButton, Mascot } from './Icon';

@Builder
export function emptyBuilder() {
}

/** 页面顶栏：左侧返回或菜单、标题、右侧按钮。 */
@ComponentV2
export struct TopBar {
  @Param @Require title: string;
  @Param showBack: boolean = false;
  /** 返回位置换成别的图标（如宽屏的侧边栏按钮），空串表示没有 */
  @Param leadingIcon: string = '';
  @Param subtitle: string = '';
  /** 标题前的智能体小图标 */
  @Param badgeD: string = '';
  @Param badgeColor: string = '';
  @BuilderParam actions: () => void = emptyBuilder;
  @Event onBack: () => void = () => {};
  @Event onLeading: () => void = () => {};
  @Event onTitle: (() => void) | undefined = undefined;

  build() {
    Row({ space: 4 }) {
      if (this.showBack) {
        IconButton({ d: Lucide.chevronLeft, onTap: () => this.onBack() })
      } else if (this.leadingIcon.length > 0) {
        IconButton({ d: this.leadingIcon, onTap: () => this.onLeading() })
      }
      if (this.badgeD.length > 0) {
        Stack() {
          Icon({ d: this.badgeD, iconSize: 13, color: Color.White, weight: 2 })
        }
        .width(22).height(22).borderRadius(6).backgroundColor(this.badgeColor)
        .margin({ left: this.showBack || this.leadingIcon.length > 0 ? 0 : 12, right: 6 })
      }
      Column() {
        Text(this.title)
          .fontSize(Type.title)
          .fontWeight(FontWeight.Medium)
          .fontColor(theme.c.text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.subtitle.length > 0) {
          Text(this.subtitle).fontSize(Type.small).fontColor(theme.c.text2).maxLines(1)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .padding({ left: this.showBack || this.leadingIcon.length > 0 ? 0 : 12 })
      .onClick(() => {
        if (this.onTitle !== undefined) {
          this.onTitle();
        }
      })
      Row({ space: 2 }) {
        this.actions()
      }
    }
    .width('100%')
    .height(Metrics.topBar)
    .padding({ left: 4, right: 6 })
    .backgroundColor(theme.c.bg)
    .border({ width: { bottom: 0.5 }, color: theme.c.separator })
  }
}

export enum ButtonKind {
  PRIMARY,
  SECONDARY,
  DANGER,
  PLAIN
}

/** 按钮（主操作主色黄底、次要次级背景、危险红字）。 */
@ComponentV2
export struct Btn {
  @Param @Require label: string;
  @Param kind: ButtonKind = ButtonKind.PRIMARY;
  @Param full: boolean = true;
  @Param loading: boolean = false;
  @Param active: boolean = true;
  @Param small: boolean = false;
  @Param icon: string = '';
  @Event onTap: () => void = () => {};

  fg(): ResourceColor {
    switch (this.kind) {
      case ButtonKind.PRIMARY: return theme.c.onBrand;
      case ButtonKind.DANGER: return theme.c.danger;
      case ButtonKind.PLAIN: return theme.c.accent;
      default: return theme.c.text;
    }
  }

  bg(): ResourceColor {
    switch (this.kind) {
      case ButtonKind.PRIMARY: return theme.c.brand;
      case ButtonKind.PLAIN: return Color.Transparent;
      default: return theme.c.bg2;
    }
  }

  build() {
    Row({ space: 6 }) {
      if (this.loading) {
        LoadingProgress().width(20).height(20).color(this.fg())
      } else {
        if (this.icon.length > 0) {
          Icon({ d: this.icon, iconSize: this.small ? 16 : 18, color: this.fg() })
        }
        Text(this.label)
          .fontSize(this.small ? Type.sub : Type.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.fg())
          .maxLines(1)
      }
    }
    .justifyContent(FlexAlign.Center)
    .height(this.small ? 34 : 46)
    .padding({ left: this.small ? 12 : 18, right: this.small ? 12 : 18 })
    .width(this.full ? '100%' : 'auto')
    .borderRadius(Metrics.controlRadius)
    .backgroundColor(this.bg())
    .opacity(this.active ? 1 : 0.4)
    .stateStyles({ pressed: { .opacity(0.75) } })
    .onClick(() => {
      if (this.active && !this.loading) {
        this.onTap();
      }
    })
  }
}

/** 单行输入框。 */
@ComponentV2
export struct Field {
  @Param text: string = '';
  @Param placeholder: string = '';
  @Param secure: boolean = false;
  @Param mono: boolean = false;
  @Param numeric: boolean = false;
  @Param maxLength: number = 1024;
  @Param autoFocus: boolean = false;
  @Event onChange: (v: string) => void = (v: string) => {};
  @Event onSubmit: () => void = () => {};

  build() {
    TextInput({ text: this.text, placeholder: this.placeholder })
      .type(this.secure ? InputType.Password : (this.numeric ? InputType.Number : InputType.Normal))
      .fontSize(Type.body)
      .fontColor(theme.c.text)
      .fontFamily(this.mono ? 'monospace' : 'HarmonyOS Sans')
      .placeholderColor(theme.c.text3)
      .backgroundColor(theme.c.bg2)
      .caretColor(theme.c.accent)
      .borderRadius(Metrics.controlRadius)
      .border({ width: 0.5, color: theme.c.separator })
      .maxLength(this.maxLength)
      .height(46)
      .width('100%')
      .defaultFocus(this.autoFocus)
      .showPasswordIcon(this.secure)
      .onChange((v: string) => this.onChange(v))
      .onSubmit(() => this.onSubmit())
  }
}

/** 多行输入框。 */
@ComponentV2
export struct Area {
  @Param text: string = '';
  @Param placeholder: string = '';
  @Param mono: boolean = false;
  @Param minHeight: number = 96;
  @Event onChange: (v: string) => void = (v: string) => {};

  build() {
    TextArea({ text: this.text, placeholder: this.placeholder })
      .fontSize(Type.body)
      .fontColor(theme.c.text)
      .fontFamily(this.mono ? 'monospace' : 'HarmonyOS Sans')
      .placeholderColor(theme.c.text3)
      .backgroundColor(theme.c.bg2)
      .caretColor(theme.c.accent)
      .borderRadius(Metrics.controlRadius)
      .border({ width: 0.5, color: theme.c.separator })
      .constraintSize({ minHeight: this.minHeight })
      .width('100%')
      .onChange((v: string) => this.onChange(v))
  }
}

/** 表单的小标题。 */
@ComponentV2
export struct Label {
  @Param @Require text: string;

  build() {
    Text(this.text)
      .fontSize(Type.sub)
      .fontColor(theme.c.text2)
      .width('100%')
      .padding({ top: 4, bottom: 2 })
  }
}

/** 分组标题（卡片上方）。 */
@ComponentV2
export struct SectionHeader {
  @Param @Require text: string;
  @BuilderParam trailing: () => void = emptyBuilder;

  build() {
    Row() {
      Text(this.text).fontSize(Type.sub).fontColor(theme.c.text2).layoutWeight(1)
      this.trailing()
    }
    .width('100%')
    .padding({ left: Metrics.margin + 4, right: Metrics.margin, top: 18, bottom: 6 })
  }
}

/** 列表卡片容器。 */
@ComponentV2
export struct Card {
  @BuilderParam content: () => void;

  build() {
    Column() {
      this.content()
    }
    .width('100%')
    .borderRadius(Metrics.cardRadius)
    .backgroundColor(theme.c.bg)
    .border({ width: theme.c.dark ? 0 : 0.5, color: theme.c.separator })
    .clip(true)
  }
}

/** 设置类的一行：左侧图标、标题、右侧值与箭头 / 开关。 */
@ComponentV2
export struct NavRow {
  @Param @Require title: string;
  @Param icon: string = '';
  @Param value: string = '';
  @Param chevron: boolean = true;
  @Param danger: boolean = false;
  @Param divider: boolean = true;
  @Param active: boolean = true;
  @Event onTap: () => void = () => {};

  build() {
    Column() {
      Row({ space: 12 }) {
        if (this.icon.length > 0) {
          Icon({ d: this.icon, iconSize: 20, color: this.danger ? theme.c.danger : theme.c.text2 })
        }
        Text(this.title)
          .fontSize(Type.body)
          .fontColor(this.danger ? theme.c.danger : theme.c.text)
          .layoutWeight(1)
          .maxLines(1)
        if (this.value.length > 0) {
          Text(this.value).fontSize(Type.body).fontColor(theme.c.text2).maxLines(1).constraintSize({ maxWidth: '55%' })
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (this.chevron) {
          Icon({ d: Lucide.chevronRight, iconSize: 16, color: theme.c.text3, weight: 2.2 })
        }
      }
      .width('100%')
      .height(Metrics.rowHeight)
      .padding({ left: Metrics.margin, right: Metrics.margin })
      if (this.divider) {
        Divider().strokeWidth(0.5).color(theme.c.separator).margin({ left: this.icon.length > 0 ? 48 : Metrics.margin })
      }
    }
    .opacity(this.active ? 1 : 0.4)
    .stateStyles({ pressed: { .backgroundColor(theme.c.pressed) }, normal: { .backgroundColor(Color.Transparent) } })
    .onClick(() => {
      if (this.active) {
        this.onTap();
      }
    })
  }
}

@ComponentV2
export struct ToggleRow {
  @Param @Require title: string;
  @Param @Require isOn: boolean;
  @Param icon: string = '';
  @Param subtitle: string = '';
  @Param divider: boolean = true;
  @Param active: boolean = true;
  @Event onToggle: (v: boolean) => void = (v: boolean) => {};

  build() {
    Column() {
      Row({ space: 12 }) {
        if (this.icon.length > 0) {
          Icon({ d: this.icon, iconSize: 20, color: theme.c.text2 })
        }
        Column({ space: 2 }) {
          Text(this.title).fontSize(Type.body).fontColor(theme.c.text).maxLines(1)
          if (this.subtitle.length > 0) {
            Text(this.subtitle).fontSize(Type.small).fontColor(theme.c.text2).maxLines(2)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.isOn })
          .selectedColor(theme.c.green)
          .enabled(this.active)
          .onChange((v: boolean) => {
            if (v !== this.isOn) {
              this.onToggle(v);
            }
          })
      }
      .width('100%')
      .constraintSize({ minHeight: Metrics.rowHeight })
      .padding({ left: Metrics.margin, right: Metrics.margin, top: 6, bottom: 6 })
      if (this.divider) {
        Divider().strokeWidth(0.5).color(theme.c.separator).margin({ left: this.icon.length > 0 ? 48 : Metrics.margin })
      }
    }
    .opacity(this.active ? 1 : 0.4)
  }
}

@ComponentV2
export struct StatusDot {
  @Param @Require color: ResourceColor;
  @Param dotSize: number = 8;

  build() {
    Circle().width(this.dotSize).height(this.dotSize).fill(this.color)
  }
}

/** 角标（未读数）。 */
@ComponentV2
export struct CountBadge {
  @Param @Require count: number;

  build() {
    if (this.count > 0) {
      Text(this.count > 99 ? '99+' : String(this.count))
        .fontSize(10)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
        .textAlign(TextAlign.Center)
        .constraintSize({ minWidth: 16 })
        .height(16)
        .padding({ left: 4, right: 4 })
        .borderRadius(8)
        .backgroundColor(theme.c.danger)
    }
  }
}

/** 空状态：小柠檬宝宝 + 一句话（可再带一行说明）。 */
@ComponentV2
export struct EmptyState {
  @Param @Require title: string;
  @Param message: string = '';

  build() {
    Column({ space: 6 }) {
      Mascot({ mascotSize: 64 }).margin({ bottom: 6 })
      Text(this.title).fontSize(Type.body).fontColor(theme.c.text2).textAlign(TextAlign.Center)
      if (this.message.length > 0) {
        Text(this.message).fontSize(Type.sub).fontColor(theme.c.text3).textAlign(TextAlign.Center)
      }
    }
    .padding({ left: 32, right: 32, top: 48, bottom: 32 })
    .width('100%')
  }
}

/** 分段控件。 */
@ComponentV2
export struct Segmented {
  @Param @Require items: string[];
  @Param @Require selected: number;
  @Event onSelect: (i: number) => void = (i: number) => {};

  build() {
    Row({ space: 2 }) {
      ForEach(this.items, (label: string, i: number) => {
        Text(label)
          .fontSize(Type.sub)
          .fontWeight(i === this.selected ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(i === this.selected ? theme.c.onBrand : theme.c.text)
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .layoutWeight(1)
          .height(30)
          .borderRadius(8)
          .backgroundColor(i === this.selected ? theme.c.brand : Color.Transparent)
          .onClick(() => this.onSelect(i))
      }, (label: string, i: number) => i + ':' + label)
    }
    .padding(2)
    .width('100%')
    .borderRadius(Metrics.controlRadius)
    .backgroundColor(theme.c.bg2)
  }
}

/** (i) 图标：点开弹出说明。 */
@ComponentV2
export struct InfoButton {
  @Param @Require text: string;
  @Local show: boolean = false;

  @Builder
  popup() {
    Text(this.text)
      .fontSize(Type.sub)
      .fontColor(theme.c.text)
      .padding({ left: 14, right: 14, top: 10, bottom: 10 })
      .constraintSize({ maxWidth: 280 })
  }

  build() {
    Icon({ d: Lucide.info, iconSize: 16, color: theme.c.text3, weight: 2 })
      .padding(4)
      .onClick(() => { this.show = !this.show; })
      .bindPopup(this.show, {
        builder: () => { this.popup(); },
        placement: Placement.Bottom,
        popupColor: theme.c.bg,
        radius: 12,
        onStateChange: (e) => {
          if (!e.isVisible) {
            this.show = false;
          }
        }
      })
  }
}

/** 页面内容的白色背景区（宽屏时限宽居中）。 */
@ComponentV2
export struct PageBody {
  @BuilderParam content: () => void;
  @Param maxWidth: number = 720;

  build() {
    Scroll() {
      Column() {
        this.content()
        Blank().height(32)
      }
      .width('100%')
      .constraintSize({ maxWidth: this.maxWidth })
      .padding({ left: Metrics.margin, right: Metrics.margin })
    }
    .width('100%')
    .layoutWeight(1)
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .backgroundColor(theme.c.bg2)
  }
}
