import { curves } from '@kit.ArkUI';
import { getAuthService, canReturnToPreviousTdAccount } from '../../tdkit/Globals';
import { AuthService, AuthStage } from '../../tdkit/AuthService';
import { TdError } from '../../tdkit/TdTypes';
import {
  COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_ICON_SECONDARY
} from '../../util/theme';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { plural, str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { authErrorText } from '../../util/authErrorText';
import { containerBlur, overlayMaterial, MATERIAL_EPOCH } from '../../util/overlayMaterial';
import {
  codeDeliveryPresentation, CodeDeliveryPresentation, computeCodeGridMetrics,
  CodeGridMetrics, isTextCodeType, isVariableNumericCodeType,
  noResendSecondaryHintKey, resendActionKey, resendCountdownPluralKey
} from '../../util/loginCodePresentation';
import { computeLoginLayout, LoginLayoutMetrics } from '../../util/loginLayoutModel';
import { adaptiveSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { KEY_POWER_ACTIVE, KEY_POWER_SMOOTH_TRANSITIONS } from '../../store/AppSettings';
import { LoginArtwork } from './LoginArtwork';
import {
  loginMotionEnabled, loginOnAccentColor, LoginStatusBanner, runLoginShakeKeyframe
} from './LoginUiParts';

@Preview
@Component
export struct CodePage {
  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenWidthVp: number = 402;
  @StorageProp('screenHeightVp') private screenHeightVp: number = 844;
  @StorageProp('keyboardHeightVp') private keyboardHeightVp: number = 0;
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(KEY_POWER_SMOOTH_TRANSITIONS) private smoothTransitions: boolean = true;
  @StorageProp(KEY_POWER_ACTIVE) private powerActive: boolean = false;

  @State private code: string = '';
  @State private errorText: string = '';
  @State private errorBorderActive: boolean = false;
  @State private resendText: string = '';
  @State private verifying: boolean = false;
  @State private resending: boolean = false;
  @State private resendAwaitingUpdate: boolean = false;
  @State private codeLength: number = 5;
  @State private hasFixedLength: boolean = true;
  @State private phoneNumber: string = '';
  @State private codeType: string = '';
  @State private codeDestination: string = '';
  @State private codeFirstLetter: string = '';
  @State private codePattern: string = '';
  @State private nextCodeType: string = '';
  @State private codeSlots: number[] = [0, 1, 2, 3, 4];
  @State private resendCountdown: number = 0;
  @State private resendAvailable: boolean = false;
  @State private inputFocused: boolean = false;
  @State private caretVisible: boolean = true;
  @State private shakeX: number = 0;
  @State private changePhoneSheetOpen: boolean = false;

  private boundAuth: AuthService | null = null;
  private lastSubmittedCode: string = '';
  private lastCodeInfoSeq: number = -1;
  private unsubscribeStage: (() => void) | null = null;
  private countdownTimer: number = -1;
  private focusTimer: number = -1;
  private autoSubmitTimer: number = -1;
  private caretTimer: number = -1;
  private disposed: boolean = false;
  private attemptSeq: number = 0;

  aboutToAppear(): void {
    this.disposed = false;
    const auth: AuthService = getAuthService();
    this.boundAuth = auth;
    this.attemptSeq = auth.getAuthAttemptSeq();
    this.unsubscribeStage = auth.onStageChange((stage: AuthStage): void => {
      if (!this.disposed && auth === getAuthService() && stage === AuthStage.WaitCode) {
        this.refreshCodeInfo();
      }
    });
    this.refreshCodeInfo();
    this.scheduleFocus(220);
    this.startCaretBlink();
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.clearAllTimers();
    if (this.unsubscribeStage !== null) {
      this.unsubscribeStage();
      this.unsubscribeStage = null;
    }
    this.boundAuth = null;
  }

  private isAnyBusy(): boolean {
    return this.verifying || this.resending;
  }

  private isBoundAuthCurrent(expectedSeq: number = this.attemptSeq): boolean {
    return !this.disposed &&
      this.boundAuth !== null &&
      this.boundAuth === getAuthService() &&
      this.boundAuth.getStage() === AuthStage.WaitCode &&
      this.boundAuth.getAuthAttemptSeq() === expectedSeq;
  }

  private clearAllTimers(): void {
    this.clearCountdown();
    this.clearFocusTimer();
    this.clearAutoSubmitTimer();
    this.clearCaretTimer();
  }

  private clearFocusTimer(): void {
    if (this.focusTimer !== -1) {
      clearTimeout(this.focusTimer);
      this.focusTimer = -1;
    }
  }

  private clearAutoSubmitTimer(): void {
    if (this.autoSubmitTimer !== -1) {
      clearTimeout(this.autoSubmitTimer);
      this.autoSubmitTimer = -1;
    }
  }

  private clearCaretTimer(): void {
    if (this.caretTimer !== -1) {
      clearInterval(this.caretTimer);
      this.caretTimer = -1;
    }
  }

  private startCaretBlink(): void {
    this.clearCaretTimer();
    this.caretVisible = true;
    if (!loginMotionEnabled()) {
      return;
    }
    this.caretTimer = setInterval((): void => {
      if (this.disposed) {
        this.clearCaretTimer();
        return;
      }
      this.caretVisible = !this.caretVisible;
    }, 600);
  }

  private codeInputId(): string {
    if (isTextCodeType(this.codeType)) {
      return 'telegram_login_code_text';
    }
    if (isVariableNumericCodeType(this.codeType, this.hasFixedLength)) {
      return 'telegram_login_code_flash';
    }
    return 'telegram_login_code';
  }

  private scheduleFocus(delayMs: number): void {
    this.clearFocusTimer();
    const expectedSeq: number = this.attemptSeq;
    this.focusTimer = setTimeout((): void => {
      this.focusTimer = -1;
      if (!this.isBoundAuthCurrent(expectedSeq) || this.changePhoneSheetOpen) {
        return;
      }
      focusControl.requestFocus(this.codeInputId());
    }, delayMs);
  }

  private refreshCodeInfo(): void {
    const auth: AuthService | null = this.boundAuth;
    if (auth === null || auth !== getAuthService()) {
      return;
    }
    const prevPhone: string = this.phoneNumber;
    const prevType: string = this.codeType;
    const prevLength: number = this.codeLength;
    const prevFixed: boolean = this.hasFixedLength;
    const prevInfoSeq: number = this.lastCodeInfoSeq;
    const nextPhone: string = auth.getPhoneNumber();
    const nextType: string = auth.getCodeType();
    const nextLength: number = auth.getCodeLength();
    const nextFixed: boolean = auth.hasFixedCodeLength();
    const nextInfoSeq: number = auth.getCodeInfoSeq();

    this.attemptSeq = auth.getAuthAttemptSeq();
    this.phoneNumber = nextPhone;
    this.codeType = nextType;
    this.hasFixedLength = nextFixed;
    this.codeDestination = auth.getCodeDestination();
    this.codeFirstLetter = auth.getCodeFirstLetter();
    this.codePattern = auth.getCodePattern();
    this.nextCodeType = auth.getNextCodeType();
    this.resendAvailable = auth.canResendCode();
    this.lastCodeInfoSeq = nextInfoSeq;
    if (prevInfoSeq !== -1 && nextInfoSeq !== prevInfoSeq) {
      this.resendAwaitingUpdate = false;
    }
    this.startCountdown(auth.getCodeTimeout());

    const slots: number[] = [];
    for (let index = 0; index < nextLength; ++index) {
      slots.push(index);
    }

    const phoneChanged: boolean = prevPhone !== '' && nextPhone !== '' && prevPhone !== nextPhone;
    const deliveryChanged: boolean = prevType !== '' &&
      (prevType !== nextType || prevLength !== nextLength || prevFixed !== nextFixed);
    const infoReloadedAfterResend: boolean = prevInfoSeq !== -1 && nextInfoSeq !== prevInfoSeq;

    if (phoneChanged || deliveryChanged || infoReloadedAfterResend) {
      this.clearAutoSubmitTimer();
      this.code = '';
      this.lastSubmittedCode = '';
      this.errorBorderActive = false;
      if (phoneChanged) {
        this.errorText = '';
        this.resendText = '';
      }
      if (deliveryChanged && loginMotionEnabled()) {
        this.getUIContext().animateTo({ curve: curves.springMotion(0.32, 0.88) }, (): void => {
          this.codeLength = nextLength;
          this.codeSlots = slots;
        });
      } else {
        this.codeLength = nextLength;
        this.codeSlots = slots;
      }
      this.scheduleFocus(120);
    } else {
      this.codeLength = nextLength;
      this.codeSlots = slots;
    }
  }

  private startCountdown(seconds: number): void {
    this.clearCountdown();
    this.resendCountdown = Math.max(0, Math.floor(seconds));
    if (this.resendCountdown <= 0) {
      return;
    }
    this.countdownTimer = setInterval((): void => {
      if (this.disposed) {
        this.clearCountdown();
        return;
      }
      this.resendCountdown = this.resendCountdown - 1;
      if (this.resendCountdown <= 0) {
        this.clearCountdown();
      }
    }, 1000);
  }

  private clearCountdown(): void {
    if (this.countdownTimer !== -1) {
      clearInterval(this.countdownTimer);
      this.countdownTimer = -1;
    }
  }

  private resendEnabled(): boolean {
    return !this.isAnyBusy() &&
      !this.resendAwaitingUpdate &&
      !this.changePhoneSheetOpen &&
      this.resendAvailable &&
      this.resendCountdown <= 0;
  }

  private presentation(): CodeDeliveryPresentation {
    void this.langEpoch;
    return codeDeliveryPresentation(
      this.codeType,
      this.phoneNumber,
      this.codeDestination,
      this.codeLength,
      this.codeFirstLetter,
      this.hasFixedLength
    );
  }

  private deliveryDescription(pres: CodeDeliveryPresentation): string {
    void this.langEpoch;
    return pres.descArg !== '' ? str(pres.descKey, pres.descArg) : str(pres.descKey);
  }

  private resendLabel(): string {
    void this.langEpoch;
    if (this.resending) {
      return str('lg_resending');
    }
    // 先判断下一渠道是否可用，避免无下一渠道时先承诺倒计时、归零又说不支持。
    if (!this.resendAvailable) {
      return str('lg_no_resend');
    }
    if (this.resendCountdown > 0) {
      const key: string = resendCountdownPluralKey(this.nextCodeType);
      return plural(key, this.resendCountdown, this.resendCountdown);
    }
    return str(resendActionKey(this.nextCodeType));
  }

  private canSubmit(): boolean {
    if (this.isAnyBusy() || this.changePhoneSheetOpen) {
      return false;
    }
    if (isTextCodeType(this.codeType) ||
      isVariableNumericCodeType(this.codeType, this.hasFixedLength)) {
      return this.code.trim().length > 0;
    }
    return this.code.length === this.codeLength;
  }

  private onCodeChange(value: string): void {
    if (this.verifying || this.changePhoneSheetOpen) {
      return;
    }
    this.clearAutoSubmitTimer();
    this.errorText = '';
    this.errorBorderActive = false;
    this.resendText = '';
    if (isTextCodeType(this.codeType)) {
      this.code = value;
      return;
    }
    const digits: string = value.replace(/[^0-9]/g, '');
    if (isVariableNumericCodeType(this.codeType, this.hasFixedLength)) {
      // FlashCall 无固定长度：保留完整数字，不按默认 5 格截断，也不自动提交。
      this.code = digits.substring(0, Math.min(20, digits.length));
      return;
    }
    const next: string = digits.substring(0, Math.min(this.codeLength, digits.length));
    this.code = next;
    if (next.length === this.codeLength && next !== this.lastSubmittedCode &&
      !this.isAnyBusy() && !this.changePhoneSheetOpen) {
      const expectedSeq: number = this.attemptSeq;
      const expectedCode: string = next;
      this.autoSubmitTimer = setTimeout((): void => {
        this.autoSubmitTimer = -1;
        if (!this.isBoundAuthCurrent(expectedSeq) ||
          this.changePhoneSheetOpen ||
          this.isAnyBusy() ||
          this.code !== expectedCode) {
          return;
        }
        this.submitCode();
      }, 120);
    }
  }

  private submitCode(): void {
    this.clearAutoSubmitTimer();
    const expectedSeq: number = this.attemptSeq;
    if (!this.canSubmit() || !this.isBoundAuthCurrent(expectedSeq) || this.boundAuth === null) {
      return;
    }
    const auth: AuthService = this.boundAuth;
    const submitting: string = isTextCodeType(this.codeType) ? this.code.trim() : this.code;
    this.verifying = true;
    this.errorText = '';
    this.errorBorderActive = false;
    this.resendText = '';
    this.lastSubmittedCode = submitting;
    auth.submitCode(submitting).catch((caught: TdError): void => {
      if (!this.isBoundAuthCurrent(expectedSeq)) {
        return;
      }
      this.errorText = authErrorText(caught.message);
      this.errorBorderActive = true;
      const currentValue: string = isTextCodeType(this.codeType) ? this.code.trim() : this.code;
      // 仅清空与失败请求完全一致的输入，避免误清在途新编辑的内容。
      if (currentValue === submitting) {
        this.code = '';
        this.lastSubmittedCode = '';
      }
      runLoginShakeKeyframe(this.getUIContext(), (x: number): void => {
        this.shakeX = x;
      });
      this.scheduleFocus(90);
    }).finally((): void => {
      if (!this.disposed && this.boundAuth === auth && this.attemptSeq === expectedSeq) {
        this.verifying = false;
      }
    });
  }

  private resendCode(): void {
    const expectedSeq: number = this.attemptSeq;
    if (!this.resendEnabled() || !this.isBoundAuthCurrent(expectedSeq) || this.boundAuth === null) {
      return;
    }
    const auth: AuthService = this.boundAuth;
    const seqBeforeResend: number = this.lastCodeInfoSeq;
    this.clearAutoSubmitTimer();
    this.resending = true;
    this.errorText = '';
    this.errorBorderActive = false;
    this.resendText = '';
    auth.resendCode().then((): void => {
      if (!this.isBoundAuthCurrent(expectedSeq)) {
        return;
      }
      this.clearAutoSubmitTimer();
      // 若重发回复早于新一轮 WaitCode 状态到达，先锁定重发按钮直到新状态落地。
      if (this.lastCodeInfoSeq === seqBeforeResend) {
        this.resendAwaitingUpdate = true;
      }
      this.resendText = str('lg_code_resent');
      this.code = '';
      this.lastSubmittedCode = '';
      this.scheduleFocus(90);
    }).catch((caught: TdError): void => {
      if (!this.isBoundAuthCurrent(expectedSeq)) {
        return;
      }
      // 重发失败保留已填验证码，不清空输入也不触发错码抖动。
      this.resendAwaitingUpdate = false;
      this.errorText = authErrorText(caught.message);
      this.errorBorderActive = false;
    }).finally((): void => {
      if (!this.disposed && this.boundAuth === auth && this.attemptSeq === expectedSeq) {
        this.resending = false;
      }
    });
  }

  private openChangePhoneSheet(): void {
    if (this.isAnyBusy()) { return; }
    // 打开确认层即刻撤掉自动提交任务，弹层期间统一禁止验码。
    this.clearAutoSubmitTimer();
    this.changePhoneSheetOpen = true;
  }

  private confirmChangePhone(): void {
    this.clearAutoSubmitTimer();
    const expectedSeq: number = this.attemptSeq;
    if (this.isAnyBusy() || !this.isBoundAuthCurrent(expectedSeq) || this.boundAuth === null) {
      this.changePhoneSheetOpen = false;
      return;
    }
    this.changePhoneSheetOpen = false;
    this.clearAllTimers();
    this.boundAuth.returnToPhoneFromCode();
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

  private gridMetrics(): CodeGridMetrics {
    return computeCodeGridMetrics(this.codeLength, this.layoutMetrics().isNarrow);
  }

  private accentColor(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private onAccentColor(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.White : loginOnAccentColor(COLOR_PRIMARY);
  }

  private motionOn(): boolean {
    void this.smoothTransitions;
    void this.powerActive;
    return loginMotionEnabled();
  }

  private codeAccessibilitySummary(): string {
    void this.langEpoch;
    if (isTextCodeType(this.codeType)) {
      return str('lg_code_title_sms_text');
    }
    const base: string = str('lg_code_a11y_progress', this.codeLength, this.code.length);
    return this.errorText !== '' ? `${base}, ${this.errorText}` : base;
  }

  @Builder
  private changePhoneSheet() {
    Column({ space: 14 }) {
      Stack({ alignContent: Alignment.Center }) {
        Text($r('app.string.lg_change_phone_title'))
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
        Row() {
          Blank();
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            SymbolGlyph($r('sys.symbol.xmark'))
              .fontSize(17).fontColor([$r('app.color.login_secondary_text')]);
          }
          .width(44).height(44)
          .backgroundColor(Color.Transparent)
          .accessibilityText($r('app.string.close'))
          .onClick((): void => {
            this.changePhoneSheetOpen = false;
            this.scheduleFocus(120);
          });
        }
        .width('100%');
      }
      .width('100%')
      .height(44);

      Text($r('app.string.lg_change_phone_body'))
        .fontSize(14)
        .fontColor($r('app.color.login_secondary_text'))
        .lineHeight(21)
        .textAlign(TextAlign.Center)
        .padding({ left: 8, right: 8 });

      Button($r('app.string.lg_change_phone_confirm'))
        .width('100%')
        .height(this.layoutMetrics().primaryButtonHeightVp)
        .fontSize(16).fontWeight(FontWeight.Medium)
        .fontColor(this.onAccentColor())
        .backgroundColor(this.accentColor())
        .borderRadius(17)
        .enabled(!this.isAnyBusy())
        .onClick((): void => this.confirmChangePhone());

      Button($r('app.string.lg_change_phone_cancel'))
        .width('100%')
        .height(44)
        .fontSize(15).fontWeight(FontWeight.Medium)
        .fontColor(this.accentColor())
        .backgroundColor(Color.Transparent)
        .onClick((): void => {
          this.changePhoneSheetOpen = false;
          this.scheduleFocus(120);
        });
    }
    .width('100%')
    .padding({ left: 22, right: 22, top: 8, bottom: 20 + this.bottomSafe });
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        if (this.layoutMetrics().heroVisible) {
          LoginArtwork({
            kind: this.presentation().artwork,
            artWidth: this.layoutMetrics().artworkWidthVp,
            artHeight: this.layoutMetrics().artworkHeightVp
          });
        }

        Column({ space: 6 }) {
          Text(str(this.presentation().titleKey))
            .fontSize(this.layoutMetrics().titleFontFp)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .textAlign(TextAlign.Center);

          Text(this.deliveryDescription(this.presentation()))
            .fontSize(this.layoutMetrics().subtitleFontFp)
            .fontColor($r('app.color.login_secondary_text'))
            .textAlign(TextAlign.Center)
            .lineHeight(22)
            .padding({ left: 6, right: 6 });

          if (this.presentation().targetLine !== '') {
            Text(this.presentation().targetLine)
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_TEXT_PRIMARY)
              .textAlign(TextAlign.Center)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
          }
        }
        .width('100%')
        .margin({ bottom: 4 });

        if (this.presentation().inputMode === 'text') {
          // 短信单词 / 短语输入（Group 14 #3）：保留空格与大小写，显式提交。
          Row({ space: 10 }) {
            SymbolGlyph($r('sys.symbol.doc_text'))
              .fontSize(18).fontColor([COLOR_ICON_SECONDARY]);
            TextInput({
              text: this.code,
              placeholder: $r('app.string.lg_code_sms_text_placeholder')
            })
              .id('telegram_login_code_text')
              .type(InputType.Normal)
              .fontSize(17).fontColor(COLOR_TEXT_PRIMARY)
              .placeholderColor($r('app.color.login_secondary_text'))
              .caretColor(this.accentColor())
              .backgroundColor(Color.Transparent)
              .height(this.layoutMetrics().inputRowHeightVp)
              .layoutWeight(1)
              .enabled(!this.verifying && !this.changePhoneSheetOpen)
              .enterKeyType(EnterKeyType.Go)
              .onEditChange((editing: boolean): void => { this.inputFocused = editing; })
              .onChange((value: string): void => this.onCodeChange(value))
              .onSubmit((): void => this.submitCode());
          }
          .width('100%')
          .height(this.layoutMetrics().inputRowHeightVp)
          .padding({ left: 16, right: 14 })
          .borderRadius(19)
          .backgroundColor($r('app.color.login_card_bg'))
          .border({
            width: this.errorBorderActive ? 1.4 : (this.inputFocused ? 1.5 : 0),
            color: this.errorBorderActive ? $r('app.color.login_err') : this.accentColor()
          })
          .translate({ x: this.shakeX });
        } else if (this.presentation().inputMode === 'numeric_variable') {
          // FlashCall（仅提供 pattern 无固定 length）：不定长纯数字输入 + 显式提交，避免过早提交。
          Row({ space: 10 }) {
            SymbolGlyph($r('sys.symbol.phone'))
              .fontSize(18).fontColor([COLOR_ICON_SECONDARY]);
            TextInput({
              text: this.code,
              placeholder: this.codePattern !== ''
                ? this.codePattern
                : $r('app.string.lg_code_flash_call_placeholder')
            })
              .id('telegram_login_code_flash')
              .type(InputType.PhoneNumber)
              .fontSize(17).fontColor(COLOR_TEXT_PRIMARY)
              .placeholderColor($r('app.color.login_secondary_text'))
              .caretColor(this.accentColor())
              .backgroundColor(Color.Transparent)
              .height(this.layoutMetrics().inputRowHeightVp)
              .layoutWeight(1)
              .enabled(!this.verifying && !this.changePhoneSheetOpen)
              .enterKeyType(EnterKeyType.Go)
              .onEditChange((editing: boolean): void => { this.inputFocused = editing; })
              .onChange((value: string): void => this.onCodeChange(value))
              .onSubmit((): void => this.submitCode());
          }
          .width('100%')
          .height(this.layoutMetrics().inputRowHeightVp)
          .padding({ left: 16, right: 14 })
          .borderRadius(19)
          .backgroundColor($r('app.color.login_card_bg'))
          .border({
            width: this.errorBorderActive ? 1.4 : (this.inputFocused ? 1.5 : 0),
            color: this.errorBorderActive ? $r('app.color.login_err') : this.accentColor()
          })
          .translate({ x: this.shakeX });
        } else {
          // 单一真实输入框 + 4–8 等宽视觉方格（不换行不溢出）
          Stack({ alignContent: Alignment.Center }) {
            Row({ space: this.gridMetrics().gapVp }) {
              ForEach(this.codeSlots, (index: number) => {
                Stack({ alignContent: Alignment.Center }) {
                  if (index < this.code.length) {
                    Text(this.code.substring(index, index + 1))
                      .fontSize(this.gridMetrics().fontSizeFp)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(COLOR_TEXT_PRIMARY)
                      .textAlign(TextAlign.Center)
                      .transition(this.motionOn()
                        ? TransitionEffect.scale({ x: 0.84, y: 0.84 })
                            .combine(TransitionEffect.OPACITY)
                            .animation({ curve: curves.springMotion(0.24, 0.8) })
                        : TransitionEffect.IDENTITY);
                  } else if (index === this.code.length && this.inputFocused && !this.verifying) {
                    Column()
                      .width(2)
                      .height(22)
                      .borderRadius(1)
                      .backgroundColor(this.errorBorderActive
                        ? $r('app.color.login_err')
                        : this.accentColor())
                      .opacity(this.motionOn() ? (this.caretVisible ? 1 : 0.12) : 1)
                      .animation({ duration: 180, curve: Curve.EaseInOut });
                  }
                }
                .layoutWeight(1)
                .height(this.gridMetrics().cellHeightVp)
                .borderRadius(this.gridMetrics().radiusVp)
                .backgroundColor(
                  index === this.code.length && this.inputFocused
                    ? $r('app.color.login_bg')
                    : $r('app.color.login_card_bg')
                )
                .border({
                  width: this.errorBorderActive
                    ? 1.5
                    : (index === this.code.length && this.inputFocused ? 2 : 0),
                  color: this.errorBorderActive
                    ? $r('app.color.login_err')
                    : this.accentColor()
                });
              }, (index: number): string => `${this.codeLength}_${index}`);
            }
            .width('100%')
            .accessibilityLevel('no-hide-descendants');

            TextInput({ text: this.code })
              .id('telegram_login_code')
              .type(InputType.Number)
              .maxLength(this.codeLength)
              .fontColor(Color.Transparent)
              .caretColor(Color.Transparent)
              .selectedBackgroundColor(Color.Transparent)
              .backgroundColor(Color.Transparent)
              .width('100%')
              .height(this.gridMetrics().cellHeightVp + 4)
              .opacity(0.02)
              .enabled(!this.verifying && !this.changePhoneSheetOpen)
              .accessibilityText(this.codeAccessibilitySummary())
              .onEditChange((editing: boolean): void => { this.inputFocused = editing; })
              .onChange((value: string): void => this.onCodeChange(value))
              .onSubmit((): void => this.submitCode());
          }
          .width('100%')
          .margin({ top: 6, bottom: 2 })
          .translate({ x: this.shakeX })
          .onClick((): void => {
            if (!this.verifying && !this.changePhoneSheetOpen) {
              focusControl.requestFocus('telegram_login_code');
            }
          });
        }

        if (this.errorText !== '') {
          LoginStatusBanner({ message: this.errorText, tone: 'error' });
        } else if (this.resendText !== '') {
          LoginStatusBanner({ message: this.resendText, tone: 'success' });
        }

        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: 8 }) {
            if (this.verifying) {
              LoadingProgress()
                .width(18).height(18)
                .color(this.onAccentColor());
            }
            Text(this.verifying ? $r('app.string.lg_verifying') : $r('app.string.lg_verify_and_sign_in'))
              .fontSize(17)
              .fontWeight(FontWeight.Medium)
              .fontColor(
                (!this.verifying && !this.canSubmit())
                  ? $r('app.color.login_disabled_text')
                  : this.onAccentColor()
              );
          }
          .justifyContent(FlexAlign.Center);
        }
        .width('100%')
        .height(this.layoutMetrics().primaryButtonHeightVp)
        .backgroundColor(
          (!this.verifying && !this.canSubmit())
            ? $r('app.color.login_disabled_bg')
            : this.accentColor()
        )
        .borderRadius(17)
        .enabled(this.canSubmit())
        .onClick((): void => this.submitCode());

        Column({ space: 4 }) {
          if (this.resendEnabled()) {
            Button(this.resendLabel())
              .width('100%')
              .constraintSize({ minHeight: 44 })
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.accentColor())
              .backgroundColor(Color.Transparent)
              .onClick((): void => this.resendCode());
          } else {
            Row({ space: 6 }) {
              if (this.resending) {
                LoadingProgress()
                  .width(14).height(14)
                  .color($r('app.color.login_secondary_text'));
              }
              Text(this.resendLabel())
                .fontSize(13)
                .fontColor($r('app.color.login_secondary_text'))
                .textAlign(TextAlign.Center)
                .accessibilityLevel(this.resendCountdown > 0 ? 'no' : 'yes');
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)
            .alignItems(VerticalAlign.Center)
            .padding({ top: 6, bottom: 2 });
          }

          if (!this.resendAvailable && noResendSecondaryHintKey(this.codeType) !== '') {
            Text(str(noResendSecondaryHintKey(this.codeType)))
              .width('100%')
              .fontSize(12.5)
              .fontColor($r('app.color.login_secondary_text'))
              .textAlign(TextAlign.Center)
              .lineHeight(18);
          }

          Button($r('app.string.lg_change_phone'))
            .constraintSize({ minHeight: 44 })
            .padding({ left: 16, right: 16 })
            .fontSize(14)
            .fontColor($r('app.color.login_secondary_text'))
            .backgroundColor(Color.Transparent)
            .enabled(!this.isAnyBusy())
            .onClick((): void => this.openChangePhoneSheet());
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center);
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
    .bindSheet($$this.changePhoneSheetOpen, this.changePhoneSheet(), {
      height: SheetSize.FIT_CONTENT,
      preferType: adaptiveSheetPreferTypeByWidth(this.screenWidthVp),
      enableHoverMode: true,
      backgroundColor: $r('app.color.login_bg'),
      dragBar: true,
      blurStyle: containerBlur('dialog'),
      systemMaterial: overlayMaterial('dialog'),
      onDisappear: (): void => {
        if (!this.disposed && getAuthService().getCurrentAuthType() === 'authorizationStateWaitCode') {
          this.scheduleFocus(120);
        }
      }
    });
  }
}
