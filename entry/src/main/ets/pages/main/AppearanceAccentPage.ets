import { setBoolean } from '../../store/AppSettings';
import {
  APPEARANCE_EPOCH, KEY_ACCENT_CUSTOM_ON, KEY_ACCENT_HEX, KEY_ACCENT_HEX_DARK,
  KEY_STATUS_FOLLOW_TITLE, activePrimaryHex, defaultHexFor, hexOrDefault, recomputeAppearance
} from '../../util/appearance';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { adaptivePopupSheetPreferTypeByWidth } from '../../util/adaptiveSheet';
import { textOn } from '../../util/colorMath';
import { EDGE_OVERLAY_VP } from '../../util/scrollEdgeBlur';
import { navigateToSetting } from '../../util/settingsNav';
import { str } from '../../util/strings';
import {
  COLOR_PRIMARY, COLOR_SURFACE, COLOR_TEXT_SECONDARY, KEY_APP_DARK
} from '../../util/theme';
import { HdsSubDestination } from '../common/HdsSubDestination';
import {
  AP_CARD_RADIUS, AppearanceColorPickerSheet, AppearanceColorRow, AppearanceDivider,
  AppearanceNavRow, AppearanceSectionHeader, AppearanceToggleRow, applyAppearanceHex,
  useStickyAppearancePreview
} from './AppearanceShared';

@Builder
export function AppearanceAccentPageBuilder(): void {
  AppearanceAccentPage();
}

@Component
export struct AppearanceAccentPage {
  private scroller: Scroller = new Scroller();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;
  @StorageProp('screenHeightVp') private screenH: number = 780;

  @StorageProp(KEY_ACCENT_CUSTOM_ON) private accentCustomOn: boolean = false;
  @StorageProp(KEY_ACCENT_HEX) private hexLight: string = '';
  @StorageProp(KEY_ACCENT_HEX_DARK) private hexDark: string = '';
  @StorageProp(KEY_STATUS_FOLLOW_TITLE) private statusFollowTitle: boolean = false;

  @State private pickerOpen: boolean = false;
  @State private pickerKey: string = KEY_ACCENT_HEX;
  @State private pickerInitialHex: string = '#3390EC';
  @State private draftHex: string = '';

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private previewIsDark(): boolean {
    if (this.pickerOpen && this.draftHex !== '') {
      return this.pickerKey === KEY_ACCENT_HEX_DARK;
    }
    return this.appDark;
  }

  private previewAccentHex(): string {
    if (this.appearanceEpoch < 0) {
      return activePrimaryHex();
    }
    if (this.pickerOpen && this.draftHex !== '') {
      return this.draftHex;
    }
    return this.accentCustomOn
      ? hexOrDefault(this.appDark ? this.hexDark : this.hexLight,
        defaultHexFor(this.appDark ? KEY_ACCENT_HEX_DARK : KEY_ACCENT_HEX))
      : activePrimaryHex();
  }

  private statusBarInk(): string {
    if (this.statusFollowTitle) {
      return this.previewAccentHex();
    }
    return this.previewIsDark() ? '#FFFFFF' : '#000000';
  }

  private hexValue(key: string): string {
    return key === KEY_ACCENT_HEX ? this.hexLight : this.hexDark;
  }

  private resolvedHex(key: string): string {
    if (this.pickerOpen && this.pickerKey === key && this.draftHex !== '') {
      return this.draftHex;
    }
    return hexOrDefault(this.hexValue(key), defaultHexFor(key));
  }

  private openPicker(key: string): void {
    this.pickerKey = key;
    this.pickerInitialHex = hexOrDefault(AppStorage.get<string>(key) ?? '', defaultHexFor(key));
    this.draftHex = '';
    this.pickerOpen = true;
  }

  private setCustomOn(value: boolean): void {
    setBoolean(KEY_ACCENT_CUSTOM_ON, value);
    recomputeAppearance();
  }

  private isStickyPreview(): boolean {
    return useStickyAppearancePreview(this.screenW, this.screenH);
  }

  @Builder
  pickerSheet() {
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
        this.pickerOpen = false;
        this.draftHex = '';
      }
    });
  }

  @Builder
  headerPreviewCard() {
    Column({ space: 12 }) {
      // Simulated status bar
      Row() {
        Text('09:42')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.statusBarInk());
        Blank();
        Row({ space: 5 }) {
          SymbolGlyph($r('sys.symbol.wifi'))
            .fontSize(12)
            .fontColor([this.statusBarInk()]);
          SymbolGlyph($r('sys.symbol.battery_fill'))
            .fontSize(13)
            .fontColor([this.statusBarInk()]);
        }
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 10 });

      // Simulated home header bar
      Row({ space: 10 }) {
        Column()
          .width(36)
          .height(36)
          .borderRadius(12)
          .backgroundColor(this.previewAccentHex());
        Column({ space: 2 }) {
          Text(str('app_name'))
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.previewAccentHex());
          Text(this.accentCustomOn || (this.pickerOpen && this.draftHex !== '')
            ? this.previewAccentHex()
            : str('ap_accent_system_default'))
            .fontSize(11.5)
            .fontColor(this.previewIsDark() ? '#9CB0C4' : COLOR_TEXT_SECONDARY);
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1);
        Row() {
          SymbolGlyph($r('sys.symbol.plus'))
            .fontSize(16)
            .fontColor([textOn(this.previewAccentHex())]);
        }
        .width(32)
        .height(32)
        .borderRadius(16)
        .backgroundColor(this.previewAccentHex())
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center);
      }
      .width('100%')
      .padding({ left: 14, right: 14, bottom: 16 });
    }
    .width('100%')
    .backgroundColor(this.previewIsDark() ? '#17212B' : '#FFFFFF')
    .borderRadius(AP_CARD_RADIUS)
    .border({ width: 0.7, color: $r('app.color.divider') });
  }

  @Builder
  settingsBody() {
    Column({ space: 0 }) {
      if (!this.isStickyPreview()) {
        AppearanceSectionHeader({ title: $r('app.string.ap_section_preview') });
        this.headerPreviewCard();
      }

      AppearanceSectionHeader({ title: $r('app.string.appearance_accent') });
      Column() {
        AppearanceToggleRow({
          title: $r('app.string.appearance_accent_custom'),
          subtitle: $r('app.string.appearance_accent_sub'),
          isOn: this.accentCustomOn,
          accentColor: this.accent(),
          onToggle: (value: boolean): void => { this.setCustomOn(value); }
        });
        if (this.accentCustomOn) {
          AppearanceDivider();
          AppearanceColorRow({
            label: $r('app.string.appearance_mode_light'),
            hexText: this.resolvedHex(KEY_ACCENT_HEX),
            swatchHex: this.resolvedHex(KEY_ACCENT_HEX),
            onTap: (): void => { this.openPicker(KEY_ACCENT_HEX); }
          });
          AppearanceDivider();
          AppearanceColorRow({
            label: $r('app.string.appearance_mode_dark'),
            hexText: this.resolvedHex(KEY_ACCENT_HEX_DARK),
            swatchHex: this.resolvedHex(KEY_ACCENT_HEX_DARK),
            onTap: (): void => { this.openPicker(KEY_ACCENT_HEX_DARK); }
          });
        }
        AppearanceDivider();
        AppearanceToggleRow({
          title: $r('app.string.ap_accent_status_use'),
          subtitle: $r('app.string.ap_accent_status_use_sub'),
          isOn: this.statusFollowTitle,
          accentColor: this.accent(),
          onToggle: (value: boolean): void => {
            setBoolean(KEY_STATUS_FOLLOW_TITLE, value);
            recomputeAppearance();
          }
        });
      }
      .width('100%')
      .backgroundColor(COLOR_SURFACE)
      .borderRadius(AP_CARD_RADIUS);

      AppearanceSectionHeader({ title: $r('app.string.ap_account_colors_title') });
      Column() {
        AppearanceNavRow({
          title: $r('app.string.ap_account_colors_title'),
          subtitle: $r('app.string.ap_accent_account_link_sub'),
          iconSymbol: $r('sys.symbol.person'),
          iconTint: this.accent(),
          onTap: (): void => { navigateToSetting('AccountColorsPage', undefined, 'content'); }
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
      title: this.langEpoch >= 0 ? $r('app.string.appearance_accent') : '',
      scroller: this.scroller
    }) {
      Column() {
        if (this.isStickyPreview()) {
          Column() {
            this.headerPreviewCard();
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
      .bindSheet($$this.pickerOpen, this.pickerSheet(), {
        height: SheetSize.FIT_CONTENT,
        preferType: adaptivePopupSheetPreferTypeByWidth(this.screenW),
        enableHoverMode: true,
        showClose: false,
        dragBar: true,
        backgroundColor: COLOR_SURFACE,
        onDisappear: (): void => {
          this.pickerOpen = false;
          this.draftHex = '';
        }
      });
    }
  }
}
