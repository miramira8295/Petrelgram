import { common } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { VideoChatRtmpUrl } from '../../tdkit/GroupCallTypes';
import { avatarInitialOf } from '../../util/avatarInitial';
import { KEY_POWER_CALL_ANIMATIONS } from '../../store/AppSettings';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import { AvatarView } from '../chatlist/AvatarView';

// ─── Petrelgram Live V8 Color Tokens (Light / Dark Graphite) ───
export const LV_HEADER_H: number = 64;
export const LV_MEDIA_RADIUS: number = 22;
export const LV_MEDIA_INSET: number = 13;
export const LV_AVATAR_INTERACTION: number = 34;
export const LV_AVATAR_MEMBER: number = 38;
export const LV_CONTROL_SIDE: number = 48;
export const LV_CONTROL_MIC: number = 62;

export function lvPageBg(dark: boolean): string {
  return dark ? '#151B19' : '#FFFFFF';
}

export function lvSurfaceBg(dark: boolean): string {
  return dark ? '#252D2B' : '#F0F4F2';
}

export function lvHairline(dark: boolean): string {
  return dark ? '#2D3834' : '#E3EAE6';
}

export function lvAccent(dark: boolean): string {
  return dark ? '#76D7B8' : '#0C705E';
}

export function lvAccentWash(dark: boolean): string {
  return dark ? '#203E34' : '#E3F4ED';
}

export function lvTextPrimary(dark: boolean): string {
  return dark ? '#EEF4F0' : '#161E1B';
}

export function lvTextSecondary(dark: boolean): string {
  return dark ? '#A2B2AD' : '#68756F';
}

export function lvRed(dark: boolean): string {
  return dark ? '#FF8E8F' : '#C34043';
}

export function lvRose(dark: boolean): string {
  return dark ? '#472E31' : '#FCEDED';
}

export function lvOrange(dark: boolean): string {
  return dark ? '#EBBA87' : '#AE642A';
}

export function lvPeach(dark: boolean): string {
  return dark ? '#47362B' : '#FFF0DF';
}

export function lvBlue(dark: boolean): string {
  return dark ? '#8DBBED' : '#396CAA';
}

export function lvSky(dark: boolean): string {
  return dark ? '#223748' : '#E4EFFC';
}

export function lvSheetBg(dark: boolean): string {
  return dark ? '#1D2623' : '#F8FAF9';
}

export function lvLiveDotRed(): string {
  return '#F65560';
}

// HWC-safe translucent dark pills used OVER XComponent video surfaces
// (NO backdropBlur over live video textures to keep Hardware Composer direct overlay).
export const LV_VIDEO_PILL_BG: string = '#AD0B1916';
export const LV_VIDEO_PILL_BORDER: string = '#33FFFFFF';
export const LV_VIDEO_HUD_BG: string = '#B8091311';

export function syncLiveStatusBar(context: common.UIAbilityContext | null, useLightIcons: boolean): void {
  if (context === null) { return; }
  window.getLastWindow(context).then((win: window.Window): void => {
    win.setWindowSystemBarProperties({
      statusBarContentColor: useLightIcons ? '#FFFFFF' : '#000000'
    }).catch((): void => {});
  }).catch((): void => {});
}

export function copyTextToClipboard(text: string, toastMsg: string): void {
  if (text === '') { return; }
  try {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    pasteboard.getSystemPasteboard().setData(data).then((): void => {
      showToast(toastMsg, 1400);
    }).catch((): void => {});
  } catch (_) {}
}

// ─── Isolated Leaf Animations (Zero Root Page Rebuilds, 30fps LTPO Cap) ───

@Component
export struct LivePulseDot {
  @Prop dotSize: number = 6;
  @Prop dotColor: string = '#F65560';
  @Prop pulsing: boolean = false;
  @StorageProp(KEY_POWER_CALL_ANIMATIONS) private animEnabled: boolean = true;
  @State private expanded: boolean = false;
  private timer: number = -1;
  private alive: boolean = false;

  aboutToAppear(): void {
    this.alive = true;
    this.syncTimer();
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.stopTimer();
  }

  private syncTimer(): void {
    if (!this.alive || !this.pulsing || !this.animEnabled) {
      this.stopTimer();
      this.expanded = false;
      return;
    }
    if (this.timer !== -1) { return; }
    this.expanded = true;
    this.timer = setInterval((): void => {
      if (!this.alive || !this.pulsing || !this.animEnabled) {
        this.stopTimer();
        this.expanded = false;
        return;
      }
      this.expanded = !this.expanded;
    }, 820);
  }

  private stopTimer(): void {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  build() {
    Circle({ width: this.dotSize, height: this.dotSize })
      .fill(this.dotColor)
      .opacity(this.pulsing && this.animEnabled ? (this.expanded ? 1 : 0.42) : 1)
      .scale({
        x: this.pulsing && this.animEnabled ? (this.expanded ? 1.15 : 0.9) : 1,
        y: this.pulsing && this.animEnabled ? (this.expanded ? 1.15 : 0.9) : 1
      })
      .animation({
        duration: 720,
        curve: Curve.EaseInOut,
        expectedFrameRateRange: { expected: 30, min: 15, max: 30 }
      });
  }
}

const WAVE_BARS_SMALL: number[] = [0.45, 0.95, 0.65, 1.0, 0.5];
const WAVE_BARS_STAGE: number[] = [0.22, 0.42, 0.72, 0.5, 0.96, 0.66, 0.85, 0.4, 0.25];

@Component
export struct LiveSpeakingWave {
  @Prop barColor: string = '#0C705E';
  @Prop waveHeight: number = 20;
  @Prop barWidth: number = 3;
  @Prop barGap: number = 2.5;
  @Prop speaking: boolean = false;
  @Prop stageStyle: boolean = false;
  @StorageProp(KEY_POWER_CALL_ANIMATIONS) private animEnabled: boolean = true;
  @State private phase: number = 0;
  private timer: number = -1;
  private alive: boolean = false;

  aboutToAppear(): void {
    this.alive = true;
    this.syncTimer();
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.stopTimer();
  }

  private syncTimer(): void {
    if (!this.alive || !this.speaking || !this.animEnabled) {
      this.stopTimer();
      return;
    }
    if (this.timer !== -1) { return; }
    this.timer = setInterval((): void => {
      if (!this.alive || !this.speaking || !this.animEnabled) {
        this.stopTimer();
        return;
      }
      this.phase = (this.phase + 1) % 3;
    }, 360);
  }

  private stopTimer(): void {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private scaleForBar(base: number, idx: number): number {
    if (!this.speaking || !this.animEnabled) {
      return Math.max(0.24, base * (this.speaking ? 0.85 : 0.48));
    }
    const shift: number = (this.phase + idx) % 3;
    const factor: number = shift === 0 ? 1.0 : (shift === 1 ? 0.58 : 0.82);
    return Math.max(0.22, Math.min(1.0, base * factor * 1.08));
  }

  build() {
    Row({ space: this.barGap }) {
      ForEach(this.stageStyle ? WAVE_BARS_STAGE : WAVE_BARS_SMALL, (base: number, idx: number) => {
        Column()
          .width(this.barWidth)
          .height(this.waveHeight)
          .borderRadius(this.barWidth / 2)
          .backgroundColor(this.barColor)
          .opacity(this.stageStyle ? (0.45 + base * 0.55) : 1)
          .scale({ x: 1, y: this.scaleForBar(base, idx) })
          .animation({
            duration: 320,
            curve: Curve.EaseInOut,
            expectedFrameRateRange: { expected: 30, min: 15, max: 30 }
          });
      }, (_base: number, idx: number): string => `wb_${idx}`);
    }
    .height(this.waveHeight)
    .alignItems(VerticalAlign.Center);
  }
}

// ─── Unified 64vp Header with 42vp Circular Buttons & Horizontal 3-Dot More ───

@Component
export struct LiveHorizontalDotsIcon {
  @Prop dotColor: string = '#161E1B';

  build() {
    Row({ space: 3.5 }) {
      Circle({ width: 3.8, height: 3.8 }).fill(this.dotColor);
      Circle({ width: 3.8, height: 3.8 }).fill(this.dotColor);
      Circle({ width: 3.8, height: 3.8 }).fill(this.dotColor);
    }.alignItems(VerticalAlign.Center).justifyContent(FlexAlign.Center);
  }
}

@Component
export struct LiveViewerHeader {
  @Prop dark: boolean = false;
  @Prop title: string = '';
  @Prop statusText: string = '';
  @Prop dotColor: string = '#F65560';
  @Prop dotPulsing: boolean = false;
  @Prop badgeText: string = '';
  @Prop showPip: boolean = false;
  @Prop pipEnabled: boolean = true;
  @Prop retryable: boolean = false;
  onBack: () => void = (): void => {};
  onPip: () => void = (): void => {};
  onMore: () => void = (): void => {};
  onRetryStatus: () => void = (): void => {};

  build() {
    Row({ space: 8 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_left'))
          .fontSize(20)
          .fontColor([lvTextPrimary(this.dark)]);
      }
      .width(42).height(42)
      .backgroundColor(lvSurfaceBg(this.dark))
      .onClick((): void => { this.onBack(); });

      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(lvTextPrimary(this.dark))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        Row({ space: 6 }) {
          LivePulseDot({
            dotSize: 6,
            dotColor: this.dotColor,
            pulsing: this.dotPulsing
          });
          Text(this.statusText)
            .fontSize(12)
            .fontColor(lvTextSecondary(this.dark))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
          if (this.badgeText !== '') {
            Text(this.badgeText)
              .fontSize(10.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(lvAccent(this.dark))
              .backgroundColor(lvAccentWash(this.dark))
              .borderRadius(6)
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
              .flexShrink(0);
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center);
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 4, right: 4 })
      .onClick((): void => {
        if (this.retryable) { this.onRetryStatus(); }
      });

      if (this.showPip) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.plus_square_on_square'))
            .fontSize(18)
            .fontColor([lvTextPrimary(this.dark)]);
        }
        .width(42).height(42)
        .backgroundColor(lvSurfaceBg(this.dark))
        .enabled(this.pipEnabled)
        .opacity(this.pipEnabled ? 1 : 0.45)
        .onClick((): void => { this.onPip(); });
      }

      Button({ type: ButtonType.Circle }) {
        LiveHorizontalDotsIcon({ dotColor: lvTextPrimary(this.dark) });
      }
      .width(42).height(42)
      .backgroundColor(lvSurfaceBg(this.dark))
      .onClick((): void => { this.onMore(); });
    }
    .width('100%')
    .height(LV_HEADER_H)
    .padding({ left: 13, right: 13, top: 4, bottom: 8 })
    .backgroundColor(lvPageBg(this.dark))
    .alignItems(VerticalAlign.Center);
  }
}

// ─── Audio-Only Speaker / Channel Stage (Replaces Black Video Box) ───

@Component
export struct LiveAudioStage {
  @Prop dark: boolean = false;
  @Prop badgeText: string = '';
  @Prop name: string = '';
  @Prop statusText: string = '';
  @Prop avatarPath: string = '';
  @Prop colorSeed: number = 0;
  @Prop speaking: boolean = false;
  @Prop stageHeight: number = 208;
  @Prop compact: boolean = false;

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: this.compact ? 6 : 10 }) {
        Row({ space: this.compact ? 10 : 16 }) {
          LiveSpeakingWave({
            barColor: lvAccent(this.dark),
            waveHeight: this.compact ? 40 : 54,
            barWidth: 3,
            barGap: this.compact ? 2.5 : 3.5,
            speaking: this.speaking,
            stageStyle: true
          });
          Stack({ alignContent: Alignment.Center }) {
            AvatarView({
              avatarPath: this.avatarPath,
              animPath: '',
              animationPaused: true,
              initials: avatarInitialOf(this.name || '?'),
              colorSeed: this.colorSeed,
              avatarSize: this.compact ? 60 : 76
            });
          }
          .padding(3)
          .borderRadius((this.compact ? 66 : 82) / 3)
          .backgroundColor(lvPageBg(this.dark))
          .border({
            width: this.speaking ? 2 : 0,
            color: this.speaking ? lvAccent(this.dark) : Color.Transparent
          });
          LiveSpeakingWave({
            barColor: lvAccent(this.dark),
            waveHeight: this.compact ? 40 : 54,
            barWidth: 3,
            barGap: this.compact ? 2.5 : 3.5,
            speaking: this.speaking,
            stageStyle: true
          });
        }
        .alignItems(VerticalAlign.Center);

        Text(this.name)
          .fontSize(this.compact ? 16 : 19)
          .fontWeight(FontWeight.Bold)
          .fontColor(lvTextPrimary(this.dark))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .padding({ left: 16, right: 16 });

        if (this.statusText !== '') {
          Row({ space: 5 }) {
            if (this.speaking) {
              SymbolGlyph($r('sys.symbol.mic_fill'))
                .fontSize(12)
                .fontColor([lvAccent(this.dark)]);
            }
            Text(this.statusText)
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(lvAccent(this.dark))
              .maxLines(1);
          }.alignItems(VerticalAlign.Center);
        }
      }
      .width('100%')
      .padding({ top: 14 })
      .alignItems(HorizontalAlign.Center);

      if (this.badgeText !== '') {
        Row({ space: 5 }) {
          Circle({ width: 6, height: 6 }).fill(lvAccent(this.dark));
          Text(this.badgeText)
            .fontSize(11.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(lvAccent(this.dark));
        }
        .padding({ left: 9, right: 10, top: 4, bottom: 4 })
        .borderRadius(20)
        .backgroundColor(lvPageBg(this.dark))
        .position({ x: 12, y: 12 });
      }
    }
    .width('100%')
    .height(this.stageHeight)
    .borderRadius(24)
    .backgroundColor(lvAccentWash(this.dark))
    .clip(true);
  }
}

// ─── Media State Overlay (Clean Card or Frozen-Frame Scrim) ───

@Component
export struct LiveStateOverlay {
  @Prop dark: boolean = false;
  @Prop overVideo: boolean = false;
  @Prop loading: boolean = false;
  @Prop icon: string = '';
  @Prop title: string = '';
  @Prop detail: string = '';
  @Prop actionText: string = '';
  @Prop secondaryActionText: string = '';
  onAction: () => void = (): void => {};
  onSecondaryAction: () => void = (): void => {};

  build() {
    Column({ space: 7 }) {
      if (this.loading) {
        LoadingProgress()
          .width(34).height(34)
          .color(this.overVideo ? '#FFFFFF' : lvAccent(this.dark));
      } else if (this.icon !== '') {
        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r(this.icon))
            .fontSize(22)
            .fontColor([this.overVideo ? '#E1F3EC' : lvAccent(this.dark)]);
        }
        .width(44).height(44)
        .borderRadius(22)
        .backgroundColor(this.overVideo ? '#24FFFFFF' : lvAccentWash(this.dark));
      }

      if (this.title !== '') {
        Text(this.title)
          .fontSize(16.5)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.overVideo ? '#FFFFFF' : lvTextPrimary(this.dark))
          .textAlign(TextAlign.Center)
          .maxLines(1);
      }

      if (this.detail !== '') {
        Text(this.detail)
          .fontSize(12.5)
          .lineHeight(18)
          .fontColor(this.overVideo ? '#D6FFFFFF' : lvTextSecondary(this.dark))
          .textAlign(TextAlign.Center)
          .maxLines(2)
          .padding({ left: 18, right: 18 });
      }

      if (this.actionText !== '' || this.secondaryActionText !== '') {
        Row({ space: 8 }) {
          if (this.actionText !== '') {
            Button(this.actionText)
              .height(34)
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .padding({ left: 16, right: 16 })
              .borderRadius(17)
              .backgroundColor(this.overVideo ? '#EBFFFFFF' : lvPageBg(this.dark))
              .fontColor(this.overVideo ? '#19312B' : lvTextPrimary(this.dark))
              .onClick((): void => { this.onAction(); });
          }
          if (this.secondaryActionText !== '') {
            Button(this.secondaryActionText)
              .height(34)
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .padding({ left: 16, right: 16 })
              .borderRadius(17)
              .backgroundColor(lvAccent(this.dark))
              .fontColor(this.dark ? '#151B19' : '#FFFFFF')
              .onClick((): void => { this.onSecondaryAction(); });
          }
        }.margin({ top: 4 });
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(this.overVideo ? '#A60B1919' : lvSurfaceBg(this.dark));
  }
}

// ─── V8 Bottom Sheet Components ───

@Component
export struct LiveSheetHeader {
  @Prop dark: boolean = false;
  @Prop title: string = '';
  onClose: () => void = (): void => {};

  build() {
    Row({ space: 10 }) {
      Text(this.title)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(lvTextPrimary(this.dark))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis });
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.xmark'))
          .fontSize(15)
          .fontColor([lvTextSecondary(this.dark)]);
      }
      .width(34).height(34)
      .backgroundColor(lvSurfaceBg(this.dark))
      .onClick((): void => { this.onClose(); });
    }
    .width('100%')
    .alignItems(VerticalAlign.Center);
  }
}

@Component
export struct LiveConfirmSheetBody {
  @Prop dark: boolean = false;
  @Prop title: string = '';
  @Prop targetName: string = '';
  @Prop targetSubtitle: string = '';
  @Prop targetAvatar: string = '';
  @Prop targetSeed: number = 0;
  @Prop noticeText: string = '';
  @Prop noticeTone: string = 'info'; // info | warn | danger
  @Prop previewText: string = '';
  @Prop noteText: string = '';
  @Prop cancelText: string = '';
  @Prop confirmText: string = '';
  @Prop danger: boolean = false;
  @Prop busy: boolean = false;
  onCancel: () => void = (): void => {};
  onConfirm: () => void = (): void => {};

  private noticeBg(): string {
    if (this.noticeTone === 'danger') { return lvRose(this.dark); }
    if (this.noticeTone === 'warn') { return lvPeach(this.dark); }
    return lvSurfaceBg(this.dark);
  }

  private noticeFg(): string {
    if (this.noticeTone === 'danger') { return lvRed(this.dark); }
    if (this.noticeTone === 'warn') { return lvOrange(this.dark); }
    return lvTextSecondary(this.dark);
  }

  build() {
    Column({ space: 14 }) {
      LiveSheetHeader({
        dark: this.dark,
        title: this.title,
        onClose: (): void => { this.onCancel(); }
      });

      if (this.targetName !== '') {
        Row({ space: 12 }) {
          AvatarView({
            avatarPath: this.targetAvatar,
            animPath: '',
            animationPaused: true,
            initials: avatarInitialOf(this.targetName || '?'),
            colorSeed: this.targetSeed,
            avatarSize: 44
          });
          Column({ space: 2 }) {
            Text(this.targetName)
              .fontSize(16.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(lvTextPrimary(this.dark))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
            if (this.targetSubtitle !== '') {
              Text(this.targetSubtitle)
                .fontSize(12.5)
                .fontColor(lvTextSecondary(this.dark))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis });
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start);
        }.width('100%').alignItems(VerticalAlign.Center);
      }

      if (this.previewText !== '') {
        Text(this.previewText)
          .fontSize(15)
          .lineHeight(22)
          .fontColor(lvTextPrimary(this.dark))
          .width('100%')
          .padding(14)
          .borderRadius(16)
          .backgroundColor(lvPageBg(this.dark));
      }

      if (this.noticeText !== '') {
        Row({ space: 10 }) {
          SymbolGlyph($r(this.noticeTone === 'danger' ? 'sys.symbol.exclamationmark_triangle' : 'sys.symbol.info_circle'))
            .fontSize(18)
            .fontColor([this.noticeFg()]);
          Text(this.noticeText)
            .fontSize(13.5)
            .lineHeight(20)
            .fontColor(this.noticeFg())
            .layoutWeight(1);
        }
        .width('100%')
        .padding(14)
        .borderRadius(16)
        .backgroundColor(this.noticeBg())
        .alignItems(VerticalAlign.Top);
      }

      if (this.noteText !== '') {
        Text(this.noteText)
          .fontSize(13)
          .lineHeight(19)
          .fontColor(lvTextSecondary(this.dark))
          .width('100%');
      }

      Row({ space: 10 }) {
        Button(this.cancelText !== '' ? this.cancelText : str('cancel'))
          .layoutWeight(0.65)
          .height(48)
          .fontSize(15.5)
          .fontWeight(FontWeight.Medium)
          .borderRadius(24)
          .backgroundColor(lvSurfaceBg(this.dark))
          .fontColor(lvTextPrimary(this.dark))
          .enabled(!this.busy)
          .onClick((): void => { this.onCancel(); });

        Button(this.confirmText)
          .layoutWeight(1)
          .height(48)
          .fontSize(15.5)
          .fontWeight(FontWeight.Bold)
          .borderRadius(24)
          .backgroundColor(this.danger ? lvRed(this.dark) : lvAccent(this.dark))
          .fontColor(this.dark ? '#151B19' : '#FFFFFF')
          .enabled(!this.busy)
          .onClick((): void => { this.onConfirm(); });
      }.width('100%').margin({ top: 4 });
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 26 });
  }
}

@Component
export struct LiveRtmpUrlSheetBody {
  @Prop dark: boolean = false;
  @Prop rtmpUrl: VideoChatRtmpUrl = { url: '', streamKey: '' };
  @Prop loading: boolean = false;
  @Prop isOwner: boolean = false;
  @State private revealKey: boolean = false;
  @State private confirmReset: boolean = false;
  onClose: () => void = (): void => {};
  onReload: () => void = (): void => {};
  onResetKey: () => void = (): void => {};

  build() {
    Column({ space: 14 }) {
      LiveSheetHeader({
        dark: this.dark,
        title: str('lv_rtmp_credentials_title'),
        onClose: (): void => { this.onClose(); }
      });

      if (this.loading) {
        Column({ space: 10 }) {
          LoadingProgress().width(28).height(28).color(lvAccent(this.dark));
          Text($r('app.string.lv_rtmp_loading'))
            .fontSize(13).fontColor(lvTextSecondary(this.dark));
        }.width('100%').height(120).justifyContent(FlexAlign.Center);
      } else if (this.rtmpUrl.url === '') {
        Column({ space: 10 }) {
          Text($r('app.string.lv_rtmp_load_failed'))
            .fontSize(14).fontColor(lvTextSecondary(this.dark));
          Button(str('settings_retry'))
            .height(38)
            .padding({ left: 20, right: 20 })
            .borderRadius(19)
            .backgroundColor(lvAccent(this.dark))
            .fontColor(this.dark ? '#151B19' : '#FFFFFF')
            .onClick((): void => { this.onReload(); });
        }.width('100%').height(120).justifyContent(FlexAlign.Center);
      } else {
        Column({ space: 6 }) {
          Text($r('app.string.lv_rtmp_server_url'))
            .fontSize(12.5).fontColor(lvTextSecondary(this.dark));
          Row({ space: 8 }) {
            Text(this.rtmpUrl.url)
              .fontSize(13.5)
              .fontColor(lvTextPrimary(this.dark))
              .layoutWeight(1)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
            Button(str('copy'))
              .height(32)
              .fontSize(12.5)
              .padding({ left: 12, right: 12 })
              .borderRadius(16)
              .backgroundColor(lvAccentWash(this.dark))
              .fontColor(lvAccent(this.dark))
              .onClick((): void => {
                copyTextToClipboard(this.rtmpUrl.url, str('lv_rtmp_copied'));
              });
          }
          .width('100%')
          .padding(12)
          .borderRadius(14)
          .backgroundColor(lvSurfaceBg(this.dark))
          .alignItems(VerticalAlign.Center);
        }.width('100%').alignItems(HorizontalAlign.Start);

        Column({ space: 6 }) {
          Row() {
            Text($r('app.string.lv_rtmp_stream_key'))
              .fontSize(12.5).fontColor(lvTextSecondary(this.dark)).layoutWeight(1);
            Text(this.revealKey ? str('lv_rtmp_hide_key') : str('lv_rtmp_show_key'))
              .fontSize(12.5).fontColor(lvAccent(this.dark))
              .onClick((): void => { this.revealKey = !this.revealKey; });
          }.width('100%');
          Row({ space: 8 }) {
            Text(this.revealKey ? this.rtmpUrl.streamKey : '••••••••••••••••••••')
              .fontSize(13.5)
              .fontColor(lvTextPrimary(this.dark))
              .layoutWeight(1)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
            Button(str('copy'))
              .height(32)
              .fontSize(12.5)
              .padding({ left: 12, right: 12 })
              .borderRadius(16)
              .backgroundColor(lvAccentWash(this.dark))
              .fontColor(lvAccent(this.dark))
              .onClick((): void => {
                copyTextToClipboard(this.rtmpUrl.streamKey, str('lv_rtmp_copied'));
              });
          }
          .width('100%')
          .padding(12)
          .borderRadius(14)
          .backgroundColor(lvSurfaceBg(this.dark))
          .alignItems(VerticalAlign.Center);
        }.width('100%').alignItems(HorizontalAlign.Start);

        Text($r('app.string.lv_rtmp_security_note'))
          .fontSize(12.5).lineHeight(18).fontColor(lvTextSecondary(this.dark)).width('100%');

        if (this.isOwner) {
          if (this.confirmReset) {
            Row({ space: 10 }) {
              Button(str('cancel'))
                .layoutWeight(0.7).height(44).borderRadius(22)
                .backgroundColor(lvSurfaceBg(this.dark)).fontColor(lvTextPrimary(this.dark))
                .onClick((): void => { this.confirmReset = false; });
              Button(str('lv_rtmp_reset_confirm'))
                .layoutWeight(1).height(44).borderRadius(22)
                .backgroundColor(lvRed(this.dark)).fontColor(this.dark ? '#151B19' : '#FFFFFF')
                .onClick((): void => {
                  this.confirmReset = false;
                  this.onResetKey();
                });
            }.width('100%');
          } else {
            Button(str('lv_rtmp_reset_key'))
              .width('100%').height(44).borderRadius(22)
              .backgroundColor(lvRose(this.dark)).fontColor(lvRed(this.dark))
              .onClick((): void => { this.confirmReset = true; });
          }
        }
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 26 });
  }
}

@Component
export struct LiveRoomSettingsSheetBody {
  @Prop dark: boolean = false;
  @Prop isRtmp: boolean = false;
  @Prop initialTitle: string = '';
  @Prop canToggleMessages: boolean = false;
  @Prop areMessagesAllowed: boolean = true;
  @Prop canToggleMuteNew: boolean = false;
  @Prop muteNewParticipants: boolean = false;
  @Prop busy: boolean = false;
  @State private draftTitle: string = '';
  onClose: () => void = (): void => {};
  onSaveTitle: (title: string) => void = (): void => {};
  onToggleMessages: (allowed: boolean) => void = (): void => {};
  onToggleMuteNew: (muteNew: boolean) => void = (): void => {};
  onCopyInviteLink: () => void = (): void => {};

  aboutToAppear(): void {
    this.draftTitle = this.initialTitle;
  }

  build() {
    Column({ space: 12 }) {
      LiveSheetHeader({
        dark: this.dark,
        title: str('lv_room_settings_title'),
        onClose: (): void => { this.onClose(); }
      });

      Column({ space: 6 }) {
        Text($r('app.string.lv_room_title_label'))
          .fontSize(12.5).fontColor(lvTextSecondary(this.dark));
        Row({ space: 8 }) {
          TextInput({ placeholder: str('lv_room_title_hint'), text: this.draftTitle })
            .fontSize(15)
            .fontColor(lvTextPrimary(this.dark))
            .backgroundColor(lvSurfaceBg(this.dark))
            .borderRadius(14)
            .height(44)
            .padding({ left: 14, right: 14 })
            .layoutWeight(1)
            .onChange((v: string): void => { this.draftTitle = v; });
          Button(str('save'))
            .height(44)
            .padding({ left: 16, right: 16 })
            .borderRadius(22)
            .backgroundColor(lvAccent(this.dark))
            .fontColor(this.dark ? '#151B19' : '#FFFFFF')
            .enabled(!this.busy && this.draftTitle.trim() !== this.initialTitle.trim())
            .onClick((): void => { this.onSaveTitle(this.draftTitle.trim()); });
        }.width('100%');
      }.width('100%').alignItems(HorizontalAlign.Start);

      if (this.canToggleMessages) {
        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text($r('app.string.lv_allow_messages'))
              .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(lvTextPrimary(this.dark));
            Text($r('app.string.lv_allow_messages_sub'))
              .fontSize(12.5).fontColor(lvTextSecondary(this.dark));
          }.layoutWeight(1).alignItems(HorizontalAlign.Start);
          Toggle({ type: ToggleType.Switch, isOn: this.areMessagesAllowed })
            .selectedColor(lvAccent(this.dark))
            .enabled(!this.busy)
            .onChange((val: boolean): void => { this.onToggleMessages(val); });
        }
        .width('100%').padding({ top: 6, bottom: 6 }).alignItems(VerticalAlign.Center);
      }

      if (!this.isRtmp && this.canToggleMuteNew) {
        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text($r('app.string.lv_mute_new_participants'))
              .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(lvTextPrimary(this.dark));
            Text($r('app.string.lv_mute_new_participants_sub'))
              .fontSize(12.5).fontColor(lvTextSecondary(this.dark));
          }.layoutWeight(1).alignItems(HorizontalAlign.Start);
          Toggle({ type: ToggleType.Switch, isOn: this.muteNewParticipants })
            .selectedColor(lvAccent(this.dark))
            .enabled(!this.busy)
            .onChange((val: boolean): void => { this.onToggleMuteNew(val); });
        }
        .width('100%').padding({ top: 6, bottom: 6 }).alignItems(VerticalAlign.Center);
      }

      Button(str('lv_copy_invite_link'))
        .width('100%')
        .height(46)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .borderRadius(23)
        .backgroundColor(lvAccentWash(this.dark))
        .fontColor(lvAccent(this.dark))
        .enabled(!this.busy)
        .margin({ top: 4 })
        .onClick((): void => { this.onCopyInviteLink(); });
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 26 });
  }
}
