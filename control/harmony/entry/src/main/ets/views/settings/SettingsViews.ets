import { app, Route } from '../../model/AppModel';
import { prefs } from '../../model/Prefs';
import {
  BiometricKey, BiometricKeyReq, CodeReq, EmailPrefs, KeyIdResp, McpServer, Me, NotifyPrefs, ProfileReq, RecoveryCodesResp,
  SecurityReq, TokenInfo, TotpDisableReq, TotpSetupResp
} from '../../model/Types';
import { coreVersion, enc, errorText } from '../../core/Api';
import { biometricAvailable, createBiometricKey, deleteBiometricKey } from '../../core/Secure';
import { copyText } from '../../core/Files';
import { formatTime } from '../../core/Format';
import { Notifier } from '../../core/Notifier';
import { theme, Type, Metrics } from '../../theme/Theme';
import { Lucide } from '../../theme/Lucide';
import { Icon, Mascot } from '../../components/Icon';
import {
  Btn, ButtonKind, Card, Field, InfoButton, Label, NavRow, PageBody, SectionHeader, Segmented, ToggleRow, TopBar
} from '../../components/Controls';
import { confirmDialog } from '../../components/Dialogs';
import { ChangePasswordForm } from '../auth/UnlockView';
import { CodeInput } from '../auth/CodeInput';
import { McpRow, mcpInputOf } from '../workers/WorkerViews';
import { leadingIcon } from '../main/Nav';
import { AgentListSection, InstructionsSection, MemorySection, SkillListSection } from './PlatformViews';
import { BrowserSettingsPage, SavedCredentialsPage } from './BrowserSettings';
import { browser } from '../../browser/BrowserModel';
import { locator } from '../../location/LocationModel';

function sub(page: string): void {
  app.push(new Route('settingsPage', '', page));
}

async function reloadMe(): Promise<Me | null> {
  const api = app.api;
  if (api === null) {
    return null;
  }
  try {
    const me = await api.get<Me>('/api/me');
    app.me = me;
    return me;
  } catch (e) {
    app.showError(e as Object);
    return null;
  }
}

function twofaText(mode: string): string {
  switch (mode) {
    case 'login': return '登录时';
    case 'launch': return '每次进入 App';
    default: return '关闭';
  }
}

/** 设置首页（docs/ui.md 3.9）。 */
@ComponentV2
export struct SettingsHomePage {
  @Param isRoot: boolean = true;

  aboutToAppear(): void {
    reloadMe();
  }

  private async signOut(): Promise<void> {
    if (await confirmDialog('退出登录', '退出后需要重新输入账号密码。', '退出登录', true)) {
      app.logout();
    }
  }

  build() {
    Column() {
      TopBar({ title: '设置', leadingIcon: leadingIcon(this.isRoot), showBack: !this.isRoot, onBack: () => { app.pop(); }, onLeading: () => { app.toggleSidebar(); } })
      PageBody() {
        Blank().height(16)
        Card() {
          Row({ space: 12 }) {
            Stack() {
              Icon({ d: Lucide.userRound, iconSize: 26, color: theme.c.onBrand })
            }
            .width(48).height(48).borderRadius(24).backgroundColor(theme.c.brand)
            Column({ space: 2 }) {
              Text(app.me !== null ? (app.me.user.display_name.length > 0 ? app.me.user.display_name : app.me.user.username) : '')
                .fontSize(Type.title).fontWeight(FontWeight.Medium).fontColor(theme.c.text)
              Text(app.me !== null ? app.me.user.username + (app.me.user.email.length > 0 ? ' · ' + app.me.user.email : '') : '')
                .fontSize(Type.sub).fontColor(theme.c.text2).maxLines(1)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Icon({ d: Lucide.chevronRight, iconSize: 16, color: theme.c.text3 })
          }
          .width('100%')
          .padding(Metrics.margin)
          .onClick(() => sub('account'))
        }
        SectionHeader({ text: 'AI' })
        Card() {
          NavRow({ title: '智能体', icon: Lucide.bot, onTap: () => sub('agents') })
          NavRow({ title: 'Skills', icon: Lucide.scrollText, onTap: () => sub('skills') })
          NavRow({ title: '记忆', icon: Lucide.bookmark, onTap: () => sub('memory') })
          NavRow({ title: '指令', icon: Lucide.fileText, divider: false, onTap: () => sub('instructions') })
        }
        SectionHeader({ text: '安全' })
        Card() {
          NavRow({ title: '两步验证', icon: Lucide.shieldCheck, value: app.me !== null ? (app.me.security.totp_enabled ? twofaText(app.me.security.twofa_mode) : '未启用') : '', onTap: () => sub('security') })
          NavRow({ title: '登录的设备', icon: Lucide.smartphone, divider: false, onTap: () => sub('devices') })
        }
        SectionHeader({ text: '通用' })
        Card() {
          NavRow({ title: 'MCP 插件', icon: Lucide.puzzle, onTap: () => sub('mcp') })
          NavRow({ title: '内置浏览器', icon: Lucide.globe, value: browser.enabled ? '开' : '关', onTap: () => sub('browser') })
          ToggleRow({ title: '允许 AI 获取位置', icon: Lucide.mapPin, isOn: locator.enabled, onToggle: (v: boolean) => { locator.setEnabled(v); } })
          NavRow({ title: '通知', icon: Lucide.bell, onTap: () => sub('notify') })
          NavRow({ title: '外观', icon: Lucide.sunMoon, value: theme.mode === 'light' ? '浅色' : (theme.mode === 'dark' ? '深色' : '跟随系统'), onTap: () => sub('appearance') })
          NavRow({ title: '关于', icon: Lucide.info, divider: false, onTap: () => sub('about') })
        }
        Blank().height(20)
        Card() {
          NavRow({ title: '退出登录', icon: Lucide.logOut, danger: true, chevron: false, divider: false, onTap: () => { this.signOut(); } })
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg2)
  }
}

/** 设置的二级页。 */
@ComponentV2
export struct SettingsSubPage {
  @Param page: string = '';

  private title(): string {
    switch (this.page) {
      case 'account': return '账号';
      case 'password': return '修改密码';
      case 'security': return '两步验证';
      case 'totpSetup': return '启用两步验证';
      case 'devices': return '登录的设备';
      case 'mcp': return 'MCP 插件';
      case 'browser': return '内置浏览器';
      case 'credentials': return '已保存的网站密码';
      case 'notify': return '通知';
      case 'appearance': return '外观';
      case 'about': return '关于';
      case 'licenses': return '开源许可';
      case 'agents': return '智能体';
      case 'skills': return 'Skills';
      case 'memory': return '记忆';
      case 'instructions': return '指令';
      default: return '';
    }
  }

  build() {
    Column() {
      TopBar({ title: this.title(), showBack: true, onBack: () => { app.pop(); } })
      PageBody() {
        if (this.page === 'account') {
          AccountPage()
        } else if (this.page === 'password') {
          Blank().height(16)
          ChangePasswordForm({ onDone: () => { app.pop(); } })
        } else if (this.page === 'security') {
          SecurityPage()
        } else if (this.page === 'totpSetup') {
          TotpSetupPage()
        } else if (this.page === 'devices') {
          DevicesPage()
        } else if (this.page === 'mcp') {
          MyMcpPage()
        } else if (this.page === 'browser') {
          BrowserSettingsPage()
        } else if (this.page === 'credentials') {
          SavedCredentialsPage()
        } else if (this.page === 'notify') {
          NotifyPage()
        } else if (this.page === 'appearance') {
          AppearancePage()
        } else if (this.page === 'about') {
          AboutPage()
        } else if (this.page === 'licenses') {
          LicensesPage()
        } else if (this.page === 'agents') {
          AgentListSection()
        } else if (this.page === 'skills') {
          SkillListSection()
        } else if (this.page === 'memory') {
          MemorySection()
        } else if (this.page === 'instructions') {
          InstructionsSection()
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg2)
  }
}

@ComponentV2
struct AccountPage {
  @Local displayName: string = '';
  @Local email: string = '';
  @Local busy: boolean = false;

  aboutToAppear(): void {
    if (app.me !== null) {
      this.displayName = app.me.user.display_name;
      this.email = app.me.user.email;
    }
  }

  private async save(): Promise<void> {
    const api = app.api;
    if (api === null || this.busy) {
      return;
    }
    this.busy = true;
    try {
      const req: ProfileReq = { display_name: this.displayName.trim(), email: this.email.trim() };
      await api.patch<Object>('/api/me', req);
      await reloadMe();
      app.showToast('已保存');
    } catch (e) {
      app.showError(e as Object);
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 8 }) {
      Blank().height(8)
      Label({ text: '用户名' })
      Text(app.me !== null ? app.me.user.username : '').fontSize(Type.body).fontColor(theme.c.text2).width('100%').padding({ left: 4, bottom: 6 })
      Label({ text: '显示名' })
      Field({ text: this.displayName, onChange: (v: string) => { this.displayName = v; } })
      Label({ text: '邮箱' })
      Field({ text: this.email, placeholder: '用于邮件通知', onChange: (v: string) => { this.email = v; } })
      Blank().height(8)
      Btn({ label: '保存', loading: this.busy, onTap: () => { this.save(); } })
      Blank().height(8)
      Card() {
        NavRow({ title: '修改密码', icon: Lucide.keyRound, divider: false, onTap: () => sub('password') })
      }
    }
    .width('100%')
  }
}

const LOCK_OPTIONS: number[] = [60, 300, 900, 3600];

@ComponentV2
struct SecurityPage {
  @Local busy: boolean = false;
  @Local disablePw: string = '';
  @Local disableCode: string = '';
  @Local showDisable: boolean = false;
  @Local bioOk: boolean = false;

  aboutToAppear(): void {
    this.bioOk = biometricAvailable();
    reloadMe();
  }

  private async putSecurity(mode: string, method: string, lockAfter: number): Promise<boolean> {
    const api = app.api;
    if (api === null) {
      return false;
    }
    try {
      const req: SecurityReq = { twofa_mode: mode, launch_method: method, lock_after_s: lockAfter };
      await api.put<Object>('/api/me/security', req);
      await reloadMe();
      return true;
    } catch (e) {
      app.showError(e as Object);
      return false;
    }
  }

  /** 选生物识别：在 HUKS 生成需要生物识别的 P-256 密钥，公钥登记到服务器。 */
  private async enrollBiometric(): Promise<boolean> {
    const api = app.api;
    const me = app.me;
    if (api === null || me === null) {
      return false;
    }
    try {
      // 先清掉本机旧的
      const old = me.security.biometric_keys.find((k: BiometricKey) => k.current_device === true);
      if (old !== undefined) {
        try {
          await api.del('/api/me/biometric-keys/' + enc(old.id));
        } catch (e) {
          // 忽略
        }
      }
      if (prefs.bioAlias.length > 0) {
        await deleteBiometricKey(prefs.bioAlias);
      }
      const alias = 'limon_bio_' + (me.token_id.length > 0 ? me.token_id : String(Date.now()));
      const pub = await createBiometricKey(alias);
      const req: BiometricKeyReq = { public_key: pub, label: app.deviceName() };
      const r = await api.post<KeyIdResp>('/api/me/biometric-keys', req);
      prefs.setBio(r.key_id, alias);
      return true;
    } catch (e) {
      app.showToast('生物识别登记失败：' + errorText(e as Object), true);
      return false;
    }
  }

  private async setMethod(method: string): Promise<void> {
    const me = app.me;
    if (me === null || this.busy) {
      return;
    }
    this.busy = true;
    try {
      if (method === 'biometric' && !(await this.enrollBiometric())) {
        return;
      }
      await this.putSecurity(me.security.twofa_mode, method, me.security.lock_after_s);
    } finally {
      this.busy = false;
    }
  }

  private async disableTotp(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      const req: TotpDisableReq = { password: this.disablePw, code: this.disableCode.trim() };
      await api.post<Object>('/api/me/totp/disable', req);
      this.showDisable = false;
      this.disablePw = '';
      this.disableCode = '';
      await reloadMe();
      app.showToast('已关闭两步验证');
    } catch (e) {
      app.showError(e as Object);
    }
  }

  build() {
    Column({ space: 8 }) {
      if (app.me !== null) {
        SectionHeader({ text: '两步验证' })
        Card() {
          if (!app.me.security.totp_enabled) {
            NavRow({ title: '启用', icon: Lucide.shieldCheck, divider: false, onTap: () => sub('totpSetup') })
          } else {
            NavRow({ title: '已启用', icon: Lucide.shieldCheck, chevron: false })
            NavRow({ title: '关闭两步验证', danger: true, chevron: false, divider: false, onTap: () => { this.showDisable = !this.showDisable; } })
          }
        }
        if (this.showDisable) {
          Label({ text: '密码' })
          Field({ text: this.disablePw, secure: true, onChange: (v: string) => { this.disablePw = v; } })
          Label({ text: '验证码' })
          Field({ text: this.disableCode, numeric: true, maxLength: 6, onChange: (v: string) => { this.disableCode = v; } })
          Btn({ label: '关闭两步验证', kind: ButtonKind.DANGER, onTap: () => { this.disableTotp(); } })
        }
        if (app.me.security.totp_enabled) {
          SectionHeader({ text: '验证时机' })
          Segmented({
            items: ['关闭', '登录时', '每次进入 App'],
            selected: app.me.security.twofa_mode === 'launch' ? 2 : (app.me.security.twofa_mode === 'login' ? 1 : 0),
            onSelect: (i: number) => {
              const me = app.me;
              if (me !== null) {
                this.putSecurity(['off', 'login', 'launch'][i], me.security.launch_method, me.security.lock_after_s);
              }
            }
          })
          if (app.me.security.twofa_mode === 'launch') {
            Row({ space: 4 }) {
              Text('进入 App 的验证方式').fontSize(Type.sub).fontColor(theme.c.text2)
              if (!this.bioOk) {
                InfoButton({ text: '这台设备没有可用的指纹或人脸，只能用验证码。' })
              }
            }
            .width('100%')
            .padding({ left: 4, top: 18, bottom: 6 })
            Segmented({
              items: ['验证码', '生物识别'],
              selected: app.me.security.launch_method === 'biometric' ? 1 : 0,
              onSelect: (i: number) => {
                if (i === 1 && !this.bioOk) {
                  app.showToast('这台设备没有可用的指纹或人脸', true);
                  return;
                }
                this.setMethod(i === 1 ? 'biometric' : 'totp');
              }
            })
            .opacity(this.bioOk ? 1 : 0.6)
            SectionHeader({ text: '离开多久后要重新验证' })
            Segmented({
              items: ['1 分钟', '5 分钟', '15 分钟', '60 分钟'],
              selected: Math.max(0, LOCK_OPTIONS.indexOf(app.me.security.lock_after_s)),
              onSelect: (i: number) => {
                const me = app.me;
                if (me !== null) {
                  this.putSecurity(me.security.twofa_mode, me.security.launch_method, LOCK_OPTIONS[i]);
                }
              }
            })
          }
        }
      }
    }
    .width('100%')
  }
}

@ComponentV2
struct TotpSetupPage {
  @Local secret: string = '';
  @Local url: string = '';
  @Local codes: string[] = [];
  @Local busy: boolean = false;
  @Local error: string = '';
  @Local inputKey: number = 0;

  aboutToAppear(): void {
    this.setup();
  }

  private async setup(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      const r = await api.post<TotpSetupResp>('/api/me/totp/setup');
      this.secret = r.secret;
      this.url = r.otpauth_url;
    } catch (e) {
      this.error = errorText(e as Object);
    }
  }

  private async enable(code: string): Promise<void> {
    const api = app.api;
    if (api === null || this.busy) {
      return;
    }
    this.busy = true;
    this.error = '';
    try {
      const req: CodeReq = { code: code };
      const r = await api.post<RecoveryCodesResp>('/api/me/totp/enable', req);
      this.codes = r.recovery_codes;
      reloadMe();
    } catch (e) {
      this.error = errorText(e as Object);
      this.inputKey++;
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 12 }) {
      if (this.codes.length > 0) {
        Text('恢复码').fontSize(Type.title).fontWeight(FontWeight.Medium).fontColor(theme.c.text).margin({ top: 16 })
        Text('每个只能用一次，手机丢了时用来登录。').fontSize(Type.sub).fontColor(theme.c.text2)
        Card() {
          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
            ForEach(this.codes, (c: string) => {
              Text(c).fontSize(Type.body).fontFamily('monospace').fontColor(theme.c.text).width('48%').padding({ top: 6, bottom: 6 })
            }, (c: string) => c)
          }
          .padding(Metrics.margin)
        }
        Btn({ label: '复制', kind: ButtonKind.SECONDARY, icon: Lucide.copy, onTap: () => { copyText(this.codes.join('\n')); app.showToast('已复制'); } })
        Btn({ label: '我已保存', onTap: () => { app.pop(); } })
      } else if (this.url.length > 0) {
        Text('用验证器 App 扫码').fontSize(Type.title).fontWeight(FontWeight.Medium).fontColor(theme.c.text).margin({ top: 16 })
        QRCode(this.url).width(200).height(200).color('#000000').backgroundColor('#FFFFFF').padding(8).borderRadius(8)
        Row({ space: 8 }) {
          Text(this.secret).fontSize(Type.sub).fontFamily('monospace').fontColor(theme.c.text).layoutWeight(1)
            .copyOption(CopyOptions.LocalDevice)
          Icon({ d: Lucide.copy, iconSize: 18, color: theme.c.text2 })
            .onClick(() => { copyText(this.secret); app.showToast('已复制'); })
        }
        .width('100%')
        .padding(12)
        .borderRadius(Metrics.controlRadius)
        .backgroundColor(theme.c.bg)
        Text('输入验证器显示的 6 位验证码').fontSize(Type.sub).fontColor(theme.c.text2)
        ForEach([this.inputKey], (k: number) => {
          CodeInput({ busy: this.busy, onComplete: (code: string) => { this.enable(code); } })
        }, (k: number) => 'c' + k)
      } else if (this.error.length === 0) {
        LoadingProgress().width(32).height(32).color(theme.c.text3).margin(40)
      }
      if (this.error.length > 0) {
        Text(this.error).fontSize(Type.sub).fontColor(theme.c.danger)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
  }
}

@ComponentV2
struct DevicesPage {
  @Local tokens: TokenInfo[] = [];

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      this.tokens = await api.get<TokenInfo[]>('/api/me/tokens');
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private async revoke(t: TokenInfo): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    if (!(await confirmDialog('注销设备', '「' + t.device_name + '」需要重新登录。', '注销', true))) {
      return;
    }
    try {
      await api.del('/api/me/tokens/' + enc(t.id));
      this.load();
    } catch (e) {
      app.showError(e as Object);
    }
  }

  build() {
    Column() {
      Blank().height(16)
      Card() {
        ForEach(this.tokens, (t: TokenInfo, i: number) => {
          Column() {
            Row({ space: 12 }) {
              Icon({ d: Lucide.smartphone, iconSize: 20, color: theme.c.text2 })
              Column({ space: 2 }) {
                Row({ space: 6 }) {
                  Text(t.device_name.length > 0 ? t.device_name : t.platform).fontSize(Type.body).fontColor(theme.c.text).maxLines(1)
                  if (t.current) {
                    Text('本机').fontSize(Type.small).fontColor(theme.c.onBrand)
                      .padding({ left: 6, right: 6, top: 1, bottom: 1 }).borderRadius(4).backgroundColor(theme.c.brand)
                  }
                }
                Text(t.platform + ' · ' + t.last_ip + ' · ' + formatTime(t.last_seen)).fontSize(Type.small).fontColor(theme.c.text2).maxLines(1)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              if (!t.current) {
                Text('注销').fontSize(Type.sub).fontColor(theme.c.danger).onClick(() => { this.revoke(t); })
              }
            }
            .width('100%')
            .padding({ left: Metrics.margin, right: Metrics.margin, top: 12, bottom: 12 })
            if (i < this.tokens.length - 1) {
              Divider().strokeWidth(0.5).color(theme.c.separator).margin({ left: 48 })
            }
          }
        }, (t: TokenInfo) => t.id)
      }
    }
    .width('100%')
  }
}

/** 设置 → MCP 插件：上半服务器提供的（只读），下半我的私有 MCP（只能 HTTP）。 */
@ComponentV2
struct MyMcpPage {
  @Local list: McpServer[] = [];
  @Local loading: boolean = true;

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      this.list = await api.get<McpServer[]>('/api/mcp');
    } catch (e) {
      app.showError(e as Object);
    } finally {
      this.loading = false;
    }
  }

  private async toggle(m: McpServer, v: boolean): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      await api.put<Object>('/api/mcp/' + enc(m.id), mcpInputOf(m, v));
    } catch (e) {
      app.showError(e as Object);
    }
    this.load();
  }

  @Builder
  addButton() {
    Text('新增').fontSize(Type.sub).fontColor(theme.c.accent)
      .onClick(() => { app.push(new Route('mcpEdit', '', 'user')); })
  }

  build() {
    Column() {
      SectionHeader({ text: '服务器提供' })
      Card() {
        if (this.list.filter((m: McpServer) => m.scope === 'global').length === 0) {
          Text(this.loading ? '' : '没有').fontSize(Type.body).fontColor(theme.c.text2).padding(16)
        }
        ForEach(this.list.filter((m: McpServer) => m.scope === 'global'), (m: McpServer) => {
          McpRow({ m: m, editable: false })
        }, (m: McpServer) => m.id + m.status.state)
      }
      SectionHeader({ text: '我的', trailing: () => { this.addButton(); } })
      Card() {
        if (this.list.filter((m: McpServer) => m.scope === 'user').length === 0) {
          Text(this.loading ? '' : '还没有私有 MCP').fontSize(Type.body).fontColor(theme.c.text2).padding(16)
        }
        ForEach(this.list.filter((m: McpServer) => m.scope === 'user'), (m: McpServer) => {
          McpRow({
            m: m,
            onToggle: (v: boolean) => { this.toggle(m, v); },
            onTap: () => { app.push(new Route('mcpEdit', m.id, 'user')); }
          })
        }, (m: McpServer) => m.id + m.enabled + m.status.state + m.name)
      }
    }
    .width('100%')
  }
}

@ComponentV2
struct NotifyPage {
  @Local email: EmailPrefs | null = null;
  @Local system: boolean = true;

  aboutToAppear(): void {
    this.system = prefs.systemNotify;
    this.load();
  }

  private async load(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      const p = await api.get<NotifyPrefs>('/api/me/notify-prefs');
      this.email = p.email;
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private async setEmail(key: string, v: boolean): Promise<void> {
    const api = app.api;
    const cur = this.email;
    if (api === null || cur === null) {
      return;
    }
    const next: EmailPrefs = {
      task_done: key === 'task_done' ? v : cur.task_done,
      task_failed: key === 'task_failed' ? v : cur.task_failed,
      confirm: key === 'confirm' ? v : cur.confirm,
      session_error: key === 'session_error' ? v : cur.session_error
    };
    this.email = next;
    try {
      const body: NotifyPrefs = { email: next };
      await api.put<Object>('/api/me/notify-prefs', body);
    } catch (e) {
      this.email = cur;
      app.showError(e as Object);
    }
  }

  private hasEmail(): boolean {
    return app.me !== null && app.me.user.email.length > 0;
  }

  build() {
    Column() {
      SectionHeader({ text: '系统通知' })
      Card() {
        ToggleRow({
          title: '系统通知',
          isOn: this.system,
          divider: false,
          onToggle: (v: boolean) => {
            this.system = v;
            prefs.setSystemNotify(v);
            if (v) {
              Notifier.requestPermission();
            }
          }
        })
      }
      SectionHeader({ text: '邮件通知' })
      if (!this.hasEmail()) {
        Text('没有邮箱，请联系管理员设置').fontSize(Type.sub).fontColor(theme.c.text2).width('100%').padding({ left: 4, bottom: 8 })
      }
      if (this.email !== null) {
        Card() {
          ToggleRow({ title: '任务完成', isOn: this.email.task_done, active: this.hasEmail(), onToggle: (v: boolean) => { this.setEmail('task_done', v); } })
          ToggleRow({ title: '任务失败', isOn: this.email.task_failed, active: this.hasEmail(), onToggle: (v: boolean) => { this.setEmail('task_failed', v); } })
          ToggleRow({ title: '等待确认', isOn: this.email.confirm, active: this.hasEmail(), onToggle: (v: boolean) => { this.setEmail('confirm', v); } })
          ToggleRow({ title: '会话出错', isOn: this.email.session_error, active: this.hasEmail(), divider: false, onToggle: (v: boolean) => { this.setEmail('session_error', v); } })
        }
      }
    }
    .width('100%')
  }
}

@ComponentV2
struct AppearancePage {
  build() {
    Column() {
      SectionHeader({ text: '外观' })
      Segmented({
        items: ['跟随系统', '浅色', '深色'],
        selected: theme.mode === 'light' ? 1 : (theme.mode === 'dark' ? 2 : 0),
        onSelect: (i: number) => {
          const mode = ['system', 'light', 'dark'][i];
          prefs.setThemeMode(mode);
          theme.mode = mode;
        }
      })
    }
    .width('100%')
  }
}

@ComponentV2
struct AboutPage {
  build() {
    Column() {
      Column({ space: 8 }) {
        Mascot({ mascotSize: 80 })
        Text('Limon').fontSize(Type.title).fontWeight(FontWeight.Medium).fontColor(theme.c.text)
        Text('版本 ' + app.appVersion).fontSize(Type.sub).fontColor(theme.c.text2)
      }
      .padding({ top: 24, bottom: 12 })
      Card() {
        NavRow({ title: '内核', value: coreVersion(), chevron: false })
        NavRow({ title: '服务器', value: prefs.server.split('#')[0], chevron: false })
        NavRow({ title: '服务器版本', value: app.serverVersion, chevron: false })
        NavRow({ title: '开源许可', divider: false, onTap: () => sub('licenses') })
      }
    }
    .width('100%')
  }
}

class License {
  name: string;
  license: string;

  constructor(name: string, license: string) {
    this.name = name;
    this.license = license;
  }
}

const LICENSES: License[] = [
  new License('Lucide 图标', 'ISC'),
  new License('napi-ohos', 'MIT'),
  new License('tokio', 'MIT'),
  new License('reqwest', 'MIT / Apache-2.0'),
  new License('rustls / ring', 'Apache-2.0 / ISC'),
  new License('tokio-tungstenite', 'MIT'),
  new License('serde / serde_json', 'MIT / Apache-2.0'),
  new License('markdown-it', 'MIT'),
  new License('KaTeX', 'MIT'),
  new License('highlight.js', 'BSD-3-Clause'),
  new License('DOMPurify', 'Apache-2.0 / MPL-2.0'),
];

@ComponentV2
struct LicensesPage {
  build() {
    Column() {
      Blank().height(16)
      Card() {
        ForEach(LICENSES, (l: License, i: number) => {
          NavRow({ title: l.name, value: l.license, chevron: false, divider: i < LICENSES.length - 1 })
        }, (l: License) => l.name)
      }
    }
    .width('100%')
  }
}
