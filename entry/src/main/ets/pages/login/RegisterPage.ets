import { canReturnToPreviousTdAccount, getAuthService } from '../../tdkit/Globals';
import { TdError } from '../../tdkit/TdTypes';
import {
  COLOR_PRIMARY, COLOR_TEXT_PRIMARY
} from '../../util/theme';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { authErrorText } from '../../util/authErrorText';
import { containerBlur, overlayMaterial, MATERIAL_EPOCH } from '../../util/overlayMaterial';
import { computeLoginLayout, LoginLayoutMetrics } from '../../util/loginLayoutModel';
import { adaptiveSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { LoginArtwork } from './LoginArtwork';
import { loginOnAccentColor, LoginStatusBanner } from './LoginUiParts';

@Preview
@Component
export struct RegisterPage {
  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenWidthVp: number = 402;
  @StorageProp('screenHeightVp') private screenHeightVp: number = 844;
  @StorageProp('keyboardHeightVp') private keyboardHeightVp: number = 0;
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;

  @State private firstName: string = '';
  @State private lastName: string = '';
  @State private termsText: string = '';
  @State private minUserAge: number = 0;
  @State private agreed: boolean = false;
  @State private termsSheetOpen: boolean = false;
  @State private errorText: string = '';
  @State private busy: boolean = false;

  private disposed: boolean = false;

  aboutToAppear(): void {
    this.disposed = false;
    const auth = getAuthService();
    this.termsText = auth.getTermsOfServiceText();
    this.minUserAge = auth.getTermsMinUserAge();
  }

  aboutToDisappear(): void {
    this.disposed = true;
  }

  private canSubmit(): boolean {
    return !this.busy && this.firstName.trim() !== '' && this.agreed;
  }

  private submit(): void {
    if (!this.canSubmit()) { return; }
    this.busy = true;
    this.errorText = '';
    getAuthService().registerUser(this.firstName.trim(), this.lastName.trim())
      .catch((caught: TdError): void => {
        if (!this.disposed) {
          this.errorText = authErrorText(caught.message);
        }
      })
      .finally((): void => {
        if (!this.disposed) {
          this.busy = false;
        }
      });
  }

  private agreementLabel(): string {
    void this.langEpoch;
    return this.minUserAge > 0
      ? str('lg_terms_with_age', this.minUserAge)
      : str('lg_terms');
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

  @Builder
  private termsSheet() {
    Column({ space: 14 }) {
      Stack({ alignContent: Alignment.Center }) {
        Text($r('app.string.lg_terms_sheet_title'))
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
          .onClick((): void => { this.termsSheetOpen = false; });
        }
        .width('100%');
      }
      .width('100%')
      .height(44);

      Scroll() {
        Text(this.termsText)
          .fontSize(14)
          .fontColor(COLOR_TEXT_PRIMARY)
          .lineHeight(22)
          .width('100%');
      }
      .width('100%')
      .layoutWeight(1)
      .padding(16)
      .borderRadius(16)
      .backgroundColor($r('app.color.login_card_bg'))
      .scrollBar(BarState.Auto)
      .align(Alignment.Top);

      // 仅关闭阅读抽屉返回表单，保留姓名，严禁自动勾选同意（见 UED §05）。
      Button($r('app.string.lg_terms_back_to_form'))
        .width('100%')
        .height(this.layoutMetrics().primaryButtonHeightVp)
        .fontSize(16).fontWeight(FontWeight.Medium)
        .fontColor(this.onAccentColor())
        .backgroundColor(this.accentColor())
        .borderRadius(17)
        .onClick((): void => { this.termsSheetOpen = false; });
    }
    .width('100%').height('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 18 + this.bottomSafe });
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        if (this.layoutMetrics().heroVisible) {
          LoginArtwork({
            kind: 'user',
            artWidth: this.layoutMetrics().artworkWidthVp,
            artHeight: this.layoutMetrics().artworkHeightVp
          });
        }

        Column({ space: 6 }) {
          Text($r('app.string.lg_create_account'))
            .fontSize(this.layoutMetrics().titleFontFp)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .textAlign(TextAlign.Center);
          Text($r('app.string.lg_register_subtitle'))
            .fontSize(this.layoutMetrics().subtitleFontFp)
            .fontColor($r('app.color.login_secondary_text'))
            .textAlign(TextAlign.Center)
            .lineHeight(22)
            .padding({ left: 8, right: 8 });
        }
        .width('100%')
        .margin({ bottom: 6 });

        // 分组圆角姓名卡片（名必填 / 姓选填）
        Column() {
          Row({ space: 12 }) {
            Text($r('app.string.lg_first_name_label'))
              .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
              .constraintSize({ minWidth: 36 });
            TextInput({ text: this.firstName, placeholder: $r('app.string.lg_required') })
              .id('telegram_login_first_name')
              .contentType(ContentType.PERSON_FIRST_NAME)
              .fontSize(16).fontColor(COLOR_TEXT_PRIMARY)
              .placeholderColor($r('app.color.login_secondary_text'))
              .caretColor(this.accentColor())
              .backgroundColor(Color.Transparent)
              .height(this.layoutMetrics().inputRowHeightVp)
              .layoutWeight(1)
              .enterKeyType(EnterKeyType.Next)
              .onChange((v: string): void => {
                this.firstName = v;
                this.errorText = '';
              })
              .onSubmit((): void => {
                focusControl.requestFocus('telegram_login_last_name');
              });
          }
          .width('100%')
          .height(this.layoutMetrics().inputRowHeightVp)
          .padding({ left: 16, right: 14 })
          .alignItems(VerticalAlign.Center);

          Divider()
            .strokeWidth(0.7)
            .color($r('app.color.divider'))
            .margin({ left: 16, right: 16 });

          Row({ space: 12 }) {
            Text($r('app.string.lg_last_name_label'))
              .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
              .constraintSize({ minWidth: 36 });
            TextInput({ text: this.lastName, placeholder: $r('app.string.lg_optional') })
              .id('telegram_login_last_name')
              .contentType(ContentType.PERSON_LAST_NAME)
              .fontSize(16).fontColor(COLOR_TEXT_PRIMARY)
              .placeholderColor($r('app.color.login_secondary_text'))
              .caretColor(this.accentColor())
              .backgroundColor(Color.Transparent)
              .height(this.layoutMetrics().inputRowHeightVp)
              .layoutWeight(1)
              .enterKeyType(EnterKeyType.Done)
              .onChange((v: string): void => {
                this.lastName = v;
                this.errorText = '';
              })
              .onSubmit((): void => this.submit());
          }
          .width('100%')
          .height(this.layoutMetrics().inputRowHeightVp)
          .padding({ left: 16, right: 14 })
          .alignItems(VerticalAlign.Center);
        }
        .width('100%')
        .borderRadius(19)
        .backgroundColor($r('app.color.login_card_bg'))
        .border({
          width: this.errorText !== '' ? 1.2 : 0,
          color: $r('app.color.login_err')
        });

        // 有服务条款正文时才展示完整阅读入口（无正文时不渲染空入口）。
        if (this.termsText !== '') {
          Row() {
            Blank();
            Row({ space: 2 }) {
              Text($r('app.string.lg_read_terms'))
                .fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.accentColor());
              SymbolGlyph($r('sys.symbol.chevron_right'))
                .fontSize(13).fontColor([this.accentColor()]);
            }
            .constraintSize({ minHeight: 44 })
            .padding({ left: 8, right: 4 })
            .alignItems(VerticalAlign.Center)
            .onClick((): void => { this.termsSheetOpen = true; });
          }
          .width('100%');
        }

        Row({ space: 10 }) {
          Checkbox()
            .select(this.agreed)
            .selectedColor(this.accentColor())
            .shape(CheckBoxShape.ROUNDED_SQUARE)
            .onChange((checked: boolean): void => { this.agreed = checked; });
          Text(this.agreementLabel())
            .fontSize(14).fontColor($r('app.color.login_secondary_text'))
            .lineHeight(20)
            .layoutWeight(1);
        }
        .width('100%')
        .constraintSize({ minHeight: 44 })
        .alignItems(VerticalAlign.Center)
        .onClick((): void => { this.agreed = !this.agreed; });

        if (this.errorText !== '') {
          LoginStatusBanner({ message: this.errorText, tone: 'error' });
        }

        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: 8 }) {
            if (this.busy) {
              LoadingProgress().width(18).height(18).color(this.onAccentColor());
            }
            Text(this.busy ? $r('app.string.lg_creating') : $r('app.string.lg_create_account'))
              .fontSize(17)
              .fontWeight(FontWeight.Medium)
              .fontColor(
                (!this.busy && !this.canSubmit())
                  ? $r('app.color.login_disabled_text')
                  : this.onAccentColor()
              );
          }
          .justifyContent(FlexAlign.Center);
        }
        .width('100%')
        .height(this.layoutMetrics().primaryButtonHeightVp)
        .backgroundColor(
          (!this.busy && !this.canSubmit())
            ? $r('app.color.login_disabled_bg')
            : this.accentColor()
        )
        .borderRadius(17)
        .margin({ top: 4 })
        .enabled(this.canSubmit())
        .onClick((): void => this.submit());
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
    .bindSheet($$this.termsSheetOpen, this.termsSheet(), {
      height: '72%',
      preferType: adaptiveSheetPreferTypeByWidth(this.screenWidthVp),
      enableHoverMode: true,
      backgroundColor: $r('app.color.login_bg'),
      dragBar: true,
      blurStyle: containerBlur('dialog'),
      systemMaterial: overlayMaterial('dialog')
    });
  }
}
