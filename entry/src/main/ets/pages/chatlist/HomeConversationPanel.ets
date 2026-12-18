import { KEY_APP_DARK } from '../../util/theme';
import { GLASS_OUTLINE_COLOR } from '../../util/bubbleTail';
import {
  KEY_SURFACE_GLASS_ON, SURFACE_GLASS_ON_DEFAULT, SURFACE_GLASS_EPOCH, surfaceGlassFill
} from '../../util/surfaceGlass';
import {
  KEY_SCREEN_CORNER_BL_VP, KEY_SCREEN_CORNER_BR_VP, KEY_SCREEN_CORNER_TL_VP,
  KEY_SCREEN_CORNER_TR_VP, ScreenCornerRadii, homePanelBorderRadii
} from '../../util/screenCornerRadius';

// The header and the lazy list share a stationary surface.
// Settings repaint only this shell. Scrolling never changes its fill or geometry.
@Component
export struct HomeConversationPanel {
  @StorageProp(KEY_SURFACE_GLASS_ON) private glassOn: boolean = SURFACE_GLASS_ON_DEFAULT;
  @StorageProp(SURFACE_GLASS_EPOCH) private glassEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private dark: boolean = false;
  @StorageProp(KEY_SCREEN_CORNER_TL_VP) private cornerTopLeftVp: number = 0;
  @StorageProp(KEY_SCREEN_CORNER_TR_VP) private cornerTopRightVp: number = 0;
  @StorageProp(KEY_SCREEN_CORNER_BL_VP) private cornerBottomLeftVp: number = 0;
  @StorageProp(KEY_SCREEN_CORNER_BR_VP) private cornerBottomRightVp: number = 0;
  @Prop topInset: number = 0;
  @Prop matchTopCorners: boolean = false;
  @Prop matchBottomCorners: boolean = false;
  @Prop fullBleed: boolean = false;
  @Prop edgeMarginVp: number = 0;
  @BuilderParam header: () => void;
  @BuilderParam content: () => void;

  private panelFill(_epoch: number, _dark: boolean): ResourceColor {
    return this.glassOn ? surfaceGlassFill($r('app.color.surface')) : $r('app.color.surface');
  }

  private panelRadii(): BorderRadiuses {
    if (this.fullBleed) {
      return { topLeft: 0, topRight: 0, bottomLeft: 0, bottomRight: 0 };
    }
    const radii: ScreenCornerRadii = homePanelBorderRadii(
      this.cornerTopLeftVp, this.cornerTopRightVp, this.cornerBottomLeftVp, this.cornerBottomRightVp,
      this.edgeMarginVp, this.matchTopCorners, this.matchBottomCorners
    );
    return {
      topLeft: radii.topLeft,
      topRight: radii.topRight,
      bottomLeft: radii.bottomLeft,
      bottomRight: radii.bottomRight
    };
  }

  build() {
    Column() {
      this.header();
      Stack({ alignContent: Alignment.TopStart }) {
        this.content();
      }
      .id('homeConversationViewport')
      .width('100%')
      .layoutWeight(1)
      .clip(true);
    }
    .id('homeConversationPanel')
    .width('100%')
    .height('100%')
    .padding({ top: this.topInset })
    .backgroundColor(this.panelFill(this.glassEpoch, this.dark))
    .border({ width: !this.fullBleed && this.glassOn ? 0.5 : 0, color: GLASS_OUTLINE_COLOR, radius: this.panelRadii() })
    .borderRadius(this.panelRadii())
    // Cached rows and spring overscroll cannot paint into the folder rail.
    .clip(true);
  }
}
