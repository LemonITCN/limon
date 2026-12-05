// 颜色、字号、圆角：docs/ui.md 1。界面只从这里取颜色。

export class Colors {
  dark: boolean = false;
  /** 强调色：深色上用主色黄，浅色上用深一点的黄（主色在白底上看不清） */
  accent: string = '#C9A800';
  /** 主色黄（按钮底色等大色块用） */
  brand: string = '#FFE73C';
  /** 主色上的文字 */
  onBrand: string = '#1F2328';
  green: string = '#5AD94C';
  danger: string = '#E5484D';
  warning: string = '#F5A524';
  bg: string = '#FFFFFF';
  bg2: string = '#F5F6F7';
  separator: string = '#E6E8EB';
  text: string = '#1F2328';
  text2: string = '#6B7280';
  text3: string = '#9CA3AF';
  pressed: string = '#EDEEF0';
  scrim: string = '#66000000';
  shadow: string = '#1F000000';
  /** 选中行底色 */
  selected: string = '#FFF6C2';
}

function lightColors(): Colors {
  return new Colors();
}

function darkColors(): Colors {
  const c = new Colors();
  c.dark = true;
  c.accent = '#FFE73C';
  c.bg = '#141618';
  c.bg2 = '#1C1F22';
  c.separator = '#2A2E33';
  c.text = '#EDEEF0';
  c.text2 = '#9BA1A8';
  c.text3 = '#6B7178';
  c.pressed = '#24282C';
  c.scrim = '#99000000';
  c.shadow = '#66000000';
  c.selected = '#2E2C1A';
  return c;
}

const LIGHT: Colors = lightColors();
const DARK: Colors = darkColors();

/** 当前外观。系统深浅色变化、设置里改外观时更新，读 theme.c 的界面自动重画。 */
@ObservedV2
export class ThemeState {
  /** 系统是否深色 */
  @Trace systemDark: boolean = false;
  /** system / light / dark */
  @Trace mode: string = 'system';

  /** 深浅色变化时通知（会话页把主题同步给渲染器） */
  listener: (() => void) | null = null;
  /** 深浅色变化时更新状态栏（EntryAbility 设置） */
  barListener: (() => void) | null = null;

  @Monitor('systemDark', 'mode')
  onLookChanged(monitor: IMonitor): void {
    if (this.listener !== null) {
      this.listener();
    }
    if (this.barListener !== null) {
      this.barListener();
    }
  }

  get dark(): boolean {
    if (this.mode === 'light') {
      return false;
    }
    if (this.mode === 'dark') {
      return true;
    }
    return this.systemDark;
  }

  get c(): Colors {
    return this.dark ? DARK : LIGHT;
  }
}

export const theme: ThemeState = new ThemeState();

/** 字号（fp）：正文 15、标题 17、小字 12。 */
export class Type {
  static readonly largeTitle: number = 28;
  static readonly title: number = 17;
  static readonly body: number = 15;
  static readonly sub: number = 13;
  static readonly small: number = 12;
}

/** 圆角与间距（vp）。 */
export class Metrics {
  static readonly cardRadius: number = 12;
  static readonly controlRadius: number = 10;
  static readonly bubbleRadius: number = 16;
  static readonly margin: number = 16;
  static readonly rowHeight: number = 52;
  static readonly sidebarWidth: number = 280;
  static readonly topBar: number = 52;
}

/** 屏幕密度（1vp 等于几 px），图标路径按 px 换算要用。 */
export class Density {
  static value: number = 2;
}
