import { generateBarcode, scanCore } from '@kit.ScanKit';
import { image } from '@kit.ImageKit';
import { canReturnToPreviousTdAccount, getAuthService } from '../../tdkit/Globals';
import {
  accentSoft, COLOR_ICON_SECONDARY, COLOR_PRIMARY, COLOR_TEXT_PRIMARY
} from '../../util/theme';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { logE } from '../../util/log';
import { computeLoginLayout, LoginLayoutMetrics } from '../../util/loginLayoutModel';
import { KEY_POWER_ACTIVE, KEY_POWER_SMOOTH_TRANSITIONS } from '../../store/AppSettings';
import { loginMotionEnabled, loginOnAccentColor } from './LoginUiParts';

interface QrLoginStep {
  index: string;
  text: string;
}

function qrSteps(): QrLoginStep[] {
  return [
    { index: '1', text: str('lg_qr_step1') },
    { index: '2', text: str('lg_qr_step2_fmt', str('as_connect_desktop')) },
    { index: '3', text: str('lg_qr_step3') }
  ];
}

const QR_PIXEL_SIZE: number = 480;

@Preview
@Component
export struct QrLoginPage {
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenWidthVp: number = 402;
  @StorageProp('screenHeightVp') private screenHeightVp: number = 844;
  @StorageProp('keyboardHeightVp') private keyboardHeightVp: number = 0;
  @StorageProp(LANGUAGE_EPOCH) @Watch('onLanguageChanged') private langEpoch: number = 0;
  @StorageProp(KEY_POWER_SMOOTH_TRANSITIONS) private smoothTransitions: boolean = true;
  @StorageProp(KEY_POWER_ACTIVE) private powerActive: boolean = false;

  @State private steps: QrLoginStep[] = qrSteps();
  @State private link: string = '';
  @State private code: image.PixelMap | null = null;
  @State private failed: boolean = false;
  @State private qrOpacity: number = 1;

  private unsubscribeLink: (() => void) | null = null;
  private disposed: boolean = false;
  private renderSeq: number = 0;
  private fallbackTimer: number = -1;

  aboutToAppear(): void {
    this.disposed = false;
    this.unsubscribeLink = getAuthService().onQrLinkChange((link: string): void => {
      if (this.disposed || link === this.link) { return; }
      this.link = link;
      this.renderCode(link);
    });
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.clearFallbackTimer();
    if (this.unsubscribeLink !== null) {
      this.unsubscribeLink();
      this.unsubscribeLink = null;
    }
    this.releaseCurrentPixelMap();
  }

  private clearFallbackTimer(): void {
    if (this.fallbackTimer !== -1) {
      clearTimeout(this.fallbackTimer);
      this.fallbackTimer = -1;
    }
  }

  private releaseCurrentPixelMap(): void {
    const old: image.PixelMap | null = this.code;
    this.code = null;
    if (old !== null) {
      old.release().catch((): void => {});
    }
  }

  private onLanguageChanged(): void {
    this.steps = qrSteps();
  }

  private renderCode(link: string): void {
    // 每次链接变化（含清空）均先作废上一轮并立即撤下旧码，
    // 保证换码失败、挂起超时或清空链接后绝不残留过期二维码。
    this.renderSeq += 1;
    const seq: number = this.renderSeq;
    this.clearFallbackTimer();
    this.releaseCurrentPixelMap();
    this.failed = false;
    if (link === '') {
      return;
    }
    this.fallbackTimer = setTimeout((): void => {
      this.fallbackTimer = -1;
      if (this.disposed || seq !== this.renderSeq) { return; }
      this.releaseCurrentPixelMap();
      this.failed = true;
    }, 10000);
    const options: generateBarcode.CreateOptions = {
      scanType: scanCore.ScanType.QR_CODE,
      height: QR_PIXEL_SIZE,
      width: QR_PIXEL_SIZE
    };
    generateBarcode.createBarcode(link, options).then((pixels: image.PixelMap): void => {
      if (this.disposed || seq !== this.renderSeq) {
        pixels.release().catch((): void => {});
        return;
      }
      this.clearFallbackTimer();
      this.releaseCurrentPixelMap();
      this.code = pixels;
      this.failed = false;
      if (this.motionOn()) {
        this.qrOpacity = 0.72;
        setTimeout((): void => {
          if (!this.disposed && seq === this.renderSeq) {
            this.qrOpacity = 1;
          }
        }, 16);
      } else {
        this.qrOpacity = 1;
      }
    }).catch((caught: Object): void => {
      logE(`QrLoginPage.createBarcode failed: ${JSON.stringify(caught)}`);
      if (this.disposed || seq !== this.renderSeq) { return; }
      this.clearFallbackTimer();
      this.releaseCurrentPixelMap();
      this.failed = true;
    });
  }

  private switchToPhoneLogin(): void {
    getAuthService().switchToPhoneLogin();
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

  private softAccentColor(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : accentSoft();
  }

  private motionOn(): boolean {
    void this.smoothTransitions;
    void this.powerActive;
    return loginMotionEnabled();
  }

  @Builder
  private qrSurface() {
    // 加载、成功、失败三态共享同一 252vp 占位，零高度跳动；成功态强制纯白底与完整静区。
    Stack({ alignContent: Alignment.Center }) {
      if (this.code !== null) {
        Image(this.code)
          .draggable(false)
          .width(this.layoutMetrics().qrSizeVp - 32)
          .height(this.layoutMetrics().qrSizeVp - 32)
          .interpolation(ImageInterpolation.None)
          .opacity(this.qrOpacity)
          .animation(this.motionOn()
            ? { duration: 200, curve: Curve.EaseOut }
            : { duration: 0 });
      } else if (this.failed) {
        Column({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.qrcode'))
            .fontSize(32).fontColor([COLOR_ICON_SECONDARY]);
          Text($r('app.string.lg_qr_failed'))
            .fontSize(14).fontColor($r('app.color.login_secondary_text'))
            .textAlign(TextAlign.Center);
        }
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .padding({ left: 16, right: 16 });
      } else {
        Column({ space: 12 }) {
          LoadingProgress().width(32).height(32).color(COLOR_ICON_SECONDARY);
          Text($r('app.string.lg_qr_generating'))
            .fontSize(13.5).fontColor($r('app.color.login_secondary_text'))
            .textAlign(TextAlign.Center);
        }
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center);
      }
    }
    .width(this.layoutMetrics().qrSizeVp)
    .height(this.layoutMetrics().qrSizeVp)
    .backgroundColor(this.code !== null ? Color.White : $r('app.color.login_card_bg'))
    .borderRadius(24)
    .shadow(this.code !== null ? { radius: 18, color: '#12000000', offsetY: 6 } : { radius: 0 });
  }

  @Builder
  private qrStatusCaption() {
    Row({ space: 5 }) {
      if (this.code !== null) {
        SymbolGlyph($r('sys.symbol.arrow_clockwise'))
          .fontSize(13).fontColor([COLOR_ICON_SECONDARY]);
        Text($r('app.string.lg_qr_auto_refresh'))
          .fontSize(13).fontColor($r('app.color.login_secondary_text'));
      } else if (this.failed) {
        Text($r('app.string.lg_qr_use_phone_hint'))
          .fontSize(13).fontColor($r('app.color.login_secondary_text'));
      } else {
        Text($r('app.string.lg_qr_please_wait'))
          .fontSize(13).fontColor($r('app.color.login_secondary_text'));
      }
    }
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center);
  }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        Column({ space: 6 }) {
          Text($r('app.string.lg_qr_title'))
            .fontSize(this.layoutMetrics().titleFontFp)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .textAlign(TextAlign.Center);
          Text($r('app.string.lg_qr_body'))
            .fontSize(this.layoutMetrics().subtitleFontFp)
            .fontColor($r('app.color.login_secondary_text'))
            .textAlign(TextAlign.Center)
            .lineHeight(22)
            .padding({ left: 8, right: 8 });
        }
        .width('100%');

        this.qrSurface();
        this.qrStatusCaption();

        Column({ space: 13 }) {
          ForEach(this.steps, (step: QrLoginStep) => {
            Row({ space: 12 }) {
              Text(step.index)
                .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.accentColor())
                .width(24).height(24).textAlign(TextAlign.Center)
                .backgroundColor(this.softAccentColor()).borderRadius(12);
              Text(step.text)
                .fontSize(15).fontColor(COLOR_TEXT_PRIMARY)
                .lineHeight(21)
                .layoutWeight(1);
            }
            .width('100%')
            .alignItems(VerticalAlign.Top);
          }, (step: QrLoginStep): string => `${step.index}_${step.text}`);
        }
        .width('100%')
        .padding({ left: 10, right: 10, top: 8, bottom: 6 })
        .alignItems(HorizontalAlign.Start);

        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.phone'))
              .fontSize(17)
              .fontColor([this.failed ? this.onAccentColor() : this.accentColor()]);
            Text($r('app.string.lg_use_phone'))
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.failed ? this.onAccentColor() : this.accentColor());
          }
          .justifyContent(FlexAlign.Center);
        }
        .width('100%')
        .height(this.layoutMetrics().primaryButtonHeightVp)
        .backgroundColor(this.failed ? this.accentColor() : this.softAccentColor())
        .borderRadius(17)
        .margin({ top: 4 })
        .onClick((): void => this.switchToPhoneLogin());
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
    .backgroundColor($r('app.color.login_bg'));
  }
}
