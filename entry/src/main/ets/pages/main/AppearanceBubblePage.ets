import {
  BG_PATTERN_DEFAULT, KEY_BG_PATTERN, KEY_BG_PATTERN_DARK, KEY_BUBBLE_RADIUS,
  KEY_CHAT_DIM, KEY_LOCAL_BG_DARK, KEY_LOCAL_BG_EPOCH, KEY_LOCAL_BG_LIGHT,
  KEY_POWER_ACTIVE, KEY_TEXT_SIZE, setNumber, setString
} from '../../store/AppSettings';
import {
  ChatBackgroundState, emptyChatBackground
} from '../../store/ChatBackgroundStore';
import {
  APPEARANCE_EPOCH, BUBBLE_HEX_KEYS, KEY_BUBBLE_IN_HEX, KEY_BUBBLE_IN_HEX_DARK,
  KEY_BUBBLE_OUT_HEX, KEY_BUBBLE_OUT_HEX_DARK, defaultHexFor, hexOrDefault, recomputeAppearance
} from '../../util/appearance';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { EDGE_OVERLAY_VP } from '../../util/scrollEdgeBlur';
import { KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM } from '../../util/layoutBreakpoint';
import { adaptivePopupSheetPreferType } from '../../util/adaptiveSheet';
import { str } from '../../util/strings';
import {
  BUBBLE_GLASS_ON_DEFAULT, KEY_BUBBLE_GLASS_LEVEL, KEY_BUBBLE_GLASS_ON,
  SURFACE_GLASS_LEVEL_DEFAULT
} from '../../util/surfaceGlass';
import {
  KEY_SYSTEM_MATERIAL, SYSTEM_MATERIAL_DEFAULT, systemMaterialOff
} from '../../util/systemMaterialSetting';
import {
  COLOR_PRIMARY, COLOR_SURFACE, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK
} from '../../util/theme';
import { SLOT_CHAT_DARK, SLOT_CHAT_LIGHT } from '../../util/wallpaperSlot';
import { HdsSubDestination } from '../common/HdsSubDestination';
import { SteppedCapsuleSlider } from '../common/SteppedCapsuleSlider';
import {
  AP_CARD_RADIUS, AppearanceChatPreview, AppearanceColorPickerSheet, AppearanceColorRow,
  AppearanceConfirmSheet, AppearanceDivider, AppearanceSectionHeader, AppearanceSegmentBar,
  applyAppearanceHex, readWallpaperSlotState, useStickyAppearancePreview
} from './AppearanceShared';

const TEXT_SIZE_STEPS: number[] = [12, 14, 16, 18, 20, 22, 24];
const BUBBLE_RADIUS_STEPS: number[] = [0, 3, 6, 10, 14, 17, 20];
const PREVIEW_HEIGHT: number = 192;

@Builder
export function AppearanceBubblePageBuilder(): void {
  AppearanceBubblePage();
}

@Component
export struct AppearanceBubblePage {
  private scroller: Scroller = new Scroller();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp(KEY_WIDTH_BREAKPOINT) private widthBp: number = WIDTH_BP_SM;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;
  @StorageProp('screenHeightVp') private screenH: number = 780;

  @StorageProp(KEY_TEXT_SIZE) private textSize: number = 16;
  @StorageProp(KEY_BUBBLE_RADIUS) private bubbleRadius: number = 17;
  @StorageProp(KEY_BUBBLE_OUT_HEX) private outLight: string = '';
  @StorageProp(KEY_BUBBLE_OUT_HEX_DARK) private outDark: string = '';
  @StorageProp(KEY_BUBBLE_IN_HEX) private inLight: string = '';
  @StorageProp(KEY_BUBBLE_IN_HEX_DARK) private inDark: string = '';
  @StorageProp(KEY_BUBBLE_GLASS_ON) private bubbleGlassOn: boolean = BUBBLE_GLASS_ON_DEFAULT;
  @StorageProp(KEY_BUBBLE_GLASS_LEVEL) private bubbleGlassLevel: number = SURFACE_GLASS_LEVEL_DEFAULT;
  @StorageProp(KEY_SYSTEM_MATERIAL) private systemMaterialLevel: number = SYSTEM_MATERIAL_DEFAULT;
  @StorageProp(KEY_POWER_ACTIVE) private powerActive: boolean = false;

  @StorageProp(KEY_LOCAL_BG_EPOCH) @Watch('refreshPreviewWallpaper') private localBgEpoch: number = 0;
  @StorageProp(KEY_LOCAL_BG_LIGHT) @Watch('refreshPreviewWallpaper') private localBgLight: string = '';
  @StorageProp(KEY_LOCAL_BG_DARK) @Watch('refreshPreviewWallpaper') private localBgDark: string = '';
  @StorageProp(KEY_BG_PATTERN) private patternLight: number = BG_PATTERN_DEFAULT;
  @StorageProp(KEY_BG_PATTERN_DARK) private patternDark: number = BG_PATTERN_DEFAULT;
  @StorageProp(KEY_CHAT_DIM) private chatDim: number = 0;

  @State @Watch('refreshPreviewWallpaper') private previewDark: boolean = false;
  @State private previewBg: ChatBackgroundState = emptyChatBackground();
  @State private sheetOpen: boolean = false;
  @State private sheetKind: string = '';
  @State private pickerKey: string = KEY_BUBBLE_OUT_HEX;
  @State private pickerInitialHex: string = '#E1FFC7';
  @State private draftHex: string = '';

  aboutToAppear(): void {
    this.previewDark = this.appDark;
    this.refreshPreviewWallpaper();
  }

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private refreshPreviewWallpaper(): void {
    const slot: string = this.previewDark ? SLOT_CHAT_DARK : SLOT_CHAT_LIGHT;
    this.previewBg = readWallpaperSlotState(slot) ?? emptyChatBackground();
  }

  private keyFor(outgoing: boolean): string {
    if (outgoing) {
      return this.previewDark ? KEY_BUBBLE_OUT_HEX_DARK : KEY_BUBBLE_OUT_HEX;
    }
    return this.previewDark ? KEY_BUBBLE_IN_HEX_DARK : KEY_BUBBLE_IN_HEX;
  }

  private rawOf(key: string): string {
    switch (key) {
      case KEY_BUBBLE_OUT_HEX: return this.outLight;
      case KEY_BUBBLE_OUT_HEX_DARK: return this.outDark;
      case KEY_BUBBLE_IN_HEX: return this.inLight;
      default: return this.inDark;
    }
  }

  private displayHex(outgoing: boolean): string {
    const key: string = this.keyFor(outgoing);
    if (this.sheetOpen && this.sheetKind === 'picker' && this.pickerKey === key && this.draftHex !== '') {
      return this.draftHex;
    }
    return hexOrDefault(this.rawOf(key), defaultHexFor(key));
  }

  private hasCustomBubbleColors(): boolean {
    return this.outLight !== '' || this.outDark !== '' || this.inLight !== '' || this.inDark !== '';
  }

  private openPicker(key: string): void {
    this.pickerKey = key;
    this.pickerInitialHex = hexOrDefault(AppStorage.get<string>(key) ?? '', defaultHexFor(key));
    this.draftHex = '';
    this.sheetKind = 'picker';
    this.sheetOpen = true;
  }

  private openResetConfirm(): void {
    this.sheetKind = 'confirmReset';
    this.sheetOpen = true;
  }

  private resetAllBubbleColors(): void {
    for (const key of BUBBLE_HEX_KEYS) {
      setString(key, '');
    }
    recomputeAppearance();
    this.sheetOpen = false;
    this.sheetKind = '';
  }

  private isStickyPreview(): boolean {
    return useStickyAppearancePreview(this.screenW, this.screenH);
  }

  @Builder
  activeSheetBuilder() {
    if (this.sheetKind === 'confirmReset') {
      AppearanceConfirmSheet({
        title: $r('app.string.ap_bubbles_reset_confirm_title'),
        body: $r('app.string.ap_bubbles_reset_confirm_body'),
        confirmText: $r('app.string.ap_bubbles_reset_confirm_cta'),
        cancelText: $r('app.string.ap_bg_confirm_cancel'),
        destructive: true,
        accentColor: this.accent(),
        onConfirm: (): void => { this.resetAllBubbleColors(); },
        onCancel: (): void => {
          this.sheetOpen = false;
          this.sheetKind = '';
        }
      });
    } else {
      AppearanceColorPickerSheet({
        initialHex: this.pickerInitialHex,
        showReset: true,
        resetLabel: $r('app.string.ap_color_reset_item'),
        onChange: (hex: string): void => {
          this.draftHex = hex;
        },
        onPick: (hex: string): void => {
          applyAppearanceHex(this.pickerKey, hex);
          this.draftHex = '';
        },
        onCancel: (): void => {
          this.draftHex = '';
        },
        onReset: (): void => {
          applyAppearanceHex(this.pickerKey, '');
          this.draftHex = '';
        },
        onClose: (): void => {
          this.sheetOpen = false;
          this.sheetKind = '';
          this.draftHex = '';
        }
      });
    }
  }

  @Builder
  previewCard() {
    Column({ space: 12 }) {
      AppearanceSegmentBar({
        labels: [str('ap_mode_light_short'), str('ap_mode_dark_short')],
        selectedIndex: this.previewDark ? 1 : 0,
        accentColor: this.accent(),
        onSelect: (idx: number): void => { this.previewDark = idx === 1; }
      });

      AppearanceChatPreview({
        wallpaper: this.previewBg,
        patternStrength: this.previewDark ? this.patternDark : this.patternLight,
        dimAmount: this.chatDim,
        dark: this.previewDark,
        textSize: this.textSize,
        bubbleRadius: this.bubbleRadius,
        widthBp: this.widthBp,
        outHex: this.displayHex(true),
        inHex: this.displayHex(false),
        bubbleGlassOn: this.bubbleGlassOn,
        bubbleGlassLevel: this.bubbleGlassLevel,
        solidOnly: systemMaterialOff(this.systemMaterialLevel),
        powerActive: this.powerActive,
        previewW: Math.max(1, this.screenW - 52),
        previewH: PREVIEW_HEIGHT
      });
    }
    .width('100%')
    .padding(14)
    .backgroundColor(COLOR_SURFACE)
    .borderRadius(AP_CARD_RADIUS);
  }

  @Builder
  settingsBody() {
    Column({ space: 0 }) {
      if (!this.isStickyPreview()) {
        AppearanceSectionHeader({ title: $r('app.string.ap_section_preview') });
        this.previewCard();
      }

      AppearanceSectionHeader({ title: $r('app.string.chat_settings_text_size') });
      Column({ space: 8 }) {
        Row() {
          Text($r('app.string.chat_settings_text_size'))
            .fontSize(15)
            .fontColor(COLOR_TEXT_PRIMARY)
            .layoutWeight(1);
          Text(`${Math.round(this.textSize)} pt`)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.accent());
        }
        .width('100%');
        SteppedCapsuleSlider({
          values: TEXT_SIZE_STEPS,
          currentValue: this.textSize,
          accentColor: this.accent(),
          endKind: 'text',
          leftText: 'A',
          rightText: 'A',
          leftFontSize: 13,
          rightFontSize: 20,
          onSelect: (value: number): void => { setNumber(KEY_TEXT_SIZE, value); }
        });
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 14 })
      .backgroundColor(COLOR_SURFACE)
      .borderRadius(AP_CARD_RADIUS);

      AppearanceSectionHeader({ title: $r('app.string.chat_settings_corner') });
      Column({ space: 8 }) {
        Row() {
          Text($r('app.string.chat_settings_corner'))
            .fontSize(15)
            .fontColor(COLOR_TEXT_PRIMARY)
            .layoutWeight(1);
          Text(`${Math.round(this.bubbleRadius)} pt`)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.accent());
        }
        .width('100%');
        SteppedCapsuleSlider({
          values: BUBBLE_RADIUS_STEPS,
          currentValue: this.bubbleRadius,
          accentColor: this.accent(),
          endKind: 'corner',
          onSelect: (value: number): void => { setNumber(KEY_BUBBLE_RADIUS, value); }
        });
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 14 })
      .backgroundColor(COLOR_SURFACE)
      .borderRadius(AP_CARD_RADIUS);

      AppearanceSectionHeader({
        title: this.previewDark
          ? $r('app.string.ap_bubbles_colors_dark')
          : $r('app.string.ap_bubbles_colors_light')
      });
      Column() {
        AppearanceColorRow({
          label: $r('app.string.appearance_bubble_out'),
          hexText: this.displayHex(true),
          swatchHex: this.displayHex(true),
          onTap: (): void => { this.openPicker(this.keyFor(true)); }
        });
        AppearanceDivider();
        AppearanceColorRow({
          label: $r('app.string.appearance_bubble_in'),
          hexText: this.displayHex(false),
          swatchHex: this.displayHex(false),
          onTap: (): void => { this.openPicker(this.keyFor(false)); }
        });
        if (this.hasCustomBubbleColors()) {
          AppearanceDivider();
          Row() {
            Text($r('app.string.ap_bubbles_reset_colors'))
              .fontSize(15.5)
              .fontColor('#D93025');
          }
          .width('100%')
          .height(50)
          .padding({ left: 16, right: 16 })
          .alignItems(VerticalAlign.Center)
          .onClick((): void => { this.openResetConfirm(); });
        }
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
      title: this.langEpoch >= 0 ? $r('app.string.ap_bubbles_title') : '',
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
        preferType: adaptivePopupSheetPreferType(this.widthBp),
        enableHoverMode: true,
        showClose: false,
        dragBar: true,
        backgroundColor: COLOR_SURFACE,
        onDisappear: (): void => {
          this.sheetOpen = false;
          this.sheetKind = '';
          this.draftHex = '';
        }
      });
    }
  }
}
