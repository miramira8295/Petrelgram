import {
  ChatBackgroundState, defaultChatBackgroundSnapshot, emptyChatBackground,
  localWallpaperState, parseSnapshot
} from '../../store/ChatBackgroundStore';
import { KEY_LOCAL_BG_DARK, KEY_LOCAL_BG_LIGHT } from '../../store/AppSettings';
import {
  defaultHexFor, hexOrDefault, recomputeAppearance
} from '../../util/appearance';
import {
  LIGHT_ADAPTIVE, LIGHT_EXQUISITE, LIGHT_GENTLE, LIGHT_SMOOTH,
  THICKNESS_OFF, THICKNESS_REGULAR, THICKNESS_THICK, THICKNESS_THIN,
  THICKNESS_ULTRA_THICK, THICKNESS_ULTRA_THIN
} from '../../util/materialTuning';
import {
  SYSTEM_MATERIAL_APP_DEFAULT, normalizeSystemMaterial
} from '../../util/systemMaterialSetting';
import { bubbleTintLevel, bubbleGlassFillFor } from '../../util/surfaceGlass';
import {
  COLOR_ICON_SECONDARY, COLOR_ON_PRIMARY, COLOR_PRIMARY, COLOR_SURFACE,
  COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY
} from '../../util/theme';
import { slotIsApp, slotIsDark, wallpaperSlotKeys } from '../../util/wallpaperSlot';
import { isUploadedWallpaperFile } from '../../util/localWallpaper';
import { textOn } from '../../util/colorMath';
import { scaledMsgTextSize } from '../../util/textScale';
import { systemSlotColor } from '../../util/solidBackground';
import { str } from '../../util/strings';
import { setString } from '../../store/AppSettings';
import { ColorPickerSheet } from '../common/ColorPickerSheet';
import { SettingIconTone, settingsToneBg, settingsToneFg } from './SettingsEntryRow';
import { WallpaperPreview } from './WallpaperPreview';

export const AP_CARD_RADIUS: number = 16;
export const AP_ROW_HEIGHT: number = 54;
export const AP_DIVIDER_COLOR: ResourceColor = $r('app.color.divider');

export const OPACITY_LEVEL_OPTIONS: number[] = [
  THICKNESS_ULTRA_THIN, THICKNESS_THIN, THICKNESS_REGULAR, THICKNESS_THICK, THICKNESS_ULTRA_THICK
];

export interface MaterialLightChoice {
  value: string;
  labelKey: string;
}

export const AP_LIGHT_CHOICES: MaterialLightChoice[] = [
  { value: LIGHT_SMOOTH, labelKey: 'material_light_smooth' },
  { value: LIGHT_GENTLE, labelKey: 'material_light_gentle' },
  { value: LIGHT_ADAPTIVE, labelKey: 'material_light_adaptive' },
  { value: LIGHT_EXQUISITE, labelKey: 'material_light_exquisite' }
];

export interface WallpaperThumbSpec {
  has: boolean;
  background: ChatBackgroundState;
  path: string;
  isPattern: boolean;
  angle: number;
  colors: [ResourceColor, number][];
}

export function readWallpaperSlotState(slot: string): ChatBackgroundState | null {
  if (slotIsApp(slot)) {
    return parseSnapshot(AppStorage.get<string>(wallpaperSlotKeys(slot).state) ?? '');
  }
  const local: string = AppStorage.get<string>(
    slotIsDark(slot) ? KEY_LOCAL_BG_DARK : KEY_LOCAL_BG_LIGHT) ?? '';
  if (local !== '') {
    return localWallpaperState(local);
  }
  const snap: ChatBackgroundState = defaultChatBackgroundSnapshot(slotIsDark(slot));
  return (snap.colors.length > 0 || snap.path !== '') ? snap : null;
}

export function buildWallpaperThumbSpec(st: ChatBackgroundState | null): WallpaperThumbSpec {
  if (st === null) {
    return {
      has: false,
      background: emptyChatBackground(),
      path: '',
      isPattern: false,
      angle: 180,
      colors: [[$r('app.color.surface_alt'), 0], [$r('app.color.surface_alt'), 1]]
    };
  }
  const cs: string[] = st.colors;
  let colors: [ResourceColor, number][];
  if (cs.length === 0) {
    colors = [[$r('app.color.surface_alt'), 0], [$r('app.color.surface_alt'), 1]];
  } else if (cs.length === 1) {
    colors = [[cs[0], 0], [cs[0], 1]];
  } else {
    const out: [ResourceColor, number][] = [];
    for (let i: number = 0; i < cs.length; i++) {
      out.push([cs[i], i / (cs.length - 1)]);
    }
    colors = out;
  }
  return {
    has: true,
    background: st,
    path: st.isPattern ? '' : st.path,
    isPattern: st.isPattern,
    angle: st.angle,
    colors
  };
}

export function wallpaperFileNameOf(path: string): string {
  const slash: number = Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\'));
  return slash >= 0 ? path.substring(slash + 1) : path;
}

export function wallpaperSlotSourceLabel(slot: string, st: ChatBackgroundState | null): string {
  if (!slotIsApp(slot)) {
    const local: string = AppStorage.get<string>(
      slotIsDark(slot) ? KEY_LOCAL_BG_DARK : KEY_LOCAL_BG_LIGHT) ?? '';
    if (local !== '') {
      return str('ap_bg_source_local');
    }
  }
  if (st === null || (st.colors.length === 0 && st.path === '')) {
    return str('ap_bg_source_system');
  }
  if (st.isPattern) {
    return str('ap_bg_source_pattern');
  }
  if (st.path !== '') {
    return isUploadedWallpaperFile(wallpaperFileNameOf(st.path))
      ? str('ap_bg_source_local')
      : str('ap_bg_source_photo');
  }
  if (st.colors.length === 1) {
    return str('ap_bg_source_solid');
  }
  return str('ap_bg_source_gradient');
}

export function useStickyAppearancePreview(screenW: number, screenH: number): boolean {
  return screenH >= 640 && screenW < 600 && screenH >= screenW;
}

export function opacityPercentForLevel(level: number): number {
  const safe: number = bubbleTintLevel(level);
  if (safe === THICKNESS_ULTRA_THIN) { return 60; }
  if (safe === THICKNESS_THIN) { return 70; }
  if (safe === THICKNESS_REGULAR) { return 80; }
  if (safe === THICKNESS_THICK) { return 90; }
  return 95;
}

export function opacityLabel(enabled: boolean, level: number): string {
  if (!enabled) {
    return str('ap_material_opacity_solid');
  }
  return str('ap_material_opacity_pct', opacityPercentForLevel(level));
}

export function materialModeKindOf(level: number): number {
  const normalized: number = normalizeSystemMaterial(level);
  if (normalized === THICKNESS_OFF) { return 0; }
  if (normalized === SYSTEM_MATERIAL_APP_DEFAULT) { return 1; }
  return 2;
}

export function materialModeLabel(level: number): string {
  const kind: number = materialModeKindOf(level);
  if (kind === 0) { return str('material_mode_solid'); }
  if (kind === 1) { return str('material_mode_balanced'); }
  return str('material_mode_immersive');
}

export function materialLightLabel(light: string): string {
  const hit: MaterialLightChoice | undefined =
    AP_LIGHT_CHOICES.find((c: MaterialLightChoice): boolean => c.value === light);
  return str(hit !== undefined ? hit.labelKey : 'material_light_adaptive');
}

export function bubbleRawHex(key: string): string {
  return AppStorage.get<string>(key) ?? '';
}

export function bubbleResolvedHex(key: string): string {
  return hexOrDefault(AppStorage.get<string>(key), defaultHexFor(key));
}

export function applyAppearanceHex(key: string, hex: string): void {
  setString(key, hex);
  recomputeAppearance();
}

export function thicknessNameOf(level: number): string {
  switch (level) {
    case THICKNESS_OFF: return str('material_thickness_off');
    case THICKNESS_ULTRA_THIN: return str('material_thickness_ultra_thin');
    case THICKNESS_THIN: return str('material_thickness_thin');
    case THICKNESS_THICK: return str('material_thickness_thick');
    case THICKNESS_ULTRA_THICK: return str('material_thickness_ultra_thick');
    default: return str('material_thickness_regular');
  }
}

@Component
export struct AppearanceSectionHeader {
  @Prop title: ResourceStr = '';

  build() {
    Text(this.title)
      .fontSize(13)
      .fontWeight(FontWeight.Medium)
      .fontColor(COLOR_TEXT_SECONDARY)
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 6 });
  }
}

@Component
export struct AppearanceDivider {
  @Prop insetLeft: number = 16;

  build() {
    Divider()
      .color(AP_DIVIDER_COLOR)
      .strokeWidth(0.6)
      .margin({ left: this.insetLeft, right: 16 });
  }
}

@Component
export struct AppearanceNavRow {
  @Prop title: ResourceStr = '';
  @Prop subtitle: ResourceStr = '';
  @Prop valueText: ResourceStr = '';
  @Prop swatchColor: ResourceColor = Color.Transparent;
  @Prop showSwatch: boolean = false;
  @Prop iconSymbol: Resource | undefined = undefined;
  @Prop iconTint: ResourceColor = COLOR_PRIMARY;
  @Prop iconTone: SettingIconTone | '' = '';
  @Prop dark: boolean = false;
  @Prop v8Overview: boolean = false;
  @Prop showChevron: boolean = true;
  @Prop enabledState: boolean = true;
  onTap: () => void = (): void => {};

  @Styles
  normalStyle() {
    .backgroundColor(Color.Transparent)
  }

  @Styles
  pressedStyle() {
    .backgroundColor($r('app.color.surface_alt'))
  }

  private tileBg(): ResourceColor {
    return this.iconTone !== '' ? settingsToneBg(this.iconTone as SettingIconTone, this.dark) : $r('app.color.surface_alt');
  }

  private tileFg(): ResourceColor {
    return this.iconTone !== '' ? settingsToneFg(this.iconTone as SettingIconTone, this.dark) : this.iconTint;
  }

  build() {
    Row({ space: this.v8Overview ? 14 : 12 }) {
      if (this.iconSymbol !== undefined) {
        Row() {
          SymbolGlyph(this.iconSymbol)
            .fontSize(this.v8Overview || this.iconTone !== '' ? 20 : 18)
            .fontColor([this.tileFg()]);
        }
        .width(this.v8Overview || this.iconTone !== '' ? 40 : 30)
        .height(this.v8Overview || this.iconTone !== '' ? 40 : 30)
        .borderRadius(this.v8Overview || this.iconTone !== '' ? 14 : 9)
        .backgroundColor(this.tileBg())
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center);
      }
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(16)
          .fontWeight(this.v8Overview ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        if (this.subtitle !== '') {
          Text(this.subtitle)
            .fontSize(12.5)
            .fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .justifyContent(FlexAlign.Center);

      if (this.showSwatch) {
        Column()
          .width(22)
          .height(22)
          .borderRadius(11)
          .backgroundColor(this.swatchColor)
          .border({ width: 0.8, color: '#24000000' });
      }
      if (this.valueText !== '') {
        Text(this.valueText)
          .fontSize(14)
          .fontColor(COLOR_TEXT_SECONDARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
      }
      if (this.showChevron) {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(15)
          .fontColor([COLOR_ICON_SECONDARY]);
      }
    }
    .width('100%')
    .constraintSize({ minHeight: this.v8Overview ? 59 : AP_ROW_HEIGHT })
    .padding({
      left: this.v8Overview ? 22 : 16,
      right: this.v8Overview ? 20 : 14,
      top: this.v8Overview ? 9 : 8,
      bottom: this.v8Overview ? 9 : 8
    })
    .alignItems(VerticalAlign.Center)
    .opacity(this.enabledState ? 1 : 0.45)
    .stateStyles({ normal: this.normalStyle, pressed: this.pressedStyle })
    .onClick((): void => {
      if (this.enabledState) {
        this.onTap();
      }
    });
  }
}

@Component
export struct AppearanceColorRow {
  @Prop label: ResourceStr = '';
  @Prop hexText: string = '';
  @Prop swatchHex: string = '#3390EC';
  onTap: () => void = (): void => {};

  build() {
    Row({ space: 12 }) {
      Text(this.label)
        .fontSize(16)
        .fontColor(COLOR_TEXT_PRIMARY)
        .layoutWeight(1)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis });
      Text(this.hexText)
        .fontSize(13.5)
        .fontColor(COLOR_TEXT_SECONDARY);
      Column()
        .width(26)
        .height(26)
        .borderRadius(13)
        .backgroundColor(this.swatchHex)
        .border({ width: 0.8, color: '#26000000' });
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(15)
        .fontColor([COLOR_ICON_SECONDARY]);
    }
    .width('100%')
    .constraintSize({ minHeight: 54 })
    .padding({ left: 16, right: 14, top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => { this.onTap(); });
  }
}

@Component
export struct AppearanceWallpaperRow {
  @Prop title: ResourceStr = '';
  @Prop source: string = '';
  @Prop thumb: WallpaperThumbSpec = buildWallpaperThumbSpec(null);
  onTap: () => void = (): void => {};

  build() {
    Row({ space: 14 }) {
      Stack() {
        Column()
          .width(40)
          .height(40)
          .borderRadius(14)
          .linearGradient({ angle: this.thumb.angle, colors: this.thumb.colors });
        if (this.thumb.path !== '') {
          Image(this.thumb.path.startsWith('/') ? `file://${this.thumb.path}` : this.thumb.path)
            .width(40)
            .height(40)
            .borderRadius(14)
            .objectFit(ImageFit.Cover)
            .draggable(false);
        }
      }
      .width(40)
      .height(40)
      .borderRadius(14)
      .clip(true)
      .border({ width: 0.7, color: '#24000000' });

      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        Text(this.source)
          .fontSize(12.5)
          .fontColor(COLOR_TEXT_SECONDARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start);

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(15)
        .fontColor([COLOR_ICON_SECONDARY]);
    }
    .width('100%')
    .constraintSize({ minHeight: 59 })
    .padding({ left: 22, right: 20, top: 9, bottom: 9 })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => { this.onTap(); });
  }
}

@Component
export struct AppearanceChatPreview {
  @Prop wallpaper: ChatBackgroundState = emptyChatBackground();
  @Prop patternStrength: number = 1;
  @Prop dimAmount: number = 0;
  @Prop dark: boolean = false;
  @Prop textSize: number = 16;
  @Prop bubbleRadius: number = 17;
  @Prop widthBp: number = 1;
  @Prop outHex: string = '#E1FFC7';
  @Prop inHex: string = '#FFFFFF';
  @Prop bubbleGlassOn: boolean = false;
  @Prop bubbleGlassLevel: number = THICKNESS_REGULAR;
  @Prop solidOnly: boolean = false;
  @Prop powerActive: boolean = false;
  @Prop previewW: number = 300;
  @Prop previewH: number = 188;

  private bubbleFill(outgoing: boolean): string {
    const base: string = outgoing ? this.outHex : this.inHex;
    if (this.solidOnly || this.powerActive || !this.bubbleGlassOn) {
      return base;
    }
    return bubbleGlassFillFor(base, this.bubbleGlassLevel);
  }

  private bubbleInk(outgoing: boolean): string {
    return textOn(outgoing ? this.outHex : this.inHex);
  }

  private bubbleMetaInk(outgoing: boolean): string {
    return this.bubbleInk(outgoing) === '#FFFFFF' ? '#B3FFFFFF' : '#80000000';
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      WallpaperPreview({
        wallpaper: this.wallpaper,
        patternStrength: this.patternStrength,
        dimAmount: this.dimAmount,
        dark: this.dark,
        previewW: Math.max(1, this.previewW),
        previewH: Math.max(1, this.previewH),
        baseColor: systemSlotColor(this.dark, false)
      });

      Column({ space: 8 }) {
        Row() {
          Text($r('app.string.ap_chat_preview_date'))
            .fontSize(11)
            .fontColor(Color.White)
            .padding({ left: 10, right: 10, top: 3, bottom: 3 })
            .borderRadius(10)
            .backgroundColor('#4D000000');
        }
        .width('100%')
        .justifyContent(FlexAlign.Center);

        Row() {
          Column({ space: 2 }) {
            Text($r('app.string.chat_settings_preview_in'))
              .fontSize(scaledMsgTextSize(this.textSize, this.widthBp))
              .fontColor(this.bubbleInk(false));
            Text('09:41')
              .fontSize(10.5)
              .fontColor(this.bubbleMetaInk(false));
          }
          .alignItems(HorizontalAlign.End)
          .padding({ left: 12, right: 12, top: 7, bottom: 6 })
          .backgroundColor(this.bubbleFill(false))
          .borderRadius(this.bubbleRadius);
        }
        .width('100%')
        .justifyContent(FlexAlign.Start);

        Row() {
          Column({ space: 2 }) {
            Text($r('app.string.chat_settings_preview_out'))
              .fontSize(scaledMsgTextSize(this.textSize, this.widthBp))
              .fontColor(this.bubbleInk(true));
            Row({ space: 3 }) {
              Text('09:42')
                .fontSize(10.5)
                .fontColor(this.bubbleMetaInk(true));
              SymbolGlyph($r('sys.symbol.checkmark'))
                .fontSize(11)
                .fontColor([this.bubbleMetaInk(true)]);
            }
            .alignItems(VerticalAlign.Center);
          }
          .alignItems(HorizontalAlign.End)
          .padding({ left: 12, right: 12, top: 7, bottom: 6 })
          .backgroundColor(this.bubbleFill(true))
          .borderRadius(this.bubbleRadius);
        }
        .width('100%')
        .justifyContent(FlexAlign.End);
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 10, bottom: 10 })
      .justifyContent(FlexAlign.Center)
      .hitTestBehavior(HitTestMode.None);
    }
    .width('100%')
    .height(this.previewH)
    .borderRadius(14)
    .clip(true);
  }
}

@Component
export struct AppearanceToggleRow {
  @Prop title: ResourceStr = '';
  @Prop subtitle: ResourceStr = '';
  @Prop isOn: boolean = false;
  @Prop accentColor: ResourceColor = COLOR_PRIMARY;
  @Prop enabledState: boolean = true;
  onToggle: (value: boolean) => void = (): void => {};

  @Styles
  normalStyle() {
    .backgroundColor(Color.Transparent)
  }

  @Styles
  pressedStyle() {
    .backgroundColor($r('app.color.surface_alt'))
  }

  build() {
    Row({ space: 12 }) {
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(16)
          .fontColor(COLOR_TEXT_PRIMARY);
        if (this.subtitle !== '') {
          Text(this.subtitle)
            .fontSize(12.5)
            .fontColor(COLOR_TEXT_SECONDARY)
            .lineHeight(17);
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .justifyContent(FlexAlign.Center)
      .onClick((): void => {
        if (this.enabledState) {
          this.onToggle(!this.isOn);
        }
      });

      Toggle({ type: ToggleType.Switch, isOn: this.isOn })
        .selectedColor(this.accentColor)
        .enabled(this.enabledState)
        .onChange((value: boolean): void => {
          if (this.enabledState && value !== this.isOn) {
            this.onToggle(value);
          }
        });
    }
    .width('100%')
    .constraintSize({ minHeight: AP_ROW_HEIGHT + 4 })
    .padding({ left: 16, right: 14, top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    .opacity(this.enabledState ? 1 : 0.45)
    .stateStyles({ normal: this.normalStyle, pressed: this.pressedStyle });
  }
}

@Component
export struct AppearanceSegmentBar {
  @Prop labels: string[] = [];
  @Prop selectedIndex: number = 0;
  @Prop accentColor: ResourceColor = COLOR_PRIMARY;
  onSelect: (index: number) => void = (): void => {};

  build() {
    Row({ space: 4 }) {
      ForEach(this.labels, (label: string, idx: number) => {
        Text(label)
          .fontSize(13.5)
          .fontWeight(this.selectedIndex === idx ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.selectedIndex === idx ? COLOR_TEXT_PRIMARY : COLOR_TEXT_SECONDARY)
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .height(38)
          .borderRadius(19)
          .backgroundColor(this.selectedIndex === idx ? COLOR_SURFACE : Color.Transparent)
          .shadow(this.selectedIndex === idx
            ? { radius: 4, color: '#14000000', offsetX: 0, offsetY: 1 }
            : { radius: 0, color: Color.Transparent })
          .accessibilitySelected(this.selectedIndex === idx)
          .onClick((): void => {
            if (idx !== this.selectedIndex) {
              this.onSelect(idx);
            }
          });
      }, (_label: string, idx: number): string => `seg_${idx}`);
    }
    .width('100%')
    .padding(3)
    .borderRadius(22)
    .backgroundColor($r('app.color.surface_alt'));
  }
}

@Component
export struct AppearanceOpacitySheet {
  @Prop title: ResourceStr = '';
  @Prop enabledValue: boolean = false;
  @Prop levelValue: number = THICKNESS_REGULAR;
  @Prop accentColor: ResourceColor = COLOR_PRIMARY;
  onSelectSolid: () => void = (): void => {};
  onSelectLevel: (level: number) => void = (): void => {};
  onClose: () => void = (): void => {};

  build() {
    Column({ space: 6 }) {
      Text(this.title)
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(COLOR_TEXT_PRIMARY)
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 2 });
      Text(str('ap_material_opacity_sub'))
        .fontSize(12.5)
        .fontColor(COLOR_TEXT_SECONDARY)
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 8 });

      Column() {
        Row({ space: 12 }) {
          Text(str('ap_material_opacity_solid'))
            .fontSize(16)
            .fontColor(COLOR_TEXT_PRIMARY)
            .layoutWeight(1);
          if (!this.enabledValue) {
            SymbolGlyph($r('sys.symbol.checkmark'))
              .fontSize(18)
              .fontColor([this.accentColor]);
          }
        }
        .width('100%')
        .height(50)
        .padding({ left: 16, right: 16 })
        .onClick((): void => {
          this.onSelectSolid();
          this.onClose();
        });

        ForEach(OPACITY_LEVEL_OPTIONS, (level: number) => {
          Divider().color(AP_DIVIDER_COLOR).strokeWidth(0.6).margin({ left: 16, right: 16 });
          Row({ space: 12 }) {
            Text(thicknessNameOf(level))
              .fontSize(16)
              .fontColor(COLOR_TEXT_PRIMARY)
              .layoutWeight(1);
            Text(str('ap_material_opacity_pct', opacityPercentForLevel(level)))
              .fontSize(14)
              .fontColor(COLOR_TEXT_SECONDARY);
            if (this.enabledValue && bubbleTintLevel(this.levelValue) === level) {
              SymbolGlyph($r('sys.symbol.checkmark'))
                .fontSize(18)
                .fontColor([this.accentColor]);
            }
          }
          .width('100%')
          .height(50)
          .padding({ left: 16, right: 16 })
          .onClick((): void => {
            this.onSelectLevel(level);
            this.onClose();
          });
        }, (level: number): string => `op_${level}`);
      }
      .width('100%')
      .backgroundColor($r('app.color.page_bg'))
      .borderRadius(14);
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: 24 });
  }
}

@Component
export struct AppearanceLightSheet {
  @Prop title: ResourceStr = '';
  @Prop currentValue: string = LIGHT_ADAPTIVE;
  @Prop accentColor: ResourceColor = COLOR_PRIMARY;
  onSelect: (value: string) => void = (): void => {};
  onClose: () => void = (): void => {};

  build() {
    Column({ space: 10 }) {
      Text(this.title)
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(COLOR_TEXT_PRIMARY)
        .width('100%')
        .padding({ left: 4, right: 4, top: 8 });
      Column() {
        ForEach(AP_LIGHT_CHOICES, (item: MaterialLightChoice, idx: number) => {
          if (idx > 0) {
            Divider().color(AP_DIVIDER_COLOR).strokeWidth(0.6).margin({ left: 16, right: 16 });
          }
          Row({ space: 12 }) {
            Text(str(item.labelKey))
              .fontSize(16)
              .fontColor(COLOR_TEXT_PRIMARY)
              .layoutWeight(1);
            if (this.currentValue === item.value) {
              SymbolGlyph($r('sys.symbol.checkmark'))
                .fontSize(18)
                .fontColor([this.accentColor]);
            }
          }
          .width('100%')
          .height(50)
          .padding({ left: 16, right: 16 })
          .onClick((): void => {
            this.onSelect(item.value);
            this.onClose();
          });
        }, (item: MaterialLightChoice): string => item.value);
      }
      .width('100%')
      .backgroundColor($r('app.color.page_bg'))
      .borderRadius(14);
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: 24 });
  }
}

@Component
export struct AppearanceConfirmSheet {
  @Prop title: ResourceStr = '';
  @Prop body: ResourceStr = '';
  @Prop confirmText: ResourceStr = '';
  @Prop cancelText: ResourceStr = '';
  @Prop destructive: boolean = false;
  @Prop accentColor: ResourceColor = COLOR_PRIMARY;
  onConfirm: () => void = (): void => {};
  onCancel: () => void = (): void => {};

  build() {
    Column({ space: 14 }) {
      Text(this.title)
        .fontSize(18)
        .fontWeight(FontWeight.Medium)
        .fontColor(COLOR_TEXT_PRIMARY)
        .width('100%');
      Text(this.body)
        .fontSize(14)
        .fontColor(COLOR_TEXT_SECONDARY)
        .lineHeight(20)
        .width('100%');
      Row({ space: 10 }) {
        Button(this.cancelText, { type: ButtonType.Capsule })
          .layoutWeight(1)
          .height(44)
          .fontSize(15)
          .fontColor(COLOR_TEXT_PRIMARY)
          .backgroundColor($r('app.color.surface_alt'))
          .onClick((): void => { this.onCancel(); });
        Button(this.confirmText, { type: ButtonType.Capsule })
          .layoutWeight(1)
          .height(44)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.destructive ? Color.White : COLOR_ON_PRIMARY)
          .backgroundColor(this.destructive ? '#D93025' : this.accentColor)
          .onClick((): void => { this.onConfirm(); });
      }
      .width('100%')
      .padding({ top: 4 });
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 14, bottom: 28 })
    .backgroundColor(COLOR_SURFACE);
  }
}

@Component
export struct AppearanceColorPickerSheet {
  @Prop initialHex: string = '#3390EC';
  @Prop showReset: boolean = false;
  @Prop resetLabel: ResourceStr = '';
  onChange: (hex: string) => void = (): void => {};
  onPick: (hex: string) => void = (): void => {};
  onCancel: () => void = (): void => {};
  onReset: () => void = (): void => {};
  onClose: () => void = (): void => {};

  build() {
    Column({ space: 0 }) {
      ColorPickerSheet({
        initialHex: this.initialHex,
        onChange: this.onChange,
        onPick: this.onPick,
        onCancel: this.onCancel,
        onClose: this.onClose
      });
      if (this.showReset) {
        Divider().color(AP_DIVIDER_COLOR).strokeWidth(0.6).margin({ left: 16, right: 16 });
        Row() {
          Text(this.resetLabel !== '' ? this.resetLabel : str('ap_color_reset_item'))
            .fontSize(15)
            .fontColor('#D93025');
        }
        .width('100%')
        .height(48)
        .justifyContent(FlexAlign.Center)
        .onClick((): void => {
          this.onReset();
          this.onClose();
        });
      }
    }
    .width('100%')
    .backgroundColor(COLOR_SURFACE);
  }
}
