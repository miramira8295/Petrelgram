import { canReturnToPreviousTdAccount, getAuthService } from '../../tdkit/Globals';
import { TdError } from '../../tdkit/TdTypes';
import {
  COLOR_ICON_SECONDARY, COLOR_PRIMARY, COLOR_TEXT_PRIMARY
} from '../../util/theme';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { str } from '../../util/strings';
import { authErrorText } from '../../util/authErrorText';
import { containerBlur, overlayMaterial, MATERIAL_EPOCH } from '../../util/overlayMaterial';
import { computeLoginLayout, LoginLayoutMetrics } from '../../util/loginLayoutModel';
import { adaptiveSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { LoginArtwork } from './LoginArtwork';
import {
  loginOnAccentColor, LoginStatusBanner, runLoginShakeKeyframe
} from './LoginUiParts';

@Preview
@Component
export struct PasswordPage {
  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenWidthVp: number = 402;
  @StorageProp('screenHeightVp') private screenHeightVp: number = 844;
  @StorageProp('keyboardHeightVp') private keyboardHeightVp: number = 0;
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;

  @State private password: string = '';
  @State private passwordHint: string = '';
  @State private hasRecoveryEmail: boolean = false;
  @State private recoveryEmailPattern: string = '';
  @State private errorText: string = '';
  @State private busy: boolean = false;
  @State private inputFocused: boolean = false;
  @State private shakeX: number = 0;

  // Group 14 #2: 登录前恢复邮箱找回密码抽屉状态
  // recoveryStep: 0 = 确认发码, 1 = 输入恢复码与新密码, 2 = 移除两步验证二次确认
  @State private recoverySheetOpen: boolean = false;
  @State private recoveryStep: number = 0;
  @State private recoveryCode: string = '';
  @State private newPassword: string = '';
  @State private confirmNewPassword: string = '';
  @State private recoveryBusy: boolean = false;
  @State private recoveryError: string = '';
  @State private recoveryNotice: string = '';

  private disposed: boolean = false;
  private recoverySessionSeq: number = 0;

  aboutToAppear(): void {
    this.disposed = false;
    const auth = getAuthService();
    this.passwordHint = auth.getPasswordHint();
    this.hasRecoveryEmail = auth.hasPasswordRecoveryEmail();
    this.recoveryEmailPattern = auth.getRecoveryEmailPattern();
  }

  aboutToDisappear(): void {
    this.disposed = true;
  }

  private submitPassword(): void {
    if (this.busy || this.password === '') { return; }
    this.busy = true;
    this.errorText = '';
    getAuthService().submitPassword(this.password).catch((caught: TdError): void => {
      if (this.disposed) { return; }
      // 密码错误保留已输入内容，方便用户就地修改。
      this.errorText = authErrorText(caught.message);
      runLoginShakeKeyframe(this.getUIContext(), (x: number): void => {
        this.shakeX = x;
      });
    }).finally((): void => {
      if (!this.disposed) {
        this.busy = false;
      }
    });
  }

  private openRecoverySheet(): void {
    this.recoverySessionSeq += 1;
    // 若当前登录流程已成功请求过恢复码，重开直接回到输入步，避免强迫重发；不持久化明文。
    this.recoveryStep = getAuthService().hasRequestedPasswordRecovery() ? 1 : 0;
    this.recoveryCode = '';
    this.newPassword = '';
    this.confirmNewPassword = '';
    this.recoveryBusy = false;
    this.recoveryError = '';
    this.recoveryNotice = '';
    this.recoverySheetOpen = true;
  }

  private closeRecoverySheet(): void {
    if (this.recoveryBusy) { return; }
    this.recoverySessionSeq += 1;
    this.recoverySheetOpen = false;
  }

  private sendRecoveryCode(): void {
    if (this.recoveryBusy) { return; }
    const sessionSeq: number = this.recoverySessionSeq;
    const wasInputStep: boolean = this.recoveryStep === 1;
    this.recoveryBusy = true;
    this.recoveryError = '';
    this.recoveryNotice = '';
    getAuthService().requestPasswordRecovery().then((pattern: string): void => {
      if (this.disposed || sessionSeq !== this.recoverySessionSeq) { return; }
      if (pattern !== '') {
        this.recoveryEmailPattern = pattern;
      }
      this.recoveryStep = 1;
      if (wasInputStep) {
        this.recoveryCode = '';
        setTimeout((): void => {
          if (!this.disposed && sessionSeq === this.recoverySessionSeq) {
            focusControl.requestFocus('telegram_recovery_code');
          }
        }, 60);
      }
      this.recoveryNotice = str('lg_recovery_code_sent');
    }).catch((caught: TdError): void => {
      if (this.disposed || sessionSeq !== this.recoverySessionSeq) { return; }
      this.recoveryError = authErrorText(caught.message);
    }).finally((): void => {
      if (!this.disposed && sessionSeq === this.recoverySessionSeq) {
        this.recoveryBusy = false;
      }
    });
  }

  private canSubmitRecoveryNewPassword(): boolean {
    return !this.recoveryBusy &&
      this.recoveryCode.trim() !== '' &&
      this.newPassword !== '' &&
      this.confirmNewPassword !== '';
  }

  private submitRecovery(): void {
    if (this.recoveryBusy) { return; }
    const code: string = this.recoveryCode.trim();
    if (code === '') { return; }
    if (this.newPassword === '') {
      this.recoveryError = str('lg_recovery_err_pw_empty');
      return;
    }
    if (this.newPassword !== this.confirmNewPassword) {
      this.recoveryError = str('lg_recovery_err_pw_mismatch');
      return;
    }
    const sessionSeq: number = this.recoverySessionSeq;
    this.recoveryBusy = true;
    this.recoveryError = '';
    getAuthService().recoverPassword(code, this.newPassword, '').then((): void => {
      if (this.disposed || sessionSeq !== this.recoverySessionSeq) { return; }
      this.recoverySheetOpen = false;
    }).catch((caught: TdError): void => {
      if (this.disposed || sessionSeq !== this.recoverySessionSeq) { return; }
      this.recoveryError = authErrorText(caught.message);
    }).finally((): void => {
      if (!this.disposed && sessionSeq === this.recoverySessionSeq) {
        this.recoveryBusy = false;
      }
    });
  }

  private enterRemoveTwoStepConfirm(): void {
    if (this.recoveryBusy || this.recoveryCode.trim() === '') { return; }
    this.recoveryError = '';
    this.recoveryStep = 2;
  }

  private confirmRemoveTwoStep(): void {
    if (this.recoveryBusy) { return; }
    const code: string = this.recoveryCode.trim();
    if (code === '') { return; }
    const sessionSeq: number = this.recoverySessionSeq;
    this.recoveryBusy = true;
    this.recoveryError = '';
    getAuthService().recoverPassword(code, '', '').then((): void => {
      if (this.disposed || sessionSeq !== this.recoverySessionSeq) { return; }
      this.recoverySheetOpen = false;
    }).catch((caught: TdError): void => {
      if (this.disposed || sessionSeq !== this.recoverySessionSeq) { return; }
      this.recoveryError = authErrorText(caught.message);
      this.recoveryStep = 1;
    }).finally((): void => {
      if (!this.disposed && sessionSeq === this.recoverySessionSeq) {
        this.recoveryBusy = false;
      }
    });
  }

  private layoutMetrics(): LoginLayoutMetrics {
    return computeLoginLayout({
      screenWidthVp: this.screenWidthVp,
      screenHeightVp: this.screenHeightVp,
      keyboardHeightVp: this.keyboardHeightVp,
      topSafeVp: this.topSafe,
      bottomSafeVp: this.bottomSafe,
      hasTopChrome: canReturnToPreviousTdAccount()
    });
  }

  private accentColor(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private onAccentColor(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.White : loginOnAccentColor(COLOR_PRIMARY);
  }

  private recoveryConfirmDescription(): string {
    void this.langEpoch;
    return this.recoveryEmailPattern !== ''
      ? str('lg_recovery_body_email', this.recoveryEmailPattern)
      : str('lg_recovery_body_generic');
  }

  private recoverySentDescription(): string {
    void this.langEpoch;
    return this.recoveryEmailPattern !== ''
      ? str('lg_recovery_sent_email', this.recoveryEmailPattern)
      : str('lg_recovery_sent_generic');
  }

  @Builder
  private recoverySheet() {
    Column({ space: 14 }) {
      Stack({ alignContent: Alignment.Center }) {
        Text(this.recoveryStep === 2
          ? $r('app.string.lg_recovery_remove_title')
          : $r('app.string.lg_recovery_title'))
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
        Row() {
          Blank();
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            SymbolGlyph($r('sys.symbol.xmark'))
              .fontSize(17).fontColor([$r('app.color.login_secondary_text')]);
          }
          .width(44).height(44)
          .backgroundColor(Color.Transparent)
          .enabled(!this.recoveryBusy)
          .accessibilityText($r('app.string.close'))
          .onClick((): void => this.closeRecoverySheet());
        }
        .width('100%');
      }
      .width('100%')
      .height(44);

      if (this.recoveryStep === 0) {
        Text(this.recoveryConfirmDescription())
          .fontSize(14)
          .fontColor($r('app.color.login_secondary_text'))
          .lineHeight(21)
          .textAlign(TextAlign.Center)
          .padding({ left: 8, right: 8 });

        if (this.recoveryError !== '') {
          LoginStatusBanner({ message: this.recoveryError, tone: 'error' });
        }

        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: 8 }) {
            if (this.recoveryBusy) {
              LoadingProgress().width(18).height(18).color(this.onAccentColor());
            }
            Text($r('app.string.lg_recovery_send'))
              .fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.onAccentColor());
          }
          .justifyContent(FlexAlign.Center);
        }
        .width('100%')
        .height(this.layoutMetrics().primaryButtonHeightVp)
        .backgroundColor(this.accentColor())
        .borderRadius(17)
        .enabled(!this.recoveryBusy)
        .onClick((): void => this.sendRecoveryCode());

        Button($r('app.string.lg_recovery_continue_password'))
          .width('100%').height(44)
          .fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor(this.accentColor())
          .backgroundColor(Color.Transparent)
          .enabled(!this.recoveryBusy)
          .onClick((): void => this.closeRecoverySheet());
      } else if (this.recoveryStep === 1) {
        Text(this.recoverySentDescription())
          .fontSize(13.5).fontColor($r('app.color.login_secondary_text'))
          .lineHeight(20).textAlign(TextAlign.Center);

        Column() {
          TextInput({
            text: this.recoveryCode,
            placeholder: $r('app.string.lg_recovery_code_placeholder')
          })
            .id('telegram_recovery_code')
            .type(InputType.Normal)
            .fontSize(16).fontColor(COLOR_TEXT_PRIMARY)
            .placeholderColor($r('app.color.login_secondary_text'))
            .caretColor(this.accentColor())
            .backgroundColor(Color.Transparent)
            .height(52)
            .padding({ left: 16, right: 16 })
            .enabled(!this.recoveryBusy)
            .enterKeyType(EnterKeyType.Next)
            .onChange((v: string): void => {
              this.recoveryCode = v;
              this.recoveryError = '';
            });

          Divider()
            .strokeWidth(0.7)
            .color($r('app.color.divider'))
            .margin({ left: 16, right: 16 });

          TextInput({
            text: this.newPassword,
            placeholder: $r('app.string.lg_recovery_new_pw_label')
          })
            .type(InputType.Password)
            .showPasswordIcon(true)
            .fontSize(16).fontColor(COLOR_TEXT_PRIMARY)
            .placeholderColor($r('app.color.login_secondary_text'))
            .caretColor(this.accentColor())
            .backgroundColor(Color.Transparent)
            .height(52)
            .padding({ left: 16, right: 12 })
            .enabled(!this.recoveryBusy)
            .enterKeyType(EnterKeyType.Next)
            .onChange((v: string): void => {
              this.newPassword = v;
              this.recoveryError = '';
            });

          Divider()
            .strokeWidth(0.7)
            .color($r('app.color.divider'))
            .margin({ left: 16, right: 16 });

          TextInput({
            text: this.confirmNewPassword,
            placeholder: $r('app.string.lg_recovery_confirm_pw_label')
          })
            .type(InputType.Password)
            .showPasswordIcon(true)
            .fontSize(16).fontColor(COLOR_TEXT_PRIMARY)
            .placeholderColor($r('app.color.login_secondary_text'))
            .caretColor(this.accentColor())
            .backgroundColor(Color.Transparent)
            .height(52)
            .padding({ left: 16, right: 12 })
            .enabled(!this.recoveryBusy)
            .enterKeyType(EnterKeyType.Done)
            .onChange((v: string): void => {
              this.confirmNewPassword = v;
              this.recoveryError = '';
            })
            .onSubmit((): void => this.submitRecovery());
        }
        .width('100%')
        .borderRadius(17)
        .backgroundColor($r('app.color.login_card_bg'));

        Text($r('app.string.lg_recovery_pw_rule'))
          .fontSize(12.5)
          .fontColor($r('app.color.login_secondary_text'))
          .lineHeight(18)
          .textAlign(TextAlign.Start)
          .width('100%')
          .padding({ left: 4, right: 4 });

        if (this.recoveryError !== '') {
          LoginStatusBanner({ message: this.recoveryError, tone: 'error' });
        } else if (this.recoveryNotice !== '') {
          LoginStatusBanner({ message: this.recoveryNotice, tone: 'success' });
        }

        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: 8 }) {
            if (this.recoveryBusy) {
              LoadingProgress().width(18).height(18).color(this.onAccentColor());
            }
            Text($r('app.string.lg_recovery_set_and_sign_in'))
              .fontSize(16).fontWeight(FontWeight.Medium)
              .fontColor(
                (!this.recoveryBusy && !this.canSubmitRecoveryNewPassword())
                  ? $r('app.color.login_disabled_text')
                  : this.onAccentColor()
              );
          }
          .justifyContent(FlexAlign.Center);
        }
        .width('100%')
        .height(this.layoutMetrics().primaryButtonHeightVp)
        .backgroundColor(
          (!this.recoveryBusy && !this.canSubmitRecoveryNewPassword())
            ? $r('app.color.login_disabled_bg')
            : this.accentColor()
        )
        .borderRadius(17)
        .enabled(this.canSubmitRecoveryNewPassword())
        .onClick((): void => this.submitRecovery());

        Row({ space: 12 }) {
          Button($r('app.string.lg_resend'))
            .layoutWeight(1)
            .constraintSize({ minHeight: 44 })
            .fontSize(14).fontColor(this.accentColor())
            .backgroundColor(Color.Transparent)
            .enabled(!this.recoveryBusy)
            .onClick((): void => this.sendRecoveryCode());

          Button($r('app.string.lg_recovery_remove_2fa'))
            .layoutWeight(1)
            .constraintSize({ minHeight: 44 })
            .fontSize(14)
            .fontColor(this.recoveryCode.trim() === ''
              ? $r('app.color.login_disabled_text')
              : $r('app.color.login_err'))
            .backgroundColor(Color.Transparent)
            .enabled(!this.recoveryBusy && this.recoveryCode.trim() !== '')
            .onClick((): void => this.enterRemoveTwoStepConfirm());
        }
        .width('100%');
      } else {
        // 移除两步验证的独立二次确认：明确说明影响，避免普通恢复误删云密码。
        Text($r('app.string.lg_recovery_remove_body'))
          .fontSize(14)
          .fontColor($r('app.color.login_secondary_text'))
          .lineHeight(21)
          .textAlign(TextAlign.Center)
          .padding({ left: 8, right: 8 });

        if (this.recoveryError !== '') {
          LoginStatusBanner({ message: this.recoveryError, tone: 'error' });
        }

        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: 8 }) {
            if (this.recoveryBusy) {
              LoadingProgress().width(18).height(18).color(Color.White);
            }
            Text($r('app.string.lg_recovery_remove_confirm'))
              .fontSize(16).fontWeight(FontWeight.Medium).fontColor(Color.White);
          }
          .justifyContent(FlexAlign.Center);
        }
        .width('100%')
        .height(this.layoutMetrics().primaryButtonHeightVp)
        .backgroundColor($r('app.color.login_err'))
        .borderRadius(17)
        .enabled(!this.recoveryBusy && this.recoveryCode.trim() !== '')
        .onClick((): void => this.confirmRemoveTwoStep());

        Button($r('app.string.cancel'))
          .width('100%').height(44)
          .fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor(this.accentColor())
          .backgroundColor(Color.Transparent)
          .enabled(!this.recoveryBusy)
          .onClick((): void => { this.recoveryStep = 1; });
      }
    }
    .width('100%')
    .padding({ left: 22, right: 22, top: 8, bottom: 20 + this.bottomSafe });
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        if (this.layoutMetrics().heroVisible) {
          LoginArtwork({
            kind: 'lock',
            artWidth: this.layoutMetrics().artworkWidthVp,
            artHeight: this.layoutMetrics().artworkHeightVp
          });
        }

        Column({ space: 6 }) {
          Text($r('app.string.ps_two_step'))
            .fontSize(this.layoutMetrics().titleFontFp)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .textAlign(TextAlign.Center);
          Text($r('app.string.lg_password_hint'))
            .fontSize(this.layoutMetrics().subtitleFontFp)
            .fontColor($r('app.color.login_secondary_text'))
            .textAlign(TextAlign.Center)
            .lineHeight(22)
            .padding({ left: 8, right: 8 });
          if (this.passwordHint !== '') {
            Text(str('lg_password_hint_value', this.passwordHint))
              .fontSize(13.5)
              .fontColor($r('app.color.login_secondary_text'))
              .textAlign(TextAlign.Center)
              .margin({ top: 2 });
          }
        }
        .width('100%')
        .margin({ bottom: 6 });

        Row({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.lock'))
            .fontSize(18).fontColor([COLOR_ICON_SECONDARY]);
          TextInput({ text: this.password, placeholder: $r('app.string.lg_password') })
            .id('telegram_login_password')
            .type(InputType.Password)
            .contentType(ContentType.PASSWORD)
            .showPasswordIcon(true)
            .fontSize(17).fontColor(COLOR_TEXT_PRIMARY)
            .placeholderColor($r('app.color.login_secondary_text'))
            .caretColor(this.accentColor())
            .backgroundColor(Color.Transparent)
            .height(this.layoutMetrics().inputRowHeightVp)
            .layoutWeight(1)
            .enterKeyType(EnterKeyType.Go)
            .onEditChange((editing: boolean): void => { this.inputFocused = editing; })
            .onChange((value: string): void => {
              this.password = value;
              this.errorText = '';
            })
            .onSubmit((): void => this.submitPassword());
        }
        .width('100%')
        .height(this.layoutMetrics().inputRowHeightVp)
        .padding({ left: 16, right: 12 })
        .borderRadius(19)
        .backgroundColor($r('app.color.login_card_bg'))
        .border({
          width: this.errorText !== '' ? 1.4 : (this.inputFocused ? 1.5 : 0),
          color: this.errorText !== '' ? $r('app.color.login_err') : this.accentColor()
        })
        .translate({ x: this.shakeX });

        if (this.errorText !== '') {
          LoginStatusBanner({ message: this.errorText, tone: 'error' });
        }

        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: 8 }) {
            if (this.busy) {
              LoadingProgress().width(18).height(18).color(this.onAccentColor());
            }
            Text(this.busy ? $r('app.string.lg_verifying') : $r('app.string.lg_sign_in'))
              .fontSize(17)
              .fontWeight(FontWeight.Medium)
              .fontColor(
                (!this.busy && this.password === '')
                  ? $r('app.color.login_disabled_text')
                  : this.onAccentColor()
              );
          }
          .justifyContent(FlexAlign.Center);
        }
        .width('100%')
        .height(this.layoutMetrics().primaryButtonHeightVp)
        .backgroundColor(
          (!this.busy && this.password === '')
            ? $r('app.color.login_disabled_bg')
            : this.accentColor()
        )
        .borderRadius(17)
        .margin({ top: 4 })
        .enabled(!this.busy && this.password !== '')
        .onClick((): void => this.submitPassword());

        if (this.hasRecoveryEmail) {
          Button($r('app.string.lg_forgot_password'))
            .constraintSize({ minHeight: 44 })
            .padding({ left: 16, right: 16 })
            .fontSize(14.5).fontWeight(FontWeight.Medium)
            .fontColor(this.accentColor())
            .backgroundColor(Color.Transparent)
            .enabled(!this.busy)
            .onClick((): void => this.openRecoverySheet());
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: this.layoutMetrics().maxFormWidthVp })
      .padding({
        left: this.layoutMetrics().sidePaddingVp,
        right: this.layoutMetrics().sidePaddingVp,
        top: this.layoutMetrics().topContentPaddingVp,
        bottom: this.layoutMetrics().bottomContentPaddingVp
      });
    }
    .width('100%').height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .backgroundColor($r('app.color.login_bg'))
    .bindSheet($$this.recoverySheetOpen, this.recoverySheet(), {
      height: SheetSize.FIT_CONTENT,
      preferType: adaptiveSheetPreferTypeByWidth(this.screenWidthVp),
      enableHoverMode: true,
      backgroundColor: $r('app.color.login_bg'),
      dragBar: true,
      blurStyle: containerBlur('dialog'),
      systemMaterial: overlayMaterial('dialog'),
      onWillDismiss: (action: DismissSheetAction): void => {
        if (this.recoveryBusy) {
          return;
        }
        this.recoverySessionSeq += 1;
        action.dismiss();
      }
    });
  }
}
