import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY } from '../../util/theme';

/**
 * Isolated V8 global search input capsule + cancel pill to prevent focus/press state
 * changes from triggering full-page GlobalSearchPage re-renders.
 */
@Component
export struct GlobalSearchBar {
  @Prop query: string = '';
  @Prop placeholder: ResourceStr = '';
  @Prop busy: boolean = false;
  @Prop closing: boolean = false;
  @Prop rightAvoidVp: number = 0;
  @Prop topAvoidVp: number = 0;
  @Prop headerVisible: boolean = false;
  onQueryChange: (value: string) => void = (_value: string): void => {};
  onSubmitSearch: () => void = (): void => {};
  onClearSearch: () => void = (): void => {};
  onCancel: () => void = (): void => {};
  onFocusChange: (focused: boolean) => void = (_focused: boolean): void => {};

  @State private focused: boolean = false;

  @Styles
  clearNormalStyle() {
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  clearPressedStyle() {
    .opacity(0.68)
    .scale({ x: 0.9, y: 0.9 })
  }

  @Styles
  cancelNormalStyle() {
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  cancelPressedStyle() {
    .opacity(0.72)
    .scale({ x: 0.95, y: 0.95 })
  }

  build() {
    Row({ space: 10 }) {
      Row({ space: 8 }) {
        Stack({ alignContent: Alignment.Center }) {
          if (this.busy) {
            LoadingProgress()
              .width(18)
              .height(18)
              .color(COLOR_PRIMARY)
              .transition(TransitionEffect.OPACITY
                .combine(TransitionEffect.scale({ x: 0.72, y: 0.72 }))
                .animation({
                  duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 150),
                  curve: Curve.EaseOut
                }));
          } else {
            SymbolGlyph($r('sys.symbol.magnifyingglass'))
              .fontSize(19)
              .fontColor([this.focused ? COLOR_PRIMARY : $r('app.color.home_preview_text')])
              .transition(TransitionEffect.OPACITY
                .combine(TransitionEffect.scale({ x: 0.84, y: 0.84 }))
                .animation({
                  duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 150),
                  curve: Curve.EaseOut
                }));
          }
        }
        .width(22)
        .height(22);

        TextInput({ text: this.query, placeholder: this.placeholder })
          .layoutWeight(1)
          .height(44)
          .fontSize(16)
          .fontColor(COLOR_TEXT_PRIMARY)
          .placeholderColor($r('app.color.home_preview_text'))
          .caretColor(COLOR_PRIMARY)
          .backgroundColor(Color.Transparent)
          .padding(0)
          .borderRadius(0)
          .enterKeyType(EnterKeyType.Search)
          .defaultFocus(true)
          .enabled(!this.closing)
          .onFocus((): void => {
            this.focused = true;
            this.onFocusChange(true);
          })
          .onBlur((): void => {
            this.focused = false;
            this.onFocusChange(false);
          })
          .onChange((value: string): void => { this.onQueryChange(value); })
          .onSubmit((): void => { this.onSubmitSearch(); });

        if (this.query !== '') {
          Row() {
            SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
              .fontSize(19)
              .fontColor([$r('app.color.home_meta_text')]);
          }
          .width(38)
          .height(38)
          .borderRadius(19)
          .justifyContent(FlexAlign.Center)
          .stateStyles({
            normal: this.clearNormalStyle,
            pressed: this.clearPressedStyle
          })
          .accessibilityText($r('app.string.clear_search'))
          .onClick((): void => { this.onClearSearch(); })
          .transition(TransitionEffect.OPACITY
            .combine(TransitionEffect.scale({ x: 0.72, y: 0.72 }))
            .animation({
              duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 150),
              curve: Curve.EaseOut
            }));
        }
      }
      .layoutWeight(1)
      .height(48)
      .padding({ left: 15, right: 6 })
      .backgroundColor($r('app.color.home_search_fill'))
      .borderRadius(24)
      .border({
        width: this.focused ? 1.2 : 0.8,
        color: this.focused ? COLOR_PRIMARY : $r('app.color.home_search_border')
      })
      .alignItems(VerticalAlign.Center)
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
        curve: Curve.FastOutSlowIn
      });

      Row() {
        Text(this.closing ? $r('app.string.gs_closing') : $r('app.string.cancel'))
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.closing ? $r('app.color.home_meta_text') : COLOR_TEXT_PRIMARY)
          .maxLines(1);
      }
      .constraintSize({ minWidth: 61 })
      .height(44)
      .padding({ left: 14, right: 14 })
      .borderRadius(22)
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .backgroundColor($r('app.color.home_search_fill'))
      .border({ width: 0.8, color: $r('app.color.home_search_border') })
      .stateStyles({
        normal: this.cancelNormalStyle,
        pressed: this.cancelPressedStyle
      })
      .enabled(!this.closing)
      .accessibilityText($r('app.string.gs_close_search'))
      .onClick((): void => { this.onCancel(); });
    }
    .width('100%')
    .height(52 + this.topAvoidVp)
    .padding({ left: 4, right: 4 + this.rightAvoidVp, top: this.topAvoidVp })
    .alignItems(VerticalAlign.Center)
    .opacity(this.headerVisible ? 1 : 0)
    .translate({ y: this.headerVisible ? 0 : -8 })
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 200),
      curve: Curve.EaseOut
    });
  }
}
