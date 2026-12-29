import { MusicCollection } from '../../util/musicCollectionModel';
import { musicDurationLabel, MusicTrack, trackKeyOf } from '../../util/musicTrackModel';
import { musicDividerColor } from '../../util/musicCenterStyle';
import { SystemGlassSurface } from '../chat/SystemGlassSurface';
import { MUSIC_ROW_REMOVE, MusicTrackRow, musicRowKey } from './MusicTrackRow';
import { AdaptiveConfirmPopover } from '../common/AdaptiveConfirmPopover';
import { COLOR_ON_PRIMARY, COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';
import { str } from '../../util/strings';
import { MusicCollectionMosaic } from './MusicCollectionMosaic';

// 合集详情 V8：2×2 封面 + 合集名/统计 + 双等宽胶囊（播放全部 / 随机起播）
// + 不可用歌曲提示 + 扁平发丝线曲目列表 + 底部居中红色删除文字按钮。
const COVER_SIZE: number = 108;

@Component
export struct MusicCollectionDetailView {
  @Prop collection: MusicCollection;
  @Prop tracks: MusicTrack[];
  @Prop playingKey: string;
  @Prop playing: boolean;
  @Prop loading: boolean;
  onPlayAll: () => void = (): void => {};
  onShuffle: () => void = (): void => {};
  onPlay: (index: number) => void = (): void => {};
  onRemove: (trackKey: string) => void = (): void => {};
  onDelete: () => void = (): void => {};

  private totalSeconds(): number {
    let total: number = 0;
    this.tracks.forEach((track: MusicTrack): void => { total += track.durationSec; });
    return total;
  }

  private summaryLabel(): string {
    const count: number = this.collection.trackKeys.length;
    if (this.tracks.length < count) {
      return str('mc_track_count', count);
    }
    return `${str('mc_track_count', count)} · ${musicDurationLabel(this.totalSeconds())}`;
  }

  private empty(): boolean {
    return this.collection.trackKeys.length === 0;
  }

  private unavailableCount(): number {
    if (this.loading || this.collection.trackKeys.length === 0) {
      return 0;
    }
    return Math.max(0, this.collection.trackKeys.length - this.tracks.length);
  }

  private hasPlayable(): boolean {
    return this.tracks.length > 0;
  }

  build() {
    Column() {
      // 头部：2×2 封面 + 合集信息
      Row({ space: 18 }) {
        MusicCollectionMosaic({
          trackKeys: this.collection.trackKeys,
          cornerRadius: 16,
          gap: 1.5,
          mosaicSize: COVER_SIZE
        });
        Column({ space: 4 }) {
          Text($r('app.string.mc_my_collections'))
            .fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
          Text(this.collection.name)
            .fontSize(23).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%');
          Text(this.summaryLabel())
            .fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Start);
      }
      .width('100%').alignItems(VerticalAlign.Center);

      // 双等宽操作按钮
      Row({ space: 12 }) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.play_fill')).fontSize(16).fontColor([COLOR_ON_PRIMARY]);
          Text($r('app.string.mc_play_all'))
            .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_ON_PRIMARY);
        }
        .layoutWeight(1).height(45).borderRadius(23)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .backgroundColor(COLOR_PRIMARY)
        .opacity(this.hasPlayable() ? 1 : 0.38)
        .enabled(this.hasPlayable())
        .onClick((): void => { this.onPlayAll(); });

        Stack() {
          SystemGlassSurface({ radius: 23, fill: true, surface: 'control' }) {
            Row({ space: 6 }) {
              SymbolGlyph($r('sys.symbol.shuffle')).fontSize(16).fontColor([COLOR_TEXT_PRIMARY]);
              Text($r('app.string.mc_shuffle'))
                .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
            }
            .width('100%').height('100%')
            .justifyContent(FlexAlign.Center)
            .alignItems(VerticalAlign.Center);
          }
        }
        .layoutWeight(1).height(45).borderRadius(23)
        .opacity(this.hasPlayable() ? 1 : 0.38)
        .enabled(this.hasPlayable())
        .onClick((): void => { this.onShuffle(); });
      }
      .width('100%').margin({ top: 20 });

      // 部分曲目不可用提示（方案 2A）
      if (this.unavailableCount() > 0) {
        Text(str('mc_detail_unavailable', this.unavailableCount()))
          .fontSize(13).fontColor(COLOR_TEXT_SECONDARY)
          .lineHeight(19)
          .width('100%').margin({ top: 14 });
      }

      // 曲目分组头
      Row({ space: 10 }) {
        Text($r('app.string.mc_detail_tracks'))
          .fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY);
        Column().layoutWeight(1).height(0.5).backgroundColor(musicDividerColor());
      }
      .width('100%').margin({ top: 20, bottom: 4 })
      .alignItems(VerticalAlign.Center);

      // 扁平曲目列表（无外层玻璃卡壳）
      if (this.empty()) {
        Text($r('app.string.mc_collection_empty'))
          .fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center)
          .padding({ top: 28, bottom: 28 }).width('100%');
      } else if (this.loading && this.tracks.length === 0) {
        Row() {
          LoadingProgress().width(22).height(22).color(COLOR_TEXT_SECONDARY);
        }
        .width('100%').padding({ top: 28, bottom: 28 }).justifyContent(FlexAlign.Center);
      } else {
        Column() {
          ForEach(this.tracks, (track: MusicTrack, index: number): void => {
            MusicTrackRow({
              track: track,
              index: -1,
              active: trackKeyOf(track) === this.playingKey,
              playing: this.playing,
              trailing: MUSIC_ROW_REMOVE,
              showDivider: index > 0,
              onTap: (): void => { this.onPlay(index); },
              onRemove: (): void => { this.onRemove(trackKeyOf(track)); }
            });
          }, musicRowKey);
        }
        .width('100%');
      }

      // 底部居中红色删除文字按钮：大屏（md/lg/xl）自动使用跟手 PopoverDialog，窄屏走居中确认弹框。
      AdaptiveConfirmPopover({
        title: $r('app.string.mc_delete_collection'),
        message: this.collection.name,
        cancelText: $r('app.string.cancel'),
        confirmText: $r('app.string.delete'),
        destructive: true,
        onConfirm: (): void => { this.onDelete(); },
        trigger: (): void => {
          this.deleteTriggerButton();
        }
      })
      .margin({ top: 20 });
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center);
  }

  @Builder
  private deleteTriggerButton(): void {
    Row({ space: 6 }) {
      SymbolGlyph($r('sys.symbol.trash')).fontSize(16).fontColor([$r('app.color.dc_err')]);
      Text($r('app.string.mc_delete_collection'))
        .fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.dc_err'));
    }
    .height(45)
    .padding({ left: 16, right: 16 })
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center);
  }
}
