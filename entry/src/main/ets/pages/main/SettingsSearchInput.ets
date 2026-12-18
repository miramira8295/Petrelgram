import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY } from '../../util/theme';

/**
 * Compact V8-style pill search input for Settings top bar.
 */
@Component
export struct SettingsSearchInput {
  @Prop query: string = '';
  @Prop placeholder: ResourceStr = '';
  @Prop searchHeight: number = 40;
  @Prop compact: boolean = false;
  onQueryChange: (value: string) => void = () => {};
  onSubmitQuery: () => void = () => {};
  onClearQuery: () => void = () => {};
  @State private focused: boolean = false;
  @State private inputWidthVp: number = 0;

  private searchRadius(): number {
    return this.searchHeight / 2;
  }

  private isCompact(): boolean {
    return this.compact || (this.inputWidthVp > 0 && this.inputWidthVp < 180);
  }

  build() {
    Row({ space: this.isCompact() ? 2 : 8 }) {
      if (!this.isCompact()) {
        SymbolGlyph($r('sys.symbol.magnifyingglass'))
          .fontSize(16)
          .fontColor([this.focused ? COLOR_PRIMARY : $r('app.color.home_preview_text')]);
      }

      TextInput({
        text: this.query,
        placeholder: this.placeholder
      })
        .id('settings_search_input')
        .layoutWeight(1)
        .height('100%')
        .fontSize(15)
        .fontColor(COLOR_TEXT_PRIMARY)
        .placeholderColor($r('app.color.home_preview_text'))
        .placeholderFont({ size: 15 })
        .backgroundColor(Color.Transparent)
        .padding({ left: 0, right: 0, top: 0, bottom: 0 })
        .enterKeyType(EnterKeyType.Search)
        .onFocus(() => {
          this.focused = true;
        })
        .onBlur(() => {
          this.focused = false;
        })
        .onChange((value: string) => {
          this.onQueryChange(value);
        })
        .onSubmit(() => {
          this.onSubmitQuery();
        })

      if (this.query.length > 0) {
        Row() {
          SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
            .fontSize(17)
            .fontColor([$r('app.color.home_preview_text')]);
        }
        .id('settings_search_clear')
        .width(32)
        .height(32)
        .borderRadius(16)
        .justifyContent(FlexAlign.Center)
        .accessibilityText($r('app.string.settings_search_clear'))
        .transition(
          TransitionEffect.OPACITY
            .combine(TransitionEffect.scale({ x: 0.85, y: 0.85 }))
            .animation({
              duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 160),
              curve: Curve.EaseOut
            })
        )
        .onClick((): void => {
          this.onClearQuery();
        })
      }
    }
    .width('100%')
    .height(this.searchHeight)
    .padding({ left: this.isCompact() ? 10 : 14, right: this.isCompact() ? 4 : 6 })
    .onAreaChange((_old: Area, area: Area): void => {
      const w: number = Number(area.width);
      if (w > 0 && Math.abs(w - this.inputWidthVp) > 0.5) {
        this.inputWidthVp = w;
      }
    })
    .borderRadius(this.searchRadius())
    .backgroundColor($r('app.color.home_search_fill'))
    .border({
      width: this.focused ? 1.2 : 0.8,
      color: this.focused ? COLOR_PRIMARY : $r('app.color.home_search_border')
    })
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
      curve: Curve.EaseOut
    })
  }
}
