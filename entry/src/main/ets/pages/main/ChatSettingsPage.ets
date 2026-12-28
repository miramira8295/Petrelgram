import { bundleManager } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { getTdClient } from '../../tdkit/Globals';
import { TdObject } from '../../tdkit/TdTypes';
import {
  EMOJI_PACK_EPOCH, KEY_APP_BG_STATE_DARK, KEY_APP_BG_STATE_LIGHT, KEY_BUBBLE_RADIUS,
  KEY_EMOJI_PACK, KEY_FORCE_SINGLE_COLUMN, KEY_LOCAL_BG_EPOCH, KEY_NIGHT_MODE, KEY_TEXT_SIZE,
  KEY_THREE_LINES, NIGHT_DARK, NIGHT_LIGHT, NIGHT_SYSTEM,
  setBoolean, setNightMode, setSystemMaterialLevel
} from '../../store/AppSettings';
import { emojiPackStore } from '../../services/EmojiPackStore';
import { EMOJI_PACK_APPLE, EMOJI_PACK_SYSTEM } from '../../util/emojiSpriteIndex';
import {
  APPEARANCE_EPOCH, KEY_ACCENT_CUSTOM_ON, KEY_ACCENT_HEX, KEY_ACCENT_HEX_DARK,
  KEY_BUBBLE_IN_HEX, KEY_BUBBLE_IN_HEX_DARK, KEY_BUBBLE_OUT_HEX, KEY_BUBBLE_OUT_HEX_DARK,
  activePrimaryHex, defaultHexFor, hexOrDefault
} from '../../util/appearance';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import {
  APP_ICON_DEFAULT, AppIconOption, IconEnabledState,
  appIconAvailable, appIconOptions, selectedIconName
} from '../../util/appIcon';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM,
  KEY_EDGE_BLUR_OTHER_TOP, KEY_EDGE_BLUR_TOP_ON,
  edgeBlurOtherBottomOn, edgeBlurOtherTopOn
} from '../../util/edgeBlurSetting';
import {
  HEIGHT_BP_LG, KEY_HEIGHT_BREAKPOINT, KEY_WIDTH_BREAKPOINT, KEY_WINDOW_PORTRAIT,
  WIDTH_BP_SM, isSplitByBreakpoint
} from '../../util/layoutBreakpoint';
import { KEY_SPLIT_UNIFIED_BG } from '../../util/localWallpaper';
import {
  THICKNESS_OFF, THICKNESS_REGULAR, THICKNESS_THICK, THICKNESS_THIN,
  THICKNESS_ULTRA_THICK, THICKNESS_ULTRA_THIN
} from '../../util/materialTuning';
import { EDGE_OVERLAY_VP, edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import { navigateToSetting } from '../../util/settingsNav';
import { str } from '../../util/strings';
import {
  KEY_SYSTEM_MATERIAL, SYSTEM_MATERIAL_APP_DEFAULT, SYSTEM_MATERIAL_DEFAULT,
  normalizeSystemMaterial
} from '../../util/systemMaterialSetting';
import {
  COLOR_PRIMARY, COLOR_SURFACE, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK
} from '../../util/theme';
import {
  SLOT_APP_DARK, SLOT_APP_LIGHT, SLOT_CHAT_DARK, SLOT_CHAT_LIGHT
} from '../../util/wallpaperSlot';
import { HdsSubDestination } from '../common/HdsSubDestination';
import { iconPreviewResourceOf } from './AppIconPicker';
import {
  AppearanceDivider, AppearanceNavRow, AppearanceToggleRow, AppearanceWallpaperRow,
  WallpaperThumbSpec, buildWallpaperThumbSpec, materialModeLabel,
  readWallpaperSlotState, wallpaperSlotSourceLabel
} from './AppearanceShared';

interface MaterialThicknessOption {
  label: string;
  value: number;
}

// Preserved for scripts/test-chat-chrome-material.mjs compiled-contract check.
const THICKNESS_OPTIONS: MaterialThicknessOption[] = [
  { label: str('material_thickness_off'), value: THICKNESS_OFF },
  { label: str('material_thickness_ultra_thin'), value: THICKNESS_ULTRA_THIN },
  { label: str('material_thickness_thin'), value: THICKNESS_THIN },
  { label: str('material_thickness_regular'), value: THICKNESS_REGULAR },
  { label: str('material_thickness_thick'), value: THICKNESS_THICK },
  { label: str('material_thickness_ultra_thick'), value: THICKNESS_ULTRA_THICK }
];

const TINT_OPTIONS: SelectOption[] = THICKNESS_OPTIONS.map(
  (option: MaterialThicknessOption): SelectOption => ({ value: option.label } as SelectOption));

const SYSTEM_MATERIAL_OPTIONS: SelectOption[] = [
  { value: str('material_app_default') }, ...TINT_OPTIONS
];

interface DisplayModeCardItem {
  value: string;
  labelKey: string;
}

const DISPLAY_MODE_ITEMS: DisplayModeCardItem[] = [
  { value: NIGHT_SYSTEM, labelKey: 'night_system' },
  { value: NIGHT_LIGHT, labelKey: 'ap_mode_light_short' },
  { value: NIGHT_DARK, labelKey: 'ap_mode_dark_short' }
];

@Builder
export function ChatSettingsPageBuilder(): void {
  ChatSettingsPage();
}

@Component
export struct ChatSettingsPage {
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  private scroller: Scroller = new Scroller();
  @State private blurViewH: number = 0;

  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) @Watch('rebuildWallpapers') private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp(KEY_WIDTH_BREAKPOINT) private widthBp: number = WIDTH_BP_SM;
  @StorageProp(KEY_HEIGHT_BREAKPOINT) private heightBp: number = HEIGHT_BP_LG;
  @StorageProp(KEY_WINDOW_PORTRAIT) private windowPortrait: boolean = false;

  @StorageProp(KEY_NIGHT_MODE) private nightMode: string = NIGHT_SYSTEM;
  @StorageProp(KEY_ACCENT_CUSTOM_ON) private accentCustomOn: boolean = false;
  @StorageProp(KEY_ACCENT_HEX) private accentLightHex: string = '';
  @StorageProp(KEY_ACCENT_HEX_DARK) private accentDarkHex: string = '';
  @StorageProp(KEY_SYSTEM_MATERIAL) systemMaterialLevel: number = SYSTEM_MATERIAL_DEFAULT;
  @StorageProp(KEY_TEXT_SIZE) private textSize: number = 16;
  @StorageProp(KEY_BUBBLE_RADIUS) private bubbleRadius: number = 17;
  @StorageProp(KEY_BUBBLE_OUT_HEX) private outLightHex: string = '';
  @StorageProp(KEY_BUBBLE_OUT_HEX_DARK) private outDarkHex: string = '';
  @StorageProp(KEY_BUBBLE_IN_HEX) private inLightHex: string = '';
  @StorageProp(KEY_BUBBLE_IN_HEX_DARK) private inDarkHex: string = '';
  @StorageProp(KEY_THREE_LINES) private threeLines: boolean = false;
  @StorageProp(KEY_EMOJI_PACK) private emojiPack: string = EMOJI_PACK_SYSTEM;
  @StorageProp(EMOJI_PACK_EPOCH) private emojiPackEpoch: number = 0;
  @StorageProp(KEY_FORCE_SINGLE_COLUMN) private forceSingleColumn: boolean = false;
  @StorageProp(KEY_SPLIT_UNIFIED_BG) private splitUnifiedBg: boolean = true;

  @StorageProp(KEY_APP_BG_STATE_LIGHT) @Watch('rebuildWallpapers') private appBgLight: string = '';
  @StorageProp(KEY_APP_BG_STATE_DARK) @Watch('rebuildWallpapers') private appBgDark: string = '';
  @StorageProp(KEY_LOCAL_BG_EPOCH) @Watch('rebuildWallpapers') private localBgEpoch: number = 0;

  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_TOP_ON) private edgeBlurTopOn: boolean = EDGE_BLUR_TOP_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) private edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_OTHER_TOP) private edgeBlurOtherTop: string = EDGE_BLUR_FOLLOW;
  @StorageProp(KEY_EDGE_BLUR_OTHER_BOTTOM) private edgeBlurOtherBottom: string = EDGE_BLUR_FOLLOW;

  @State private appThumb: WallpaperThumbSpec = buildWallpaperThumbSpec(null);
  @State private chatThumb: WallpaperThumbSpec = buildWallpaperThumbSpec(null);
  @State private appSourceLabel: string = '';
  @State private chatSourceLabel: string = '';
  @State private currentIconPreview: string = 'iconprev_default';

  private offDefaultBg: (() => void) | null = null;

  aboutToAppear(): void {
    this.rebuildWallpapers();
    this.loadCurrentIcon();
    this.offDefaultBg = getTdClient().onUpdate('updateDefaultBackground', (_u: TdObject): void => {
      this.rebuildWallpapers();
    });
  }

  aboutToDisappear(): void {
    if (this.offDefaultBg !== null) {
      this.offDefaultBg();
      this.offDefaultBg = null;
    }
  }

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private activeAccentHex(): string {
    if (this.appearanceEpoch < 0) {
      return activePrimaryHex();
    }
    if (!this.accentCustomOn) {
      return activePrimaryHex();
    }
    const raw: string = this.appDark ? this.accentDarkHex : this.accentLightHex;
    const key: string = this.appDark ? KEY_ACCENT_HEX_DARK : KEY_ACCENT_HEX;
    return hexOrDefault(raw, defaultHexFor(key));
  }

  private accentValueLabel(): string {
    if (!this.accentCustomOn) {
      return str('ap_accent_system_default');
    }
    return this.activeAccentHex();
  }

  private systemMaterialIndex(): number {
    return normalizeSystemMaterial(this.systemMaterialLevel) - SYSTEM_MATERIAL_APP_DEFAULT;
  }

  @Builder
  systemMaterialSelectRow() {
    Row({ space: 12 }) {
      Column({ space: 2 }) {
        Text(str('chat_settings_material_thickness')).fontSize(16).fontColor(COLOR_TEXT_PRIMARY);
        Text(str('chat_settings_material_thickness_sub')).fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
      }.alignItems(HorizontalAlign.Start).layoutWeight(1);
      Select(SYSTEM_MATERIAL_OPTIONS)
        .selected(this.systemMaterialIndex()).value(SYSTEM_MATERIAL_OPTIONS[this.systemMaterialIndex()].value)
        .font({ size: 15 }).fontColor(this.accent())
        .onSelect((index: number): void => {
          if (!Number.isInteger(index) || index < 0 || index >= SYSTEM_MATERIAL_OPTIONS.length) { return; }
          const level: number = index + SYSTEM_MATERIAL_APP_DEFAULT;
          if (level !== this.systemMaterialLevel) { setSystemMaterialLevel(level); }
        });
    }.width('100%').padding({ left: 16, right: 8, top: 10, bottom: 10 })
      .alignItems(VerticalAlign.Center);
  }

  private rebuildWallpapers(): void {
    const appSlot: string = this.appDark ? SLOT_APP_DARK : SLOT_APP_LIGHT;
    const chatSlot: string = this.appDark ? SLOT_CHAT_DARK : SLOT_CHAT_LIGHT;
    const appState = readWallpaperSlotState(appSlot);
    const chatState = readWallpaperSlotState(chatSlot);
    this.appThumb = buildWallpaperThumbSpec(appState);
    this.chatThumb = buildWallpaperThumbSpec(chatState);
    this.appSourceLabel = wallpaperSlotSourceLabel(appSlot, appState);
    this.chatSourceLabel = wallpaperSlotSourceLabel(chatSlot, chatState);
  }

  private loadCurrentIcon(): void {
    if (!appIconAvailable(deviceInfo.sdkApiVersion)) {
      return;
    }
    bundleManager.getAlternateIcons().then((infos: Array<bundleManager.AlternateIconInfo>): void => {
      const states: IconEnabledState[] = infos.map(
        (info: bundleManager.AlternateIconInfo): IconEnabledState => {
          return { name: info.iconName, enabled: info.enabled };
        });
      const name: string = selectedIconName(states);
      const hit: AppIconOption | undefined =
        appIconOptions().find((opt: AppIconOption): boolean => opt.name === name);
      this.currentIconPreview = hit !== undefined ? hit.preview : 'iconprev_default';
    }).catch((): void => {});
  }

  private canForceSingle(): boolean {
    return isSplitByBreakpoint(this.widthBp, this.heightBp, false, this.windowPortrait);
  }

  private splitUnifiedActive(): boolean {
    return this.splitUnifiedBg &&
      isSplitByBreakpoint(this.widthBp, this.heightBp, this.forceSingleColumn, this.windowPortrait);
  }

  private openSubPage(dest: string): void {
    navigateToSetting(dest, undefined, 'content');
  }

  private iconSupported(): boolean {
    return appIconAvailable(deviceInfo.sdkApiVersion);
  }

  private currentIconLabel(): string {
    const hit: AppIconOption | undefined =
      appIconOptions().find((opt: AppIconOption): boolean => opt.preview === this.currentIconPreview);
    return str(hit !== undefined ? hit.labelKey : 'app_icon_default');
  }

  private emojiPackValueLabel(): string {
    if (this.emojiPackEpoch >= 0 && this.emojiPack === EMOJI_PACK_APPLE && emojiPackStore.isActive()) {
      return str('ap_emoji_style_apple_short');
    }
    return str('ap_emoji_style_system_short');
  }

  private previewBubbleHex(outgoing: boolean, isDarkSide: boolean): string {
    if (outgoing) {
      const key: string = isDarkSide ? KEY_BUBBLE_OUT_HEX_DARK : KEY_BUBBLE_OUT_HEX;
      return hexOrDefault(isDarkSide ? this.outDarkHex : this.outLightHex, defaultHexFor(key));
    }
    const key: string = isDarkSide ? KEY_BUBBLE_IN_HEX_DARK : KEY_BUBBLE_IN_HEX;
    return hexOrDefault(isDarkSide ? this.inDarkHex : this.inLightHex, defaultHexFor(key));
  }

  @Builder
  overviewSectionHeader(title: ResourceStr, topPad: number = 22) {
    Text(title)
      .fontSize(13)
      .fontWeight(FontWeight.Medium)
      .fontColor(COLOR_TEXT_SECONDARY)
      .width('100%')
      .padding({ left: 22, right: 22, top: topPad, bottom: 8 });
  }

  @Builder
  displayModeHalf(isDarkSide: boolean) {
    Column({ space: 6 }) {
      Row({ space: 5 }) {
        Column()
          .width(14)
          .height(14)
          .borderRadius(4)
          .backgroundColor(isDarkSide ? '#3A4A5E' : '#DCE4EE');
        Column({ space: 3 }) {
          Row().width('72%').height(3.5).borderRadius(2)
            .backgroundColor(isDarkSide ? '#C4D2E2' : '#2C3A4A');
          Row().width('48%').height(3).borderRadius(2)
            .backgroundColor(isDarkSide ? '#6A7E96' : '#A9B6C4');
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1);
      }
      .width('100%');

      Column({ space: 5 }) {
        Row() {
          Row()
            .width('56%')
            .height(11)
            .borderRadius(5.5)
            .backgroundColor(this.previewBubbleHex(false, isDarkSide));
        }
        .width('100%')
        .justifyContent(FlexAlign.Start);

        Row() {
          Row()
            .width('64%')
            .height(12)
            .borderRadius(6)
            .backgroundColor(this.previewBubbleHex(true, isDarkSide));
        }
        .width('100%')
        .justifyContent(FlexAlign.End);
      }
      .width('100%');
    }
    .layoutWeight(1)
    .height('100%')
    .padding(9)
    .justifyContent(FlexAlign.SpaceBetween)
    .backgroundColor(isDarkSide ? '#17212B' : '#F4F6F9');
  }

  @Builder
  displayModeCard(item: DisplayModeCardItem) {
    Column({ space: 8 }) {
      Stack({ alignContent: Alignment.BottomEnd }) {
        if (item.value === NIGHT_SYSTEM) {
          Row() {
            this.displayModeHalf(false);
            this.displayModeHalf(true);
          }
          .width('100%')
          .height(111);
        } else if (item.value === NIGHT_LIGHT) {
          Row() {
            this.displayModeHalf(false);
          }
          .width('100%')
          .height(111);
        } else {
          Row() {
            this.displayModeHalf(true);
          }
          .width('100%')
          .height(111);
        }

        if (this.nightMode === item.value) {
          Stack({ alignContent: Alignment.Center }) {
            Circle({ width: 22, height: 22 }).fill(COLOR_SURFACE);
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
              .fontSize(20)
              .fontColor([this.accent()]);
          }
          .width(22)
          .height(22)
          .margin({ right: 8, bottom: 8 });
        }
      }
      .width('100%')
      .height(111)
      .borderRadius(16)
      .clip(true)
      .border({
        width: this.nightMode === item.value ? 2 : 0.8,
        color: this.nightMode === item.value ? this.accent() : $r('app.color.divider')
      });

      Text(str(item.labelKey))
        .fontSize(13.5)
        .fontWeight(this.nightMode === item.value ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.nightMode === item.value ? this.accent() : COLOR_TEXT_SECONDARY)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis });
    }
    .layoutWeight(1)
    .accessibilitySelected(this.nightMode === item.value)
    .onClick((): void => {
      if (this.nightMode !== item.value) {
        setNightMode(item.value);
      }
    });
  }

  build() {
    HdsSubDestination({
      title: this.langEpoch >= 0 ? $r('app.string.settings_chat') : '',
      scroller: this.scroller,
      onShown: (): void => {
        this.rebuildWallpapers();
        this.loadCurrentIcon();
      }
    }) {
      Scroll(this.scroller) {
        Column({ space: 0 }) {
          this.overviewSectionHeader($r('app.string.ap_display_mode'), 12);
          Row({ space: 10 }) {
            ForEach(DISPLAY_MODE_ITEMS, (item: DisplayModeCardItem) => {
              this.displayModeCard(item);
            }, (item: DisplayModeCardItem): string => item.value);
          }
          .width('100%')
          .padding({ left: 22, right: 22, top: 4, bottom: 6 });

          this.overviewSectionHeader($r('app.string.ap_section_interface'), 20);
          AppearanceNavRow({
            title: $r('app.string.appearance_accent'),
            valueText: this.accentValueLabel(),
            swatchColor: this.activeAccentHex(),
            showSwatch: true,
            iconSymbol: $r('sys.symbol.paintpalette'),
            iconTone: 'peach',
            dark: this.appDark,
            v8Overview: true,
            onTap: (): void => { this.openSubPage('AppearanceAccentPage'); }
          });
          AppearanceDivider({ insetLeft: 76 });
          AppearanceNavRow({
            title: $r('app.string.chat_settings_material_section'),
            valueText: materialModeLabel(this.systemMaterialLevel),
            iconSymbol: $r('sys.symbol.square_on_square_fill'),
            iconTone: 'indigo',
            dark: this.appDark,
            v8Overview: true,
            onTap: (): void => { this.openSubPage('AppearanceMaterialPage'); }
          });
          if (this.iconSupported()) {
            AppearanceDivider({ insetLeft: 76 });
            Row({ space: 14 }) {
              Image(iconPreviewResourceOf(this.currentIconPreview))
                .width(40)
                .height(40)
                .borderRadius(14)
                .border({ width: 0.6, color: '#22000000' })
                .draggable(false);
              Column({ space: 2 }) {
                Text($r('app.string.app_icon_title'))
                  .fontSize(16)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(COLOR_TEXT_PRIMARY)
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis });
                Text(this.currentIconLabel())
                  .fontSize(12.5)
                  .fontColor(COLOR_TEXT_SECONDARY)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis });
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start);
              SymbolGlyph($r('sys.symbol.chevron_right'))
                .fontSize(15)
                .fontColor([$r('app.color.icon_secondary')]);
            }
            .width('100%')
            .constraintSize({ minHeight: 59 })
            .padding({ left: 22, right: 20, top: 9, bottom: 9 })
            .alignItems(VerticalAlign.Center)
            .onClick((): void => { this.openSubPage('AppearanceIconPage'); });
          }
          if (this.canForceSingle()) {
            AppearanceDivider({ insetLeft: 22 });
            Row() {
              AppearanceToggleRow({
                title: $r('app.string.chat_settings_force_single'),
                subtitle: $r('app.string.chat_settings_force_single_sub'),
                isOn: this.forceSingleColumn,
                accentColor: this.accent(),
                onToggle: (v: boolean): void => { setBoolean(KEY_FORCE_SINGLE_COLUMN, v); }
              });
            }
            .width('100%')
            .padding({ left: 6, right: 6 });
          }

          this.overviewSectionHeader($r('app.string.ap_section_chats'), 22);
          AppearanceNavRow({
            title: $r('app.string.ap_bubbles_title'),
            subtitle: str('ap_bubbles_sub', Math.round(this.textSize), Math.round(this.bubbleRadius)),
            iconSymbol: $r('sys.symbol.message'),
            iconTone: 'sky',
            dark: this.appDark,
            v8Overview: true,
            onTap: (): void => { this.openSubPage('AppearanceBubblePage'); }
          });
          AppearanceDivider({ insetLeft: 76 });
          AppearanceNavRow({
            title: $r('app.string.ap_chat_list_title'),
            valueText: this.threeLines ? str('chat_settings_three_lines') : str('chat_settings_two_lines'),
            iconSymbol: $r('sys.symbol.list_bullet'),
            iconTone: 'mint',
            dark: this.appDark,
            v8Overview: true,
            onTap: (): void => { this.openSubPage('AppearanceChatListPage'); }
          });
          AppearanceDivider({ insetLeft: 76 });
          AppearanceNavRow({
            title: $r('app.string.ap_emoji_title'),
            valueText: this.emojiPackValueLabel(),
            iconSymbol: $r('sys.symbol.face_smiling'),
            iconTone: 'gold',
            dark: this.appDark,
            v8Overview: true,
            onTap: (): void => { this.openSubPage('AppearanceEmojiPage'); }
          });

          this.overviewSectionHeader($r('app.string.ap_section_background'), 22);
          AppearanceWallpaperRow({
            title: $r('app.string.ap_app_bg_title'),
            source: this.appSourceLabel,
            thumb: this.appThumb,
            onTap: (): void => { this.openSubPage('AppearanceAppBgPage'); }
          });
          AppearanceDivider({ insetLeft: 76 });
          if (this.splitUnifiedActive()) {
            Row({ space: 12 }) {
              SymbolGlyph($r('sys.symbol.rectangle_split_2x1'))
                .fontSize(20)
                .fontColor([COLOR_TEXT_SECONDARY]);
              Text($r('app.string.ap_split_unified_bg_note'))
                .fontSize(13)
                .fontColor(COLOR_TEXT_SECONDARY)
                .lineHeight(18)
                .layoutWeight(1);
            }
            .width('100%')
            .padding({ left: 22, right: 22, top: 14, bottom: 14 })
            .alignItems(VerticalAlign.Center);
          } else {
            AppearanceWallpaperRow({
              title: $r('app.string.ap_chat_bg_title'),
              source: this.chatSourceLabel,
              thumb: this.chatThumb,
              onTap: (): void => { this.openSubPage('AppearanceChatBgPage'); }
            });
          }
        }
        .width('100%')
        .padding({ top: Math.max(EDGE_OVERLAY_VP, this.topSafe + 56), bottom: this.bottomSafe + 28 });
      }
      .width('100%')
      .height('100%')
      .backgroundColor(COLOR_SURFACE)
      .scrollBar(BarState.Off)
      .clip(false)
      .edgeEffect(EdgeEffect.Spring)
      .onAreaChange((_o: Area, n: Area): void => { this.blurViewH = Number(n.height); })
      .attributeModifier(this.edgeBlur.bind(
        edgeBlurRadiusOf(
          edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop) ||
          edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)
        ),
        this.blurViewH,
        edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop),
        edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)
      ));
    }
  }
}
