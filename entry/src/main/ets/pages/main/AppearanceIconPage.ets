import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { EDGE_OVERLAY_VP } from '../../util/scrollEdgeBlur';
import { COLOR_SURFACE, COLOR_TEXT_SECONDARY } from '../../util/theme';
import { HdsSubDestination } from '../common/HdsSubDestination';
import { AppIconPicker } from './AppIconPicker';
import { AP_CARD_RADIUS } from './AppearanceShared';

@Builder
export function AppearanceIconPageBuilder(): void {
  AppearanceIconPage();
}

@Component
export struct AppearanceIconPage {
  private scroller: Scroller = new Scroller();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;

  build() {
    HdsSubDestination({
      title: this.langEpoch >= 0 ? $r('app.string.app_icon_title') : '',
      scroller: this.scroller
    }) {
      Scroll(this.scroller) {
        Column({ space: 12 }) {
          Column() {
            AppIconPicker();
          }
          .width('100%')
          .backgroundColor(COLOR_SURFACE)
          .borderRadius(AP_CARD_RADIUS)
          .padding({ top: 4, bottom: 4 });

          Text($r('app.string.ap_icon_clear_hint'))
            .fontSize(12.5)
            .fontColor(COLOR_TEXT_SECONDARY)
            .width('100%')
            .padding({ left: 16, right: 16 });
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: Math.max(EDGE_OVERLAY_VP, this.topSafe + 56), bottom: this.bottomSafe + 28 });
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .clip(false)
      .edgeEffect(EdgeEffect.Spring);
    }
  }
}
