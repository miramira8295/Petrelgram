import { cachedMusicCover, musicCoverSource } from '../../services/MusicCoverCache';
import { cachedMusicTrack } from '../../services/MusicTrackResolver';
import { musicDividerColor, musicEmptyTileFill, musicKeyGradient, musicPageBg } from '../../util/musicCenterStyle';
import { KEY_APP_DARK } from '../../util/theme';

// 合集 2×2 封面拼图（方案 1A）：严格只读取进程内已缓存的曲目与封面，
// 缺失时立即退回散列渐变色块，零新增网络请求。
@Component
export struct MusicCollectionMosaic {
  @Prop trackKeys: string[] = [];
  @Prop cornerRadius: number = 17;
  @Prop gap: number = 1.5;
  @Prop mosaicSize: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;

  private tileCoverSource(slot: number): string {
    if (slot >= this.trackKeys.length) {
      return '';
    }
    const track = cachedMusicTrack(this.trackKeys[slot]);
    if (track === null) {
      return '';
    }
    const path: string = cachedMusicCover(track.coverFileId);
    if (path !== '') {
      return musicCoverSource(path);
    }
    if (track.coverMini !== '') {
      return track.coverMini;
    }
    return '';
  }

  @Builder
  tileCell(slot: number) {
    if (slot < this.trackKeys.length) {
      Stack() {
        Column()
          .width('100%').height('100%')
          .linearGradient(musicKeyGradient(this.trackKeys[slot]));
        if (this.tileCoverSource(slot) !== '') {
          Image(this.tileCoverSource(slot))
            .draggable(false)
            .width('100%').height('100%')
            .objectFit(ImageFit.Cover);
        }
      }
      .layoutWeight(1).height('100%')
      .clip(true);
    } else {
      Column()
        .layoutWeight(1).height('100%')
        .backgroundColor(musicEmptyTileFill());
    }
  }

  @Builder
  gridBody() {
    Column({ space: this.gap }) {
      Row({ space: this.gap }) {
        this.tileCell(0);
        this.tileCell(1);
      }
      .width('100%').layoutWeight(1);
      Row({ space: this.gap }) {
        this.tileCell(2);
        this.tileCell(3);
      }
      .width('100%').layoutWeight(1);
    }
    .width('100%').height('100%');
  }

  build() {
    if (this.mosaicSize > 0) {
      Stack() {
        this.gridBody();
      }
      .width(this.mosaicSize).height(this.mosaicSize)
      .borderRadius(this.cornerRadius)
      .clip(true)
      .backgroundColor(musicPageBg(this.appDark))
      .border({ width: 0.5, color: musicDividerColor() });
    } else {
      Stack() {
        this.gridBody();
      }
      .width('100%').aspectRatio(1)
      .borderRadius(this.cornerRadius)
      .clip(true)
      .backgroundColor(musicPageBg(this.appDark))
      .border({ width: 0.5, color: musicDividerColor() });
    }
  }
}
