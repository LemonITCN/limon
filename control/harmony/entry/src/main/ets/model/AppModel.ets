import { common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { bundleManager } from '@kit.AbilityKit';
import { Api, ApiError, apiError, errorText, enc } from '../core/Api';
import { deleteBiometricKey, openString, sealString } from '../core/Secure';
import { prefs } from './Prefs';
import { theme } from '../theme/Theme';
import { Notifier } from '../core/Notifier';
import {
  AgentDef, LoginReq, LoginResult, Me, ModelInfo, Notification, NotificationList, Session, TotpLoginReq, WorkerInfo,
  WsMessage, SessionEvent
} from './Types';

/** 页面路由：kind 为 sessions / session / workers / worker / mcpEdit / tasks / task / taskEdit / notifications / settings / settingsPage。 */
export class Route {
  kind: string;
  id: string;
  /** 附加参数（如 MCP 编辑页的 worker ID、设置子页名） */
  arg: string;
  /** 新会话页：预选的智能体 ID */
  extra: string;
  key: string;

  constructor(kind: string, id: string = '', arg: string = '', extra: string = '') {
    this.kind = kind;
    this.id = id;
    this.arg = arg;
    this.extra = extra;
    Route.seq++;
    this.key = kind + ':' + id + ':' + arg + ':' + Route.seq;
  }

  static seq: number = 0;
}

export enum Tab {
  CHAT = 0,
  WORKERS = 1,
  TASKS = 2,
  NOTIFICATIONS = 3,
  SETTINGS = 4
}

const TAB_ROOTS: string[] = ['sessions', 'workers', 'tasks', 'notifications', 'settings'];

/** 会话页注册的事件接收者（只有打开着的那个会话页）。 */
export interface SessionSink {
  sessionId: string;
  onEvent: (e: SessionEvent) => void;
  onSession: (s: Session) => void;
  onReconnected: () => void;
}

/** 内置浏览器（browser/BrowserModel.ets）挂进来的回调：免得两个模块互相导入。 */
export interface BrowserHook {
  /** 事件流上的 browser_call / browser_cancel（原始 JSON） */
  onMessage: (type: string, json: string) => void;
  /** 登录后、每次连上事件流：上报本机开关 */
  onConnected: () => void;
  /** 退出登录：清掉内存里的授权 */
  onSignedOut: () => void;
}

export class Toast {
  text: string;
  error: boolean;
  id: number;

  constructor(text: string, error: boolean, id: number) {
    this.text = text;
    this.error = error;
    this.id = id;
  }
}

/**
 * 应用状态：登录态、会话 / worker / 模型列表、未读数、事件流、导航栈、窗口尺寸。
 * 界面直接读这里的 @Trace 字段。
 */
@ObservedV2
export class AppModel {
  /** loading / login / changePassword / main */
  @Trace phase: string = 'loading';
  /** 需要解锁（docs/security.md 2.3） */
  @Trace locked: boolean = false;
  @Trace me: Me | null = null;
  @Trace sessions: Session[] = [];
  @Trace sessionsHasMore: boolean = false;
  @Trace sessionsLoading: boolean = false;
  @Trace workers: WorkerInfo[] = [];
  @Trace models: ModelInfo[] = [];
  /** 我能用的智能体（系统的 + 我的） */
  @Trace agents: AgentDef[] = [];
  @Trace notifications: Notification[] = [];
  @Trace unread: number = 0;
  /** connecting / connected / disconnected / locked / unauthorized */
  @Trace connState: string = '';
  @Trace toast: Toast | null = null;
  @Trace windowWidth: number = 400;
  @Trace windowHeight: number = 800;
  @Trace tab: number = Tab.CHAT;
  /** 手机布局：每个标签一个导航栈（第一项是标签首页） */
  @Trace stacks: Route[][] = [[new Route('sessions')], [new Route('workers')], [new Route('tasks')], [new Route('notifications')], [new Route('settings')]];
  /** 宽屏布局：主区的导航栈 */
  @Trace mainStack: Route[] = [new Route('session')];
  /** 平板竖屏（600–1000）时侧边栏浮层是否展开；宽屏时侧边栏是否收起 */
  @Trace sidebarOverlay: boolean = false;
  @Trace sidebarCollapsed: boolean = false;
  /** 宽屏会话页右侧「会话设置」面板 */
  @Trace sessionPanel: boolean = false;
  /** 当前显示的会话页（系统通知判断用） */
  @Trace openSessionId: string = '';
  @Trace serverVersion: string = '';

  api: Api | null = null;
  context: common.UIAbilityContext | null = null;
  foreground: boolean = true;
  appVersion: string = '0.1.0';
  private sink: SessionSink | null = null;
  private toastSeq: number = 0;
  private wasConnected: boolean = false;
  browserHook: BrowserHook | null = null;
  /** 定位（location/LocationModel.ets）：location_call / location_cancel，回调形状同内置浏览器 */
  locationHook: BrowserHook | null = null;

  // ---------------- 布局 ----------------

  /** 手机布局（宽度 < 600） */
  get compact(): boolean {
    return this.windowWidth < 600;
  }

  /** 宽屏（≥ 1000）：侧边栏常驻；600–1000 侧边栏默认收起成浮层 */
  get wide(): boolean {
    return this.windowWidth >= 1000;
  }

  setWindowSize(w: number, h: number): void {
    const wasCompact = this.compact;
    this.windowWidth = w;
    this.windowHeight = h;
    if (wasCompact !== this.compact) {
      this.carryOverNavigation(wasCompact);
      if (theme.listener !== null) {
        theme.listener();
      }
    }
  }

  /** 旋转 / 改窗口跨过 600 断点时：把正在看的页面带到另一种布局。 */
  private carryOverNavigation(wasCompact: boolean): void {
    if (wasCompact) {
      const s = this.stacks[this.tab];
      const top = s[s.length - 1];
      if (this.tab === Tab.CHAT) {
        this.mainStack = top.kind === 'session' ? [new Route('session', top.id, top.arg)] : [new Route('session')];
      } else {
        this.mainStack = s.map((r: Route) => new Route(r.kind, r.id, r.arg));
      }
    } else {
      const top = this.mainStack[this.mainStack.length - 1];
      const stacks = this.stacks.slice();
      if (this.tab === Tab.CHAT) {
        stacks[Tab.CHAT] = top.kind === 'session' && top.id.length > 0 ? [new Route('sessions'), new Route('session', top.id)] : [new Route('sessions')];
      } else {
        stacks[this.tab] = this.mainStack.map((r: Route) => new Route(r.kind, r.id, r.arg));
      }
      this.stacks = stacks;
    }
  }

  toggleSidebar(): void {
    if (this.wide) {
      this.sidebarCollapsed = !this.sidebarCollapsed;
    } else {
      this.sidebarOverlay = !this.sidebarOverlay;
    }
  }

  // ---------------- 提示 ----------------

  showToast(text: string, error: boolean = false): void {
    this.toastSeq++;
    const id = this.toastSeq;
    this.toast = new Toast(text, error, id);
    setTimeout(() => {
      if (this.toast !== null && this.toast.id === id) {
        this.toast = null;
      }
    }, error ? 3500 : 2000);
  }

  showError(e: Object | undefined | null): void {
    const err = apiError(e);
    if (this.handleAuthError(err)) {
      return;
    }
    this.showToast(err.message, true);
  }

  /** unauthorized → 回登录页；locked → 解锁页；password_change_required → 改密码页。处理了返回 true。 */
  handleAuthError(err: ApiError): boolean {
    if (err.code === 'unauthorized') {
      this.signOutLocal();
      this.showToast(err.message.length > 0 ? err.message : '登录已失效，请重新登录', true);
      return true;
    }
    if (err.code === 'locked') {
      this.setLocked();
      return true;
    }
    if (err.code === 'password_change_required') {
      this.phase = 'changePassword';
      return true;
    }
    return false;
  }

  // ---------------- 启动与登录 ----------------

  clientName(): string {
    return 'harmony/' + this.appVersion;
  }

  deviceName(): string {
    const n = deviceInfo.marketName;
    return n && n.length > 0 ? n : deviceInfo.productModel;
  }

  async init(context: common.UIAbilityContext): Promise<void> {
    this.context = context;
    try {
      const b = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      this.appVersion = b.versionName;
    } catch (e) {
      // 用默认版本号
    }
    prefs.load(context);
    theme.mode = prefs.themeMode;
    Notifier.init(context);
    if (prefs.server.length === 0 || prefs.tokenSealed.length === 0) {
      this.phase = 'login';
      return;
    }
    let token = '';
    try {
      token = await openString(prefs.tokenSealed);
    } catch (e) {
      prefs.setTokenSealed('');
      this.phase = 'login';
      return;
    }
    try {
      this.api = new Api(prefs.server, this.clientName());
    } catch (e) {
      this.phase = 'login';
      return;
    }
    this.api.setToken(token);
    await this.afterSignIn(true);
  }

  /** 登录成功或冷启动恢复后：取账号信息、按两步验证模式决定是否锁定、加载数据、连事件流。 */
  async afterSignIn(coldStart: boolean): Promise<void> {
    const api = this.api;
    if (api === null) {
      this.phase = 'login';
      return;
    }
    let me: Me;
    try {
      me = await api.get<Me>('/api/me');
    } catch (e) {
      const err = apiError(e as Object);
      if (err.code === 'unauthorized') {
        this.signOutLocal();
        return;
      }
      // 网络不通：先进主界面，事件流会自动重连
      this.phase = 'main';
      this.showToast(err.message, true);
      this.connect();
      return;
    }
    this.me = me;
    if (me.must_change_password === true) {
      this.phase = 'changePassword';
      return;
    }
    this.phase = 'main';
    if (coldStart && me.security.twofa_mode === 'launch' && me.security.totp_enabled && !me.locked) {
      try {
        await api.post<Object>('/api/auth/lock');
      } catch (e) {
        // 锁不上也不影响：服务器会按闲置时间锁
      }
      this.setLocked();
      return;
    }
    if (me.locked) {
      this.setLocked();
      return;
    }
    this.connect();
    this.loadAll();
    if (this.browserHook !== null) {
      this.browserHook.onConnected();
    }
    if (this.locationHook !== null) {
      this.locationHook.onConnected();
    }
    if (prefs.systemNotify) {
      Notifier.requestPermission();
    }
  }

  /** 第一步：账号密码。返回需要验证码时的票据，或空串表示已登录。 */
  async login(server: string, username: string, password: string): Promise<string> {
    const api = new Api(server, this.clientName());
    const req: LoginReq = { username: username, password: password, device_name: this.deviceName(), platform: 'harmony' };
    const r = await api.post<LoginResult>('/api/auth/login', req);
    prefs.setServer(server);
    prefs.setLastUsername(username);
    if (r.need_totp === true) {
      this.api = api;
      return r.ticket ?? '';
    }
    await this.finishLogin(api, r);
    return '';
  }

  async loginTotp(ticket: string, code: string): Promise<void> {
    const api = this.api;
    if (api === null) {
      throw new ApiError('invalid', 0, '', '请重新登录');
    }
    const req: TotpLoginReq = { ticket: ticket, code: code };
    const r = await api.post<LoginResult>('/api/auth/login/totp', req);
    await this.finishLogin(api, r);
  }

  private async finishLogin(api: Api, r: LoginResult): Promise<void> {
    const token = r.token ?? '';
    if (token.length === 0) {
      throw new ApiError('invalid', 0, '', '服务器没有返回令牌');
    }
    api.setToken(token);
    this.api = api;
    prefs.setTokenSealed(await sealString(token));
    prefs.setBio('', '');
    if (r.must_change_password === true) {
      this.phase = 'changePassword';
      return;
    }
    await this.afterSignIn(false);
  }

  async logout(): Promise<void> {
    if (this.api !== null) {
      try {
        await this.api.post<Object>('/api/auth/logout');
      } catch (e) {
        // 离线也照样退出
      }
    }
    this.signOutLocal();
  }

  /** 清掉本机登录态，回登录页。 */
  signOutLocal(): void {
    if (this.api !== null) {
      this.api.client.disconnectEvents();
      this.api.setToken('');
    }
    prefs.setTokenSealed('');
    if (prefs.bioAlias.length > 0) {
      deleteBiometricKey(prefs.bioAlias);
      prefs.setBio('', '');
    }
    if (this.browserHook !== null) {
      this.browserHook.onSignedOut();
    }
    if (this.locationHook !== null) {
      this.locationHook.onSignedOut();
    }
    this.me = null;
    this.sessions = [];
    this.workers = [];
    this.models = [];
    this.agents = [];
    this.notifications = [];
    this.unread = 0;
    this.locked = false;
    this.resetNavigation();
    this.phase = 'login';
  }

  resetNavigation(): void {
    this.tab = Tab.CHAT;
    this.stacks = [[new Route('sessions')], [new Route('workers')], [new Route('tasks')], [new Route('notifications')], [new Route('settings')]];
    this.mainStack = [new Route('session')];
  }

  // ---------------- 锁定与解锁 ----------------

  setLocked(): void {
    this.locked = true;
    if (this.api !== null) {
      this.api.client.disconnectEvents();
    }
  }

  async onUnlocked(): Promise<void> {
    this.locked = false;
    this.connect();
    this.loadAll();
  }

  /** 回到前台：重连事件流；服务器若已按闲置时间锁定则显示解锁页。 */
  async onForeground(): Promise<void> {
    this.foreground = true;
    if (this.phase !== 'main' || this.api === null || this.locked) {
      return;
    }
    try {
      const me = await this.api.get<Me>('/api/me');
      this.me = me;
      if (me.locked) {
        this.setLocked();
        return;
      }
    } catch (e) {
      const err = apiError(e as Object);
      if (this.handleAuthError(err)) {
        return;
      }
    }
    this.connect();
    this.loadAll();
  }

  onBackground(): void {
    this.foreground = false;
    if (this.api !== null) {
      this.api.client.disconnectEvents();
    }
  }

  // ---------------- 数据 ----------------

  loadAll(): void {
    this.loadSessions(true);
    this.loadWorkers();
    this.loadModels();
    this.loadAgents();
    this.loadNotifications(true);
    this.loadServerInfo();
  }

  async loadServerInfo(): Promise<void> {
    if (this.api === null) {
      return;
    }
    try {
      const info = await this.api.get<Record<string, Object>>('/api/info');
      this.serverVersion = String(info['version'] ?? '');
    } catch (e) {
      // 忽略
    }
  }

  async loadSessions(reset: boolean): Promise<void> {
    if (this.api === null || this.sessionsLoading) {
      return;
    }
    this.sessionsLoading = true;
    try {
      let path = '/api/sessions?limit=50';
      if (!reset && this.sessions.length > 0) {
        path += '&before=' + this.sessions[this.sessions.length - 1].updated_at;
      }
      const list = await this.api.get<Session[]>(path);
      const merged: Session[] = reset ? [] : this.sessions.slice();
      for (const s of list) {
        if (merged.findIndex((x: Session) => x.id === s.id) < 0) {
          merged.push(s);
        }
      }
      this.sessions = sortSessions(merged);
      this.sessionsHasMore = list.length >= 50;
    } catch (e) {
      this.showError(e as Object);
    } finally {
      this.sessionsLoading = false;
    }
  }

  async loadWorkers(): Promise<void> {
    if (this.api === null) {
      return;
    }
    try {
      this.workers = await this.api.get<WorkerInfo[]>('/api/workers');
    } catch (e) {
      this.showError(e as Object);
    }
  }

  async loadModels(): Promise<void> {
    if (this.api === null) {
      return;
    }
    try {
      this.models = await this.api.get<ModelInfo[]>('/api/models');
    } catch (e) {
      // 模型列表取不到时会话页再取
    }
  }

  async loadNotifications(reset: boolean): Promise<void> {
    if (this.api === null) {
      return;
    }
    try {
      let path = '/api/notifications?limit=50';
      if (!reset && this.notifications.length > 0) {
        path += '&before=' + this.notifications[this.notifications.length - 1].created_at;
      }
      const r = await this.api.get<NotificationList>(path);
      this.notifications = reset ? r.items : this.notifications.concat(r.items);
      this.unread = r.unread;
    } catch (e) {
      // 忽略
    }
  }

  async loadAgents(): Promise<void> {
    if (this.api === null) {
      return;
    }
    try {
      this.agents = await this.api.get<AgentDef[]>('/api/agents');
    } catch (e) {
      // 老服务器没有智能体接口：当没有
    }
  }

  agentById(id: string | null | undefined): AgentDef | undefined {
    if (id === null || id === undefined || id.length === 0) {
      return undefined;
    }
    return this.agents.find((a: AgentDef) => a.id === id);
  }

  workerById(id: string): WorkerInfo | undefined {
    return this.workers.find((w: WorkerInfo) => w.id === id);
  }

  workerName(id: string): string {
    const w = this.workerById(id);
    return w !== undefined ? w.name : '未知 Worker';
  }

  modelOf(providerId: string, modelId: string): ModelInfo | undefined {
    return this.models.find((m: ModelInfo) => m.provider_id === providerId && m.model_id === modelId);
  }

  upsertSession(s: Session): void {
    const list = this.sessions.filter((x: Session) => x.id !== s.id);
    list.push(s);
    this.sessions = sortSessions(list);
  }

  removeSession(id: string): void {
    this.sessions = this.sessions.filter((x: Session) => x.id !== id);
  }

  async deleteSession(id: string): Promise<void> {
    if (this.api === null) {
      return;
    }
    try {
      await this.api.del('/api/sessions/' + enc(id));
      this.removeSession(id);
      this.closeSessionPage(id);
    } catch (e) {
      this.showError(e as Object);
    }
  }

  // ---------------- 事件流 ----------------

  connect(): void {
    const api = this.api;
    if (api === null) {
      return;
    }
    api.client.connectEvents((json: string) => this.onWsMessage(json), (state: string) => this.onWsState(state));
  }

  registerSink(sink: SessionSink | null): void {
    this.sink = sink;
    if (sink !== null && this.api !== null) {
      this.api.client.subscribe(sink.sessionId);
    }
  }

  unregisterSink(sessionId: string): void {
    if (this.sink !== null && this.sink.sessionId === sessionId) {
      this.sink = null;
    }
    if (this.api !== null && sessionId.length > 0) {
      this.api.client.unsubscribe(sessionId);
    }
  }

  private onWsState(state: string): void {
    this.connState = state;
    if (state === 'locked') {
      this.setLocked();
    } else if (state === 'unauthorized') {
      if (this.phase === 'main') {
        this.signOutLocal();
        this.showToast('登录已失效，请重新登录', true);
      }
    } else if (state === 'connected') {
      if (this.wasConnected) {
        // 重连后：列表与打开着的会话整体刷新
        this.loadSessions(true);
        this.loadWorkers();
        if (this.sink !== null) {
          this.sink.onReconnected();
        }
      }
      this.wasConnected = true;
      if (this.browserHook !== null) {
        this.browserHook.onConnected();
      }
      if (this.locationHook !== null) {
        this.locationHook.onConnected();
      }
    }
  }

  private onWsMessage(json: string): void {
    let m: WsMessage;
    try {
      m = JSON.parse(json) as WsMessage;
    } catch (e) {
      return;
    }
    switch (m.type) {
      case 'hello':
        this.unread = m.unread ?? this.unread;
        break;
      case 'event':
        if (this.sink !== null && m.event !== undefined && m.session_id === this.sink.sessionId) {
          this.sink.onEvent(m.event);
        }
        break;
      case 'session':
        if (m.session !== undefined) {
          this.upsertSession(m.session);
          if (this.sink !== null && this.sink.sessionId === m.session.id) {
            this.sink.onSession(m.session);
          }
        }
        break;
      case 'session_deleted':
        if (m.session_id !== undefined) {
          this.removeSession(m.session_id);
          this.closeSessionPage(m.session_id);
        }
        break;
      case 'worker':
        if (m.worker !== undefined) {
          const w = m.worker;
          const list = this.workers.filter((x: WorkerInfo) => x.id !== w.id);
          list.push(w);
          list.sort((a: WorkerInfo, b: WorkerInfo) => a.name.localeCompare(b.name));
          this.workers = list;
        }
        break;
      case 'notification':
        if (m.notification !== undefined) {
          this.onNotification(m.notification);
        }
        break;
      case 'browser_call':
      case 'browser_cancel':
        if (this.browserHook !== null) {
          this.browserHook.onMessage(m.type, json);
        }
        break;
      case 'location_call':
      case 'location_cancel':
        if (this.locationHook !== null) {
          this.locationHook.onMessage(m.type, json);
        }
        break;
      default:
        break;
    }
  }

  private onNotification(n: Notification): void {
    this.notifications = [n].concat(this.notifications.filter((x: Notification) => x.id !== n.id));
    if (!n.read) {
      this.unread++;
    }
    const sid = n.session_id ?? '';
    const viewing = this.foreground && sid.length > 0 && this.openSessionId === sid;
    if (!viewing && prefs.systemNotify) {
      Notifier.publish(n);
    }
  }

  async markRead(ids: string[], all: boolean): Promise<void> {
    if (this.api === null) {
      return;
    }
    try {
      if (all) {
        await this.api.post<Object>('/api/notifications/read', new ReadAll());
        this.notifications = this.notifications.map((n: Notification) => withRead(n));
        this.unread = 0;
      } else {
        await this.api.post<Object>('/api/notifications/read', new ReadIds(ids));
        let dec = 0;
        this.notifications = this.notifications.map((n: Notification) => {
          if (ids.includes(n.id) && !n.read) {
            dec++;
            return withRead(n);
          }
          return n;
        });
        this.unread = Math.max(0, this.unread - dec);
      }
    } catch (e) {
      this.showError(e as Object);
    }
  }

  // ---------------- 导航 ----------------

  /** 当前可见的导航栈。 */
  currentStack(): Route[] {
    return this.compact ? this.stacks[this.tab] : this.mainStack;
  }

  push(r: Route): void {
    if (this.compact) {
      const stacks = this.stacks.slice();
      stacks[this.tab] = stacks[this.tab].concat([r]);
      this.stacks = stacks;
    } else {
      this.mainStack = this.mainStack.concat([r]);
    }
  }

  pop(): boolean {
    if (this.compact) {
      const s = this.stacks[this.tab];
      if (s.length <= 1) {
        return false;
      }
      const stacks = this.stacks.slice();
      stacks[this.tab] = s.slice(0, s.length - 1);
      this.stacks = stacks;
      return true;
    }
    if (this.mainStack.length <= 1) {
      return false;
    }
    this.mainStack = this.mainStack.slice(0, this.mainStack.length - 1);
    return true;
  }

  /** 宽屏侧边栏入口 / 手机标签：切到某个首页。 */
  goRoot(tab: number): void {
    if (this.compact) {
      if (this.tab === tab) {
        const stacks = this.stacks.slice();
        stacks[tab] = [stacks[tab][0]];
        this.stacks = stacks;
      }
      this.tab = tab;
    } else {
      this.tab = tab;
      this.mainStack = [new Route(tab === Tab.CHAT ? 'session' : TAB_ROOTS[tab])];
      this.sidebarOverlay = false;
    }
  }

  openSession(id: string): void {
    if (this.compact) {
      const stacks = this.stacks.slice();
      stacks[Tab.CHAT] = [stacks[Tab.CHAT][0], new Route('session', id)];
      this.stacks = stacks;
      this.tab = Tab.CHAT;
    } else {
      this.tab = Tab.CHAT;
      this.mainStack = [new Route('session', id)];
      this.sidebarOverlay = false;
    }
  }

  /** 新会话（可预先引用 worker、选好智能体）。 */
  newSession(workers: string = '', agentId: string = ''): void {
    if (this.compact) {
      const stacks = this.stacks.slice();
      stacks[Tab.CHAT] = [stacks[Tab.CHAT][0], new Route('session', '', workers, agentId)];
      this.stacks = stacks;
      this.tab = Tab.CHAT;
    } else {
      this.tab = Tab.CHAT;
      this.mainStack = [new Route('session', '', workers, agentId)];
      this.sidebarOverlay = false;
    }
  }

  /** 新会话页建好会话后：把路由换成这个会话（不重建页面时由页面自己处理）。 */
  replaceTopSession(id: string): void {
    if (this.compact) {
      const s = this.stacks[Tab.CHAT];
      const top = s[s.length - 1];
      if (top.kind === 'session') {
        top.id = id;
      }
    } else {
      const top = this.mainStack[this.mainStack.length - 1];
      if (top.kind === 'session') {
        top.id = id;
      }
    }
  }

  private closeSessionPage(id: string): void {
    if (this.compact) {
      const s = this.stacks[Tab.CHAT];
      if (s.length > 1 && s[s.length - 1].kind === 'session' && s[s.length - 1].id === id) {
        this.pop();
      }
    } else if (this.mainStack.length > 0 && this.mainStack[0].kind === 'session' && this.mainStack[0].id === id) {
      this.mainStack = [new Route('session')];
    }
  }

  /** 点系统通知打开会话。 */
  openFromNotification(sessionId: string): void {
    if (this.phase === 'main' && sessionId.length > 0) {
      this.openSession(sessionId);
    }
  }
}

class ReadAll {
  all: boolean = true;
}

class ReadIds {
  ids: string[];

  constructor(ids: string[]) {
    this.ids = ids;
  }
}

function withRead(n: Notification): Notification {
  const c: Notification = {
    id: n.id, kind: n.kind, title: n.title, body: n.body, session_id: n.session_id, task_id: n.task_id,
    read: true, created_at: n.created_at
  };
  return c;
}

/** 置顶的在前，再按更新时间倒序。 */
export function sortSessions(list: Session[]): Session[] {
  return list.sort((a: Session, b: Session) => {
    if (a.pinned !== b.pinned) {
      return a.pinned ? -1 : 1;
    }
    return b.updated_at - a.updated_at;
  });
}

export const app: AppModel = new AppModel();

export { errorText };
