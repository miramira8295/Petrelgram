import { MusicCollection, collectionContains } from '../../util/musicCollectionModel';
import { musicDurationLabel, MusicTrack, trackKeyOf } from '../../util/musicTrackModel';
import { musicDividerColor, musicSoftFill } from '../../util/musicCenterStyle';
import { SystemGlassSurface } from '../chat/SystemGlassSurface';
import { MUSIC_ROW_PLAIN, MusicTrackRow, musicRowKey } from './MusicTrackRow';
import { MusicSheetShell } from './MusicSheetShell';
import { COLOR_ON_PRIMARY, COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';
import { str } from '../../util/strings';
import { MusicCollectionMosaic } from './MusicCollectionMosaic';

// 音乐中心 V8 弹层与居中弹窗：播放列表、添加到合集、新建合集、删除确认。
// 全部保持 V1 @Component + @Prop（无 @Link），兼容 @ComponentV2 宿主 AudioFavoriteFlow。

const LIST_MAX_HEIGHT: number = 440;

@Component
export struct MusicPlaylistSheet {
  @Prop tracks: MusicTrack[];
  @Prop playingKey: string;
  @Prop playing: boolean;
  @Prop bottomInset: number;
  onPlay: (index: number) => void = (): void => {};
  onClose: () => void = (): void => {};

  private summaryLabel(): string {
    let total: number = 0;
    this.tracks.forEach((track: MusicTrack): void => { total += track.durationSec; });
    return `${str('mc_playlist_source')} · ${str('mc_track_count', this.tracks.length)} · ${musicDurationLabel(total)}`;
  }

  build() {
    MusicSheetShell({
      title: $r('app.string.mc_playlist'),
      subTitle: this.summaryLabel(),
      bottomInset: this.bottomInset,
      showHeaderDivider: true,
      onClose: (): void => { this.onClose(); }
    }) {
      List() {
        ForEach(this.tracks, (track: MusicTrack, index: number): void => {
          ListItem() {
            MusicTrackRow({
              track: track,
              index: index,
              active: trackKeyOf(track) === this.playingKey,
              playing: this.playing,
              trailing: MUSIC_ROW_PLAIN,
              showDivider: index > 0,
              onTap: (): void => { this.onPlay(index); }
            });
          }
        }, musicRowKey);
      }
      .width('100%').constraintSize({ maxHeight: LIST_MAX_HEIGHT })
      .padding({ left: 22, right: 22 })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring);
    }
  }
}

@Component
struct MusicAddToRow {
  @Prop collection: MusicCollection;
  @Prop checked: boolean;
  @Prop showDivider: boolean = false;
  onTap: () => void = (): void => {};

  build() {
    Column() {
      if (this.showDivider) {
        Row() {
          Column().width('100%').height(0.5).backgroundColor(musicDividerColor());
        }
        .width('100%').padding({ left: 56 });
      }
      Row({ space: 12 }) {
        MusicCollectionMosaic({
          trackKeys: this.collection.trackKeys,
          cornerRadius: 11,
          gap: 1,
          mosaicSize: 44
        });
        Column({ space: 2 }) {
          Text(this.collection.name)
            .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%');
          Text(str('mc_track_count', this.collection.trackKeys.length))
            .fontSize(13).fontColor(COLOR_TEXT_SECONDARY).width('100%');
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Start);

        Row() {
          if (this.checked) {
            SymbolGlyph($r('sys.symbol.checkmark')).fontSize(12).fontColor([COLOR_ON_PRIMARY]);
          }
        }
        .width(23).height(23).borderRadius(12)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .backgroundColor(this.checked ? COLOR_PRIMARY : Color.Transparent)
        .border({
          width: this.checked ? 0 : 1.35,
          color: $r('app.color.badge_bg')
        });
      }
      .width('100%').height(68)
      .alignItems(VerticalAlign.Center)
      .onClick((): void => { this.onTap(); });
    }
    .width('100%');
  }
}

@Component
export struct MusicAddToSheet {
  @Prop collections: MusicCollection[];
  @Prop trackKey: string;
  @Prop trackTitle: string;
  @Prop trackArtist: string;
  @Prop bottomInset: number;
  onToggle: (collectionId: string) => void = (): void => {};
  onCreate: () => void = (): void => {};
  onClose: () => void = (): void => {};

  private subTitle(): string {
    const artist: string = this.trackArtist !== '' ? this.trackArtist : str('mc_unknown_artist');
    return `${this.trackTitle} · ${artist}`;
  }

  build() {
    MusicSheetShell({
      title: $r('app.string.mc_add_to_collection'),
      subTitle: this.subTitle(),
      bottomInset: this.bottomInset,
      onClose: (): void => { this.onClose(); }
    }) {
      Scroll() {
        Column() {
          // 顶部全宽「新建合集」按钮
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.plus')).fontSize(16).fontColor([COLOR_PRIMARY]);
            Text($r('app.string.mc_new_collection'))
              .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY);
          }
          .width('100%').height(46).borderRadius(23)
          .margin({ top: 4, bottom: 8 })
          .backgroundColor(musicSoftFill())
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .onClick((): void => { this.onCreate(); });

          ForEach(this.collections, (collection: MusicCollection, index: number): void => {
            MusicAddToRow({
              collection: collection,
              checked: collectionContains(collection, this.trackKey),
              showDivider: index > 0,
              onTap: (): void => { this.onToggle(collection.id); }
            });
          }, (collection: MusicCollection): string =>
            `${collection.id}_${collection.trackKeys.length}_${collectionContains(collection, this.trackKey) ? 1 : 0}`);

          Text($r('app.string.mc_add_to_hint'))
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
            .lineHeight(18)
            .width('100%')
            .margin({ top: 10, bottom: 4 });
        }
        .width('100%').padding({ left: 22, right: 22 });
      }
      .width('100%').constraintSize({ maxHeight: LIST_MAX_HEIGHT })
      .scrollBar(BarState.Off)
      .align(Alignment.Top);
    }
  }
}

@Component
export struct MusicCreateDialog {
  @Prop fromAddTo: boolean;
  @Prop trackTitle: string;
  @Prop name: string;
  @Prop existingNames: string[] = [];
  onNameChange: (name: string) => void = (): void => {};
  onCancel: () => void = (): void => {};
  onConfirm: () => void = (): void => {};

  private hint(): string {
    return this.fromAddTo ? str('mc_create_hint_add', this.trackTitle) : str('mc_create_hint');
  }

  private isDuplicate(): boolean {
    const trimmed: string = this.name.trim();
    return trimmed !== '' && this.existingNames.indexOf(trimmed) >= 0;
  }

  private canSubmit(): boolean {
    return this.name.trim() !== '' && !this.isDuplicate();
  }

  build() {
    Stack() {
      SystemGlassSurface({ radius: 27, fill: true }) {
        Column() {
          Text($r('app.string.mc_new_collection'))
            .fontSize(20).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
            .width('100%');
          Text(this.hint())
            .fontSize(14).fontColor(COLOR_TEXT_SECONDARY)
            .lineHeight(21).width('100%')
            .margin({ top: 8 });
          TextInput({ text: this.name, placeholder: $r('app.string.mc_collection_name') })
            .width('100%').height(46).margin({ top: 14 })
            .borderRadius(14)
            .backgroundColor(musicSoftFill())
            .fontSize(16).fontColor(COLOR_TEXT_PRIMARY)
            .maxLength(40)
            .enterKeyType(EnterKeyType.Done)
            .onChange((value: string): void => { this.onNameChange(value); })
            .onSubmit((): void => {
              if (this.canSubmit()) {
                this.onConfirm();
              }
            });
          Row() {
            Text(this.isDuplicate() ? $r('app.string.mc_create_duplicate') : '')
              .fontSize(12).fontColor($r('app.color.dc_err'))
              .layoutWeight(1)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
            Text(`${this.name.length} / 40`)
              .fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
          }
          .width('100%')
          .margin({ top: 6, bottom: 14 });

          Row({ space: 10 }) {
            Text($r('app.string.cancel'))
              .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
              .textAlign(TextAlign.Center)
              .layoutWeight(1).height(46).borderRadius(23)
              .backgroundColor(musicSoftFill())
              .onClick((): void => { this.onCancel(); });
            Text($r('app.string.mc_create'))
              .fontSize(15).fontWeight(FontWeight.Bold).fontColor(COLOR_ON_PRIMARY)
              .textAlign(TextAlign.Center)
              .layoutWeight(1).height(46).borderRadius(23)
              .backgroundColor(COLOR_PRIMARY)
              .opacity(this.canSubmit() ? 1 : 0.4)
              .enabled(this.canSubmit())
              .onClick((): void => { this.onConfirm(); });
          }
          .width('100%');
        }
        .width('100%').padding({ left: 22, right: 22, top: 22, bottom: 20 })
        .alignItems(HorizontalAlign.Start);
      }
    }
    .width('100%')
    .borderRadius(27);
  }
}

// 删除合集二次确认弹窗（方案 2A）
@Component
export struct MusicDeleteConfirmDialog {
  @Prop collectionName: string;
  onCancel: () => void = (): void => {};
  onConfirm: () => void = (): void => {};

  build() {
    Stack() {
      SystemGlassSurface({ radius: 27, fill: true }) {
        Column() {
          Text(str('mc_delete_confirm_title', this.collectionName))
            .fontSize(20).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
            .width('100%');
          Text($r('app.string.mc_delete_confirm_desc'))
            .fontSize(14).fontColor(COLOR_TEXT_SECONDARY)
            .lineHeight(22).width('100%')
            .margin({ top: 8, bottom: 18 });
          Row({ space: 10 }) {
            Text($r('app.string.cancel'))
              .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
              .textAlign(TextAlign.Center)
              .layoutWeight(1).height(46).borderRadius(23)
              .backgroundColor(musicSoftFill())
              .onClick((): void => { this.onCancel(); });
            Text($r('app.string.delete'))
              .fontSize(15).fontWeight(FontWeight.Bold).fontColor(Color.White)
              .textAlign(TextAlign.Center)
              .layoutWeight(1).height(46).borderRadius(23)
              .backgroundColor('#BD353A')
              .onClick((): void => { this.onConfirm(); });
          }
          .width('100%');
        }
        .width('100%').padding({ left: 22, right: 22, top: 22, bottom: 20 })
        .alignItems(HorizontalAlign.Start);
      }
    }
    .width('100%')
    .borderRadius(27);
  }
}
