import {
  HOLDING_HAND_DEFAULT, KEY_HOLDING_HAND, setHoldingHandEnabled
} from '../util/holdingHandSetting';
import {
  EMOJI_PACK_SYSTEM, normalizeEmojiPackId
} from '../util/emojiSpriteIndex';
import { SYSTEM_MATERIAL_DEFAULT, KEY_SYSTEM_MATERIAL, applySystemMaterial, normalizeSystemMaterial } from '../util/systemMaterialSetting';
import { KEY_FOLDER_HAPTIC_ON, KEY_DOCK_HAPTIC_ON, KEY_FOLDER_HAPTIC_STRENGTH, KEY_DOCK_HAPTIC_STRENGTH,
  NAVIGATION_HAPTIC_DEFAULT, normalizeNavigationHapticStrength } from '../util/navigationHapticSettings';
import { KEY_DEBUG_TIMELINE_LAZY } from '../util/debugTimelineRenderer';
import { drawnStageMetrics } from '../util/drawnStageMetrics';
import { DEBUG_DRAWN_KEYS, KEY_DEBUG_DRAWN_TRACE, KEY_DEBUG_DRAWN_HOME_WARMUP } from '../util/debugDrawnRenderer';
import { KEY_HIDE_PINNED_DEFAULT, pinnedVisibilityDefaults } from '../util/pinnedVisibilityState';
import { KEY_VIDEO_AUTO_PRELOAD, publishVideoPreload } from '../util/videoPreloadSetting';
import { KEY_VIDEO_DEFAULT_QUALITY, publishVideoDefaultQuality } from '../util/videoDefaultQualitySetting';
import { DEFAULT_VIDEO_QUALITY_DEFAULT, normalizeDefaultVideoQuality } from '../util/videoVariants';
import { HOLD_SPEED_LIMIT_DEFAULT, normalizeHoldSpeedLimit } from '../util/holdSpeedLimit';
import { preferences } from '@kit.ArkData';
import { EXT_LINK_DEFAULT } from '../util/externalLinkPolicy';
import { mirrorChatEnvKey, seedChatEnvFromStorage } from '../util/chatEnvMirror';
import { bumpMaterialEpoch } from '../util/materialEpoch';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_FORCE_OFF, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_CHAT_BOTTOM, KEY_EDGE_BLUR_CHAT_TOP, KEY_EDGE_BLUR_LIST_BOTTOM,
  KEY_EDGE_BLUR_LIST_TOP, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, KEY_EDGE_BLUR_OTHER_TOP,
  KEY_EDGE_BLUR_TOP_ON,
  applyEdgeBlurPageValue, seedEdgeBlurOn, seedEdgeBlurPages, setEdgeBlurBottom, setEdgeBlurMaster, setEdgeBlurTop
} from '../util/edgeBlurSetting';
import { setCrashUploadOptOut } from '../services/crashRecordStore';
import { LIGHT_DEFAULT } from '../util/materialTuning';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { batteryInfo, commonEventManager, deviceInfo } from '@kit.BasicServicesKit';
import { defaultSendByEnterForDevice } from '../util/mouseInteraction';
import { CACHE_LIMIT_DEFAULT } from './CacheLimit';
import { GESTURE_CLASSIC } from '../util/messageGestures';
import { logE } from '../util/log';
import { KEY_PROXY_MIRROR, KEY_PROXY_SYNC_OFF } from '../util/proxyMirror';
import { KEY_RECENT_OUTGOING, initRecentOutgoing } from '../util/recentOutgoing';
// ⚠️ 临时（P6 标定）：cachedCount 档位调试项，标定结束后删除，清单见
// util/debugListPerf.ets 文件末尾。
import {
  KEY_DEBUG_LIST_CACHED, LIST_CACHED_COUNT_DEFAULT, normalizeListCachedCount
} from '../util/debugListPerf';
import {
  APPEARANCE_HEX_KEYS, KEY_ACCENT_CUSTOM_ON, KEY_BUBBLE_MATERIAL_ON, KEY_MATERIAL_LIGHT_DARK,
  KEY_STATUS_FOLLOW_TITLE, recomputeAppearance
} from '../util/appearance';
import {
  normalizeProxySwitchDelay, PROXY_SWITCH_DELAY_DEFAULT
} from '../util/proxyAutoSwitch';
import {
  KEY_SURFACE_GLASS_LEVEL, KEY_BUBBLE_GLASS_LEVEL, KEY_SURFACE_GLASS_ON, KEY_BUBBLE_GLASS_ON,
  BUBBLE_GLASS_ON_DEFAULT,
  SURFACE_GLASS_LEVEL_DEFAULT, SURFACE_GLASS_ON_DEFAULT
} from '../util/surfaceGlass';

export { KEY_HIDE_PINNED_DEFAULT } from '../util/pinnedVisibilityState';
export { KEY_HOLDING_HAND, HOLDING_HAND_DEFAULT } from '../util/holdingHandSetting';
export { KEY_VIDEO_AUTO_PRELOAD } from '../util/videoPreloadSetting';
export { KEY_VIDEO_DEFAULT_QUALITY } from '../util/videoDefaultQualitySetting';

// User settings that outlive the process. Each one is mirrored into AppStorage
// so any component can bind it with @StorageProp and re-render on change, while
// Preferences keeps the value across restarts.
//
// Only settings the app actually honours live here — a switch that changes
// nothing is worse than no switch at all.

const STORE_NAME: string = 'app_settings';

// AppStorage keys (also the Preferences keys — one name per setting).
export const KEY_TEXT_SIZE: string = 'msgTextSize';        // message font size, vp
// 平板分栏下用户拖出来的左栏宽度，vp。0 = 没拖过，用 HDS 的静息值。见 util/splitNavWidth。
export const KEY_SPLIT_NAV_WIDTH: string = 'splitNavWidthVp';
export const KEY_BUBBLE_RADIUS: string = 'bubbleRadius';   // message corner radius, vp
export const KEY_THREE_LINES: string = 'chatListThreeLines'; // chat list row shows 2 or 3 lines
export const KEY_EMOJI_PACK: string = 'emojiStylePack';      // 'system' | 'apple'
export const EMOJI_PACK_EPOCH: string = 'emojiPackEpoch';    // bumps whenever active emoji pack or install state changes
export const KEY_NIGHT_MODE: string = 'nightMode';         // 'system' | 'dark' | 'light'
export const KEY_REDUCE_ANIM: string = 'reduceAnimations'; // stop autoplaying animated stickers
// 强制让 TDLib 优先使用 IPv6（issue #133）。**关掉不等于禁用 IPv6**：本机没有
// IPv4 地址时仍会自动打开，否则纯 v6 网络的用户第一次启动就连不上、也就看不到
// 这个开关。判据见 util/ipFamily.shouldPreferIpv6。
export const KEY_PREFER_IPV6: string = 'preferIpv6';
export const KEY_SEND_BY_ENTER: string = 'sendByEnter';    // Enter sends instead of newline
// 网页链接用内置浏览器还是交给系统。默认内置：留在应用里不丢上下文。
export const KEY_IN_APP_BROWSER: string = 'inAppBrowser';
// 点外部链接（非 t.me / tg://）的行为：直接打开 / 复制 / 弹窗选择。
// 取值与判据见 util/externalLinkPolicy；默认 open，和加这个设置之前逐字一致。
export const KEY_EXTERNAL_LINK_ACTION: string = 'externalLinkAction';
// 聊天详情页的手势方案：'classic'（长按出菜单）或 'tapFirst'（单击出菜单、
// 长按进多选）。取值与解释见 util/messageGestures——不认识的值一律当 classic。
export const KEY_MSG_GESTURE: string = 'msgGestureScheme';
// 深色模式下压在聊天背景上的黑色遮罩，0..1。默认 0（不改变任何人现有的
// 观感），由设置里的滑杆调。只在深色模式生效，浅色模式读到也不画。
export const KEY_CHAT_DIM: string = 'chatDarkDim';
export const CHAT_DIM_MAX: number = 0.8;
// 'default' (follow system) or a BCP-47 tag. The language actually in force is
// the platform's — setAppPreferredLanguage() persists on its own and this is
// never read back to apply it. It exists because the platform can report the
// effective language but not whether the user chose it, and the settings page
// has to know which row to tick.
export const KEY_APP_LANGUAGE: string = 'appLanguage';
// Power saving. Threshold: 0 = off, 10..100 = activate at/below this SOC,
// 101 = always on. User choices are kept separately from the derived active
// flag, so leaving low-power mode restores the exact previous behaviour.
export const KEY_POWER_THRESHOLD: string = 'powerSavingThreshold';
export const KEY_POWER_ACTIVE: string = 'powerSavingActive';
export const KEY_BATTERY_PERCENT: string = 'deviceBatteryPercent';
export const KEY_POWER_STICKERS: string = 'powerAnimatedStickers';
export const KEY_POWER_EMOJI: string = 'powerAnimatedEmoji';
export const KEY_POWER_CHAT_EFFECTS: string = 'powerChatEffects';
export const KEY_POWER_CALL_ANIMATIONS: string = 'powerCallAnimations';
export const KEY_POWER_AUTOPLAY_VIDEO: string = 'powerAutoplayVideo';
export const KEY_POWER_AUTOPLAY_GIF: string = 'powerAutoplayGif';
// 动图头像（资料页/顶栏那种循环小片段）。单独一档而不是挂在"自动播放视频"
// 上：那个开关的用户预期是"聊天里的视频别自动播"，动机是省流量，而动图头像
// 早就下载完了，不播一点流量都省不了——只是恰好都用播放器解码而已。
export const KEY_POWER_ANIMATED_AVATAR: string = 'powerAnimatedAvatar';
export const KEY_POWER_PARTICLES: string = 'powerParticles';
export const KEY_POWER_SMOOTH_TRANSITIONS: string = 'powerSmoothTransitions';
export const KEY_POWER_STICKER_AUTOPLAY: string = 'powerStickerAutoplay';
export const KEY_POWER_STICKER_LOOP: string = 'powerStickerLoop';
export const KEY_POWER_EMOJI_CHAT: string = 'powerEmojiChat';
export const KEY_POWER_EMOJI_REACTIONS: string = 'powerEmojiReactions';
export const KEY_POWER_EMOJI_STATUS: string = 'powerEmojiStatus';
export const KEY_POWER_EFFECT_MESSAGE: string = 'powerEffectMessage';
export const KEY_POWER_EFFECT_REACTION: string = 'powerEffectReaction';
export const KEY_POWER_EFFECT_REPLY: string = 'powerEffectReply';
export const KEY_POWER_EFFECT_MENU: string = 'powerEffectMenu';
export const KEY_POWER_EFFECT_BLUR: string = 'powerEffectBlur';
// 后台持续运行。默认关闭，用户二选一：
//   · taskKeeping：计算任务保持（TASK_KEEPING），保活最强、耗电最高；
//   · location：低功耗定位（LOCATION + 低频定位），保活较弱、耗电低。
// 旧布尔键保留作迁移与兼容：只有任何模式开启时才为 true。
export const KEY_BACKGROUND_KEEP_ALIVE: string = 'backgroundKeepAlive';
export const KEY_BACKGROUND_KEEP_ALIVE_MODE: string = 'backgroundKeepAliveMode';
export const KEEP_ALIVE_OFF: string = 'off';
export const KEEP_ALIVE_TASK_KEEPING: string = 'taskKeeping';
export const KEEP_ALIVE_LOCATION: string = 'location';

export function normalizeKeepAliveMode(mode: string): string {
  if (mode === KEEP_ALIVE_TASK_KEEPING || mode === KEEP_ALIVE_LOCATION) {
    return mode;
  }
  return KEEP_ALIVE_OFF;
}
// Data & storage. The current network is supplied by NetworkStateService and
// is intentionally kept in AppStorage only; user choices below are persisted.
export const KEY_CURRENT_NETWORK_TYPE: string = 'currentNetworkType'; // none | wifi | mobile | roaming | vpn | other
export const KEY_PROXY_AUTO_SWITCH: string = 'proxyAutoSwitch';
// 代理列表的手动排序（代理 id 的逗号串）。TDLib 不保存顺序，排序只能本地存。
export const KEY_PROXY_ORDER: string = 'proxyOrder';
export const KEY_PROXY_SWITCH_DELAY_SEC: string = 'proxySwitchDelaySec';
export const KEY_AUTOSAVE_PRIVATE: string = 'autosavePrivate';
export const KEY_AUTOSAVE_GROUP: string = 'autosaveGroup';
export const KEY_AUTOSAVE_CHANNEL: string = 'autosaveChannel';
// 后台缓存只在 Wi‑Fi 下进行（services/BackgroundCache，下载中心的存储卡片里可关）。
export const KEY_BG_CACHE_WIFI_ONLY: string = 'bgCacheWifiOnly';
// 缓存上限（字节）。0 = 不限，见 CacheLimit.ets。
export const KEY_CACHE_LIMIT: string = 'cacheLimit';

// 全局界面模糊质感（联系人/设置/我的，往后还有会话列表与气泡）。
// 定义、默认值与取值范围都在 util/surfaceGlass，这里只负责落盘与镜像。
export {
  KEY_SURFACE_GLASS_ON, KEY_BUBBLE_GLASS_ON,
  KEY_SURFACE_GLASS_LEVEL, KEY_BUBBLE_GLASS_LEVEL
} from '../util/surfaceGlass';
// 底栏是否显示「联系人」页签（交互设置）。关掉只是隐藏页签，联系人页本身还在。
export const KEY_SHOW_CONTACTS_TAB: string = 'showContactsTab';
// 会话行的左右滑操作（已读/静音/归档）。默认关：开着会吃掉横向手势，左右滑就
// 不能切文件夹了——两种用法只能二选一，默认保留切文件夹。
export const KEY_ROW_SWIPE_ACTIONS: string = 'rowSwipeActions';
// 光感等级（触摸流光与按压形变）。两条通道都读它：API 26 的 systemMaterial（interactive / lightEffect）
// 和 API 20 起的 hdsEffect 点光 / 按压阴影（util/hdsPointLight），所以设置页在任何 API 上都显示这一行。
export const KEY_MATERIAL_LIGHT: string = 'materialLight';
// 图案壁纸的线条浓度，作为 TDLib 给的 intensity 的**乘数**（0.2~1，默认 1 =
// 原样）。服务端那个值是壁纸作者定的，不少图案在小屏上线条压得很重；这里
// 让用户自己压一档，而不是去改壁纸本身。
// 深浅两套各存一份：背景本身就是分主题选的，两张图案的线条轻重不一样，
// 共用一个浓度等于在深色下调完浅色也跟着变。
export const KEY_BG_PATTERN: string = 'bgPatternStrength';
export const KEY_BG_PATTERN_DARK: string = 'bgPatternStrengthDark';
// 2026-11-06：图案默认浓度从 100% 降到下限 20%。用户在壁纸设置里看到的是
// 「纹路太粗、很丑」，20% 是滑杆允许的最低值；老用户存过的值不受影响，只有
// 从未调过滑杆的场景用这个默认。
export const BG_PATTERN_DEFAULT: number = 0.2;
export const BG_PATTERN_MIN: number = 0.2;

export function patternStrengthKey(forDark: boolean): string {
  return forDark ? KEY_BG_PATTERN_DARK : KEY_BG_PATTERN;
}
// 自动播放时静音。默认开启 —— 聊天列表里突然出声是最招人烦的行为。
export const KEY_AUTOPLAY_MUTED: string = 'autoplayMuted';
// 自动播放的视频大小上限（MB，0 = 不限，#226）。超过的不自动播，点开照常看。
export const KEY_AUTOPLAY_MAX_MB: string = 'autoplayMaxMb';
export const KEY_HOLD_SPEED_LIMIT: string = 'holdSpeedLimit';
export const AUTOPLAY_MAX_MB_OPTIONS: number[] = [0, 10, 20, 50, 100];
export const POWER_THRESHOLD_DEFAULT: number = 10;

export const TEXT_SIZE_MIN: number = 12;
export const TEXT_SIZE_MAX: number = 24;
export const TEXT_SIZE_DEFAULT: number = 16;
export const RADIUS_MIN: number = 0;
export const RADIUS_MAX: number = 20;
export const RADIUS_DEFAULT: number = 17;

export const NIGHT_SYSTEM: string = 'system';
export const NIGHT_DARK: string = 'dark';
export const NIGHT_LIGHT: string = 'light';

let store: preferences.Preferences | null = null;
// initSettings 是异步的，而 TDLib 的 Ready 可能先到。等待方（如 WEB 代理的
// bootstrap）必须能确认「持久化设置已经灌进 AppStorage」，否则会读到默认值、
// 把「已启用」误判成「没启用」。
let settingsReadyResolve: (() => void) | null = null;
const settingsReadyPromise: Promise<void> = new Promise<void>((resolve: () => void): void => {
  settingsReadyResolve = resolve;
});

export function settingsReady(): Promise<void> {
  return settingsReadyPromise;
}
let appContext: common.Context | null = null;
let batterySubscriber: commonEventManager.CommonEventSubscriber | null = null;

const POWER_BOOLEAN_DEFAULTS: string[] = [
  KEY_POWER_STICKERS,
  KEY_POWER_EMOJI,
  KEY_POWER_CHAT_EFFECTS,
  KEY_POWER_CALL_ANIMATIONS,
  KEY_POWER_AUTOPLAY_VIDEO,
  KEY_POWER_AUTOPLAY_GIF,
  KEY_POWER_ANIMATED_AVATAR,
  KEY_POWER_PARTICLES,
  KEY_POWER_SMOOTH_TRANSITIONS,
  KEY_POWER_STICKER_AUTOPLAY,
  KEY_POWER_STICKER_LOOP,
  KEY_POWER_EMOJI_CHAT,
  KEY_POWER_EMOJI_REACTIONS,
  KEY_POWER_EMOJI_STATUS
];

// 默认**关**的特效：要么是持续跑的（模糊缩放），要么是每条消息都可能触发的
// （回应动画）。开销是常态性的，所以由用户主动打开。
//
// 这里原来还有一项 KEY_POWER_EFFECT_BACKGROUND（聊天背景的氛围光斑）。2026-10-30
// 光斑整个撤掉，键一起删——存量的 'powerEffectBackground' 留在偏好里没人再读。
export const POWER_BOOLEAN_FALSE_DEFAULTS: string[] = [
  KEY_POWER_EFFECT_REACTION,
  KEY_POWER_EFFECT_BLUR
];

// 默认**开**的特效：一次交互触发一次、放完就结束的一次性动效。
//
// 【KEY_POWER_EFFECT_REPLY 2026-09-22 从上面那组移到这组】它原来和背景动效、
// 模糊缩放并列默认关，代价是**跳转落点的气泡脉冲从来没有人见过**：点引用块、
// 点置顶条、点搜索结果、返回上一处——这四条跳转唯一的"你落在这条"的反馈就是
// 那个脉冲（JumpFlashState，视口高亮矩形早已移除），它却要用户先进省电设置
// 打开「回复与转发动效」才会出现。用户 2026-09-22 连报两次"看不到闪动"，真机
// 探针打出 `[Jump80] runPulse rise=0 settle=0` —— 动画根本没起步。
//
// 分组的依据是**开销形态**而不是"算不算特效"：这个脉冲是一次跳转放一次、总共
// 1.4 秒、只动一行，形状和「新消息动效」「菜单和面板动效」完全一样，本来就该在
// 这一组。开关照旧留着，关掉仍然一切照常，只是不再默认吞掉落点反馈。
export const POWER_BOOLEAN_TRUE_EFFECT_DEFAULTS: string[] = [
  KEY_POWER_EFFECT_MESSAGE,
  KEY_POWER_EFFECT_MENU,
  KEY_POWER_EFFECT_REPLY
];

// 本机通知开关（按会话类型）。优先级高于 TDLib 的服务端通知设置：
// 这里关掉就不弹，不受服务端/其他设备影响；这里开着才继续看服务端静音状态。
// 三项默认开启，由用户按需关闭。
export const KEY_NOTIFY_PRIVATE: string = 'notifyPrivate';
export const KEY_NOTIFY_GROUP: string = 'notifyGroup';
export const KEY_NOTIFY_CHANNEL: string = 'notifyChannel';
// 本机应用内横幅总开关（默认开启，作用于本机所有账号，不受账号通知重置影响）。
export const KEY_IN_APP_BANNER_ENABLED: string = 'inAppBannerEnabled';

// 自定义 Web Push 中转通道。默认关闭，且必须先接受风险说明才能打开 ——
// 这条链路会把消息预览明文交给用户自建的服务器，不能默默生效。
export const KEY_WEBPUSH_ENABLED: string = 'webPushEnabled';
export const KEY_WEBPUSH_ACCEPTED: string = 'webPushAccepted';
// 首页华为推送一次性的同意引导是否已处理（点过「同意并开启」「暂不开启」或关掉弹窗后置真，永不重复弹）。
export const KEY_HMS_CONSENT_DISMISSED: string = 'hmsConsentDismissed';
export const KEY_WEBPUSH_ENDPOINT: string = 'webPushEndpoint';
export const KEY_WEBPUSH_P256DH: string = 'webPushP256dh';
export const KEY_WEBPUSH_AUTH: string = 'webPushAuth';
// 页面顶部模式记忆：'custom'（手工三字段）或 'meow'（用户名代填）。
export const KEY_WEBPUSH_MODE: string = 'webPushMode';
// 上一次注册到中转的华为设备 token。存它是为了判断"要不要重新注册"——每次启动
// 都往中转发一次注册是白白的往返，还会把中转的注册限流桶打满（每 IP 有窗口配额，
// 同一个 Wi-Fi 下多台设备会互相挤掉）。见 HmsRelayRegistration.needsHmsRegistration。
export const KEY_HMS_PUSH_TOKEN: string = 'hmsPushToken';
export const WEBPUSH_MODE_CUSTOM: string = 'custom';
export const WEBPUSH_MODE_MEOW: string = 'meow';
// MeoW 模式：中转服务器不认识 Telegram userId —— 主键是客户端自己生成的随机
// subKey（见 MeowPushRegistration.getOrCreateMeowSubKey，用
// CryptoArchitectureKit 的安全随机生成，首次用到时才生成并落盘）。secret 在
// 验证码确认成功那一步返回一次，之后改昵称/注销都要带上它才能生效，不带就
// 只能读。昵称一并存下来，方便回填输入框。
export const KEY_MEOW_SUBKEY: string = 'meowSubKey';
// 华为通道自己的 subKey。**不要再借 meowSubKey 用**（2026-09-21）：那把钥匙的
// 生命周期归 MeoW 管，MeoW 注销和「secret 丢失」自愈都会清空它，而两处都不知道
// HMS 也在用——每清一次，中转上那条 hms 订阅就成孤儿再也删不掉。中转实测一台
// 设备最多堆了 19 条。迁移判据见 util/pushSubKeyMigration。
export const KEY_HMS_SUBKEY: string = 'hmsSubKey';
export const KEY_MEOW_SECRET: string = 'meowSecret';
export const KEY_MEOW_NICKNAME: string = 'meowNickname';
// MeoW 注册拿到的那一份 Web Push 三项（2026-09-17，issue #196/#198）。原来不存，
// 启动重注册只能读自定义那三项，于是把 MeoW 悄悄换回旧的自托管地址。
export const KEY_MEOW_ENDPOINT: string = 'meowEndpoint';
export const KEY_MEOW_P256DH: string = 'meowP256dh';
export const KEY_MEOW_AUTH: string = 'meowAuth';
// 注销时中转没删掉的 subKey：下次登录就绪时自动再删一次（issue #196）。
export const KEY_MEOW_PENDING_DELETE: string = 'meowPendingDeleteSubKey';
// 向 Telegram **实际注册着**的通道：'' / 'custom' / 'meow' / 'hms'。和 KEY_WEBPUSH_MODE
// 不是一回事——那个只是页面停在哪个页签。见 WebPushRegistration.resolvePushChannel。
export const KEY_WEBPUSH_CHANNEL: string = 'webPushChannel';

// 翻译。目标语言 '' 表示跟随系统语言；整聊天翻译是总开关，关闭时会话里
// 不出现整聊天翻译入口（单条翻译不受它控制）。
export const KEY_TRANSLATE_TARGET: string = 'translateTargetLang';
export const KEY_TRANSLATE_CHATS: string = 'translateEntireChats';
// 显示译文时，用译文占据原文正文的位置；隐藏译文会立即恢复原文。
// 只改变呈现，MessageEntry 里的原文与实体始终保留。
export const KEY_TRANSLATE_REPLACE_ORIGINAL: string = 'translateReplaceOriginal';
// 整聊天翻译打开后是全局生效的，这里存的是**例外**：被用户明确关掉翻译的
// 会话 id，逗号分隔。做成排除名单而不是白名单，是因为白名单意味着每进一个
// 新群都要手动点一次。纯本地设置，不占服务端的 is_translatable 字段。
export const KEY_TRANSLATE_OPT_OUT: string = 'translateOptOutChats';
// 总开关**关着**时，用户在某个会话里单独打开翻译——这一份要存在本地。
//
// 原来只写服务端的 toggleChatIsTranslatable，指望它记住。可那是 Telegram 的
// 自动翻译能力（会员相关），非会员账号服务端未必落盘，而且失败也不一定报错，
// 于是用户看到"这次开了，下次进来又是关的"。本地自己记一份，谁都不依赖。
export const KEY_TRANSLATE_OPT_IN: string = 'translateOptInChats';

// 账号默认聊天背景的快照，按深/浅色各存一份。仅为消除冷启动后第一次进入
// 聊天的白屏：进程内快照（ChatBackgroundStore）在同一次启动内够用，但跨启动
// 失效——那一次没有种子可用，背景要等 TDLib 往返（实测 +266ms），而转场动画
// 只有约 300ms，整个滑入过程就是兜底纯色。
export const KEY_CHAT_BG_SNAP_DARK: string = 'chatBgSnapshotDark';
export const KEY_CHAT_BG_SNAP_LIGHT: string = 'chatBgSnapshotLight';
// 本机自选壁纸的沙箱路径（'' = 没设）。深浅色各一张，理由见 util/localWallpaper。
// **只存在本机**：不走 TDLib 的 inputBackgroundLocal，图片不会上传，也不跨设备同步。
export const KEY_LOCAL_BG_LIGHT: string = 'localChatBgLight';
export const KEY_LOCAL_BG_DARK: string = 'localChatBgDark';
// 本机壁纸的代次。纯本地改动不会有 TDLib update 推回来，聊天页靠 @Monitor 这个
// 键来知道"该重算背景了"——和 MATERIAL_EPOCH / appDark 是同一套做法。
export const KEY_LOCAL_BG_EPOCH: string = 'localChatBgEpoch';

// APP 背景图（主界面壁纸）。和聊天壁纸是两件事：这张铺在会话列表/联系人/设置
// 首页背后，**不进设置子页和登录页**——那些地方是密集的列表和表单，铺图只会让
// 它们更难读。深浅色各一张，理由同 util/localWallpaper。
export const KEY_APP_BG_LIGHT: string = 'appBgLight';
export const KEY_APP_BG_DARK: string = 'appBgDark';
// APP 深色暗度保留原键，另一主题在四槽位区域使用独立键。
export const KEY_APP_BG_DIM: string = 'appBgDim';
// 「APP 壁纸此刻生效中」。由 MainScreen 算一次写进来（它同时知道分栏和路径），
// 其余组件只读这一个键——否则每个要变透明的容器都得自己拿窗口尺寸重算一遍分栏。
export const KEY_APP_BG_ON: string = 'appBgOn';

// ── 壁纸四槽位 ────────────────────────────────────────────────────────────
// APP 浅色 / APP 深色 / 聊天浅色 / 聊天深色，各有自己的壁纸、纹理和遮罩。
//
// APP 槽位存的是**序列化的 ChatBackgroundState**（见 ChatBackgroundStore 的
// serialiseSnapshot）——这样原生壁纸（渐变/图案/整图）对 APP 背景是白送的：
// AppBackdrop 直接复用 ChatBackdrop 画它，不必再写一套渲染。
export const KEY_APP_BG_STATE_LIGHT: string = 'appBgStateLight';
export const KEY_APP_BG_STATE_DARK: string = 'appBgStateDark';
// APP 暗度过去只在深色生效，因此 KEY_APP_BG_DIM 继续归深色；浅色键只用于保持
// 四槽位读写闭环，当前不会参与浅色渲染。
export const KEY_APP_BG_DIM_LIGHT: string = 'appBgDimLight';
export const KEY_APP_BG_PATTERN_LIGHT: string = 'appBgPatternLight';
export const KEY_APP_BG_PATTERN_DARK: string = 'appBgPatternDark';
// 聊天浅色的遮罩。KEY_CHAT_DIM 是深色那份（遮罩本来就只在深色下起作用），
// 浅色这份留着是为了四个槽位的读写路径一致，读到的值不参与渲染。
export const KEY_CHAT_DIM_LIGHT: string = 'chatDimLight';

// 所有壁纸滑杆的持久化数字键。新增槽位时必须在这一张表里登记：initSettings 和
// 无 Preferences 的降级路径都从它初始化，避免“当前进程能调，重启就回默认值”。
// 对外导出是为了让 WallpaperSlot.test 能验证每个槽位映射出的键都在这里注册。
export interface WallpaperNumberSetting {
  key: string;
  defaultValue: number;
}

export const WALLPAPER_NUMBER_SETTINGS: WallpaperNumberSetting[] = [
  { key: KEY_BG_PATTERN, defaultValue: BG_PATTERN_DEFAULT },
  { key: KEY_BG_PATTERN_DARK, defaultValue: BG_PATTERN_DEFAULT },
  { key: KEY_CHAT_DIM, defaultValue: 0 },
  { key: KEY_CHAT_DIM_LIGHT, defaultValue: 0 },
  { key: KEY_APP_BG_DIM, defaultValue: 0 },
  { key: KEY_APP_BG_DIM_LIGHT, defaultValue: 0 },
  { key: KEY_APP_BG_PATTERN_LIGHT, defaultValue: BG_PATTERN_DEFAULT },
  { key: KEY_APP_BG_PATTERN_DARK, defaultValue: BG_PATTERN_DEFAULT }
];

export function bumpLocalWallpaperEpoch(): void {
  AppStorage.setOrCreate(KEY_LOCAL_BG_EPOCH,
    (AppStorage.get<number>(KEY_LOCAL_BG_EPOCH) ?? 0) + 1);
}

export function bumpEmojiPackEpoch(): void {
  AppStorage.setOrCreate(EMOJI_PACK_EPOCH,
    (AppStorage.get<number>(EMOJI_PACK_EPOCH) ?? 0) + 1);
}

// 本地草稿缓存（util/draftCache 序列化后的 JSON）。服务端那份 setChatDraftMessage
// 照发，本地这份只为"返回再进来"这条最快的往返兜底。
export const KEY_DRAFT_CACHE: string = 'draftCache';
export const KEY_MESSAGE_FILTERS: string = 'messageFilters';

const DATA_STRING_KEYS: string[] = [
  KEY_PROXY_MIRROR,
  KEY_PROXY_SYNC_OFF,
  KEY_CHAT_BG_SNAP_DARK,
  KEY_CHAT_BG_SNAP_LIGHT,
  KEY_LOCAL_BG_LIGHT,
  KEY_LOCAL_BG_DARK,
  KEY_APP_BG_LIGHT,
  KEY_APP_BG_DARK,
  KEY_APP_BG_STATE_LIGHT,
  KEY_APP_BG_STATE_DARK,
  KEY_WEBPUSH_ENDPOINT,
  KEY_WEBPUSH_P256DH,
  KEY_WEBPUSH_AUTH,
  KEY_WEBPUSH_MODE,
  KEY_HMS_PUSH_TOKEN,
  KEY_MEOW_SUBKEY,
  KEY_HMS_SUBKEY,
  KEY_MEOW_SECRET,
  KEY_MEOW_NICKNAME,
  KEY_MEOW_ENDPOINT,
  KEY_MEOW_P256DH,
  KEY_MEOW_AUTH,
  KEY_MEOW_PENDING_DELETE,
  KEY_WEBPUSH_CHANNEL,
  KEY_TRANSLATE_TARGET,
  KEY_TRANSLATE_OPT_OUT,
  KEY_TRANSLATE_OPT_IN,
  KEY_RECENT_OUTGOING,
  KEY_DRAFT_CACHE,
  KEY_MESSAGE_FILTERS
];

// 后台播放：各媒体类别切后台是否继续播放（audioPlayback 长时任务）。
export const KEY_BG_PLAY_MUSIC: string = 'bgPlayMusic';
export const KEY_BG_PLAY_VOICE: string = 'bgPlayVoice';
export const KEY_BG_PLAY_VIDEO: string = 'bgPlayVideo';
export const KEY_BG_PLAY_LIVE: string = 'bgPlayLive';

// 崩溃上报。默认**开**——这一项存在的全部意义就是"应用打不开时也能知道为什么"，
// 默认关等于没有。载荷里没有任何用户内容（见 services/crashReport），用户可以
// 在设置里关掉。
export const KEY_CRASH_UPLOAD: string = 'crashUpload';

// 看图连续翻页（issue #167）。开：滑到一条消息的最后一张继续拉，轻轻一带松手就切到下一条
// 的媒体，新图从拉的那一侧滑进来；关：原来的「拉满 1/4 屏宽 + 继续滑动提示气泡」。默认开。
export const KEY_VIEWER_CONTINUOUS_HOP: string = 'viewerContinuousHop';

// 音乐中心的总开关（设计稿顶栏那颗 pill）。开：播放页显示音源信息格、播放列表与
// 「添加到合集」可用；关：只剩最基本的播放控制。默认开——这一页的全部价值就在那些
// 信息上，默认关等于把功能藏起来。
export const KEY_MUSIC_CENTER_ON: string = 'musicCenterOn';

// 会话列表往上滚时收起文件夹栏，滚回顶部再展开（收起态是标题右下那颗
// 「│ 文件夹名 角标」）。默认**开**：加这个开关之前它一直是这样，关掉只是把
// 原来那套常驻横条还回去。判据落在 ChatListPage.noteFolderBarScroll（关掉时
// 每一帧都带 forceExpand，状态机照旧推进，只是永远停在展开档）。
export const KEY_FOLDER_BAR_SCROLL_HIDE: string = 'folderBarScrollHide';

const DATA_BOOLEAN_TRUE_DEFAULTS: string[] = [
  KEY_FOLDER_HAPTIC_ON, KEY_DOCK_HAPTIC_ON,
  KEY_VIDEO_AUTO_PRELOAD,
  KEY_BG_CACHE_WIFI_ONLY,
  KEY_CRASH_UPLOAD,
  KEY_VIEWER_CONTINUOUS_HOP,
  KEY_MUSIC_CENTER_ON,
  KEY_FOLDER_BAR_SCROLL_HIDE,
  KEY_SHOW_CONTACTS_TAB,
  KEY_NOTIFY_PRIVATE,
  KEY_NOTIFY_GROUP,
  KEY_NOTIFY_CHANNEL,
  KEY_IN_APP_BANNER_ENABLED,
  // 音乐/语音/直播默认续播（符合平台惯例）；视频默认不续播。
  KEY_BG_PLAY_MUSIC,
  KEY_BG_PLAY_VOICE,
  KEY_BG_PLAY_LIVE,
  KEY_HIDE_PINNED_DEFAULT,
  KEY_HOLDING_HAND
];

// 平板/宽屏强制单栏（用户要求）：分栏那条路上的媒体查看器走全模态、标题栏不收，
// 平板上有已知问题（issue #201）；给一个出口，也照顾"就想要手机版式"的人。
export const KEY_FORCE_SINGLE_COLUMN: string = 'forceSingleColumn';

const DATA_BOOLEAN_FALSE_DEFAULTS: string[] = [
  KEY_STATUS_FOLLOW_TITLE,
  KEY_ROW_SWIPE_ACTIONS,
  KEY_WEBPUSH_ENABLED,
  KEY_WEBPUSH_ACCEPTED,
  KEY_HMS_CONSENT_DISMISSED,
  KEY_BG_PLAY_VIDEO,
  KEY_AUTOSAVE_PRIVATE,
  KEY_AUTOSAVE_GROUP,
  KEY_AUTOSAVE_CHANNEL,
  KEY_PROXY_AUTO_SWITCH,
  KEY_TRANSLATE_CHATS,
  KEY_TRANSLATE_REPLACE_ORIGINAL,
  KEY_FORCE_SINGLE_COLUMN
];

function applyPowerState(percent: number): void {
  const safePercent = Math.max(0, Math.min(100, Math.round(percent)));
  const threshold = AppStorage.get<number>(KEY_POWER_THRESHOLD) ?? POWER_THRESHOLD_DEFAULT;
  const active = threshold === 101 || (threshold > 0 && safePercent <= threshold);
  const wasActive: boolean = AppStorage.get<boolean>(KEY_POWER_ACTIVE) ?? false;
  AppStorage.setOrCreate(KEY_BATTERY_PERCENT, safePercent);
  AppStorage.setOrCreate(KEY_POWER_ACTIVE, active);
  mirrorChatEnvKey(KEY_POWER_ACTIVE, active);
  // 省电一翻面，「自适应」光感档下的流光 / 按压形变要跟着开关（materialTuning 的 lightEffectOn /
  // interactiveOn 读它）。可点光（util/hdsPointLight）和材质修饰器（util/materialModifier）的缓存都按
  // MATERIAL_EPOCH 分代，读材质的组件也只订阅这个纪元——不 bump 就一直停在旧值上。
  // 只在真的翻面时 bump：电量事件很频繁，每次都 bump 会让所有玻璃面白白重绘。
  if (active !== wasActive) {
    bumpMaterialEpoch();
  }
}

// Read the authoritative SOC instead of trusting event payload field names,
// which differ between OpenHarmony releases.
export function refreshPowerSavingState(): void {
  try {
    applyPowerState(batteryInfo.batterySOC);
  } catch (e) {
    logE(`AppSettings.refreshPowerSavingState failed: ${e}`);
  }
}

function beginBatteryMonitoring(): void {
  if (batterySubscriber !== null) {
    return;
  }
  const info: commonEventManager.CommonEventSubscribeInfo = {
    events: [
      commonEventManager.Support.COMMON_EVENT_BATTERY_CHANGED,
      commonEventManager.Support.COMMON_EVENT_POWER_CONNECTED,
      commonEventManager.Support.COMMON_EVENT_POWER_DISCONNECTED
    ]
  };
  commonEventManager.createSubscriber(info).then(
    (subscriber: commonEventManager.CommonEventSubscriber): void => {
      batterySubscriber = subscriber;
      commonEventManager.subscribe(subscriber, (error, _data): void => {
        // HarmonyOS returns null (rather than undefined) for a successful
        // AsyncCallback error argument on some device releases.
        if (error !== undefined && error !== null && error.code !== 0) {
          logE(`AppSettings battery event failed: ${error.message}`);
          return;
        }
        refreshPowerSavingState();
      });
    }
  ).catch((e: Object): void => {
    logE(`AppSettings battery subscribe failed: ${JSON.stringify(e)}`);
  });
}

function colorModeOf(nightMode: string): ConfigurationConstant.ColorMode {
  if (nightMode === NIGHT_DARK) {
    return ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }
  if (nightMode === NIGHT_LIGHT) {
    return ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  }
  return ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET; // follow the system
}

// Push the stored night mode to the app — NOT_SET means "follow the system".
export function applyNightMode(nightMode: string): void {
  if (appContext === null) {
    return;
  }
  try {
    (appContext as common.Context).getApplicationContext().setColorMode(colorModeOf(nightMode));
  } catch (e) {
    logE(`AppSettings.applyNightMode failed: ${e}`);
  }
}

// Load everything into AppStorage. Call once at startup, before the first page
// renders, so components never flash the default value.
export async function initSettings(context: common.Context): Promise<void> {
  appContext = context;
  try {
    store = await preferences.getPreferences(context, STORE_NAME);
    const s = store as preferences.Preferences;
    AppStorage.setOrCreate(KEY_FOLDER_HAPTIC_STRENGTH, normalizeNavigationHapticStrength(
      await s.get(KEY_FOLDER_HAPTIC_STRENGTH, NAVIGATION_HAPTIC_DEFAULT) as number));
    AppStorage.setOrCreate(KEY_DOCK_HAPTIC_STRENGTH, normalizeNavigationHapticStrength(
      await s.get(KEY_DOCK_HAPTIC_STRENGTH, NAVIGATION_HAPTIC_DEFAULT) as number));
    AppStorage.setOrCreate(KEY_TEXT_SIZE, await s.get(KEY_TEXT_SIZE, TEXT_SIZE_DEFAULT) as number);
    AppStorage.setOrCreate(KEY_SPLIT_NAV_WIDTH, await s.get(KEY_SPLIT_NAV_WIDTH, 0) as number);
    AppStorage.setOrCreate(KEY_BUBBLE_RADIUS, await s.get(KEY_BUBBLE_RADIUS, RADIUS_DEFAULT) as number);
    AppStorage.setOrCreate(KEY_THREE_LINES, await s.get(KEY_THREE_LINES, false) as boolean);
    AppStorage.setOrCreate(KEY_EMOJI_PACK,
      normalizeEmojiPackId(await s.get(KEY_EMOJI_PACK, EMOJI_PACK_SYSTEM) as string));
    AppStorage.setOrCreate(EMOJI_PACK_EPOCH, AppStorage.get<number>(EMOJI_PACK_EPOCH) ?? 0);
    AppStorage.setOrCreate(KEY_REDUCE_ANIM, await s.get(KEY_REDUCE_ANIM, false) as boolean);
    AppStorage.setOrCreate(KEY_PREFER_IPV6, await s.get(KEY_PREFER_IPV6, false) as boolean);
    AppStorage.setOrCreate(KEY_SEND_BY_ENTER,
      await s.get(KEY_SEND_BY_ENTER, defaultSendByEnterForDevice(deviceInfo.deviceType)) as boolean);
    AppStorage.setOrCreate(KEY_IN_APP_BROWSER, await s.get(KEY_IN_APP_BROWSER, true) as boolean);
    AppStorage.setOrCreate(KEY_EXTERNAL_LINK_ACTION,
      await s.get(KEY_EXTERNAL_LINK_ACTION, EXT_LINK_DEFAULT) as string);
    AppStorage.setOrCreate(KEY_APP_LANGUAGE, await s.get(KEY_APP_LANGUAGE, 'default') as string);
    // 默认老交互：升级上来的人不该被换掉肌肉记忆，新方案由设置里主动开。
    AppStorage.setOrCreate(KEY_MSG_GESTURE, await s.get(KEY_MSG_GESTURE, GESTURE_CLASSIC) as string);
    AppStorage.setOrCreate(
      KEY_POWER_THRESHOLD,
      await s.get(KEY_POWER_THRESHOLD, POWER_THRESHOLD_DEFAULT) as number
    );
    for (const key of POWER_BOOLEAN_DEFAULTS) {
      AppStorage.setOrCreate(key, await s.get(key, true) as boolean);
    }
    for (const key of POWER_BOOLEAN_TRUE_EFFECT_DEFAULTS) {
      AppStorage.setOrCreate(key, await s.get(key, true) as boolean);
    }
    for (const key of POWER_BOOLEAN_FALSE_DEFAULTS) {
      AppStorage.setOrCreate(key, await s.get(key, false) as boolean);
    }
    for (const key of DATA_BOOLEAN_TRUE_DEFAULTS) {
      AppStorage.setOrCreate(key, await s.get(key, true) as boolean);
    }
    for (const key of DATA_BOOLEAN_FALSE_DEFAULTS) {
      AppStorage.setOrCreate(key, await s.get(key, false) as boolean);
    }
    AppStorage.setOrCreate(KEY_CACHE_LIMIT, await s.get(KEY_CACHE_LIMIT, CACHE_LIMIT_DEFAULT) as number);
    AppStorage.setOrCreate(KEY_PROXY_SWITCH_DELAY_SEC, normalizeProxySwitchDelay(
      await s.get(KEY_PROXY_SWITCH_DELAY_SEC, PROXY_SWITCH_DELAY_DEFAULT) as number));
    AppStorage.setOrCreate(KEY_PROXY_ORDER, await s.get(KEY_PROXY_ORDER, '') as string);
    // ⚠️ 临时（P6 标定）：走 normalize 而不是直接信落盘值——档位表将来收窄时，
    // 旧值会变成野值，而 cachedCount 收到野值不报错，只是行为不可解释。
    for (const key of DEBUG_DRAWN_KEYS) { AppStorage.setOrCreate(key, await s.get(key, true) as boolean); }
    AppStorage.setOrCreate(KEY_DEBUG_TIMELINE_LAZY, await s.get(KEY_DEBUG_TIMELINE_LAZY, true) as boolean);
    AppStorage.setOrCreate(KEY_DEBUG_DRAWN_HOME_WARMUP, await s.get(KEY_DEBUG_DRAWN_HOME_WARMUP, true) as boolean);
    // Performance recording is session-scoped; never resume a diagnostic run
    // merely because an older build persisted its switch.
    const drawnTrace: boolean = false;
    AppStorage.setOrCreate(KEY_DEBUG_DRAWN_TRACE, drawnTrace); drawnStageMetrics.setEnabled(drawnTrace);
    AppStorage.setOrCreate(KEY_DEBUG_LIST_CACHED,
      normalizeListCachedCount(await s.get(KEY_DEBUG_LIST_CACHED, LIST_CACHED_COUNT_DEFAULT) as number));
    // 屏幕上下边缘的渐变虚化：默认全开，低性能设备可关。V1 走 AppStorage、V2 走 @Trace 单例，
    // seed* 一次写两处（见 util/edgeBlurSetting）。三个子键必须一起播种：只写总开关会让
    // 上次单独关掉的顶部/底部在重启后被默认值盖回开启。
    applySystemMaterial(await s.get(KEY_SYSTEM_MATERIAL, SYSTEM_MATERIAL_DEFAULT) as number);
    seedEdgeBlurOn(
      await s.get(KEY_EDGE_BLUR_ON, EDGE_BLUR_ON_DEFAULT) as boolean,
      await s.get(KEY_EDGE_BLUR_TOP_ON, EDGE_BLUR_TOP_ON_DEFAULT) as boolean,
      await s.get(KEY_EDGE_BLUR_BOTTOM_ON, EDGE_BLUR_BOTTOM_ON_DEFAULT) as boolean);
    // 页面级六项同理：聊天页、聊天列表页、其他页面各一份顶部/底部覆盖。
    seedEdgeBlurPages(
      await s.get(KEY_EDGE_BLUR_CHAT_TOP, EDGE_BLUR_FORCE_OFF) as string,
      await s.get(KEY_EDGE_BLUR_CHAT_BOTTOM, EDGE_BLUR_FORCE_OFF) as string,
      await s.get(KEY_EDGE_BLUR_LIST_TOP, EDGE_BLUR_FORCE_OFF) as string,
      await s.get(KEY_EDGE_BLUR_LIST_BOTTOM, EDGE_BLUR_FORCE_OFF) as string,
      await s.get(KEY_EDGE_BLUR_OTHER_TOP, EDGE_BLUR_FOLLOW) as string,
      await s.get(KEY_EDGE_BLUR_OTHER_BOTTOM, EDGE_BLUR_FOLLOW) as string);
    AppStorage.setOrCreate(KEY_SURFACE_GLASS_ON,
      await s.get(KEY_SURFACE_GLASS_ON, SURFACE_GLASS_ON_DEFAULT) as boolean);
    AppStorage.setOrCreate(KEY_BUBBLE_GLASS_ON,
      await s.get(KEY_BUBBLE_GLASS_ON, BUBBLE_GLASS_ON_DEFAULT) as boolean);
    mirrorChatEnvKey(KEY_BUBBLE_GLASS_ON,
      AppStorage.get<boolean>(KEY_BUBBLE_GLASS_ON) ?? BUBBLE_GLASS_ON_DEFAULT);
    // 气泡玻璃也读这个开关（见 util/chatEnvMirror 里 bubbleMaterialOn 那段）。
    mirrorChatEnvKey(KEY_SURFACE_GLASS_ON,
      AppStorage.get<boolean>(KEY_SURFACE_GLASS_ON) ?? SURFACE_GLASS_ON_DEFAULT);
    AppStorage.setOrCreate(KEY_SURFACE_GLASS_LEVEL,
      await s.get(KEY_SURFACE_GLASS_LEVEL, SURFACE_GLASS_LEVEL_DEFAULT) as number);
    AppStorage.setOrCreate(KEY_BUBBLE_GLASS_LEVEL,
      await s.get(KEY_BUBBLE_GLASS_LEVEL, SURFACE_GLASS_LEVEL_DEFAULT) as number);
    AppStorage.setOrCreate(KEY_MATERIAL_LIGHT,
      await s.get(KEY_MATERIAL_LIGHT, LIGHT_DEFAULT) as string);
    AppStorage.setOrCreate(KEY_MATERIAL_LIGHT_DARK,
      await s.get(KEY_MATERIAL_LIGHT_DARK, LIGHT_DEFAULT) as string);
    AppStorage.setOrCreate(KEY_ACCENT_CUSTOM_ON, await s.get(KEY_ACCENT_CUSTOM_ON, false) as boolean);
    AppStorage.setOrCreate(KEY_BUBBLE_MATERIAL_ON, await s.get(KEY_BUBBLE_MATERIAL_ON, false) as boolean);
    for (const key of APPEARANCE_HEX_KEYS) {
      AppStorage.setOrCreate(key, await s.get(key, '') as string);
    }
    for (const setting of WALLPAPER_NUMBER_SETTINGS) {
      AppStorage.setOrCreate(setting.key,
        await s.get(setting.key, setting.defaultValue) as number);
    }
    AppStorage.setOrCreate(KEY_AUTOPLAY_MUTED, await s.get(KEY_AUTOPLAY_MUTED, true) as boolean);
    AppStorage.setOrCreate(KEY_AUTOPLAY_MAX_MB, await s.get(KEY_AUTOPLAY_MAX_MB, 0) as number);
    AppStorage.setOrCreate(KEY_HOLD_SPEED_LIMIT,
      normalizeHoldSpeedLimit(await s.get(KEY_HOLD_SPEED_LIMIT, HOLD_SPEED_LIMIT_DEFAULT) as number));
    AppStorage.setOrCreate(KEY_VIDEO_DEFAULT_QUALITY,
      normalizeDefaultVideoQuality(await s.get(KEY_VIDEO_DEFAULT_QUALITY, DEFAULT_VIDEO_QUALITY_DEFAULT) as number));
    for (const key of DATA_STRING_KEYS) {
      AppStorage.setOrCreate(key, await s.get(key, '') as string);
    }
    // 保活模式：空值表示老版本只存过布尔键，按 true 迁移成计算任务保持。
    // 显式写过 off 的不能被旧布尔值重新打开。
    const storedKeepAliveMode: string = await s.get(KEY_BACKGROUND_KEEP_ALIVE_MODE, '') as string;
    const legacyKeepAlive: boolean = await s.get(KEY_BACKGROUND_KEEP_ALIVE, false) as boolean;
    const keepAliveMode: string = storedKeepAliveMode === '' && legacyKeepAlive
      ? KEEP_ALIVE_TASK_KEEPING
      : normalizeKeepAliveMode(storedKeepAliveMode);
    if (appContext === context) {
      AppStorage.setOrCreate(KEY_BACKGROUND_KEEP_ALIVE_MODE, keepAliveMode);
      AppStorage.setOrCreate(KEY_BACKGROUND_KEEP_ALIVE, keepAliveMode !== KEEP_ALIVE_OFF);
    }
    // 「最近我主动聊过谁」的名单：从落盘值灌进内存，并把写回的钩子交出去。
    // 系统分享的目标排序要用它（见 util/recentOutgoing）。
    initRecentOutgoing(AppStorage.get<string>(KEY_RECENT_OUTGOING) ?? '',
      (value: string): void => setString(KEY_RECENT_OUTGOING, value));
    // **只播种，不覆盖。** 这个键的所有权在 NetworkStateService：beginNetworkMonitoring()
    // 在 EntryAbility 里比本函数的 await 更早跑完并写入真值，这里若无条件写 'other'
    // 就把它盖掉了；之后网络不变就再没有事件来纠正——2026-09-09 真机上视频预取
    // 53/53 被 network=other 拒、TDLib 也一直被告知 networkTypeOther，就是这个竞争。
    if (!AppStorage.has(KEY_CURRENT_NETWORK_TYPE)) {
      AppStorage.setOrCreate(KEY_CURRENT_NETWORK_TYPE, 'other');
    }
    AppStorage.setOrCreate(KEY_POWER_ACTIVE, false);
    AppStorage.setOrCreate(KEY_BATTERY_PERCENT, 100);
    const night = await s.get(KEY_NIGHT_MODE, NIGHT_SYSTEM) as string;
    AppStorage.setOrCreate(KEY_NIGHT_MODE, night);
    applyNightMode(night);
    recomputeAppearance();
    refreshPowerSavingState();
    beginBatteryMonitoring();
  } catch (e) {
    logE(`AppSettings.initSettings failed: ${e}`);
    // Defaults still populate AppStorage so the UI works without persistence.
    AppStorage.setOrCreate(KEY_HOLD_SPEED_LIMIT, HOLD_SPEED_LIMIT_DEFAULT);
    AppStorage.setOrCreate(KEY_VIDEO_DEFAULT_QUALITY, DEFAULT_VIDEO_QUALITY_DEFAULT);
    AppStorage.setOrCreate(KEY_TEXT_SIZE, TEXT_SIZE_DEFAULT);
    AppStorage.setOrCreate(KEY_SPLIT_NAV_WIDTH, 0);
    seedEdgeBlurOn(EDGE_BLUR_ON_DEFAULT);
    seedEdgeBlurPages(EDGE_BLUR_FORCE_OFF, EDGE_BLUR_FORCE_OFF, EDGE_BLUR_FORCE_OFF, EDGE_BLUR_FORCE_OFF,
      EDGE_BLUR_FOLLOW, EDGE_BLUR_FOLLOW);
    AppStorage.setOrCreate(KEY_BUBBLE_RADIUS, RADIUS_DEFAULT);
    AppStorage.setOrCreate(KEY_THREE_LINES, false);
    AppStorage.setOrCreate(KEY_EMOJI_PACK, EMOJI_PACK_SYSTEM);
    AppStorage.setOrCreate(EMOJI_PACK_EPOCH, AppStorage.get<number>(EMOJI_PACK_EPOCH) ?? 0);
    AppStorage.setOrCreate(KEY_NIGHT_MODE, NIGHT_SYSTEM);
    AppStorage.setOrCreate(KEY_REDUCE_ANIM, false);
    AppStorage.setOrCreate(KEY_PREFER_IPV6, false);
    AppStorage.setOrCreate(KEY_SEND_BY_ENTER, defaultSendByEnterForDevice(deviceInfo.deviceType));
    AppStorage.setOrCreate(KEY_IN_APP_BROWSER, true);
    applySystemMaterial(SYSTEM_MATERIAL_DEFAULT);
    AppStorage.setOrCreate(KEY_MATERIAL_LIGHT, LIGHT_DEFAULT);
    AppStorage.setOrCreate(KEY_MATERIAL_LIGHT_DARK, LIGHT_DEFAULT);
    AppStorage.setOrCreate(KEY_ACCENT_CUSTOM_ON, false);
    AppStorage.setOrCreate(KEY_BUBBLE_MATERIAL_ON, false);
    for (const key of APPEARANCE_HEX_KEYS) {
      AppStorage.setOrCreate(key, '');
    }
    for (const key of DEBUG_DRAWN_KEYS) { AppStorage.setOrCreate(key, true); }
    AppStorage.setOrCreate(KEY_DEBUG_TIMELINE_LAZY, true);
    AppStorage.setOrCreate(KEY_DEBUG_DRAWN_HOME_WARMUP, true);
    AppStorage.setOrCreate(KEY_DEBUG_DRAWN_TRACE, false); drawnStageMetrics.setEnabled(false);
    AppStorage.setOrCreate(KEY_DEBUG_LIST_CACHED, LIST_CACHED_COUNT_DEFAULT); // ⚠️ 临时（P6 标定）
    AppStorage.setOrCreate(KEY_PROXY_SWITCH_DELAY_SEC, PROXY_SWITCH_DELAY_DEFAULT);
    AppStorage.setOrCreate(KEY_PROXY_ORDER, '');
    AppStorage.setOrCreate(KEY_POWER_THRESHOLD, POWER_THRESHOLD_DEFAULT);
    for (const key of POWER_BOOLEAN_DEFAULTS) {
      AppStorage.setOrCreate(key, true);
    }
    for (const key of POWER_BOOLEAN_TRUE_EFFECT_DEFAULTS) {
      AppStorage.setOrCreate(key, true);
    }
    for (const key of POWER_BOOLEAN_FALSE_DEFAULTS) {
      AppStorage.setOrCreate(key, false);
    }
    for (const key of DATA_BOOLEAN_TRUE_DEFAULTS) {
      AppStorage.setOrCreate(key, true);
    }
    for (const key of DATA_BOOLEAN_FALSE_DEFAULTS) {
      AppStorage.setOrCreate(key, false);
    }
    for (const key of DATA_STRING_KEYS) {
      AppStorage.setOrCreate(key, '');
    }
    if (appContext === context) {
      AppStorage.setOrCreate(KEY_BACKGROUND_KEEP_ALIVE_MODE, KEEP_ALIVE_OFF);
      AppStorage.setOrCreate(KEY_BACKGROUND_KEEP_ALIVE, false);
    }
    for (const setting of WALLPAPER_NUMBER_SETTINGS) {
      AppStorage.setOrCreate(setting.key, setting.defaultValue);
    }
    // **只播种，不覆盖。** 这个键的所有权在 NetworkStateService：beginNetworkMonitoring()
    // 在 EntryAbility 里比本函数的 await 更早跑完并写入真值，这里若无条件写 'other'
    // 就把它盖掉了；之后网络不变就再没有事件来纠正——2026-09-09 真机上视频预取
    // 53/53 被 network=other 拒、TDLib 也一直被告知 networkTypeOther，就是这个竞争。
    if (!AppStorage.has(KEY_CURRENT_NETWORK_TYPE)) {
      AppStorage.setOrCreate(KEY_CURRENT_NETWORK_TYPE, 'other');
    }
    AppStorage.setOrCreate(KEY_POWER_ACTIVE, false);
    AppStorage.setOrCreate(KEY_BATTERY_PERCENT, 100);
    refreshPowerSavingState();
    beginBatteryMonitoring();
  }
  // P4 批 0：启动期上面那批 setOrCreate 先于双写接线，收尾整体播种一次镜像。
  pinnedVisibilityDefaults.hidden = AppStorage.get<boolean>(KEY_HIDE_PINNED_DEFAULT) ?? true;
  setHoldingHandEnabled(AppStorage.get<boolean>(KEY_HOLDING_HAND) ?? HOLDING_HAND_DEFAULT);
  seedChatEnvFromStorage();
  const finishRestore: (() => void) | null = settingsReadyResolve;
  if (finishRestore !== null) {
    finishRestore();
  }
}

// 后台补收（HeadlessSync）等无 UI 扩展进程只需要本地通知分类开关与连接偏好，
// 不能调 initSettings（那会触碰深浅色/电池监听/UI 状态镜像）。
export function initHeadlessSettings(context: common.Context): void {
  try {
    const s = preferences.getPreferencesSync(context, { name: STORE_NAME });
    AppStorage.setOrCreate(KEY_NOTIFY_PRIVATE, s.getSync(KEY_NOTIFY_PRIVATE, true) as boolean);
    AppStorage.setOrCreate(KEY_NOTIFY_GROUP, s.getSync(KEY_NOTIFY_GROUP, true) as boolean);
    AppStorage.setOrCreate(KEY_NOTIFY_CHANNEL, s.getSync(KEY_NOTIFY_CHANNEL, true) as boolean);
    AppStorage.setOrCreate(KEY_PREFER_IPV6, s.getSync(KEY_PREFER_IPV6, false) as boolean);
  } catch (e) {
    logE(`AppSettings.initHeadlessSettings failed: ${e}`);
    AppStorage.setOrCreate(KEY_NOTIFY_PRIVATE, true);
    AppStorage.setOrCreate(KEY_NOTIFY_GROUP, true);
    AppStorage.setOrCreate(KEY_NOTIFY_CHANNEL, true);
    AppStorage.setOrCreate(KEY_PREFER_IPV6, false);
  }
}

// WEB 代理配置的落盘形状：secret 字段只可能是空串（正常）或旧版的明文（待迁移）。
// Write-through: AppStorage first (instant UI), Preferences after (durable).
function persist(key: string, value: preferences.ValueType): void {
  if (store === null) {
    return;
  }
  const s = store as preferences.Preferences;
  s.put(key, value).then(() => s.flush()).catch((e: Object) => {
    logE(`AppSettings.persist(${key}) failed: ${JSON.stringify(e)}`);
  });
}

// Persist the explicit selection before teardown can run. Both keys enter one
// preferences flush so a fresh Ability reads a consistent value immediately.
export function saveBackgroundKeepAliveMode(mode: string): void {
  const enabled = mode !== KEEP_ALIVE_OFF;
  AppStorage.setOrCreate(KEY_BACKGROUND_KEEP_ALIVE_MODE, mode);
  AppStorage.setOrCreate(KEY_BACKGROUND_KEEP_ALIVE, enabled);
  const prefs = store;
  if (prefs === null) { return; }
  try {
    if (prefs.getSync(KEY_BACKGROUND_KEEP_ALIVE_MODE, '') === mode &&
      prefs.getSync(KEY_BACKGROUND_KEEP_ALIVE, false) === enabled) { return; }
    prefs.putSync(KEY_BACKGROUND_KEEP_ALIVE_MODE, mode);
    prefs.putSync(KEY_BACKGROUND_KEEP_ALIVE, enabled);
    prefs.flushSync();
  } catch (e) {
    logE(`AppSettings.saveBackgroundKeepAliveMode: ${e.message}`);
  }
}

export function setSystemMaterialLevel(level: number): void {
  const normalized: number = normalizeSystemMaterial(level);
  applySystemMaterial(normalized);
  persist(KEY_SYSTEM_MATERIAL, normalized);
  bumpMaterialEpoch();
  recomputeAppearance();
}

export function setNumber(key: string, value: number): void {
  if (key === KEY_FOLDER_HAPTIC_STRENGTH || key === KEY_DOCK_HAPTIC_STRENGTH) {
    value = normalizeNavigationHapticStrength(value);
  }
  if (key === KEY_HOLD_SPEED_LIMIT) { value = normalizeHoldSpeedLimit(value); }
  if (key === KEY_VIDEO_DEFAULT_QUALITY) { value = normalizeDefaultVideoQuality(value); }
  AppStorage.setOrCreate(key, value);
  mirrorChatEnvKey(key, value);
  persist(key, value);
  if (key === KEY_VIDEO_DEFAULT_QUALITY) {
    publishVideoDefaultQuality(value);
  }
  if (key === KEY_POWER_THRESHOLD) {
    refreshPowerSavingState();
  }
}

export function setBoolean(key: string, value: boolean): void {
  if (key === KEY_DEBUG_DRAWN_TRACE) { drawnStageMetrics.setEnabled(value); }
  if (key === KEY_HIDE_PINNED_DEFAULT) {
    pinnedVisibilityDefaults.hidden = value;
  }
  if (key === KEY_HOLDING_HAND) {
    setHoldingHandEnabled(value);
  }
  // 边缘虚化的三个布尔键各自只改自己那一个字段：写总开关时不能连带把顶部/底部
  // 重置成默认值（用户可能刚单独关掉顶部），而 V2 消费方只读 @Trace 单例，
  // 必须由这里的 setter 同步过去。
  if (key === KEY_EDGE_BLUR_ON) { setEdgeBlurMaster(value); }
  if (key === KEY_EDGE_BLUR_TOP_ON) { setEdgeBlurTop(value); }
  if (key === KEY_EDGE_BLUR_BOTTOM_ON) { setEdgeBlurBottom(value); }
  if (key === KEY_CRASH_UPLOAD) {
    // 崩溃上报的开关额外落一个标记文件。扩展进程读不到 AppStorage、也不能
    // import 这个模块（会把 ArkUI 依赖拖进那个没有 ArkUI 的进程），标记文件
    // 是它唯一能看见用户选择的方式。见 services/crashRecordStore。
    setCrashUploadOptOut(!value);
  }
  AppStorage.setOrCreate(key, value);
  mirrorChatEnvKey(key, value);
  persist(key, value);
  if (key === KEY_VIDEO_AUTO_PRELOAD) {
    publishVideoPreload(value);
  }
}

export function setString(key: string, value: string): void {
  // 六个页面级覆盖（内部 follow / on / off）同样要同步单例，否则 V2 的聊天页
  // 读不到刚改的值，切回页面仍是旧档。
  applyEdgeBlurPageValue(key, value);
  AppStorage.setOrCreate(key, value);
  mirrorChatEnvKey(key, value);
  persist(key, value);
}

function boolValue(key: string, fallback: boolean): boolean {
  return AppStorage.get<boolean>(key) ?? fallback;
}

// --- 整聊天翻译的会话例外 -----------------------------------------------
//
// 名单存成逗号分隔的字符串而不是数组：preferences 只收基本类型，而这个名单
// 通常是空的或只有几项，解析成本可以忽略。

function chatIdList(key: string): string[] {
  const raw = AppStorage.get<string>(key) ?? '';
  return raw === '' ? [] : raw.split(',');
}

function setChatIdInList(key: string, chatId: number, member: boolean): void {
  const id = `${chatId}`;
  const list = chatIdList(key);
  const at = list.indexOf(id);
  if (member && at < 0) {
    list.push(id);
  } else if (!member && at >= 0) {
    list.splice(at, 1);
  } else {
    return; // 已经是目标状态
  }
  setString(key, list.join(','));
}

export function translateOptedOut(chatId: number): boolean {
  return chatIdList(KEY_TRANSLATE_OPT_OUT).indexOf(`${chatId}`) >= 0;
}

export function setTranslateOptedOut(chatId: number, optedOut: boolean): void {
  setChatIdInList(KEY_TRANSLATE_OPT_OUT, chatId, optedOut);
}

export function translateOptedIn(chatId: number): boolean {
  return chatIdList(KEY_TRANSLATE_OPT_IN).indexOf(`${chatId}`) >= 0;
}

export function setTranslateOptedIn(chatId: number, optedIn: boolean): void {
  setChatIdInList(KEY_TRANSLATE_OPT_IN, chatId, optedIn);
}

export function autosaveEnabled(scope: string): boolean {
  if (scope === 'channel') { return boolValue(KEY_AUTOSAVE_CHANNEL, false); }
  if (scope === 'group') { return boolValue(KEY_AUTOSAVE_GROUP, false); }
  return boolValue(KEY_AUTOSAVE_PRIVATE, false);
}

export function setNightMode(value: string): void {
  AppStorage.setOrCreate(KEY_NIGHT_MODE, value);
  persist(KEY_NIGHT_MODE, value);
  applyNightMode(value);
}

// Read helpers for non-component code (components use @StorageProp instead).
export function textSize(): number {
  return AppStorage.get<number>(KEY_TEXT_SIZE) ?? TEXT_SIZE_DEFAULT;
}

export function reduceAnimations(): boolean {
  return AppStorage.get<boolean>(KEY_REDUCE_ANIM) ?? false;
}

export function powerSavingActive(): boolean {
  return AppStorage.get<boolean>(KEY_POWER_ACTIVE) ?? false;
}

export function powerFeatureEnabled(key: string): boolean {
  return (AppStorage.get<boolean>(key) ?? true) && !powerSavingActive();
}

export function powerGroupFeatureEnabled(groupKey: string, key: string): boolean {
  return powerFeatureEnabled(groupKey) && powerFeatureEnabled(key);
}

export function powerAnimationDuration(key: string, duration: number): number {
  return powerFeatureEnabled(key) ? duration : 0;
}

export function powerGroupAnimationDuration(groupKey: string, key: string, duration: number): number {
  return powerGroupFeatureEnabled(groupKey, key) ? duration : 0;
}
