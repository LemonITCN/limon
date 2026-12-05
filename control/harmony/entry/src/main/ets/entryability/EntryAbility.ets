import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { display, window, KeyboardAvoidMode } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { app } from '../model/AppModel';
import { theme, Density } from '../theme/Theme';
import { dialogs } from '../components/Dialogs';

const TAG = 'Limon';

export default class EntryAbility extends UIAbility {
  /** 第一次进前台由 init 处理，不重复刷新 */
  private started: boolean = false;
  private pendingSession: string = '';

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    try {
      Density.value = display.getDefaultDisplaySync().densityPixels;
    } catch (e) {
      Density.value = 2;
    }
    theme.systemDark = this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    this.pendingSession = sessionFromWant(want);
    app.init(this.context).then(() => {
      if (this.pendingSession.length > 0) {
        app.openFromNotification(this.pendingSession);
        this.pendingSession = '';
      }
    });
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    const sid = sessionFromWant(want);
    if (sid.length > 0) {
      app.openFromNotification(sid);
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(0x4c4d, TAG, 'loadContent failed %{public}d', err.code);
        return;
      }
      try {
        const win = windowStage.getMainWindowSync();
        dialogs.ui = win.getUIContext();
        // 键盘弹出时页面缩高，输入区贴着键盘
        win.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
      } catch (e) {
        hilog.warn(0x4c4d, TAG, 'window setup failed');
      }
    });
    windowStage.getMainWindow().then((win: window.Window) => {
      const ui = win.getUIContext();
      const rect = win.getWindowProperties().windowRect;
      app.setWindowSize(ui.px2vp(rect.width), ui.px2vp(rect.height));
      win.on('windowSizeChange', (size: window.Size) => {
        app.setWindowSize(ui.px2vp(size.width), ui.px2vp(size.height));
      });
      applyBars(win);
      theme.barListener = () => applyBars(win);
    });
  }

  onConfigurationUpdate(config: Configuration): void {
    theme.systemDark = config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  onForeground(): void {
    if (!this.started) {
      this.started = true;
      return;
    }
    app.onForeground();
  }

  onBackground(): void {
    app.onBackground();
  }
}

/** 状态栏、导航条跟随深浅色。 */
function applyBars(win: window.Window): void {
  const c = theme.c;
  win.setWindowSystemBarProperties({
    statusBarColor: c.bg,
    statusBarContentColor: c.dark ? '#FFFFFF' : '#000000',
    navigationBarColor: c.bg,
    navigationBarContentColor: c.dark ? '#FFFFFF' : '#000000'
  }).catch(() => {
    hilog.warn(0x4c4d, TAG, 'set system bar failed');
  });
}

function sessionFromWant(want: Want): string {
  const v = want.parameters?.['limon.sessionId'];
  return typeof v === 'string' ? v : '';
}
