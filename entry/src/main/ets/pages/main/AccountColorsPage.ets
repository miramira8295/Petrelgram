import { APPEARANCE_EPOCH } from '../../util/appearance';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { EDGE_OVERLAY_VP } from '../../util/scrollEdgeBlur';
import { navigateToSetting } from '../../util/settingsNav';
import { COLOR_PRIMARY, COLOR_SURFACE } from '../../util/theme';
import { HdsSubDestination } from '../common/HdsSubDestination';
import { AccountColorsCard } from './AppearanceCards';
import { AP_CARD_RADIUS, AppearanceNavRow, AppearanceSectionHeader } from './AppearanceShared';

@Builder
export function AccountColorsPageBuilder(): void {
  AccountColorsPage();
}

@Component
export struct AccountColorsPage {
  private scroller: Scroller = new Scroller();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  build() {
    HdsSubDestination({
      title: this.langEpoch >= 0 ? $r('app.string.ap_account_colors_title') : '',
      scroller: this.scroller
    }) {
      Scroll(this.scroller) {
        Column({ space: 0 }) {
          AccountColorsCard();

          AppearanceSectionHeader({ title: $r('app.string.appearance_accent') });
          Column() {
            AppearanceNavRow({
              title: $r('app.string.ap_account_colors_local_link'),
              subtitle: $r('app.string.ap_account_colors_local_link_sub'),
              iconSymbol: $r('sys.symbol.paintpalette'),
              iconTint: this.accent(),
              onTap: (): void => { navigateToSetting('AppearanceAccentPage', undefined, 'content'); }
            });
          }
          .width('100%')
          .backgroundColor(COLOR_SURFACE)
          .borderRadius(AP_CARD_RADIUS);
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
