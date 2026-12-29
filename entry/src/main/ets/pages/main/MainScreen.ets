import { navigationHaptics } from '../../services/NavigationHaptics';
import { KEY_IMMERSIVE_BARS_HIDDEN } from '../../util/immersiveBars';
import { DrawnHomeWarmup } from './DrawnHomeWarmup';
import { PressFollowBox } from './PressFollowBox';
import { KEY_DEBUG_DRAWN_HOME_WARMUP } from '../../util/debugDrawnRenderer';
import { stackOf } from '../../util/navStacks';
import { chatEnv } from '../../util/chatEnvMirror';
import {
  HEIGHT_BP_LG, KEY_HEIGHT_BREAKPOINT, KEY_WINDOW_PORTRAIT, KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM, dockModeForBreakpoint, isSplitByBreakpoint
} from '../../util/layoutBreakpoint';
import { isCompactHeightImmersive } from '../../util/wideFoldableAdapt';
import { common } from '@kit.AbilityKit';
import { AppBackdrop } from '../common/AppBackdrop';
import {
  HOLDING_HAND_DEFAULT, KEY_APP_BG_ON, KEY_APP_BG_STATE_DARK, KEY_APP_BG_STATE_LIGHT,
  KEY_FORCE_SINGLE_COLUMN, KEY_HOLDING_HAND, KEY_MUSIC_CENTER_ON
} from '../../store/AppSettings';
import { KEY_APP_DARK } from '../../util/theme';
import { navigateToSetting } from '../../util/settingsNav';
import { KEY_CHAT_VIEWER_COVERS_WINDOW } from '../../util/viewerWindowCover';
import { KEY_CHAT_DETAIL_DOCK_HIDING } from '../../util/chatDestTracker';
import { appWallpaperActive, KEY_SPLIT_UNIFIED_BG } from '../../util/localWallpaper';
import { DOCK_MODE_LEFT_FLOATING, FOLDER_RAIL_INSET_KEY } from '../../util/splitMetrics';

import { router } from '@kit.ArkUI';
import { getTdClient, getUnreadCountStore, currentCallSession, getChatStore, getChatThemeStore, updateActiveTdAccountProfile } from '../../tdkit/Globals';
import { CallSession, CallSnapshot } from '../../services/CallSession';
import { callKeepAliveTask } from '../../services/CallKeepAliveTask';
import { ProfileStore } from '../../store/ProfileStore';
import { AvatarView } from '../chatlist/AvatarView';
import { ChatListPage, NAV_BAR_WIDTH_KEY, CHAT_NAV_BAR_VISIBLE_KEY } from '../chatlist/ChatListPage';
import {
  ContactsPage, CONTACTS_NAV_BAR_VISIBLE_KEY, CONTACTS_NAV_BAR_WIDTH_KEY
} from './ContactsPage';
import {
  SettingsPage, SETTINGS_NAV_BAR_VISIBLE_KEY, SETTINGS_NAV_BAR_WIDTH_KEY
} from './SettingsPage';
import { PROFILE_NAV_BAR_VISIBLE_KEY } from './MyProfilePage';
import { KEY_LEFT_PANE_VIEW, LEFT_PANE_CHATS, LEFT_PANE_CONTACTS, LEFT_PANE_PROFILE, LEFT_PANE_SETTINGS, closeLeftPane, showLeftPane } from '../../util/leftPaneState';
import { notifyBannerContextChanged } from '../../services/InAppBannerContext';
import { TdObject, TdRequest, TdError } from '../../tdkit/TdTypes';
import {
  COLOR_DIVIDER, COLOR_PRIMARY, COLOR_TAB_UNSELECTED, COLOR_TEXT_PRIMARY, darkResourceMode
} from '../../util/theme';
import {
  KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration, powerFeatureEnabled
} from '../../store/AppSettings';
import { OneShotFrameCallback } from '../../util/oneShotFrameCallback';
import { updateChecker, STORAGE_UPDATE_AVAILABLE } from '../../services/UpdateChecker';
import { publishExternalWidgetUnread } from '../../services/ExternalWidgetSync';
import { ExternalWidgetChatItem } from '../../util/externalWidgetSnapshot';
import { ChatEntry } from '../../store/ChatEntry';
import { DividerMode, HdsTabs, HdsTabsController } from '@kit.UIDesignKit';
import { hdsTabsFloatingModifier } from '../../util/hdsTabsFloating';
import { logicalTabIndex, physicalTabIndex } from '../../util/mainTabIndex';
import { dockMiniBarLayer } from './DockMiniBar';
import { SplitPlaceholderHolder } from '../../util/splitPlaceholderHolder';
import { str } from '../../util/strings';
import { getVoicePlayback, VoiceState } from '../../services/VoicePlayback';
import { clearNowPlaying, NowPlaying, subscribeNowPlaying } from '../../util/nowPlayingChannel';
import {
  DOCK_EXPANDED, DOCK_FULL, dockMiniBarState, dockShowsAlbumBall, dockShowsPlayer, dockShowsTabs,
  nowPlayingTitle
} from '../../util/dockMiniBar';
import { logChatNavFailure, navigateToChat } from '../../util/chatNav';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { BG_PATTERN_DEFAULT, patternStrengthKey } from '../../store/AppSettings';
import { ChatBackgroundState, preloadDefaultChatBackground } from '../../store/ChatBackgroundStore';
import { rasterizeBackground, patternOpacity } from '../../util/chatBackgroundRaster';
import {
  overlayBackdropBlur, overlayGlassFill, materialOff, plainBackdropBlur, MATERIAL_EPOCH
} from '../../util/overlayMaterial';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { DOCK_SIDE_PADDING, dockMiniSidePadding, dockSidePadding } from '../../util/mainTabsWidth';
import { publishTabReTap } from '../../util/tabReTap';
import { KEY_SHOW_CONTACTS_TAB } from '../../store/AppSettings';
import { materialModifier, materialModifierWhen } from '../../util/materialModifier';
import { NativeGlassHost } from '../chat/NativeGlassHost';
import { SystemGlassSurface } from '../chat/SystemGlassSurface';
import { logE, logW } from '../../util/log';
import { TD_ACCOUNT_SWITCHING } from '../../tdkit/AccountRegistry';
import { KEY_HOME_ME_AVATAR, KEY_HOME_ME_AVATAR_READY, KEY_HOME_ME_USER_ID } from '../../util/accountSwitch';
import { BADGE_TEXT_CAP, unreadBadgeText } from '../../util/unreadBadge';
import { KEY_ACTIVE_CHAT_FOLDER, KEY_ACTIVE_FOLDER_UNMUTED } from '../../util/folderBadges';
import {
  canAnimateUnreadNumericFlip, resolveDockChatUnreadCount, resolveUnreadFlipUp
} from '../../util/unreadBadgeRule';
import { dismissTopSheet, openSheetCount } from '../../util/sheetDismissStack';
import {
  SHORTCUT_ESCAPE, SHORTCUT_FIND, SHORTCUT_FOLDER, SHORTCUT_GLOBAL_SEARCH,
  SHORTCUT_NEXT_CHAT, SHORTCUT_OPEN_SETTINGS, SHORTCUT_PREV_CHAT
} from '../../util/desktopShortcuts';
import { dispatchDesktopShortcut, registerMainShortcutHandlers } from '../../util/desktopShortcutBus';

// Translucent tint over a backdrop blur — the frosted-glass dock material.
const DOCK_BG: ResourceColor = $r('app.color.dock_glass');
// 「有新版本」那颗小圆点。它和未读数不是一回事，所以有自己的颜色：绿色表示
// "有更新可拿"，跟着强调色走反而会和未读混成一个信号。
const UPDATE_DOT_BG: string = '#4CD964';
// 56：图标 24 + 间距 2 + 文字 10 = 36，加上 item 自己的 5 上下内缩正好 46，
// 余下 10 是胶囊的呼吸。原先 64 多出来的那 8 是空的。
const DOCK_H: number = 60;      // capsule height
// 迷你播放条：折叠态那颗专辑球，和展开态里的封面。
const MINI_BALL: number = 40;
// 迷你条在场时胶囊两侧的留白。**必须比无播放时窄得多**：那一条里要同时排
// 「页签栏 + 迷你栏」，留白按原来那套算法（三格时每侧约 85vp）胶囊就太窄，
// 两块内容会叠在一起（真机 2026-09-03 截图：曲名压在「聊天」那格上）。
// 官方示意图里带播放条的那条栏也是接近满宽的。
const MINI_SIDE_MARGIN: number = 12;
const MINI_COVER: number = 34;
// 首页面板止于底部安全区，dock 再向上留 4vp。此处独立于聊天页输入栏。
const DOCK_SAFE_EXTRA: number = 4;
const DOCK_GAP: number = 6;     // minimum gap below the capsule
const DOCK_ITEM_INSET: number = 5;
const DOCK_SWITCH_DURATION: number = 240;
// dock 返回时的淡入时长。进入目的页时立即撤下，避免它的材质层继续参与
// NavDestination 的推入合成；返回列表时下一帧即用短快淡入同步出现。
const DOCK_FADE_DURATION: number = 120;

// Root screen after login: a floating capsule dock (聊天/联系人/设置/个人资料)
// over four keep-alive tab bodies. The dock is a rounded pill that hovers above
// full-screen content; content reserves bottom space so nothing hides behind it.
// Tabs use scrollable(false) so swiping never fights ChatListPage's inner folder
// Tabs — only dock taps switch tabs.
@Component
export struct MainScreen {
  private drawnWarmup: DrawnHomeWarmup = new DrawnHomeWarmup();
  private offMainShortcuts: (() => void) | null = null;
  @StorageProp(KEY_DEBUG_DRAWN_HOME_WARMUP) @Watch('syncDock') private drawnHomeWarmupOn: boolean = true;
  // 材质档位（厚度/光感）改变时重绘。overlayMaterial 是 util，订阅不了
  // AppStorage，只能由调用方订阅，同 LANGUAGE_EPOCH 的做法。
  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;
  // 强调色是 theme 里的活绑定，不是状态；dock 读一次 epoch 才会在用户改色后重绘。
  @StorageProp(APPEARANCE_EPOCH) private appearanceEpoch: number = 0;
  // 交互设置里可以把「联系人」页签从底栏藏掉；正停在它上面时跳回聊天。
  @StorageProp(KEY_SHOW_CONTACTS_TAB) @Watch('onShowContactsTabChanged') showContactsTab: boolean = true;
  @StorageProp(KEY_HOLDING_HAND) private holdingHandAdapt: boolean = HOLDING_HAND_DEFAULT;
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  // 键盘起来时窗口已被系统缩到键盘之上（RESIZE），底部手势带那份留白就不该再
  // 留——聊天页输入框（composerBottomGap）正是这么做的。dock 之前没看这个值，
  // 分栏下左栏 dock 比右栏输入框高出 0.7×bottomSafe−6（issue #150）。
  @StorageProp('keyboardHeightVp') private keyboardH: number = 0;
  @StorageProp('screenWidthVp') @Watch('syncWallpaperFlag') screenW: number = 360;
  // 设置里的「强制单栏」（宽屏也当手机用）。
  @StorageProp(KEY_FORCE_SINGLE_COLUMN) @Watch('syncWallpaperFlag') forceSingleColumn: boolean = false;
  // 聊天页签分栏时左栏的实际宽度（vp，0 = 还没量到）。由 ChatListPage 在自己的
  // 布局回调里写入——HdsNavigation 不回调宽度，拖分割线又会改它，只能这么拿。
  @StorageProp(NAV_BAR_WIDTH_KEY) private navBarWidth: number = 0;
  @StorageProp(FOLDER_RAIL_INSET_KEY) private folderRailInset: number = 0;
  // 聊天页签的 navBar 此刻可不可见。false 只可能出现在「单栏 **且** 聊天栈非空」
  // ——也就是手机上打开了会话/资料/话题列表/归档的时候。见 CHAT_NAV_BAR_VISIBLE_KEY。
  @StorageProp(CHAT_NAV_BAR_VISIBLE_KEY) @Watch('syncDock') private chatNavBarVisible: boolean = false;
  // 单栏从 ChatPage 退场期间的重载门控（保护退场期首页预热与资源释放，~600ms + 36ms）。
  @StorageProp('chatDetailHiding') @Watch('syncDock') private chatDetailHiding: boolean = false;
  // 单栏从 ChatPage 返回列表时专给底栏的极短门控（~80ms），避开第 0 帧与输入栏正面重影后立即放行底栏。
  @StorageProp(KEY_CHAT_DETAIL_DOCK_HIDING) @Watch('syncDock') private chatDetailDockHiding: boolean = false;
  // 分栏媒体查看器留在 ChatPage 内，通过覆盖标志同步收起根 Stack 上的 Dock。
  @StorageProp(KEY_CHAT_VIEWER_COVERS_WINDOW) @Watch('syncDock') private chatViewerCoversWindow: boolean = false;
  // 设置页签分栏时左栏的实际宽度（vp，0 = 还没量到）。与聊天页签分开存：两个
  // 页签各自 enableDragBar(true)，拖过之后两边不再相等。见
  // SETTINGS_NAV_BAR_WIDTH_KEY。
  @StorageProp(SETTINGS_NAV_BAR_WIDTH_KEY) private settingsNavBarWidth: number = 0;
  // 设置页签的 navBar 此刻可不可见。false 只可能出现在「单栏 **且** 设置栈非空」
  // ——也就是手机上打开了已迁成 NavDestination 的设置子页的时候。
  @StorageProp(SETTINGS_NAV_BAR_VISIBLE_KEY) @Watch('syncDock') private settingsNavBarVisible: boolean = false;
  // 联系人页签分栏时左栏的实际宽度（vp，0 = 还没量到）。第三个独立的键，理由
  // 同上：三个页签各自 enableDragBar(true)，拖过之后互不相等。见
  // CONTACTS_NAV_BAR_WIDTH_KEY。
  @StorageProp(CONTACTS_NAV_BAR_WIDTH_KEY) private contactsNavBarWidth: number = 0;
  // 联系人页签的 navBar 此刻可不可见。手机上恒为 true——本页在单栏下不推任何
  // 目的地（点联系人直接开会话，见 ContactsPage.openContact）；平板分栏下左栏
  // 常驻，同样恒为 true。留着这一支不是冗余：断点是窗口宽，平板分屏到
  // < 600vp 时就是单栏，那时右栏那层 ProfilePage 会盖上来，dock 必须跟着藏。
  @StorageProp(CONTACTS_NAV_BAR_VISIBLE_KEY) @Watch('syncDock') private contactsNavBarVisible: boolean = false;
  // 个人资料页签的 navBar 此刻可不可见。**没有配套的宽度键**：这一页强制单栏
  //（.mode(NavigationMode.Stack)），navBar 恒等于整屏宽，dock 用 '100%' 就对。
  // 也正因为永远单栏，这个键的 false 直接等价于「个人资料栈非空」——平板上
  // 同样会翻 false，而那正是要的：单栏下编辑页是整页替换、铺满整屏。
  // 见 PROFILE_NAV_BAR_VISIBLE_KEY。
  @StorageProp(PROFILE_NAV_BAR_VISIBLE_KEY) @Watch('syncDock') private profileNavBarVisible: boolean = false;
  // 分栏时左栏铺的是哪个视图（见 util/leftPaneState）：'chats' 表示没盖。
  // 这三格（资料/联系人/设置）都不再是页签，选中态要跟着它走，而不是只跟 tab。
  @StorageProp(KEY_LEFT_PANE_VIEW) @Watch('onLeftPaneViewChanged') private leftPaneView: string = LEFT_PANE_CHATS;

  @State private dockShown: boolean = false;
  @State private dockMounted: boolean = false;
  @State private dockBarOpen: boolean = false;
  private dockRevealSeq: number = 0;
  private dockRevealPending: boolean = false;
  private dockActive: boolean = false;
  @StorageProp('screenHeightVp') @Watch('syncWallpaperFlag') screenH: number = 780;
  // 系统断点（util/layoutBreakpoint）：分栏判据读它，不再按窗口宽高自己算。
  @StorageProp(KEY_WIDTH_BREAKPOINT) @Watch('syncWallpaperFlag') widthBp: number = WIDTH_BP_SM;
  @StorageProp(KEY_HEIGHT_BREAKPOINT) @Watch('syncWallpaperFlag') heightBp: number = HEIGHT_BP_LG;
  @StorageProp(KEY_WINDOW_PORTRAIT) @Watch('syncWallpaperFlag') windowPortrait: boolean = true;
  @StorageProp(KEY_SPLIT_UNIFIED_BG) @Watch('syncWallpaperFlag') private unifiedBg: boolean = true;
  // 小方形屏上滑时收起底部页签（SPEC-04，写入方是会话列表的滚动回调）。
  @StorageProp(KEY_IMMERSIVE_BARS_HIDDEN) immersiveHidden: boolean = false;
  // APP 壁纸：这一层同时知道分栏和路径，所以由它算一次「生效中」写进
  // KEY_APP_BG_ON，其余组件只读那一个键（见 store/AppSettings 的说明）。
  @StorageProp(KEY_APP_BG_STATE_LIGHT) @Watch('syncWallpaperFlag') private appBgLight: string = '';
  @StorageProp(KEY_APP_BG_STATE_DARK) @Watch('syncWallpaperFlag') private appBgDark: string = '';
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  @StorageProp(KEY_APP_DARK) @Watch('syncWallpaperFlag') private wallpaperDark: boolean = false;
  @StorageProp(STORAGE_UPDATE_AVAILABLE) updateAvailable: boolean = false;
  // 回前台补偿：后台期间的来电 push 可能被系统拒绝，前台一刻重查一次。
  @StorageProp('appIsForeground') @Watch('onAppForegroundChanged') appIsForeground: boolean = true;
  // 镜像到 AppStorage：Index.onBackPress 的三级递退（先回聊天页签，再回
  // "所有"文件夹，最后二次确认退出）要读它、也要写它。外部写入由 @Watch
  // 落到 TabsController 上。
  @StorageLink('mainTabIndex') @Watch('onTabExternallyChanged') tab: number = 0;
  private appliedTab: number = 0;
  @State @Watch('syncDockUnreadMotion') unread: number = 0;
  @StorageProp(KEY_ACTIVE_CHAT_FOLDER) @Watch('syncDockUnreadMotion') private activeFolderKey: string = 'main';
  @StorageProp(KEY_ACTIVE_FOLDER_UNMUTED) @Watch('syncDockUnreadMotion') private activeFolderUnread: number = 0;
  private dockUnreadPrev: number = 0;
  @State private dockUnreadFlipUpActive: boolean = true;
  private readonly dockUnreadFlipUp: NumericTextTransition =
    new NumericTextTransition({ flipDirection: FlipDirection.UP, enableBlur: false });
  private readonly dockUnreadFlipDown: NumericTextTransition =
    new NumericTextTransition({ flipDirection: FlipDirection.DOWN, enableBlur: false });
  @State myId: number = 0;
  @State meAvatar: string = '';
  @State meInitials: string = '?';
  @StorageProp(TD_ACCOUNT_SWITCHING) private accountSwitching: boolean = false;
  // **HdsTabs 的控制器没有 changeIndex**（只有 applyHide/ShowAnimation、
  // applyMiniBarStyle、bind/unbindScroller 四个，且那三个动画类的都是 6.1.0(23)）。
  // 切页签因此完全靠 `index: this.tab` 这条状态绑定驱动——原来那两处
  // changeIndex 是和 `this.tab = index` 成对写的，本来就是双保险。
  // 类本身是 6.0.0(20)，构造安全。
  private controller: HdsTabsController = new HdsTabsController();
  private railController: HdsTabsController = new HdsTabsController();
  private store: ProfileStore | null = null;
  private unsubStore: (() => void) | null = null;
  private unsubUnread: (() => void) | null = null;
  private callSession?: CallSession;
  private unsubCall: (() => void) | null = null;
  // ── 底栏迷你播放条（官方「自适应悬浮导航」的自绘等价物）──────────────
  //
  // **为什么自绘而不是 HdsTabs 的 miniBar**：`barFloatingStyle` / `miniBar` /
  // `applyHideAnimation` 全是 6.1.0(23) 起，而本工程底线是 6.0.0(20)。迁过去
  // 要么底栏做两套（≥23 走 HDS、<23 留自绘），要么抬底线。而 HdsTabs 唯一
  // 给得了、自绘给不了的只有 `adaptToHandedness`（智感握姿）——它本身也是
  // 23+，也就是老设备两条路都拿不到。所以先一套自绘覆盖所有版本；握姿真需要
  // 时再作为 ≥23 的增强单独加。
  //
  // 曲目信息走全局旁路通道：起播的那个 ChatPage 早就销毁了，见 nowPlayingChannel。
  @State private nowPlaying: NowPlaying | null = null;
  // 播放器的活状态另外订阅：通道只管"放的是哪首"，在不在放、暂停没暂停由
  // VoicePlayback 说了算。播放一结束底栏靠它自己收回四格，不依赖谁来清通道。
  @State private musicLive: boolean = false;
  @State private musicPaused: boolean = false;
  @State private playerExpanded: boolean = false;
  private unsubNowPlaying: (() => void) | null = null;
  private unsubVoice: (() => void) | null = null;
  // miniBar 收的是 ComponentContent（脱离主树的子树），必须懒建一次并在页面
  // 销毁时释放，否则那棵树泄漏。复用分栏空态那个持有者——它收的正是
  // WrappedBuilder<[]>，而迷你条自己订阅通道、不需要传参。
  private miniBarHolder: SplitPlaceholderHolder = new SplitPlaceholderHolder();
  private callPagePushed: boolean = false;
  private dockModeFloating: boolean = false;

  private wallpaperSplit(): boolean {
    return isSplitByBreakpoint(this.widthBp, this.heightBp, this.forceSingleColumn, this.windowPortrait);
  }

  private syncWallpaperFlag(): void {
    const path: string = this.wallpaperDark ? this.appBgDark : this.appBgLight;
    AppStorage.setOrCreate(KEY_APP_BG_ON, appWallpaperActive(path, this.wallpaperSplit()));
    this.syncDockLayout();
  }

  // 只复用现有断点判断。换到另一条 Dock 渲染路径时，旧路径的延迟帧不能
  // 再发布显示状态；新路径重新走两拍揭示。尺寸变化但形态不变时不重建。
  private syncDockLayout(): void {
    const floating: boolean = this.leftFloatingDock();
    if (floating !== this.dockModeFloating) {
      this.dockModeFloating = floating;
      this.dockRevealSeq++;
      this.dockRevealPending = false;
      this.dockShown = false;
      this.dockMounted = false;
      this.dockBarOpen = false;
    }
    this.syncDock();
  }

  aboutToAppear(): void {
    const session = currentCallSession();
    this.offMainShortcuts?.();
    this.offMainShortcuts = registerMainShortcutHandlers({
      onOpenSettings: (): void => {
        if (this.leftFloatingDock()) {
          showLeftPane(LEFT_PANE_SETTINGS);
        } else {
          this.select(2);
        }
      },
      hasModalOverlay: (): boolean => openSheetCount() > 0,
      isSplitLayout: (): boolean => this.leftFloatingDock(),
      onEscapeOverlay: (): boolean => dismissTopSheet()
    });
    if (session === undefined) { return; }
    this.callSession = session;
    const client = getTdClient();
    navigationHaptics.prepare();
    this.dockActive = true;
    this.syncWallpaperFlag();
    this.unsubNowPlaying = subscribeNowPlaying((state: NowPlaying | null): void => {
      this.nowPlaying = state;
    });
    this.unsubVoice = getVoicePlayback().subscribe((s: VoiceState): void => {
      const live: boolean = s.mode === 'music' && s.playingId !== 0
        && s.status !== 'idle' && s.status !== 'error';
      this.musicPaused = s.paused || s.status === 'paused';
      if (this.musicLive === live) {
        return;
      }
      this.musicLive = live;
      // 播放结束时把展开态一并复位：下次起播从折叠开始，而不是直接摊开。
      if (!live) {
        this.playerExpanded = false;
      }
    });
    // **先让 Tabs 与 mainTabIndex 对齐。**
    //
    // 本组件不是只在冷启动时建一次：账号切换（含"添加账号"和取消添加返回原
    // 账号）会 bumpSessionEpoch() 把整棵树重建，而 mainTabIndex 存在 AppStorage
    // 里、跨重建存活。于是 this.tab 恢复成 2（设置），Tabs 却从 0 开始——
    // 屏幕上是聊天列表，dock 高亮的却是"设置"。更糟的是点"设置"也没反应：
    // select() 看见 index === this.tab 就早退了。用户报的正是这一串（issue #119）。
    //
    // @Watch 救不了：ArkUI 的 @Watch 不在初始化时触发，只在此后的变化上触发。
    // 所以对齐必须在这里显式做一次。appliedTab 一并跟上，否则 select() 的
    // 去重基准从一开始就是错的。
    if (this.tab > 2) {
      this.tab = 0;
    }
    this.appliedTab = this.tab;
    // 这棵树不只冷启动建一次：从整页 router 页（应用内浏览器、小程序）返回时
    // 也会重建。重建后各页签的 navBar 标志要等它们再次上报才更新，中间这段时间
    // dock 只能按旧值渲染——用户报的"看过网页回来 dock 没了"就是这个窗口。
    // 这里按真实栈深先算一次，上报回调随后只会再确认一遍。
    this.syncDock();
    // 已登录才查更新（MainScreen 只在登录后渲染），内部按 6 小时节流。
    updateChecker.check(false).catch((): void => {});
    // 背景（尤其是图案）要下载并解压 .tgv，放到开会话时做就是点击到首帧之间
    // 的卡顿。这里趁进主界面先跑一遍，结果进 TDLib 文件缓存和进程内的
    // inflatedPatterns，之后每个会话都是命中。
    preloadDefaultChatBackground(
      client, getChatStore(), getChatThemeStore(),
      (): boolean => darkResourceMode(this.getUIContext().getHostContext() as common.UIAbilityContext),
      // 顺带把合成也做掉：第一次进会话时这张 jpg 已经在缓存里，不用再等
      // 离屏渲染 + 编码。
      (state: ChatBackgroundState): void => {
        rasterizeBackground(this.getUIContext(), {
          colors: state.colors, angle: state.angle, path: state.path,
          isPattern: state.isPattern,
          imageOpacity: patternOpacity(state.isPattern, state.imageOpacity,
            AppStorage.get<number>(patternStrengthKey(
              darkResourceMode(this.getUIContext().getHostContext() as common.UIAbilityContext)
            )) ?? BG_PATTERN_DEFAULT),
          dimming: state.dimming,
          width: this.screenW, height: this.screenH
        }, (this.getUIContext().getHostContext() as common.UIAbilityContext).cacheDir);
      });
    // 来电（应用存活时）：常驻订阅通话状态，响铃即弹入通话页。
    this.unsubCall = session.subscribe((s: CallSnapshot): void => {
      // 通话期保活：拨出等待/接通/通话期间挂 voip 长时任务，结束即释放。
      if (s.phase === 'dialing' || s.phase === 'connecting' || s.phase === 'active') {
        callKeepAliveTask.start(this.getUIContext().getHostContext() as common.UIAbilityContext);
      } else if (s.phase === 'ended' || s.phase === 'idle') {
        callKeepAliveTask.stop();
      }
      if (s.phase === 'ringing') {
        this.showIncomingCall(session, s);
      } else if (s.phase === 'idle' || s.phase === 'ended') {
        this.callPagePushed = false;
      }
    });
    const unread = getUnreadCountStore();
    this.unread = unread.getUnread('main');
    this.syncExternalWidget(this.unread);
    this.unsubUnread = unread.subscribe(() => {
      this.unread = unread.getUnread('main');
      this.syncExternalWidget(this.unread);
    });
    const req: TdRequest = { '@type': 'getMe' };
    client.send(req).then((me: TdObject) => {
      if (this.callSession !== session || currentCallSession() !== session) { return; }
      this.myId = (me['id'] as number | undefined) ?? 0;
      if (this.myId === 0) {
        return;
      }
      const store = new ProfileStore(client, this.myId);
      this.store = store;
      this.unsubStore = store.subscribe(() => {
        if (this.callSession !== session || currentCallSession() !== session) { return; }
        this.meAvatar = store.avatarPath;
        this.meInitials = store.initials;
        AppStorage.setOrCreate<number>(KEY_HOME_ME_USER_ID, this.myId);
        AppStorage.setOrCreate<string>(KEY_HOME_ME_AVATAR, store.avatarPath);
        // 只有本地头像文件已就绪或确认无头像（avatarFileId <= 0）时，镜像才具权威性；
        // 下载中（avatarFileId > 0 且 avatarPath === ''）保持 false，允许回退到注册表缓存不闪字母。
        AppStorage.setOrCreate<boolean>(KEY_HOME_ME_AVATAR_READY,
          store.avatarPath !== '' || store.avatarFileId <= 0);
        if (this.myId > 0 && store.name !== '') {
          updateActiveTdAccountProfile(
            this.myId,
            store.name,
            store.phone,
            store.usernames.length > 0 ? store.usernames[0] : '',
            store.avatarPath
          );
        }
      });
      store.open();
    }).catch((e: TdError) => {
      logE(`MainScreen.getMe failed: ${e.message}`);
    });
  }

  aboutToDisappear(): void {
    this.callSession = undefined;
    this.callPagePushed = false;
    this.offMainShortcuts?.();
    this.offMainShortcuts = null;
    closeLeftPane();
    this.drawnWarmup.cancel();
    this.dockActive = false;
    this.syncDock();
    this.miniBarHolder.dispose();
    if (this.unsubNowPlaying !== null) { this.unsubNowPlaying(); this.unsubNowPlaying = null; }
    if (this.unsubVoice !== null) { this.unsubVoice(); this.unsubVoice = null; }
    if (this.unsubUnread !== null) { this.unsubUnread(); this.unsubUnread = null; }
    if (this.unsubStore !== null) { this.unsubStore(); this.unsubStore = null; }
    if (this.unsubCall !== null) { this.unsubCall(); this.unsubCall = null; }
    if (this.store !== null) { this.store.close(); this.store = null; }
  }

  private syncExternalWidget(unreadTotal: number): void {
    const chats: ChatEntry[] = getChatStore().getChats('main');
    const items: ExternalWidgetChatItem[] = [];
    for (let i: number = 0; i < chats.length && items.length < 2; i++) {
      const c: ChatEntry = chats[i];
      if (c.unreadCount > 0 || c.isMarkedUnread) {
        items.push({
          chatId: c.id,
          title: c.title,
          unread: c.unreadCount,
          preview: c.lastMessageText
        });
      }
    }
    if (items.length === 0 && chats.length > 0) {
      const top: ChatEntry = chats[0];
      items.push({
        chatId: top.id,
        title: top.title,
        unread: top.unreadCount,
        preview: top.lastMessageText
      });
    }
    publishExternalWidgetUnread(unreadTotal, items);
  }

  onAppForegroundChanged(): void {
    this.syncDock();
    const session = this.callSession;
    if (this.appIsForeground && session !== undefined) {
      this.showIncomingCall(session, session.current());
    }
  }

  private showIncomingCall(session: CallSession, snapshot: CallSnapshot): void {
    if (this.callSession !== session || snapshot.phase !== 'ringing' || snapshot.isOutgoing || this.callPagePushed) {
      return;
    }
    this.callPagePushed = true;
    this.getUIContext().getRouter().pushUrl({ url: 'pages/call/CallPage' }).catch((error: Error): void => {
      if (this.callSession === session) { this.callPagePushed = false; }
      logE(`MainScreen incoming call navigation failed: ${error.message}`);
    });
  }

  private viewingChatListInDock(): boolean {
    if (this.wallpaperSplit() && this.tab === 0) {
      return this.leftPaneView === LEFT_PANE_CHATS;
    }
    return this.tab === 0;
  }

  private dockChatUnread(): number {
    return resolveDockChatUnreadCount(
      this.viewingChatListInDock(),
      this.activeFolderKey,
      this.unread,
      this.activeFolderUnread
    );
  }

  private syncDockUnreadMotion(): void {
    const next: number = this.dockChatUnread();
    if (next === this.dockUnreadPrev) {
      return;
    }
    this.dockUnreadFlipUpActive = resolveUnreadFlipUp(
      this.dockUnreadPrev,
      next,
      this.dockUnreadFlipUpActive
    );
    this.dockUnreadPrev = next;
  }

  private dockUnreadTransition(count: number): ContentTransition | undefined {
    if (!canAnimateUnreadNumericFlip(count, BADGE_TEXT_CAP, powerFeatureEnabled(KEY_POWER_SMOOTH_TRANSITIONS))) {
      return undefined;
    }
    return this.dockUnreadFlipUpActive ? this.dockUnreadFlipUp : this.dockUnreadFlipDown;
  }

  // 胶囊某一格是否选中（图标主色 + 弹跳 + 无障碍里的「已选中」）。
  // 分栏下四个格都不是页签：tab 恒为 0（聊天页签不能卸载，否则聊天栈没了），
  // 直接比 tab 会让「聊天」永远亮着（用户 2026-11-24 报的第 4 个问题）。
  // 所以分栏时按左栏当前铺着哪个视图判，其余情况仍跟 tab 走。
  private dockSelected(index: number): boolean {
    if (this.wallpaperSplit() && this.tab === 0) {
      if (index === 0) {
        return this.leftPaneView === LEFT_PANE_CHATS || this.leftPaneView === LEFT_PANE_PROFILE;
      }
      if (index === 1) {
        return this.leftPaneView === LEFT_PANE_CONTACTS;
      }
      if (index === 2) {
        return this.leftPaneView === LEFT_PANE_SETTINGS;
      }
      return this.leftPaneView === LEFT_PANE_PROFILE;
    }
    return this.tab === index;
  }

  // 分栏下左栏三视图都不是页签：它们铺在左栏、右栏聊天原样留着，主容器根本
  // 不该切到对应的 TabContent。所以胶囊的选中下标单独推导——左栏铺着哪个视图
  // 就点亮哪一格，其余时候跟 tab 走。切主容器会把聊天页签卸载重建，聊天栈就没了。
  private paneViewFor(logical: number): string {
    if (logical === 1) {
      return LEFT_PANE_CONTACTS;
    }
    if (logical === 2) {
      return LEFT_PANE_SETTINGS;
    }
    return LEFT_PANE_PROFILE;
  }

  private railIndex(): number {
    let logical: number = this.tab === 3 ? 0 : this.tab;
    if (!this.wallpaperSplit() || this.tab !== 0) { return physicalTabIndex(logical, this.showContactsTab); }
    if (this.leftPaneView === LEFT_PANE_CONTACTS) {
      logical = 1;
    } else if (this.leftPaneView === LEFT_PANE_SETTINGS) {
      logical = 2;
    } else {
      // LEFT_PANE_CHATS 与 LEFT_PANE_PROFILE（从聊天顶栏头像进入的左栏子视图）共用物理 0 格，
      // 避免钳到末尾 Settings 格并在 onChange 回弹中把 Profile 覆盖成 Settings。
      logical = 0;
    }
    return physicalTabIndex(logical, this.showContactsTab);
  }

  private onRailChange(physicalIndex: number): void {
    const logical: number = logicalTabIndex(physicalIndex, this.showContactsTab);
    // Programmatic rail updates (including opening Profile inside the Chats pane)
    // can emit onChange with the current railIndex(). Ignore controlled echoes.
    if (physicalIndex === this.railIndex() && (!this.wallpaperSplit() || this.tab === 0)) {
      return;
    }
    if (!this.dockSelected(logical) || (this.wallpaperSplit() && this.tab !== 0)) {
      this.select(logical);
    }
  }

  // 分栏下把某一格（1 联系人 / 2 设置 / 3 资料）铺进左栏，右栏原样留着。
  // **右栏是全局唯一的一份内容**（用户 2026-11-24 报的第 2 个问题）：它永远只有
  // 会话页签那一条栈，切左栏视图只换左栏，绝不换右栏、也不切页签。之前点资料格
  // 会整页跳到「个人资料」页签（第 3 个问题），根因就是这里按「右栏有没有会话」
  // 分流到了别的页签——那条回退已经删掉。
  // 幂等：连点只切到聊天页签并保持该左栏视图，不会来回翻（6574abbe 的同一口径）。
  private openDockPane(index: number): void {
    let view: string = LEFT_PANE_PROFILE;
    if (index === 1) {
      view = LEFT_PANE_CONTACTS;
    } else if (index === 2) {
      view = LEFT_PANE_SETTINGS;
    }
    showLeftPane(view);
    if (this.tab !== 0) {
      this.appliedTab = 0;
      this.tab = 0;
    }
  }

  private select(index: number): void {
    // 分栏下四个格都不是页签：1/2/3 把对应视图铺进左栏，0 收回会话列表，
    // 中栏的聊天始终留着。幂等——连点只切到聊天页签、左栏不变。
    if (this.wallpaperSplit()) {
      if (index === 0) {
        const switched: boolean = closeLeftPane() || this.tab !== 0;
        this.appliedTab = 0;
        if (this.tab !== 0) { this.tab = 0; }
        if (!switched) { publishTabReTap(0); }
        return;
      }
      this.openDockPane(index);
      return;
    }
    if (index === this.tab) {
      // 点已经选中的页签：交给那一页自己处理（聊天页是回顶 / 跳下一个未读，
      // issue #35）。这里只发信号，不知道也不该知道对方怎么响应。
      publishTabReTap(index);
      return;
    }
    this.appliedTab = index;
    this.getUIContext().animateTo({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, DOCK_SWITCH_DURATION),
      curve: Curve.EaseOut
    }, (): void => { this.tab = index; });
  }

  // AppStorage 侧被外部改写（返回键递退）时，把 Tabs 真正切过去。自己内部
  // 的写入先记 appliedTab，这里就不会重复 changeIndex。
  private onLeftPaneViewChanged(): void {
    this.syncDockUnreadMotion();
    notifyBannerContextChanged();
  }

  private onTabExternallyChanged(): void {
    if (this.tab !== this.appliedTab) {
      this.appliedTab = this.tab;
    }
    // dockVisible() 也读 tab，所以切页签同样要重算一次。
    this.syncDock();
    notifyBannerContextChanged();
    this.syncDockUnreadMotion();
  }

  private syncDock(): void {
    this.drawnWarmup.update(this.getUIContext(), (): boolean => this.drawnHomeWarmupOn && this.dockActive && this.appIsForeground &&
      !this.accountSwitching && this.tab === 0 && this.chatNavBarVisible && !this.chatDetailHiding &&
      !this.chatViewerCoversWindow && stackOf('chat')?.size() === 0 &&
      chatEnv.drawnEnabled !== false && !chatEnv.bubbleMaterialOn);
    if (!this.dockVisible()) {
      this.dockRevealSeq++;
      this.dockRevealPending = false;
      this.dockShown = false;
      this.dockMounted = false;
      this.dockBarOpen = false;
      return;
    }
    if (this.dockShown || this.dockRevealPending) {
      return;
    }
    this.dockRevealPending = true;
    const seq: number = ++this.dockRevealSeq;
    const ui = this.getUIContext();
    ui.postFrameCallback(new OneShotFrameCallback((): void => {
      if (seq !== this.dockRevealSeq) {
        return;
      }
      if (!this.dockVisible()) {
        this.syncDock();
        return;
      }
      this.dockRevealPending = false;
      this.dockMounted = true;
      ui.animateTo({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, DOCK_FADE_DURATION),
        curve: Curve.EaseOut
      }, (): void => {
        this.dockBarOpen = true;
        this.dockShown = true;
      });
    }));
  }

  @Styles
  dockItemNormalStyle() {
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  // 按压反馈只能自己画。'control' 档材质确实自带 interactive 形变和 lightEffect
  // 触点光晕，但那层光感和它渲染的玻璃是同一块——挂到格子上，四个按钮底下就
  // 各多一块圆底（真机实测）。材质属于胶囊那一层，格子只负责缩放。
  @Styles
  dockItemPressedStyle() {
    .opacity(0.72)
    .scale({ x: 0.92, y: 0.92 })
  }

  private dockIconFontSize(index: number): number {
    if (index === 1) {
      return 23;
    }
    return 22;
  }

  private dockIconOffsetY(index: number): number {
    return index === 1 ? -1 : 0;
  }

  private dockIconResource(index: number): Resource {
    if (index === 1) {
      return this.dockSelected(1) ? $r('sys.symbol.person_2_fill') : $r('sys.symbol.person_2');
    }
    return $r('sys.symbol.slider_horizontal_2');
  }

  // label 是 ResourceStr 而不是 string：$r() 由框架在渲染时解析，天然跟随
  // 语言切换。原来传 str() 出来的普通字符串，切语言后要重启才更新 —— 依赖
  // langEpoch 触发重建的做法在这里不可靠，因为 setAppPreferredLanguage 是
  // 应用级设置，未必触发 Ability 的配置变更回调。
  @Builder
  dockItem(index: number, label: ResourceStr, labelKey: string) {
    Column({ space: 2 }) {
      Stack({ alignContent: Alignment.TopEnd }) {
        Stack({ alignContent: Alignment.Center }) {
          if (index === 0) {
            Stack({ alignContent: Alignment.Center }) {
              if (this.dockChatUnread() > 0) {
                Text(unreadBadgeText(this.dockChatUnread()))
                  .fontSize(10.5)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.dockSelected(0) ? $r('app.color.surface') : $r('app.color.home_preview_text'))
                  .maxLines(1)
                  .textAlign(TextAlign.Center)
                  .contentTransition(this.dockUnreadTransition(this.dockChatUnread()))
                  .transition(TransitionEffect.OPACITY
                    .combine(TransitionEffect.scale({ x: 0.86, y: 0.86 }))
                    .animation({
                      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 160),
                      curve: Curve.EaseOut
                    }));
              } else {
                Row({ space: 2.2 }) {
                  Row()
                    .width(2.6)
                    .height(2.6)
                    .borderRadius(1.3)
                    .backgroundColor(this.dockSelected(0) ? $r('app.color.surface') : $r('app.color.home_preview_text'));
                  Row()
                    .width(2.6)
                    .height(2.6)
                    .borderRadius(1.3)
                    .backgroundColor(this.dockSelected(0) ? $r('app.color.surface') : $r('app.color.home_preview_text'));
                  Row()
                    .width(2.6)
                    .height(2.6)
                    .borderRadius(1.3)
                    .backgroundColor(this.dockSelected(0) ? $r('app.color.surface') : $r('app.color.home_preview_text'));
                }
                .alignItems(VerticalAlign.Center)
                .justifyContent(FlexAlign.Center)
                .transition(TransitionEffect.OPACITY
                  .combine(TransitionEffect.scale({ x: 0.86, y: 0.86 }))
                  .animation({
                    duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 160),
                    curve: Curve.EaseOut
                  }));
              }
            }
            .constraintSize({ minWidth: 22 })
            .height(19)
            .padding({
              left: this.dockChatUnread() > 0 ? (this.dockSelected(0) ? 5 : 4) : 0,
              right: this.dockChatUnread() > 0 ? (this.dockSelected(0) ? 5 : 4) : 0
            })
            .backgroundColor(this.dockSelected(0) ? COLOR_TEXT_PRIMARY : Color.Transparent)
            .border({
              width: this.dockSelected(0) ? 0 : 1.6,
              color: $r('app.color.home_preview_text')
            })
            .borderRadius({ topLeft: 7, topRight: 7, bottomRight: 7, bottomLeft: 2 })
            .clip(true)
            .animation({
              duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 160),
              curve: Curve.EaseOut
            });
          } else {
            // 系统符号动效：选中时整体向上弹一下，动画曲线由系统给。
            SymbolGlyph(this.dockIconResource(index)).fontSize(this.dockIconFontSize(index))
              .fontColor([this.dockSelected(index) ? COLOR_TEXT_PRIMARY : $r('app.color.home_preview_text')])
              .renderingStrategy(this.dockSelected(index)
                ? SymbolRenderingStrategy.SINGLE
                : SymbolRenderingStrategy.MULTIPLE_OPACITY)
              .symbolEffect(
                new BounceSymbolEffect(EffectScope.WHOLE, EffectDirection.UP),
                this.dockSelected(index)
              )
              .offset({ y: this.dockIconOffsetY(index) });
          }
        }
        .constraintSize({ minWidth: 24 }).height(24);
        // 设置页签的红点：和「关于」那一行是同一个信号，一路引到更新入口。
        if (index === 2 && this.updateAvailable) {
          Row()
            .width(7)
            .height(7)
            .borderRadius(3.5)
            .backgroundColor($r('app.color.home_unread_dot'))
            .border({ width: 1.2, color: $r('app.color.surface') })
            .offset({ x: 5, y: -1 });
        }
      }
      .constraintSize({ minWidth: 24 }).height(24);
      Text(label).fontSize(11)
        .fontWeight(this.dockSelected(index) ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.dockSelected(index) ? COLOR_TEXT_PRIMARY : $r('app.color.home_preview_text'));
    }
    // 均分胶囊宽，选中不铺底色，由图标和文字显式表现选中态。
    .layoutWeight(1).height('100%')
    .justifyContent(FlexAlign.Center)
    .borderRadius((DOCK_H - DOCK_ITEM_INSET * 2) / 2)
    .stateStyles({
      normal: this.dockItemNormalStyle,
      pressed: this.dockItemPressedStyle
    })
    // 无障碍文本必须是普通字符串，所以这里另外收一个资源 key 现场取词；
    // 可见文案走上面的 $r()，两者语言一致。
    .accessibilityText(index === 0 && this.dockChatUnread() > 0
      ? str('a11y_tab_unread', this.dockLabel(labelKey), this.dockChatUnread(),
        this.dockSelected(index) ? str('a11y_selected') : '')
      : str('a11y_option_state', this.dockLabel(labelKey),
        this.dockSelected(index) ? str('a11y_selected') : ''))
    .onClick(() => { this.select(index); });
  }

  // Dock 标签必须经这里取：str() 出来的是普通字符串，节点只有在"构建时读过
  // 某个状态"才会随它重建 —— langEpoch 光声明不读，语言切换时 dock 纹丝不动
  // （用户实测要重启才生效）。这里显式读一次 langEpoch 建立依赖。
  private dockLabel(key: string): string {
    void this.langEpoch;
    return str(key);
  }

  // 分栏时 dock 归左栏：它导航的就是左栏内容，横跨整屏正好压在右栏的聊天输入框
  // 上（真机截图确认）。宽度不能写死——enableDragBar(true) 允许用户拖分割线。
  //
  // 认聊天(0)、联系人(1)、设置(2)三个页签：这三个的 HdsNavigation 都带
  // NavPathStack、都走默认的 Auto 模式，宽屏上会分栏。个人资料(3)现在也带
  // NavPathStack（编辑信息推进去），但仍显式 .mode(NavigationMode.Stack) 强制
  // 单栏——它在屏上时整页就是整屏宽，dock 缩在左边一条是错的，所以这一支照旧
  // 落到底下的 '100%'，不给它开第四个宽度键。
  // 三个页签各读各的键：拖过分割线之后左栏宽度不再相等，共用一个会在另外两个
  // 页签上错开。
  // 手机（单栏）下量到的就是整屏宽，自然退化为改造前的行为；还没量到（0）时
  // 同样退化，不会先闪一下窄条。
  // 藏掉联系人页签后胶囊里只剩三格，两侧留白补上空出的那一格（issue #135）。
  // 大屏是否把页签挪到侧边（官方 lg 断点 840vp，见 util/splitMetrics）。
  // 平板分栏：HdsTabs 的栏收起，改由自绘 dock() 压在左栏底部居中；其余一律手机模式。
  // 判据见 layoutBreakpoint.dockModeForBreakpoint（2026-09-17 定形态，改读系统断点）。
  // 小方形屏与紧凑高度阔屏上滑沉浸：仅在该形态收起底栏；换页签时 onChange 复位。
  private immersiveDockHidden(): boolean {
    return this.immersiveHidden && isCompactHeightImmersive(this.widthBp, this.heightBp, this.screenH);
  }

  private leftFloatingDock(): boolean {
    return dockModeForBreakpoint(this.widthBp, this.heightBp, this.forceSingleColumn, this.windowPortrait) === DOCK_MODE_LEFT_FLOATING;
  }

  private dockTabCount(): number {
    return this.showContactsTab ? 3 : 2;
  }

  private dockPadding(): number {
    const w: number = typeof this.dockWidth() === 'number'
      ? this.dockWidth() as number : this.screenW;
    return dockSidePadding(w, this.dockTabCount(), DOCK_SIDE_PADDING);
  }

  private dockMiniPadding(): number {
    const w: number = typeof this.dockWidth() === 'number'
      ? this.dockWidth() as number : this.screenW;
    return dockMiniSidePadding(w, this.dockTabCount(), DOCK_SIDE_PADDING, MINI_SIDE_MARGIN);
  }

  private dockWidth(): Length {
    if (this.tab === 0) {
      return this.navBarWidth > 0 ? this.navBarWidth - this.folderRailInset : '100%';
    }
    if (this.tab === 1) {
      return this.contactsNavBarWidth > 0 ? this.contactsNavBarWidth : '100%';
    }
    if (this.tab === 2) {
      return this.settingsNavBarWidth > 0 ? this.settingsNavBarWidth : '100%';
    }
    return '100%';
  }


  private storedNavBarFlag(tab: number): boolean {
    if (tab === 0) {
      return this.chatNavBarVisible;
    }
    if (tab === 1) {
      return this.contactsNavBarVisible;
    }
    if (tab === 2) {
      return this.settingsNavBarVisible;
    }
    if (tab === 3) {
      return this.profileNavBarVisible;
    }
    return false;
  }

  private dockVisible(): boolean {
    // 查看器占用整个窗口；旋转中断点/导航可见回调不同步也不能露出 Dock。
    if (this.chatViewerCoversWindow) {
      return false;
    }
    // 分栏下左栏是常驻的一列，navBar 永远在——各页签那个 *NavBarVisible 标志
    // 描述的是「单栏下有没有左栏」，不是「分栏下左栏该不该有」。设置页里点进
    // 一个子页会把 settings 那个键写成 false，若继续拿它当开关，dock 会跟着
    // 一起消失（用户 2026-11-24 报的第 1 个问题）。所以分栏下不看那个标志。
    if (this.wallpaperSplit() && this.tab === 0) {
      return this.dockActive && this.appIsForeground;
    }
    return this.dockActive && this.appIsForeground && !(this.tab === 0 && this.chatDetailDockHiding) && this.storedNavBarFlag(this.tab);
  }

  // Floating capsule: outer Column carries the horizontal padding + bottom
  // margin (width('100%') + horizontal margin conflict on the same node in
  // ArkUI), inner Row is the pill itself.
  // **必须在这里读一次 materialEpoch**：overlayGlassFill / materialModifier 都是
  // 普通函数，订阅不了设置变化；用户改厚度或光感后，只有读过这个纪元的子树才会
  // 重新渲染、重新取修饰器实例（修饰器缓存也按 epoch 分代）。dock 的 dockBlur()
  // 早就是这么写的，新加的这几个控件漏了——表现就是"厚度调了没反应"。
  // 2026-11-18：控制类圆钮改由 NativeGlassHost 承载系统材质，
  // controlFill()/controlBlur()（自绘玻璃两件套）随之移除。

  // 音乐中心开着时那颗专辑球常驻（用户 2026-09-18），它同时是音乐中心的入口。
  @StorageProp(KEY_MUSIC_CENTER_ON) private musicCenterOn: boolean = true;

  // 迷你条在不在场。判据和 dockMiniBarState 那半必须一致：音乐中心开着时
  // 不看播放状态（用户 2026-09-18：「只要开着，那个 minitab 就不关」），
  // 关着时才回到"有曲子在放才挂"。
  private miniBarActive(): boolean {
    return this.musicCenterOn || (this.musicLive && this.nowPlaying !== null);
  }

  private miniState(): string {
    return dockMiniBarState(this.nowPlaying !== null && this.musicLive,
      this.playerExpanded, this.musicCenterOn);
  }

  private toggleMiniPlayer(): void {
    this.getUIContext().animateTo({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 220),
      curve: Curve.EaseOut
    }, (): void => { this.playerExpanded = !this.playerExpanded; });
  }

  // 播放/暂停走 VoicePlayback 全局单例：通道里带了 path，所以不依赖任何页面。
  private toggleMiniPlayback(): void {
    const np: NowPlaying | null = this.nowPlaying;
    if (np === null) {
      return;
    }
    getVoicePlayback().toggleMusicById(np.messageId);
  }

  // 终止：整条收掉，底栏掉回四格。
  private stopMiniPlayback(): void {
    const np: NowPlaying | null = this.nowPlaying;
    getVoicePlayback().stop();
    if (np !== null) {
      clearNowPlaying(np.messageId);
    }
    this.playerExpanded = false;
  }

  // 点信息区回到那条消息。navigateToChat 是所有会话入口的唯一漏斗，jumpTo
  // 由它带进去（会话已经开着时走 chatJumpChannel 那条旁路）。
  private openNowPlayingMessage(): void {
    const np: NowPlaying | null = this.nowPlaying;
    if (np === null || np.chatId === 0) {
      return;
    }
    const params: Record<string, Object> = { 'chatId': np.chatId, 'jumpTo': np.sourceMessageId ?? np.messageId };
    navigateToChat(params, 'navbar').catch(logChatNavFailure);
  }

  // 折叠态右侧那颗专辑球：点一下摊开成播放条。
  @Builder
  albumBall() {
    // 按下+跟手：位移挂在包住玻璃的 Stack 上，玻璃（NativeGlassHost）才跟着动。
    PressFollowBox() {
      this.albumBallBody()
    }
  }

  @Builder
  albumBallBody() {
    Stack() {
      // 玻璃垫层：内容区拿不到系统材质，靠 Toggle 承载层（2026-11-18 全应用统一）。
      NativeGlassHost({ surface: 'control',
        hostWidth: MINI_BALL,
        hostHeight: MINI_BALL,
        hostRadius: MINI_BALL / 2,
        dark: this.appDark
      });
      if (this.nowPlaying !== null && this.nowPlaying.coverPath !== '') {
        Image(this.nowPlaying.coverPath.startsWith('/')
          ? `file://${this.nowPlaying.coverPath}` : this.nowPlaying.coverPath)
          .draggable(false).width('100%').height('100%').objectFit(ImageFit.Cover);
      } else {
        SymbolGlyph($r('sys.symbol.music_note_list')).fontSize(18).fontColor([this.accent()]);
      }
    }
    .width(MINI_BALL).height(MINI_BALL).borderRadius(MINI_BALL / 2)
    // 'control' 那一档：它是唯一同时给 interactive（按压形变）和 lightEffect
    // （触点流光）的面，也就是"光感"的来源——见 overlayMaterial 的
    // interactionBase / lightEffectBase。写死 surface_alt 是一块不透明实心片，
    // 材质和光感都挂不上（首页 ChatListPage.topAction 就是这一档的范本）。
    .clip(true)
    .margin({ left: 6 })
    .accessibilityText(str('mc_title'))
    .onClick((): void => {
      // 没有曲目时展开播放条没有意义（条里一片空），直接进音乐中心。
      if (this.nowPlaying === null) {
        navigateToSetting('MusicCenterPage');
        return;
      }
      this.toggleMiniPlayer();
    });
  }

  // 展开态：只留个人资料头像那一格（点它只收起播放条，**不跳转**）+ 播放条。
  @Builder
  collapsedProfileItem() {
    Stack() {
      AvatarView({ avatarPath: this.meAvatar, initials: this.meInitials, colorSeed: this.myId, avatarSize: 24 });
    }
    .width(28).height(28).borderRadius(24 / 3 + 2)
    .border({ width: 2, color: COLOR_TAB_UNSELECTED })
    .margin({ left: 4 })
    .onClick((): void => { this.toggleMiniPlayer(); });
  }

  @Builder
  miniPlayer() {
    // 按下+跟手：整条播放条连玻璃一起动。
    // 外面这层 Row 只用来承接 layoutWeight（尾随闭包后面不能直接挂属性）。
    Row() {
      PressFollowBox() {
        this.miniPlayerBody()
      }
    }
    .layoutWeight(1).height('100%')
  }

  @Builder
  miniPlayerBody() {
    Row({ space: 8 }) {
      Stack() {
        NativeGlassHost({ surface: 'control',
          hostWidth: MINI_COVER,
          hostHeight: MINI_COVER,
          hostRadius: MINI_COVER / 2,
          dark: this.appDark
        });
        if (this.nowPlaying !== null && this.nowPlaying.coverPath !== '') {
          Image(this.nowPlaying.coverPath.startsWith('/')
            ? `file://${this.nowPlaying.coverPath}` : this.nowPlaying.coverPath)
            .draggable(false).width('100%').height('100%').objectFit(ImageFit.Cover);
        } else {
          SymbolGlyph($r('sys.symbol.music_note_list')).fontSize(16).fontColor([this.accent()]);
        }
      }
      .width(MINI_COVER).height(MINI_COVER).borderRadius(MINI_COVER / 2)
      .clip(true);
      // 没曲目时这条是音乐中心的常驻入口，不能写「正在播放」（见 DockMiniBar 同处）。
      Column() {
        Text(this.nowPlaying !== null
          ? nowPlayingTitle(this.nowPlaying.title, str('svc_playing')) : str('mc_title'))
          .fontSize(13).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        if (this.nowPlaying === null) {
          Text($r('app.string.mc_minibar_idle')).fontSize(11).fontColor(COLOR_TAB_UNSELECTED)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        } else if (this.nowPlaying.performer !== '') {
          Text(this.nowPlaying.performer).fontSize(11).fontColor(COLOR_TAB_UNSELECTED)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      // 信息区整块可点：有曲目回到那条消息，没有就进音乐中心。
      .onClick((): void => {
        if (this.nowPlaying === null) {
          navigateToSetting('MusicCenterPage');
          return;
        }
        this.openNowPlayingMessage();
      });
      // 没曲目时没东西可控，收起来（见 DockMiniBar 同处）。
      if (this.nowPlaying !== null) {
      Stack() {
        NativeGlassHost({ surface: 'control', hostWidth: 32, hostHeight: 32, hostRadius: 16, dark: this.appDark });
        Row() {
          SymbolGlyph($r(this.musicPaused ? 'sys.symbol.play_fill' : 'sys.symbol.pause_fill'))
            .fontSize(18).fontColor([COLOR_TEXT_PRIMARY]);
        }
        .width(32).height(32).justifyContent(FlexAlign.Center);
      }
      .width(32).height(32)
      .onClick((): void => { this.toggleMiniPlayback(); });
      Stack() {
        NativeGlassHost({ surface: 'control', hostWidth: 30, hostHeight: 30, hostRadius: 15, dark: this.appDark });
        Row() {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(15).fontColor([COLOR_TAB_UNSELECTED]);
        }
        .width(30).height(30).justifyContent(FlexAlign.Center);
      }
      .width(30).height(30)
      .margin({ right: 4 })
      .onClick((): void => { this.stopMiniPlayback(); });
      } else {
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([COLOR_TAB_UNSELECTED])
          .margin({ right: 8 });
      }
    }
    .width('100%').height('100%')
    .alignItems(VerticalAlign.Center);
  }

  // ── HdsTabs 的四个页签项 ────────────────────────────────────────────
  //
  // `.tabBar()` 收 CustomBuilder（`tab_content.d.ts` 的重载里明写着），所以
  // **头像、未读角标、长按切账号这些自绘内容全都能留**——官方样例用
  // BottomTabBarStyle 只是它自己的选择，不是 HdsTabs 的约束。
  //
  // 「联系人」被关掉时**仍然保留它的 TabContent**，只是页签项画成空：四个
  // 下标（0 会话 / 1 联系人 / 2 设置 / 3 我的）散落在 AppStorage、profileNav、
  // chatNav 里，抽掉一个 TabContent 会让后面两个整体前移，那是另一场事故。
  @Builder
  tabBarChats() {
    this.dockItem(0, $r('app.string.tab_chats'), 'tab_chats');
  }

  @Builder
  tabBarContacts() {
    if (this.showContactsTab) {
      this.dockItem(1, $r('app.string.tab_contacts'), 'tab_contacts');
    }
  }

  @Builder
  tabBarSettings() {
    this.dockItem(2, $r('app.string.settings_title'), 'settings_title');
  }

  private dockBottomGap(): number {
    return Math.max(DOCK_GAP, this.bottomSafe + DOCK_SAFE_EXTRA);
  }

  @Builder
  dock() {
    Column() {
      // 选中不再画底。原先是一块跟着 tab 滑的药丸，在玻璃胶囊上等于第二层
      // 不透明底色，正好压在材质上面。现在靠主色 + 图标自己的弹跳表示选中，
      // 外面那层 Stack（唯一作用是给药丸定位）也一并去掉了。
      // 胶囊玻璃：内容区拿不到系统材质，走 Toggle 承载层（2026-11-18 全应用统一）。
      Stack() {
        SystemGlassSurface({ surface: 'control', radius: DOCK_H / 2, fill: true, dark: this.appDark }) {
      Row() {
        // 三态：无播放=四格；在播放未展开=四格 + 专辑球；已展开=头像 + 播放条。
        // 判据是纯函数，见 util/dockMiniBar。
        if (dockShowsTabs(this.miniState())) {
          this.dockItem(0, $r('app.string.tab_chats'), 'tab_chats');
          if (this.showContactsTab) {
            this.dockItem(1, $r('app.string.tab_contacts'), 'tab_contacts');
          }
          this.dockItem(2, $r('app.string.settings_title'), 'settings_title');
        } else {
          this.collapsedProfileItem();
        }
        if (dockShowsAlbumBall(this.miniState())) {
          this.albumBall();
        }
        if (dockShowsPlayer(this.miniState())) {
          this.miniPlayer();
        }
      }
      .alignItems(VerticalAlign.Center)
      .width('100%').height('100%');
        }
      }
      .width('100%').height(DOCK_H)
      .borderRadius(DOCK_H / 2)
      .clip(true);
    }
    .width(this.dockWidth())
    // 两侧留白 16 → 28 → 40，胶囊再窄一档。四个格子是 layoutWeight 均分的，
    // 收窄只吃格子宽度，图标和文字尺寸不动——但「联系人」是最长的一条，
    // 再窄就该撞它了。
    .padding({ left: this.dockPadding(), right: this.dockPadding() })
    .margin({ bottom: this.keyboardH > 0
      ? DOCK_GAP
      : this.dockBottomGap() })
    // 返回列表时淡入；进入目的页时 syncDock() 同帧撤下玻璃层。
    .opacity(this.dockShown ? 1 : 0)
    // 下面这两行是**退场空档**的正解，缺一不可，都在 dockShown 翻 false 的那一
    // 帧立即生效（两者都不是可动画属性，animateTo 不会把它们摊到 160ms 上）：
    //
    //   enabled(false)          官方「禁用控制」：设置了它的组件**及其子组件**
    //                           不发起触摸测试，直接返回父组件继续测试——正好
    //                           让点击落到兄弟节点 Tabs（也就是 ChatPage）上。
    //                           四个格子的 onClick 都在子节点上，只靠下面那行
    //                           是盖不住的（HitTestMode.None 的原文是「自身不接收
    //                           事件，但**不会阻塞子组件**继续做触摸测试」）。
    //   hitTestBehavior(None)   把 dock 自己这一层也从响应链里摘掉，免得它命中
    //                           后按 Default 的规则阻塞兄弟节点。
    //
    // 没有视觉副作用：Column/Row/Text/SymbolGlyph/Image 都没有内置禁用态样式
    // （官方 enabled 示例里那个变灰是自己额外写的 opacity(0.4)）。
    .enabled(this.dockShown)
    .hitTestBehavior(this.dockShown ? HitTestMode.Default : HitTestMode.None)
    // visibility 保留同一个组件实例，供返回时先挂载再淡入。
    .visibility(this.dockMounted ? Visibility.Visible : Visibility.None);
  }

  // dock 的底色/模糊读一次 materialEpoch：厚度/关闭改了才会重绘。厚度「关闭」
  // 时底色退回实色 surface，否则还是那层玻璃色（材质在的时候压在材质上做染色）。
  onShowContactsTabChanged(): void {
    if (!this.showContactsTab && this.leftPaneView === LEFT_PANE_CONTACTS) { closeLeftPane(); }
    if (!this.showContactsTab && this.tab === 1) {
      this.tab = 0;
    }
  }

  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  build() {
    // BottomStart 而不是 Bottom：dock 分栏时是一条定宽的左栏内容，居中就飘到
    // 两栏中间去了。Tabs 是 width/height 100%，换对齐方式影响不到它。
    // Start 会跟着布局方向镜像，和 navBar 默认的 NavBarPosition.Start 一致。
    Stack({ alignContent: Alignment.BottomStart }) {
      // 壁纸在最底：Tabs 与 dock 都画在它之上。挂在 MainScreen 而不是 Index，
      // 是为了不把登录流程也铺上（见 pages/common/AppBackdrop 的说明）。
      AppBackdrop({ split: this.wallpaperSplit() });
      // index 显式跟住 mainTabIndex，Tabs 才不会在树重建后从 0 开始——
      // 见 aboutToAppear 里的说明。稳态下它与 controller.changeIndex 同值，
      // 重复驱动是幂等的。
      // **喂物理下标**：联系人关掉时它的 TabContent 整个不渲染，后面两个
      // 各前移一位；逻辑下标（0/1/2/3）是全应用契约，一个都不能动。
      // 见 util/mainTabIndex。
      HdsTabs({
        controller: this.controller,
        index: Math.min(physicalTabIndex(this.tab, this.showContactsTab), this.dockTabCount() - 1)
      }) {
        TabContent() { ChatListPage(); }
        .tabBar(this.tabBarChats());
        if (this.showContactsTab) {
          TabContent() { ContactsPage(); }
          .tabBar(this.tabBarContacts());
        }
        TabContent() { SettingsPage(); }
        .tabBar(this.tabBarSettings());
      }
      // 栏由 HdsTabs 自己画（官方《沉浸光感》「底部导航适配」那一节）：
      // barOverlap 让它浮在内容之上（6.0.0(20) 就有），胶囊形态与沉浸光感在
      // barFloatingStyle 里，那是 6.1.0(23) 起——所以只有它走版本闸的修饰器，
      // 其余属性所有版本通用，不需要第二套实现。
      // 分栏时不用它的栏（官方悬浮样式按整窗居中、会压在两栏分割线上，又给不了非对称边距），
      // 栏高收到 0、悬浮样式与迷你条都不挂，由下面的自绘 dock() 压在左栏底部居中（2026-09-17）。
      // 侧边竖排页签（vertical + barPosition.Start）随之删除：现在只有手机模式和平板分栏两种。
      .barOverlap(true)
      .vertical(false)
      .barMode(BarMode.Fixed)
      .barPosition(BarPosition.End)
      // 底栏收起时（进会话页、全屏媒体）HDS 仍会在栏区顶端画一条 1px 分隔线，
      // 位置正好压在输入栏下沿，观感就是输入栏底下多出一条白线。
      // 这条线属于 HdsTabs，barHeight(0) / barVisible(false) 都关不掉，只有 divider 能关。
      .divider({ mode: DividerMode.NONE })
      // 进会话页等场景要收起底栏（收高度）。
      // （23+ 另有 controller.applyHideAnimation 能带动画，等这一步验完再加。）
      .barHeight(this.dockBarOpen && !this.leftFloatingDock() && !this.immersiveDockHidden() ? DOCK_H : 0)
      // **一次都不设 barWidth**，交给修饰器按 sideBarWidth 决定（横排恒传 null）。
      // 依据见 HdsTabsFloatingOptions.sideBarWidth 里抄的官方两段。
      .attributeModifier(hdsTabsFloatingModifier('phone', {
        bottomMargin: this.dockBottomGap(),
        sideBarWidth: null,
        // 没有迷你条时复用迁移前那套留白算法（胶囊宽度回到原来的比例）；
        // 有迷你条时放开，否则页签和播放条挤在一起会重叠。
        sideMargin: this.miniBarActive() ? this.dockMiniPadding() : this.dockPadding(),
        // 见 miniBarActive：音乐中心开着时常驻，关着时才是"有曲子在放才挂"。
        // 分栏时迷你播放条由自绘胶囊自己画（dock() 里的专辑球 / 播放条），这里不挂。
        miniBar: this.miniBarActive() && !this.leftFloatingDock()
          ? this.miniBarHolder.content(this.getUIContext(), wrapBuilder(dockMiniBarLayer))
          : null,
        // 宽屏上底栏跟随握持手左右移动（智感握姿）。
        //
        // 【查证记录】排查「胶囊只裹住右边两格」时一度怀疑是它，实测把它关掉
        // **没有任何变化**，真凶是组件级的 barWidth（见 sideBarWidth）。官方对
        // 这个字段也没有"仅宽屏"的限制，所以照原样保留。
        adaptToHandedness: this.holdingHandAdapt,
        // 分栏（栏已收起）时整套悬浮样式不应用（见 HdsTabsFloatingOptions.floating）。
        floating: !this.leftFloatingDock(),
        // 关掉 HdsTabs 默认那层浅色渐变遮罩：压在壁纸上是一大片白雾。
        gradientMaskColor: Color.Transparent,
        epoch: this.materialEpoch,
        barVisible: this.dockBarOpen && !this.leftFloatingDock() && !this.immersiveDockHidden()
      }))
      .scrollable(false)
      .onTabBarClick((_index: number): void => { navigationHaptics.play('dock'); })
      .animationDuration(powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, DOCK_SWITCH_DURATION))
      .onAnimationStart((_currentIndex: number, targetIndex: number) => {
        const target: number = logicalTabIndex(targetIndex, this.showContactsTab);
        if (this.tab !== target) {
          this.getUIContext().animateTo({
            duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, DOCK_SWITCH_DURATION),
            curve: Curve.EaseOut
          }, (): void => { this.tab = target; });
        }
      })
      .onChange((index: number) => {
        // 换页签一律放出沉浸式收起的栏：别的页签的列表不写这个状态，
        // 收着的页签栏在那边就再也出不来了（SPEC-04）。
        if (this.immersiveHidden) {
          AppStorage.setOrCreate(KEY_IMMERSIVE_BARS_HIDDEN, false);
        }
        // Keep the dock synced if Tabs changes its final index after a rapid
        // sequence of taps. index 是**物理**下标，换回逻辑再比。
        const logical: number = logicalTabIndex(index, this.showContactsTab);
        if (this.tab !== logical) {
          this.appliedTab = logical;
          this.tab = logical;
        }
      })
      .width('100%').height('100%');

      // 分栏：自绘胶囊压在左栏底部居中（2026-09-17 用户要求，取代侧边竖排）。宽度跟左栏
      // （dockWidth 读各页签的 navBar 宽，拖分割线也跟着走），两侧留白由 dockPadding 算，
      // 所以胶囊在左栏里居中；外层 Stack 是 BottomStart 对齐，整条贴在左下。
      // 这里用 if 只随分栏/不分栏切换，进出目的页的显隐仍走 dock() 自己的
      // opacity / enabled / visibility（下面那段说明的就是那件事）。
      // 底部边缘淡化已下放到列表容器本身（见 pages/chatlist/MainTabBody.ets 与
      // ChatListView.ets 列表容器上的 linearGradientBlur）。这里原来是全屏一条 Column + backdropBlur：它既盖住了底部
      // 胶囊（把胶囊糊成一片），又因为 position 的 calc 失效被画到屏幕顶部去糊标题。
      // 渐隐属于可滚动内容，就该画在列表里、只糊列表自己，不在屏幕层压任何东西。
      if (this.leftFloatingDock()) {
        HdsTabs({ controller: this.railController, index: Math.min(this.railIndex(), this.dockTabCount() - 1) }) {
          TabContent() { Column().width(0).height(0); }.tabBar(this.tabBarChats())
          if (this.showContactsTab) {
            TabContent() { Column().width(0).height(0); }.tabBar(this.tabBarContacts())
          }
          TabContent() { Column().width(0).height(0); }.tabBar(this.tabBarSettings())
        }
        .barOverlap(true)
        .vertical(false)
        .barMode(BarMode.Fixed)
        .barPosition(BarPosition.End)
        // 同上：分栏这条自绘胶囊也有同一条分隔线。
        .divider({ mode: DividerMode.NONE })
        .barHeight(DOCK_H)
        .attributeModifier(hdsTabsFloatingModifier('rail', {
          bottomMargin: this.dockBottomGap(),
          sideBarWidth: null,
          // 与手机端同一套留白规则：有迷你条时放开到 MINI_SIDE_MARGIN，否则页签和播放条叠在一起。
          sideMargin: this.miniBarActive() ? this.dockMiniPadding() : this.dockPadding(),
          // **音乐中心/迷你播放条直接复用手机端那一份**（DockMiniBar 的 miniBar 槽），
          // 不再由平板自绘 dock() 画专辑球/播放条（用户 2026-11-07 修正：
          // 统一两端音乐中心实现，不是恢复平板旧 Dock）。
          miniBar: this.miniBarActive()
            ? this.miniBarHolder.content(this.getUIContext(), wrapBuilder(dockMiniBarLayer))
            : null,
          adaptToHandedness: this.holdingHandAdapt,
          floating: true,
          gradientMaskColor: Color.Transparent,
          epoch: this.materialEpoch,
          barVisible: this.dockMounted
        }))
        .scrollable(false)
        .onTabBarClick((index: number): void => {
          navigationHaptics.play('dock');
          this.select(logicalTabIndex(index, this.showContactsTab));
        })
        .onChange((index: number): void => {
          this.onRailChange(index);
        })
        .width(this.dockWidth())
        .offset({ x: this.tab === 0 ? this.folderRailInset : 0 })
        .height(DOCK_H + this.dockBottomGap() + 8)
        // 保留 HDS 页签与音乐胶囊状态；进出目的页走短快淡入+轻上移过渡，隐藏时禁用交互。
        .opacity(this.dockShown ? 1 : 0)
        .translate({ y: this.dockShown ? 0 : 10 })
        .scale({ x: this.dockShown ? 1 : 0.97, y: this.dockShown ? 1 : 0.97 })
        .visibility(this.dockMounted ? Visibility.Visible : Visibility.Hidden)
        .enabled(this.dockShown)
        .hitTestBehavior(this.dockShown ? HitTestMode.Default : HitTestMode.None);
      }

      // 分栏下不再调用 dock()：普通页签走上面的系统胶囊，音乐中心/迷你播放条走同一颗
      // 胶囊的 miniBar 槽（与手机端同一份 DockMiniBar 实现，用户 2026-11-07 修正）。
      // dock() 方法本体本轮不删除（避免扩大改动面），但已无调用点；要恢复旧平板 Dock
      // 只需在此处重新加回 `if (this.leftFloatingDock()) { this.dock(); }`。

      // dock 常驻在树上，藏与不藏由它自己的 opacity / enabled / visibility 决定
      // （见 dock() 末尾与 syncDock()）。这里**不能**用 `if`：条件渲染摘掉的子树
      // 在退场过渡期间不再重新构建，属性冻结在「还可点」的那一版上，于是有
      // 160ms 的空档能吃掉落在 ChatPage 输入区上的点击。
      Row()
        .width(0)
        .height(0)
        .keyboardShortcut(FunctionKey.ESC, [], (): void => { dispatchDesktopShortcut(SHORTCUT_ESCAPE); })
        .keyboardShortcut('f', [ModifierKey.CTRL], (): void => { dispatchDesktopShortcut(SHORTCUT_FIND); })
        .keyboardShortcut('k', [ModifierKey.CTRL], (): void => { dispatchDesktopShortcut(SHORTCUT_GLOBAL_SEARCH); })
        .keyboardShortcut(',', [ModifierKey.CTRL], (): void => { dispatchDesktopShortcut(SHORTCUT_OPEN_SETTINGS); })
        .keyboardShortcut(FunctionKey.DPAD_UP, [ModifierKey.ALT], (): void => { dispatchDesktopShortcut(SHORTCUT_PREV_CHAT); })
        .keyboardShortcut(FunctionKey.DPAD_DOWN, [ModifierKey.ALT], (): void => { dispatchDesktopShortcut(SHORTCUT_NEXT_CHAT); })
        .keyboardShortcut('1', [ModifierKey.CTRL], (): void => { dispatchDesktopShortcut(SHORTCUT_FOLDER, 0); })
        .keyboardShortcut('2', [ModifierKey.CTRL], (): void => { dispatchDesktopShortcut(SHORTCUT_FOLDER, 1); })
        .keyboardShortcut('3', [ModifierKey.CTRL], (): void => { dispatchDesktopShortcut(SHORTCUT_FOLDER, 2); })
        .keyboardShortcut('4', [ModifierKey.CTRL], (): void => { dispatchDesktopShortcut(SHORTCUT_FOLDER, 3); })
        .keyboardShortcut('5', [ModifierKey.CTRL], (): void => { dispatchDesktopShortcut(SHORTCUT_FOLDER, 4); })
        .keyboardShortcut('6', [ModifierKey.CTRL], (): void => { dispatchDesktopShortcut(SHORTCUT_FOLDER, 5); })
        .keyboardShortcut('7', [ModifierKey.CTRL], (): void => { dispatchDesktopShortcut(SHORTCUT_FOLDER, 6); })
        .keyboardShortcut('8', [ModifierKey.CTRL], (): void => { dispatchDesktopShortcut(SHORTCUT_FOLDER, 7); })
        .keyboardShortcut('9', [ModifierKey.CTRL], (): void => { dispatchDesktopShortcut(SHORTCUT_FOLDER, 8); });
    }
    .width('100%').height('100%')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .onTouch((): void => { this.drawnWarmup.cancel(); });
  }
}
