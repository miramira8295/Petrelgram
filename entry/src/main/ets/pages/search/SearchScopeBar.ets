import { curves } from '@kit.ArkUI';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { str } from '../../util/strings';
import { COLOR_PRIMARY, COLOR_TEXT_PRIMARY } from '../../util/theme';
import { AvatarView } from '../chatlist/AvatarView';

const SEARCH_SCOPES: string[] = ['all', 'user', 'group', 'channel'];

/**
 * V8 four-segment scope selector with spring-gliding thumb, scope hint, and
 * optional pinned-channel chip row.
 */
@Component
export struct SearchScopeBar {
  @Prop isMessageTab: boolean = false;
  @Prop activeScope: string = 'all';
  @Prop helperText: string = '';
  @Prop channelId: number = 0;
  @Prop channelTitle: string = '';
  @Prop channelAvatarPath: string = '';
  @Prop channelInitials: string = '';
  onSelectScope: (scope: string) => void = (_scope: string): void => {};
  onOpenChannelPicker: () => void = (): void => {};
  onClearChannel: () => void = (): void => {};

  @State private trackWidth: number = 0;

  @Styles
  chipNormalStyle() {
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  chipPressedStyle() {
    .opacity(0.75)
    .scale({ x: 0.96, y: 0.96 })
  }

  private activeIndex(): number {
    const idx: number = SEARCH_SCOPES.indexOf(this.activeScope);
    return idx >= 0 ? idx : 0;
  }

  private segmentWidth(): number {
    return this.trackWidth > 6 ? (this.trackWidth - 6) / SEARCH_SCOPES.length : 0;
  }

  private scopeLabel(scope: string): Resource {
    if (scope === 'all') {
      return $r('app.string.gs_scope_all');
    }
    if (scope === 'user') {
      return this.isMessageTab ? $r('app.string.gs_scope_private') : $r('app.string.gs_scope_user');
    }
    if (scope === 'group') {
      return $r('app.string.gn_group');
    }
    return $r('app.string.gn_channel');
  }

  build() {
    Column() {
      Stack({ alignContent: Alignment.Start }) {
        if (this.segmentWidth() > 0) {
          Row()
            .width(this.segmentWidth())
            .height(32)
            .borderRadius(16)
            .backgroundColor($r('app.color.surface'))
            .shadow({
              radius: 4,
              color: '#14000000',
              offsetX: 0,
              offsetY: 1
            })
            .position({ x: 3, y: 3 })
            .translate({ x: this.activeIndex() * this.segmentWidth() })
            .animation(powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 220) > 0
              ? { curve: curves.springMotion(0.32, 0.88) }
              : { duration: 0 });
        }

        Row() {
          ForEach(SEARCH_SCOPES, (scope: string) => {
            Row() {
              Text(this.scopeLabel(scope))
                .fontSize(14)
                .fontWeight(this.activeScope === scope ? FontWeight.Medium : FontWeight.Normal)
                .fontColor(this.activeScope === scope ? COLOR_TEXT_PRIMARY : $r('app.color.home_preview_text'))
                .maxLines(1);
            }
            .layoutWeight(1)
            .height(32)
            .borderRadius(16)
            .justifyContent(FlexAlign.Center)
            .alignItems(VerticalAlign.Center)
            .accessibilitySelected(this.activeScope === scope)
            .onClick((): void => { this.onSelectScope(scope); });
          }, (scope: string): string => scope);
        }
        .width('100%')
        .height(38)
        .padding(3)
        .alignItems(VerticalAlign.Center);
      }
      .width('100%')
      .height(38)
      .borderRadius(19)
      .backgroundColor($r('app.color.search_track_bg'))
      .onAreaChange((_old: Area, area: Area): void => {
        const w: number = Number(area.width);
        if (w > 0 && Math.abs(w - this.trackWidth) > 0.5) {
          this.trackWidth = w;
        }
      });

      Text(this.helperText)
        .width('100%')
        .fontSize(12.5)
        .lineHeight(18)
        .fontColor($r('app.color.home_preview_text'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ left: 2, right: 2 })
        .margin({ top: 9 });

      if (this.isMessageTab && this.activeScope === 'channel') {
        Row({ space: 6 }) {
          Row({ space: 7 }) {
            if (this.channelId !== 0) {
              AvatarView({
                avatarPath: this.channelAvatarPath,
                initials: this.channelInitials !== '' ? this.channelInitials :
                  (this.channelTitle.trim().length > 0 ? this.channelTitle.trim().substring(0, 1).toUpperCase() : '?'),
                colorSeed: this.channelId,
                avatarSize: 24
              });
              Text(this.channelTitle)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_PRIMARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(1);
            } else {
              SymbolGlyph($r('sys.symbol.pin'))
                .fontSize(14)
                .fontColor([COLOR_PRIMARY]);
              Text($r('app.string.gs_choose_channel'))
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_PRIMARY)
                .maxLines(1);
            }
            SymbolGlyph($r('sys.symbol.chevron_down'))
              .fontSize(13)
              .fontColor([COLOR_PRIMARY]);
          }
          .height(36)
          .padding({ left: this.channelId !== 0 ? 7 : 11, right: 13 })
          .borderRadius(18)
          .backgroundColor($r('app.color.search_chip_bg'))
          .constraintSize({ maxWidth: '84%' })
          .alignItems(VerticalAlign.Center)
          .stateStyles({
            normal: this.chipNormalStyle,
            pressed: this.chipPressedStyle
          })
          .onClick((): void => { this.onOpenChannelPicker(); });

          if (this.channelId !== 0) {
            Row() {
              SymbolGlyph($r('sys.symbol.xmark'))
                .fontSize(14)
                .fontColor([$r('app.color.home_preview_text')]);
            }
            .width(36)
            .height(36)
            .borderRadius(18)
            .justifyContent(FlexAlign.Center)
            .alignItems(VerticalAlign.Center)
            .backgroundColor($r('app.color.search_track_bg'))
            .stateStyles({
              normal: this.chipNormalStyle,
              pressed: this.chipPressedStyle
            })
            .accessibilityText(str('gs_all_channels'))
            .onClick((): void => { this.onClearChannel(); });
          }
        }
        .width('100%')
        .margin({ top: 8 });
      }
    }
    .width('100%')
    .padding({ left: 8, right: 8, top: 8, bottom: 6 });
  }
}
