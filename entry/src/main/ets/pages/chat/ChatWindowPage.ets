import {
  KEY_WIN_BOTTOM_SAFE, KEY_WIN_CHAT_ID, KEY_WIN_HEIGHT_BP, KEY_WIN_KEYBOARD_H,
  KEY_WIN_PORTRAIT, KEY_WIN_SCREEN_H, KEY_WIN_SCREEN_W, KEY_WIN_TOP_SAFE, KEY_WIN_WIDTH_BP
} from '../../chatwindowability/ChatWindowAbility';
import { HEIGHT_BP_LG, WIDTH_BP_SM } from '../../util/layoutBreakpoint';
import { ChatPage } from './ChatPage';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { MATERIAL_EPOCH } from '../../util/overlayMaterial';
import { KEY_APP_DARK } from '../../util/theme';
import {
  BG_PATTERN_DEFAULT, KEY_AUTOPLAY_MUTED,
  KEY_BG_PATTERN, KEY_BG_PATTERN_DARK, KEY_CHAT_DIM, KEY_CHAT_DIM_LIGHT,
  KEY_LOCAL_BG_EPOCH, KEY_POWER_ACTIVE, KEY_POWER_AUTOPLAY_VIDEO,
  KEY_POWER_CHAT_EFFECTS, KEY_POWER_EMOJI,
  KEY_POWER_EMOJI_REACTIONS, KEY_POWER_PARTICLES, KEY_REDUCE_ANIM,
  KEY_SEND_BY_ENTER, KEY_TRANSLATE_CHATS
} from '../../store/AppSettings';
import { KEY_DEBUG_LIST_CACHED, LIST_CACHED_COUNT_DEFAULT } from '../../util/debugListPerf';
import { HdsNavigation } from '@kit.UIDesignKit';
import { common } from '@kit.AbilityKit';

// 应用内多窗（全景多窗 / 分屏同屏双开）独立会话窗口宿主页。
// 窗口尺寸、断点、安全区与键盘高度全部读取本窗口专属 LocalStorage，
// 与 EntryAbility 主窗口的 AppStorage 彻底隔离，两个窗口同时开合/弹键盘互不干扰。
@Entry({ useSharedStorage: true })
@Component
struct ChatWindowPage {
  @LocalStorageProp(KEY_WIN_CHAT_ID) @Watch('onWinChatIdChanged') winChatId: number = 0;
  @LocalStorageProp(KEY_WIN_SCREEN_W) winScreenW: number = 390;
  @LocalStorageProp(KEY_WIN_SCREEN_H) winScreenH: number = 780;
  @LocalStorageProp(KEY_WIN_WIDTH_BP) winWidthBp: number = WIDTH_BP_SM;
  @LocalStorageProp(KEY_WIN_HEIGHT_BP) winHeightBp: number = HEIGHT_BP_LG;
  @LocalStorageProp(KEY_WIN_PORTRAIT) winPortrait: boolean = true;
  @LocalStorageProp(KEY_WIN_TOP_SAFE) winTopSafe: number = 0;
  @LocalStorageProp(KEY_WIN_BOTTOM_SAFE) winBottomSafe: number = 0;
  @LocalStorageProp(KEY_WIN_KEYBOARD_H) winKeyboardH: number = 0;

  // 全局主题、语言与性能开关为只读偏好，允许跨窗口共享。
  @StorageProp(APPEARANCE_EPOCH) appearanceEpoch: number = 0;
  @StorageProp(MATERIAL_EPOCH) materialEpoch: number = 0;
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) appDark: boolean = false;
  @StorageProp(KEY_LOCAL_BG_EPOCH) localBgEpoch: number = 0;
  @StorageProp(KEY_BG_PATTERN) chatBgPatternLight: number = BG_PATTERN_DEFAULT;
  @StorageProp(KEY_BG_PATTERN_DARK) chatBgPatternDark: number = BG_PATTERN_DEFAULT;
  @StorageProp(KEY_CHAT_DIM_LIGHT) chatBgDimLight: number = 0;
  @StorageProp(KEY_CHAT_DIM) chatBgDimDark: number = 0;
  @StorageProp('appIsForeground') appIsForeground: boolean = true;
  @StorageProp(KEY_SEND_BY_ENTER) sendByEnter: boolean = false;
  @StorageProp(KEY_POWER_ACTIVE) powerSaving: boolean = false;
  @StorageProp(KEY_POWER_CHAT_EFFECTS) powerChatEffects: boolean = true;
  @StorageProp(KEY_POWER_PARTICLES) powerParticles: boolean = true;
  @StorageProp(KEY_POWER_EMOJI) powerEmoji: boolean = true;
  @StorageProp(KEY_POWER_EMOJI_REACTIONS) powerEmojiReactions: boolean = true;
  @StorageProp(KEY_REDUCE_ANIM) reduceAnimations: boolean = false;
  @StorageProp(KEY_POWER_AUTOPLAY_VIDEO) autoplayVideo: boolean = true;
  @StorageProp(KEY_AUTOPLAY_MUTED) autoplayMuted: boolean = true;
  @StorageProp(KEY_TRANSLATE_CHATS) translateChatsEnabled: boolean = false;
  @StorageProp(KEY_DEBUG_LIST_CACHED) listCachedCount: number = LIST_CACHED_COUNT_DEFAULT;

  private navStack: NavPathStack = new NavPathStack();
  private pushedChatId: number = 0;

  aboutToAppear(): void {
    this.openCurrentChat();
  }

  private onWinChatIdChanged(): void {
    this.openCurrentChat();
  }

  private openCurrentChat(): void {
    if (this.winChatId === 0 || this.winChatId === this.pushedChatId) {
      return;
    }
    this.pushedChatId = this.winChatId;
    const params: Record<string, Object> = {};
    params['chatId'] = this.winChatId;
    this.navStack.clear(false);
    this.navStack.pushPathByName('StandaloneChatPage', params, false);
  }

  private terminateWindow(): void {
    try {
      const ctx: common.UIAbilityContext =
        this.getUIContext().getHostContext() as common.UIAbilityContext;
      ctx.terminateSelf().catch((): void => {});
    } catch (_e) {
    }
  }

  @Builder
  private destinationBuilder(name: string): void {
    if (name === 'StandaloneChatPage') {
      ChatPage({
        appearanceEpoch: this.appearanceEpoch,
        materialEpoch: this.materialEpoch,
        localBgEpoch: this.localBgEpoch,
        chatBgPattern: this.appDark ? this.chatBgPatternDark : this.chatBgPatternLight,
        chatBgDim: this.appDark ? this.chatBgDimDark : this.chatBgDimLight,
        unifiedBackground: false,
        appBackgroundRaw: '',
        appBackgroundDim: 0,
        langEpoch: this.langEpoch,
        appDark: this.appDark,
        topSafe: this.winTopSafe,
        bottomSafe: this.winBottomSafe,
        windowDecorImmersive: false,
        titleButtonAvoidRightVp: 0,
        keyboardH: this.winKeyboardH,
        appIsForeground: this.appIsForeground,
        sendByEnter: this.sendByEnter,
        screenW: this.winScreenW,
        forceSingleColumn: true,
        chatContentWidth: this.winScreenW,
        screenH: this.winScreenH,
        widthBp: this.winWidthBp,
        heightBp: this.winHeightBp,
        windowPortrait: this.winPortrait,
        standaloneWindow: true,
        powerSaving: this.powerSaving,
        powerChatEffects: this.powerChatEffects,
        powerParticles: this.powerParticles,
        powerEmoji: this.powerEmoji,
        powerEmojiReactions: this.powerEmojiReactions,
        reduceAnimations: this.reduceAnimations,
        autoplayVideo: this.autoplayVideo,
        autoplayMuted: this.autoplayMuted,
        translateChatsEnabled: this.translateChatsEnabled,
        listCachedCount: this.listCachedCount
      });
    }
  }

  build() {
    Stack() {
      HdsNavigation(this.navStack) {
        Column() {
          Text($r('app.string.mw_window_empty'))
            .fontSize(15)
            .fontColor($r('app.color.text_secondary'));
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .onAppear((): void => {
          if (this.pushedChatId !== 0 && this.navStack.size() === 0) {
            this.terminateWindow();
          }
        });
      }
      .mode(NavigationMode.Stack)
      .hideTitleBar(true, false)
      .hideBackButton(true)
      .navDestination(this.destinationBuilder)
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.page_bg'));
    }
    .width('100%')
    .height('100%');
  }
}
