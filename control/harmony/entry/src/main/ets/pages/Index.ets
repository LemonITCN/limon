import { app } from '../model/AppModel';
import { theme, Type } from '../theme/Theme';
import { Lucide } from '../theme/Lucide';
import { Icon, Mascot } from '../components/Icon';
import { PromptHost } from '../components/Dialogs';
import { LoginView } from '../views/auth/LoginView';
import { UnlockView, ChangePasswordView } from '../views/auth/UnlockView';
import { MainView } from '../views/main/MainView';
import { ImageViewer, viewer } from '../views/session/ImageViewer';
import { BrowserLayer } from '../browser/BrowserView';
import { browser } from '../browser/BrowserModel';

/** 应用根：登录 / 改密码 / 主界面切换，解锁遮罩、看图、输入对话框、提示条。 */
@Entry
@ComponentV2
struct Index {
  build() {
    Stack({ alignContent: Alignment.Top }) {
      if (app.phase === 'login') {
        LoginView()
      } else if (app.phase === 'changePassword') {
        ChangePasswordView()
      } else if (app.phase === 'main') {
        MainView()
        BrowserLayer()
      } else {
        // 启动时读本机登录状态的片刻：居中放柠檬宝宝，接住系统启动页
        Column() {
          Mascot({ mascotSize: 88 })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor(theme.c.bg)
      }
      if (viewer.current !== null) {
        ImageViewer()
      }
      if (app.locked && app.phase === 'main') {
        UnlockView()
      }
      PromptHost()
      this.toast()
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg)
  }

  @Builder
  toast() {
    Column() {
      if (app.toast !== null) {
        Row({ space: 8 }) {
          Icon({
            d: app.toast.error ? Lucide.circleAlert : Lucide.circleCheck,
            iconSize: 18,
            color: app.toast.error ? theme.c.danger : theme.c.green
          })
          Text(app.toast.text).fontSize(Type.body).fontColor(theme.c.text).maxLines(3).flexShrink(1)
        }
        .padding({ left: 14, right: 16, top: 10, bottom: 10 })
        .borderRadius(22)
        .backgroundColor(theme.c.bg)
        .shadow({ radius: 16, color: theme.c.shadow, offsetY: 4 })
        .constraintSize({ maxWidth: '90%' })
        .transition(TransitionEffect.translate({ y: -50 }).combine(TransitionEffect.OPACITY).animation({ duration: 250 }))
        .onClick(() => { app.toast = null; })
      }
    }
    .width('100%')
    .padding({ top: 12 })
    .alignItems(HorizontalAlign.Center)
    .hitTestBehavior(HitTestMode.Transparent)
  }

  onBackPress(): boolean | void {
    if (app.phase !== 'main' || app.locked) {
      return false;
    }
    if (viewer.current !== null) {
      viewer.current = null;
      return true;
    }
    if (browser.open) {
      browser.backOrClose();
      return true;
    }
    if (app.sidebarOverlay) {
      app.sidebarOverlay = false;
      return true;
    }
    return app.pop();
  }
}
