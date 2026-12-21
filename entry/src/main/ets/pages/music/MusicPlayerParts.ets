import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';

// 播放页控制区里的次要圆形按钮（播放列表 / 上一首 / 下一首 / 加入合集）。
// 独立的 @Component + @Prop 避免带参 @Builder 捕获旧状态。
//
// 成员名避开 `size` / `enabled`：CustomComponent 基类已有同名属性方法。
@Component
export struct MusicRoundButton {
  @Prop icon: Resource;
  @Prop diameter: number;
  @Prop iconSize: number;
  @Prop active: boolean;
  @Prop tintAccent: boolean = false;
  @Prop mutedIcon: boolean = false;
  @State private pressed: boolean = false;

  onTap: () => void = (): void => {};

  private iconColor(): ResourceColor {
    if (this.tintAccent && this.active) {
      return COLOR_PRIMARY;
    }
    if (this.mutedIcon) {
      return COLOR_TEXT_SECONDARY;
    }
    return COLOR_TEXT_PRIMARY;
  }

  build() {
    Row() {
      SymbolGlyph(this.icon).fontSize(this.iconSize).fontColor([this.iconColor()]);
    }
    .width(this.diameter).height(this.diameter).borderRadius(this.diameter / 2)
    .justifyContent(FlexAlign.Center)
    .opacity(this.active ? 1 : 0.34)
    .scale(this.pressed ? { x: 0.92, y: 0.92 } : { x: 1, y: 1 })
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 120),
      curve: Curve.FastOutSlowIn
    })
    .enabled(this.active)
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down) {
        this.pressed = true;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.pressed = false;
      }
    })
    .onClick((): void => { this.onTap(); });
  }
}
