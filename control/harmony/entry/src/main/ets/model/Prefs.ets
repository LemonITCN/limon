import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

/**
 * 本机偏好（Preferences）。令牌另存为 HUKS 加密后的密文（core/Secure.ets），这里只放密文。
 */
export class Prefs {
  private store: preferences.Preferences | null = null;

  /** 当前服务器地址（规范化后的 host:port#sha256-…） */
  server: string = '';
  /** 最近 5 个服务器地址 */
  serverHistory: string[] = [];
  lastUsername: string = '';
  /** 令牌密文（base64），空表示没登录 */
  tokenSealed: string = '';
  /** 生物识别密钥在服务器上的 ID 与 HUKS 别名 */
  bioKeyId: string = '';
  bioAlias: string = '';
  /** system / light / dark */
  themeMode: string = 'system';
  systemNotify: boolean = true;
  /** 上次用的模型 provider_id|model_id 与引用的 worker（新会话默认沿用） */
  lastModel: string = '';
  lastWorkers: string[] = [];
  lastPermission: string = 'confirm';
  /** 内置浏览器开关（本机，默认开）与「一直允许」的网站 */
  browserEnabled: boolean = true;
  browserSites: string[] = [];
  /** 允许 AI 获取位置（本机，默认开） */
  locationEnabled: boolean = true;

  load(context: common.Context): void {
    this.store = preferences.getPreferencesSync(context, { name: 'limon' } as preferences.Options);
    const s = this.store;
    this.server = s.getSync('server', '') as string;
    this.serverHistory = parseList(s.getSync('server_history', '[]') as string);
    this.lastUsername = s.getSync('last_username', '') as string;
    this.tokenSealed = s.getSync('token_sealed', '') as string;
    this.bioKeyId = s.getSync('bio_key_id', '') as string;
    this.bioAlias = s.getSync('bio_alias', '') as string;
    this.themeMode = s.getSync('theme_mode', 'system') as string;
    this.systemNotify = s.getSync('system_notify', true) as boolean;
    this.lastModel = s.getSync('last_model', '') as string;
    this.lastWorkers = parseList(s.getSync('last_workers', '[]') as string);
    this.lastPermission = s.getSync('last_permission', 'confirm') as string;
    this.browserEnabled = s.getSync('browser_enabled', true) as boolean;
    this.browserSites = parseList(s.getSync('browser_sites', '[]') as string);
    this.locationEnabled = s.getSync('location_enabled', true) as boolean;
  }

  private put(key: string, value: preferences.ValueType): void {
    if (this.store === null) {
      return;
    }
    this.store.putSync(key, value);
    this.store.flush();
  }

  setServer(v: string): void {
    this.server = v;
    this.put('server', v);
    const list = this.serverHistory.filter((x: string) => x !== v);
    list.unshift(v);
    this.serverHistory = list.slice(0, 5);
    this.put('server_history', JSON.stringify(this.serverHistory));
  }

  setLastUsername(v: string): void { this.lastUsername = v; this.put('last_username', v); }
  setTokenSealed(v: string): void { this.tokenSealed = v; this.put('token_sealed', v); }
  setBio(keyId: string, alias: string): void {
    this.bioKeyId = keyId;
    this.bioAlias = alias;
    this.put('bio_key_id', keyId);
    this.put('bio_alias', alias);
  }
  setThemeMode(v: string): void { this.themeMode = v; this.put('theme_mode', v); }
  setSystemNotify(v: boolean): void { this.systemNotify = v; this.put('system_notify', v); }
  setLastModel(v: string): void { this.lastModel = v; this.put('last_model', v); }
  setLastWorkers(v: string[]): void { this.lastWorkers = v; this.put('last_workers', JSON.stringify(v)); }
  setLastPermission(v: string): void { this.lastPermission = v; this.put('last_permission', v); }
  setBrowserEnabled(v: boolean): void { this.browserEnabled = v; this.put('browser_enabled', v); }
  setBrowserSites(v: string[]): void { this.browserSites = v; this.put('browser_sites', JSON.stringify(v)); }
  setLocationEnabled(v: boolean): void { this.locationEnabled = v; this.put('location_enabled', v); }
}

function parseList(s: string): string[] {
  try {
    const v = JSON.parse(s) as string[];
    return Array.isArray(v) ? v : [];
  } catch (e) {
    return [];
  }
}

export const prefs: Prefs = new Prefs();
