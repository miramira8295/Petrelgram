import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { SystemGlassSurface } from '../chat/SystemGlassSurface';
import { COLOR_ON_PRIMARY, COLOR_PRIMARY, COLOR_TEXT_PRIMARY } from '../../util/theme';

// 音乐中心 V8 顶栏：左侧返回圆钮 + 粗体标题 + 内联开关，右侧搜索圆钮。
const BAR_HEIGHT: number = 56;
const BUTTON: number = 44;
const TRACK_W: number = 36;
const TRACK_H: number = 22;
const KNOB: number = 16;

@Component
export struct MusicCenterTopBar {
  @Prop centerOn: boolean;
  @State private pressedSlot: number = -1;
  onBack: () => void = (): void => {};
  onToggleCenter: () => void = (): void => {};
  onSearch: () => void = (): void => {};

  @Builder
  iconButton(icon: string, action: () => void, slot: number) {
    Stack() {
      SystemGlassSurface({ surface: 'control', radius: BUTTON / 2, fixedWidth: BUTTON, fixedHeight: BUTTON }) {
        Row() {
          SymbolGlyph($r(icon)).fontSize(slot === 0 ? 20 : 19).fontColor([COLOR_TEXT_PRIMARY]);
        }
        .width('100%').height('100%')
        .justifyContent(FlexAlign.Center);
      }
    }
    .width(BUTTON).height(BUTTON)
    .scale(this.pressedSlot === slot ? { x: 0.95, y: 0.95 } : { x: 1, y: 1 })
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 120),
      curve: Curve.FastOutSlowIn
    })
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down) {
        this.pressedSlot = slot;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.pressedSlot = -1;
      }
    })
    .onClick((): void => { action(); });
  }

  build() {
    Row() {
      this.iconButton('sys.symbol.chevron_left', (): void => { this.onBack(); }, 0);
      Text($r('app.string.mc_title'))
        .fontSize(23).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: '52%' })
        .margin({ left: 12 });
      // 开关：视觉 36×22，热区保底 44×44。
      Row() {
        Stack({ alignContent: Alignment.Start }) {
          Column()
            .width(TRACK_W).height(TRACK_H).borderRadius(TRACK_H / 2)
            .backgroundColor(this.centerOn ? COLOR_PRIMARY : $r('app.color.badge_bg'))
            .animation({
              duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
              curve: Curve.FastOutSlowIn
            });
          Column()
            .width(KNOB).height(KNOB).borderRadius(KNOB / 2)
            .backgroundColor(this.centerOn ? COLOR_ON_PRIMARY : Color.White)
            .offset({ x: this.centerOn ? TRACK_W - KNOB - 3 : 3, y: 0 })
            .animation({
              duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
              curve: Curve.FastOutSlowIn
            });
        }
        .width(TRACK_W).height(TRACK_H);
      }
      .constraintSize({ minWidth: 44 })
      .height(44)
      .margin({ left: 4 })
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .onClick((): void => { this.onToggleCenter(); });
      Blank();
      this.iconButton('sys.symbol.magnifyingglass', (): void => { this.onSearch(); }, 2);
    }
    .width('100%').height(BAR_HEIGHT)
    .padding({ left: 18, right: 18 })
    .alignItems(VerticalAlign.Center);
  }
}
