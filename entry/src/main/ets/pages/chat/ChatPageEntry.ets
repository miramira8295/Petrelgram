import {
  HEIGHT_BP_LG, KEY_HEIGHT_BREAKPOINT, KEY_WINDOW_PORTRAIT, KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM,
  isSplitByBreakpoint
} from '../../util/layoutBreakpoint';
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
  KEY_SEND_BY_ENTER, KEY_TRANSLATE_CHATS, KEY_FORCE_SINGLE_COLUMN,
  KEY_APP_BG_STATE_LIGHT, KEY_APP_BG_STATE_DARK, KEY_APP_BG_DIM, KEY_APP_BG_DIM_LIGHT
} from '../../store/AppSettings';
import { KEY_SPLIT_UNIFIED_BG } from '../../util/localWallpaper';
import { KEY_DEBUG_LIST_CACHED, LIST_CACHED_COUNT_DEFAULT } from '../../util/debugListPerf';
import { CHAT_CONTENT_WIDTH_KEY } from '../../util/chatContentWidth';
import { KEY_WINDOW_DECOR_IMMERSIVE, KEY_WINDOW_TITLE_AVOID_RIGHT_VP } from '../../util/windowDecorPolicy';

// 路由表（router_map.json）的 buildFunction 指向这里。系统在跳转时动态加载
// 本模块并调用它，页面因此不再需要进 main_pages.json。
// V1 外壳组件：只做一件事——订阅 AppStorage，把全局单值透传给 V2 的
// ChatPage。
//
// 为什么需要它：@StorageProp / @StorageLink 是状态管理 V1 独有的装饰器，
// ChatPage 迁 @ComponentV2 之后不能再声明它们；而官方 FAQ《如何实现 V1、V2
// 版本之间父子组件的数据传递与共享》写明「AppStorage 在 V1 向 V2 传递的场景下，
// V2 版本的子组件不能自动同步更新，只能通过 AppStorage.get 手动获取」。
//
// 为什么不直接搬去 AppStorageV2：官方《AppStorageV2》「使用限制」两条都是硬的
// ——「AppStorage 与 AppStorageV2 之间的数据互不共享」、「不支持存储基本类型，
// 如 string、number、boolean」。这 21 个键全是 number/boolean，而且不是本页
// 私有的：全仓 @StorageProp/@StorageLink 共 513 处、分布在 100 个文件，写入方
// 主要在 AppSettings.ets / EntryAbility.ets / Globals.ets。只搬会话页这一份，
// 同一个键就会变成「V1 写、V2 读」，永远读到默认值，而且不报错。
//
// 合法性：《@ReusableV2装饰器：V2组件复用》的混用支持表「V1 普通组件 → V2 普通
// 组件：支持」。基本类型不需要 UIUtils.enableV2Compatibility 桥接——那个接口
// 「不支持非 object 类型」，对 number/boolean 调了也只是返回入参自身。
//
// 代价：某个 epoch 变一次，这一层就重跑一次 build()，把这些 @Param 重新交给
// ChatPage。@Param 只在值真的变化（===）时才向下传播刷新，所以代价是一次
// 参数比较，不是一次页面重建。
@Preview
@Component
struct ChatPageChrome {
  @StorageProp(APPEARANCE_EPOCH) appearanceEpoch: number = 0;
  @StorageProp(MATERIAL_EPOCH) materialEpoch: number = 0;
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) appDark: boolean = false;
  @StorageProp(KEY_LOCAL_BG_EPOCH) localBgEpoch: number = 0;
  // 四个槽位各自拥有纹理和暗度键；这里按当前主题只把聊天槽位的一套下传。
  @StorageProp(KEY_BG_PATTERN) chatBgPatternLight: number = BG_PATTERN_DEFAULT;
  @StorageProp(KEY_BG_PATTERN_DARK) chatBgPatternDark: number = BG_PATTERN_DEFAULT;
  @StorageProp(KEY_CHAT_DIM_LIGHT) chatBgDimLight: number = 0;
  @StorageProp(KEY_CHAT_DIM) chatBgDimDark: number = 0;
  @StorageProp(KEY_SPLIT_UNIFIED_BG) unifiedBg: boolean = true;
  @StorageProp(KEY_APP_BG_STATE_LIGHT) appBgLight: string = '';
  @StorageProp(KEY_APP_BG_STATE_DARK) appBgDark: string = '';
  @StorageProp(KEY_APP_BG_DIM_LIGHT) appBgDimLight: number = 0;
  @StorageProp(KEY_APP_BG_DIM) appBgDimDark: number = 0;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @StorageProp(KEY_WINDOW_DECOR_IMMERSIVE) windowDecorImmersive: boolean = false;
  @StorageProp(KEY_WINDOW_TITLE_AVOID_RIGHT_VP) titleButtonAvoidRightVp: number = 0;
  @StorageProp('keyboardHeightVp') keyboardH: number = 0;
  @StorageProp('appIsForeground') appIsForeground: boolean = true;
  @StorageProp(KEY_SEND_BY_ENTER) sendByEnter: boolean = false;
  @StorageProp('screenWidthVp') screenW: number = 360;
  @StorageProp(KEY_FORCE_SINGLE_COLUMN) forceSingleColumn: boolean = false;
  @StorageProp(CHAT_CONTENT_WIDTH_KEY) chatContentWidth: number = 360;
  @StorageProp('screenHeightVp') screenH: number = 780;
  // 系统断点（util/layoutBreakpoint）：分栏判据读它，不再按窗口宽高自己算。
  @StorageProp(KEY_WIDTH_BREAKPOINT) widthBp: number = WIDTH_BP_SM;
  @StorageProp(KEY_HEIGHT_BREAKPOINT) heightBp: number = HEIGHT_BP_LG;
  @StorageProp(KEY_WINDOW_PORTRAIT) windowPortrait: boolean = true;
  @StorageProp(KEY_POWER_ACTIVE) powerSaving: boolean = false;
  @StorageProp(KEY_POWER_CHAT_EFFECTS) powerChatEffects: boolean = true;
  @StorageProp(KEY_POWER_PARTICLES) powerParticles: boolean = true;
  @StorageProp(KEY_POWER_EMOJI) powerEmoji: boolean = true;
  @StorageProp(KEY_POWER_EMOJI_REACTIONS) powerEmojiReactions: boolean = true;
  @StorageProp(KEY_REDUCE_ANIM) reduceAnimations: boolean = false;
  @StorageProp(KEY_POWER_AUTOPLAY_VIDEO) autoplayVideo: boolean = true;
  @StorageProp(KEY_AUTOPLAY_MUTED) autoplayMuted: boolean = true;
  @StorageProp(KEY_TRANSLATE_CHATS) translateChatsEnabled: boolean = false;
  // ⚠️ 临时（P6 标定）：cachedCount 档位。它走这一层而不是 ChatPage 直接读
  // AppStorage，是因为「立即生效」靠的正是这条 V1→V2 的透传链：@StorageProp
  // 观测到键变化 → 本层重跑 build() → @Param 值变了 → ChatPage 里依赖它的
  // .cachedCount() 重新求值。ChatPage 自己 AppStorage.get 是读不到变化的。
  @StorageProp(KEY_DEBUG_LIST_CACHED) listCachedCount: number = LIST_CACHED_COUNT_DEFAULT;

  build() {
    ChatPage({
      appearanceEpoch: this.appearanceEpoch,
      materialEpoch: this.materialEpoch,
      localBgEpoch: this.localBgEpoch,
      chatBgPattern: this.appDark ? this.chatBgPatternDark : this.chatBgPatternLight,
      chatBgDim: this.appDark ? this.chatBgDimDark : this.chatBgDimLight,
      unifiedBackground: this.unifiedBg && isSplitByBreakpoint(
        this.widthBp, this.heightBp, this.forceSingleColumn, this.windowPortrait),
      appBackgroundRaw: this.appDark ? this.appBgDark : this.appBgLight,
      appBackgroundDim: this.appDark ? this.appBgDimDark : this.appBgDimLight,
      langEpoch: this.langEpoch,
      appDark: this.appDark,
      topSafe: this.topSafe,
      bottomSafe: this.bottomSafe,
      windowDecorImmersive: this.windowDecorImmersive,
      titleButtonAvoidRightVp: this.titleButtonAvoidRightVp,
      keyboardH: this.keyboardH,
      appIsForeground: this.appIsForeground,
      sendByEnter: this.sendByEnter,
      screenW: this.screenW,
      forceSingleColumn: this.forceSingleColumn,
      chatContentWidth: this.chatContentWidth,
      screenH: this.screenH,
      widthBp: this.widthBp,
      heightBp: this.heightBp,
      windowPortrait: this.windowPortrait,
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

// API 26+ 的 ReusableMessageBubble 全局复用池已上提到根宿主 MainScreenPoolHost
// （见 Index.ets 中基于 globalReusePoolAvailable() 的双路径分发），避免每次 pop
// 退场尾帧同步销毁本页复用池里的全部气泡；退出后按 chatPage${scope}_ 延迟异步驱逐。
// 低版本设备（API 20~25）仍走默认复用池。
@Builder
export function ChatPageBuilder(): void {
  ChatPageChrome();
}
