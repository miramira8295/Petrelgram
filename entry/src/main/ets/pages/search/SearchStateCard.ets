import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY } from '../../util/theme';

/**
 * Reactive state card for GlobalSearchPage empty, loading-prompt, error, and
 * quota-gated public post views. Using @Prop avoids ArkUI V1 @Builder value-capture
 * keeping stale title/button/footnote values across same-branch state updates.
 */
@Component
export struct SearchStateCard {
  @Prop symbol: Resource = $r('sys.symbol.magnifyingglass');
  @Prop title: ResourceStr = '';
  @Prop detail: ResourceStr = '';
  @Prop primaryLabel: ResourceStr = '';
  @Prop hasPrimaryIcon: boolean = false;
  @Prop primaryIcon: Resource = $r('sys.symbol.magnifyingglass');
  @Prop primaryChevron: boolean = false;
  @Prop footnote: ResourceStr = '';
  @Prop isError: boolean = false;
  @Prop bottomPaddingVp: number = 32;
  @Prop fillParent: boolean = true;
  onPrimary: () => void = (): void => {};

  @Builder
  private cardBody() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(74)
        .height(74)
        .borderRadius(26)
        .backgroundColor(this.isError ? '#18E64646' : $r('app.color.search_chip_bg'));
      SymbolGlyph(this.symbol)
        .fontSize(30)
        .fontColor([this.isError ? '#E64646' : COLOR_PRIMARY]);
    }
    .margin({ bottom: 4 });

    Text(this.title)
      .fontSize(19)
      .fontWeight(FontWeight.Bold)
      .fontColor(COLOR_TEXT_PRIMARY)
      .textAlign(TextAlign.Center);

    if (this.detail !== '') {
      Text(this.detail)
        .fontSize(14)
        .lineHeight(22)
        .fontColor($r('app.color.home_preview_text'))
        .textAlign(TextAlign.Center)
        .constraintSize({ maxWidth: 270 });
    }

    if (this.primaryLabel !== '') {
      Row({ space: 8 }) {
        if (this.hasPrimaryIcon) {
          SymbolGlyph(this.primaryIcon)
            .fontSize(17)
            .fontColor([$r('app.color.surface')]);
        }
        Text(this.primaryLabel)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.surface'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 210 });
        if (this.primaryChevron) {
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(14)
            .fontColor([$r('app.color.surface')]);
        }
      }
      .height(45)
      .padding({ left: 22, right: 22 })
      .borderRadius(22.5)
      .backgroundColor(COLOR_TEXT_PRIMARY)
      .margin({ top: 8 })
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .onClick((): void => { this.onPrimary(); });
    }

    if (this.footnote !== '') {
      Text(this.footnote)
        .fontSize(13)
        .lineHeight(19)
        .fontColor($r('app.color.home_meta_text'))
        .textAlign(TextAlign.Center)
        .margin({ top: 2 });
    }
  }

  build() {
    if (this.fillParent) {
      Column({ space: 10 }) {
        this.cardBody();
      }
      .width('100%')
      .height('100%')
      .padding({ left: 26, right: 26, top: 24, bottom: this.bottomPaddingVp })
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .backgroundColor(Color.Transparent)
      .transition(TransitionEffect.OPACITY
        .combine(TransitionEffect.scale({ x: 0.97, y: 0.97 }))
        .animation({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
          curve: Curve.EaseOut
        }));
    } else {
      Column({ space: 10 }) {
        this.cardBody();
      }
      .width('100%')
      .padding({ left: 26, right: 26, top: 32, bottom: this.bottomPaddingVp })
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .backgroundColor(Color.Transparent)
      .transition(TransitionEffect.OPACITY
        .combine(TransitionEffect.scale({ x: 0.97, y: 0.97 }))
        .animation({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
          curve: Curve.EaseOut
        }));
    }
  }
}
