import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { theme, Type, Metrics } from '../theme/Theme';
import { Lucide } from '../theme/Lucide';
import { Icon, IconButton } from '../components/Icon';
import { Btn, ButtonKind } from '../components/Controls';
import { browser, BrowserTab, MAX_TABS } from './BrowserModel';

/** 一个标签页的 Web 组件。 */
@ComponentV2
struct BrowserTabWeb {
  @Param @Require tab: BrowserTab;
  @Param active: boolean = false;

  private scripts(): ScriptItem[] {
    if (browser.agentScript.length === 0) {
      return [];
    }
    const s: ScriptItem = { script: browser.agentScript, scriptRules: ['*'] };
    return [s];
  }

  private syncNav(): void {
    const t = this.tab;
    try {
      t.canBack = t.controller.accessBackward();
      t.canForward = t.controller.accessForward();
      const title = t.controller.getTitle();
      if (title.length > 0) {
        t.title = title;
      }
    } catch (e) {
      // 控制器还没绑好
    }
  }

  build() {
    Web({ src: this.tab.initialUrl, controller: this.tab.controller })
      .width('100%')
      .height('100%')
      .backgroundColor(Color.White)
      .javaScriptAccess(true)
      .domStorageAccess(true)
      .databaseAccess(true)
      .fileAccess(false)
      .geolocationAccess(false)
      .zoomAccess(true)
      .multiWindowAccess(true)
      .javaScriptOnDocumentStart(this.scripts())
      .javaScriptProxy({
        object: browser.bridge,
        name: 'LimonBridge',
        methodList: ['result'],
        controller: this.tab.controller
      })
      .onControllerAttached(() => {
        const t = this.tab;
        t.attached = true;
        const h = t.popup;
        if (h !== null) {
          t.popup = null;
          h.setWebController(t.controller);
        }
      })
      .onPageBegin((e) => {
        this.tab.loading = true;
        this.tab.lastError = '';
        if (e !== undefined) {
          this.tab.url = e.url;
        }
      })
      .onPageEnd((e) => {
        if (e !== undefined) {
          this.tab.url = e.url;
        }
        this.tab.loading = false;
        this.tab.endSeq++;
        this.syncNav();
        try {
          webview.WebCookieManager.saveCookieAsync();
        } catch (err) {
          // 忽略
        }
      })
      .onProgressChange((e) => {
        if (e !== undefined) {
          this.tab.progress = e.newProgress;
        }
      })
      .onTitleReceive((e) => {
        if (e !== undefined) {
          this.tab.title = e.title;
        }
      })
      .onErrorReceive((e) => {
        if (e !== undefined && e.request.isMainFrame()) {
          this.tab.lastError = e.error.getErrorInfo();
        }
      })
      .onLoadIntercept((e) => {
        if (e === undefined) {
          return false;
        }
        return browser.onNavigate(this.tab, e.data.getRequestUrl(), e.data.isMainFrame());
      })
      .onWindowNew((e) => {
        browser.onWindowNew(e.handler, e.targetUrl);
      })
      .onWindowExit(() => {
        browser.closeTab(browser.tabs.indexOf(this.tab));
      })
      .onAlert((e) => {
        if (e === undefined) {
          return false;
        }
        return browser.onJsDialog('alert', e.message, '', e.result);
      })
      .onConfirm((e) => {
        if (e === undefined) {
          return false;
        }
        return browser.onJsDialog('confirm', e.message, '', e.result);
      })
      .onPrompt((e) => {
        if (e === undefined) {
          return false;
        }
        return browser.onJsDialog('prompt', e.message, e.value, e.result);
      })
      .onShowFileSelector((e) => {
        if (e !== undefined && browser.onFileSelector()) {
          e.result.handleFileList([]);
          return true;
        }
        return false;
      })
      .onDownloadStart((e) => {
        if (e !== undefined) {
          browser.onDownload(e.url);
        }
      })
      .visibility(this.active ? Visibility.Visible : Visibility.Hidden)
  }
}

/**
 * 内置浏览器层：登录后一直挂在根页面上（不打开时压在主界面下面，标签页照常加载、执行 AI 操作），
 * 打开时盖住主界面成为全屏浏览器页。
 */
@ComponentV2
export struct BrowserLayer {
  @Local addr: string = '';
  @Local editing: boolean = false;
  @Local tabSheet: boolean = false;
  @Local promptText: string = '';

  aboutToAppear(): void {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    browser.init(ctx);
  }

  @Builder
  header() {
    Row({ space: 4 }) {
      IconButton({ d: Lucide.chevronDown, onTap: () => { browser.open = false; } })
      TextInput({ text: this.editing ? this.addr : (browser.currentTab()?.url ?? ''), placeholder: '输入网址' })
        .layoutWeight(1)
        .height(36)
        .fontSize(Type.sub)
        .fontColor(theme.c.text)
        .placeholderColor(theme.c.text3)
        .backgroundColor(theme.c.bg2)
        .borderRadius(18)
        .enterKeyType(EnterKeyType.Go)
        .type(InputType.URL)
        .selectAll(true)
        .onEditChange((v: boolean) => {
          if (v && !this.editing) {
            this.addr = browser.currentTab()?.url ?? '';
          }
          this.editing = v;
        })
        .onChange((v: string) => { this.addr = v; })
        .onSubmit(() => {
          browser.userOpen(this.addr);
          this.editing = false;
        })
      Stack() {
        Text(String(browser.tabs.length))
          .fontSize(Type.small)
          .fontWeight(FontWeight.Medium)
          .fontColor(theme.c.text)
      }
      .width(24).height(24)
      .borderRadius(6)
      .border({ width: 1.6, color: theme.c.text })
      .margin({ left: 8, right: 8 })
      .onClick(() => { this.tabSheet = true; })
    }
    .width('100%')
    .height(Metrics.topBar)
    .padding({ left: 4, right: 6 })
    .backgroundColor(theme.c.bg)
  }

  @Builder
  progressLine() {
    if (browser.currentTab()?.loading === true) {
      Progress({ value: browser.currentTab()?.progress ?? 0, total: 100, type: ProgressType.Linear })
        .width('100%')
        .height(2)
        .color(theme.c.accent)
        .backgroundColor(Color.Transparent)
    } else {
      Divider().strokeWidth(0.5).color(theme.c.separator)
    }
  }

  @Builder
  bar(text: string, icon: string) {
    Row({ space: 8 }) {
      Icon({ d: icon, iconSize: 16, color: theme.c.text2 })
      Text(text).fontSize(Type.sub).fontColor(theme.c.text).layoutWeight(1).maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
  }

  @Builder
  authBar() {
    Column({ space: 8 }) {
      this.bar('Limon 想访问 ' + (browser.auth?.site ?? ''), Lucide.globe)
      Row({ space: 6 }) {
        Btn({ label: '仅这次', kind: ButtonKind.SECONDARY, small: true, full: false, onTap: () => { browser.answerAuth('once'); } })
        Btn({ label: '本会话', kind: ButtonKind.SECONDARY, small: true, full: false, onTap: () => { browser.answerAuth('session'); } })
        Btn({ label: '一直允许', kind: ButtonKind.PRIMARY, small: true, full: false, onTap: () => { browser.answerAuth('always'); } })
        Btn({ label: '拒绝', kind: ButtonKind.DANGER, small: true, full: false, onTap: () => { browser.answerAuth('deny'); } })
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
    }
    .padding({ left: Metrics.margin, right: Metrics.margin, top: 10, bottom: 10 })
    .backgroundColor(theme.c.selected)
  }

  @Builder
  dialogBar() {
    Column({ space: 8 }) {
      this.bar('网页' + (browser.dialog?.kind === 'alert' ? '提示' : (browser.dialog?.kind === 'confirm' ? '确认' : '输入')) + '：' +
        (browser.dialog?.message ?? ''), Lucide.messageSquare)
      if (browser.dialog?.kind === 'prompt') {
        TextInput({ text: this.promptText.length > 0 ? this.promptText : (browser.dialog?.value ?? '') })
          .height(36)
          .fontSize(Type.sub)
          .backgroundColor(theme.c.bg)
          .borderRadius(Metrics.controlRadius)
          .onChange((v: string) => { this.promptText = v; })
      }
      Row({ space: 6 }) {
        if (browser.dialog?.kind !== 'alert') {
          Btn({ label: '取消', kind: ButtonKind.SECONDARY, small: true, full: false, onTap: () => {
            browser.answerDialog(false, undefined);
            this.promptText = '';
          } })
        }
        Btn({ label: '确定', kind: ButtonKind.PRIMARY, small: true, full: false, onTap: () => {
          browser.answerDialog(true, this.promptText.length > 0 ? this.promptText : undefined);
          this.promptText = '';
        } })
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
    }
    .padding({ left: Metrics.margin, right: Metrics.margin, top: 10, bottom: 10 })
    .backgroundColor(theme.c.bg2)
  }

  @Builder
  aiBar() {
    Row({ space: 8 }) {
      if (browser.takeover) {
        Icon({ d: Lucide.userRound, iconSize: 16, color: theme.c.text2 })
        Text('你正在操作浏览器，AI 已暂停').fontSize(Type.sub).fontColor(theme.c.text).layoutWeight(1).maxLines(1)
      } else {
        LoadingProgress().width(16).height(16).color(theme.c.accent)
        Text('AI 正在操作：' + browser.busyText).fontSize(Type.sub).fontColor(theme.c.text).layoutWeight(1).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      if (browser.busy) {
        Btn({ label: '停止', kind: ButtonKind.DANGER, small: true, full: false, onTap: () => { browser.stop(); } })
      }
      Btn({ label: browser.takeover ? '交还' : '接管', kind: ButtonKind.SECONDARY, small: true, full: false, onTap: () => { browser.toggleTakeover(); } })
    }
    .width('100%')
    .padding({ left: Metrics.margin, right: 8, top: 6, bottom: 6 })
    .backgroundColor(theme.c.selected)
  }

  @Builder
  navBar() {
    Row() {
      IconButton({ d: Lucide.arrowLeft, active: browser.currentTab()?.canBack === true, onTap: () => { browser.userNav('back'); } })
      IconButton({ d: Lucide.arrowRight, active: browser.currentTab()?.canForward === true, onTap: () => { browser.userNav('forward'); } })
      IconButton({ d: browser.currentTab()?.loading === true ? Lucide.x : Lucide.rotateCw, onTap: () => { browser.userNav('reload'); } })
      IconButton({ d: Lucide.plus, active: browser.tabs.length < MAX_TABS, onTap: () => { browser.userNewTab(); } })
    }
    .width('100%')
    .height(48)
    .justifyContent(FlexAlign.SpaceAround)
    .backgroundColor(theme.c.bg)
    .border({ width: { top: 0.5 }, color: theme.c.separator })
  }

  @Builder
  tabList() {
    Column() {
      Row() {
        Text('标签页').fontSize(Type.title).fontWeight(FontWeight.Medium).fontColor(theme.c.text).layoutWeight(1)
        Btn({ label: '新建', icon: Lucide.plus, kind: ButtonKind.PLAIN, small: true, full: false, active: browser.tabs.length < MAX_TABS,
          onTap: () => {
            browser.userNewTab();
            this.tabSheet = false;
          } })
      }
      .width('100%')
      .padding({ left: Metrics.margin, right: 8, top: 12, bottom: 8 })
      List() {
        ForEach(browser.tabs, (t: BrowserTab, i: number) => {
          ListItem() {
            Row({ space: 10 }) {
              Icon({ d: Lucide.globe, iconSize: 18, color: theme.c.text2 })
              Column({ space: 2 }) {
                Text(t.label()).fontSize(Type.body).fontColor(theme.c.text).maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(t.url.length > 0 ? t.url : 'about:blank').fontSize(Type.small).fontColor(theme.c.text2).maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              IconButton({ d: Lucide.x, iconSize: 18, btnSize: 34, color: theme.c.text2, onTap: () => { browser.closeTab(i); } })
            }
            .width('100%')
            .height(Metrics.rowHeight + 4)
            .padding({ left: Metrics.margin, right: 8 })
            .backgroundColor(i === browser.current ? theme.c.selected : Color.Transparent)
            .onClick(() => {
              browser.selectTab(i);
              this.tabSheet = false;
            })
          }
        }, (t: BrowserTab, i: number) => t.id + ':' + i + ':' + (i === browser.current))
      }
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg)
  }

  build() {
    Column() {
      if (browser.open) {
        this.header()
        this.progressLine()
        if (browser.auth !== null) {
          this.authBar()
        }
        if (browser.dialog !== null) {
          this.dialogBar()
        }
        if (browser.busy || browser.takeover) {
          this.aiBar()
        }
      }
      Stack() {
        ForEach(browser.tabs, (t: BrowserTab, i: number) => {
          BrowserTabWeb({ tab: t, active: i === browser.current })
        }, (t: BrowserTab) => String(t.id))
        if (browser.open && browser.tabs.length === 0) {
          Column({ space: 12 }) {
            Icon({ d: Lucide.globe, iconSize: 40, color: theme.c.text3 })
            Btn({ label: '新建标签页', kind: ButtonKind.SECONDARY, full: false, onTap: () => { browser.userNewTab(); } })
          }
          .justifyContent(FlexAlign.Center)
          .width('100%')
          .height('100%')
          .backgroundColor(theme.c.bg)
        }
      }
      .width('100%')
      .layoutWeight(1)
      if (browser.open) {
        this.navBar()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg)
    .zIndex(browser.open ? 0 : -1)
    .hitTestBehavior(browser.open ? HitTestMode.Default : HitTestMode.None)
    .bindSheet(this.tabSheet, this.tabList(), {
      height: SheetSize.MEDIUM,
      dragBar: true,
      showClose: false,
      backgroundColor: theme.c.bg,
      onDisappear: () => { this.tabSheet = false; }
    })
  }
}

/** 对话页顶部的可点提示条：AI 在用浏览器 / 等授权 / 网页弹窗。 */
@ComponentV2
export struct BrowserChatBar {
  build() {
    if (!browser.open && (browser.busy || browser.auth !== null || browser.dialog !== null)) {
      Row({ space: 8 }) {
        Icon({ d: Lucide.globe, iconSize: 16, color: theme.c.text2 })
        Text(browser.auth !== null ? 'Limon 想访问 ' + browser.auth.site + '，点此处理' :
          (browser.dialog !== null ? '网页弹窗等待处理，点此查看' : 'AI 正在使用浏览器'))
          .fontSize(Type.sub)
          .fontColor(theme.c.text)
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Icon({ d: Lucide.chevronRight, iconSize: 16, color: theme.c.text3 })
      }
      .width('100%')
      .height(40)
      .padding({ left: Metrics.margin, right: Metrics.margin })
      .backgroundColor(theme.c.selected)
      .onClick(() => { browser.open = true; })
    }
  }
}
