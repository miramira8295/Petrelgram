import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { SystemGlassSurface } from '../chat/SystemGlassSurface';
import { musicDividerColor, musicSoftFill } from '../../util/musicCenterStyle';
import { COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';

// 音乐中心底部弹层外壳 V8：顶部把手（支持下滑关闭）+ 标题/副标题 + 右上角圆形关闭键，
// 保持页面内 Stack 浮层架构（避免 bindSheet 在平板分栏转屏下的限制）。

export const MUSIC_SHEET_RADIUS: number = 32;

@Component
export struct MusicSheetShell {
  @Prop title: ResourceStr;
  @Prop subTitle: string;
  @Prop bottomInset: number;
  @Prop showHeaderDivider: boolean = false;
  @State private dragY: number = 0;
  onClose: () => void = (): void => {};
  @BuilderParam content: () => void;

  build() {
    Stack() {
      SystemGlassSurface({ radius: MUSIC_SHEET_RADIUS }) {
        Column() {
          // 手柄 + 标题区：绑定下滑关闭手势。
          Column() {
            Column()
              .width(36).height(5).borderRadius(3)
              .backgroundColor($r('app.color.badge_bg'))
              .opacity(0.45)
              .margin({ top: 9 });
            Row({ space: 8 }) {
              Column({ space: 2 }) {
                Text(this.title)
                  .fontSize(20).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%');
                if (this.subTitle !== '') {
                  Text(this.subTitle)
                    .fontSize(13.5).fontColor(COLOR_TEXT_SECONDARY)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%');
                }
              }
              .layoutWeight(1).alignItems(HorizontalAlign.Start);

              Row() {
                Row() {
                  SymbolGlyph($r('sys.symbol.xmark'))
                    .fontSize(14).fontColor([COLOR_TEXT_PRIMARY]);
                }
                .width(32).height(32).borderRadius(16)
                .backgroundColor(musicSoftFill())
                .justifyContent(FlexAlign.Center)
                .alignItems(VerticalAlign.Center);
              }
              .width(44).height(44)
              .justifyContent(FlexAlign.Center)
              .alignItems(VerticalAlign.Center)
              .onClick((): void => { this.onClose(); });
            }
            .width('100%')
            .padding({ left: 22, right: 12, top: 8, bottom: 12 })
            .alignItems(VerticalAlign.Center);
          }
          .width('100%')
          .gesture(
            PanGesture({ direction: PanDirection.Down })
              .onActionUpdate((event: GestureEvent): void => {
                this.dragY = Math.max(0, event.offsetY);
              })
              .onActionEnd((event: GestureEvent): void => {
                if (this.dragY > 80 || event.velocityY > 600) {
                  this.dragY = 0;
                  this.onClose();
                } else {
                  this.getUIContext().animateTo({
                    duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
                    curve: Curve.FastOutSlowIn
                  }, (): void => {
                    this.dragY = 0;
                  });
                }
              })
          );

          if (this.showHeaderDivider) {
            Column().width('100%').height(0.5).backgroundColor(musicDividerColor());
          }
          this.content();
        }
        .width('100%')
        .padding({ bottom: this.bottomInset + 14 });
      }
    }
    .width('100%')
    .constraintSize({ maxHeight: '83%' })
    .borderRadius({ topLeft: MUSIC_SHEET_RADIUS, topRight: MUSIC_SHEET_RADIUS })
    .clip(true)
    .translate({ y: this.dragY });
  }
}
