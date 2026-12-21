import { musicDurationLabel, musicFormatLabel, MusicTrack, trackKeyOf } from '../../util/musicTrackModel';
import { musicCoverGradient, musicDividerColor } from '../../util/musicCenterStyle';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';
import { str } from '../../util/strings';
import {
  cachedMusicCover, ensureMusicCover, musicCoverSource
} from '../../services/MusicCoverCache';

// 通用曲目行 V8：扁平连续表面、发丝线分隔、零 backdropBlur、
// 46vp 封面支持 coverMini 零网络预填、44vp 移出热区。

export const MUSIC_ROW_PLAIN: string = 'plain';
export const MUSIC_ROW_REMOVE: string = 'remove';
export const MUSIC_ROW_FORMAT: string = 'format';

const COVER: number = 46;

@Component
export struct MusicTrackRow {
  @Prop track: MusicTrack;
  @Prop index: number;
  @Prop active: boolean;
  @Prop playing: boolean;
  @Prop trailing: string;
  @Prop showDivider: boolean = false;
  onTap: () => void = (): void => {};
  onRemove: () => void = (): void => {};
  @State private coverPath: string = '';

  aboutToAppear(): void {
    this.loadCover();
  }

  aboutToReuse(): void {
    this.coverPath = '';
    this.loadCover();
  }

  private loadCover(): void {
    const fileId: number = this.track.coverFileId;
    if (fileId <= 0) {
      return;
    }
    this.coverPath = cachedMusicCover(fileId);
    if (this.coverPath !== '') {
      return;
    }
    ensureMusicCover(fileId).then((path: string): void => {
      if (path !== '' && this.track.coverFileId === fileId) {
        this.coverPath = path;
      }
    });
  }

  private metaLabel(): string {
    const artist: string = this.track.artist !== '' ? this.track.artist : str('mc_unknown_artist');
    if (this.trailing === MUSIC_ROW_FORMAT) {
      return this.track.album !== '' ? `${artist} · ${this.track.album}` : artist;
    }
    const format: string = musicFormatLabel(this.track.mimeType, this.track.fileName);
    return format !== '' ? `${artist} · ${format}` : artist;
  }

  build() {
    Column() {
      if (this.showDivider) {
        Row() {
          Column().width('100%').height(0.5).backgroundColor(musicDividerColor());
        }
        .width('100%')
        .padding({ left: this.index >= 0 ? 90 : 58 });
      }
      Row({ space: 12 }) {
        if (this.index >= 0) {
          Text(`${this.index + 1}`)
            .width(20).fontSize(13).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
        }
        Stack() {
          Column().width(COVER).height(COVER).borderRadius(11)
            .linearGradient(musicCoverGradient(this.track));
          if (this.coverPath !== '') {
            Image(musicCoverSource(this.coverPath)).draggable(false)
              .width(COVER).height(COVER).borderRadius(11)
              .objectFit(ImageFit.Cover);
          } else if (this.track.coverMini !== '') {
            Image(this.track.coverMini).draggable(false)
              .width(COVER).height(COVER).borderRadius(11)
              .objectFit(ImageFit.Cover);
          }
          if (this.active) {
            Column() {
              SymbolGlyph($r(this.playing ? 'sys.symbol.speaker_wave_2' : 'sys.symbol.pause_fill'))
                .fontSize(18).fontColor([Color.White]);
            }
            .width(COVER).height(COVER).borderRadius(11)
            .justifyContent(FlexAlign.Center)
            .backgroundColor('#73071A1C');
          }
          Column().width(COVER).height(COVER).borderRadius(11)
            .border({ width: 0.5, color: musicDividerColor() })
            .hitTestBehavior(HitTestMode.None);
        }
        .width(COVER).height(COVER)
        .borderRadius(11)
        .clip(true);

        Column({ space: 2 }) {
          Text(this.track.title)
            .fontSize(15.5).fontWeight(FontWeight.Medium)
            .fontColor(this.active ? COLOR_PRIMARY : COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%');
          Text(this.metaLabel())
            .fontSize(13).fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%');
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Start);

        if (this.trailing === MUSIC_ROW_FORMAT) {
          if (musicFormatLabel(this.track.mimeType, this.track.fileName) !== '') {
            Text(musicFormatLabel(this.track.mimeType, this.track.fileName))
              .fontSize(11).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_SECONDARY)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(5)
              .border({ width: 1, color: musicDividerColor() });
          }
        } else {
          Text(musicDurationLabel(this.track.durationSec))
            .fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
        }

        if (this.trailing === MUSIC_ROW_REMOVE) {
          Row() {
            Row() {
              SymbolGlyph($r('sys.symbol.minus')).fontSize(11).fontColor([COLOR_TEXT_SECONDARY]);
            }
            .width(22).height(22).borderRadius(11)
            .justifyContent(FlexAlign.Center)
            .alignItems(VerticalAlign.Center)
            .border({ width: 1.2, color: COLOR_TEXT_SECONDARY });
          }
          .width(44).height(44)
          .margin({ right: -10 })
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .onClick((): void => { this.onRemove(); });
        }
      }
      .width('100%').height(68)
      .alignItems(VerticalAlign.Center)
      .onClick((): void => { this.onTap(); });
    }
    .width('100%');
  }
}

export function musicRowKey(track: MusicTrack): string {
  return trackKeyOf(track);
}
