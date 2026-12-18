import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY } from '../../util/theme';

// 联系人顶部固定搜索胶囊：将聚焦态封闭在独立小组件内，避免输文字或切焦点触发整页 V1 ContactsPage 重渲染。
@Component
export struct ContactsSearchBar {
  @Prop query: string = '';
  @Prop remoteLoading: boolean = false;
  @Prop accentColor: ResourceColor = COLOR_PRIMARY;
  onQueryChange: (value: string) => void = (_value: string): void => {};
  onSubmitSearch: () => void = (): void => {};
  onClearSearch: () => void = (): void => {};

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

  build() {
    Row({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.magnifyingglass'))
        .fontSize(17.5)
        .fontColor([this.focused ? this.accentColor : $r('app.color.home_preview_text')])
        .animation({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
          curve: Curve.FastOutSlowIn
        });
      TextInput({ text: this.query, placeholder: $r('app.string.ct_search_hint') })
        .layoutWeight(1)
        .height(38)
        .fontSize(15)
        .fontColor(COLOR_TEXT_PRIMARY)
        .placeholderColor($r('app.color.home_preview_text'))
        .caretColor(this.accentColor)
        .backgroundColor(Color.Transparent)
        .padding(0)
        .borderRadius(0)
        .enterKeyType(EnterKeyType.Search)
        .onFocus((): void => { this.focused = true; })
        .onBlur((): void => { this.focused = false; })
        .onSubmit((): void => { this.onSubmitSearch(); })
        .onChange((v: string): void => { this.onQueryChange(v); });
      if (this.remoteLoading) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color(this.accentColor)
          .transition(TransitionEffect.OPACITY
            .combine(TransitionEffect.scale({ x: 0.75, y: 0.75 }))
            .animation({
              duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 160),
              curve: Curve.EaseOut
            }));
      } else if (this.query !== '') {
        Row() {
          SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
            .fontSize(18)
            .fontColor([$r('app.color.home_preview_text')]);
        }
        .width(32)
        .height(32)
        .borderRadius(16)
        .justifyContent(FlexAlign.Center)
        .stateStyles({
          normal: this.clearNormalStyle,
          pressed: this.clearPressedStyle
        })
        .accessibilityText($r('app.string.clear_search'))
        .onClick((): void => { this.onClearSearch(); })
        .transition(TransitionEffect.OPACITY
          .combine(TransitionEffect.scale({ x: 0.75, y: 0.75 }))
          .animation({
            duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 160),
            curve: Curve.EaseOut
          }));
      }
    }
    .width('calc(100% - 32vp)')
    .height(45)
    .margin({ left: 16, right: 16, top: 2, bottom: 6 })
    .padding({ left: 14, right: 8 })
    .backgroundColor($r('app.color.home_search_fill'))
    .borderRadius(22.5)
    .border({
      width: this.focused ? 1.3 : 0.9,
      color: this.focused ? this.accentColor : $r('app.color.home_search_border')
    })
    .alignItems(VerticalAlign.Center)
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
      curve: Curve.FastOutSlowIn
    });
  }
}
