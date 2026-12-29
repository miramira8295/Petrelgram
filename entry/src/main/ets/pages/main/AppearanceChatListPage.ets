import {
  KEY_APP_BG_STATE_DARK, KEY_APP_BG_STATE_LIGHT, KEY_THREE_LINES,
  setBoolean, setNumber
} from '../../store/AppSettings';
import { ChatBackgroundState, emptyChatBackground, parseSnapshot } from '../../store/ChatBackgroundStore';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { adaptivePopupSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { EDGE_OVERLAY_VP } from '../../util/scrollEdgeBlur';
import {
  EDGE_BLUR_ON_DEFAULT, KEY_EDGE_BLUR_ON
} from '../../util/edgeBlurSetting';
import { navigateToSetting } from '../../util/settingsNav';
import { systemSlotColor } from '../../util/solidBackground';
import { str } from '../../util/strings';
import {
  KEY_SURFACE_GLASS_LEVEL, KEY_SURFACE_GLASS_ON, SURFACE_GLASS_LEVEL_DEFAULT,
  SURFACE_GLASS_ON_DEFAULT, bubbleTintFillHex, bumpSurfaceGlassEpoch
} from '../../util/surfaceGlass';
import {
  KEY_SYSTEM_MATERIAL, SYSTEM_MATERIAL_DEFAULT, systemMaterialOff
} from '../../util/systemMaterialSetting';
import {
  COLOR_PRIMARY, COLOR_SURFACE, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK
} from '../../util/theme';
import { HdsSubDestination } from '../common/HdsSubDestination';
import {
  AP_CARD_RADIUS, AppearanceDivider, AppearanceNavRow, AppearanceOpacitySheet,
  AppearanceSectionHeader, AppearanceSegmentBar, opacityLabel,
  useStickyAppearancePreview
} from './AppearanceShared';
import { WallpaperPreview } from './WallpaperPreview';

const PREVIEW_HEIGHT: number = 152;

@Builder
export function AppearanceChatListPageBuilder(): void {
  AppearanceChatListPage();
}

@Component
export struct AppearanceChatListPage {
  private scroller: Scroller = new Scroller();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;
  @StorageProp('screenHeightVp') private screenH: number = 780;

  @StorageProp(KEY_THREE_LINES) private threeLines: boolean = false;
  @StorageProp(KEY_SURFACE_GLASS_ON) private surfaceGlassOn: boolean = SURFACE_GLASS_ON_DEFAULT;
  @StorageProp(KEY_SURFACE_GLASS_LEVEL) private surfaceGlassLevel: number = SURFACE_GLASS_LEVEL_DEFAULT;
  @StorageProp(KEY_SYSTEM_MATERIAL) private systemMaterialLevel: number = SYSTEM_MATERIAL_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_APP_BG_STATE_LIGHT) private appBgLightRaw: string = '';
  @StorageProp(KEY_APP_BG_STATE_DARK) private appBgDarkRaw: string = '';

  @State private opacitySheetOpen: boolean = false;

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private currentAppBg(): ChatBackgroundState {
    const raw: string = this.appDark ? this.appBgDarkRaw : this.appBgLightRaw;
    return parseSnapshot(raw) ?? emptyChatBackground();
  }

  private hasAppBg(): boolean {
    const bg: ChatBackgroundState = this.currentAppBg();
    return bg.colors.length > 0 || bg.path !== '';
  }

  private panelFill(): string {
    if (systemMaterialOff(this.systemMaterialLevel) || !this.surfaceGlassOn) {
      return this.appDark ? '#232E3C' : '#FFFFFF';
    }
    return bubbleTintFillHex(this.appDark, this.surfaceGlassLevel);
  }

  private isStickyPreview(): boolean {
    return useStickyAppearancePreview(this.screenW, this.screenH);
  }

  @Builder
  homeRowPreview() {
    Stack() {
      if (this.hasAppBg()) {
        WallpaperPreview({
          wallpaper: this.currentAppBg(),
          patternStrength: 1,
          dimAmount: 0,
          dark: this.appDark,
          previewW: Math.max(1, this.screenW - 24),
          previewH: PREVIEW_HEIGHT,
          baseColor: systemSlotColor(this.appDark, true)
        });
      } else {
        Column()
          .width('100%')
          .height(PREVIEW_HEIGHT)
          .linearGradient({
            angle: 135,
            colors: this.appDark
              ? [['#17304A', 0], ['#233B56', 1]]
              : [['#9FD0F2', 0], ['#CBE9D6', 1]]
          });
      }

      Column({ space: 0 }) {
        Row({ space: 12 }) {
          Column() {
            Text('P')
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White);
          }
          .width(44)
          .height(44)
          .borderRadius(15)
          .backgroundColor(this.accent())
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center);

          Column({ space: 3 }) {
            Row({ space: 6 }) {
              Text($r('app.string.ap_chat_list_preview_name'))
                .fontSize(15.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_TEXT_PRIMARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1);
              SymbolGlyph($r('sys.symbol.pin_fill'))
                .fontSize(11.5)
                .fontColor([COLOR_TEXT_SECONDARY]);
              Text($r('app.string.ap_chat_list_preview_time'))
                .fontSize(12)
                .fontColor(COLOR_TEXT_SECONDARY);
            }
            .width('100%')
            .alignItems(VerticalAlign.Center);

            Text($r('app.string.ap_chat_list_preview_msg'))
              .fontSize(13.5)
              .fontColor(COLOR_TEXT_SECONDARY)
              .maxLines(this.threeLines ? 2 : 1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .lineHeight(18)
              .width('100%');
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start);
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 12, bottom: 11 })
        .alignItems(VerticalAlign.Top);

        Divider().color($r('app.color.divider')).strokeWidth(0.5).margin({ left: 70, right: 14 });

        Row({ space: 12 }) {
          Column() {
            Text('U')
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White);
          }
          .width(44)
          .height(44)
          .borderRadius(15)
          .backgroundColor('#4CAF50')
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center);

          Column({ space: 3 }) {
            Row({ space: 6 }) {
              Text($r('app.string.ap_chat_list_preview_name_2'))
                .fontSize(15.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_TEXT_PRIMARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1);
              Text($r('app.string.ap_chat_list_preview_time_2'))
                .fontSize(12)
                .fontColor(COLOR_TEXT_SECONDARY);
            }
            .width('100%')
            .alignItems(VerticalAlign.Center);

            Text($r('app.string.ap_chat_list_preview_msg_2'))
              .fontSize(13.5)
              .fontColor(COLOR_TEXT_SECONDARY)
              .maxLines(this.threeLines ? 2 : 1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .lineHeight(18)
              .width('100%');
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start);
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 11, bottom: 12 })
        .alignItems(VerticalAlign.Top);
      }
      .width('100%')
      .height(PREVIEW_HEIGHT)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(this.panelFill());
    }
    .width('100%')
    .height(PREVIEW_HEIGHT)
    .borderRadius(AP_CARD_RADIUS)
    .clip(true);
  }

  @Builder
  opacitySheetBuilder() {
    AppearanceOpacitySheet({
      title: $r('app.string.ap_material_opacity_list'),
      enabledValue: this.surfaceGlassOn,
      levelValue: this.surfaceGlassLevel,
      accentColor: this.accent(),
      onSelectSolid: (): void => {
        setBoolean(KEY_SURFACE_GLASS_ON, false);
        bumpSurfaceGlassEpoch();
      },
      onSelectLevel: (level: number): void => {
        setNumber(KEY_SURFACE_GLASS_LEVEL, level);
        setBoolean(KEY_SURFACE_GLASS_ON, true);
        bumpSurfaceGlassEpoch();
      },
      onClose: (): void => { this.opacitySheetOpen = false; }
    });
  }

  @Builder
  settingsBody() {
    Column({ space: 0 }) {
      if (!this.isStickyPreview()) {
        AppearanceSectionHeader({ title: $r('app.string.ap_section_preview') });
        this.homeRowPreview();
      }

      AppearanceSectionHeader({ title: $r('app.string.chat_settings_list_view') });
      Column() {
        AppearanceSegmentBar({
          labels: [str('chat_settings_two_lines'), str('chat_settings_three_lines')],
          selectedIndex: this.threeLines ? 1 : 0,
          accentColor: this.accent(),
          onSelect: (idx: number): void => { setBoolean(KEY_THREE_LINES, idx === 1); }
        });
      }
      .width('100%')
      .padding(14)
      .backgroundColor(COLOR_SURFACE)
      .borderRadius(AP_CARD_RADIUS);

      AppearanceSectionHeader({ title: $r('app.string.ap_chat_list_related') });
      Column() {
        if (systemMaterialOff(this.systemMaterialLevel)) {
          AppearanceNavRow({
            title: $r('app.string.ap_material_opacity_list'),
            subtitle: $r('app.string.ap_chat_list_solid_opacity_hint'),
            valueText: str('material_mode_solid'),
            onTap: (): void => { navigateToSetting('AppearanceMaterialPage', undefined, 'content'); }
          });
        } else {
          AppearanceNavRow({
            title: $r('app.string.ap_material_opacity_list'),
            subtitle: $r('app.string.chat_settings_surface_glass_ui_sub'),
            valueText: opacityLabel(this.surfaceGlassOn, this.surfaceGlassLevel),
            onTap: (): void => { this.opacitySheetOpen = true; }
          });
        }
        AppearanceDivider();
        AppearanceNavRow({
          title: $r('app.string.ap_app_bg_title'),
          onTap: (): void => { navigateToSetting('AppearanceAppBgPage', undefined, 'content'); }
        });
        AppearanceDivider();
        AppearanceNavRow({
          title: $r('app.string.settings_edge_blur_master'),
          valueText: this.edgeBlurOn
            ? str('ap_material_edge_blur_on')
            : str('ap_material_edge_blur_off'),
          onTap: (): void => { navigateToSetting('AppearanceEdgeBlurPage', undefined, 'content'); }
        });
      }
      .width('100%')
      .backgroundColor(COLOR_SURFACE)
      .borderRadius(AP_CARD_RADIUS);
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
      title: this.langEpoch >= 0 ? $r('app.string.ap_chat_list_title') : '',
      scroller: this.scroller
    }) {
      Column() {
        if (this.isStickyPreview()) {
          Column() {
            this.homeRowPreview();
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
      .height('100%')
      .bindSheet($$this.opacitySheetOpen, this.opacitySheetBuilder(), {
        height: SheetSize.FIT_CONTENT,
        preferType: adaptivePopupSheetPreferTypeByWidth(this.screenW),
        enableHoverMode: true,
        showClose: false,
        dragBar: true,
        backgroundColor: COLOR_SURFACE
      });
    }
  }
}
