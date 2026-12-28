import { ProfileContentItem } from '../../store/ChatProfileStore';
import { COLOR_ICON_SECONDARY } from '../../util/theme';

// 共享媒体网格的一行（群资料页、个人资料页共用）。原来整张网格是 Flex 折行 + ForEach，
// 每一格提前建好；现在 List 的一项是一行，走 LazyForEach，这个组件在滚动时进出复用池。
//
// 回调只收 messageId：它跟着复用节点走，不能攥着建它时的那一行数据。
@Reusable
@Component
export struct ProfileMediaRow {
  @Prop items: ProfileContentItem[] = [];
  // 每行格数（默认 3，阔屏/展开态由页面按实测行宽提升至 4~6 列）。
  @Prop columns: number = 3;
  // 格子边长由页面按量到的内容宽算（util/mediaGrid），每行都一样。
  @Prop cellSize: number = 92;
  // 两个页面的按压透明度原来就不一样（0.58 / 0.62），各自传。
  @Prop pressedOpacity: number = 0.6;
  onOpen: (messageId: number) => void = (_messageId: number): void => {};

  private trailingSpacers(): number[] {
    const count: number = Math.max(1, Math.floor(this.columns));
    const missing: number = Math.max(0, count - this.items.length);
    const slots: number[] = [];
    for (let i: number = 0; i < missing; i++) {
      slots.push(i);
    }
    return slots;
  }

  @Styles
  cellNormalStyle() {
    .opacity(1)
  }

  @Styles
  cellPressedStyle() {
    .opacity(this.pressedOpacity)
  }

  build() {
    Row({ space: 4 }) {
      ForEach(this.items, (item: ProfileContentItem) => {
        Stack({ alignContent: Alignment.BottomStart }) {
          if (item.thumbPath !== '') {
            Image(`file://${item.thumbPath}`).draggable(false).width('100%').height('100%')
              .objectFit(ImageFit.Cover);
          } else {
            Column() {
              SymbolGlyph($r(item.isVideo ? 'sys.symbol.video_fill' : 'sys.symbol.photo_fill'))
                .fontSize(26).fontColor([COLOR_ICON_SECONDARY]);
            }
            .width('100%').height('100%').justifyContent(FlexAlign.Center)
            .backgroundColor($r('app.color.home_search_fill'));
          }
          if (item.contentType === 'messageAnimation') {
            Text('GIF')
              .fontSize(10.5).fontWeight(FontWeight.Medium).fontColor(Color.White)
              .padding({ left: 5, right: 5, top: 2, bottom: 2 })
              .margin({ left: 7, bottom: 7 })
              .backgroundColor('#840B1218').borderRadius(6);
          } else if (item.isVideo) {
            Row({ space: 3 }) {
              SymbolGlyph($r('sys.symbol.play_fill')).fontSize(10).fontColor([Color.White]);
              if (item.duration !== '') {
                Text(item.duration).fontSize(11).fontColor(Color.White);
              }
              if (item.cached) {
                SymbolGlyph($r('sys.symbol.checkmark_circle')).fontSize(10).fontColor([Color.White]);
              }
            }
            .padding({ left: 5, right: 5, top: 2, bottom: 2 })
            .margin({ left: 7, bottom: 7 })
            .backgroundColor('#840B1218').borderRadius(6);
          }
        }
        .layoutWeight(1)
        .aspectRatio(1)
        .borderRadius(9)
        .clip(true)
        .stateStyles({ normal: this.cellNormalStyle, pressed: this.cellPressedStyle })
        .onClick((): void => { this.onOpen(item.messageId); });
      }, (item: ProfileContentItem): string => `${item.messageId}_${item.thumbPath}_${item.cached}`);
      if (this.items.length < this.columns) {
        ForEach(this.trailingSpacers(), (slot: number) => {
          Blank().layoutWeight(1);
        }, (slot: number): string => `spacer_${slot}`);
      }
    }
    .width('100%')
    .padding({ left: 9, right: 9, bottom: 4 })
    .justifyContent(FlexAlign.Start);
  }
}
