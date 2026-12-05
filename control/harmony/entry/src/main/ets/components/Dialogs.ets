import { UIContext } from '@kit.ArkUI';
import { theme, Type, Metrics } from '../theme/Theme';
import { Btn, ButtonKind, Field } from './Controls';

/** 文字输入对话框的请求。 */
export class PromptReq {
  title: string;
  value: string;
  placeholder: string;
  done: (v: string | null) => void;

  constructor(title: string, value: string, placeholder: string, done: (v: string | null) => void) {
    this.title = title;
    this.value = value;
    this.placeholder = placeholder;
    this.done = done;
  }
}

@ObservedV2
export class DialogState {
  @Trace prompt: PromptReq | null = null;
  ui: UIContext | null = null;
}

export const dialogs: DialogState = new DialogState();

/** 输入一行文字（重命名等）；取消返回 null。 */
export function askText(title: string, value: string, placeholder: string): Promise<string | null> {
  return new Promise<string | null>((resolve) => {
    dialogs.prompt = new PromptReq(title, value, placeholder, (v: string | null) => {
      dialogs.prompt = null;
      resolve(v);
    });
  });
}

/** 确认对话框。 */
export function confirmDialog(title: string, message: string, ok: string, danger: boolean): Promise<boolean> {
  return new Promise<boolean>((resolve) => {
    const ui = dialogs.ui;
    if (ui === null) {
      resolve(false);
      return;
    }
    ui.showAlertDialog({
      title: title,
      message: message,
      autoCancel: true,
      primaryButton: { value: '取消', action: () => resolve(false) },
      secondaryButton: { value: ok, fontColor: danger ? theme.c.danger : theme.c.accent, action: () => resolve(true) },
      cancel: () => resolve(false)
    });
  });
}

/** 页面根上的输入对话框宿主。 */
@ComponentV2
export struct PromptHost {
  @Local value: string = '';
  @Local shownFor: PromptReq | null = null;

  build() {
    if (dialogs.prompt !== null) {
      Stack() {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(theme.c.scrim)
          .onClick(() => {
            if (dialogs.prompt !== null) {
              dialogs.prompt.done(null);
            }
          })
        Column({ space: 14 }) {
          Text(dialogs.prompt.title).fontSize(Type.title).fontWeight(FontWeight.Medium).fontColor(theme.c.text)
          Field({
            text: dialogs.prompt.value,
            placeholder: dialogs.prompt.placeholder,
            autoFocus: true,
            onChange: (v: string) => { this.value = v; },
            onSubmit: () => this.submit()
          })
          Row({ space: 10 }) {
            Btn({ label: '取消', kind: ButtonKind.SECONDARY, full: false, onTap: () => {
              if (dialogs.prompt !== null) {
                dialogs.prompt.done(null);
              }
            } }).layoutWeight(1)
            Btn({ label: '确定', full: false, onTap: () => this.submit() }).layoutWeight(1)
          }
          .width('100%')
        }
        .width('86%')
        .constraintSize({ maxWidth: 400 })
        .padding(20)
        .borderRadius(Metrics.cardRadius + 4)
        .backgroundColor(theme.c.bg)
        .onAppear(() => {
          if (dialogs.prompt !== null) {
            this.value = dialogs.prompt.value;
          }
        })
      }
      .width('100%')
      .height('100%')
    }
  }

  private submit(): void {
    const p = dialogs.prompt;
    if (p !== null) {
      p.done(this.value.trim());
    }
  }
}
