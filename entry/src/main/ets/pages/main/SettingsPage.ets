import { HomeConversationPanel } from '../chatlist/HomeConversationPanel';
import { TopGlassAction } from '../chatlist/TopGlassAction';
import { SettingsSearchInput } from './SettingsSearchInput';
import { SettingIconTone, SettingsEntryRow, settingsToneBg, settingsToneFg } from './SettingsEntryRow';
import { GLASS_OUTLINE_COLOR } from '../../util/bubbleTail';
import { showToast } from '../../util/toast';
import { SplitPanePlaceholder } from '../common/SplitPanePlaceholder';
import { homeCardBottomMarginVp, homeCardMarginVp } from '../../util/pageMargin';
import { edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, edgeBlurOtherBottomOn
} from '../../util/edgeBlurSetting';
import {
  HEIGHT_BP_LG, KEY_HEIGHT_BREAKPOINT, KEY_WINDOW_PORTRAIT, KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM, isSplitByBreakpoint
} from '../../util/layoutBreakpoint';
import { ComponentContent, router, promptAction } from '@kit.ArkUI';
import { flushPendingNavs } from '../../util/pendingNavFlush';
import {
  KEY_SURFACE_GLASS_ON, SURFACE_GLASS_EPOCH, SURFACE_GLASS_ON_DEFAULT,
  surfaceGlassFill
} from '../../util/surfaceGlass';
import { HdsNavigation } from '@kit.UIDesignKit';
import {
  addTdAccount, getActiveTdAccountSlot, getTdAccounts, getTdClient,
  logoutCurrentTdAccount, removeDuplicateTdAccountsForActive,
  switchTdAccount, updateActiveTdAccountProfile
} from '../../tdkit/Globals';
import { TD_ACCOUNT_REGISTRY_EPOCH, TdAccountSummary, accountRegistry } from '../../tdkit/AccountRegistry';
import { ProfileStore } from '../../store/ProfileStore';
import { AvatarView } from '../chatlist/AvatarView';
import { TgsStickerView } from '../chat/TgsStickerView';
import { WebmStickerView } from '../chat/WebmStickerView';
import { TdObject, TdRequest, TdError } from '../../tdkit/TdTypes';
import {
  COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_ICON_SECONDARY, COLOR_TEXT_SECONDARY
} from '../../util/theme';
import { floatingLiveWindow } from '../chat/LiveFloatingWindow';
import { switchAccountWithLiveWindow } from '../../util/accountSwitch';
import { STORAGE_UPDATE_AVAILABLE } from '../../services/UpdateChecker';
import {
  KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration, KEY_SPLIT_NAV_WIDTH, KEY_FORCE_SINGLE_COLUMN
} from '../../store/AppSettings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { str } from '../../util/strings';
import { logE } from '../../util/log';
import { readableContentWidth } from '../../util/contentWidth';
import { registerStack, unregisterStack, NavStackLike } from '../../util/navStacks';
import { navigateToSetting, navigateToSettingInChat } from '../../util/settingsNav';
import { splitContentMinWidth, splitNavMaxWidth, splitNavMinWidth } from '../../util/splitMetrics';
import { SHEET_LIFECYCLE_MODIFIER } from '../../util/navSheetLifecycle';
import { SplitPlaceholderHolder } from '../../util/splitPlaceholderHolder';
import { KEY_APP_DARK } from '../../util/theme';
import {
  KEY_WINDOW_DECOR_IMMERSIVE, KEY_WINDOW_TITLE_AVOID_RIGHT_VP, rightCornerAvoidForPane
} from '../../util/windowDecorPolicy';

import { rememberSplitNavWidth, resolveSplitNavWidth } from '../../util/splitNavWidth';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { mainPageFill } from '../../util/theme';
import { KEY_APP_BG_ON } from '../../store/AppSettings';
import { emojiStatusVisible } from '../../util/emojiStatus';

// 卡片与消息气泡使用同档透明度的颜色填充；关闭整体材质时保持实色。
const CARD_BG: ResourceColor = $r('app.color.surface');
const CARD_RADIUS: number = 16;
const TOP_BAR_HEIGHT: number = 60;
const TOP_ACTION_SIZE: number = 46;
const PROFILE_LOAD_TIMEOUT_MS: number = 8000;

// 设置页签分栏时左栏的实际宽度，vp。与聊天页签的 NAV_BAR_WIDTH_KEY 同一个用途、
// **另一个键**：两个页签各有一个 HdsNavigation、各自 enableDragBar(true)，用户
// 把其中一条分割线拖开之后两边的左栏宽度就不再相等，共用一个键会让 dock 在其中
// 一个页签上与左栏错开。
export const SETTINGS_NAV_BAR_WIDTH_KEY: string = 'settingsNavBarWidth';

// 设置页签的 navBar 此刻是否可见。**等价于「不是（单栏且设置栈非空）」**，
// 与 CHAT_NAV_BAR_VISIBLE_KEY 同构：分栏（平板）下左栏常驻，恒为 true；单栏
// （手机）下推入任何设置子页后 navBar 被系统隐藏，false。
// MainScreen 靠它决定悬浮 dock 藏不藏——子页迁成 NavDestination 之后不再是盖住
// 整个 MainScreen 的整页 router 页，dock 会浮在子页上，必须显式藏。
export const SETTINGS_NAV_BAR_VISIBLE_KEY: string = 'settingsNavBarVisible';

// 分栏且右栏栈空时的占位。官方明确它仅在分栏模式下展示、不受路由栈管理、
// 不可获焦、不响应事件，是纯展示层；单栏模式（手机）下永远不出现。
//
// 写成模块级函数而不是 struct 里的 @Builder 成员：splitPlaceholder 收的是
// ComponentContent，要 wrapBuilder() 包一层，而 wrapBuilder 只接全局 @Builder。
// 与 ChatListPage 的 splitPanePlaceholder、ContactsPage 的
// contactsSplitPlaceholder 同一个形状，只是文案不同。
@Builder
function settingsSplitPlaceholder(): void {
  SplitPanePlaceholder({ message: $r('app.string.split_pick_a_setting'), chatList: false });
}

interface SettingItem {
  icon: string;
  tone: SettingIconTone;
  title: string;
  subtitle: string;
  page: string; // route to open ('' = not implemented yet)
  // 路由表（router_map.json）里的 NavDestination 名。有值的条目走设置页签自己的
  // NavPathStack（平板上落在右栏），没值的继续走 router.pushUrl 整页跳转。
  // 十六个子页是一页一页迁的，这个字段就是迁与没迁的分界——迁完之后它会变成
  // 必填、page 随之消失。
  dest?: string;
  keywords?: string;
}

interface SettingGroup {
  title: string;
  items: SettingItem[];
}

// 账号 opens the same editor as 个人资料 → 编辑信息 (name, bio, username,
// birthday) — one page, two entry points, as in the official clients.
// A function, not a const: the labels come from str(), which resolves when it
// is called. A module-level array would be built the first time this module is
// imported — before the string source is installed — and would then keep that
// language forever. They are plain strings rather than $r() because the search
// box below filters on them, and a Resource cannot be compared or lowercased.
function settingGroups(): SettingGroup[] {
  return [
  {
    title: str('settings_group_account'),
    items: [
      { icon: 'sys.symbol.person', tone: 'mint', title: str('settings_account'), subtitle: str('settings_account_sub'),
        page: 'pages/main/AccountEditPage',
        dest: 'AccountEditPage',
        keywords: [
          str('ap_settings_moved_kw_profile'),
          str('ap_account_colors_title'),
          str('accent_name_colour'),
          str('accent_profile_colour')
        ].join(' ') },
      { icon: 'sys.symbol.paintpalette', tone: 'peach', title: str('settings_chat'),
        subtitle: str('settings_chat_sub'), page: 'pages/main/ChatSettingsPage',
        dest: 'ChatSettingsPage',
        keywords: [
          str('ap_settings_moved_kw_appearance'),
          str('ap_display_mode'),
          str('appearance_accent'),
          str('chat_settings_material_section'),
          str('app_icon_title'),
          str('ap_bubbles_title'),
          str('ap_chat_list_title'),
          str('ap_emoji_title'),
          str('ap_app_bg_title'),
          str('ap_chat_bg_title'),
          str('settings_edge_blur_master'),
          str('chat_settings_force_single')
        ].join(' ') },
      { icon: 'sys.symbol.hand_thumbsup', tone: 'indigo', title: str('settings_interaction'),
        subtitle: str('settings_interaction_sub'), page: 'pages/main/InteractionSettingsPage',
        dest: 'InteractionSettingsPage',
        keywords: [
          str('ap_settings_moved_kw_interaction'),
          str('chat_settings_hide_pinned'),
          str('chat_settings_send_by_enter'),
          str('chat_settings_in_app_browser'),
          str('ix_link_group'),
          str('ix_holding_hand')
        ].join(' ') },
      { icon: 'sys.symbol.face_smiling', tone: 'rose', title: str('settings_stickers'),
        subtitle: str('settings_stickers_sub'), page: 'pages/main/StickerSetsPage',
        dest: 'StickerSetsPage' },
      { icon: 'sys.symbol.star', tone: 'gold', title: str('settings_emoji_status'),
        subtitle: str('settings_emoji_status_sub'), page: 'pages/main/EmojiStatusPage',
        dest: 'EmojiStatusPage' },
      { icon: 'sys.symbol.folder', tone: 'sky', title: str('settings_folders'),
        subtitle: str('settings_folders_sub'), page: 'pages/main/ChatFoldersPage',
        dest: 'ChatFoldersPage' },
      { icon: 'sys.symbol.bell', tone: 'rose', title: str('settings_notifications'),
        subtitle: str('settings_notifications_sub'), page: 'pages/main/NotificationSettingsPage',
        dest: 'NotificationSettingsPage' },
      { icon: 'sys.symbol.translate', tone: 'indigo', title: str('language_title'),
        subtitle: str('settings_language_sub'), page: 'pages/main/LanguagePage',
        dest: 'LanguagePage' }
    ]
  },
  {
    title: str('settings_group_privacy'),
    items: [
      { icon: 'sys.symbol.lock_fill', tone: 'mint', title: str('settings_privacy'),
        subtitle: str('settings_privacy_sub'), page: 'pages/main/PrivacySecurityPage',
        dest: 'PrivacySecurityPage' },
      { icon: 'sys.symbol.nosign', tone: 'rose', title: str('mf_title'),
        subtitle: str('mf_settings_sub'), page: 'pages/main/MessageFilterPage',
        dest: 'MessageFilterPage' },
      { icon: 'sys.symbol.computer', tone: 'sky', title: str('settings_devices'),
        subtitle: str('settings_devices_sub'), page: 'pages/main/ActiveSessionsPage',
        dest: 'ActiveSessionsPage' }
    ]
  },
  {
    title: str('settings_group_storage'),
    items: [
      { icon: 'sys.symbol.arrow_down_circle', tone: 'sky', title: str('dc_title'),
        subtitle: str('dc_settings_sub'), page: 'pages/main/DownloadCenterPage',
        dest: 'DownloadCenterPage' },
      { icon: 'sys.symbol.data_proportion', tone: 'indigo', title: str('settings_data'),
        subtitle: str('settings_data_sub'), page: 'pages/main/DataStoragePage',
        dest: 'DataStoragePage' },
      { icon: 'sys.symbol.link', tone: 'mint', title: str('settings_proxy'),
        subtitle: str('settings_proxy_sub'), page: 'pages/main/ProxyPage',
        dest: 'ProxyPage' },
      { icon: 'sys.symbol.battery_100percent', tone: 'gold', title: str('settings_power'),
        subtitle: str('settings_power_sub'), page: 'pages/main/PowerUsagePage',
        dest: 'PowerUsagePage',
        keywords: [
          str('ap_settings_moved_kw_power'),
          str('chat_settings_reduce_anim'),
          str('ap_power_material_link')
        ].join(' ') },
      { icon: 'sys.symbol.picture', tone: 'peach', title: str('settings_media'),
        subtitle: str('settings_media_sub'), page: 'pages/main/MediaSettingsPage',
        dest: 'MediaSettingsPage' },
      { icon: 'sys.symbol.music_note_list', tone: 'rose', title: str('mc_title'),
        subtitle: str('mc_settings_sub'), page: 'pages/music/MusicCenterPage',
        dest: 'MusicCenterPage' }
    ]
  },
  {
    title: str('settings_about'),
    items: [
      { icon: 'sys.symbol.doc_text', tone: 'indigo', title: str('diag_title'),
        subtitle: str('diag_sub'), page: 'pages/main/DiagnosticsPage',
        dest: 'DiagnosticsPage' },
      { icon: 'sys.symbol.info_circle', tone: 'mint', title: str('settings_about'),
        subtitle: str('settings_about_sub'), page: 'pages/main/AboutPage',
        dest: 'AboutPage' }
    ]
  }
  ];
}

// The settings tab: user header (avatar with camera badge, name, phone·username)
// followed by the grouped list of setting entries.
@Preview
// 组件冻结：这四个页签由 MainScreen 的 Tabs 保活，同一时刻只有一个在屏上，
// 其余三棵树却照样响应各自 store 的状态更新、照样重跑 build。冻结之后非
// 激活的页签不再刷新，切回来时框架补上延后的那次更新。
@Component({ freezeWhenInactive: true })
export struct SettingsPage {
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) private edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_OTHER_BOTTOM) private edgeBlurOtherBottom: string = EDGE_BLUR_FOLLOW;
  // 由 MainScreen 算好写进来的「APP 壁纸生效中」，见 store/AppSettings。
  @StorageProp(KEY_APP_BG_ON) private appWallpaperOn: boolean = false;
  @StorageProp(APPEARANCE_EPOCH) appearanceEpoch: number = 0;
  // 强调色是 theme 里的活绑定，读一次 epoch 让 ArkUI 记下依赖，用户改色后即时重绘。
  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  private settingsScroller: Scroller = new Scroller();
  // 滚动区实测高度（vp）：linearGradientBlur 的 fractionStops 按实际高度归一化。
  @State private settingsViewH: number = 0;
  // 设置页签的路由栈。已迁成 HdsNavDestination 的子页推进这里；平板上它就是
  // 右栏，手机上它盖住整个页签（HdsNavigation 默认 Auto，<600vp 单栏）。
  private settingsStack: NavPathStack = new NavPathStack();
  // 右栏空态。ComponentContent 是节点实体，建一次留着——每次 build 都 new 一个
  // 等于每帧重建一棵子树。
  private splitPlaceholder: SplitPlaceholderHolder = new SplitPlaceholderHolder();
  // 右栏空态是一棵脱离主树的 ComponentContent，深浅色切换不会重解析它的资源
  // ——必须自己丢掉重建，否则夜间模式下左栏和会话页都变深、只有右栏空态还是
  // 浅色（平板实测）。详见 util/splitPlaceholderHolder。
  @StorageProp(KEY_APP_DARK) @Watch('onAppDarkChanged') private appDark: boolean = false;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp(KEY_WINDOW_DECOR_IMMERSIVE) private windowDecorImmersive: boolean = false;
  @StorageProp(STORAGE_UPDATE_AVAILABLE) updateAvailable: boolean = false;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  // 平板上不把一列内容拉满整屏——见 util/contentWidth。窗口宽（不是屏幕宽），
  // 分屏 / 悬浮窗 / 折叠屏改变窗口时 EntryAbility 的 windowSizeChange 会刷新它。
  @StorageProp('screenWidthVp') screenW: number = 360;
  // 设置里的「强制单栏」（宽屏也当手机用）。
  @StorageProp(KEY_FORCE_SINGLE_COLUMN) forceSingleColumn: boolean = false;
  // 左栏壳（分栏时铺在会话列表栏里，见 util/leftPaneState）：同一份 settingsBody、
  // 另一副壳——不注册页签级栈、不写 NAV_BAR 显隐键，子页交给页签实例接。
  @Prop paneMode: boolean = false;
  // 分栏判据读系统横向 + 纵向断点（util/layoutBreakpoint.isSplitByBreakpoint）——只看宽的话
  // 手机一转横屏就被当成平板（#125）。
  @StorageProp('screenHeightVp') screenH: number = 780;
  // 系统断点（util/layoutBreakpoint）：分栏判据读它，不再按窗口宽高自己算。
  @StorageProp(KEY_WIDTH_BREAKPOINT) widthBp: number = WIDTH_BP_SM;
  @StorageProp(KEY_HEIGHT_BREAKPOINT) heightBp: number = HEIGHT_BP_LG;
  @StorageProp(KEY_WINDOW_PORTRAIT) windowPortrait: boolean = true;
  // 平板分栏下记住的左栏宽度（issue #106），见 util/splitNavWidth。
  @StorageProp(KEY_SPLIT_NAV_WIDTH) private savedNavW: number = 0;
  // The setting titles come from str() rather than $r() so the search box can
  // filter on them, which means they do not re-resolve by themselves. Observing
  // the epoch is what rebuilds this list when the language changes.
  @StorageProp(LANGUAGE_EPOCH) @Watch('rebuildFilteredGroups') languageEpoch: number = 0;
  // 整体颜色材质：开关和档位都要能立刻重绘。开关本身是 AppStorage 键，
  // 档位走 epoch（surfaceGlass 是 util，订阅不了 AppStorage，同 MATERIAL_EPOCH 的做法）。
  @StorageProp(KEY_SURFACE_GLASS_ON) private surfaceGlassOn: boolean = SURFACE_GLASS_ON_DEFAULT;
  @StorageProp(SURFACE_GLASS_EPOCH) private surfaceGlassEpoch: number = 0;
  @StorageProp(KEY_WINDOW_TITLE_AVOID_RIGHT_VP) private titleButtonAvoidRightVp: number = 0;

  // `this.surfaceGlassEpoch >= 0` 恒真，**但不能删**：@StorageProp 只有在 build
  // 链路里被真正读到才建立依赖，光声明不读，改设置时页面不会重绘。
  private glassOn(): boolean {
    return this.surfaceGlassOn && this.surfaceGlassEpoch >= 0;
  }

  private isSplitLayout(): boolean {
    return isSplitByBreakpoint(this.widthBp, this.heightBp, this.forceSingleColumn, this.windowPortrait);
  }

  private topBarRightAvoid(): number {
    return rightCornerAvoidForPane(
      this.titleButtonAvoidRightVp,
      !this.paneMode && !this.isSplitLayout()
    );
  }

  private cardFill(): ResourceColor {
    return this.glassOn() ? surfaceGlassFill(CARD_BG) : CARD_BG;
  }

  @StorageLink('tdAccountRegistryEpoch') @Watch('onAccountRegistryEpoch')
  accountRegistryEpoch: number = 0;
  @State myId: number = 0;
  @State name: string = '';
  @State initials: string = '?';
  @State avatarPath: string = '';
  @State avatarAnimPath: string = '';
  @State statusEmojiPath: string = '';
  @State statusEmojiFormat: string = '';
  @State statusEmojiUid: string = '';
  @State phone: string = '';
  @State usernames: string[] = [];
  @State accounts: TdAccountSummary[] = [];
  @State activeSlotId: string = '';
  @State switchingSlotId: string = '';
  @State profileLoading: boolean = true;
  @State profileError: string = '';
  @State profileSkeletonBright: boolean = false;
  @State accountActionError: string = '';
  @State accountActionRetry: string = '';
  @State accountActionTarget: string = '';
  @State settingsSearchOpen: boolean = false;
  @State @Watch('rebuildFilteredGroups') settingsQuery: string = '';
  @State private displayedGroups: SettingGroup[] = [];
  @State private topBarWidthVp: number = 0;

  private compactSearchTopBar(): boolean {
    return this.topBarWidthVp > 0 && this.topBarWidthVp < 260;
  }
  @State accountNavigationLocked: boolean = false;
  @State openingSettingPage: string = '';
  private store: ProfileStore | null = null;
  private unsub: (() => void) | null = null;
  private profileLoadSequence: number = 0;
  private profileLoadTimer: number = -1;
  private accountNavigationTimer: number = -1;
  private settingNavigationTimer: number = -1;
  private profileSkeletonTimer: number = -1;


  aboutToAppear(): void {
    this.rebuildFilteredGroups();
    // 左栏壳：栈与 NAV_BAR 键都是页签级的东西，壳里不该有第二份（注册进去会
    // 把 settingsNav 的目的地推到一个看不见的栈上）。只做数据加载。
    if (this.paneMode) {
      this.reloadAccounts();
      this.loadProfile();
      return;
    }
    // 全局注册表取栈：设置子页的跳转不止本页这一个入口——tg://settings/... 深链
    // 在页面之外触发，拿不到组件上下文（openTelegramLink.openSettingsSection）。
    // 见 util/navStacks.ets 的说明。
    registerStack('settings', this.settingsStack as NavStackLike);
    // 栈没注册时被挂起的跳转（冷启动点通知、登录前的深链）在这里放出去。
    // **延一拍**：官方明确"不建议在 aboutToAppear 中操作栈，此时页面还未构建
    // 完成"，而这里正是 aboutToAppear。见 util/pendingNav 的事故说明。
    setTimeout((): void => { flushPendingNavs('settings', this.settingsStack as NavStackLike); }, 0);

    AppStorage.setOrCreate<boolean>(SETTINGS_NAV_BAR_VISIBLE_KEY, false);
    this.reloadAccounts();
    this.loadProfile();
  }

  // 夜间模式切换：右栏空态要整棵重建，见字段处的说明。
  private onAppDarkChanged(): void {
    this.splitPlaceholder.invalidate();
  }

  aboutToDisappear(): void {
    unregisterStack('settings', this.settingsStack as NavStackLike);
    if (!this.paneMode) { AppStorage.setOrCreate<boolean>(SETTINGS_NAV_BAR_VISIBLE_KEY, false); }
    // ComponentContent 是脱离组件树管理的节点实体，得自己释放。
    this.splitPlaceholder.dispose();
    this.profileLoadSequence++;
    this.clearProfileLoadTimer();
    this.closeProfileStore();
    this.releaseAccountNavigation();
    this.releaseSettingNavigation();
    this.settingsSearchOpen = false;
    this.settingsQuery = '';
    this.stopProfileSkeletonPulse();
    this.accountActionError = '';
    this.accountActionRetry = '';
    this.accountActionTarget = '';
  }

  private loadProfile(): void {
    const sequence = ++this.profileLoadSequence;
    this.clearProfileLoadTimer();
    this.closeProfileStore();
    this.profileLoading = true;
    this.profileError = '';
    this.startProfileSkeletonPulse();
    const req: TdRequest = { '@type': 'getMe' };
    getTdClient().send(req, PROFILE_LOAD_TIMEOUT_MS).then((me: TdObject): void => {
      if (sequence !== this.profileLoadSequence) {
        return;
      }
      this.myId = (me['id'] as number | undefined) ?? 0;
      if (this.myId === 0) {
        this.profileLoading = false;
        this.profileError = str('settings_account_unreadable');
        this.stopProfileSkeletonPulse();
        return;
      }
      const store = new ProfileStore(getTdClient(), this.myId);
      this.store = store;
      this.unsub = store.subscribe(() => { this.refresh(); });
      store.open();
      this.profileLoadTimer = setTimeout((): void => {
        this.profileLoadTimer = -1;
        if (sequence === this.profileLoadSequence && this.profileLoading) {
          this.profileLoading = false;
          this.profileError = str('settings_profile_timeout');
          this.stopProfileSkeletonPulse();
        }
      }, PROFILE_LOAD_TIMEOUT_MS);
    }).catch((e: TdError): void => {
      if (sequence !== this.profileLoadSequence) {
        return;
      }
      this.clearProfileLoadTimer();
      this.profileLoading = false;
      this.profileError = str('settings_profile_failed');
      this.stopProfileSkeletonPulse();
      logE(`SettingsPage.getMe failed: ${e.message}`);
    });
  }

  private startProfileSkeletonPulse(): void {
    if (this.profileSkeletonTimer !== -1 ||
      powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 1) === 0) {
      return;
    }
    this.profileSkeletonTimer = setInterval((): void => {
      this.profileSkeletonBright = !this.profileSkeletonBright;
    }, 680);
  }

  private stopProfileSkeletonPulse(): void {
    if (this.profileSkeletonTimer !== -1) {
      clearInterval(this.profileSkeletonTimer);
      this.profileSkeletonTimer = -1;
    }
    this.profileSkeletonBright = false;
  }

  private closeProfileStore(): void {
    if (this.unsub !== null) { this.unsub(); this.unsub = null; }
    if (this.store !== null) { this.store.close(); this.store = null; }
  }

  private clearProfileLoadTimer(): void {
    if (this.profileLoadTimer !== -1) {
      clearTimeout(this.profileLoadTimer);
      this.profileLoadTimer = -1;
    }
  }

  private refresh(): void {
    const s = this.store;
    if (s === null) {
      return;
    }
    this.name = s.name;
    this.initials = s.initials;
    this.avatarPath = s.avatarPath;
    this.avatarAnimPath = s.avatarAnimPath;
    this.statusEmojiPath = s.statusEmojiPath;
    this.statusEmojiFormat = s.statusEmojiFormat;
    this.statusEmojiUid = s.statusEmojiUid;
    this.phone = s.phone;
    this.usernames = s.usernames;
    if (this.name !== '') {
      this.clearProfileLoadTimer();
      this.profileLoading = false;
      this.profileError = '';
      this.stopProfileSkeletonPulse();
    }
    updateActiveTdAccountProfile(
      this.myId,
      this.name,
      this.phone,
      this.usernames.length > 0 ? this.usernames[0] : '',
      this.avatarPath
    );
  }

  private onAccountRegistryEpoch(): void {
    this.reloadAccounts();
  }

  private reloadAccounts(): void {
    removeDuplicateTdAccountsForActive();
    this.accounts = getTdAccounts();
    this.activeSlotId = getActiveTdAccountSlot();
  }

  private accountInitials(account: TdAccountSummary): string {
    const trimmed = account.name.trim();
    if (trimmed === '') { return '?'; }
    const parts = trimmed.split(' ').filter((part: string): boolean => part !== '');
    if (parts.length >= 2) {
      return `${parts[0].substring(0, 1)}${parts[parts.length - 1].substring(0, 1)}`.toUpperCase();
    }
    return trimmed.substring(0, Math.min(2, trimmed.length)).toUpperCase();
  }

  private accountSubtitle(account: TdAccountSummary): string {
    if (account.pendingLogin) { return str('settings_tap_to_sign_in'); }
    const parts: string[] = [];
    if (account.phone !== '') { parts.push(`+${account.phone}`); }
    if (account.username !== '') { parts.push(`@${account.username}`); }
    return parts.length > 0 ? parts.join('  ·  ') : str('settings_telegram_account');
  }

  private otherAccounts(): TdAccountSummary[] {
    return this.accounts.filter(
      (account: TdAccountSummary): boolean =>
        account.slotId !== this.activeSlotId && !account.pendingLogin
    );
  }

  private rebuildFilteredGroups(): void {
    const query = this.settingsQuery.trim().toLowerCase();
    if (query === '') {
      this.displayedGroups = settingGroups();
      return;
    }
    const groups: SettingGroup[] = [];
    for (const group of settingGroups()) {
      const items = group.items.filter((item: SettingItem): boolean =>
        item.title.toLowerCase().includes(query) ||
        item.subtitle.toLowerCase().includes(query) ||
        ((item.keywords ?? '').toLowerCase().includes(query)) ||
        group.title.toLowerCase().includes(query)
      );
      if (items.length > 0) {
        groups.push({ title: group.title, items });
      }
    }
    this.displayedGroups = groups;
  }

  private closeSettingsSearch(): void {
    this.settingsSearchOpen = false;
    this.settingsQuery = '';
  }

  private openAccountEditor(): void {
    if (this.profileError !== '') {
      this.loadProfile();
      return;
    }
    if (this.profileLoading || this.switchingSlotId !== '' ||
      this.accountNavigationLocked || this.openingSettingPage !== '') {
      return;
    }
    this.accountNavigationLocked = true;
    this.accountNavigationTimer = setTimeout((): void => {
      this.accountNavigationTimer = -1;
      this.accountNavigationLocked = false;
    }, 600);
    // 头像这条入口和列表里那条「账号」是同一个页面，AccountEditPage 已经迁成
    // NavDestination、从 main_pages.json 摘掉，router.pushUrl 对它必然失败，
    // 所以这里也改走 navigateToSetting——和 pushSettingDestination 同一个漏斗。
    // 搜索态下 HdsNavigation 整个不在树上，推栈没有容器渲染，推之前先关搜索
    //（理由见 pushSettingDestination 里那段注释）。
    if (this.settingsSearchOpen) {
      this.settingsSearchOpen = false;
      this.settingsQuery = '';
    }
    if (navigateToSetting('AccountEditPage')) {
      return;
    }
    logE('SettingsPage.openAccountEditor failed: settings stack missing');
    showToast($r('app.string.settings_open_profile_failed'), 1800);
    this.releaseAccountNavigation();
  }

  private releaseAccountNavigation(): void {
    if (this.accountNavigationTimer !== -1) {
      clearTimeout(this.accountNavigationTimer);
      this.accountNavigationTimer = -1;
    }
    this.accountNavigationLocked = false;
  }

  // 分栏的三个宽度。算法在 util/splitMetrics.ets（含 40% 上限、拖拽行程、
  // 与 minContentWidth 不打架三条约束的推导），这里只把当前窗口宽喂进去。
  // 与 ChatListPage 用的是同一组函数：两个页签的左栏静息宽度因此一致，dock
  // 在页签之间切换时不会跳一下。
  private navBarMinWidth(): number {
    return splitNavMinWidth(this.screenW);
  }

  private navBarMaxWidth(): number {
    return splitNavMaxWidth(this.screenW);
  }

  private contentMinWidth(): number {
    return splitContentMinWidth(this.screenW);
  }

  // splitPlaceholder 收的是 ComponentContent，不是 @Builder 引用——直接传
  // this.xxx 那种写法编译不过。懒建一次：build 每帧都跑，在这里 new 就是
  // 每帧重建一棵子树。
  private placeholderContent(): ComponentContent<Object> {
    return this.splitPlaceholder.content(this.getUIContext(), wrapBuilder(settingsSplitPlaceholder));
  }

  private openSetting(item: SettingItem): void {
    if (this.switchingSlotId !== '' || this.accountNavigationLocked) {
      return;
    }
    if (item.page === '') {
      showToast(str('settings_not_supported', item.title), 1500);
      return;
    }
    // 分栏（左栏壳）下**不上连点锁**：右栏是会话栈上的原地替换
    // （navigateToSettingInChat → replacePath(animated=false)），不建栈、没有推栈
    // 动画，连点不同子项应当立刻生效。上了锁的后果是三重"看起来在等"：
    //   ① 第二次点击被下面那个 openingSettingPage !== '' 直接 early-return 吞掉；
    //   ② 整页十来处 .enabled() 一起关掉，行变成灰的、点了完全没反应；
    //   ③ 被点那一行换成 LoadingProgress 转 800ms（见 settingRow 里
    //      openingSettingPage === item.title 的分支），而页面 200~300ms 就画完了。
    // 三者叠起来就是用户报的「连续切换子菜单要等两秒以上」，其实不是渲染慢。
    // 单栏（手机）那条路仍保留锁：那边是整页 push，锁防的是重复推栈。
    if (this.paneMode && item.dest !== undefined) {
      this.pushSettingDestination(item, item.dest);
      return;
    }
    if (this.openingSettingPage !== '') {
      return;
    }
    this.openingSettingPage = item.title;
    this.settingNavigationTimer = setTimeout((): void => {
      this.settingNavigationTimer = -1;
      this.openingSettingPage = '';
    }, 800);
    // 800ms 连点锁在两条分支上都照常上：它不只防连点，还是全页十来处 .enabled()
    // 的依据（开着子页的这一瞬间，账号切换、搜索、退登都该是灰的）。分流只换
    // 「怎么推」，不换「推的时候页面处于什么态」。
    const dest: string | undefined = item.dest;
    if (dest !== undefined) {
      this.pushSettingDestination(item, dest);
      return;
    }
    this.getUIContext().getRouter().pushUrl({ url: item.page }).catch((error: Error): void => {
      logE(`SettingsPage.openSetting(${item.title}) failed: ${error.message}`);
      showToast(str('settings_open_failed', item.title), 1800);
      this.releaseSettingNavigation();
    });
  }

  // 已迁到 NavDestination 的子页走这条：推进设置页签自己的 NavPathStack。规则
  // 在 util/settingsNav.ets——深链（tg://settings/...）走的是同一个函数。
  //
  // 返回 false 只可能是"栈没注册"，而本页 aboutToAppear 里刚注册过、此刻必然
  // 在树上，所以这一支不该发生。仍然接住：它和 router.pushUrl 失败是同一类
  // "页面没打开"，给用户的反馈也该一样，否则 800ms 连点锁会一直锁着。
  private pushSettingDestination(item: SettingItem, dest: string): void {
    // 先关搜索。**必须的一步，不是顺手清理**：build() 有两条分支，搜索态走的是
    // Column + topBar() 那条，HdsNavigation 整个不在树上，栈里推了东西也没有
    // 容器去渲染——从搜索结果里点一条已迁的子页会变成"点了没反应"。
    // 迁移前不会：那时是 router.pushUrl，整页盖在搜索态之上。
    // 代价：从子页返回后搜索态不再保留（迁移前保留）。这是十六个页面迁完之后
    // 才好彻底解决的问题（把搜索框搬进 HDS 标题栏的 stackBuilder，见 build()
    // 里那段注释说明为什么当时没搬）。
    if (this.settingsSearchOpen) {
      this.settingsSearchOpen = false;
      this.settingsQuery = '';
    }
    if (this.paneMode) {
      // 左栏壳：分栏只有一份右栏（会话栈），子页推进那里；页签不动，右栏被
      // 替换成这个子页并一直留着（2026-11-24 报的第 2 个问题）。
      // 注意：不能 closeLeftPane()——那样左栏会跳回会话列表，看起来像「点设置子项跑到聊天页」。
      if (navigateToSettingInChat(dest)) {
        return;
      }
    }
    if (navigateToSetting(dest)) {
      return;
    }
    logE(`SettingsPage.openSetting(${item.title}) failed: settings stack missing`);
    showToast(str('settings_open_failed', item.title), 1800);
    this.releaseSettingNavigation();
  }

  private releaseSettingNavigation(): void {
    if (this.settingNavigationTimer !== -1) {
      clearTimeout(this.settingNavigationTimer);
      this.settingNavigationTimer = -1;
    }
    this.openingSettingPage = '';
  }

  @Styles
  topActionNormalStyle() {
    .backgroundColor(Color.Transparent)
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  topActionPressedStyle() {
    .backgroundColor($r('app.color.surface_alt'))
    .opacity(0.72)
    .scale({ x: 0.92, y: 0.92 })
  }

  @Styles
  accountRowNormalStyle() {
    .backgroundColor(Color.Transparent)
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  accountRowPressedStyle() {
    .backgroundColor($r('app.color.surface_alt'))
    .opacity(0.8)
    .scale({ x: 0.985, y: 0.985 })
  }

  @Styles
  retryActionNormalStyle() {
    .backgroundColor('#143478F6')
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  retryActionPressedStyle() {
    .backgroundColor('#243478F6')
    .opacity(0.72)
    .scale({ x: 0.96, y: 0.96 })
  }

  @Styles
  dangerActionNormalStyle() {
    .backgroundColor('#14E64646')
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  dangerActionPressedStyle() {
    .backgroundColor('#24E64646')
    .opacity(0.72)
    .scale({ x: 0.98, y: 0.98 })
  }

  private switchAccount(slotId: string): void {
    if (this.switchingSlotId !== '' || slotId === this.activeSlotId ||
      this.accountNavigationLocked || this.openingSettingPage !== '') { return; }
    this.clearAccountActionError();
    this.switchingSlotId = slotId;
    switchAccountWithLiveWindow(slotId)
      .catch((caught: Error): void => {
        logE(`SettingsPage.switchAccount failed: ${caught.message}`);
        showToast(str('settings_switch_failed'), 1800);
        this.switchingSlotId = '';
        this.accountActionError = str('settings_switch_failed_network');
        this.accountActionRetry = 'switch';
        this.accountActionTarget = slotId;
      });
  }

  private addAccount(): void {
    if (this.switchingSlotId !== '' || this.accountNavigationLocked ||
      this.openingSettingPage !== '') { return; }
    this.clearAccountActionError();
    this.switchingSlotId = 'new';
    floatingLiveWindow.closeForAccountSwitch()
      .then((): Promise<void> => addTdAccount())
      .catch((caught: Error): void => {
        logE(`SettingsPage.addAccount failed: ${caught.message}`);
        showToast(str('settings_add_account_failed'), 1800);
        this.switchingSlotId = '';
        this.accountActionError = str('settings_start_login_failed');
        this.accountActionRetry = 'add';
        this.accountActionTarget = '';
      });
  }

  private clearAccountActionError(): void {
    this.accountActionError = '';
    this.accountActionRetry = '';
    this.accountActionTarget = '';
  }

  private retryAccountAction(): void {
    if (this.switchingSlotId !== '') {
      return;
    }
    const action = this.accountActionRetry;
    const target = this.accountActionTarget;
    this.clearAccountActionError();
    if (action === 'switch' && target !== '') {
      this.switchAccount(target);
    } else if (action === 'add') {
      this.addAccount();
    }
  }

  private subtitleLine(): string {
    const parts: string[] = [];
    if (this.phone !== '') {
      parts.push(`+${this.phone}`);
    }
    if (this.usernames.length > 0) {
      parts.push(`@${this.usernames[0]}`);
    }
    return parts.join('  ·  ');
  }

  @Builder
  topBar() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.settingsSearchOpen) {
        Row({ space: this.compactSearchTopBar() ? 4 : 8 }) {
          TopGlassAction({
            actionSize: this.compactSearchTopBar() ? 36 : TOP_ACTION_SIZE,
            icon: 'sys.symbol.chevron_left',
            dark: this.appDark,
            iconColor: COLOR_TEXT_PRIMARY,
            accentColor: this.accent(),
            label: $r('app.string.settings_search_close'),
            onTap: (): void => { this.closeSettingsSearch(); }
          });

          SettingsSearchInput({
            query: this.settingsQuery,
            placeholder: $r('app.string.settings_search'),
            searchHeight: 40,
            compact: this.compactSearchTopBar(),
            onQueryChange: (value: string): void => {
              this.settingsQuery = value;
            },
            onSubmitQuery: (): void => {},
            onClearQuery: (): void => {
              this.settingsQuery = '';
            }
          })
            .layoutWeight(1);
        }
        .width('100%')
        .height(TOP_BAR_HEIGHT)
        .padding({
          left: this.compactSearchTopBar() ? 8 : 17,
          right: (this.compactSearchTopBar() ? 8 : 17) + this.topBarRightAvoid()
        })
        .alignItems(VerticalAlign.Center)
        .transition(TransitionEffect.OPACITY
          .combine(TransitionEffect.translate({ x: 12 }))
          .animation({
            duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
            curve: Curve.EaseOut
          }));
      } else {
        Row({ space: 8 }) {
          Text($r('app.string.settings_title'))
            .fontSize(26)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
          TopGlassAction({
            actionSize: TOP_ACTION_SIZE,
            icon: 'sys.symbol.magnifyingglass',
            dark: this.appDark,
            interactive: this.switchingSlotId === '' &&
              !this.accountNavigationLocked && this.openingSettingPage === '',
            iconColor: COLOR_TEXT_PRIMARY,
            accentColor: this.accent(),
            label: $r('app.string.settings_search'),
            onTap: (): void => {
              if (this.switchingSlotId === '') {
                this.settingsSearchOpen = true;
                this.settingsQuery = '';
              }
            }
          })
            .enabled(this.switchingSlotId === '' &&
              !this.accountNavigationLocked && this.openingSettingPage === '');
        }
        .width('100%')
        .height(TOP_BAR_HEIGHT)
        .padding({ left: 17, right: 17 + this.topBarRightAvoid() })
        .alignItems(VerticalAlign.Center)
        .transition(TransitionEffect.OPACITY
          .combine(TransitionEffect.translate({ x: -8 }))
          .animation({
            duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
            curve: Curve.EaseOut
          }));
      }
    }
    .width('100%')
    .height(TOP_BAR_HEIGHT)
    .onAreaChange((_old: Area, area: Area): void => {
      const w: number = Number(area.width);
      if (w > 0 && Math.abs(w - this.topBarWidthVp) > 0.5) {
        this.topBarWidthVp = w;
      }
    });
  }

  @Builder
  profileLoadingCard() {
    Row({ space: 14 }) {
      Rect({ width: 64, height: 64, radius: 64 / 3 })
        .fill($r('app.color.home_search_fill'));
      Column({ space: 8 }) {
        Rect({ width: 132, height: 16, radius: 8 })
          .fill($r('app.color.home_search_fill'));
        Rect({ width: 184, height: 11, radius: 5.5 })
          .fill($r('app.color.home_search_fill'));
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);
      LoadingProgress()
        .width(20)
        .height(20)
        .color(this.accent());
    }
    .width('100%')
    .constraintSize({ minHeight: 88 })
    .padding({ left: 19, right: 17, top: 14, bottom: 14 })
    .alignItems(VerticalAlign.Center)
    .opacity(this.profileSkeletonBright ? 0.56 : 0.92)
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 640),
      curve: Curve.EaseInOut
    })
    .accessibilityText($r('app.string.settings_profile_loading'))
    .transition(TransitionEffect.OPACITY.animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 160),
      curve: Curve.EaseOut
    }));
  }

  @Builder
  profileErrorCard() {
    Row({ space: 14 }) {
      Stack({ alignContent: Alignment.Center }) {
        Rect({ width: 56, height: 56, radius: 56 / 3 }).fill('#18E64646');
        SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
          .fontSize(26)
          .fontColor(['#E64646']);
      }
      Column({ space: 3 }) {
        Text($r('app.string.settings_profile_failed'))
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY);
        Text(this.profileError)
          .fontSize(12)
          .fontColor($r('app.color.home_preview_text'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        Row({ space: 5 }) {
          SymbolGlyph($r('sys.symbol.arrow_clockwise'))
            .fontSize(14)
            .fontColor([this.accent()]);
          Text($r('app.string.settings_reload'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.accent());
        }
        .height(34)
        .padding({ left: 12, right: 12 })
        .margin({ top: 2 })
        .borderRadius(17)
        .stateStyles({
          normal: this.retryActionNormalStyle,
          pressed: this.retryActionPressedStyle
        });
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);
    }
    .width('100%')
    .constraintSize({ minHeight: 100 })
    .padding({ left: 19, right: 17, top: 14, bottom: 14 })
    .alignItems(VerticalAlign.Center)
    .stateStyles({
      normal: this.accountRowNormalStyle,
      pressed: this.accountRowPressedStyle
    })
    .enabled(this.switchingSlotId === '' &&
      !this.accountNavigationLocked && this.openingSettingPage === '')
    .accessibilityText($r('app.string.settings_profile_failed_reload'))
    .onClick((): void => { this.loadProfile(); })
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.scale({ x: 0.97, y: 0.97 }))
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
        curve: Curve.EaseOut
      }));
  }

  @Builder
  activeAccountRow() {
    Row({ space: 14 }) {
      AvatarView({
        avatarPath: this.avatarPath, initials: this.initials,
        colorSeed: this.myId, avatarSize: 64,
        animPath: this.avatarAnimPath
      });

      Column({ space: 4 }) {
        Row({ space: 5 }) {
          Text(this.name !== '' ? this.name : (this.profileLoading ? $r('app.string.settings_account_loading') : $r('app.string.settings_current_account')))
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1);
          if (!this.profileLoading && emojiStatusVisible(this.statusEmojiPath, this.statusEmojiUid)) {
            if (this.statusEmojiFormat === 'tgs') {
              TgsStickerView({
                tgsPath: this.statusEmojiPath, boxWidth: 22, boxHeight: 22, powerCategory: 'emojiStatus'
              });
            } else if (this.statusEmojiFormat === 'webm') {
              WebmStickerView({
                webmPath: this.statusEmojiPath, stickerUid: this.statusEmojiUid,
                boxWidth: 22, boxHeight: 22, powerCategory: 'emojiStatus'
              });
            } else {
              Image(`file://${this.statusEmojiPath}`).draggable(false).width(22).height(22).objectFit(ImageFit.Contain);
            }
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center);
        Text(this.profileError !== ''
          ? this.profileError
          : (this.subtitleLine() !== '' ? this.subtitleLine() : str('settings_telegram_account')))
          .fontSize(13)
          .fontColor(this.profileError !== '' ? '#E64646' : $r('app.color.home_preview_text'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);

      if (this.profileLoading) {
        LoadingProgress().width(20).height(20).color(this.accent());
      } else {
        Row({ space: 3 }) {
          Text(this.profileError !== '' ? $r('app.string.settings_tap_reload') : $r('app.string.settings_edit_profile'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.accent());
          SymbolGlyph(this.profileError !== ''
            ? $r('sys.symbol.arrow_clockwise')
            : $r('sys.symbol.chevron_right'))
            .fontSize(16)
            .fontColor([this.profileError !== '' ? this.accent() : $r('app.color.home_meta_text')]);
        }
        .alignItems(VerticalAlign.Center)
        .flexShrink(0);
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 88 })
    .padding({ left: 19, right: 17, top: 14, bottom: 14 })
    .alignItems(VerticalAlign.Center)
    .stateStyles({
      normal: this.accountRowNormalStyle,
      pressed: this.accountRowPressedStyle
    })
    .enabled(this.switchingSlotId === '' &&
      !this.accountNavigationLocked && this.openingSettingPage === '')
    .hoverEffect(HoverEffect.Highlight)
    .accessibilityText(this.profileError !== ''
      ? str('settings_profile_failed_tap')
      : str('a11y_edit_profile', this.name !== '' ? this.name : str('settings_current_account')))
    .onClick((): void => { this.openAccountEditor(); });
  }

  @Builder
  accountRow(account: TdAccountSummary) {
    Row({ space: 16 }) {
      AvatarView({
        avatarPath: account.avatarPath,
        initials: this.accountInitials(account),
        colorSeed: account.userId !== 0 ? account.userId : account.slotId.length,
        avatarSize: 44
      });
      Column({ space: 3 }) {
        Text(account.name !== '' ? account.name : str('settings_telegram_account'))
          .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        Text(this.accountSubtitle(account))
          .fontSize(13).fontColor($r('app.color.home_preview_text'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);
      if (this.switchingSlotId === account.slotId) {
        LoadingProgress().width(20).height(20).color(this.accent());
      } else {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(16).fontColor([$r('app.color.home_meta_text')]);
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 68 })
    .padding({ left: 19, right: 17, top: 10, bottom: 10 })
    .alignItems(VerticalAlign.Center)
    .stateStyles({
      normal: this.accountRowNormalStyle,
      pressed: this.accountRowPressedStyle
    })
    .enabled(this.switchingSlotId === '' &&
      !this.accountNavigationLocked && this.openingSettingPage === '')
    .hoverEffect(HoverEffect.Highlight)
    .accessibilityText(str('a11y_switch_account', account.name !== '' ? account.name : str('settings_telegram_account')))
    .onClick((): void => this.switchAccount(account.slotId))
    // 长按移除。列表里之所以会出现同一个账号的两条，是因为自动去重现在只清
    // 空壳、不动有数据的槽位（删条目留几百 MB 的库，等于账号进不去又占空间）。
    // 哪一份该留不是代码能判断的，所以交给用户在这里选。
    .gesture(LongPressGesture().onAction((): void => { this.confirmRemoveAccount(account); }));
  }

  // 移除一个账号：条目和它在本机的数据一起删。删数据是必须的——只删条目的话
  // 下次启动的自愈扫描会按磁盘把它捡回来。
  private confirmRemoveAccount(account: TdAccountSummary): void {
    const name: string = account.name !== '' ? account.name : str('settings_telegram_account');
    this.getUIContext().getPromptAction().showDialog({
      title: str('ar_remove_account'),
      message: `${name}\n\n${str('ar_remove_account_sub')}`,
      buttons: [
        { text: $r('app.string.cancel'), color: '#8E8E93' },
        { text: $r('app.string.delete'), color: '#E64646' }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse): void => {
      if (result.index !== 1) {
        return;
      }
      if (accountRegistry.removeAccountAndData(account.slotId)) {
        this.accountRegistryEpoch = AppStorage.get<number>(TD_ACCOUNT_REGISTRY_EPOCH) ?? 0;
      }
    }).catch((caught: Error): void => {
      logE(`SettingsPage.confirmRemoveAccount failed: ${caught.message}`);
    });
  }

  @Builder
  accountActionErrorBanner() {
    Row({ space: 10 }) {
      SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
        .fontSize(21)
        .fontColor(['#E64646']);
      Column({ space: 2 }) {
        Text($r('app.string.settings_account_action_incomplete'))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY);
        Text(this.accountActionError)
          .fontSize(12)
          .fontColor(COLOR_TEXT_SECONDARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);
      Row({ space: 4 }) {
        SymbolGlyph($r('sys.symbol.arrow_clockwise'))
          .fontSize(13)
          .fontColor([this.accent()]);
        Text($r('app.string.settings_retry'))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.accent());
      }
      .height(34)
      .padding({ left: 10, right: 10 })
      .borderRadius(17)
      .stateStyles({
        normal: this.retryActionNormalStyle,
        pressed: this.retryActionPressedStyle
      })
      .enabled(this.switchingSlotId === '')
      .accessibilityText($r('app.string.settings_retry_account_action'))
      .onClick((): void => { this.retryAccountAction(); });
      Row() {
        SymbolGlyph($r('sys.symbol.xmark'))
          .fontSize(14)
          .fontColor([COLOR_ICON_SECONDARY]);
      }
      .width(32)
      .height(32)
      .borderRadius(16)
      .justifyContent(FlexAlign.Center)
      .stateStyles({
        normal: this.topActionNormalStyle,
        pressed: this.topActionPressedStyle
      })
      .accessibilityText($r('app.string.settings_dismiss_error'))
      .onClick((): void => { this.clearAccountActionError(); });
    }
    .width('calc(100% - 34vp)')
    .height(66)
    .margin({ left: 17, right: 17, top: 6, bottom: 4 })
    .padding({ left: 12, right: 8 })
    .backgroundColor('#10E64646')
    .border({ width: 0.7, color: '#30E64646' })
    .borderRadius(CARD_RADIUS)
    .alignItems(VerticalAlign.Center)
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ y: -6 }))
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
        curve: Curve.EaseOut
      }));
  }

  @Builder
  accountsCard() {
    Column() {
      if (this.profileLoading) {
        this.profileLoadingCard();
      } else if (this.profileError !== '') {
        this.profileErrorCard();
      } else {
        this.activeAccountRow();
      }

      if (this.otherAccounts().length > 0) {
        Column({ space: 6 }) {
          Text($r('app.string.settings_switch_account'))
            .width('100%')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.home_meta_text'));
          Divider()
            .color($r('app.color.home_row_divider'))
            .strokeWidth(0.5);
        }
        .width('100%')
        .padding({ left: 19, right: 19, top: 10, bottom: 4 });

        ForEach(this.otherAccounts(), (account: TdAccountSummary): void => {
          this.accountRow(account);
        }, (account: TdAccountSummary): string =>
          `${account.slotId}_${account.userId}_${account.name}_${account.phone}_${account.username}_${account.avatarPath}`);
      }

      Row({ space: 16 }) {
        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.plus'))
            .fontSize(20)
            .fontColor([settingsToneFg('sky', this.appDark)]);
        }
        .width(44)
        .height(44)
        .borderRadius(44 / 3)
        .backgroundColor(settingsToneBg('sky', this.appDark));
        Column({ space: 3 }) {
          Text($r('app.string.settings_add_account'))
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_TEXT_PRIMARY);
          Text($r('app.string.settings_add_account_sub'))
            .fontSize(13)
            .fontColor($r('app.color.home_preview_text'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1);
        if (this.switchingSlotId === 'new') {
          LoadingProgress().width(19).height(19).color(this.accent());
        } else {
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(16)
            .fontColor([$r('app.color.home_meta_text')]);
        }
      }
      .width('100%')
      .constraintSize({ minHeight: 70 })
      .padding({ left: 19, right: 17, top: 10, bottom: 10 })
      .alignItems(VerticalAlign.Center)
      .stateStyles({
        normal: this.accountRowNormalStyle,
        pressed: this.accountRowPressedStyle
      })
      .enabled(this.switchingSlotId === '' &&
        !this.accountNavigationLocked && this.openingSettingPage === '')
      .hoverEffect(HoverEffect.Highlight)
      .accessibilityText($r('app.string.settings_add_account'))
      .onClick((): void => this.addAccount());

      if (this.accountActionError !== '') {
        this.accountActionErrorBanner();
      }
    }
    .width('100%')
    .margin({ top: 4, bottom: 4 })
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.scale({ x: 0.98, y: 0.98 }))
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 200),
        curve: Curve.EaseOut
      }));
  }


  @Builder
  settingRow(item: SettingItem) {
    SettingsEntryRow({
      icon: item.icon,
      tone: item.tone,
      title: item.title,
      subtitle: item.subtitle,
      dark: this.appDark,
      isOpening: this.openingSettingPage === item.title,
      hasUpdateDot: item.page === 'pages/main/AboutPage' && this.updateAvailable,
      rowEnabled: this.switchingSlotId === '' && this.openingSettingPage === '' &&
        !this.accountNavigationLocked,
      accentColor: this.accent(),
      onTap: (): void => {
        this.openSetting(item);
      }
    });
  }

  @Builder
  settingGroupCard(group: SettingGroup) {
    Column() {
      Column({ space: 6 }) {
        Text(group.title)
          .width('100%')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.home_meta_text'));
        Divider()
          .color($r('app.color.home_row_divider'))
          .strokeWidth(0.5);
      }
      .width('100%')
      .padding({ left: 19, right: 19, top: 16, bottom: 6 });

      ForEach(group.items, (item: SettingItem): void => {
        this.settingRow(item);
      }, (item: SettingItem): string => `${group.title}_${item.page}_${item.title}`);
    }
    .width('100%')
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ y: 6 }))
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
        curve: Curve.EaseOut
      }));
  }

  @Builder
  settingsCard() {
    Column() {
      if (this.displayedGroups.length === 0) {
        Column({ space: 8 }) {
          Stack({ alignContent: Alignment.Center }) {
            Rect({ width: 56, height: 56, radius: 56 / 3 }).fill($r('app.color.home_search_fill'));
            SymbolGlyph($r('sys.symbol.magnifyingglass'))
              .fontSize(24)
              .fontColor([$r('app.color.home_preview_text')]);
          }
          Text(str('settings_no_match', this.settingsQuery.trim()))
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_TEXT_PRIMARY);
          Text($r('app.string.settings_search_hint'))
            .fontSize(12)
            .fontColor($r('app.color.home_preview_text'));
          Row({ space: 5 }) {
            SymbolGlyph($r('sys.symbol.xmark_circle'))
              .fontSize(14)
              .fontColor([this.accent()]);
            Text($r('app.string.settings_clear_query'))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.accent());
          }
          .height(34)
          .padding({ left: 13, right: 13 })
          .margin({ top: 3 })
          .borderRadius(17)
          .stateStyles({
            normal: this.retryActionNormalStyle,
            pressed: this.retryActionPressedStyle
          })
          .accessibilityText($r('app.string.settings_clear_query_a11y'))
          .onClick((): void => { this.settingsQuery = ''; });
        }
        .width('calc(100% - 34vp)')
        .height(194)
        .margin({ left: 17, right: 17, top: 16 })
        .justifyContent(FlexAlign.Center)
        .backgroundColor(this.cardFill())
        .borderRadius(CARD_RADIUS)
        .transition(TransitionEffect.OPACITY
          .combine(TransitionEffect.scale({ x: 0.97, y: 0.97 }))
          .animation({
            duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
            curve: Curve.EaseOut
          }));
      } else {
        ForEach(this.displayedGroups, (group: SettingGroup): void => {
          this.settingGroupCard(group);
        }, (group: SettingGroup): string =>
          `${group.title}_${this.settingsQuery.trim().toLowerCase()}`);
      }
    }
    .width('100%');
  }

  @Builder
  settingsBody() {
    // 两层 Column 是故意的：外层铺满、负责居中，内层才是被限宽的内容。
    // 限宽如果加在外面的 Scroll 上，滚动条和边缘回弹会跟着一起缩进来。
    // 搜索态和常态两条分支都走这个 Builder，限宽因此只写一处。
    Column() {
      Column() {
        if (!this.settingsSearchOpen) {
          this.accountsCard();
        }
        this.settingsCard();
      }
      .width('100%')
      .constraintSize({ maxWidth: readableContentWidth(this.screenW) });
    }
    .width('100%')
    // Column 默认左对齐：限了宽不居中就是把内容全堆在屏幕左边，比不限还难看。
    .alignItems(HorizontalAlign.Center)
    .padding({ top: 0, bottom: this.bottomSafe + 88 });
  }

  @Builder
  settingsScrollContent() {
    Scroll(this.settingsScroller) {
      this.settingsBody();
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .scrollBar(BarState.Off)
    .onAreaChange((_old: Area, area: Area): void => {
      const h: number = Number(area.height);
      if (h > 0 && Math.abs(h - this.settingsViewH) > 0.5) {
        this.settingsViewH = h;
      }
    })
    .attributeModifier(this.edgeBlur.bind(
      edgeBlurRadiusOf(edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)),
      this.settingsViewH,
      false,
      edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)
    ))
    .clip(true);
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      if (this.paneMode) {
        // 左栏壳：同一份 settingsBody，不包 HdsNavigation（那带着页签级分栏模式、
        // navBar 宽度键）。标题/搜索入口仍保留，安全区由外层会话面板负责。
        Column() {
          this.topBar();
          Scroll(this.settingsScroller) {
            this.settingsBody();
          }
          .width('100%')
          .layoutWeight(1)
          .align(Alignment.Top)
          .edgeEffect(EdgeEffect.Spring)
          .scrollBar(BarState.Off);
        }
        .width('100%')
        .height('100%')
        .padding({ top: 0 });
      } else {
        HdsNavigation(this.settingsStack) {
          Column() {
            HomeConversationPanel({
              fullBleed: !this.isSplitLayout(),
              topInset: !this.isSplitLayout() ? (this.windowDecorImmersive ? 4 : this.topSafe) : 0,
              matchTopCorners: false,
              matchBottomCorners: false,
              edgeMarginVp: this.isSplitLayout() ? homeCardMarginVp(this.widthBp) : 0,
              header: (): void => { this.topBar(); },
              content: (): void => { this.settingsScrollContent(); }
            })
              .width(this.isSplitLayout() ? `calc(100% - ${homeCardMarginVp(this.widthBp) * 2}vp)` : '100%')
              .layoutWeight(1);
          }
          .width('100%')
          .height('100%')
          .padding({
            top: this.isSplitLayout() ? (this.windowDecorImmersive ? 4 : this.topSafe) : 0,
            bottom: this.isSplitLayout() ? homeCardBottomMarginVp(this.widthBp, this.bottomSafe) : 0
          })
          // navBar 的实际宽度：分栏时它就是左栏宽，拖分割线会变，MainScreen 的
          // dock 要跟着走。这个节点是 navBar 内容的根节点、width('100%')，
          // 它的宽度就是 navBar 宽度。
          // 同值不写：onAreaChange 在滚动/键盘/单双栏切换时会连着来几次，而
          // setOrCreate 即便同值也会惊动订阅方。
          .onAreaChange((_old: Area, area: Area): void => {
            const w: number = Number(area.width);
            if (w > 0 && AppStorage.get<number>(SETTINGS_NAV_BAR_WIDTH_KEY) !== w) {
              AppStorage.setOrCreate<number>(SETTINGS_NAV_BAR_WIDTH_KEY, w);
              // 同 ChatListPage（issue #106）。
              rememberSplitNavWidth(w, this.isSplitLayout(), this.navBarMinWidth(), this.navBarMaxWidth());
            }
          });
        }
        .hideTitleBar(true, false)
        // 设置是从主界面进来的一级页面，顶部没有返回箭头。
        .hideBackButton(true)
        // 分栏由我们自己说了算：isSplitByBreakpoint 读系统横向 + 纵向断点，
        // 手机横屏（md 宽 + 横向窗口）也判单栏（util/layoutBreakpoint）。
        .mode(this.isSplitLayout() ? NavigationMode.Split : NavigationMode.Stack)
        .navBarWidthRange({ minWidth: this.navBarMinWidth(), maxWidth: this.navBarMaxWidth() })
        // 启动时复原上次拖出来的宽度；首次进入时取窗口宽的 40%。
        .navBarWidth(resolveSplitNavWidth(this.savedNavW, this.navBarMinWidth(), this.navBarMaxWidth()))
        // 右栏栈空时的占位。仅分栏模式展示，手机单栏下永不出现。
        .splitPlaceholder(this.placeholderContent())
        .minContentWidth(this.contentMinWidth())
        .enableDragBar(true)

        .onNavBarStateChange((isVisible: boolean): void => {
          AppStorage.setOrCreate<boolean>(SETTINGS_NAV_BAR_VISIBLE_KEY, isVisible);
        })
        // 关掉全模态联动：默认 true 时，bindSheet 一拉起就会触发栈顶
        // HdsNavDestination 的 onHidden。取值与聊天页签一致，两个页签没有理由不同。
        .attributeModifier(SHEET_LIFECYCLE_MODIFIER)
        .bindToScrollable([])
        .width('100%')
        .height('100%');
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.paneMode ? this.cardFill() : mainPageFill(this.appWallpaperOn))
    .borderRadius(this.paneMode ? CARD_RADIUS : 0)
    .border(this.paneMode && this.glassOn() ? { width: 0.5, color: GLASS_OUTLINE_COLOR } : { width: 0 })
    .clip(this.paneMode);
  }
}
