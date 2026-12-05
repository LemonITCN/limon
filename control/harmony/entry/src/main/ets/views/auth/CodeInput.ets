import { theme, Metrics } from '../../theme/Theme';

/** 6 位验证码输入：自动聚焦，输满 6 位（包括粘贴整串）自动提交。 */
@ComponentV2
export struct CodeInput {
  @Param busy: boolean = false;
  @Event onComplete: (code: string) => void = (code: string) => {};
  @Local code: string = '';

  build() {
    TextInput({ text: this.code, placeholder: '000000' })
      .type(InputType.Number)
      .maxLength(6)
      .fontSize(28)
      .fontFamily('monospace')
      .letterSpacing(10)
      .textAlign(TextAlign.Center)
      .fontColor(theme.c.text)
      .placeholderColor(theme.c.text3)
      .backgroundColor(theme.c.bg2)
      .caretColor(theme.c.accent)
      .borderRadius(Metrics.controlRadius)
      .height(60)
      .width('100%')
      .constraintSize({ maxWidth: 280 })
      .defaultFocus(true)
      .enabled(!this.busy)
      .onChange((v: string) => {
        const digits = v.replace(/\D/g, '').substring(0, 6);
        this.code = digits;
        if (digits.length === 6) {
          this.onComplete(digits);
        }
      })
  }
}
