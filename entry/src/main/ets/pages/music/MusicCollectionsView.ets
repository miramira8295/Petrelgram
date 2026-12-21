import { MusicCollection, MusicLibrarySummary, musicCollectionsSummary } from '../../util/musicCollectionModel';
import { musicSoftFill } from '../../util/musicCenterStyle';
import { COLOR_ON_PRIMARY, COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';
import { str } from '../../util/strings';
import { MusicCollectionMosaic } from './MusicCollectionMosaic';

// 单张合集卡片（独立 @Component + @Prop，避免带参 @Builder 捕获旧状态）。
@Component
struct MusicCollectionGridCard {
  @Prop collection: MusicCollection;
  onSelect: () => void = (): void => {};

  build() {
    Column() {
      MusicCollectionMosaic({
        trackKeys: this.collection.trackKeys,
        cornerRadius: 17,
        gap: 1.5
      });
      Text(this.collection.name)
        .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: 10 });
      Text(str('mc_track_count', this.collection.trackKeys.length))
        .fontSize(13).fontColor(COLOR_TEXT_SECONDARY)
        .width('100%')
        .margin({ top: 2 });
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
    .onClick((): void => { this.onSelect(); });
  }
}

// 「我的」页签 V8：2 列海报网格、无外层玻璃卡壳、无角落光晕、无虚线创建卡（入口移至页签行）。
@Component
export struct MusicCollectionsView {
  @Prop collections: MusicCollection[];
  onSelect: (collectionId: string) => void = (): void => {};
  onCreate: () => void = (): void => {};

  private rows(): MusicCollection[][] {
    const out: MusicCollection[][] = [];
    for (let i = 0; i < this.collections.length; i += 2) {
      out.push(this.collections.slice(i, i + 2));
    }
    return out;
  }

  private summaryLabel(): string {
    const summary: MusicLibrarySummary = musicCollectionsSummary(this.collections);
    return str('mc_collections_summary', summary.collections, summary.tracks);
  }

  build() {
    Column() {
      if (this.collections.length === 0) {
        Column({ space: 12 }) {
          Row() {
            SymbolGlyph($r('sys.symbol.music_note_list'))
              .fontSize(30).fontColor([$r('app.color.icon_secondary')]);
          }
          .width(72).height(72).borderRadius(22)
          .backgroundColor(musicSoftFill())
          .justifyContent(FlexAlign.Center);

          Text($r('app.string.mc_empty_collections_title'))
            .fontSize(19).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
            .margin({ top: 4 });
          Text($r('app.string.mc_empty_collections_desc'))
            .fontSize(14).fontColor(COLOR_TEXT_SECONDARY)
            .textAlign(TextAlign.Center)
            .lineHeight(22)
            .constraintSize({ maxWidth: 256 });

          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.plus'))
              .fontSize(16).fontColor([COLOR_ON_PRIMARY]);
            Text($r('app.string.mc_new_collection'))
              .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_ON_PRIMARY);
          }
          .height(46).borderRadius(23)
          .padding({ left: 22, right: 22 })
          .margin({ top: 8 })
          .backgroundColor(COLOR_PRIMARY)
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .onClick((): void => { this.onCreate(); });
        }
        .width('100%')
        .padding({ top: 64, bottom: 40 })
        .alignItems(HorizontalAlign.Center);
      } else {
        Text(this.summaryLabel())
          .fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY)
          .width('100%')
          .margin({ top: 4, bottom: 16 });

        Column({ space: 21 }) {
          ForEach(this.rows(), (row: MusicCollection[], index: number): void => {
            Row({ space: 17 }) {
              ForEach(row, (collection: MusicCollection): void => {
                MusicCollectionGridCard({
                  collection: collection,
                  onSelect: (): void => { this.onSelect(collection.id); }
                });
              }, (collection: MusicCollection): string => collection.id);
              if (row.length === 1) {
                Column().layoutWeight(1);
              }
            }
            .width('100%').alignItems(VerticalAlign.Top);
          }, (row: MusicCollection[], index: number): string =>
            `row-${index}-${row.map((c: MusicCollection): string => `${c.id}_${c.trackKeys.length}`).join('|')}`);
        }
        .width('100%');
      }
    }
    .width('100%');
  }
}
