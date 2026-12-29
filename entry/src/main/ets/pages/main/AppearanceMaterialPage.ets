import {
  KEY_BUBBLE_RADIUS, KEY_MATERIAL_LIGHT, KEY_POWER_ACTIVE,
  setBoolean, setNumber, setString, setSystemMaterialLevel
} from '../../store/AppSettings';
import {
  APPEARANCE_EPOCH, KEY_BUBBLE_IN_HEX, KEY_BUBBLE_IN_HEX_DARK,
  KEY_BUBBLE_OUT_HEX, KEY_BUBBLE_OUT_HEX_DARK, KEY_MATERIAL_LIGHT_DARK,
  defaultHexFor, hexOrDefault
} from '../../util/appearance';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { adaptivePopupSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { textOn } from '../../util/colorMath';
import { EDGE_OVERLAY_VP } from '../../util/scrollEdgeBlur';
import {
  EDGE_BLUR_ON_DEFAULT, KEY_EDGE_BLUR_ON
} from '../../util/edgeBlurSetting';
import {
  LIGHT_DEFAULT, THICKNESS_OFF, THICKNESS_REGULAR, THICKNESS_THICK,
  THICKNESS_THIN, THICKNESS_ULTRA_THICK, THICKNESS_ULTRA_THIN
} from '../../util/materialTuning';
import { bumpMaterialEpoch } from '../../util/overlayMaterial';
import { navigateToSetting } from '../../util/settingsNav';
import { str } from '../../util/strings';
import {
  BUBBLE_GLASS_ON_DEFAULT, KEY_BUBBLE_GLASS_LEVEL, KEY_BUBBLE_GLASS_ON,
  KEY_SURFACE_GLASS_LEVEL, KEY_SURFACE_GLASS_ON, SURFACE_GLASS_LEVEL_DEFAULT,
  SURFACE_GLASS_ON_DEFAULT, bubbleGlassFillFor, bubbleTintFillHex, bumpSurfaceGlassEpoch
} from '../../util/surfaceGlass';
import {
  KEY_SYSTEM_MATERIAL, SYSTEM_MATERIAL_APP_DEFAULT, SYSTEM_MATERIAL_DEFAULT,
  chatMaterialEnabled, normalizeSystemMaterial
} from '../../util/systemMaterialSetting';
import {
  COLOR_PRIMARY, COLOR_SURFACE, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK
} from '../../util/theme';
import { NativeGlassHost } from '../chat/NativeGlassHost';
import { SystemGlassSurface } from '../chat/SystemGlassSurface';
import { HdsSubDestination } from '../common/HdsSubDestination';
import { SteppedCapsuleSlider } from '../common/SteppedCapsuleSlider';
import {
  AP_CARD_RADIUS, AppearanceDivider, AppearanceLightSheet, AppearanceNavRow,
  AppearanceOpacitySheet, AppearanceSectionHeader, AppearanceSegmentBar,
  materialLightLabel, materialModeKindOf, opacityLabel, thicknessNameOf,
  useStickyAppearancePreview
} from './AppearanceShared';

const GLASS_THICKNESS_STEPS: number[] = [
  THICKNESS_ULTRA_THIN, THICKNESS_THIN, THICKNESS_REGULAR, THICKNESS_THICK, THICKNESS_ULTRA_THICK
];

@Builder
export function AppearanceMaterialPageBuilder(): void {
  AppearanceMaterialPage();
}

@Component
export struct AppearanceMaterialPage {
  private scroller: Scroller = new Scroller();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;
  @StorageProp('screenHeightVp') private screenH: number = 780;

  @StorageProp(KEY_SYSTEM_MATERIAL) private systemMaterialLevel: number = SYSTEM_MATERIAL_DEFAULT;
  @StorageProp(KEY_MATERIAL_LIGHT) private materialLight: string = LIGHT_DEFAULT;
  @StorageProp(KEY_MATERIAL_LIGHT_DARK) private materialLightDark: string = LIGHT_DEFAULT;
  @StorageProp(KEY_SURFACE_GLASS_ON) private surfaceGlassOn: boolean = SURFACE_GLASS_ON_DEFAULT;
  @StorageProp(KEY_SURFACE_GLASS_LEVEL) private surfaceGlassLevel: number = SURFACE_GLASS_LEVEL_DEFAULT;
  @StorageProp(KEY_BUBBLE_GLASS_ON) private bubbleGlassOn: boolean = BUBBLE_GLASS_ON_DEFAULT;
  @StorageProp(KEY_BUBBLE_GLASS_LEVEL) private bubbleGlassLevel: number = SURFACE_GLASS_LEVEL_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_POWER_ACTIVE) private powerActive: boolean = false;
  @StorageProp(KEY_BUBBLE_RADIUS) private bubbleRadius: number = 17;
  @StorageProp(KEY_BUBBLE_OUT_HEX) private outLight: string = '';
  @StorageProp(KEY_BUBBLE_OUT_HEX_DARK) private outDark: string = '';
  @StorageProp(KEY_BUBBLE_IN_HEX) private inLight: string = '';
  @StorageProp(KEY_BUBBLE_IN_HEX_DARK) private inDark: string = '';

  @State private previewTab: number = 0;
  @State private lastImmersiveLevel: number = THICKNESS_REGULAR;
  @State private sheetOpen: boolean = false;
  @State private sheetKind: string = '';
  @State private previewW: number = 280;

  aboutToAppear(): void {
    if (chatMaterialEnabled(this.systemMaterialLevel)) {
      this.lastImmersiveLevel = normalizeSystemMaterial(this.systemMaterialLevel);
    }
  }

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private modeKind(): number {
    return materialModeKindOf(this.systemMaterialLevel);
  }

  private modeSubtitle(): string {
    const mode: number = this.modeKind();
    if (mode === 0) { return str('material_mode_solid_sub'); }
    if (mode === 1) { return str('material_mode_balanced_sub'); }
    return str('material_mode_immersive_sub');
  }

  private selectMode(mode: number): void {
    if (chatMaterialEnabled(this.systemMaterialLevel)) {
      this.lastImmersiveLevel = normalizeSystemMaterial(this.systemMaterialLevel);
    }
    let next: number = SYSTEM_MATERIAL_APP_DEFAULT;
    if (mode === 0) {
      next = THICKNESS_OFF;
    } else if (mode === 2) {
      next = chatMaterialEnabled(this.lastImmersiveLevel)
        ? this.lastImmersiveLevel : THICKNESS_REGULAR;
    }
    if (next !== this.systemMaterialLevel) {
      setSystemMaterialLevel(next);
      bumpMaterialEpoch();
      bumpSurfaceGlassEpoch();
    }
  }

  private activeLight(): string {
    return this.appDark ? this.materialLightDark : this.materialLight;
  }

  private applyLight(value: string): void {
    setString(KEY_MATERIAL_LIGHT, value);
    setString(KEY_MATERIAL_LIGHT_DARK, value);
    bumpMaterialEpoch();
  }

  private resolvedBubbleHex(outgoing: boolean): string {
    if (outgoing) {
      const key: string = this.appDark ? KEY_BUBBLE_OUT_HEX_DARK : KEY_BUBBLE_OUT_HEX;
      return hexOrDefault(this.appDark ? this.outDark : this.outLight, defaultHexFor(key));
    }
    const key: string = this.appDark ? KEY_BUBBLE_IN_HEX_DARK : KEY_BUBBLE_IN_HEX;
    return hexOrDefault(this.appDark ? this.inDark : this.inLight, defaultHexFor(key));
  }

  private previewBubbleFill(outgoing: boolean): string {
    const base: string = this.resolvedBubbleHex(outgoing);
    if (this.modeKind() === 0 || !this.bubbleGlassOn || this.powerActive) {
      return base;
    }
    return bubbleGlassFillFor(base, this.bubbleGlassLevel);
  }

  private previewBubbleInk(outgoing: boolean): string {
    return textOn(this.resolvedBubbleHex(outgoing));
  }

  private previewSurfaceFill(): string {
    if (this.modeKind() === 0 || !this.surfaceGlassOn) {
      return this.appDark ? '#232E3C' : '#FFFFFF';
    }
    return bubbleTintFillHex(this.appDark, this.surfaceGlassLevel);
  }

  private openSheet(kind: string): void {
    this.sheetKind = kind;
    this.sheetOpen = true;
  }

  private closeSheet(): void {
    this.sheetOpen = false;
    this.sheetKind = '';
  }

  private isStickyPreview(): boolean {
    return useStickyAppearancePreview(this.screenW, this.screenH);
  }

  @Builder
  homePreview() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column()
        .width('100%')
        .height(176)
        .linearGradient({
          angle: 135,
          colors: this.appDark
            ? [['#17304A', 0], ['#233B56', 0.5], ['#142030', 1]]
            : [['#9FD0F2', 0], ['#CBE9D6', 0.55], ['#E9E2F8', 1]]
        });

      // Continuous full-bleed V8 Home panel
      Column({ space: 0 }) {
        Row({ space: 12 }) {
          Column() {
            Text('P')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White);
          }
          .width(44)
          .height(44)
          .borderRadius(15)
          .backgroundColor(this.accent())
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center);

          Column({ space: 4 }) {
            Row() {
              Text($r('app.string.ap_chat_list_preview_name'))
                .fontSize(14.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_TEXT_PRIMARY)
                .layoutWeight(1)
                .maxLines(1);
              Text($r('app.string.ap_chat_list_preview_time'))
                .fontSize(11.5)
                .fontColor(COLOR_TEXT_SECONDARY);
            }
            .width('100%');
            Row().width('84%').height(6).borderRadius(3).backgroundColor(COLOR_TEXT_SECONDARY).opacity(0.45);
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1);
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 14, bottom: 12 });

        Divider().color($r('app.color.divider')).strokeWidth(0.5).margin({ left: 72, right: 16 });

        Row({ space: 12 }) {
          Column() {
            Text('U')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White);
          }
          .width(44)
          .height(44)
          .borderRadius(15)
          .backgroundColor('#4CAF50')
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center);

          Column({ space: 4 }) {
            Row() {
              Text($r('app.string.ap_chat_list_preview_name_2'))
                .fontSize(14.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_TEXT_PRIMARY)
                .layoutWeight(1)
                .maxLines(1);
              Text($r('app.string.ap_chat_list_preview_time_2'))
                .fontSize(11.5)
                .fontColor(COLOR_TEXT_SECONDARY);
            }
            .width('100%');
            Row().width('68%').height(6).borderRadius(3).backgroundColor(COLOR_TEXT_SECONDARY).opacity(0.45);
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1);
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: 14 });
      }
      .width('100%')
      .height(176)
      .justifyContent(FlexAlign.Start)
      .backgroundColor(this.previewSurfaceFill());

      // Floating glass dock capsule using real control surface
      Stack({ alignContent: Alignment.Center }) {
        NativeGlassHost({
          effectsEnabled: this.modeKind() !== 0,
          hostWidth: Math.max(180, this.previewW - 56),
          hostHeight: 42,
          hostRadius: 21,
          dark: this.appDark,
          surface: 'control'
        });
        Row({ space: 28 }) {
          SymbolGlyph($r('sys.symbol.message_fill'))
            .fontSize(18)
            .fontColor([this.accent()]);
          SymbolGlyph($r('sys.symbol.person_2'))
            .fontSize(18)
            .fontColor([COLOR_TEXT_SECONDARY]);
          SymbolGlyph($r('sys.symbol.gearshape'))
            .fontSize(18)
            .fontColor([COLOR_TEXT_SECONDARY]);
        }
        .hitTestBehavior(HitTestMode.None);
      }
      .width(Math.max(180, this.previewW - 56))
      .height(42)
      .margin({ bottom: 12 });
    }
    .width('100%')
    .height(176)
    .borderRadius(14)
    .clip(true)
    .onAreaChange((_o: Area, n: Area): void => {
      const w: number = Number(n.width);
      if (w > 0) {
        this.previewW = w;
      }
    });
  }

  @Builder
  chatPreview() {
    Stack() {
      Column()
        .width('100%')
        .height(176)
        .linearGradient({
          angle: 160,
          colors: this.appDark
            ? [['#101D2B', 0], ['#1D364D', 0.55], ['#0F1B26', 1]]
            : [['#A8D5C2', 0], ['#CBE8D0', 0.5], ['#98C5E0', 1]]
        });

      Column({ space: 8 }) {
        SystemGlassSurface({
          effectsEnabled: chatMaterialEnabled(this.systemMaterialLevel),
          dark: this.appDark,
          radius: 14,
          fixedHeight: 34,
          surface: 'control'
        }) {
          Row() {
            Text(str('ap_material_preview_chat'))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_TEXT_PRIMARY);
          }
          .width('100%')
          .height(34)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(Color.Transparent);
        }

        Column({ space: 6 }) {
          Row() {
            Text($r('app.string.chat_settings_preview_in'))
              .fontSize(13)
              .fontColor(this.previewBubbleInk(false))
              .padding({ left: 10, right: 10, top: 6, bottom: 6 })
              .backgroundColor(this.previewBubbleFill(false))
              .borderRadius(Math.min(16, this.bubbleRadius));
          }
          .width('100%')
          .justifyContent(FlexAlign.Start);

          Row() {
            Text($r('app.string.chat_settings_preview_out'))
              .fontSize(13)
              .fontColor(this.previewBubbleInk(true))
              .padding({ left: 10, right: 10, top: 6, bottom: 6 })
              .backgroundColor(this.previewBubbleFill(true))
              .borderRadius(Math.min(16, this.bubbleRadius));
          }
          .width('100%')
          .justifyContent(FlexAlign.End);
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center);

        SystemGlassSurface({
          effectsEnabled: chatMaterialEnabled(this.systemMaterialLevel),
          dark: this.appDark,
          radius: 18,
          fixedHeight: 32,
          surface: 'control'
        }) {
          Row() {
            Text($r('app.string.chat_settings_preview_input'))
              .fontSize(12)
              .fontColor(COLOR_TEXT_SECONDARY)
              .padding({ left: 12 });
          }
          .width('100%')
          .height(32)
          .alignItems(VerticalAlign.Center)
          .backgroundColor(Color.Transparent);
        }
      }
      .width('100%')
      .height(176)
      .padding({ left: 12, right: 12, top: 10, bottom: 10 });
    }
    .width('100%')
    .height(176)
    .borderRadius(14)
    .clip(true);
  }

  @Builder
  previewCard() {
    Column({ space: 10 }) {
      AppearanceSegmentBar({
        labels: [str('ap_material_preview_home'), str('ap_material_preview_chat')],
        selectedIndex: this.previewTab,
        accentColor: this.accent(),
        onSelect: (idx: number): void => { this.previewTab = idx; }
      });
      if (this.previewTab === 0) {
        this.homePreview();
      } else {
        this.chatPreview();
      }
      if (this.powerActive && this.modeKind() !== 0) {
        Text($r('app.string.ap_material_power_paused'))
          .fontSize(12)
          .fontColor(COLOR_TEXT_SECONDARY)
          .width('100%');
      }
    }
    .width('100%')
    .padding(14)
    .backgroundColor(COLOR_SURFACE)
    .borderRadius(AP_CARD_RADIUS);
  }

  @Builder
  activeSheetBuilder() {
    if (this.sheetKind === 'light') {
      AppearanceLightSheet({
        title: $r('app.string.ap_material_light_sheet_title'),
        currentValue: this.activeLight(),
        accentColor: this.accent(),
        onSelect: (value: string): void => { this.applyLight(value); },
        onClose: (): void => { this.closeSheet(); }
      });
    } else if (this.sheetKind === 'listOpacity') {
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
        onClose: (): void => { this.closeSheet(); }
      });
    } else {
      AppearanceOpacitySheet({
        title: $r('app.string.ap_material_opacity_bubble'),
        enabledValue: this.bubbleGlassOn,
        levelValue: this.bubbleGlassLevel,
        accentColor: this.accent(),
        onSelectSolid: (): void => {
          setBoolean(KEY_BUBBLE_GLASS_ON, false);
          bumpSurfaceGlassEpoch();
        },
        onSelectLevel: (level: number): void => {
          setNumber(KEY_BUBBLE_GLASS_LEVEL, level);
          setBoolean(KEY_BUBBLE_GLASS_ON, true);
          bumpSurfaceGlassEpoch();
        },
        onClose: (): void => { this.closeSheet(); }
      });
    }
  }

  @Builder
  settingsBody() {
    Column({ space: 0 }) {
      if (!this.isStickyPreview()) {
        AppearanceSectionHeader({ title: $r('app.string.ap_section_preview') });
        this.previewCard();
      }

      AppearanceSectionHeader({ title: $r('app.string.chat_settings_material_thickness') });
      Column({ space: 10 }) {
        AppearanceSegmentBar({
          labels: [
            str('material_mode_solid'),
            str('material_mode_balanced'),
            str('material_mode_immersive')
          ],
          selectedIndex: this.modeKind(),
          accentColor: this.accent(),
          onSelect: (idx: number): void => { this.selectMode(idx); }
        });
        Text(this.modeSubtitle())
          .fontSize(12.5)
          .fontColor(COLOR_TEXT_SECONDARY)
          .lineHeight(18)
          .width('100%');

        if (this.modeKind() === 2) {
          AppearanceDivider({ insetLeft: 0 });
          Column({ space: 6 }) {
            Row() {
              Text($r('app.string.chat_settings_glass_thickness'))
                .fontSize(15)
                .fontColor(COLOR_TEXT_PRIMARY)
                .layoutWeight(1);
              Text(thicknessNameOf(normalizeSystemMaterial(this.systemMaterialLevel)))
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.accent());
            }
            .width('100%');
            SteppedCapsuleSlider({
              values: GLASS_THICKNESS_STEPS,
              currentValue: normalizeSystemMaterial(this.systemMaterialLevel),
              accentColor: this.accent(),
              endKind: 'text',
              leftText: str('material_thickness_thin'),
              rightText: str('material_thickness_thick'),
              leftFontSize: 12,
              rightFontSize: 14,
              onSelect: (level: number): void => {
                this.lastImmersiveLevel = level;
                if (level !== this.systemMaterialLevel) {
                  setSystemMaterialLevel(level);
                  bumpMaterialEpoch();
                }
              }
            });
          }
          .width('100%');
        }
      }
      .width('100%')
      .padding(14)
      .backgroundColor(COLOR_SURFACE)
      .borderRadius(AP_CARD_RADIUS);

      if (this.modeKind() !== 0) {
        AppearanceSectionHeader({ title: $r('app.string.chat_settings_material_light') });
        Column() {
          AppearanceNavRow({
            title: $r('app.string.ap_material_light_level'),
            subtitle: $r('app.string.chat_settings_material_light_sub'),
            valueText: materialLightLabel(this.activeLight()),
            onTap: (): void => { this.openSheet('light'); }
          });
          AppearanceDivider();
          AppearanceNavRow({
            title: $r('app.string.ap_material_opacity_list'),
            valueText: opacityLabel(this.surfaceGlassOn, this.surfaceGlassLevel),
            onTap: (): void => { this.openSheet('listOpacity'); }
          });
          AppearanceDivider();
          AppearanceNavRow({
            title: $r('app.string.ap_material_opacity_bubble'),
            valueText: opacityLabel(this.bubbleGlassOn, this.bubbleGlassLevel),
            onTap: (): void => { this.openSheet('bubbleOpacity'); }
          });
        }
        .width('100%')
        .backgroundColor(COLOR_SURFACE)
        .borderRadius(AP_CARD_RADIUS);

        Text($r('app.string.ap_material_opacity_sub'))
          .fontSize(12)
          .fontColor(COLOR_TEXT_SECONDARY)
          .width('100%')
          .padding({ left: 16, right: 16, top: 8 });
      }

      AppearanceSectionHeader({ title: $r('app.string.settings_group_edge_blur') });
      Column() {
        AppearanceNavRow({
          title: $r('app.string.settings_edge_blur_master'),
          subtitle: $r('app.string.ap_material_edge_blur_sub'),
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
      title: this.langEpoch >= 0 ? $r('app.string.chat_settings_material_section') : '',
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
      .height('100%')
      .bindSheet($$this.sheetOpen, this.activeSheetBuilder(), {
        height: SheetSize.FIT_CONTENT,
        preferType: adaptivePopupSheetPreferTypeByWidth(this.screenW),
        enableHoverMode: true,
        showClose: false,
        dragBar: true,
        backgroundColor: COLOR_SURFACE,
        onDisappear: (): void => {
          this.closeSheet();
        }
      });
    }
  }
}
