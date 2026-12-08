import { webview } from '@kit.ArkWeb';
import { common, Want } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { util } from '@kit.ArkTS';
import { app, BrowserHook } from '../model/AppModel';
import { prefs } from '../model/Prefs';
import { enc } from '../core/Api';
import { b64 } from '../core/Secure';

/**
 * 内置浏览器（docs/browser.md）：整个 App 一个实例，最多 8 个标签页；执行服务器发来的 browser_call，
 * 页面内操作都交给注入脚本 rawfile/browser-agent.js（control/shared/browser/agent.js 的拷贝）。
 *
 * 登录态：ArkWeb 的 Cookie 与网页存储整个应用共用一份（没有按组件分的配置目录），长期保留；
 * 显示对话的 Web 组件只加载 rawfile、不开 DOM 存储、不联网，所以实际不会和这里混用。
 */

export const MAX_TABS: number = 8;
const AUTH_WAIT_MS: number = 5 * 60 * 1000;
const DIALOG_WAIT_MS: number = 60 * 1000;
const SHOT_MAX: number = 1280;

/** browser_call 的参数（各工具的字段合在一起，都可缺省）。 */
export interface BrowserArgs {
  url?: string;
  back?: boolean;
  forward?: boolean;
  reload?: boolean;
  new_tab?: boolean;
  tab?: number | string;
  action?: string;
  ref?: string;
  x?: number;
  y?: number;
  double?: boolean;
  button?: string;
  summary?: string;
  text?: string;
  text_gone?: string;
  seconds?: number;
  accept?: boolean;
  prompt_text?: string;
  full_page?: boolean;
}

interface BrowserMsg {
  type: string;
  call_id?: string;
  session_id?: string;
  tool?: string;
  args?: BrowserArgs;
  timeout_ms?: number;
}

interface Rect {
  left: number;
  top: number;
  width: number;
  height: number;
}

interface Viewport {
  width: number;
  height: number;
  dpr: number;
}

/** 注入脚本的返回（各命令的字段合在一起）。 */
interface AgentReply {
  ok: boolean;
  text: string;
  found?: boolean;
  gone?: boolean;
  rect?: Rect;
  viewport?: Viewport;
  url?: string;
  title?: string;
  scroll_y?: number;
  dialog_open?: boolean;
}

/** POST /api/browser/calls/{id}/result */
class CallResult {
  ok: boolean;
  text: string;
  image?: string;
  image_mime?: string;
  url?: string;
  title?: string;

  constructor(ok: boolean, text: string) {
    this.ok = ok;
    this.text = text;
  }
}

class EnabledBody {
  enabled: boolean;

  constructor(v: boolean) {
    this.enabled = v;
  }
}

class PointArgs {
  x: number;
  y: number;
  double?: boolean;
  button?: string;

  constructor(x: number, y: number) {
    this.x = x;
    this.y = y;
  }
}

class SettleArgs {
  max: number = 3000;
}

class SnapshotArgs {
  max_chars: number = 8000;
}

class RefArgs {
  ref: string;

  constructor(ref: string) {
    this.ref = ref;
  }
}

class TextArgs {
  text?: string;
  text_gone?: string;
}

/** 一个标签页。Web 组件在 BrowserView 里按 tabs 列表建出来。 */
@ObservedV2
export class BrowserTab {
  id: number;
  controller: webview.WebviewController = new webview.WebviewController();
  /** 建 Web 组件时的初始地址（之后都用 loadUrl） */
  initialUrl: string;
  @Trace url: string = '';
  @Trace title: string = '';
  @Trace loading: boolean = false;
  @Trace progress: number = 0;
  @Trace canBack: boolean = false;
  @Trace canForward: boolean = false;
  attached: boolean = false;
  /** onPageEnd 计数（等加载完成用） */
  endSeq: number = 0;
  lastError: string = '';
  /** window.open / target=_blank 开出来的：控制器绑好后交给内核 */
  popup: ControllerHandler | null = null;

  constructor(id: number, url: string) {
    this.id = id;
    this.initialUrl = url;
    this.url = url;
  }

  label(): string {
    if (this.title.length > 0) {
      return this.title;
    }
    return this.url.length > 0 && this.url !== 'about:blank' ? this.url : '新标签页';
  }
}

/** 授权条 */
@ObservedV2
export class AuthRequest {
  @Trace site: string;
  done: (choice: string) => void;

  constructor(site: string, done: (choice: string) => void) {
    this.site = site;
    this.done = done;
  }
}

/** 挂起的 alert / confirm / prompt */
@ObservedV2
export class PendingDialog {
  /** alert / confirm / prompt */
  kind: string;
  @Trace message: string;
  @Trace value: string;
  result: JsResult;
  timer: number = -1;

  constructor(kind: string, message: string, value: string, result: JsResult) {
    this.kind = kind;
    this.message = message;
    this.value = value;
    this.result = result;
  }

  describe(): string {
    const k = this.kind === 'alert' ? '提示' : (this.kind === 'confirm' ? '确认' : '输入');
    return k + '「' + clip(this.message, 120) + '」';
  }
}

/** 正在执行的一步 */
class CallCtx {
  id: string;
  sessionId: string;
  tool: string;
  args: BrowserArgs;
  timeoutMs: number;
  canceled: boolean = false;
  onCancel: (() => void)[] = [];
  /** 本步里因为没授权被拦下的跳转 */
  blockedUrl: string = '';
  blockedTab: BrowserTab | null = null;
  notes: string[] = [];
  onceSites: Set<string> = new Set<string>();

  constructor(m: BrowserMsg) {
    this.id = m.call_id ?? '';
    this.sessionId = m.session_id ?? '';
    this.tool = m.tool ?? '';
    this.args = m.args ?? ({} as BrowserArgs);
    this.timeoutMs = m.timeout_ms ?? 30000;
  }

  cancel(): void {
    if (this.canceled) {
      return;
    }
    this.canceled = true;
    const list = this.onCancel;
    this.onCancel = [];
    for (const f of list) {
      f();
    }
  }
}

/** 最近一次截图：截图像素 → 页面 CSS 像素 */
class ShotMap {
  originX: number = 0;
  originY: number = 0;
  scale: number = 1;
}

/** 注入脚本通过 javaScriptProxy（名字 LimonBridge）送回结果。 */
export class LimonBridge {
  result(id: string, json: string): void {
    browser.onBridgeResult(id, json);
  }
}

const TOOL_TITLES: Map<string, string> = new Map<string, string>([
  ['navigate', '打开网页'], ['tabs', '管理标签页'], ['snapshot', '读取页面'], ['find', '查找元素'], ['get_text', '读取文字'],
  ['screenshot', '截图'], ['click', '点击'], ['type', '输入文字'], ['fill_form', '填写表单'], ['select', '选择选项'],
  ['press_key', '按键'], ['scroll', '滚动'], ['hover', '移动鼠标'], ['wait_for', '等待'], ['evaluate', '执行脚本'],
  ['console', '读取控制台'], ['dialog', '处理弹窗']
]);

const WRITE_TOOLS: string[] = ['click', 'type', 'fill_form', 'select', 'press_key', 'hover', 'scroll'];
const AGENT_CMDS: Map<string, string> = new Map<string, string>([
  ['snapshot', 'snapshot'], ['find', 'find'], ['get_text', 'text'], ['click', 'click'], ['type', 'type'], ['fill_form', 'fill'],
  ['select', 'select'], ['press_key', 'press'], ['scroll', 'scroll'], ['hover', 'hover'], ['evaluate', 'evaluate'], ['console', 'console']
]);

@ObservedV2
export class BrowserModel {
  @Trace tabs: BrowserTab[] = [];
  @Trace current: number = -1;
  /** 全屏浏览器页是否打开 */
  @Trace open: boolean = false;
  @Trace enabled: boolean = true;
  @Trace alwaysSites: string[] = [];
  /** 正在执行一步：顶部「AI 正在操作」条 */
  @Trace busy: boolean = false;
  @Trace busyText: string = '';
  @Trace takeover: boolean = false;
  @Trace auth: AuthRequest | null = null;
  @Trace dialog: PendingDialog | null = null;

  agentScript: string = '';
  readonly bridge: LimonBridge = new LimonBridge();
  private context: common.UIAbilityContext | null = null;
  private loaded: boolean = false;
  private tabSeq: number = 0;
  private queue: Promise<void> = Promise.resolve();
  private active: CallCtx | null = null;
  private waiting: Map<string, CallCtx> = new Map<string, CallCtx>();
  private pending: Map<string, (json: string) => void> = new Map<string, (json: string) => void>();
  private sessionSites: Map<string, Set<string>> = new Map<string, Set<string>>();
  /** 用户自己在地址栏打开、当时不知道属于哪个会话的网站 */
  private userSites: Set<string> = new Set<string>();
  private lastSessionId: string = '';
  private shot: ShotMap | null = null;

  // ---------------- 初始化与设置 ----------------

  init(context: common.UIAbilityContext): void {
    this.context = context;
    this.loadPrefs();
    if (this.agentScript.length === 0) {
      try {
        const data = context.resourceManager.getRawFileContentSync('browser-agent.js');
        this.agentScript = util.TextDecoder.create('utf-8').decodeToString(data);
      } catch (e) {
        this.agentScript = '';
      }
    }
  }

  loadPrefs(): void {
    if (this.loaded) {
      return;
    }
    this.loaded = true;
    this.enabled = prefs.browserEnabled;
    this.alwaysSites = prefs.browserSites.slice();
  }

  async setEnabled(v: boolean): Promise<void> {
    this.enabled = v;
    prefs.setBrowserEnabled(v);
    await this.report();
  }

  async report(): Promise<void> {
    this.loadPrefs();
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      await api.put<Object>('/api/me/browser', new EnabledBody(this.enabled));
    } catch (e) {
      // 老服务器没有这个接口：忽略
    }
  }

  removeAlwaysSite(site: string): void {
    this.alwaysSites = this.alwaysSites.filter((s: string) => s !== site);
    prefs.setBrowserSites(this.alwaysSites);
  }

  private addAlwaysSite(site: string): void {
    if (this.alwaysSites.includes(site)) {
      return;
    }
    this.alwaysSites = this.alwaysSites.concat([site]);
    prefs.setBrowserSites(this.alwaysSites);
  }

  /** 清除 Cookie、网页存储、缓存与 HTTP 认证（登录态全部清掉）。 */
  clearData(): void {
    try {
      webview.WebCookieManager.clearAllCookiesSync();
      webview.WebCookieManager.saveCookieAsync();
    } catch (e) {
      // 忽略
    }
    try {
      webview.WebStorage.deleteAllData();
    } catch (e) {
      // 忽略
    }
    try {
      webview.WebDataBase.deleteHttpAuthCredentials();
    } catch (e) {
      // 忽略
    }
    for (const t of this.tabs) {
      if (t.attached) {
        try {
          t.controller.removeCache(true);
        } catch (e) {
          // 忽略
        }
      }
    }
    this.sessionSites.clear();
    this.userSites.clear();
  }

  signedOut(): void {
    this.sessionSites.clear();
    this.userSites.clear();
    this.takeover = false;
    this.open = false;
  }

  // ---------------- 标签页 ----------------

  currentTab(): BrowserTab | null {
    return this.current >= 0 && this.current < this.tabs.length ? this.tabs[this.current] : null;
  }

  newTab(url: string): BrowserTab {
    this.tabSeq++;
    const t = new BrowserTab(this.tabSeq, url);
    this.tabs = this.tabs.concat([t]);
    this.current = this.tabs.length - 1;
    return t;
  }

  selectTab(i: number): void {
    if (i >= 0 && i < this.tabs.length) {
      this.current = i;
    }
  }

  closeTab(i: number): void {
    if (i < 0 || i >= this.tabs.length) {
      return;
    }
    const cur = this.currentTab();
    const list = this.tabs.filter((t: BrowserTab, k: number) => k !== i);
    this.tabs = list;
    if (list.length === 0) {
      this.current = -1;
    } else if (cur !== null && list.indexOf(cur) >= 0) {
      this.current = list.indexOf(cur);
    } else {
      this.current = Math.min(i, list.length - 1);
    }
  }

  /** 网页 window.open / target=_blank：开新标签。 */
  onWindowNew(handler: ControllerHandler, targetUrl: string): void {
    if (this.tabs.length >= MAX_TABS) {
      // 标签页满了：和其他端一样在当前标签打开
      const cur = this.currentTab();
      if (cur !== null && cur.attached && normalizeUrl(targetUrl).length > 0) {
        cur.controller.loadUrl(targetUrl);
      }
      return;
    }
    const t = this.newTab('');
    t.popup = handler;
  }

  /** 至少有一个标签页且控制器已绑好。 */
  private async ensureTab(ctx: CallCtx): Promise<BrowserTab> {
    let t = this.currentTab();
    if (t === null) {
      t = this.newTab('about:blank');
    }
    const deadline = Date.now() + 10000;
    while (!t.attached) {
      if (Date.now() > deadline || ctx.canceled) {
        throw new Error('内置浏览器没有准备好，请打开 Limon 再试');
      }
      await sleep(100);
    }
    return t;
  }

  // ---------------- 用户操作 ----------------

  /** 地址栏：用户自己打开的网站视为本会话已授权。 */
  userOpen(input: string): void {
    const url = normalizeUrl(input);
    if (url.length === 0) {
      app.showToast('只能打开 http、https 网址', true);
      return;
    }
    const site = siteOf(url);
    if (site.length > 0) {
      // 浏览器整个 App 共用：用户自己打开的网站在本次运行期间对所有会话都算已授权
      this.userSites.add(site);
    }
    let t = this.currentTab();
    if (t === null) {
      this.newTab(url);
      return;
    }
    if (!t.attached) {
      return;
    }
    try {
      t.controller.loadUrl(url);
    } catch (e) {
      app.showToast('打不开这个网址', true);
    }
  }

  /** 返回键：能后退就后退，否则关闭浏览器页。 */
  backOrClose(): void {
    const t = this.currentTab();
    try {
      if (t !== null && t.attached && t.controller.accessBackward()) {
        t.controller.backward();
        return;
      }
    } catch (e) {
      // 关掉
    }
    this.open = false;
  }

  /** 工具栏：后退 / 前进 / 刷新或停止。 */
  userNav(action: string): void {
    const t = this.currentTab();
    if (t === null || !t.attached) {
      return;
    }
    try {
      if (action === 'back' && t.controller.accessBackward()) {
        t.controller.backward();
      } else if (action === 'forward' && t.controller.accessForward()) {
        t.controller.forward();
      } else if (action === 'reload') {
        if (t.loading) {
          t.controller.stop();
        } else {
          t.controller.refresh();
        }
      }
    } catch (e) {
      // 页面已关
    }
  }

  userNewTab(): void {
    this.newTab('about:blank');
  }

  /** 〔停止〕：取消这一轮。 */
  async stop(): Promise<void> {
    const ctx = this.active;
    const sid = ctx !== null ? ctx.sessionId : this.lastSessionId;
    if (ctx !== null) {
      ctx.cancel();
    }
    const api = app.api;
    if (api !== null && sid.length > 0) {
      try {
        await api.post<Object>('/api/sessions/' + enc(sid) + '/cancel');
      } catch (e) {
        app.showError(e as Object);
      }
    }
  }

  toggleTakeover(): void {
    this.takeover = !this.takeover;
  }

  answerAuth(choice: string): void {
    const a = this.auth;
    if (a !== null) {
      a.done(choice);
    }
  }

  /** 用户或模型处理弹窗。 */
  answerDialog(accept: boolean, text: string | undefined): string {
    const d = this.dialog;
    if (d === null) {
      return '';
    }
    this.dialog = null;
    clearTimeout(d.timer);
    try {
      if (!accept) {
        d.result.handleCancel();
      } else if (d.kind === 'prompt') {
        d.result.handlePromptConfirm(text ?? d.value);
      } else {
        d.result.handleConfirm();
      }
    } catch (e) {
      // 页面可能已经关了
    }
    return (accept ? '已确定' : '已取消') + '弹窗' + d.describe();
  }

  /** 页面 alert / confirm / prompt：挂起，60 秒无人处理自动取消。 */
  onJsDialog(kind: string, message: string, value: string, result: JsResult): boolean {
    if (this.dialog !== null) {
      // 同时只挂一个：旧的先取消
      this.answerDialog(false, undefined);
    }
    const d = new PendingDialog(kind, message, value, result);
    d.timer = setTimeout(() => {
      if (this.dialog === d) {
        this.answerDialog(false, undefined);
      }
    }, DIALOG_WAIT_MS);
    this.dialog = d;
    // 弹窗会卡住页面脚本：正在等的注入脚本调用先返回
    const list: ((json: string) => void)[] = [];
    this.pending.forEach((f: (json: string) => void) => {
      list.push(f);
    });
    for (const f of list) {
      f('{"ok":true,"text":"","dialog_open":true}');
    }
    return true;
  }

  /** 拦截导航：只放行 http / https / about:blank；AI 操作中跳到没授权的网站先拦下。返回 true 表示拦下。 */
  onNavigate(tab: BrowserTab, url: string, mainFrame: boolean): boolean {
    if (!protocolAllowed(url, !mainFrame)) {
      const ctx = this.active;
      if (ctx !== null && mainFrame) {
        ctx.notes.push('已拒绝打开 ' + clip(url, 80) + '（只允许 http、https 网址）');
      }
      return true;
    }
    if (!mainFrame) {
      return false;
    }
    const ctx = this.active;
    if (ctx === null || this.takeover) {
      return false;
    }
    const site = siteOf(url);
    if (site.length === 0 || this.authorized(site, ctx)) {
      return false;
    }
    ctx.blockedUrl = url;
    ctx.blockedTab = tab;
    return true;
  }

  /** 下载：模型触发的不执行；用户自己点的交给系统浏览器。 */
  onDownload(url: string): void {
    const ctx = this.active;
    if (ctx !== null && !this.takeover) {
      ctx.notes.push('页面要下载文件（' + clip(url, 100) + '），已取消：下载只能由用户自己操作');
      return;
    }
    if (this.context !== null) {
      try {
        const want: Want = { action: 'ohos.want.action.viewData', entities: ['entity.system.browsable'], uri: url };
        this.context.startAbility(want).catch(() => {
          app.showToast('没有可以下载的应用', true);
        });
        app.showToast('已交给系统浏览器下载');
      } catch (e) {
        app.showToast('没有可以下载的应用', true);
      }
    }
  }

  /** 文件选择：AI 操作中不弹，返回 true 表示已处理（拒绝）。 */
  onFileSelector(): boolean {
    const ctx = this.active;
    if (ctx !== null && !this.takeover) {
      ctx.notes.push('页面要选择文件：模型不能上传文件，请用户在内置浏览器里自己选择');
      return true;
    }
    return false;
  }

  // ---------------- 事件流 ----------------

  onMessage(type: string, json: string): void {
    let m: BrowserMsg;
    try {
      m = JSON.parse(json) as BrowserMsg;
    } catch (e) {
      return;
    }
    const id = m.call_id ?? '';
    if (id.length === 0) {
      return;
    }
    if (type === 'browser_cancel') {
      const c = this.waiting.get(id);
      if (c !== undefined) {
        c.cancel();
      }
      return;
    }
    const ctx = new CallCtx(m);
    this.waiting.set(id, ctx);
    this.queue = this.queue.then(() => this.runCall(ctx)).catch(() => {});
  }

  onBridgeResult(id: string, json: string): void {
    const f = this.pending.get(id);
    if (f !== undefined) {
      f(json);
    }
  }

  private async runCall(ctx: CallCtx): Promise<void> {
    let r: CallResult;
    if (ctx.canceled) {
      r = new CallResult(false, '已停止');
    } else if (!this.enabled) {
      r = new CallResult(false, '当前设备的内置浏览器不可用');
    } else if (this.takeover) {
      r = new CallResult(false, '用户正在接管浏览器，请等用户交还后再操作');
    } else if (!app.foreground) {
      r = new CallResult(false, '设备上的 Limon 在后台，请打开 App');
    } else {
      this.active = ctx;
      this.lastSessionId = ctx.sessionId;
      this.busy = true;
      const summary = ctx.args.summary ?? '';
      this.busyText = summary.length > 0 ? summary : (TOOL_TITLES.get(ctx.tool) ?? ctx.tool);
      r = await this.runWithTimeout(ctx);
      this.active = null;
      this.busy = false;
      this.busyText = '';
    }
    this.waiting.delete(ctx.id);
    await this.post(ctx.id, r);
  }

  private runWithTimeout(ctx: CallCtx): Promise<CallResult> {
    return new Promise<CallResult>((resolve) => {
      let done = false;
      const finish = (r: CallResult): void => {
        if (!done) {
          done = true;
          clearTimeout(timer);
          resolve(r);
        }
      };
      // 留 1 秒给结果上传
      const timer = setTimeout(() => {
        ctx.cancel();
        finish(new CallResult(false, '操作超时'));
      }, Math.max(ctx.timeoutMs - 1000, 2000));
      ctx.onCancel.push((): void => {
        finish(new CallResult(false, '已停止'));
      });
      this.execTool(ctx).then((res: CallResult): void => {
        finish(res);
      }).catch((e: Object) => {
        finish(new CallResult(false, errMsg(e)));
      });
    });
  }

  private async post(id: string, r: CallResult): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      await api.post<Object>('/api/browser/calls/' + enc(id) + '/result', r);
    } catch (e) {
      // 服务器会按超时处理
    }
  }

  // ---------------- 授权 ----------------

  private sessionSet(sid: string): Set<string> {
    let s = this.sessionSites.get(sid);
    if (s === undefined) {
      s = new Set<string>();
      this.sessionSites.set(sid, s);
    }
    return s;
  }

  private authorized(site: string, ctx: CallCtx): boolean {
    if (this.alwaysSites.includes(site) || ctx.onceSites.has(site) || this.userSites.has(site)) {
      return true;
    }
    const s = this.sessionSites.get(ctx.sessionId);
    return s !== undefined && s.has(site);
  }

  /** 弹授权条，最多等 5 分钟。 */
  private async requestAuth(ctx: CallCtx, site: string): Promise<boolean> {
    if (site.length === 0 || this.authorized(site, ctx)) {
      return true;
    }
    const choice = await new Promise<string>((resolve) => {
      let done = false;
      const finish = (c: string): void => {
        if (!done) {
          done = true;
          clearTimeout(timer);
          if (this.auth === req) {
            this.auth = null;
          }
          resolve(c);
        }
      };
      const req = new AuthRequest(site, finish);
      const timer = setTimeout((): void => {
        finish('deny');
      }, AUTH_WAIT_MS);
      ctx.onCancel.push((): void => {
        finish('deny');
      });
      if (this.auth !== null) {
        this.auth.done('deny');
      }
      this.auth = req;
    });
    if (choice === 'once') {
      ctx.onceSites.add(site);
    } else if (choice === 'session') {
      this.sessionSet(ctx.sessionId).add(site);
    } else if (choice === 'always') {
      this.addAlwaysSite(site);
    } else {
      return false;
    }
    return true;
  }

  // ---------------- 注入脚本 ----------------

  /** 调注入脚本的一个命令，拿 JSON 结果。页面还没有脚本时先补注入一次。 */
  private async agent(tab: BrowserTab, cmd: string, argsJson: string, timeoutMs: number = 20000): Promise<AgentReply> {
    const req = '{"cmd":' + JSON.stringify(cmd) + ',"args":' + argsJson + '}';
    let raw = await this.runOnce(tab, req, timeoutMs);
    if (raw === '__noagent' && this.agentScript.length > 0) {
      try {
        await tab.controller.runJavaScript(this.agentScript);
      } catch (e) {
        // 下面统一报错
      }
      raw = await this.runOnce(tab, req, timeoutMs);
    }
    if (raw === '__noagent') {
      return { ok: false, text: '页面还没准备好，请稍后再试' } as AgentReply;
    }
    try {
      return JSON.parse(raw) as AgentReply;
    } catch (e) {
      return { ok: false, text: '页面返回的结果看不懂' } as AgentReply;
    }
  }

  private runOnce(tab: BrowserTab, req: string, timeoutMs: number): Promise<string> {
    const id = util.generateRandomUUID(false);
    return new Promise<string>((resolve) => {
      let done = false;
      let poll = -1;
      const finish = (s: string): void => {
        if (done) {
          return;
        }
        done = true;
        clearTimeout(timer);
        clearTimeout(pollStart);
        if (poll >= 0) {
          clearInterval(poll);
        }
        this.pending.delete(id);
        resolve(s);
      };
      this.pending.set(id, finish);
      const timer = setTimeout((): void => {
        finish('{"ok":false,"text":"页面没有响应"}');
      }, timeoutMs);
      // 桥接没送回来时（如 about:blank 上没有 LimonBridge）轮询 take
      const pollStart = setTimeout(() => {
        poll = setInterval(() => {
          tab.controller.runJavaScript('window.__limonAgent ? window.__limonAgent.take(' + JSON.stringify(id) + ') : null')
            .then((r: string) => {
              if (r.length > 0 && r !== 'null') {
                try {
                  finish(JSON.parse(r) as string);
                } catch (e) {
                  // 忽略
                }
              }
            }).catch(() => {});
        }, 400);
      }, 800);
      const script = '(function(){var a=window.__limonAgent;if(!a)return "no";a.run(' + JSON.stringify(req) + ',' +
        JSON.stringify(id) + ');return "ok";})()';
      try {
        tab.controller.runJavaScript(script).then((r: string) => {
          if (r.indexOf('no') >= 0 && r.indexOf('ok') < 0) {
            finish('__noagent');
          }
        }).catch((): void => {
          finish('__noagent');
        });
      } catch (e) {
        finish('{"ok":false,"text":"页面不可用"}');
      }
    });
  }

  // ---------------- 工具 ----------------

  private async execTool(ctx: CallCtx): Promise<CallResult> {
    const a = ctx.args;
    if (ctx.tool === 'tabs') {
      return this.finishResult(ctx, await this.toolTabs(ctx), null);
    }
    if (ctx.tool === 'dialog') {
      if (this.dialog === null) {
        return new CallResult(false, '没有挂起的弹窗');
      }
      const t = this.answerDialog(a.accept === true, a.prompt_text);
      const tab = await this.ensureTab(ctx);
      return this.finishResult(ctx, t + '\n' + (await this.settledSnapshot(tab)), tab);
    }
    let tab = await this.ensureTab(ctx);
    if (a.tab !== undefined && a.tab !== null && String(a.tab).length > 0) {
      const i = Number(a.tab) - 1;
      if (i < 0 || i >= this.tabs.length || isNaN(i)) {
        return new CallResult(false, '没有标签页 ' + String(a.tab));
      }
      this.selectTab(i);
      tab = await this.ensureTab(ctx);
    }
    switch (ctx.tool) {
      case 'navigate':
        return this.toolNavigate(ctx, tab);
      case 'screenshot':
        return this.toolScreenshot(ctx, tab);
      case 'wait_for':
        return this.finishResult(ctx, await this.toolWait(ctx, tab), tab);
      default:
        break;
    }
    const cmd = AGENT_CMDS.get(ctx.tool);
    if (cmd === undefined) {
      return new CallResult(false, '不支持的浏览器工具 ' + ctx.tool);
    }
    let argsJson = JSON.stringify(a);
    if ((ctx.tool === 'click' || ctx.tool === 'hover') && (a.ref === undefined || a.ref.length === 0) &&
      a.x !== undefined && a.y !== undefined) {
      const m = this.shot ?? new ShotMap();
      const p = new PointArgs(m.originX + a.x * m.scale, m.originY + a.y * m.scale);
      p.double = a.double;
      p.button = a.button;
      argsJson = JSON.stringify(p);
    }
    if (!WRITE_TOOLS.includes(ctx.tool)) {
      const r = await this.agent(tab, cmd, argsJson, ctx.tool === 'evaluate' ? 25000 : 20000);
      if (!r.ok) {
        return this.failResult(r.text);
      }
      return this.finishResult(ctx, r.dialog_open === true ? '页面弹出了弹窗' : r.text, tab);
    }
    const before = safeUrl(tab);
    const r = await this.agent(tab, cmd, argsJson, 20000);
    if (!r.ok) {
      return this.failResult(r.text);
    }
    const actionText = r.dialog_open === true ? '已执行，页面弹出了弹窗' : r.text;
    return this.finishResult(ctx, await this.afterAction(ctx, before, actionText), this.currentTab());
  }

  /** 写操作之后：处理被拦下的跳转 → 等加载 → settle → 快照。 */
  private async afterAction(ctx: CallCtx, before: string, actionText: string): Promise<string> {
    await sleep(300);
    await this.resolveBlocked(ctx);
    const tab = this.currentTab();
    if (tab === null) {
      return actionText;
    }
    if (tab.loading && this.dialog === null) {
      await this.waitLoad(ctx, tab, tab.endSeq, 15000);
    }
    const snap = await this.settledSnapshot(tab);
    const now = safeUrl(tab);
    const moved = now.length > 0 && now !== before ? '页面已跳转到 ' + now + '\n' : '';
    return moved + actionText + '\n' + snap;
  }

  private async settledSnapshot(tab: BrowserTab): Promise<string> {
    if (this.dialog !== null) {
      return '';
    }
    await this.agent(tab, 'settle', JSON.stringify(new SettleArgs()), 6000);
    const s = await this.agent(tab, 'snapshot', JSON.stringify(new SnapshotArgs()), 15000);
    return s.dialog_open === true ? '' : s.text;
  }

  /** 本步里被拦下的跳转：问用户，同意就接着打开。 */
  private async resolveBlocked(ctx: CallCtx): Promise<void> {
    const url = ctx.blockedUrl;
    const tab = ctx.blockedTab;
    if (url.length === 0 || tab === null) {
      return;
    }
    ctx.blockedUrl = '';
    ctx.blockedTab = null;
    const site = siteOf(url);
    if (!(await this.requestAuth(ctx, site))) {
      ctx.notes.push('页面要跳转到 ' + site + '，用户没有允许访问 ' + site + '，已停在原页面');
      return;
    }
    const seq = tab.endSeq;
    try {
      tab.controller.loadUrl(url);
    } catch (e) {
      ctx.notes.push('打不开 ' + url);
      return;
    }
    await this.waitLoad(ctx, tab, seq, 30000);
  }

  /** 等 onPageEnd（或被拦下、取消、超时）。 */
  private async waitLoad(ctx: CallCtx, tab: BrowserTab, seq: number, ms: number): Promise<boolean> {
    const deadline = Date.now() + ms;
    while (Date.now() < deadline) {
      if (ctx.canceled || ctx.blockedUrl.length > 0 || this.dialog !== null) {
        return false;
      }
      if (tab.endSeq > seq && !tab.loading) {
        return true;
      }
      await sleep(100);
    }
    return false;
  }

  private async toolNavigate(ctx: CallCtx, tab0: BrowserTab): Promise<CallResult> {
    const a = ctx.args;
    let tab = tab0;
    if (a.back === true || a.forward === true || a.reload === true) {
      const seq = tab.endSeq;
      if (a.back === true) {
        if (!tab.controller.accessBackward()) {
          return new CallResult(false, '没有可以后退的页面');
        }
        tab.controller.backward();
      } else if (a.forward === true) {
        if (!tab.controller.accessForward()) {
          return new CallResult(false, '没有可以前进的页面');
        }
        tab.controller.forward();
      } else {
        tab.controller.refresh();
      }
      await this.waitLoad(ctx, tab, seq, 30000);
      await this.resolveBlocked(ctx);
      return this.finishResult(ctx, await this.loadedText(tab), tab);
    }
    const url = normalizeUrl(a.url ?? '');
    if (url.length === 0) {
      return new CallResult(false, '只能打开 http、https 网址或 about:blank');
    }
    const site = siteOf(url);
    if (!(await this.requestAuth(ctx, site))) {
      return new CallResult(false, '用户没有允许访问 ' + site);
    }
    if (a.new_tab === true) {
      tab = this.newTab('about:blank');
      tab = await this.ensureTab(ctx);
    }
    const seq = tab.endSeq;
    tab.lastError = '';
    tab.controller.loadUrl(url);
    const ok = await this.waitLoad(ctx, tab, seq, 30000);
    await this.resolveBlocked(ctx);
    let text = await this.loadedText(tab);
    if (!ok && tab.loading) {
      text = '页面 30 秒内没有加载完，先返回当前内容\n' + text;
    }
    return this.finishResult(ctx, text, tab);
  }

  private async loadedText(tab: BrowserTab): Promise<string> {
    const err = tab.lastError.length > 0 ? '页面加载出错：' + tab.lastError + '\n' : '';
    return err + (await this.settledSnapshot(tab));
  }

  private async toolTabs(ctx: CallCtx): Promise<string> {
    const a = ctx.args;
    const action = a.action ?? 'list';
    if (action === 'new') {
      let url = 'about:blank';
      if (a.url !== undefined && a.url.length > 0) {
        url = normalizeUrl(a.url);
        if (url.length === 0) {
          throw new Error('只能打开 http、https 网址或 about:blank');
        }
        const site = siteOf(url);
        if (!(await this.requestAuth(ctx, site))) {
          throw new Error('用户没有允许访问 ' + site);
        }
      }
      if (this.tabs.length >= MAX_TABS) {
        throw new Error('标签页最多 ' + MAX_TABS + ' 个，请先关闭一个');
      }
      this.newTab('about:blank');
      const t = await this.ensureTab(ctx);
      if (url !== 'about:blank') {
        const seq = t.endSeq;
        t.controller.loadUrl(url);
        await this.waitLoad(ctx, t, seq, 30000);
        await this.resolveBlocked(ctx);
      }
    } else if (action === 'select' || action === 'close') {
      const i = Number(a.tab ?? 0) - 1;
      if (isNaN(i) || i < 0 || i >= this.tabs.length) {
        throw new Error('没有标签页 ' + String(a.tab ?? ''));
      }
      if (action === 'select') {
        this.selectTab(i);
      } else {
        this.closeTab(i);
      }
    } else if (action !== 'list') {
      throw new Error('不支持的操作 ' + action);
    }
    return this.tabList();
  }

  private tabList(): string {
    if (this.tabs.length === 0) {
      return '没有打开的标签页';
    }
    const lines: string[] = [];
    this.tabs.forEach((t: BrowserTab, i: number) => {
      lines.push('[' + (i + 1) + '] ' + (t.title.length > 0 ? t.title : '无标题') + ' — ' + (t.url.length > 0 ? t.url : 'about:blank') +
        (i === this.current ? '（当前）' : ''));
    });
    return lines.join('\n');
  }

  private async toolWait(ctx: CallCtx, tab: BrowserTab): Promise<string> {
    const a = ctx.args;
    const hasCond = (a.text !== undefined && a.text.length > 0) || (a.text_gone !== undefined && a.text_gone.length > 0);
    const maxSec = Math.max(0, Math.min(Number(a.seconds ?? 30), 30, ctx.timeoutMs / 1000 - 2));
    if (!hasCond) {
      const until = Date.now() + maxSec * 1000;
      while (Date.now() < until && !ctx.canceled) {
        await sleep(200);
      }
      return '已等待 ' + maxSec + ' 秒';
    }
    const q = new TextArgs();
    q.text = a.text;
    q.text_gone = a.text_gone;
    const json = JSON.stringify(q);
    const until = Date.now() + maxSec * 1000;
    while (!ctx.canceled) {
      const r = await this.agent(tab, 'has_text', json, 5000);
      if (r.ok && ((a.text !== undefined && a.text.length > 0 && r.found === true) ||
        (a.text_gone !== undefined && a.text_gone.length > 0 && r.gone === true))) {
        return (r.found === true ? '已出现「' + (a.text ?? '') + '」' : '「' + (a.text_gone ?? '') + '」已消失');
      }
      if (Date.now() >= until) {
        break;
      }
      await sleep(300);
    }
    throw new Error('等了 ' + maxSec + ' 秒没有等到');
  }

  private async toolScreenshot(ctx: CallCtx, tab: BrowserTab): Promise<CallResult> {
    const a = ctx.args;
    let rect: Rect | null = null;
    if (a.ref !== undefined && a.ref.length > 0) {
      const r = await this.agent(tab, 'rect', JSON.stringify(new RefArgs(a.ref)), 10000);
      if (!r.ok || r.rect === undefined) {
        return this.failResult(r.text.length > 0 ? r.text : '找不到这个元素');
      }
      rect = r.rect;
      await sleep(150);
    }
    const st = await this.agent(tab, 'state', '{}', 10000);
    const vp: Viewport = st.viewport ?? ({ width: 0, height: 0, dpr: 1 } as Viewport);
    const pm = await this.capture(tab);
    const info = pm.getImageInfoSync();
    const w = info.size.width;
    const h = info.size.height;
    // 截图像素 / CSS 像素
    const ratio = vp.width > 0 ? w / vp.width : 1;
    let top = 0;
    let visH = h;
    if (vp.height > 0 && h > vp.height * ratio * 1.2) {
      // 拿到的是整页：裁出当前可见区域
      top = Math.round((st.scroll_y ?? 0) * ratio);
      visH = Math.round(vp.height * ratio);
    }
    let cx = 0;
    let cy = top;
    let cw = w;
    let ch = Math.min(visH, h - top);
    let originX = 0;
    let originY = 0;
    if (rect !== null) {
      cx = clamp(Math.round(rect.left * ratio), 0, w - 1);
      cy = clamp(top + Math.round(rect.top * ratio), 0, h - 1);
      cw = clamp(Math.round(rect.width * ratio), 1, w - cx);
      ch = clamp(Math.round(rect.height * ratio), 1, h - cy);
      originX = rect.left;
      originY = rect.top;
    }
    if (cx !== 0 || cy !== 0 || cw !== w || ch !== h) {
      await pm.crop({ x: cx, y: cy, size: { width: cw, height: ch } });
    }
    const f = Math.min(1, SHOT_MAX / Math.max(cw, ch));
    if (f < 1) {
      await pm.scale(f, f);
    }
    const outW = Math.max(1, Math.round(cw * f));
    const outH = Math.max(1, Math.round(ch * f));
    const packer = image.createImagePacker();
    const data = await packer.packing(pm, { format: 'image/jpeg', quality: 80 } as image.PackingOption);
    packer.release();
    pm.release();
    const m = new ShotMap();
    m.originX = originX;
    m.originY = originY;
    m.scale = 1 / (ratio * f);
    this.shot = m;
    const r = this.finishResult(ctx, '截图 ' + outW + '×' + outH + (rect !== null ? '（元素 ' + (a.ref ?? '') + ' 的区域）' : '（可见区域）') +
      '，坐标按这张图的像素' + (a.full_page === true ? '；只支持截可见区域，需要看下面的内容请先滚动' : ''), tab);
    r.image = b64(new Uint8Array(data));
    r.image_mime = 'image/jpeg';
    return r;
  }

  private capture(tab: BrowserTab): Promise<image.PixelMap> {
    return new Promise<image.PixelMap>((resolve, reject) => {
      try {
        tab.controller.webPageSnapshot({ id: 'limon', size: { width: '100%', height: '100%' } }, (err, res) => {
          if (err || res === undefined || res.imagePixelMap === undefined) {
            reject(new Error('截图失败'));
            return;
          }
          resolve(res.imagePixelMap);
        });
      } catch (e) {
        reject(new Error('截图失败'));
      }
    });
  }

  private failResult(text: string): CallResult {
    return new CallResult(false, text.length > 0 ? text : '操作失败');
  }

  /** 成功结果：补上提示（被拦下的跳转、下载、挂起的弹窗）与当前地址、标题。 */
  private finishResult(ctx: CallCtx, text: string, tab: BrowserTab | null): CallResult {
    let t = text;
    if (ctx.notes.length > 0) {
      t += '\n' + ctx.notes.join('\n');
    }
    if (this.dialog !== null) {
      t += '\n页面有一个弹窗：' + this.dialog.describe() + '，用 browser_dialog 处理';
    }
    const r = new CallResult(true, t.trim());
    const cur = tab ?? this.currentTab();
    if (cur !== null) {
      r.url = safeUrl(cur);
      r.title = cur.title;
    }
    return r;
  }
}

// ---------------- 工具函数 ----------------

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve) => {
    setTimeout(resolve, ms);
  });
}

function clamp(v: number, lo: number, hi: number): number {
  return Math.max(lo, Math.min(hi, v));
}

function clip(s: string, n: number): string {
  const t = s.replace(/\s+/g, ' ').trim();
  return t.length > n ? t.substring(0, n) + '…' : t;
}

function errMsg(e: Object): string {
  const m = (e as Error)?.message;
  return m !== undefined && m.length > 0 ? m : String(e);
}

function safeUrl(tab: BrowserTab): string {
  try {
    const u = tab.controller.getUrl();
    return u.length > 0 ? u : tab.url;
  } catch (e) {
    return tab.url;
  }
}

/** 用户 / 模型给的地址 → 完整网址；不允许的协议返回空串。 */
export function normalizeUrl(input: string): string {
  const s = input.trim();
  if (s.length === 0) {
    return '';
  }
  if (s === 'about:blank') {
    return s;
  }
  const lower = s.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://')) {
    return s;
  }
  if (/^[a-z][a-z0-9+.-]*:/i.test(s) && !/^[^\s/:]+:\d+(\/|$)/.test(s)) {
    // 其他协议（file、javascript、intent…）
    return '';
  }
  return /\s/.test(s) ? '' : 'https://' + s;
}

/** 只允许 http / https / about:blank（子框架另放行 about: data: blob:）。 */
function protocolAllowed(url: string, subFrame: boolean): boolean {
  const u = url.toLowerCase();
  if (u.startsWith('http://') || u.startsWith('https://') || u === 'about:blank') {
    return true;
  }
  return subFrame && (u.startsWith('about:') || u.startsWith('data:') || u.startsWith('blob:'));
}

/** 站点：主机名去掉 www.；about:blank 等没有站点。 */
export function siteOf(url: string): string {
  const m = /^https?:\/\/([^/?#]+)/i.exec(url);
  if (m === null) {
    return '';
  }
  let host = m[1];
  const at = host.lastIndexOf('@');
  if (at >= 0) {
    host = host.substring(at + 1);
  }
  if (host.startsWith('[')) {
    const e = host.indexOf(']');
    host = e > 0 ? host.substring(0, e + 1) : host;
  } else {
    const c = host.indexOf(':');
    if (c >= 0) {
      host = host.substring(0, c);
    }
  }
  host = host.toLowerCase();
  return host.startsWith('www.') ? host.substring(4) : host;
}

export const browser: BrowserModel = new BrowserModel();

const hook: BrowserHook = {
  onMessage: (type: string, json: string) => browser.onMessage(type, json),
  onConnected: () => {
    browser.report();
  },
  onSignedOut: () => browser.signedOut()
};
app.browserHook = hook;
