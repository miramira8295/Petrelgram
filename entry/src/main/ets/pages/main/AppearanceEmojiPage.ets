import {
  EMOJI_PACK_EPOCH, KEY_BUBBLE_RADIUS, KEY_LOCAL_BG_EPOCH, KEY_TEXT_SIZE,
  RADIUS_DEFAULT, TEXT_SIZE_DEFAULT
} from '../../store/AppSettings';
import { ChatBackgroundState, emptyChatBackground } from '../../store/ChatBackgroundStore';
import {
  EMOJI_PACK_APPLE, EMOJI_PACK_SYSTEM
} from '../../util/emojiSpriteIndex';
import {
  EmojiPackStatusSnapshot, emojiPackStore
} from '../../services/EmojiPackStore';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { formatFileSize } from '../../util/formatFileSize';
import { EDGE_OVERLAY_VP } from '../../util/scrollEdgeBlur';
import { systemSlotColor } from '../../util/solidBackground';
import { str } from '../../util/strings';
import { showToast } from '../../util/toast';
import {
  COLOR_BUBBLE_IN, COLOR_BUBBLE_OUT, COLOR_PRIMARY, COLOR_SURFACE,
  COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY, KEY_APP_DARK, accentSoft, bubbleTextFor
} from '../../util/theme';
import { SLOT_CHAT_DARK, SLOT_CHAT_LIGHT } from '../../util/wallpaperSlot';
import { DrawnEmojiInlineText } from '../common/DrawnEmojiInlineText';
import { EmojiGlyphView } from '../common/EmojiGlyphView';
import { HdsSubDestination } from '../common/HdsSubDestination';
import {
  AP_CARD_RADIUS, AppearanceDivider, AppearanceSectionHeader,
  readWallpaperSlotState, useStickyAppearancePreview
} from './AppearanceShared';
import { WallpaperPreview } from './WallpaperPreview';

const PREVIEW_HEIGHT: number = 176;
const SAMPLE_EMOJIS: string[] = ['😀', '😂', '🥰', '🔥', '👍', '❤️'];

@Builder
export function AppearanceEmojiPageBuilder(): void {
  AppearanceEmojiPage();
}

@Component
export struct AppearanceEmojiPage {
  private scroller: Scroller = new Scroller();
  @StorageProp(LANGUAGE_EPOCH) private langEpoch: number = 0;
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  @StorageProp(EMOJI_PACK_EPOCH) private emojiPackEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp(KEY_LOCAL_BG_EPOCH) private localBgEpoch: number = 0;
  @StorageProp(KEY_TEXT_SIZE) private textSize: number = TEXT_SIZE_DEFAULT;
  @StorageProp(KEY_BUBBLE_RADIUS) private bubbleRadius: number = RADIUS_DEFAULT;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp('screenWidthVp') private screenW: number = 360;
  @StorageProp('screenHeightVp') private screenH: number = 780;

  @State private status: EmojiPackStatusSnapshot = emojiPackStore.getStatus();
  private unsubStatus: (() => void) | null = null;

  aboutToAppear(): void {
    this.status = emojiPackStore.getStatus();
    this.unsubStatus = emojiPackStore.subscribeStatus((): void => {
      this.status = emojiPackStore.getStatus();
    });
  }

  aboutToDisappear(): void {
    if (this.unsubStatus !== null) {
      this.unsubStatus();
      this.unsubStatus = null;
    }
  }

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private isStickyPreview(): boolean {
    return useStickyAppearancePreview(this.screenW, this.screenH);
  }

  private currentChatBg(): ChatBackgroundState {
    if (this.localBgEpoch < 0) {
      return emptyChatBackground();
    }
    const slot: string = this.appDark ? SLOT_CHAT_DARK : SLOT_CHAT_LIGHT;
    return readWallpaperSlotState(slot) ?? emptyChatBackground();
  }

  private hasChatBg(): boolean {
    const bg: ChatBackgroundState = this.currentChatBg();
    return bg.colors.length > 0 || bg.path !== '';
  }

  private isAppleActive(): boolean {
    return this.emojiPackEpoch >= 0 && this.status.activePack === EMOJI_PACK_APPLE && emojiPackStore.isActive();
  }

  private isBusy(): boolean {
    return this.status.phase === 'downloading' || this.status.phase === 'processing';
  }

  private appleSubtitle(): string {
    if (this.status.phase === 'downloading') {
      return str('ap_emoji_downloading_pct', this.status.progress);
    }
    if (this.status.phase === 'processing') {
      return str('ap_emoji_processing_pct', this.status.progress);
    }
    if (this.status.phase === 'failed') {
      return str('ap_emoji_download_failed', this.status.errorText);
    }
    if (this.status.installed) {
      return str('ap_emoji_apple_installed_sub', this.status.sourceVersion, formatFileSize(this.status.diskBytes));
    }
    return str('ap_emoji_apple_not_downloaded');
  }

  private onSelectSystem(): void {
    if (this.status.activePack === EMOJI_PACK_SYSTEM) { return; }
    emojiPackStore.setActivePack(EMOJI_PACK_SYSTEM);
  }

  private onTapAppleRow(): void {
    if (this.isBusy()) { return; }
    if (this.status.installed) {
      if (this.status.activePack !== EMOJI_PACK_APPLE) {
        emojiPackStore.setActivePack(EMOJI_PACK_APPLE);
      }
      return;
    }
    this.startDownload();
  }

  private startDownload(): void {
    emojiPackStore.downloadAndInstallApplePack().then((ok: boolean): void => {
      if (ok) {
        showToast($r('app.string.ap_emoji_download_done'));
      }
    }).catch((): void => {});
  }

  private confirmDeletePack(): void {
    this.getUIContext().showAlertDialog({
      title: $r('app.string.ap_emoji_delete_confirm_title'),
      message: $r('app.string.ap_emoji_delete_confirm_msg'),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: {
        value: $r('app.string.cancel'),
        action: (): void => {}
      },
      secondaryButton: {
        value: $r('app.string.delete'),
        fontColor: $r('app.color.editor_error'),
        action: (): void => {
          emojiPackStore.deleteApplePack();
          showToast($r('app.string.ap_emoji_deleted_toast'));
        }
      }
    });
  }

  @Builder
  emojiBubblePreview() {
    Stack() {
      if (this.hasChatBg()) {
        WallpaperPreview({
          wallpaper: this.currentChatBg(),
          patternStrength: 1,
          dimAmount: 0,
          dark: this.appDark,
          previewW: Math.max(1, this.screenW - 24),
          previewH: PREVIEW_HEIGHT,
          baseColor: systemSlotColor(this.appDark, false)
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

      Column({ space: 10 }) {
        // Incoming bubble
        Row() {
          Row() {
            if (this.isAppleActive()) {
              DrawnEmojiInlineText({
                content: str('ap_emoji_preview_in'),
                fontSize: Math.min(16, Math.max(14, this.textSize)),
                fontColor: bubbleTextFor(false),
                maxLines: 2,
                shrinkToFit: true,
                packEpoch: this.emojiPackEpoch,
                appearanceEpoch: this.appearanceEpoch
              });
            } else {
              Text($r('app.string.ap_emoji_preview_in'))
                .fontSize(Math.min(16, Math.max(14, this.textSize)))
                .fontColor(bubbleTextFor(false))
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis });
            }
          }
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .backgroundColor(COLOR_BUBBLE_IN)
          .borderRadius(Math.min(18, Math.max(8, this.bubbleRadius)))
          .constraintSize({ maxWidth: '84%' });
        }
        .width('100%')
        .justifyContent(FlexAlign.Start);

        // Outgoing bubble
        Row() {
          Row() {
            if (this.isAppleActive()) {
              DrawnEmojiInlineText({
                content: str('ap_emoji_preview_out'),
                fontSize: Math.min(16, Math.max(14, this.textSize)),
                fontColor: bubbleTextFor(true),
                maxLines: 2,
                shrinkToFit: true,
                packEpoch: this.emojiPackEpoch,
                appearanceEpoch: this.appearanceEpoch
              });
            } else {
              Text($r('app.string.ap_emoji_preview_out'))
                .fontSize(Math.min(16, Math.max(14, this.textSize)))
                .fontColor(bubbleTextFor(true))
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis });
            }
          }
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .backgroundColor(COLOR_BUBBLE_OUT)
          .borderRadius(Math.min(18, Math.max(8, this.bubbleRadius)))
          .constraintSize({ maxWidth: '84%' });
        }
        .width('100%')
        .justifyContent(FlexAlign.End);

        // Crisp 6-emoji glyph strip
        Row({ space: 10 }) {
          ForEach(SAMPLE_EMOJIS, (em: string) => {
            EmojiGlyphView({
              emoji: em,
              glyphSize: 24,
              boxSize: 28
            });
          }, (em: string): string => em);
        }
        .padding({ left: 14, right: 14, top: 5, bottom: 5 })
        .backgroundColor(this.appDark ? '#B3182533' : '#CCFFFFFF')
        .borderRadius(18)
        .alignItems(VerticalAlign.Center);
      }
      .width('100%')
      .height(PREVIEW_HEIGHT)
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .justifyContent(FlexAlign.SpaceBetween)
      .alignItems(HorizontalAlign.Center);
    }
    .width('100%')
    .height(PREVIEW_HEIGHT)
    .borderRadius(AP_CARD_RADIUS)
    .clip(true);
  }

  @Builder
  settingsBody() {
    Column({ space: 0 }) {
      if (!this.isStickyPreview()) {
        AppearanceSectionHeader({ title: $r('app.string.ap_section_preview') });
        this.emojiBubblePreview();
      }

      AppearanceSectionHeader({ title: $r('app.string.ap_emoji_section_style') });
      Column({ space: 0 }) {
        // Option 1: System Default
        Row({ space: 12 }) {
          Column({ space: 3 }) {
            Text($r('app.string.ap_emoji_style_system'))
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_TEXT_PRIMARY);
            Text($r('app.string.ap_emoji_style_system_sub'))
              .fontSize(13)
              .fontColor(COLOR_TEXT_SECONDARY)
              .lineHeight(18);
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start);

          if (!this.isAppleActive()) {
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
              .fontSize(22)
              .fontColor([this.accent()]);
          } else {
            SymbolGlyph($r('sys.symbol.circle'))
              .fontSize(22)
              .fontColor([$r('app.color.icon_secondary')]);
          }
        }
        .width('100%')
        .constraintSize({ minHeight: 62 })
        .padding({ left: 16, right: 16, top: 12, bottom: 12 })
        .alignItems(VerticalAlign.Center)
        .onClick((): void => { this.onSelectSystem(); });

        AppearanceDivider();

        // Option 2: Telegram Official (Apple Emoji)
        Column({ space: 8 }) {
          Row({ space: 12 }) {
            Column({ space: 3 }) {
              Text($r('app.string.ap_emoji_style_apple'))
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_TEXT_PRIMARY);
              Text(this.appleSubtitle())
                .fontSize(13)
                .fontColor(this.status.phase === 'failed' ? $r('app.color.editor_error') : COLOR_TEXT_SECONDARY)
                .lineHeight(18);
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start);

            if (this.isBusy()) {
              Text($r('app.string.cancel'))
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.accent())
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .backgroundColor(accentSoft())
                .borderRadius(16)
                .onClick((): void => { emojiPackStore.cancelDownload(); });
            } else if (this.status.installed) {
              if (this.isAppleActive()) {
                SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
                  .fontSize(22)
                  .fontColor([this.accent()]);
              } else {
                SymbolGlyph($r('sys.symbol.circle'))
                  .fontSize(22)
                  .fontColor([$r('app.color.icon_secondary')]);
              }
            } else {
              Text(this.status.phase === 'failed'
                ? $r('app.string.ap_emoji_retry') : $r('app.string.ap_emoji_download'))
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(Color.White)
                .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                .backgroundColor(this.accent())
                .borderRadius(16)
                .onClick((): void => { this.startDownload(); });
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center);

          if (this.isBusy()) {
            Progress({ value: this.status.progress, total: 100, type: ProgressType.Linear })
              .width('100%')
              .height(4)
              .color(this.accent())
              .backgroundColor($r('app.color.divider'));
          }
        }
        .width('100%')
        .constraintSize({ minHeight: 62 })
        .padding({ left: 16, right: 16, top: 12, bottom: 12 })
        .onClick((): void => { this.onTapAppleRow(); });
      }
      .width('100%')
      .backgroundColor(COLOR_SURFACE)
      .borderRadius(AP_CARD_RADIUS);

      if (this.status.installed && !this.isBusy()) {
        AppearanceSectionHeader({ title: $r('app.string.ap_emoji_section_storage') });
        Column({ space: 0 }) {
          Row({ space: 12 }) {
            Column({ space: 3 }) {
              Text($r('app.string.ap_emoji_storage_title'))
                .fontSize(15.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_TEXT_PRIMARY);
              Text(str('ap_emoji_storage_sub', this.status.glyphCount))
                .fontSize(12.5)
                .fontColor(COLOR_TEXT_SECONDARY);
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start);

            Text(formatFileSize(this.status.diskBytes))
              .fontSize(14)
              .fontColor(COLOR_TEXT_SECONDARY);
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 12, bottom: 12 })
          .alignItems(VerticalAlign.Center);

          AppearanceDivider();

          Row({ space: 10 }) {
            SymbolGlyph($r('sys.symbol.trash'))
              .fontSize(18)
              .fontColor([$r('app.color.editor_error')]);
            Text($r('app.string.ap_emoji_delete_pack'))
              .fontSize(15.5)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.editor_error'));
          }
          .width('100%')
          .constraintSize({ minHeight: 50 })
          .padding({ left: 16, right: 16, top: 12, bottom: 12 })
          .alignItems(VerticalAlign.Center)
          .onClick((): void => { this.confirmDeletePack(); });
        }
        .width('100%')
        .backgroundColor(COLOR_SURFACE)
        .borderRadius(AP_CARD_RADIUS);
      }

      Text($r('app.string.ap_emoji_footer_note'))
        .fontSize(12.5)
        .fontColor(COLOR_TEXT_SECONDARY)
        .lineHeight(18)
        .width('100%')
        .padding({ left: 14, right: 14, top: 12, bottom: 8 });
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
      title: this.langEpoch >= 0 ? $r('app.string.ap_emoji_title') : '',
      scroller: this.scroller,
      onShown: (): void => {
        this.status = emojiPackStore.getStatus();
      }
    }) {
      Column() {
        if (this.isStickyPreview()) {
          Column() {
            this.emojiBubblePreview();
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
