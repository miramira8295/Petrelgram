import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { isFocusActivateKey, shouldConsumeFocusActivateKeyDown } from '../../util/focusKeyNav';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY } from '../../util/theme';

export type SettingIconTone = 'mint' | 'peach' | 'indigo' | 'rose' | 'gold' | 'sky';

export function settingsToneBg(tone: SettingIconTone, dark: boolean): string {
  switch (tone) {
    case 'mint':
      return dark ? '#29423F' : '#DCE9E2';
    case 'peach':
      return dark ? '#493A32' : '#F9E6CF';
    case 'indigo':
      return dark ? '#373D5A' : '#E2E3F1';
    case 'rose':
      return dark ? '#4D353E' : '#F2E0E1';
    case 'gold':
      return dark ? '#49442D' : '#F5E9BF';
    case 'sky':
    default:
      return dark ? '#2B445D' : '#DCE9F3';
  }
}

export function settingsToneFg(tone: SettingIconTone, dark: boolean): string {
  switch (tone) {
    case 'mint':
      return dark ? '#A4D7BF' : '#305B4D';
    case 'peach':
      return dark ? '#FFCE9C' : '#834C23';
    case 'indigo':
      return dark ? '#C2C7FA' : '#4F5284';
    case 'rose':
      return dark ? '#F4B7BD' : '#8E4248';
    case 'gold':
      return dark ? '#EACF88' : '#806128';
    case 'sky':
    default:
      return dark ? '#ADCDED' : '#345B7D';
  }
}

/**
 * V8 Settings list row with pastel rounded-square icon tile and local press state.
 */
@Component
export struct SettingsEntryRow {
  @Prop icon: string = 'sys.symbol.info_circle';
  @Prop tone: SettingIconTone = 'indigo';
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop dark: boolean = false;
  @Prop isOpening: boolean = false;
  @Prop hasUpdateDot: boolean = false;
  @Prop rowEnabled: boolean = true;
  @Prop selected: boolean = false;
  @Prop accentColor: ResourceColor = COLOR_PRIMARY;
  onTap: () => void = () => {};
  @State private pressed: boolean = false;
  @State private focused: boolean = false;

  build() {
    Row({ space: 16 }) {
      Stack({ alignContent: Alignment.Center }) {
        SymbolGlyph($r(this.icon))
          .fontSize(20)
          .fontColor([settingsToneFg(this.tone, this.dark)])
          .scale({
            x: this.pressed ? 0.9 : 1,
            y: this.pressed ? 0.9 : 1
          })
          .animation({
            duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 110),
            curve: Curve.EaseOut
          });
      }
      .width(44)
      .height(44)
      .borderRadius(44 / 3)
      .backgroundColor(settingsToneBg(this.tone, this.dark))
      .scale({
        x: this.pressed ? 0.94 : 1,
        y: this.pressed ? 0.94 : 1
      })
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 110),
        curve: Curve.EaseOut
      });

      Column({ space: 3 }) {
        Text(this.title)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        Text(this.subtitle)
          .fontSize(13)
          .fontColor($r('app.color.home_preview_text'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);

      if (this.hasUpdateDot) {
        Circle({ width: 8, height: 8 })
          .fill($r('app.color.home_unread_dot'))
          .margin({ right: 4 });
      }

      if (this.isOpening) {
        LoadingProgress()
          .width(19)
          .height(19)
          .color(this.accentColor);
      } else {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(16)
          .fontColor([$r('app.color.home_meta_text')])
          .translate({ x: this.pressed ? 2 : 0 })
          .animation({
            duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 110),
            curve: Curve.EaseOut
          });
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 70 })
    .padding({ left: 19, right: 17, top: 10, bottom: 10 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.pressed || this.selected ? $r('app.color.press_overlay') : Color.Transparent)
    .enabled(this.rowEnabled)
    .border({
      width: this.focused ? 1.5 : 0,
      color: this.accentColor
    })
    .focusable(this.rowEnabled)
    .onFocus((): void => { this.focused = true; })
    .onBlur((): void => { this.focused = false; })
    .onKeyEvent((event: KeyEvent): boolean => {
      if (!this.rowEnabled) {
        return false;
      }
      if (shouldConsumeFocusActivateKeyDown(event.keyCode, Number(event.type))) {
        return true;
      }
      if (isFocusActivateKey(event.keyCode, Number(event.type))) {
        this.pressed = false;
        this.onTap();
        return true;
      }
      return false;
    })
    .hoverEffect(HoverEffect.Highlight)
    .accessibilityText(`${this.title}，${this.subtitle}`)
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down && this.rowEnabled) {
        this.pressed = true;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.pressed = false;
      }
    })
    .onClick((): void => {
      this.pressed = false;
      this.onTap();
    });
  }
}
