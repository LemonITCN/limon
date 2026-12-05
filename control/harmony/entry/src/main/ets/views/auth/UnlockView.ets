import { app } from '../../model/AppModel';
import { prefs } from '../../model/Prefs';
import { BiometricKey, BiometricUnlockReq, CodeReq, NonceResp, PasswordReq } from '../../model/Types';
import { errorText, unlockMessage } from '../../core/Api';
import { biometricAvailable, biometricSign, hasBiometricKey } from '../../core/Secure';
import { theme, Type } from '../../theme/Theme';
import { Lucide } from '../../theme/Lucide';
import { Icon, Mascot } from '../../components/Icon';
import { Btn, ButtonKind, Field, Label } from '../../components/Controls';
import { confirmDialog } from '../../components/Dialogs';
import { CodeInput } from './CodeInput';

/** 解锁（docs/ui.md 3.2、docs/security.md 2.3）：生物识别或验证码。全屏遮罩。 */
@ComponentV2
export struct UnlockView {
  @Local useCode: boolean = true;
  @Local bioReady: boolean = false;
  @Local busy: boolean = false;
  @Local error: string = '';
  @Local inputKey: number = 0;

  aboutToAppear(): void {
    this.prepare();
  }

  private async prepare(): Promise<void> {
    const me = app.me;
    const wantBio = me !== null && me.security.launch_method === 'biometric';
    const keyId = this.currentKeyId();
    const ok = wantBio && keyId.length > 0 && prefs.bioAlias.length > 0 &&
      biometricAvailable() && await hasBiometricKey(prefs.bioAlias);
    this.bioReady = ok;
    this.useCode = !ok;
    if (ok) {
      this.unlockBio();
    }
  }

  /** 本机登记的生物识别密钥 ID：优先用服务器标的本机那把（锁定时 /api/me 也能取到）。 */
  private currentKeyId(): string {
    const me = app.me;
    if (me !== null) {
      const k = me.security.biometric_keys.find((x: BiometricKey) => x.current_device === true);
      if (k !== undefined) {
        return k.id;
      }
    }
    return prefs.bioKeyId;
  }

  private async unlockBio(): Promise<void> {
    const api = app.api;
    if (api === null || this.busy) {
      return;
    }
    this.busy = true;
    this.error = '';
    try {
      const c = await api.post<NonceResp>('/api/auth/unlock/challenge');
      // 挑战里带着本机令牌 ID（锁定时也能取到）
      const msg = unlockMessage((c.token_id ?? '').length > 0 ? c.token_id : (app.me?.token_id ?? ''), c.nonce);
      const sig = await biometricSign(prefs.bioAlias, msg, '解锁 Limon');
      const req: BiometricUnlockReq = { key_id: this.currentKeyId(), nonce: c.nonce, signature: sig };
      await api.post<Object>('/api/auth/unlock/biometric', req);
      await app.onUnlocked();
    } catch (e) {
      this.error = errorText(e as Object);
    } finally {
      this.busy = false;
    }
  }

  private async unlockCode(code: string): Promise<void> {
    const api = app.api;
    if (api === null || this.busy) {
      return;
    }
    this.busy = true;
    this.error = '';
    try {
      const req: CodeReq = { code: code };
      await api.post<Object>('/api/auth/unlock', req);
      await app.onUnlocked();
    } catch (e) {
      this.error = errorText(e as Object);
      this.inputKey++;
    } finally {
      this.busy = false;
    }
  }

  private async signOut(): Promise<void> {
    if (await confirmDialog('退出登录', '退出后需要重新输入账号密码。', '退出登录', true)) {
      app.logout();
    }
  }

  build() {
    Column({ space: 16 }) {
      Mascot({ mascotSize: 88 })
      Text(app.me !== null ? (app.me.user.display_name.length > 0 ? app.me.user.display_name : app.me.user.username) : '')
        .fontSize(Type.title)
        .fontWeight(FontWeight.Medium)
        .fontColor(theme.c.text)
      if (this.useCode) {
        Text('输入验证码解锁').fontSize(Type.body).fontColor(theme.c.text2)
        ForEach([this.inputKey], (k: number) => {
          CodeInput({ busy: this.busy, onComplete: (code: string) => { this.unlockCode(code); } })
        }, (k: number) => 'code' + k)
        if (this.bioReady) {
          Text('使用生物识别解锁').fontSize(Type.body).fontColor(theme.c.accent)
            .onClick(() => { this.useCode = false; this.unlockBio(); })
        }
      } else {
        Btn({ label: '使用指纹 / 人脸解锁', icon: Lucide.fingerprint, full: false, loading: this.busy, onTap: () => { this.unlockBio(); } })
        Text('改用验证码').fontSize(Type.body).fontColor(theme.c.accent)
          .onClick(() => { this.useCode = true; this.error = ''; })
      }
      if (this.error.length > 0) {
        Row({ space: 6 }) {
          Icon({ d: Lucide.circleAlert, iconSize: 16, color: theme.c.danger })
          Text(this.error).fontSize(Type.sub).fontColor(theme.c.danger)
        }
      }
      Blank().height(24)
      Text('退出登录').fontSize(Type.body).fontColor(theme.c.text2).onClick(() => { this.signOut(); })
    }
    .width('100%')
    .height('100%')
    .padding(24)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(theme.c.bg)
    .onClick(() => {})
  }
}

/** 改密码（管理员要求改密码时登录后先进这页；设置里「修改密码」也用它）。 */
@ComponentV2
export struct ChangePasswordForm {
  @Param forced: boolean = false;
  @Event onDone: () => void = () => {};
  @Local oldPw: string = '';
  @Local newPw: string = '';
  @Local newPw2: string = '';
  @Local busy: boolean = false;
  @Local error: string = '';

  private async submit(): Promise<void> {
    const api = app.api;
    if (api === null || this.busy) {
      return;
    }
    if (this.newPw.length < 10) {
      this.error = '新密码至少 10 位';
      return;
    }
    if (this.newPw !== this.newPw2) {
      this.error = '两次输入的新密码不一致';
      return;
    }
    this.busy = true;
    this.error = '';
    try {
      const req: PasswordReq = { old_password: this.oldPw, new_password: this.newPw };
      await api.post<Object>('/api/me/password', req);
      app.showToast('密码已修改');
      this.onDone();
    } catch (e) {
      this.error = errorText(e as Object);
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 8 }) {
      if (this.forced) {
        Text('管理员要求修改密码').fontSize(Type.title).fontWeight(FontWeight.Medium).fontColor(theme.c.text)
          .margin({ bottom: 8 })
      }
      Label({ text: '原密码' })
      Field({ text: this.oldPw, secure: true, onChange: (v: string) => { this.oldPw = v; } })
      Label({ text: '新密码（至少 10 位）' })
      Field({ text: this.newPw, secure: true, onChange: (v: string) => { this.newPw = v; } })
      Label({ text: '再次输入新密码' })
      Field({ text: this.newPw2, secure: true, onChange: (v: string) => { this.newPw2 = v; }, onSubmit: () => { this.submit(); } })
      if (this.error.length > 0) {
        Text(this.error).fontSize(Type.sub).fontColor(theme.c.danger).width('100%').margin({ top: 4 })
      }
      Blank().height(12)
      Btn({ label: '修改密码', loading: this.busy, onTap: () => { this.submit(); } })
      if (this.forced) {
        Btn({ label: '退出登录', kind: ButtonKind.PLAIN, onTap: () => { app.logout(); } })
      }
    }
    .width('100%')
  }
}

@ComponentV2
export struct ChangePasswordView {
  build() {
    Scroll() {
      Column() {
        Mascot({ mascotSize: 80 }).margin({ bottom: 20 })
        ChangePasswordForm({ forced: true, onDone: () => { app.afterSignIn(false); } })
      }
      .width('100%')
      .constraintSize({ maxWidth: 420 })
      .padding({ left: 24, right: 24, top: 56, bottom: 40 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .backgroundColor(theme.c.bg)
  }
}
