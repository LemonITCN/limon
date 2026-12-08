import { webview } from '@kit.ArkWeb';
import { app, SessionSink } from '../../model/AppModel';
import { prefs } from '../../model/Prefs';
import {
  AgentDef, AttachmentInfo, ConfirmReq, SecretAnswer, FileRef, McpServer, PatchMemoryFlags, PatchWebSearch, PatchReasoningEffort, Message, ModelInfo, ModelRef, NewSessionReq, PatchDisabledMcp, PatchModel, PatchPermission,
  PatchTitle, PatchWorkers, SendMessageReq, Session, SessionEvent, UiAnswerReq, uiAnswerPath, UploadResp, WorkerInfo
} from '../../model/Types';
import { enc, errorText } from '../../core/Api';
import { b64, fromB64 } from '../../core/Secure';
import { copyText, dataUrl, fileNameOf, mimeOf, openLink, pickFiles, pickPhotos, readUri, saveBytes, saveImageToAlbum, takePhoto, uriSize } from '../../core/Files';
import { PERMISSIONS, PermissionOption, permissionOf, osIcon } from '../../core/Format';
import { theme, Type, Metrics } from '../../theme/Theme';
import { Lucide } from '../../theme/Lucide';
import { AgentBadge, Icon, IconButton, Mascot } from '../../components/Icon';
import { EmptyState, StatusDot, TopBar } from '../../components/Controls';
import { agentColorHex, agentIconPath } from '../../theme/AgentStyle';
import { FsBrowser } from './FsBrowser';
import { askText, confirmDialog } from '../../components/Dialogs';
import { leadingIcon } from '../main/Nav';
import { browser } from '../../browser/BrowserModel';
import { BrowserChatBar } from '../../browser/BrowserView';

/** 渲染器发来的消息（docs/renderer.md「网页 → 宿主」）。 */
interface HostMsg {
  type: string;
  id?: string;
  thumb?: boolean;
  name?: string;
  /** saveImage：图片类型与 base64 数据 */
  mime?: string;
  data?: string;
  approve?: boolean;
  text?: string;
  url?: string;
  atBottom?: boolean;
  /** uiAnswer：交互组件的作答内容（任意 JSON，原样转发给服务器） */
  value?: Object | null;
  /** confirm：选项卡片的选择（once / session / always / deny 等），没有选项时不带 */
  choice?: string;
  /** secret：填写登录信息卡片的作答，原样作为 /secret 的请求体 */
  answer?: SecretAnswer;
}

/** javaScriptProxy 注册的对象：window.limonHarmony.postMessage(json)。 */
class Bridge {
  handler: (s: string) => void;

  constructor(handler: (s: string) => void) {
    this.handler = handler;
  }

  postMessage(s: string): void {
    this.handler(s);
  }
}

class ThemeArg {
  dark: boolean;
  platform: string = 'harmony';
  fontSize: number = 15;
  compact: boolean;

  constructor(dark: boolean, compact: boolean) {
    this.dark = dark;
    this.compact = compact;
  }
}

/** 渲染器 setAssistant 的参数：默认智能体只传名字（显示柠檬宝宝），自定义智能体带颜色名（显示首字色块）。 */
class AssistantArg {
  name: string;
  color?: string;

  constructor(name: string, color?: string) {
    this.name = name;
    this.color = color;
  }
}

/** 输入框上方的待发附件。 */
@ObservedV2
class Pending {
  key: string;
  uri: string;
  name: string;
  mime: string;
  @Trace id: string = '';
  @Trace failed: boolean = false;
  /** 上传进度 0–1 */
  @Trace progress: number = 0;

  constructor(key: string, uri: string, name: string, mime: string) {
    this.key = key;
    this.uri = uri;
    this.name = name;
    this.mime = mime;
  }
}

class McpGroup {
  title: string;
  items: McpServer[];

  constructor(title: string, items: McpServer[]) {
    this.title = title;
    this.items = items;
  }
}

class ModelGroup {
  provider: string;
  items: ModelInfo[];

  constructor(provider: string, items: ModelInfo[]) {
    this.provider = provider;
    this.items = items;
  }
}

/** 客户端只挡明显过大的（服务器上限默认 100 MB、最大 1024 MB，超了由服务器报错） */
const MAX_ATTACHMENT: number = 1024 * 1024 * 1024;
const PAGE: number = 100;

/**
 * 会话页（docs/ui.md 3.6）：顶栏、对话区（ArkWeb 加载 rawfile/renderer.html）、原生输入区。
 * sessionId 为空是新会话：第一次发送时才建会话。
 */
@ComponentV2
export struct SessionView {
  @Param sessionId: string = '';
  /** 新会话预先引用的 worker（逗号分隔） */
  @Param presetWorkers: string = '';
  /** 新会话预选的智能体 */
  @Param presetAgent: string = '';
  @Param isRoot: boolean = false;
  @Local agentId: string = '';
  @Local useMemory: boolean = true;
  @Local contributeMemory: boolean = true;
  @Local webSearch: boolean = true;
  /** 思考等级（空 = 模型默认） */
  @Local reasoningEffort: string = '';
  @Local refs: FileRef[] = [];
  @Local deliverOn: boolean = false;
  @Local deliverWorker: string = '';
  @Local hasMore: boolean = false;

  @Local sid: string = '';
  @Local session: Session | null = null;
  @Local workers: string[] = [];
  @Local modelKey: string = '';
  @Local permission: string = 'confirm';
  @Local disabledMcp: string[] = [];
  @Local mcpList: McpServer[] = [];
  @Local text: string = '';
  @Local pending: Pending[] = [];
  @Local running: boolean = false;
  @Local webReady: boolean = false;
  @Local sheet: string = '';
  @Local sending: boolean = false;
  @Local hasMessages: boolean = false;

  private controller: webview.WebviewController = new webview.WebviewController();
  private bridge: Bridge = new Bridge((s: string) => this.onWebMessage(s));
  private messages: Message[] = [];
  private pendingSeq: number = 0;
  private loaded: boolean = false;
  /** 上次交给渲染器的回复者（相同就不再调用，免得整页重绘） */
  private assistantSent: string = '';
  private agentsRequested: boolean = false;

  aboutToAppear(): void {
    this.sid = this.sessionId;
    if (this.sid.length === 0) {
      this.workers = this.presetWorkers.length > 0 ? this.presetWorkers.split(',') : prefs.lastWorkers.filter((id: string) => app.workerById(id) !== undefined);
      this.permission = prefs.lastPermission;
      this.modelKey = this.defaultModelKey();
      if (this.presetAgent.length > 0) {
        this.applyAgent(app.agentById(this.presetAgent) ?? null);
      }
      this.loadMcp();
      if (app.agents.length === 0) {
        app.loadAgents().then(() => {
          if (this.presetAgent.length > 0 && this.agentId.length === 0) {
            this.applyAgent(app.agentById(this.presetAgent) ?? null);
          }
        });
      }
      if (app.models.length === 0) {
        app.loadModels().then(() => {
          if (this.modelKey.length === 0) {
            this.modelKey = this.defaultModelKey();
          }
        });
      }
    } else {
      const s = app.sessions.find((x: Session) => x.id === this.sid);
      if (s !== undefined) {
        this.applySession(s);
      }
      this.registerSink();
      this.loadSession();
    }
    app.openSessionId = this.sid;
    theme.listener = () => this.pushTheme();
  }

  aboutToDisappear(): void {
    app.unregisterSink(this.sid);
    if (app.openSessionId === this.sid) {
      app.openSessionId = '';
    }
    theme.listener = null;
  }

  // ---------------- 数据 ----------------

  private defaultModelKey(): string {
    if (prefs.lastModel.length > 0 && app.models.find((m: ModelInfo) => modelKey(m) === prefs.lastModel) !== undefined) {
      return prefs.lastModel;
    }
    return app.models.length > 0 ? modelKey(app.models[0]) : prefs.lastModel;
  }

  private modelRef(): ModelRef {
    const i = this.modelKey.indexOf('|');
    const r: ModelRef = { provider_id: this.modelKey.substring(0, i), model_id: this.modelKey.substring(i + 1) };
    return r;
  }

  private modelName(): string {
    const m = app.models.find((x: ModelInfo) => modelKey(x) === this.modelKey);
    if (m !== undefined) {
      return m.name.length > 0 ? m.name : m.model_id;
    }
    const i = this.modelKey.indexOf('|');
    return i >= 0 ? this.modelKey.substring(i + 1) : '选择模型';
  }

  private applySession(s: Session): void {
    this.session = s;
    this.agentId = s.agent_id ?? '';
    this.useMemory = s.use_memory !== false;
    this.contributeMemory = s.contribute_memory !== false;
    this.webSearch = s.web_search !== false;
    this.reasoningEffort = s.reasoning_effort ?? '';
    this.workers = s.workers;
    this.modelKey = s.model.provider_id + '|' + s.model.model_id;
    this.permission = s.permission;
    this.disabledMcp = s.disabled_mcp;
    this.pushAssistant();
    const run = s.status === 'running' || s.status === 'waiting_confirm';
    if (run !== this.running) {
      this.running = run;
      this.js('setBusy', [JSON.stringify(run)]);
    }
  }

  private registerSink(): void {
    const sink: SessionSink = {
      sessionId: this.sid,
      onEvent: (e: SessionEvent) => this.onEvent(e),
      onSession: (s: Session) => this.applySession(s),
      onReconnected: () => this.loadSession()
    };
    app.registerSink(sink);
  }

  private async loadSession(): Promise<void> {
    const api = app.api;
    if (api === null || this.sid.length === 0) {
      return;
    }
    try {
      const s = await api.get<Session>('/api/sessions/' + enc(this.sid));
      this.applySession(s);
      app.upsertSession(s);
      // 先取最新一页，往上滚到顶再按 before_seq 往前翻
      const all = await api.get<Message[]>('/api/sessions/' + enc(this.sid) + '/messages?before_seq=9007199254740991&limit=' + PAGE);
      this.hasMore = all.length >= PAGE;
      this.messages = all;
      this.hasMessages = all.length > 0;
      this.loaded = true;
      this.sendInitial();
      this.loadMcp();
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private async loadMcp(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      if (this.sid.length > 0) {
        this.mcpList = await api.get<McpServer[]>('/api/sessions/' + enc(this.sid) + '/mcp');
      } else {
        let list = await api.get<McpServer[]>('/api/mcp');
        for (const w of this.workers) {
          try {
            list = list.concat(await api.get<McpServer[]>('/api/workers/' + enc(w) + '/mcp'));
          } catch (e) {
            // worker 离线等：跳过
          }
        }
        this.mcpList = list;
      }
    } catch (e) {
      // MCP 列表取不到不影响对话
    }
  }

  private mcpEnabled(m: McpServer): boolean {
    if (!m.enabled) {
      return false;
    }
    return !this.disabledMcp.includes(m.id);
  }

  private mcpGroups(): McpGroup[] {
    const groups: McpGroup[] = [];
    const server = this.mcpList.filter((m: McpServer) => m.scope !== 'worker');
    if (server.length > 0) {
      groups.push(new McpGroup('服务器', server));
    }
    for (const w of this.workers) {
      const items = this.mcpList.filter((m: McpServer) => m.scope === 'worker' && m.worker_id === w);
      if (items.length > 0) {
        groups.push(new McpGroup(app.workerName(w), items));
      }
    }
    return groups;
  }

  private enabledMcpCount(): number {
    return this.mcpList.filter((m: McpServer) => this.mcpEnabled(m) && (m.scope !== 'worker' || this.workers.includes(m.worker_id ?? ''))).length;
  }

  private modelGroups(): ModelGroup[] {
    const groups: ModelGroup[] = [];
    for (const m of app.models) {
      let g = groups.find((x: ModelGroup) => x.provider === m.provider_name);
      if (g === undefined) {
        g = new ModelGroup(m.provider_name, []);
        groups.push(g);
      }
      g.items.push(m);
    }
    return groups;
  }

  // ---------------- 渲染器 ----------------

  private js(method: string, args: string[]): void {
    if (!this.webReady) {
      return;
    }
    try {
      this.controller.runJavaScript('window.limon && window.limon.' + method + '(' + args.join(',') + ')');
    } catch (e) {
      // 网页还没好
    }
  }

  private pushTheme(): void {
    this.js('setTheme', [JSON.stringify(new ThemeArg(theme.dark, app.compact))]);
  }

  /** 告诉渲染器回复者是谁（docs/renderer.md setAssistant）：打开会话、拿到会话或智能体信息、新会话换智能体时调用。 */
  private pushAssistant(): void {
    if (!this.webReady) {
      return;
    }
    const a = this.currentAgent();
    if (this.agentId.length > 0 && a === undefined) {
      // 会话属于自定义智能体但列表还没取到：取到后再设；智能体已删除时渲染器保持默认
      if (app.agents.length === 0 && !this.agentsRequested) {
        this.agentsRequested = true;
        app.loadAgents().then(() => { this.pushAssistant(); });
      }
      return;
    }
    const arg = a !== undefined ? new AssistantArg(a.name, a.color.length > 0 ? a.color : 'lemon') : new AssistantArg('Limon');
    const json = JSON.stringify(arg);
    if (json === this.assistantSent) {
      return;
    }
    this.assistantSent = json;
    this.js('setAssistant', [json]);
  }

  private pushWorkers(): void {
    const map: Record<string, string> = {};
    for (const w of app.workers) {
      map[w.id] = w.name;
    }
    this.js('setWorkers', [JSON.stringify(map)]);
  }

  /** 网页就绪且消息已取到时，整体交给渲染器。 */
  private sendInitial(): void {
    if (!this.webReady) {
      return;
    }
    this.pushTheme();
    this.pushWorkers();
    this.assistantSent = '';
    this.pushAssistant();
    if (this.sid.length === 0) {
      this.js('clear', []);
      return;
    }
    if (!this.loaded) {
      return;
    }
    this.js('setMessages', [JSON.stringify(this.messages), JSON.stringify(this.hasMore)]);
    const pc = this.session !== null ? (this.session.pending_confirm ?? null) : null;
    this.js('setPendingConfirm', [JSON.stringify(pc)]);
    this.js('setBusy', [JSON.stringify(this.running)]);
    this.js('scrollToBottom', []);
  }

  private onEvent(e: SessionEvent): void {
    if (e.kind === 'message' && e.message !== undefined) {
      const m = e.message;
      this.upsertLocal(m);
      this.js('upsertMessage', [JSON.stringify(m)]);
      return;
    }
    if (e.kind === 'run_started') {
      this.running = true;
    } else if (e.kind === 'run_finished') {
      this.running = false;
    }
    this.js('event', [JSON.stringify(e)]);
  }

  private upsertLocal(m: Message): void {
    const i = this.messages.findIndex((x: Message) => x.id === m.id);
    if (i >= 0) {
      this.messages[i] = m;
    } else {
      this.messages.push(m);
    }
    this.hasMessages = true;
  }

  private onWebMessage(s: string): void {
    let m: HostMsg;
    try {
      m = JSON.parse(s) as HostMsg;
    } catch (e) {
      return;
    }
    switch (m.type) {
      case 'ready':
        this.webReady = true;
        this.sendInitial();
        break;
      case 'needImage':
        this.loadImage(m.id ?? '', m.thumb === true);
        break;
      case 'needMedia':
        this.loadMedia(m.id ?? '');
        break;
      case 'saveImage':
        this.saveImage(m.name ?? '', m.mime ?? '', m.data ?? '');
        break;
      case 'confirm':
        this.confirm(m.id ?? '', m.approve === true, m.choice);
        break;
      case 'secret':
        if (m.answer !== undefined && m.answer !== null) {
          this.secret(m.answer);
        }
        break;
      case 'uiAnswer':
        this.uiAnswer(m.id ?? '', m.value ?? null);
        break;
      case 'retry':
        this.retry();
        break;
      case 'copy':
        copyText(m.text ?? '');
        app.showToast('已复制');
        break;
      case 'openLink':
        if (app.context !== null) {
          openLink(app.context, m.url ?? '');
        }
        break;
      case 'download':
        this.download(m.id ?? '', m.name ?? '');
        break;
      case 'loadMore':
        this.loadMore();
        break;
      default:
        // scrolled：网页自己有「回到底部」
        break;
    }
  }

  private loadingMore: boolean = false;

  private async loadMore(): Promise<void> {
    const api = app.api;
    if (api === null || this.sid.length === 0 || !this.hasMore || this.loadingMore || this.messages.length === 0) {
      return;
    }
    this.loadingMore = true;
    try {
      const list = await api.get<Message[]>('/api/sessions/' + enc(this.sid) + '/messages?before_seq=' + this.messages[0].seq + '&limit=' + PAGE);
      this.hasMore = list.length >= PAGE;
      this.messages = list.concat(this.messages);
      this.js('prependMessages', [JSON.stringify(list), JSON.stringify(this.hasMore)]);
    } catch (e) {
      app.showError(e as Object);
    } finally {
      this.loadingMore = false;
    }
  }

  private async loadImage(id: string, thumb: boolean): Promise<void> {
    const api = app.api;
    if (api === null || id.length === 0) {
      return;
    }
    try {
      const data = await api.download('/api/attachments/' + enc(id) + (thumb ? '?thumb=1' : ''));
      this.js('setImage', [JSON.stringify(id), JSON.stringify(dataUrl(sniffMime(data), b64(data)))]);
    } catch (e) {
      // 图片取不到：渲染器保持占位
    }
  }

  /** 查看器要播放的视频（docs/renderer.md needMedia）：整个下载后按 1 MB 一块依次送回，不缓存。 */
  private async loadMedia(id: string): Promise<void> {
    const api = app.api;
    if (id.length === 0) {
      return;
    }
    if (api === null) {
      this.js('mediaFailed', [JSON.stringify(id), JSON.stringify('没有连接服务器')]);
      return;
    }
    let data: Uint8Array;
    try {
      data = await api.download('/api/attachments/' + enc(id));
    } catch (e) {
      this.js('mediaFailed', [JSON.stringify(id), JSON.stringify(errorText(e as Object))]);
      return;
    }
    const CHUNK = 1024 * 1024;
    if (data.byteLength === 0) {
      await this.jsAwait('mediaChunk', [JSON.stringify(id), JSON.stringify(''), 'true']);
      return;
    }
    for (let off = 0; off < data.byteLength; off += CHUNK) {
      const end = Math.min(off + CHUNK, data.byteLength);
      const ok = await this.jsAwait('mediaChunk',
        [JSON.stringify(id), JSON.stringify(b64(data.subarray(off, end))), end >= data.byteLength ? 'true' : 'false']);
      if (!ok) {
        return;
      }
    }
  }

  /** 按顺序调渲染器方法（等上一次执行完再发下一次），返回是否发出去了。 */
  private async jsAwait(method: string, args: string[]): Promise<boolean> {
    if (!this.webReady) {
      return false;
    }
    try {
      await this.controller.runJavaScript('window.limon && window.limon.' + method + '(' + args.join(',') + ')');
      return true;
    } catch (e) {
      return false;
    }
  }

  /** 查看器里保存网页生成的图片（SVG、流程图转成的 PNG）：先存相册（系统弹框确认），不可用时走保存对话框。 */
  private async saveImage(name: string, mime: string, data: string): Promise<void> {
    const ctx = app.context;
    if (ctx === null || data.length === 0) {
      return;
    }
    let bytes: Uint8Array;
    try {
      bytes = fromB64(data);
    } catch (e) {
      app.showToast('保存失败', true);
      return;
    }
    const fileName = name.length > 0 ? name : 'image.png';
    try {
      if (await saveImageToAlbum(ctx, fileName, mime, bytes)) {
        app.showToast('已保存到相册');
      }
      return;
    } catch (e) {
      // 相册弹框不可用：走保存对话框
    }
    try {
      if (await saveBytes(ctx, fileName, bytes)) {
        app.showToast('已保存');
      }
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private async download(id: string, name: string): Promise<void> {
    const api = app.api;
    const ctx = app.context;
    if (api === null || ctx === null || id.length === 0) {
      return;
    }
    try {
      const data = await api.download('/api/attachments/' + enc(id));
      if (await saveBytes(ctx, name.length > 0 ? name : 'file', data)) {
        app.showToast('已保存');
      }
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private async confirm(id: string, approve: boolean, choice?: string): Promise<void> {
    const api = app.api;
    if (api === null || this.sid.length === 0) {
      return;
    }
    try {
      const req: ConfirmReq = { confirm_id: id, approve: approve };
      if (choice !== undefined && choice !== null && choice.length > 0) {
        req.choice = choice;
      }
      await api.post<Object>('/api/sessions/' + enc(this.sid) + '/confirm', req);
    } catch (e) {
      app.showError(e as Object);
    }
  }

  /** 「填写登录信息」卡片提交（docs/worker-browser.md 3.4）。answer 含密码：只经内存转发，不写日志。 */
  private async secret(answer: SecretAnswer): Promise<void> {
    const api = app.api;
    if (api === null || this.sid.length === 0) {
      return;
    }
    try {
      await api.post<Object>('/api/sessions/' + enc(this.sid) + '/secret', answer);
    } catch (e) {
      app.showError(e as Object);
    }
  }

  /**
   * 交互组件作答（docs/renderer.md uiAnswer）。成功后不用做别的：服务器会推来带 answer 的组件消息
   * 与用户消息，照常 upsertMessage；失败时告诉渲染器，组件恢复可操作并显示原因。
   */
  private async uiAnswer(id: string, value: Object | null): Promise<void> {
    if (id.length === 0) {
      return;
    }
    const api = app.api;
    if (api === null || this.sid.length === 0) {
      this.uiAnswerFailed(id, '还没连上服务器');
      return;
    }
    try {
      await api.post<Object>(uiAnswerPath(this.sid, id), new UiAnswerReq(value));
    } catch (e) {
      this.uiAnswerFailed(id, errorText(e as Object));
    }
  }

  private uiAnswerFailed(id: string, reason: string): void {
    this.js('uiAnswerFailed', [JSON.stringify(id), JSON.stringify(reason.length > 0 ? reason : '提交失败')]);
  }

  private async retry(): Promise<void> {
    for (let i = this.messages.length - 1; i >= 0; i--) {
      const m = this.messages[i];
      if (m.role === 'user') {
        await this.postMessage(m.text, m.attachments.map((a: AttachmentInfo) => a.id), m.refs ?? [], '');
        return;
      }
    }
  }

  // ---------------- 发送 ----------------

  private canSend(): boolean {
    const uploading = this.pending.some((p: Pending) => p.id.length === 0 && !p.failed);
    const hasAtt = this.pending.some((p: Pending) => p.id.length > 0);
    return !this.sending && !uploading && (this.text.trim().length > 0 || hasAtt) && this.modelKey.length > 0;
  }

  /** 新会话第一次发送：先建会话。 */
  private async ensureSession(): Promise<boolean> {
    const api = app.api;
    if (api === null) {
      return false;
    }
    if (this.sid.length > 0) {
      return true;
    }
    const req: NewSessionReq = {
      model: this.modelRef(),
      permission: this.permission,
      workers: this.computerAllowed() ? this.workers : [],
      disabled_mcp: this.disabledMcp,
      use_memory: this.useMemory,
      contribute_memory: this.contributeMemory,
      web_search: this.webSearch
    };
    if (this.reasoningEffort.length > 0) {
      req.reasoning_effort = this.reasoningEffort;
    }
    if (this.agentId.length > 0) {
      req.agent_id = this.agentId;
    }
    const s = await api.post<Session>('/api/sessions', req);
    this.sid = s.id;
    this.loaded = true;
    app.upsertSession(s);
    app.replaceTopSession(s.id);
    app.openSessionId = s.id;
    this.applySession(s);
    this.registerSink();
    prefs.setLastModel(this.modelKey);
    prefs.setLastWorkers(this.workers);
    prefs.setLastPermission(this.permission);
    this.loadMcp();
    return true;
  }

  private async send(): Promise<void> {
    if (!this.canSend()) {
      return;
    }
    this.sending = true;
    const text = this.text.trim();
    const ids = this.pending.filter((p: Pending) => p.id.length > 0).map((p: Pending) => p.id);
    const refs = this.refs;
    const deliver = this.deliverOn && ids.length > 0 && this.deliverTarget().length > 0 ? this.deliverTarget() : '';
    try {
      if (!(await this.ensureSession())) {
        return;
      }
      this.text = '';
      this.pending = [];
      this.refs = [];
      this.deliverOn = false;
      await this.postMessage(text, ids, refs, deliver);
    } catch (e) {
      app.showError(e as Object);
    } finally {
      this.sending = false;
    }
  }

  private async postMessage(text: string, attachments: string[], refs: FileRef[], deliver: string): Promise<void> {
    const api = app.api;
    if (api === null || this.sid.length === 0) {
      return;
    }
    try {
      const req: SendMessageReq = { text: text, attachments: attachments, refs: refs };
      if (deliver.length > 0) {
        req.deliver_worker = deliver;
      }
      const m = await api.post<Message>('/api/sessions/' + enc(this.sid) + '/messages', req);
      this.upsertLocal(m);
      this.js('upsertMessage', [JSON.stringify(m)]);
      this.js('scrollToBottom', []);
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private async stop(): Promise<void> {
    const api = app.api;
    if (api === null || this.sid.length === 0) {
      return;
    }
    try {
      await api.post<Object>('/api/sessions/' + enc(this.sid) + '/cancel');
    } catch (e) {
      app.showError(e as Object);
    }
  }

  // ---------------- 附件 ----------------

  private async attach(kind: string): Promise<void> {
    const ctx = app.context;
    if (ctx === null) {
      return;
    }
    let uris: string[] = [];
    try {
      if (kind === 'photo') {
        uris = await pickPhotos(9);
      } else if (kind === 'camera') {
        const u = await takePhoto(ctx);
        if (u.length > 0) {
          uris = [u];
        }
      } else {
        uris = await pickFiles(ctx, 9);
      }
    } catch (e) {
      return;
    }
    for (const uri of uris) {
      this.uploadOne(uri, kind === 'camera');
    }
  }

  private async uploadOne(uri: string, camera: boolean): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    let name = fileNameOf(uri);
    if (camera || name.indexOf('.') < 0) {
      name = camera ? 'photo-' + Date.now() + '.jpg' : name;
    }
    this.pendingSeq++;
    const p = new Pending('p' + this.pendingSeq, uri, name, mimeOf(name));
    this.pending = this.pending.concat([p]);
    try {
      if (uriSize(uri) > MAX_ATTACHMENT) {
        throw new Error('文件太大');
      }
      const data = readUri(uri);
      const total = Math.max(1, data.length);
      const r = JSON.parse(await api.uploadProgress(name, p.mime, data, (sent: number) => {
        p.progress = Math.min(1, sent / total);
      })) as UploadResp;
      p.id = r.id;
    } catch (e) {
      p.failed = true;
      app.showToast(errorText(e as Object), true);
    }
  }

  private removePending(key: string): void {
    this.pending = this.pending.filter((p: Pending) => p.key !== key);
  }

  // ---------------- 智能体、记忆、引用 ----------------

  private currentAgent(): AgentDef | undefined {
    return app.agentById(this.agentId);
  }

  /** 智能体关闭了「操作电脑」：不显示 worker 标签行、不引用 worker。 */
  private computerAllowed(): boolean {
    const a = this.currentAgent();
    return a === undefined || a.capabilities.computer;
  }

  /** 服务器配了搜索服务、当前智能体允许联网时才显示联网搜索开关。 */
  private webSearchShown(): boolean {
    const me = app.me;
    if (me === null || me.web_search_available !== true) {
      return false;
    }
    const a = this.currentAgent();
    return a === undefined || a.capabilities.web !== false;
  }

  private memoryAllowed(): boolean {
    const a = this.currentAgent();
    return a === undefined || a.capabilities.memory;
  }

  /** 新会话选智能体：模型、worker、档位换成它的默认值（没设的沿用上次）。 */
  private applyAgent(a: AgentDef | null): void {
    this.agentId = a !== null ? a.id : '';
    if (a === null) {
      this.modelKey = this.defaultModelKey();
      this.permission = prefs.lastPermission;
      this.workers = prefs.lastWorkers.filter((id: string) => app.workerById(id) !== undefined);
      this.useMemory = true;
      this.contributeMemory = true;
      this.webSearch = true;
    } else {
      const m = a.model;
      if (m !== undefined && m !== null && app.modelOf(m.provider_id, m.model_id) !== undefined) {
        this.modelKey = m.provider_id + '|' + m.model_id;
      } else {
        this.modelKey = this.defaultModelKey();
      }
      this.permission = (a.permission ?? '').length > 0 ? (a.permission ?? 'confirm') : prefs.lastPermission;
      if (!a.capabilities.computer) {
        this.workers = [];
      } else if (a.workers.length > 0) {
        this.workers = a.workers.filter((id: string) => app.workerById(id) !== undefined);
      }
      if (!a.capabilities.memory) {
        this.useMemory = false;
        this.contributeMemory = false;
      }
    }
    this.fitEffort();
    this.pushAssistant();
    this.loadMcp();
  }

  private examplesList(): string[] {
    const a = this.currentAgent();
    if (a !== undefined && a.examples.length > 0) {
      return a.examples.slice(0, 6);
    }
    return this.workers.length > 0 ? ['看看这台电脑的磁盘空间', '截个屏告诉我屏幕上有什么', '整理下载文件夹'] :
      ['解释一下什么是零知识证明', '帮我写一封请假邮件', '把这段话翻译成英文：'];
  }

  private async setMemoryFlags(use: boolean, contribute: boolean): Promise<void> {
    const oldU = this.useMemory;
    const oldC = this.contributeMemory;
    this.useMemory = use;
    this.contributeMemory = contribute;
    const api = app.api;
    if (this.sid.length > 0 && api !== null) {
      try {
        const body: PatchMemoryFlags = { use_memory: use, contribute_memory: contribute };
        await api.patch<Object>('/api/sessions/' + enc(this.sid), body);
      } catch (e) {
        this.useMemory = oldU;
        this.contributeMemory = oldC;
        app.showError(e as Object);
      }
    }
  }

  private async setWebSearch(v: boolean): Promise<void> {
    const old = this.webSearch;
    this.webSearch = v;
    const api = app.api;
    if (this.sid.length > 0 && api !== null) {
      try {
        const body: PatchWebSearch = { web_search: v };
        await api.patch<Object>('/api/sessions/' + enc(this.sid), body);
      } catch (e) {
        this.webSearch = old;
        app.showError(e as Object);
      }
    }
  }

  private addRefs(list: FileRef[]): void {
    let cur = this.refs;
    for (const r of list) {
      if (!cur.some((x: FileRef) => x.worker_id === r.worker_id && x.path === r.path)) {
        cur = cur.concat([r]);
      }
    }
    this.refs = cur;
    this.sheet = '';
  }

  /** 「同时存到」的目标电脑（默认会话引用的第一台）。 */
  private deliverTarget(): string {
    if (this.deliverWorker.length > 0 && this.workers.includes(this.deliverWorker)) {
      return this.deliverWorker;
    }
    return this.workers.length > 0 ? this.workers[0] : '';
  }

  // ---------------- 会话设置 ----------------

  private async setWorkers(list: string[]): Promise<void> {
    const old = this.workers;
    this.workers = list;
    const api = app.api;
    if (this.sid.length > 0 && api !== null) {
      try {
        const body: PatchWorkers = { workers: list };
        const s = await api.patch<Session>('/api/sessions/' + enc(this.sid), body);
        if (s !== undefined && s.id !== undefined) {
          this.applySession(s);
          app.upsertSession(s);
        }
      } catch (e) {
        this.workers = old;
        app.showError(e as Object);
      }
    } else {
      prefs.setLastWorkers(list);
    }
    this.loadMcp();
  }

  private toggleWorker(id: string): void {
    if (this.workers.includes(id)) {
      this.setWorkers(this.workers.filter((x: string) => x !== id));
    } else {
      this.setWorkers(this.workers.concat([id]));
    }
  }

  private async setModel(key: string): Promise<void> {
    const old = this.modelKey;
    const oldEffort = this.reasoningEffort;
    this.modelKey = key;
    this.fitEffort();
    prefs.setLastModel(key);
    const api = app.api;
    if (this.sid.length > 0 && api !== null) {
      try {
        const body: PatchModel = { model: this.modelRef() };
        await api.patch<Object>('/api/sessions/' + enc(this.sid), body);
      } catch (e) {
        this.modelKey = old;
        this.reasoningEffort = oldEffort;
        app.showError(e as Object);
      }
    }
  }

  /** 当前模型可调的思考等级（空 = 不能调）。 */
  private currentEfforts(): string[] {
    const m = app.models.find((x: ModelInfo) => modelKey(x) === this.modelKey);
    return m !== undefined ? (m.efforts ?? []) : [];
  }

  /** 换模型后新模型没有当前这一档：清成模型默认（服务器同样会清）。 */
  private fitEffort(): void {
    if (this.reasoningEffort.length > 0 && !this.currentEfforts().includes(this.reasoningEffort)) {
      this.reasoningEffort = '';
    }
  }

  private async setReasoningEffort(v: string): Promise<void> {
    const old = this.reasoningEffort;
    this.reasoningEffort = v;
    const api = app.api;
    if (this.sid.length > 0 && api !== null) {
      try {
        const body: PatchReasoningEffort = { reasoning_effort: v };
        await api.patch<Object>('/api/sessions/' + enc(this.sid), body);
      } catch (e) {
        this.reasoningEffort = old;
        app.showError(e as Object);
      }
    }
  }

  private async setPermission(key: string): Promise<void> {
    const old = this.permission;
    this.permission = key;
    prefs.setLastPermission(key);
    const api = app.api;
    if (this.sid.length > 0 && api !== null) {
      try {
        const body: PatchPermission = { permission: key };
        await api.patch<Object>('/api/sessions/' + enc(this.sid), body);
      } catch (e) {
        this.permission = old;
        app.showError(e as Object);
      }
    }
  }

  private async toggleMcp(m: McpServer): Promise<void> {
    const old = this.disabledMcp;
    const list = this.mcpEnabled(m) ? old.concat([m.id]) : old.filter((x: string) => x !== m.id);
    this.disabledMcp = list;
    const api = app.api;
    if (this.sid.length > 0 && api !== null) {
      try {
        const body: PatchDisabledMcp = { disabled_mcp: list };
        await api.patch<Object>('/api/sessions/' + enc(this.sid), body);
      } catch (e) {
        this.disabledMcp = old;
        app.showError(e as Object);
      }
    }
  }

  private async rename(): Promise<void> {
    const api = app.api;
    if (api === null || this.session === null) {
      return;
    }
    const s = this.session;
    const title = await askText('重命名', s.title, '会话标题');
    if (title === null || title.length === 0) {
      return;
    }
    try {
      const body: PatchTitle = { title: title };
      await api.patch<Object>('/api/sessions/' + enc(s.id), body);
      app.loadSessions(true);
      this.loadSession();
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private async remove(): Promise<void> {
    if (this.session === null) {
      return;
    }
    const ok = await confirmDialog('删除会话', '会话的消息与附件会一起删除，不能恢复。', '删除', true);
    if (ok) {
      await app.deleteSession(this.session.id);
    }
  }

  private openSettings(): void {
    if (app.windowWidth >= 1200) {
      app.sessionPanel = !app.sessionPanel;
    } else {
      this.sheet = 'settings';
    }
  }

  // ---------------- 界面 ----------------

  @Builder
  topActions() {
    if (browser.enabled) {
      IconButton({ d: Lucide.globe, onTap: () => { browser.open = true; } })
    }
    IconButton({ d: Lucide.panelRight, onTap: () => this.openSettings() })
    if (this.session !== null) {
      IconButton({ d: Lucide.ellipsis })
        .bindMenu([
          { value: '重命名', action: () => { this.rename(); } },
          { value: '删除会话', action: () => { this.remove(); } }
        ])
    }
  }

  @Builder
  workerTag(id: string) {
    Row({ space: 4 }) {
      if (app.workerById(id) !== undefined) {
        Icon({ d: osIcon(app.workerById(id)?.os ?? ''), iconSize: 14, color: theme.c.text2 })
      }
      Text(app.workerName(id)).fontSize(Type.sub).fontColor(theme.c.text).maxLines(1)
      if (app.workerById(id)?.online === true) {
        StatusDot({ color: theme.c.green, dotSize: 6 })
      } else {
        Text('离线').fontSize(Type.small).fontColor(theme.c.text3)
      }
      Icon({ d: Lucide.x, iconSize: 14, color: theme.c.text3 })
        .onClick(() => this.toggleWorker(id))
    }
    .height(28)
    .padding({ left: 8, right: 8 })
    .borderRadius(14)
    .backgroundColor(theme.c.bg2)
    .opacity(app.workerById(id)?.online === true ? 1 : 0.6)
  }

  @Builder
  chip(icon: string, label: string, onTap: () => void) {
    Row({ space: 4 }) {
      Icon({ d: icon, iconSize: 15, color: theme.c.text2 })
      Text(label).fontSize(Type.sub).fontColor(theme.c.text2).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: 140 })
    }
    .height(30)
    .padding({ left: 8, right: 8 })
    .borderRadius(15)
    .onClick(onTap)
  }

  /** 「+」菜单：上传文件、从电脑选择；手机另有相册、拍照。 */
  private plusMenu(): MenuElement[] {
    const items: MenuElement[] = [
      { value: '上传文件', action: () => { this.attach('file'); } }
    ];
    if (this.computerAllowed()) {
      items.push({ value: '从电脑选择', action: () => { this.sheet = 'fs'; } });
    }
    if (app.compact) {
      items.push({ value: '相册', action: () => { this.attach('photo'); } });
      items.push({ value: '拍照', action: () => { this.attach('camera'); } });
    }
    return items;
  }

  @Builder
  inputArea() {
    Column({ space: 6 }) {
      // worker 标签（智能体关闭了「操作电脑」时不显示）
      if (this.computerAllowed()) {
      Scroll() {
        Row({ space: 6 }) {
          ForEach(this.workers, (id: string) => {
            this.workerTag(id)
          }, (id: string) => id)
          Row({ space: 2 }) {
            Icon({ d: Lucide.plus, iconSize: 14, color: theme.c.text2 })
            Text('Worker').fontSize(Type.sub).fontColor(theme.c.text2)
          }
          .height(28)
          .padding({ left: 8, right: 10 })
          .borderRadius(14)
          .border({ width: 1, color: theme.c.separator, style: BorderStyle.Dashed })
          .onClick(() => { this.sheet = 'workers'; })
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
      }
      // 引用的电脑上的文件 / 文件夹
      if (this.refs.length > 0) {
        Scroll() {
          Row({ space: 6 }) {
            ForEach(this.refs, (r: FileRef) => {
              Row({ space: 4 }) {
                Icon({ d: r.is_dir ? Lucide.folder : Lucide.file, iconSize: 14, color: theme.c.accent })
                Text(app.workerName(r.worker_id) + ' · ' + r.path).fontSize(Type.sub).fontColor(theme.c.text).maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: 220 })
                Icon({ d: Lucide.x, iconSize: 14, color: theme.c.text3 })
                  .onClick(() => { this.refs = this.refs.filter((x: FileRef) => !(x.worker_id === r.worker_id && x.path === r.path)); })
              }
              .height(28)
              .padding({ left: 8, right: 8 })
              .borderRadius(14)
              .backgroundColor(theme.c.bg2)
            }, (r: FileRef) => r.worker_id + ':' + r.path)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
      }
      // 附件缩略图
      if (this.pending.length > 0) {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.pending, (p: Pending) => {
              Stack({ alignContent: Alignment.TopEnd }) {
                if (p.mime.startsWith('image/')) {
                  Image(p.uri).width(56).height(56).objectFit(ImageFit.Cover).borderRadius(8)
                } else {
                  Column({ space: 2 }) {
                    Icon({ d: Lucide.file, iconSize: 20, color: theme.c.text2 })
                    Text(p.name).fontSize(9).fontColor(theme.c.text2).maxLines(1).width(50)
                      .textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.Center)
                  }
                  .width(56).height(56).justifyContent(FlexAlign.Center).borderRadius(8).backgroundColor(theme.c.bg2)
                }
                if (p.id.length === 0 && !p.failed) {
                  Stack() {
                    Progress({ value: p.progress * 100, total: 100, type: ProgressType.Ring })
                      .width(28).height(28).color(Color.White)
                      .style({ strokeWidth: 3 })
                  }
                  .width(56).height(56).borderRadius(8).backgroundColor('#66000000')
                }
                Stack() {
                  Icon({ d: Lucide.x, iconSize: 12, color: Color.White, weight: 2.4 })
                }
                .width(20).height(20).borderRadius(10).backgroundColor(p.failed ? theme.c.danger : '#99000000')
                .margin({ top: 2, right: 2 })
                .onClick(() => this.removePending(p.key))
              }
              .width(56)
              .height(56)
            }, (p: Pending) => p.key)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
      }
      // 同时存到电脑
      if (this.pending.length > 0 && this.workers.length > 0 && this.computerAllowed()) {
        Row({ space: 6 }) {
          Toggle({ type: ToggleType.Checkbox, isOn: this.deliverOn })
            .selectedColor(theme.c.accent)
            .width(18).height(18)
            .onChange((v: boolean) => { this.deliverOn = v; })
          Text('同时存到').fontSize(Type.sub).fontColor(theme.c.text2)
          Row({ space: 2 }) {
            Text(app.workerName(this.deliverTarget())).fontSize(Type.sub).fontColor(theme.c.text)
            if (this.workers.length > 1) {
              Icon({ d: Lucide.chevronDown, iconSize: 14, color: theme.c.text3 })
            }
          }
          .bindMenu(this.workers.map((id: string) => {
            const item: MenuElement = { value: app.workerName(id), action: () => { this.deliverWorker = id; this.deliverOn = true; } };
            return item;
          }))
        }
        .width('100%')
        .padding({ left: 4 })
      }
      // 输入框 + 发送
      Row({ space: 6 }) {
        IconButton({ d: Lucide.plus, btnSize: 38, bg: theme.c.bg2 })
          .bindMenu(this.plusMenu())
        TextArea({ text: this.text, placeholder: '给 ' + (this.currentAgent()?.name ?? 'Limon') + ' 发消息' })
          .fontSize(Type.body)
          .fontColor(theme.c.text)
          .placeholderColor(theme.c.text3)
          .backgroundColor(theme.c.bg2)
          .caretColor(theme.c.accent)
          .borderRadius(19)
          .constraintSize({ minHeight: 38, maxHeight: 8 * 21 + 16 })
          .padding({ left: 14, right: 14, top: 8, bottom: 8 })
          .layoutWeight(1)
          .onChange((v: string) => {
            if (v.length === this.text.length + 1 && v.endsWith('@')) {
              this.text = v.substring(0, v.length - 1);
              this.sheet = 'workers';
              return;
            }
            this.text = v;
          })
        if (this.running && this.text.trim().length === 0 && this.pending.length === 0) {
          Stack() {
            Column().width(12).height(12).borderRadius(2).backgroundColor(theme.c.onBrand)
          }
          .width(38).height(38).borderRadius(19).backgroundColor(theme.c.brand)
          .onClick(() => { this.stop(); })
        } else {
          Stack() {
            if (this.sending) {
              LoadingProgress().width(20).height(20).color(theme.c.onBrand)
            } else {
              Icon({ d: Lucide.arrowUp, iconSize: 20, color: theme.c.onBrand, weight: 2.4 })
            }
          }
          .width(38).height(38).borderRadius(19).backgroundColor(theme.c.brand)
          .opacity(this.canSend() ? 1 : 0.4)
          .onClick(() => { this.send(); })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Bottom)
      // 模型、MCP、档位
      Row({ space: 4 }) {
        this.chip(Lucide.sparkles, this.modelName(), () => { this.sheet = 'models'; })
        this.chip(Lucide.puzzle, 'MCP ' + this.enabledMcpCount(), () => { this.sheet = 'mcp'; })
        Row({ space: 4 }) {
          Icon({ d: permissionOf(this.permission).icon, iconSize: 15, color: theme.c.text2 })
          Text(permissionOf(this.permission).short).fontSize(Type.sub).fontColor(theme.c.text2)
        }
        .height(30)
        .padding({ left: 8, right: 8 })
        .bindMenu(PERMISSIONS.map((p: PermissionOption) => {
          const item: MenuElement = { value: p.label, action: () => { this.setPermission(p.key); } };
          return item;
        }))
        Blank()
        if (this.running) {
          Row({ space: 4 }) {
            LoadingProgress().width(14).height(14).color(theme.c.text3)
            Text('运行中').fontSize(Type.small).fontColor(theme.c.text3)
          }
        }
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .backgroundColor(theme.c.bg)
    .border({ width: { top: 0.5 }, color: theme.c.separator })
  }

  @Builder
  agentCard(a: AgentDef | null) {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        if (a === null) {
          Mascot({ mascotSize: 24 })
        } else {
          AgentBadge({ d: agentIconPath(a.icon), tint: agentColorHex(a.color), badgeSize: 24 })
        }
        Text(a === null ? 'Limon' : a.name).fontSize(Type.body).fontWeight(FontWeight.Medium).fontColor(theme.c.text)
          .maxLines(1).layoutWeight(1)
        if (a !== null && a.scope === 'global') {
          Text('系统').fontSize(10).fontColor(theme.c.text2)
            .padding({ left: 4, right: 4, top: 1, bottom: 1 }).borderRadius(4).backgroundColor(theme.c.bg2)
        }
      }
      .width('100%')
      Text(a === null ? '默认助手' : (a.description.length > 0 ? a.description : ' '))
        .fontSize(Type.small).fontColor(theme.c.text2).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
    }
    .width(160)
    .padding(10)
    .borderRadius(Metrics.cardRadius)
    .border({ width: (a === null ? this.agentId.length === 0 : this.agentId === a.id) ? 1.5 : 1,
      color: (a === null ? this.agentId.length === 0 : this.agentId === a.id) ? theme.c.accent : theme.c.separator })
    .backgroundColor(theme.c.bg)
    .onClick(() => this.applyAgent(a))
  }

  /** 新会话空白页：顶部选智能体，中间开场白与示例问题，「无痕」开关。 */
  @Builder
  newSessionPane() {
    Column() {
      Scroll() {
        Row({ space: 8 }) {
          this.agentCard(null)
          ForEach(app.agents, (a: AgentDef) => {
            this.agentCard(a)
          }, (a: AgentDef) => a.id + (this.agentId === a.id))
        }
        .padding({ left: 12, right: 12, top: 10, bottom: 6 })
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
      .backgroundColor(theme.c.bg)
      Column({ space: 10 }) {
        if (this.currentAgent() !== undefined) {
          AgentBadge({ d: agentIconPath(this.currentAgent()?.icon ?? ''), tint: agentColorHex(this.currentAgent()?.color ?? ''), badgeSize: 52 })
            .margin({ bottom: 4 })
        } else {
          Mascot({ mascotSize: 96 })
        }
        if ((this.currentAgent()?.greeting ?? '').length > 0) {
          Text(this.currentAgent()?.greeting ?? '').fontSize(Type.body).fontColor(theme.c.text2)
            .textAlign(TextAlign.Center).constraintSize({ maxWidth: 420 }).padding({ left: 24, right: 24 })
        }
        if (this.text.length === 0) {
          ForEach(this.examplesList(), (t: string) => {
            Text(t)
              .fontSize(Type.body)
              .fontColor(theme.c.text)
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })
              .borderRadius(Metrics.cardRadius)
              .border({ width: 1, color: theme.c.separator })
              .constraintSize({ maxWidth: 420 })
              .onClick(() => { this.text = t; })
          }, (t: string) => t)
        }
      }
      .layoutWeight(1)
      .width('100%')
      .justifyContent(FlexAlign.Center)
      Row({ space: 8 }) {
        Icon({ d: Lucide.eyeOff, iconSize: 16, color: theme.c.text2 })
        Text('无痕').fontSize(Type.sub).fontColor(theme.c.text2)
        Toggle({ type: ToggleType.Switch, isOn: !this.useMemory && !this.contributeMemory })
          .selectedColor(theme.c.green)
          .enabled(this.memoryAllowed())
          .onChange((v: boolean) => {
            if (v !== (!this.useMemory && !this.contributeMemory)) {
              this.setMemoryFlags(!v, !v);
            }
          })
      }
      .padding({ bottom: 8 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg)
  }

  // ---------------- 选择面板 ----------------

  @Builder
  sheetTitle(t: string) {
    Text(t).fontSize(Type.title).fontWeight(FontWeight.Medium).fontColor(theme.c.text)
      .width('100%').padding({ left: 16, top: 4, bottom: 8 })
  }

  @Builder
  workerPicker() {
    Column() {
      this.sheetTitle('引用 Worker')
      if (app.workers.length === 0) {
        EmptyState({ title: '没有分配给你的 Worker', message: '请联系管理员分配' })
      }
      List() {
        ForEach(app.workers, (w: WorkerInfo) => {
          ListItem() {
            Row({ space: 12 }) {
              Icon({ d: osIcon(w.os), iconSize: 20, color: theme.c.text2 })
              Column({ space: 2 }) {
                Text(w.name).fontSize(Type.body).fontColor(theme.c.text)
                Row({ space: 4 }) {
                  StatusDot({ color: w.online ? theme.c.green : theme.c.text3, dotSize: 6 })
                  Text(w.online ? '在线' : '离线').fontSize(Type.small).fontColor(theme.c.text2)
                }
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Checkbox().select(this.workers.includes(w.id)).selectedColor(theme.c.accent)
                .onChange((v: boolean) => {
                  if (v !== this.workers.includes(w.id)) {
                    this.toggleWorker(w.id);
                  }
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 10, bottom: 10 })
            .onClick(() => this.toggleWorker(w.id))
          }
        }, (w: WorkerInfo) => w.id + w.online + this.workers.includes(w.id))
      }
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  modelPicker() {
    Column() {
      this.sheetTitle('模型')
      List() {
        ForEach(this.modelGroups(), (g: ModelGroup) => {
          ListItemGroup({ header: this.groupHeader(g.provider) }) {
            ForEach(g.items, (m: ModelInfo) => {
              ListItem() {
                Row({ space: 8 }) {
                  Text(m.name.length > 0 ? m.name : m.model_id).fontSize(Type.body).fontColor(theme.c.text).layoutWeight(1)
                  if (m.vision) {
                    Text('看图').fontSize(Type.small).fontColor(theme.c.text2)
                      .padding({ left: 6, right: 6, top: 1, bottom: 1 }).borderRadius(4).backgroundColor(theme.c.bg2)
                  }
                  if (modelKey(m) === this.modelKey) {
                    Icon({ d: Lucide.check, iconSize: 18, color: theme.c.accent })
                  }
                }
                .width('100%')
                .padding({ left: 16, right: 16, top: 12, bottom: 12 })
                .onClick(() => {
                  this.setModel(modelKey(m));
                  this.sheet = '';
                })
              }
            }, (m: ModelInfo) => modelKey(m))
          }
        }, (g: ModelGroup) => g.provider)
        if (this.currentEfforts().length > 0) {
          ListItemGroup({ header: this.groupHeader('思考等级') }) {
            ForEach([''].concat(this.currentEfforts()), (e: string) => {
              ListItem() {
                Row({ space: 8 }) {
                  Text(e.length > 0 ? effortLabel(e) : '模型默认').fontSize(Type.body).fontColor(theme.c.text).layoutWeight(1)
                  if (e === this.reasoningEffort) {
                    Icon({ d: Lucide.check, iconSize: 18, color: theme.c.accent })
                  }
                }
                .width('100%')
                .padding({ left: 16, right: 16, top: 12, bottom: 12 })
                .onClick(() => {
                  if (e !== this.reasoningEffort) {
                    this.setReasoningEffort(e);
                  }
                })
              }
            }, (e: string) => this.modelKey + '/' + e + (e === this.reasoningEffort))
          }
        }
      }
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  groupHeader(title: string) {
    Text(title).fontSize(Type.small).fontColor(theme.c.text3).width('100%')
      .padding({ left: 16, top: 10, bottom: 4 }).backgroundColor(theme.c.bg)
  }

  @Builder
  mcpPicker() {
    Column() {
      this.sheetTitle('MCP')
      if (this.mcpList.length === 0) {
        Text('没有可用的 MCP').fontSize(Type.body).fontColor(theme.c.text2).padding(24)
      }
      List() {
        ForEach(this.mcpGroups(), (g: McpGroup) => {
          ListItemGroup({ header: this.groupHeader(g.title) }) {
            ForEach(g.items, (m: McpServer) => {
              ListItem() {
                Row({ space: 8 }) {
                  StatusDot({ color: m.status.state === 'connected' ? theme.c.green : (m.status.state === 'error' ? theme.c.danger : theme.c.text3), dotSize: 7 })
                  Column({ space: 2 }) {
                    Text(m.name).fontSize(Type.body).fontColor(theme.c.text)
                    Text(m.status.tools.length + ' 个工具').fontSize(Type.small).fontColor(theme.c.text2)
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.mcpEnabled(m) })
                    .selectedColor(theme.c.green)
                    .enabled(m.enabled)
                    .onChange((v: boolean) => {
                      if (v !== this.mcpEnabled(m)) {
                        this.toggleMcp(m);
                      }
                    })
                }
                .width('100%')
                .padding({ left: 16, right: 16, top: 8, bottom: 8 })
              }
            }, (m: McpServer) => m.id + this.mcpEnabled(m))
          }
        }, (g: McpGroup) => g.title)
      }
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
  }

  /** 会话设置：引用的 worker、MCP、模型、档位（手机底部弹出，宽屏右侧面板）。 */
  @Builder
  settingsPanel() {
    Scroll() {
      Column({ space: 4 }) {
        Text('引用的 Worker').fontSize(Type.sub).fontColor(theme.c.text2).width('100%').padding({ top: 8 })
        ForEach(app.workers, (w: WorkerInfo) => {
          Row({ space: 10 }) {
            Icon({ d: osIcon(w.os), iconSize: 18, color: theme.c.text2 })
            Text(w.name).fontSize(Type.body).fontColor(theme.c.text).layoutWeight(1).maxLines(1)
            StatusDot({ color: w.online ? theme.c.green : theme.c.text3, dotSize: 6 })
            Checkbox().select(this.workers.includes(w.id)).selectedColor(theme.c.accent)
              .onChange((v: boolean) => {
                if (v !== this.workers.includes(w.id)) {
                  this.toggleWorker(w.id);
                }
              })
          }
          .width('100%')
          .height(40)
        }, (w: WorkerInfo) => w.id + w.online + this.workers.includes(w.id))
        Text('模型').fontSize(Type.sub).fontColor(theme.c.text2).width('100%').padding({ top: 12 })
        Row() {
          Text(this.modelName()).fontSize(Type.body).fontColor(theme.c.text).layoutWeight(1)
          Icon({ d: Lucide.chevronRight, iconSize: 16, color: theme.c.text3 })
        }
        .width('100%').height(40)
        .onClick(() => { this.sheet = 'models'; })
        Text('权限档位').fontSize(Type.sub).fontColor(theme.c.text2).width('100%').padding({ top: 12 })
        ForEach(PERMISSIONS, (p: PermissionOption) => {
          Row({ space: 10 }) {
            Icon({ d: p.icon, iconSize: 18, color: theme.c.text2 })
            Text(p.label).fontSize(Type.body).fontColor(theme.c.text).layoutWeight(1)
            if (p.key === this.permission) {
              Icon({ d: Lucide.check, iconSize: 18, color: theme.c.accent })
            }
          }
          .width('100%').height(40)
          .onClick(() => { this.setPermission(p.key); })
        }, (p: PermissionOption) => p.key + (p.key === this.permission))
        if (this.webSearchShown()) {
          Text('联网').fontSize(Type.sub).fontColor(theme.c.text2).width('100%').padding({ top: 12 })
          Row({ space: 10 }) {
            Text('联网搜索').fontSize(Type.body).fontColor(theme.c.text).layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.webSearch })
              .selectedColor(theme.c.green)
              .onChange((v: boolean) => {
                if (v !== this.webSearch) {
                  this.setWebSearch(v);
                }
              })
          }
          .width('100%').height(40)
          Text('需要时上网搜索最新信息，回答会注明来源；关闭后你发来的网址仍可打开')
            .fontSize(Type.small).fontColor(theme.c.text3).width('100%')
        }
        Text('记忆').fontSize(Type.sub).fontColor(theme.c.text2).width('100%').padding({ top: 12 })
        Row({ space: 10 }) {
          Text('使用记忆').fontSize(Type.body).fontColor(theme.c.text).layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.useMemory })
            .selectedColor(theme.c.green)
            .enabled(this.memoryAllowed())
            .onChange((v: boolean) => {
              if (v !== this.useMemory) {
                this.setMemoryFlags(v, this.contributeMemory);
              }
            })
        }
        .width('100%').height(40)
        Row({ space: 10 }) {
          Text('贡献记忆').fontSize(Type.body).fontColor(theme.c.text).layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.contributeMemory })
            .selectedColor(theme.c.green)
            .enabled(this.memoryAllowed())
            .onChange((v: boolean) => {
              if (v !== this.contributeMemory) {
                this.setMemoryFlags(this.useMemory, v);
              }
            })
        }
        .width('100%').height(40)
        Text('MCP').fontSize(Type.sub).fontColor(theme.c.text2).width('100%').padding({ top: 12 })
        ForEach(this.mcpGroups(), (g: McpGroup) => {
          Text(g.title).fontSize(Type.small).fontColor(theme.c.text3).width('100%').padding({ top: 6 })
          ForEach(g.items, (m: McpServer) => {
            Row({ space: 10 }) {
              Text(m.name).fontSize(Type.body).fontColor(theme.c.text).layoutWeight(1).maxLines(1)
              Toggle({ type: ToggleType.Switch, isOn: this.mcpEnabled(m) })
                .selectedColor(theme.c.green)
                .enabled(m.enabled)
                .onChange((v: boolean) => {
                  if (v !== this.mcpEnabled(m)) {
                    this.toggleMcp(m);
                  }
                })
            }
            .width('100%').height(40)
          }, (m: McpServer) => m.id + this.mcpEnabled(m))
        }, (g: McpGroup) => g.title)
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 24 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }

  @Builder
  sheetContent() {
    Column() {
      if (this.sheet === 'workers') {
        this.workerPicker()
      } else if (this.sheet === 'models') {
        this.modelPicker()
      } else if (this.sheet === 'mcp') {
        this.mcpPicker()
      } else if (this.sheet === 'settings') {
        this.sheetTitle('会话设置')
        this.settingsPanel()
      } else if (this.sheet === 'fs') {
        FsBrowser({
          preferred: this.workers,
          onPick: (refs: FileRef[]) => { this.addRefs(refs); },
          onClose: () => { this.sheet = ''; }
        })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg)
  }

  build() {
    Column() {
      TopBar({
        title: this.session !== null ? (this.session.title.length > 0 ? this.session.title : '新会话') : '新会话',
        showBack: app.compact,
        leadingIcon: leadingIcon(this.isRoot),
        badgeD: this.currentAgent() !== undefined ? agentIconPath(this.currentAgent()?.icon ?? '') : '',
        badgeColor: agentColorHex(this.currentAgent()?.color ?? ''),
        actions: () => { this.topActions(); },
        onBack: () => { app.pop(); },
        onLeading: () => { app.toggleSidebar(); },
        onTitle: () => { this.rename(); }
      })
      BrowserChatBar()
      Row() {
        Column() {
          Stack() {
            Web({ src: $rawfile('renderer.html'), controller: this.controller })
              .width('100%')
              .height('100%')
              .backgroundColor(theme.c.bg)
              .javaScriptAccess(true)
              .domStorageAccess(false)
              .fileAccess(false)
              .geolocationAccess(false)
              .onlineImageAccess(false)
              .zoomAccess(false)
              .javaScriptProxy({
                object: this.bridge,
                name: 'limonHarmony',
                methodList: ['postMessage'],
                controller: this.controller
              })
              .onLoadIntercept((event) => {
                return !allowedUrl(event.data.getRequestUrl());
              })
              .onOverrideUrlLoading((req: WebResourceRequest) => {
                return !allowedUrl(req.getRequestUrl());
              })
            if (this.sid.length === 0 && !this.hasMessages) {
              this.newSessionPane()
            }
          }
          .layoutWeight(1)
          .width('100%')
          this.inputArea()
        }
        .layoutWeight(1)
        .height('100%')
        if (app.windowWidth >= 1200 && app.sessionPanel) {
          Column() {
            Text('会话设置').fontSize(Type.title).fontWeight(FontWeight.Medium).fontColor(theme.c.text)
              .width('100%').padding({ left: 16, top: 12, bottom: 4 })
            this.settingsPanel()
          }
          .width(300)
          .height('100%')
          .backgroundColor(theme.c.bg)
          .border({ width: { left: 0.5 }, color: theme.c.separator })
        }
      }
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg)
    .bindSheet(this.sheet.length > 0, this.sheetContent(), {
      height: this.sheet === 'fs' ? SheetSize.LARGE : SheetSize.MEDIUM,
      dragBar: true,
      showClose: false,
      backgroundColor: theme.c.bg,
      onDisappear: () => { this.sheet = ''; }
    })
  }
}

function modelKey(m: ModelInfo): string {
  return m.provider_id + '|' + m.model_id;
}

/** 思考等级的中文名（不认识的原样显示）。 */
function effortLabel(e: string): string {
  switch (e) {
    case 'none': return '关闭';
    case 'minimal': return '最少';
    case 'low': return '低';
    case 'medium': return '中';
    case 'high': return '高';
    case 'xhigh': return '很高';
    case 'max': return '最高';
    default: return e;
  }
}

/** 只允许加载渲染器自己（docs/renderer.md 安全）。 */
function allowedUrl(url: string): boolean {
  return url.startsWith('resource://rawfile/') || url.startsWith('about:') || url.startsWith('data:') || url.startsWith('blob:');
}

/** 按文件头判断图片类型（下载接口不带类型）。 */
function sniffMime(d: Uint8Array): string {
  if (d.length > 4 && d[0] === 0x89 && d[1] === 0x50 && d[2] === 0x4e && d[3] === 0x47) {
    return 'image/png';
  }
  if (d.length > 3 && d[0] === 0xff && d[1] === 0xd8) {
    return 'image/jpeg';
  }
  if (d.length > 4 && d[0] === 0x47 && d[1] === 0x49 && d[2] === 0x46) {
    return 'image/gif';
  }
  if (d.length > 12 && d[8] === 0x57 && d[9] === 0x45 && d[10] === 0x42 && d[11] === 0x50) {
    return 'image/webp';
  }
  return 'image/png';
}
