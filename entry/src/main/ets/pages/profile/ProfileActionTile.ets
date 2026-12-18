import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY } from '../../util/theme';
import { GLASS_RADIUS_TILE } from './ProfileGlass';

/**
 * V8 primary profile quick-action tile with local press state to avoid parent page re-renders.
 */
@Component
export struct ProfileActionTile {
  @Prop icon: string = 'sys.symbol.message';
  @Prop label: ResourceStr = '';
  @Prop fillColor: ResourceColor = $r('app.color.surface');
  @Prop iconColor: ResourceColor = COLOR_TEXT_PRIMARY;
  @Prop labelColor: ResourceColor = COLOR_TEXT_PRIMARY;
  @Prop accentColor: ResourceColor = COLOR_PRIMARY;
  @Prop busy: boolean = false;
  @Prop tileEnabled: boolean = true;
  @Prop tileOpacity: number = 1;
  @Prop showMiniAppGlyph: boolean = false;
  onTap: () => void = (): void => {};
  @State private pressed: boolean = false;

  @Builder
  miniAppGlyph(size: number) {
    Stack({ alignContent: Alignment.TopStart }) {
      Row().width('100%').height(size * 0.28).backgroundColor(this.iconColor);
      Row().width(size).height(size).borderRadius(size * 0.275)
        .border({ width: size * 0.07, color: this.iconColor });
    }
    .width(size)
    .height(size)
    .borderRadius(size * 0.275)
    .clip(true);
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 5 }) {
        if (this.busy) {
          LoadingProgress()
            .width(20)
            .height(20)
            .color(this.accentColor);
        } else if (this.showMiniAppGlyph) {
          this.miniAppGlyph(22);
        } else {
          SymbolGlyph($r(this.icon))
            .fontSize(22)
            .fontColor([this.iconColor]);
        }
        Text(this.label)
          .fontSize(12.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.labelColor)
          .maxLines(2)
          .textAlign(TextAlign.Center)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
      }
      .width('100%')
      .constraintSize({ minHeight: 66 })
      .padding({ left: 3, right: 3, top: 8, bottom: 8 })
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center);

      if (this.pressed) {
        Row()
          .position({ x: 0, y: 0 })
          .width('100%')
          .height('100%')
          .backgroundColor($r('app.color.press_overlay'))
          .hitTestBehavior(HitTestMode.None);
      }
    }
    .width('100%')
    .backgroundColor(this.fillColor)
    .borderRadius(GLASS_RADIUS_TILE)
    .border({ width: 0.7, color: $r('app.color.home_row_divider') })
    .clip(true)
    .opacity(this.tileEnabled ? this.tileOpacity : Math.min(this.tileOpacity, 0.55))
    .scale({ x: this.pressed ? 0.95 : 1, y: this.pressed ? 0.95 : 1 })
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 120),
      curve: Curve.EaseOut
    })
    .enabled(this.tileEnabled)
    .hoverEffect(HoverEffect.Highlight)
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down && this.tileEnabled) {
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

/**
 * Animated mute/unmute quick-action tile with layered press tint so wallpaper backdrops do not bleed through.
 */
@Component
export struct ProfileMuteTile {
  @Prop isMuted: boolean = false;
  @Prop fillColor: ResourceColor = $r('app.color.surface');
  onTap: () => void = (): void => {};
  @State private pressed: boolean = false;

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 5 }) {
        Stack() {
          if (this.isMuted) {
            SymbolGlyph($r('sys.symbol.bell')).fontSize(22).fontColor([COLOR_TEXT_PRIMARY])
              .transition(TransitionEffect.OPACITY
                .combine(TransitionEffect.scale({ x: 0.4, y: 0.4 }))
                .animation({
                  duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 220), curve: Curve.EaseOut
                }));
          } else {
            SymbolGlyph($r('sys.symbol.bell_slash')).fontSize(22).fontColor([COLOR_TEXT_PRIMARY])
              .transition(TransitionEffect.OPACITY
                .combine(TransitionEffect.scale({ x: 0.4, y: 0.4 }))
                .animation({
                  duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 220), curve: Curve.EaseOut
                }));
          }
        }.height(22);
        Text(this.isMuted ? $r('app.string.cp_unmute') : $r('app.string.cp_mute'))
          .fontSize(12.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(2)
          .textAlign(TextAlign.Center)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
      }
      .width('100%')
      .constraintSize({ minHeight: 66 })
      .padding({ left: 3, right: 3, top: 8, bottom: 8 })
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center);

      if (this.pressed) {
        Row()
          .position({ x: 0, y: 0 })
          .width('100%')
          .height('100%')
          .backgroundColor($r('app.color.press_overlay'))
          .hitTestBehavior(HitTestMode.None);
      }
    }
    .width('100%')
    .backgroundColor(this.fillColor)
    .borderRadius(GLASS_RADIUS_TILE)
    .border({ width: 0.7, color: $r('app.color.home_row_divider') })
    .clip(true)
    .scale({ x: this.pressed ? 0.95 : 1, y: this.pressed ? 0.95 : 1 })
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 120),
      curve: Curve.EaseOut
    })
    .hoverEffect(HoverEffect.Highlight)
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down) {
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

/**
 * Light secondary profile bar segment (Manage / Boost / Report) with local press micro-feedback.
 */
@Component
export struct ProfileSecondaryAction {
  @Prop icon: string = 'sys.symbol.flag';
  @Prop label: ResourceStr = '';
  @Prop textColor: ResourceColor = COLOR_TEXT_PRIMARY;
  @Prop tileEnabled: boolean = true;
  onTap: () => void = (): void => {};
  @State private pressed: boolean = false;

  build() {
    Row({ space: 7 }) {
      SymbolGlyph($r(this.icon))
        .fontSize(17)
        .fontColor([this.textColor]);
      Text(this.label)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.textColor)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis });
    }
    .width('100%')
    .height(44)
    .padding({ left: 8, right: 8 })
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .opacity(this.pressed ? 0.65 : 1)
    .scale({ x: this.pressed ? 0.97 : 1, y: this.pressed ? 0.97 : 1 })
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 110),
      curve: Curve.EaseOut
    })
    .enabled(this.tileEnabled)
    .hoverEffect(HoverEffect.Highlight)
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down && this.tileEnabled) {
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

/**
 * Top + bottom local contrast gradient scrim over expanded profile hero photos (zero blur).
 */
@Component
export struct ProfileHeroScrim {
  @Prop visible: boolean = false;

  build() {
    Column()
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.None)
      .opacity(this.visible ? 1 : 0)
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 220),
        curve: Curve.EaseOut
      })
      .linearGradient({
        direction: GradientDirection.Bottom,
        colors: [
          ['#5700090E', 0.0],
          ['#0000090E', 0.30],
          ['#00040A0E', 0.52],
          ['#24040A0E', 0.64],
          ['#9E040A0E', 1.0]
        ]
      });
  }
}
