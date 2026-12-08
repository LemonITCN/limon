// 只给 DevEco 预览器截界面图用（scripts/preview.sh 构建预览时临时加进 main_pages，正式包里没有这一页）。
// 用示例数据填好应用状态，每 2.5 秒换一个场景；预览器没有内核（liblimon.so 是鸿蒙真机的库），所以不发任何请求。
import { app, Route, Tab } from '../model/AppModel';
import { AgentDef, Me, ModelInfo, Notification, Session, WorkerInfo } from '../model/Types';
import { theme } from '../theme/Theme';
import { LoginView } from '../views/auth/LoginView';
import { ChangePasswordView, UnlockView } from '../views/auth/UnlockView';
import { MainView } from '../views/main/MainView';
import { browser } from '../browser/BrowserModel';

function sampleSession(id: string, title: string, preview: string, minutesAgo: number, status: string, workers: string[],
  pinned: boolean, source: string, agent: string = ''): Session {
  const s: Session = {
    id: id, agent_id: agent, title: title, model: { provider_id: 'p1', model_id: 'kimi-k2' }, permission: 'confirm', workers: workers,
    disabled_mcp: [], status: status, source: source, pinned: pinned, created_at: Date.now() - minutesAgo * 60000,
    updated_at: Date.now() - minutesAgo * 60000, last_message_preview: preview
  };
  return s;
}

function sampleWorker(id: string, name: string, os: string, host: string, online: boolean, mcp: number): WorkerInfo {
  const w: WorkerInfo = {
    id: id, name: name, online: online, hostname: host, os: os, arch: 'aarch64', version: '0.1.0', has_gui: true,
    max_permission: 'full', last_seen: Date.now() - (online ? 0 : 3 * 3600000), mcp_count: mcp
  };
  return w;
}

function sampleAgent(id: string, name: string, icon: string, color: string, desc: string, scope: string): AgentDef {
  const a: AgentDef = {
    id: id, scope: scope, name: name, icon: icon, color: color, description: desc, prompt: '', model: null, permission: null,
    capabilities: { computer: icon !== 'languages', web: true, draw: false, memory: true }, mcp: null, skills: null, workers: [],
    greeting: '', examples: [], all_users: true, users: [], created_at: 0, updated_at: 0, editable: scope !== 'global'
  };
  return a;
}

function seed(): void {
  const me: Me = {
    user: { id: 'u1', username: 'liuri', display_name: '刘日', email: 'liuri@example.com', role: 'admin' },
    security: { totp_enabled: true, twofa_mode: 'launch', launch_method: 'totp', lock_after_s: 300, biometric_keys: [] },
    locked: false
  };
  app.me = me;
  app.workers = [
    sampleWorker('w1', '办公室 Mac', 'macos', 'mac-studio.local', true, 3),
    sampleWorker('w2', '家里台式机', 'windows', 'DESKTOP-7K2', true, 1),
    sampleWorker('w3', '构建服务器', 'linux', 'build-01', false, 0),
  ];
  app.sessions = [
    sampleSession('s1', '每日巡检', '磁盘、内存都正常，备份已完成。', 5, 'idle', ['w3'], true, 'task'),
    sampleSession('s6', '翻译合同第 3 节', '已译完，术语表见末尾。', 8, 'idle', [], false, 'chat', 'a1'),
    sampleSession('s2', '整理下载文件夹', '已把 132 个文件按类型归到 6 个文件夹。', 12, 'running', ['w1'], false, 'chat'),
    sampleSession('s3', '截屏看看屏幕', '需要确认：关闭「系统设置」窗口', 40, 'waiting_confirm', ['w1', 'w2'], false, 'chat'),
    sampleSession('s4', '零知识证明是什么', '零知识证明让一方在不透露秘密本身的情况下…', 60 * 26, 'idle', [], false, 'chat'),
    sampleSession('s5', '部署脚本报错', '命令返回 1：permission denied', 60 * 24 * 3, 'error', ['w3'], false, 'chat'),
  ];
  const m: ModelInfo = { provider_id: 'p1', provider_name: 'OpenCode Go', model_id: 'kimi-k2', name: 'Kimi K2', vision: true, context: 128000, reasoning: true, efforts: ['low', 'medium', 'high'] };
  app.models = [m];
  app.agents = [
    sampleAgent('a1', '翻译官', 'languages', 'blue', '中英日互译，保留术语', 'global'),
    sampleAgent('a2', '运维助手', 'server', 'green', '巡检、排障、部署', 'user'),
    sampleAgent('a3', '写作', 'pen-line', 'purple', '润色与改写', 'user'),
  ];
  const n1: Notification = { id: 'n1', kind: 'task_done', title: '每日巡检 已完成', body: '磁盘、内存都正常，备份已完成。', session_id: 's1', read: false, created_at: Date.now() - 300000 };
  const n2: Notification = { id: 'n2', kind: 'confirm', title: '等待确认', body: '截屏看看屏幕：关闭「系统设置」窗口', session_id: 's3', read: false, created_at: Date.now() - 2400000 };
  const n3: Notification = { id: 'n3', kind: 'task_failed', title: '同步照片 失败', body: 'Worker 离线', session_id: 's5', read: true, created_at: Date.now() - 86400000 * 2 };
  app.notifications = [n1, n2, n3];
  app.unread = 2;
  browser.alwaysSites = ['github.com', 'example.com', '192.168.1.1'];
}

/** 场景数：0–8 主界面与设置页，9 起是柠檬宝宝出现的位置（登录、解锁、改密码、新会话、关于、空状态、深色），19 内置浏览器设置。 */
const SCENES: number = 20;

@Entry
@ComponentV2
struct Gallery {
  @Local scene: number = 0;
  private timer: number = -1;

  aboutToAppear(): void {
    seed();
    this.apply();
    this.timer = setInterval(() => {
      this.scene = (this.scene + 1) % SCENES;
      this.apply();
    }, 2500);
  }

  aboutToDisappear(): void {
    clearInterval(this.timer);
  }

  private apply(): void {
    app.locked = false;
    theme.mode = this.scene >= 16 ? 'dark' : 'light';
    app.phase = 'main';
    seed();
    switch (this.scene) {
      case 9:
      case 16:
        app.phase = 'login';
        return;
      case 10:
        app.goRoot(Tab.CHAT);
        app.locked = true;
        return;
      case 11:
        app.phase = 'changePassword';
        return;
      case 12:
      case 17:
        app.resetNavigation();
        app.goRoot(Tab.CHAT);
        app.push(new Route('session'));
        return;
      case 13:
        app.resetNavigation();
        app.goRoot(Tab.CHAT);
        app.push(new Route('session', '', '', 'a1'));
        return;
      case 14:
        app.goRoot(Tab.SETTINGS);
        app.push(new Route('settingsPage', '', 'about'));
        return;
      case 19:
        app.goRoot(Tab.SETTINGS);
        app.push(new Route('settingsPage', '', 'browser'));
        return;
      case 15:
      case 18:
        app.sessions = [];
        app.resetNavigation();
        app.goRoot(Tab.CHAT);
        return;
      default:
        break;
    }
    switch (this.scene) {
      case 0:
        app.resetNavigation();
        app.goRoot(Tab.CHAT);
        break;
      case 1:
        app.goRoot(Tab.SETTINGS);
        break;
      case 2:
        app.goRoot(Tab.SETTINGS);
        app.push(new Route('settingsPage', '', 'agents'));
        break;
      case 3:
        app.goRoot(Tab.SETTINGS);
        app.push(new Route('agentEdit', ''));
        break;
      case 4:
        app.goRoot(Tab.SETTINGS);
        app.push(new Route('settingsPage', '', 'skills'));
        break;
      case 5:
        app.goRoot(Tab.SETTINGS);
        app.push(new Route('skillEdit', ''));
        break;
      case 6:
        app.goRoot(Tab.SETTINGS);
        app.push(new Route('settingsPage', '', 'memory'));
        break;
      case 7:
        app.goRoot(Tab.SETTINGS);
        app.push(new Route('memoryEdit', ''));
        break;
      default:
        app.goRoot(Tab.SETTINGS);
        app.push(new Route('settingsPage', '', 'instructions'));
        break;
    }
  }

  build() {
    Stack() {
      if (app.phase === 'login') {
        LoginView()
      } else if (app.phase === 'changePassword') {
        ChangePasswordView()
      } else {
        MainView()
      }
      if (app.locked) {
        UnlockView()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg)
    .onAreaChange((o: Area, n: Area) => {
      app.setWindowSize(Number(n.width), Number(n.height));
    })
  }
}
