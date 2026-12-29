import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { AudioSourceInfo } from '../../util/audioHeaderProbe';
import { MusicPlaybackSnapshot } from '../../store/MusicPlayerController';
import {
  musicBitrateLabel, musicDurationLabel, musicFormatLabel, musicSampleLabel, musicSizeLabel, MusicTrack
} from '../../util/musicTrackModel';
import { musicCoverGradient, musicDividerColor, musicSoftFill } from '../../util/musicCenterStyle';
import { SystemGlassSurface } from '../chat/SystemGlassSurface';
import { COLOR_ON_PRIMARY, COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';
import { str } from '../../util/strings';
import { musicCoverSource } from '../../services/MusicCoverCache';
import { MusicRoundButton } from './MusicPlayerParts';

// 音乐中心 V8 播放页：自适应大方图（无覆盖专辑名）、单行紧凑音源元数据、
// 44vp 进度条热区 + 圆点滑块、无重阴影主按钮与完整空播放态。
@Component
export struct MusicPlayerView {
  @Prop track: MusicTrack | null;
  @Prop snapshot: MusicPlaybackSnapshot;
  @Prop source: AudioSourceInfo;
  @Prop centerOn: boolean;
  @Prop inCollection: boolean;
  @Prop coverPath: string;
  @Prop hoverMode: boolean = false;
  @Prop hoverUpperHeightVp: number = 0;
  @Prop hoverCreaseHeightVp: number = 0;
  @State private viewW: number = 400;
  @State private viewH: number = 700;
  @State private seekW: number = 1;
  @State private playPressed: boolean = false;

  onToggle: () => void = (): void => {};
  onPrev: () => void = (): void => {};
  onNext: () => void = (): void => {};
  onSeek: (fraction: number) => void = (): void => {};
  onOpenPlaylist: () => void = (): void => {};
  onOpenAddTo: () => void = (): void => {};
  onOpenInChat: () => void = (): void => {};
  onForwardOriginal: () => void = (): void => {};
  onOpenSearch: () => void = (): void => {};

  private compactW(): boolean {
    return this.viewW < 365;
  }

  private compactH(): boolean {
    return this.viewH < 600;
  }

  private padX(): number {
    return this.compactW() ? 20 : 28;
  }

  private coverSize(): number {
    const availW: number = Math.max(140, this.viewW - this.padX() * 2);
    const availH: number = Math.max(140, this.viewH - (this.compactH() ? 305 : 345));
    return Math.min(344, Math.max(148, Math.min(availW, availH)));
  }

  private primarySize(): number {
    return (this.compactW() || this.compactH()) ? 62 : 73;
  }

  private progress(): number {
    const duration: number = this.snapshot.durationMs;
    return duration > 0 ? Math.min(1, Math.max(0, this.snapshot.positionMs / duration)) : 0;
  }

  private artistLabel(): string {
    const artist: string = this.track?.artist ?? '';
    return artist !== '' ? artist : str('mc_unknown_artist');
  }

  private subtitleLabel(): string {
    const artist: string = this.artistLabel();
    const album: string = this.track?.album ?? '';
    return album !== '' ? `${artist} · ${album}` : artist;
  }

  private bitrateLabel(): string {
    if (this.source.bitrateKbps > 0) {
      return `${this.source.bitrateKbps} kbps`;
    }
    const track: MusicTrack | null = this.track;
    return track !== null ? musicBitrateLabel(track.fileSize, track.durationSec) : '';
  }

  private sampleLabel(): string {
    const sample: string = musicSampleLabel(this.source.sampleRateHz);
    if (sample === '') {
      return '';
    }
    return this.source.bitDepth > 0 ? `${sample} · ${this.source.bitDepth} bit` : sample;
  }

  private formatLabel(): string {
    if (this.source.format !== '') {
      return this.source.format;
    }
    const track: MusicTrack | null = this.track;
    return track !== null ? musicFormatLabel(track.mimeType, track.fileName) : '';
  }

  private specsText(): string {
    const bitrate: string = this.bitrateLabel();
    const sample: string = this.sampleLabel();
    const sizeLabel: string = musicSizeLabel(this.track?.fileSize ?? 0);
    return [
      bitrate !== '' ? bitrate : '—',
      sample !== '' ? sample : '—',
      sizeLabel !== '' ? sizeLabel : '—'
    ].join(' · ');
  }

  private sourcePillText(): string {
    const loc: string = (this.track?.localPath ?? '') !== ''
      ? str('mc_source_local') : str('mc_source_cloud');
    const origin: string = this.track?.sourceMessageId !== undefined
      ? str('mc_source_post') : str('mc_source_msg');
    return `${loc} · ${origin}`;
  }

  @Builder
  emptyState() {
    Column({ space: 12 }) {
      Row() {
        SymbolGlyph($r('sys.symbol.music_fill'))
          .fontSize(72).fontColor([$r('app.color.icon_secondary')]);
      }
      .width(Math.min(220, this.coverSize()))
      .height(Math.min(220, this.coverSize()))
      .borderRadius(40)
      .backgroundColor(musicSoftFill())
      .justifyContent(FlexAlign.Center);

      Text($r('app.string.mc_empty_play_title'))
        .fontSize(22).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
        .margin({ top: 6 });
      Text($r('app.string.mc_empty_play_desc'))
        .fontSize(14).fontColor(COLOR_TEXT_SECONDARY)
        .textAlign(TextAlign.Center)
        .lineHeight(22)
        .constraintSize({ maxWidth: 256 });

      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.magnifyingglass'))
          .fontSize(16).fontColor([COLOR_ON_PRIMARY]);
        Text($r('app.string.mc_empty_play_cta'))
          .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_ON_PRIMARY);
      }
      .height(46).borderRadius(23)
      .padding({ left: 22, right: 22 })
      .margin({ top: 8 })
      .backgroundColor(COLOR_PRIMARY)
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .onClick((): void => { this.onOpenSearch(); });

      if (this.centerOn) {
        Row() {
          Text($r('app.string.mc_empty_play_list'))
            .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY);
        }
        .height(44)
        .padding({ left: 16, right: 16 })
        .justifyContent(FlexAlign.Center)
        .onClick((): void => { this.onOpenPlaylist(); });
      }
    }
    .width('100%')
    .constraintSize({ minHeight: '100%' })
    .padding({ left: this.padX(), right: this.padX(), top: 16, bottom: 24 })
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center);
  }

  private hoverCoverSize(): number {
    const maxByH: number = this.hoverUpperHeightVp > 0
      ? Math.max(96, this.hoverUpperHeightVp - 44) : 160;
    const maxByW: number = Math.max(96, Math.floor(this.viewW * 0.36));
    return Math.min(200, Math.min(maxByH, maxByW));
  }

  @Builder
  private trackMetadataRow() {
    Row({ space: 10 }) {
      Column({ space: 4 }) {
        Text(this.track?.title ?? str('mc_no_track'))
          .fontSize(this.compactW() || this.hoverMode ? 20 : 26)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%');
        Text(this.subtitleLabel())
          .fontSize(this.hoverMode ? 14 : 15).fontColor(COLOR_TEXT_SECONDARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%');
      }
      .layoutWeight(1).alignItems(HorizontalAlign.Start);

      Row({ space: 6 }) {
        if (this.track !== null && this.track.chatId !== 0 &&
          ((this.track.sourceMessageId ?? this.track.messageId) > 0)) {
          Stack() {
            SystemGlassSurface({ surface: 'control', radius: 16, fixedWidth: 32, fixedHeight: 32 }) {
              Row() {
                SymbolGlyph($r('sys.symbol.arrowshape_turn_up_right'))
                  .fontSize(14).fontColor([COLOR_TEXT_SECONDARY]);
              }
              .width('100%').height('100%').justifyContent(FlexAlign.Center);
            }
          }
          .width(32).height(32)
          .accessibilityText($r('app.string.fw_forward_original'))
          .onClick((): void => { this.onForwardOriginal(); });
        }
        Stack() {
          SystemGlassSurface({ surface: 'control', radius: 16, fixedHeight: 32 }) {
            Row({ space: 5 }) {
              Column()
                .width(6).height(6).borderRadius(3)
                .backgroundColor((this.track?.localPath ?? '') !== '' ? COLOR_PRIMARY : '#5DB8FF');
              Text(this.sourcePillText())
                .fontSize(this.compactW() ? 11.5 : 12.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_TEXT_SECONDARY)
                .maxLines(1);
              SymbolGlyph($r('sys.symbol.arrow_up_right'))
                .fontSize(11).fontColor([COLOR_TEXT_SECONDARY]);
            }
            .height('100%').padding({ left: 10, right: 10 })
            .alignItems(VerticalAlign.Center);
          }
        }
        .height(32)
        .onClick((): void => { this.onOpenInChat(); });
      }
      .height(44)
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center);
    }
    .width('100%')
    .alignItems(VerticalAlign.Center);
  }

  @Builder
  private transportControlsBlock() {
    // 紧凑单行音源信息（音乐中心开关控制）
    if (this.centerOn) {
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
        Text(this.formatLabel() !== '' ? this.formatLabel() : '—')
          .fontSize(11).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY)
          .borderRadius(5)
          .border({ width: 1, color: COLOR_PRIMARY })
          .padding({ left: 6, right: 6, top: 1, bottom: 1 })
          .margin({ right: 8, top: 2, bottom: 2 });
        Text(this.specsText())
          .fontSize(this.compactW() ? 11.5 : 12.5)
          .fontColor(COLOR_TEXT_SECONDARY)
          .lineHeight(18)
          .margin({ top: 2, bottom: 2 });
      }
      .width('100%')
      .margin({ top: this.hoverMode ? 6 : 14 });
    } else {
      Text($r('app.string.mc_info_off'))
        .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
        .lineHeight(19).width('100%')
        .margin({ top: this.hoverMode ? 6 : 14 });
    }

    // 进度条（44vp 热区 + 滑块圆点）
    Column() {
      Stack({ alignContent: Alignment.Start }) {
        Column().width('100%').height(5).borderRadius(3)
          .backgroundColor($r('app.color.search_track_bg'));
        Column().width(`${this.progress() * 100}%`).height(5).borderRadius(3)
          .backgroundColor(COLOR_PRIMARY);
        Column().width(13).height(13).borderRadius(6.5)
          .backgroundColor(COLOR_PRIMARY)
          .offset({ x: this.progress() * Math.max(0, this.seekW - 13), y: 0 });
      }
      .width('100%').height(44)
      .onAreaChange((_old: Area, area: Area): void => {
        this.seekW = Math.max(1, Number(area.width));
      })
      .onTouch((event: TouchEvent): void => {
        if ((event.type === TouchType.Down || event.type === TouchType.Move) && event.touches.length > 0) {
          const frac: number = Math.max(0, Math.min(1, event.touches[0].x / this.seekW));
          this.onSeek(frac);
        }
      });
      Row() {
        Text(musicDurationLabel(Math.floor(this.snapshot.positionMs / 1000)))
          .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
        Blank();
        Text(`-${musicDurationLabel(Math.max(0, Math.floor((this.snapshot.durationMs - this.snapshot.positionMs) / 1000)))}`)
          .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
      }
      .width('100%').margin({ top: -6 });
    }
    .width('100%').margin({ top: 8 });

    // 播控区
    Row() {
      MusicRoundButton({
        icon: $r('sys.symbol.music_note_list'),
        diameter: 44, iconSize: 22,
        active: this.centerOn,
        mutedIcon: true,
        onTap: (): void => { this.onOpenPlaylist(); }
      });
      MusicRoundButton({
        icon: $r('sys.symbol.backward_end_fill'),
        diameter: 48, iconSize: 26,
        active: true,
        onTap: (): void => { this.onPrev(); }
      });
      Row() {
        if (this.snapshot.loading) {
          LoadingProgress().width(26).height(26).color(COLOR_ON_PRIMARY);
        } else {
          SymbolGlyph($r(this.snapshot.playing ? 'sys.symbol.pause_fill' : 'sys.symbol.play_fill'))
            .fontSize(28).fontColor([COLOR_ON_PRIMARY]);
        }
      }
      .width(this.primarySize()).height(this.primarySize())
      .borderRadius(this.primarySize() / 2)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(COLOR_PRIMARY)
      .scale(this.playPressed ? { x: 0.95, y: 0.95 } : { x: 1, y: 1 })
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 120),
        curve: Curve.FastOutSlowIn
      })
      .onTouch((event: TouchEvent): void => {
        if (event.type === TouchType.Down) {
          this.playPressed = true;
        } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
          this.playPressed = false;
        }
      })
      .onClick((): void => { this.onToggle(); });
      MusicRoundButton({
        icon: $r('sys.symbol.forward_end_fill'),
        diameter: 48, iconSize: 26,
        active: true,
        onTap: (): void => { this.onNext(); }
      });
      MusicRoundButton({
        icon: this.inCollection
          ? $r('sys.symbol.checkmark_square_on_square') : $r('sys.symbol.plus_square_on_square'),
        diameter: 44, iconSize: 22,
        active: this.centerOn && this.track !== null && this.track.sourceMessageId === undefined,
        mutedIcon: !this.inCollection,
        tintAccent: this.inCollection,
        onTap: (): void => { this.onOpenAddTo(); }
      });
    }
    .width('100%').margin({ top: 10 })
    .justifyContent(FlexAlign.SpaceBetween).alignItems(VerticalAlign.Center);

    if (this.centerOn && this.track?.sourceMessageId !== undefined) {
      Text($r('app.string.mc_longpost_no_collect'))
        .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
        .width('100%').textAlign(TextAlign.Center)
        .margin({ top: 14 });
    }
  }

  @Builder
  private hoverPlayerContent() {
    Column() {
      // 上半屏：避让折痕区，横向并排展示唱片封面与曲目信息。
      Row({ space: 20 }) {
        Stack() {
          Column()
            .width('100%').height('100%')
            .linearGradient(musicCoverGradient(this.track));
          if (this.coverPath !== '') {
            Image(musicCoverSource(this.coverPath)).draggable(false)
              .width('100%').height('100%')
              .objectFit(ImageFit.Cover);
          } else if ((this.track?.coverMini ?? '') !== '') {
            Image(this.track!.coverMini).draggable(false)
              .width('100%').height('100%')
              .objectFit(ImageFit.Cover);
          }
          Column()
            .width('100%').height('100%')
            .borderRadius(20)
            .border({ width: 0.5, color: musicDividerColor() })
            .hitTestBehavior(HitTestMode.None);
        }
        .width(this.hoverCoverSize()).height(this.hoverCoverSize())
        .borderRadius(20)
        .clip(true)
        .shadow({ radius: 18, color: '#14000000', offsetX: 0, offsetY: 8 });

        Column() {
          this.trackMetadataRow();
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center);
      }
      .width('100%')
      .height(this.hoverUpperHeightVp > 0 ? this.hoverUpperHeightVp : '48%')
      .padding({ left: this.padX(), right: this.padX() })
      .alignItems(VerticalAlign.Center);

      // 中间折痕避让带
      Blank().height(Math.max(12, this.hoverCreaseHeightVp));

      // 下半屏：进度条与播控操作区
      Column() {
        this.transportControlsBlock();
      }
      .width('100%')
      .layoutWeight(1)
      .padding({ left: this.padX(), right: this.padX(), bottom: 12 })
      .justifyContent(FlexAlign.Center);
    }
    .width('100%')
    .height('100%');
  }

  @Builder
  playerContent() {
    Column() {
      // 封面（自适应方图，无文字叠加）
      Column() {
        Stack() {
          Column()
            .width('100%').height('100%')
            .linearGradient(musicCoverGradient(this.track));
          if (this.coverPath !== '') {
            Image(musicCoverSource(this.coverPath)).draggable(false)
              .width('100%').height('100%')
              .objectFit(ImageFit.Cover);
          } else if ((this.track?.coverMini ?? '') !== '') {
            Image(this.track!.coverMini).draggable(false)
              .width('100%').height('100%')
              .objectFit(ImageFit.Cover);
          }
          Column()
            .width('100%').height('100%')
            .borderRadius(23)
            .border({ width: 0.5, color: musicDividerColor() })
            .hitTestBehavior(HitTestMode.None);
        }
        .width(this.coverSize()).height(this.coverSize())
        .borderRadius(23)
        .clip(true)
        .shadow({ radius: 22, color: '#14000000', offsetX: 0, offsetY: 10 });
      }
      .width('100%')
      .padding({ top: 10, bottom: 14 })
      .alignItems(HorizontalAlign.Center);

      this.trackMetadataRow();
      this.transportControlsBlock();
    }
    .width('100%')
    .constraintSize({ minHeight: '100%' })
    .justifyContent(FlexAlign.SpaceEvenly)
    .padding({ left: this.padX(), right: this.padX(), top: 8, bottom: 16 });
  }

  build() {
    if (this.hoverMode && this.track !== null) {
      Column() {
        this.hoverPlayerContent();
      }
      .width('100%').height('100%')
      .onAreaChange((_o: Area, n: Area): void => {
        const w: number = Number(n.width);
        const h: number = Number(n.height);
        if (w > 0 && Math.abs(w - this.viewW) > 1) { this.viewW = w; }
        if (h > 0 && Math.abs(h - this.viewH) > 1) { this.viewH = h; }
      });
    } else {
      Scroll() {
        if (this.track === null) {
          this.emptyState();
        } else {
          this.playerContent();
        }
      }
      .width('100%').height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .onAreaChange((_o: Area, n: Area): void => {
        const w: number = Number(n.width);
        const h: number = Number(n.height);
        if (w > 0 && Math.abs(w - this.viewW) > 1) { this.viewW = w; }
        if (h > 0 && Math.abs(h - this.viewH) > 1) { this.viewH = h; }
      });
    }
  }
}
