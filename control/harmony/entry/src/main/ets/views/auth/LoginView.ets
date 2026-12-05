import { scanBarcode, scanCore } from '@kit.ScanKit';
import { app } from '../../model/AppModel';
import { prefs } from '../../model/Prefs';
import { normalizeServerAddress, errorText } from '../../core/Api';
import { theme, Type, Metrics } from '../../theme/Theme';
import { Lucide } from '../../theme/Lucide';
import { Icon, IconButton } from '../../components/Icon';
import { Btn, ButtonKind, Field, Label } from '../../components/Controls';
import { CodeInput } from './CodeInput';

/** 登录（docs/ui.md 3.1）：服务器地址 + 用户名 + 密码；需要时第二步输验证码或恢复码。 */
@ComponentV2
export struct LoginView {
  @Local server: string = '';
  @Local username: string = '';
  @Local password: string = '';
  @Local ticket: string = '';
  @Local recovery: boolean = false;
  @Local recoveryCode: string = '';
  @Local busy: boolean = false;
  @Local error: string = '';
  @Local showHistory: boolean = false;

  aboutToAppear(): void {
    this.server = prefs.server;
    this.username = prefs.lastUsername;
  }

  private async submit(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.error = '';
    let server = '';
    try {
      server = normalizeServerAddress(this.server);
    } catch (e) {
      this.error = errorText(e as Object);
      return;
    }
    if (this.username.trim().length === 0 || this.password.length === 0) {
      this.error = '请填写用户名和密码';
      return;
    }
    this.busy = true;
    try {
      const t = await app.login(server, this.username.trim(), this.password);
      this.server = server;
      if (t.length > 0) {
        this.ticket = t;
      }
    } catch (e) {
      this.error = errorText(e as Object);
    } finally {
      this.busy = false;
    }
  }

  private async submitCode(code: string): Promise<void> {
    if (this.busy || code.trim().length === 0) {
      return;
    }
    this.error = '';
    this.busy = true;
    try {
      await app.loginTotp(this.ticket, code.trim());
    } catch (e) {
      this.error = errorText(e as Object);
    } finally {
      this.busy = false;
    }
  }

  private async scan(): Promise<void> {
    try {
      const opts: scanBarcode.ScanOptions = { scanTypes: [scanCore.ScanType.QR_CODE], enableMultiMode: false, enableAlbum: true };
      const r = await scanBarcode.startScanForResult(this.getUIContext().getHostContext() as Context, opts);
      if (r.originalValue.length > 0) {
        this.server = r.originalValue.trim();
      }
    } catch (e) {
      // 用户取消
    }
  }

  @Builder
  brand() {
    Column({ space: 10 }) {
      Image($r('app.media.startIcon')).width(72).height(72).borderRadius(16)
      Text('Limon').fontSize(Type.largeTitle).fontWeight(FontWeight.Bold).fontColor(theme.c.text)
    }
    .margin({ bottom: 24 })
  }

  @Builder
  passwordStep() {
    Column({ space: 8 }) {
      Label({ text: '服务器地址' })
      Row({ space: 6 }) {
        Field({
          text: this.server,
          placeholder: 'host:8443#sha256-…',
          mono: true,
          onChange: (v: string) => { this.server = v; }
        }).layoutWeight(1)
        if (prefs.serverHistory.length > 0) {
          IconButton({ d: Lucide.clock, btnSize: 46, bg: theme.c.bg2, onTap: () => { this.showHistory = !this.showHistory; } })
        }
        if (app.compact) {
          IconButton({ d: Lucide.scanQrCode, btnSize: 46, bg: theme.c.bg2, onTap: () => { this.scan(); } })
        }
      }
      if (this.showHistory) {
        Column() {
          ForEach(prefs.serverHistory, (s: string) => {
            Text(s)
              .fontSize(Type.sub)
              .fontFamily('monospace')
              .fontColor(theme.c.text)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .padding({ left: 12, right: 12, top: 10, bottom: 10 })
              .onClick(() => {
                this.server = s;
                this.showHistory = false;
              })
          }, (s: string) => s)
        }
        .width('100%')
        .borderRadius(Metrics.controlRadius)
        .backgroundColor(theme.c.bg2)
      }
      Label({ text: '用户名' })
      Field({ text: this.username, placeholder: '用户名', onChange: (v: string) => { this.username = v; } })
      Label({ text: '密码' })
      Field({
        text: this.password,
        placeholder: '密码',
        secure: true,
        onChange: (v: string) => { this.password = v; },
        onSubmit: () => { this.submit(); }
      })
      Blank().height(12)
      Btn({ label: '登录', loading: this.busy, onTap: () => { this.submit(); } })
    }
    .width('100%')
  }

  @Builder
  codeStep() {
    Column({ space: 14 }) {
      Text(this.recovery ? '输入恢复码' : '输入验证码').fontSize(Type.title).fontWeight(FontWeight.Medium).fontColor(theme.c.text)
      if (this.recovery) {
        Field({
          text: this.recoveryCode,
          placeholder: '恢复码',
          mono: true,
          autoFocus: true,
          onChange: (v: string) => { this.recoveryCode = v; },
          onSubmit: () => { this.submitCode(this.recoveryCode); }
        })
        Btn({ label: '登录', loading: this.busy, onTap: () => { this.submitCode(this.recoveryCode); } })
      } else {
        CodeInput({ busy: this.busy, onComplete: (code: string) => { this.submitCode(code); } })
      }
      Row({ space: 24 }) {
        Text(this.recovery ? '使用验证码' : '使用恢复码')
          .fontSize(Type.body)
          .fontColor(theme.c.accent)
          .onClick(() => { this.recovery = !this.recovery; this.error = ''; })
        Text('返回')
          .fontSize(Type.body)
          .fontColor(theme.c.text2)
          .onClick(() => { this.ticket = ''; this.error = ''; this.recovery = false; })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
  }

  build() {
    Scroll() {
      Column() {
        this.brand()
        if (this.ticket.length === 0) {
          this.passwordStep()
        } else {
          this.codeStep()
        }
        if (this.error.length > 0) {
          Row({ space: 6 }) {
            Icon({ d: Lucide.circleAlert, iconSize: 16, color: theme.c.danger })
            Text(this.error).fontSize(Type.sub).fontColor(theme.c.danger).layoutWeight(1)
          }
          .width('100%')
          .margin({ top: 14 })
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: 420 })
      .padding({ left: 24, right: 24, top: 64, bottom: 40 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
    .backgroundColor(theme.c.bg)
  }
}
