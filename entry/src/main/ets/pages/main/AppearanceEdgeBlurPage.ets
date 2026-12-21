import { setBoolean, setString } from '../../store/AppSettings';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { EDGE_OVERLAY_VP } from '../../util/scrollEdgeBlur';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_FORCE_OFF,
  EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_CHAT_BOTTOM, KEY_EDGE_BLUR_CHAT_TOP,
  KEY_EDGE_BLUR_LIST_BOTTOM, KEY_EDGE_BLUR_LIST_TOP, KEY_EDGE_BLUR_ON,
  KEY_EDGE_BLUR_OTHER_BOTTOM, KEY_EDGE_BLUR_OTHER_TOP, KEY_EDGE_BLUR_TOP_ON,
  edgeBlurOverrideFor, edgeBlurPageBottomOn, edgeBlurPageTopOn, edgeBlurStateOn
} from '../../util/edgeBlurSetting';
import { str } from '../../util/strings';
import {
  COLOR_PRIMARY, COLOR_SURFACE, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK
} from '../../util/theme';
import { HdsSubDestination } from '../common/HdsSubDestination';
import {
  AP_CARD_RADIUS, AppearanceDivider, AppearanceSectionHeader, AppearanceToggleRow,
  useStickyAppearancePreview
} from './AppearanceShared';

@Component
struct EdgeBlurPageRow {
  @Prop title: ResourceStr = '';
  @Prop subtitle: ResourceStr = '';
  @Prop pageLabel: string = '';
  @Prop topOn: boolean = false;
  @Prop bottomOn: boolean = false;
  @Prop masterOn: boolean = true;
  @Prop selected: boolean = false;
  @Prop accentColor: ResourceColor = COLOR_PRIMARY;
  onSelectPreview: () => void = (): void => {};
  onToggleTop: (v: boolean) => void = (): void => {};
  onToggleBottom: (v: boolean) => void = (): void => {};

  private switchA11y(edgeKey: string, isOn: boolean): string {
    return str(
      'ap_edge_blur_a11y_switch',
      this.pageLabel,
      str(edgeKey),
      str(isOn ? 'ap_material_edge_blur_on' : 'ap_material_edge_blur_off')
    );
  }

  build() {
    Column({ space: 8 }) {
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(15.5)
          .fontWeight(this.selected ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.selected ? this.accentColor : COLOR_TEXT_PRIMARY)
          .width('100%');
        Text(this.subtitle).fontSize(12).fontColor(COLOR_TEXT_SECONDARY).width('100%');
      }
      .width('100%')
      .onClick((): void => { this.onSelectPreview(); });

      Row({ space: 10 }) {
        Row({ space: 8 }) {
          Text(str('ap_edge_blur_top_short'))
            .fontSize(13.5)
            .fontColor(COLOR_TEXT_PRIMARY)
            .layoutWeight(1);
          Toggle({ type: ToggleType.Switch, isOn: this.topOn })
            .selectedColor(this.accentColor)
            .enabled(this.masterOn)
            .accessibilityText(this.switchA11y('ap_edge_blur_top_short', this.topOn))
            .onChange((v: boolean): void => {
              this.onSelectPreview();
              if (this.masterOn && v !== this.topOn) {
                this.onToggleTop(v);
              }
            });
        }
        .layoutWeight(1)
        .padding({ left: 10, right: 8, top: 6, bottom: 6 })
        .borderRadius(12)
        .backgroundColor($r('app.color.surface_alt'));

        Row({ space: 8 }) {
          Text(str('ap_edge_blur_bottom_short'))
            .fontSize(13.5)
            .fontColor(COLOR_TEXT_PRIMARY)
            .layoutWeight(1);
          Toggle({ type: ToggleType.Switch, isOn: this.bottomOn })
            .selectedColor(this.accentColor)
            .enabled(this.masterOn)
            .accessibilityText(this.switchA11y('ap_edge_blur_bottom_short', this.bottomOn))
            .onChange((v: boolean): void => {
              this.onSelectPreview();
              if (this.masterOn && v !== this.bottomOn) {
                this.onToggleBottom(v);
              }
            });
        }
        .layoutWeight(1)
        .padding({ left: 10, right: 8, top: 6, bottom: 6 })
        .borderRadius(12)
        .backgroundColor($r('app.color.surface_alt'));
      }
      .width('100%')
      .opacity(this.masterOn ? 1 : 0.45);
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .backgroundColor(this.selected ? '#0D3390EC' : Color.Transparent);
  }
}

@Builder
export function AppearanceEdgeBlurPageBuilder(): void {
  AppearanceEdgeBlurPage();
}

@Component
export struct AppearanceEdgeBlurPage {
  private scroller: Scroller = new Scroller();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;
  @StorageProp('screenHeightVp') private screenH: number = 780;

  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_TOP_ON) private edgeBlurTopOn: boolean = EDGE_BLUR_TOP_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) private edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_CHAT_TOP) private chatTop: string = EDGE_BLUR_FORCE_OFF;
  @StorageProp(KEY_EDGE_BLUR_CHAT_BOTTOM) private chatBottom: string = EDGE_BLUR_FORCE_OFF;
  @StorageProp(KEY_EDGE_BLUR_LIST_TOP) private listTop: string = EDGE_BLUR_FORCE_OFF;
  @StorageProp(KEY_EDGE_BLUR_LIST_BOTTOM) private listBottom: string = EDGE_BLUR_FORCE_OFF;
  @StorageProp(KEY_EDGE_BLUR_OTHER_TOP) private otherTop: string = EDGE_BLUR_FOLLOW;
  @StorageProp(KEY_EDGE_BLUR_OTHER_BOTTOM) private otherBottom: string = EDGE_BLUR_FOLLOW;

  @State private perPageExpanded: boolean = true;
  @State private previewTarget: string = 'other';

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private setPageOverride(key: string, globalOn: boolean, value: boolean): void {
    setString(key, edgeBlurOverrideFor(globalOn, value));
  }

  private previewTopActive(): boolean {
    if (this.previewTarget === 'chat') {
      return edgeBlurPageTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.chatTop);
    }
    if (this.previewTarget === 'list') {
      return edgeBlurPageTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.listTop);
    }
    return edgeBlurPageTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.otherTop);
  }

  private previewBottomActive(): boolean {
    if (this.previewTarget === 'chat') {
      return edgeBlurPageBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.chatBottom);
    }
    if (this.previewTarget === 'list') {
      return edgeBlurPageBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.listBottom);
    }
    return edgeBlurPageBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.otherBottom);
  }

  private previewTargetLabel(): string {
    if (this.previewTarget === 'chat') {
      return str('settings_edge_blur_chat');
    }
    if (this.previewTarget === 'list') {
      return str('settings_edge_blur_chat_list');
    }
    return str('settings_edge_blur_other');
  }

  private isStickyPreview(): boolean {
    return useStickyAppearancePreview(this.screenW, this.screenH);
  }

  @Builder
  previewCard() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.previewTarget === 'chat') {
        Column({ space: 8 }) {
          Row() {
            Text($r('app.string.chat_settings_preview_in'))
              .fontSize(12)
              .fontColor(this.appDark ? Color.White : '#111111')
              .padding({ left: 10, right: 10, top: 5, bottom: 5 })
              .borderRadius(10)
              .backgroundColor(this.appDark ? '#182533' : '#F2F4F7');
          }.width('100%').justifyContent(FlexAlign.Start);
          Row() {
            Text($r('app.string.chat_settings_preview_out'))
              .fontSize(12)
              .fontColor(this.appDark ? Color.White : '#111111')
              .padding({ left: 10, right: 10, top: 5, bottom: 5 })
              .borderRadius(10)
              .backgroundColor(this.appDark ? '#2B5278' : '#E1FFC7');
          }.width('100%').justifyContent(FlexAlign.End);
          Row() {
            Text($r('app.string.chat_settings_preview_in'))
              .fontSize(12)
              .fontColor(this.appDark ? Color.White : '#111111')
              .padding({ left: 10, right: 10, top: 5, bottom: 5 })
              .borderRadius(10)
              .backgroundColor(this.appDark ? '#182533' : '#F2F4F7');
          }.width('100%').justifyContent(FlexAlign.Start);
        }
        .width('100%')
        .height(138)
        .padding({ left: 14, right: 14, top: 28, bottom: 10 })
        .justifyContent(FlexAlign.Center);
      } else if (this.previewTarget === 'list') {
        Column({ space: 10 }) {
          ForEach([0, 1, 2], (idx: number) => {
            Row({ space: 10 }) {
              Column()
                .width(28)
                .height(28)
                .borderRadius(9)
                .backgroundColor(idx === 0 ? this.accent() : (idx === 1 ? '#4CAF50' : '#FF9800'));
              Column({ space: 3 }) {
                Row().width(idx === 1 ? '44%' : '58%').height(7).borderRadius(3.5).backgroundColor(COLOR_TEXT_PRIMARY).opacity(0.6);
                Row().width(idx === 2 ? '72%' : '86%').height(5.5).borderRadius(3).backgroundColor(COLOR_TEXT_SECONDARY).opacity(0.42);
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1);
            }
            .width('100%');
          }, (idx: number): string => `l_${idx}`);
        }
        .width('100%')
        .height(138)
        .padding({ left: 16, right: 16, top: 24, bottom: 8 })
        .justifyContent(FlexAlign.Center);
      } else {
        Column({ space: 9 }) {
          Row().width('68%').height(10).borderRadius(5).backgroundColor($r('app.color.divider'));
          Row().width('90%').height(10).borderRadius(5).backgroundColor($r('app.color.divider'));
          Row().width('76%').height(10).borderRadius(5).backgroundColor($r('app.color.divider'));
          Row().width('84%').height(10).borderRadius(5).backgroundColor($r('app.color.divider'));
          Row().width('60%').height(10).borderRadius(5).backgroundColor($r('app.color.divider'));
        }
        .width('100%')
        .height(138)
        .padding({ left: 16, right: 16, top: 22, bottom: 6 })
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Start);
      }

      if (this.previewTopActive()) {
        Column()
          .width('100%')
          .height(36)
          .linearGradient({
            angle: 180,
            colors: this.appDark
              ? [['#D9232E3C', 0], ['#00232E3C', 1]]
              : [['#E6FFFFFF', 0], ['#00FFFFFF', 1]]
          })
          .position({ x: 0, y: 0 });
      }
      if (this.previewBottomActive()) {
        Column()
          .width('100%')
          .height(36)
          .linearGradient({
            angle: 0,
            colors: this.appDark
              ? [['#D9232E3C', 0], ['#00232E3C', 1]]
              : [['#E6FFFFFF', 0], ['#00FFFFFF', 1]]
          })
          .position({ x: 0, y: 102 });
      }

      Text(str('ap_edge_blur_preview_target', this.previewTargetLabel()))
        .fontSize(11)
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
        .padding({ left: 9, right: 9, top: 3, bottom: 3 })
        .borderRadius(10)
        .backgroundColor('#73000000')
        .margin({ left: 10, top: 8 });
    }
    .width('100%')
    .height(138)
    .borderRadius(AP_CARD_RADIUS)
    .clip(true)
    .backgroundColor(COLOR_SURFACE);
  }

  @Builder
  settingsBody() {
    Column({ space: 0 }) {
      if (!this.isStickyPreview()) {
        AppearanceSectionHeader({ title: $r('app.string.ap_section_preview') });
        this.previewCard();
      }

      AppearanceSectionHeader({ title: $r('app.string.settings_group_edge_blur') });
      Column() {
        AppearanceToggleRow({
          title: $r('app.string.settings_edge_blur_master'),
          subtitle: $r('app.string.settings_edge_blur_master_sub'),
          isOn: this.edgeBlurOn,
          accentColor: this.accent(),
          onToggle: (v: boolean): void => { setBoolean(KEY_EDGE_BLUR_ON, v); }
        });
        if (this.edgeBlurOn) {
          AppearanceDivider();
          AppearanceToggleRow({
            title: $r('app.string.settings_edge_blur_top'),
            subtitle: $r('app.string.settings_edge_blur_top_sub'),
            isOn: this.edgeBlurTopOn,
            accentColor: this.accent(),
            onToggle: (v: boolean): void => { setBoolean(KEY_EDGE_BLUR_TOP_ON, v); }
          });
          AppearanceDivider();
          AppearanceToggleRow({
            title: $r('app.string.settings_edge_blur_bottom'),
            subtitle: $r('app.string.settings_edge_blur_bottom_sub'),
            isOn: this.edgeBlurBottomOn,
            accentColor: this.accent(),
            onToggle: (v: boolean): void => { setBoolean(KEY_EDGE_BLUR_BOTTOM_ON, v); }
          });
        }
      }
      .width('100%')
      .backgroundColor(COLOR_SURFACE)
      .borderRadius(AP_CARD_RADIUS);

      if (this.edgeBlurOn) {
        AppearanceSectionHeader({ title: $r('app.string.ap_edge_blur_by_page') });
        Column() {
          Row({ space: 12 }) {
            Column({ space: 2 }) {
              Text($r('app.string.ap_edge_blur_by_page'))
                .fontSize(16)
                .fontColor(COLOR_TEXT_PRIMARY);
              Text($r('app.string.ap_edge_blur_by_page_sub'))
                .fontSize(12.5)
                .fontColor(COLOR_TEXT_SECONDARY);
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start);
            SymbolGlyph(this.perPageExpanded
              ? $r('sys.symbol.chevron_up')
              : $r('sys.symbol.chevron_down'))
              .fontSize(15)
              .fontColor([$r('app.color.icon_secondary')]);
          }
          .width('100%')
          .constraintSize({ minHeight: 58 })
          .padding({ left: 16, right: 16, top: 8, bottom: 8 })
          .alignItems(VerticalAlign.Center)
          .onClick((): void => {
            this.perPageExpanded = !this.perPageExpanded;
          });

          if (this.perPageExpanded) {
            AppearanceDivider();
            // Risk #5: Chat page edge blur is read independently by ChatTimelineHost,
            // so keep it enabled regardless of systemMaterialLevel.
            EdgeBlurPageRow({
              title: $r('app.string.settings_edge_blur_chat'),
              subtitle: $r('app.string.settings_edge_blur_chat_sub'),
              pageLabel: str('settings_edge_blur_chat'),
              topOn: edgeBlurStateOn(this.edgeBlurTopOn, this.chatTop),
              bottomOn: edgeBlurStateOn(this.edgeBlurBottomOn, this.chatBottom),
              masterOn: this.edgeBlurOn,
              selected: this.previewTarget === 'chat',
              accentColor: this.accent(),
              onSelectPreview: (): void => { this.previewTarget = 'chat'; },
              onToggleTop: (v: boolean): void => {
                this.setPageOverride(KEY_EDGE_BLUR_CHAT_TOP, this.edgeBlurTopOn, v);
              },
              onToggleBottom: (v: boolean): void => {
                this.setPageOverride(KEY_EDGE_BLUR_CHAT_BOTTOM, this.edgeBlurBottomOn, v);
              }
            });
            AppearanceDivider();
            EdgeBlurPageRow({
              title: $r('app.string.settings_edge_blur_chat_list'),
              subtitle: $r('app.string.settings_edge_blur_chat_list_sub'),
              pageLabel: str('settings_edge_blur_chat_list'),
              topOn: edgeBlurStateOn(this.edgeBlurTopOn, this.listTop),
              bottomOn: edgeBlurStateOn(this.edgeBlurBottomOn, this.listBottom),
              masterOn: this.edgeBlurOn,
              selected: this.previewTarget === 'list',
              accentColor: this.accent(),
              onSelectPreview: (): void => { this.previewTarget = 'list'; },
              onToggleTop: (v: boolean): void => {
                this.setPageOverride(KEY_EDGE_BLUR_LIST_TOP, this.edgeBlurTopOn, v);
              },
              onToggleBottom: (v: boolean): void => {
                this.setPageOverride(KEY_EDGE_BLUR_LIST_BOTTOM, this.edgeBlurBottomOn, v);
              }
            });
            AppearanceDivider();
            EdgeBlurPageRow({
              title: $r('app.string.settings_edge_blur_other'),
              subtitle: $r('app.string.settings_edge_blur_other_sub'),
              pageLabel: str('settings_edge_blur_other'),
              topOn: edgeBlurStateOn(this.edgeBlurTopOn, this.otherTop),
              bottomOn: edgeBlurStateOn(this.edgeBlurBottomOn, this.otherBottom),
              masterOn: this.edgeBlurOn,
              selected: this.previewTarget === 'other',
              accentColor: this.accent(),
              onSelectPreview: (): void => { this.previewTarget = 'other'; },
              onToggleTop: (v: boolean): void => {
                this.setPageOverride(KEY_EDGE_BLUR_OTHER_TOP, this.edgeBlurTopOn, v);
              },
              onToggleBottom: (v: boolean): void => {
                this.setPageOverride(KEY_EDGE_BLUR_OTHER_BOTTOM, this.edgeBlurBottomOn, v);
              }
            });
          }
        }
        .width('100%')
        .backgroundColor(COLOR_SURFACE)
        .borderRadius(AP_CARD_RADIUS)
        .clip(true);

        Text($r('app.string.ap_edge_blur_list_scope_note'))
          .fontSize(12)
          .lineHeight(17)
          .fontColor(COLOR_TEXT_SECONDARY)
          .width('100%')
          .padding({ left: 16, right: 16, top: 8 });
      }
    }
    .width('100%')
    .padding({
      left: 12,
      right: 12,
      top: this.isStickyPreview() ? 6 : Math.max(EDGE_OVERLAY_VP, this.topSafe + 56),
      bottom: this.bottomSafe + 28
    });
  }

  build() {
    HdsSubDestination({
      title: this.langEpoch >= 0 ? $r('app.string.settings_edge_blur_master') : '',
      scroller: this.scroller
    }) {
      Column() {
        if (this.isStickyPreview()) {
          Column() {
            this.previewCard();
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: Math.max(EDGE_OVERLAY_VP, this.topSafe + 56), bottom: 6 });

          Scroll(this.scroller) {
            this.settingsBody();
          }
          .layoutWeight(1)
          .width('100%')
          .scrollBar(BarState.Off)
          .clip(true)
          .edgeEffect(EdgeEffect.Spring);
        } else {
          Scroll(this.scroller) {
            this.settingsBody();
          }
          .width('100%')
          .height('100%')
          .scrollBar(BarState.Off)
          .clip(false)
          .edgeEffect(EdgeEffect.Spring);
        }
      }
      .width('100%')
      .height('100%');
    }
  }
}
