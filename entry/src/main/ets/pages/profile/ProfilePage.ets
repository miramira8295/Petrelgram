import { showToast } from '../../util/toast';
import { collapseFloatingVideo } from '../../util/floatingVideoRuntime';
import { TelegramQrScanner } from '../../services/TelegramQrScanner';

import { openMiniAppPage } from '../../util/miniAppNav';
import { mainAppChatId } from '../../util/botMainApp';
import { pageMarginVp } from '../../util/pageMargin';
import {
  AVATAR_PROFILE_BASE, AVATAR_PROFILE_RING, AVATAR_TOP_LIFT, AVATAR_EXPAND_AT, AVATAR_COLLAPSE_AT, AVATAR_SNAP_MS,
  AVATAR_TEXT_INSET, AVATAR_TEXT_BOTTOM, AVATAR_TEXT_H, AVATAR_HEAD_ROW, AVATAR_HEAD_GAP,
  AVATAR_BUTTON_INSET, AVATAR_CARD_RADIUS,
  canExpandAvatar, avatarUsesCardLayout, avatarRatioOf, avatarWidthOf, avatarHeightOf,
  avatarRadiusOf, avatarRingOf, avatarOffsetYOf, avatarDecodeWidthOf, avatarDecodeHeightOf
} from '../../util/avatarMorph';
import {
  HEIGHT_BP_LG, KEY_HEIGHT_BREAKPOINT, KEY_WINDOW_PORTRAIT, KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM, WIDTH_BP_MD, isSplitByBreakpoint
} from '../../util/layoutBreakpoint';
import { router, promptAction, curves, RectShape } from '@kit.ArkUI';
import { profileMenuItems } from '../../util/profileMenu';
import { showProfileMoreMenu } from './ProfileMoreMenu';
import {
  KEY_SURFACE_GLASS_ON, SURFACE_GLASS_EPOCH, SURFACE_GLASS_ON_DEFAULT,
  surfaceGlassFill
} from '../../util/surfaceGlass';
import { getChatStore, getTdClient, getCallSession } from '../../tdkit/Globals';
import { ProfileStore, CommonGroup, StoryItem, GiftItem, AvailGift } from '../../store/ProfileStore';
import {
  ChatProfileStore, ProfileContentItem,
  PROFILE_TAB_MEMBERS, PROFILE_TAB_MEDIA, PROFILE_TAB_FILES, PROFILE_TAB_LINKS,
  PROFILE_TAB_MUSIC, PROFILE_TAB_POLLS, PROFILE_TAB_VOICE,
  PROFILE_TAB_VIDEO_NOTES, PROFILE_TAB_GIFS, PROFILE_TAB_GIFTS
} from '../../store/ChatProfileStore';
import {
  GLASS_GAP, GLASS_RADIUS_CARD, GLASS_RADIUS_TILE,
  GLASS_SHADOW_COLOR, GLASS_SHADOW_RADIUS, GLASS_SHADOW_Y
} from './ProfileGlass';
import {
  overlayBackdropBlur, overlayGlassFill, MATERIAL_EPOCH
} from '../../util/overlayMaterial';
import { AvatarView } from '../chatlist/AvatarView';
import { TopGlassAction } from '../chatlist/TopGlassAction';
import { ProfileActionTile, ProfileHeroScrim } from './ProfileActionTile';
import { ProfileMediaRow } from './ProfileMediaRow';
import { ProfileContentRow, profileContentKey } from './ProfileContentRow';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { guardKey } from '../../util/keyGuard';
import { chunkRows } from '../../util/gridRows';
import { QrDialog } from '../common/QrDialog';
import { AvatarViewer } from '../common/AvatarViewer';
import { TgsStickerView } from '../chat/TgsStickerView';
import { WebmStickerView } from '../chat/WebmStickerView';
import { TdObject, TdRequest, TdError } from '../../tdkit/TdTypes';
import {
  COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_ICON_SECONDARY, COLOR_TEXT_SECONDARY,
  KEY_APP_DARK
} from '../../util/theme';
import { AppBackdrop } from '../common/AppBackdrop';
import { KEY_APP_BG_ON, KEY_FORCE_SINGLE_COLUMN
} from '../../store/AppSettings';
import { ExpandableText } from './ExpandableText';
import { openUrl } from '../../util/openUrl';
import { common } from '@kit.AbilityKit';
import { publicLink } from '../../util/telegramLink';
import { MUTE_LONG, setMute } from '../../store/ChatActions';
import { str } from '../../util/strings';
import { isOnlineStatusText } from '../../util/formatUserStatus';
import {
  addContactRequest, importContactsRequest, searchUserByPhoneNumberRequest
} from '../../util/contactAddRequest';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { logChatNavFailure, navigateToChat } from '../../util/chatNav';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import { stackOf } from '../../util/navStacks';
import { logE } from '../../util/log';
import { mediaCellSize as mediaGridCellSize, mediaFallbackContentWidth, mediaRowHeight } from '../../util/mediaGrid';
import { adaptiveMediaGridColumns } from '../../util/wideFoldableAdapt';
import { HdsNavDestination } from '@kit.UIDesignKit';
import { emojiStatusVisible } from '../../util/emojiStatus';

const CARD_BG: ResourceColor = $r('app.color.surface');
const CARD_RADIUS: number = 14;
const PAGE_BG: ResourceColor = $r('app.color.page_bg');
const PROFILE_TAB_STORIES: string = 'profileStories';
const PROFILE_TAB_RECEIVED_GIFTS: string = 'profileGifts';
const PROFILE_TAB_GROUPS: string = 'commonGroups';
const PROFILE_TAB_BAR_HEIGHT: number = 50;
const PROFILE_TAB_INDICATOR_HEIGHT: number = 3;

interface UserProfileTab {
  key: string;
  label: string;
}

const USER_PROFILE_TABS: UserProfileTab[] = [
  { key: PROFILE_TAB_STORIES, label: str('mp_stories') },
  { key: PROFILE_TAB_MEDIA, label: str('cpp_media') },
  { key: PROFILE_TAB_FILES, label: str('storage_file') },
  { key: PROFILE_TAB_LINKS, label: str('cpp_links') },
  { key: PROFILE_TAB_MUSIC, label: str('storage_audio') },
  { key: PROFILE_TAB_POLLS, label: str('poll_word') },
  { key: PROFILE_TAB_VOICE, label: str('storage_voice') },
  { key: PROFILE_TAB_VIDEO_NOTES, label: str('cp_video_message') },
  { key: PROFILE_TAB_GIFS, label: 'GIF' },
  { key: PROFILE_TAB_RECEIVED_GIFTS, label: str('cpp_gifts') },
  { key: PROFILE_TAB_GROUPS, label: str('gn_group') }
];

// User profile page (Telegram-style): avatar header, quick actions, personal
// channel card, info card (phone/bio/usernames/business), add-contact, and
// 动态/礼物/群组 tabs. Store data is MIRRORED into @State fields — ArkUI's
// minimal-update re-renders only nodes that read changed state, so reading
// plain store fields from build() would never refresh.
// 路由表（router_map.json）的 buildFunction 指向这里。系统在跳转时动态加载
// 本模块并调用它，页面因此不再需要进 main_pages.json。
@Builder
export function ProfilePageBuilder(): void {
  ProfilePage();
}

const PROFILE_REFRESH_COALESCE_MS: number = 12;
const PROFILE_EFFECTS_AFTER_SHOWN_MS: number = 72;
const PROFILE_TRANSITION_ACTIONS: number[] = [0, 1, 2, 3, 4];
// 资料页 List 在可视区外多备的行数。
const PROFILE_LIST_CACHED_COUNT: number = 4;
// 礼物网格一行几格（与 storyCell 的三等分一致）。
const PROFILE_GIFT_COLS: number = 3;

@Preview
@Component
export struct ProfilePage {
  // 本页所在的 Navigation 栈，onReady 时拿到。返回按钮靠它出栈——本页已不是
  // router 页，this.getUIContext().getRouter().back() 弹不到自己。
  private navStack: NavPathStack | undefined = undefined;
  private readonly chatDestToken: number = allocChatDestToken();
  private inChatStack: boolean = false;
  private willShowSeen: boolean = false;

  // 路由参数。router 时代靠 this.getUIContext().getRouter().getParams() 现取，NavDestination 要在
  // onReady 里从 NavDestinationContext 拿，而 onReady 实测晚于 aboutToAppear
  // （平板 API 26，见 ChatPage 的同名注释），所以吃参数的那一段整体挪进了
  // applyRouteParams()。
  private navParams: Record<string, Object> | undefined = undefined;
  // applyRouteParams() 的一次性守卫：那段里建了 ProfileStore 并订阅了它，句柄
  // 存在 this.store / this.unsub 上，重入会把旧句柄覆盖掉，旧订阅就再也退不掉。
  private paramsApplied: boolean = false;
  // 材质档位（厚度/光感）改变时重绘。overlayMaterial 是 util，订阅不了
  // AppStorage，只能由调用方订阅，同 LANGUAGE_EPOCH 的做法。
  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;
  // 整体玻璃开关与档位（联系人页 / 群组简介页同一套）。
  @StorageProp(KEY_SURFACE_GLASS_ON) private surfaceGlassOn: boolean = SURFACE_GLASS_ON_DEFAULT;
  @StorageProp(SURFACE_GLASS_EPOCH) private surfaceGlassEpoch: number = 0;
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('screenWidthVp') screenW: number = 360;
  // 顶栏圆钮的系统材质要按深浅色换染色，不订阅它切主题后不会重绘。
  @StorageProp(KEY_APP_DARK) private appDark: boolean = false;
  // 设置里的「强制单栏」（宽屏也当手机用）。
  @StorageProp(KEY_FORCE_SINGLE_COLUMN) forceSingleColumn: boolean = false;
  @StorageProp('screenHeightVp') screenH: number = 780;
  // 系统断点（util/layoutBreakpoint）：分栏判据读它，不再按窗口宽高自己算。
  @StorageProp(KEY_WIDTH_BREAKPOINT) widthBp: number = WIDTH_BP_SM;
  @StorageProp(KEY_HEIGHT_BREAKPOINT) heightBp: number = HEIGHT_BP_LG;
  @StorageProp(KEY_WINDOW_PORTRAIT) windowPortrait: boolean = true;
  // APP 壁纸此刻生不生效。本页是压在主界面之上的 NavDestination，**下面那层壁纸
  // 透不过来**（HdsNavDestination 自带不透明底，Scroll 又铺了一层 page_bg），
  // 所以和 ChatPage 一样自己画一层——用户实报"点频道/群组/其他人详情看不到壁纸"。
  @StorageProp(KEY_APP_BG_ON) appWallpaperOn: boolean = false;
  @State profTab: number = 0;
  private pendingTabKey: string = '';
  @State name: string = '';
  @State initials: string = '?';
  @State avatarPath: string = '';
  // 头像点击放大（'' = 未打开）。
  @State viewerAvatarPath: string = '';
  @State avatarTapX: number = 0;
  @State avatarTapY: number = 0;
  @State avatarAnimPath: string = '';
  @State statusEmojiPath: string = '';
  @State statusEmojiFormat: string = '';
  @State statusEmojiUid: string = '';
  @State statusText: string = '';
  @State phone: string = '';
  @State usernames: string[] = [];
  @State isContact: boolean = false;
  // 对方是否已被我屏蔽，决定「⋯」菜单显示屏蔽还是解除屏蔽。
  @State isBlocked: boolean = false;
  // 带主小程序的机器人（#201 第 2 条）：操作行出「打开应用」，替掉用不上的电话/视频两格。
  @State hasMainApp: boolean = false;
  @State bio: string = '';
  @State bioEntities: TdObject[] = [];
  @State personalChatId: number = 0;
  @State bizOpen: boolean = false;
  @State bizHoursText: string = '';
  @State bizAddress: string = '';
  @State bizLat: number = 0;
  @State bizLng: number = 0;
  @State chTitle: string = '';
  @State chInitials: string = '?';
  @State chAvatarPath: string = '';
  @State chSubs: string = '';
  @State chPreview: string = '';
  @State @Watch('syncGroupsData') groups: CommonGroup[] = [];
  @State stories: StoryItem[] = [];
  @State @Watch('syncGiftsData') gifts: GiftItem[] = [];
  @State sharedTabKeys: string[] = [];
  @State sharedTabsState: string = 'loading';
  @State @Watch('syncSharedData') sharedItems: ProfileContentItem[] = [];
  // 共享媒体网格那张玻璃卡的内容宽，由 onAreaChange 量得；0 = 还没量到。
  @State private sharedRowW: number = 0;
  // 共同群组、礼物行、共享内容、共享媒体行各自的 LazyForEach 数据源。
  private groupsData: KeyedListDataSource<CommonGroup> = new KeyedListDataSource<CommonGroup>('profile-groups');
  private giftRowsData: KeyedListDataSource<GiftItem[]> = new KeyedListDataSource<GiftItem[]>('profile-gift-rows');
  private sharedData: KeyedListDataSource<ProfileContentItem> =
    new KeyedListDataSource<ProfileContentItem>('profile-shared');
  private sharedRowsData: KeyedListDataSource<ProfileContentItem[]> =
    new KeyedListDataSource<ProfileContentItem[]>('profile-shared-rows');
  @State sharedState: string = 'idle';
  @State sharedErrorText: string = '';
  @State sharedHasMore: boolean = false;
  @State sharedPaging: boolean = false;
  @State sharedPagingError: boolean = false;
  @State tabIndicatorX: number = 8;
  @State tabIndicatorW: number = 0;
  @State private tabsPinned: boolean = false;
  @State private listViewH: number = 0;
  @State private pinnedTabIndicatorX: number = 8;
  @State private pinnedTabIndicatorW: number = 0;
  @State private tabSlideX: number = 0;
  @State private tabSlideOpacity: number = 1;
  private profileHeadH: number = 0;
  private pinLockUntil: number = 0;
  private tabScrollRestoreTimer: number = -1;
  @State availGifts: AvailGift[] = [];
  @State showGiftPicker: boolean = false;
  @State private profileContentReady: boolean = false;
  // Delay the decorative avatar shadow until the destination transition ends.
  // Card tint is ready on the first frame and does not depend on this gate.
  @State private profileEffectsReady: boolean = false;
  private userId: number = 0;
  // 从哪个群点进来的（群成员列表传入，0 = 不是从群里来）。主小程序在这个群里打开。
  private fromChatId: number = 0;
  private privateChatId: number = 0;
  private pendingDraftText: string = '';
  private pendingStartParam: string = '';
  private pendingJumpTo: number = 0;
  private store: ProfileStore | null = null;
  private unsub: (() => void) | null = null;
  private profileShown: boolean = false;
  private profileRefreshPending: boolean = false;
  private profileRefreshTimer: number = -1;
  private profileEffectsTimer: number = -1;
  private sharedStore: ChatProfileStore | null = null;
  private sharedUnsub: (() => void) | null = null;
  private tabScroller: Scroller = new Scroller();
  private pinnedTabScroller: Scroller = new Scroller();
  // 下拉放大头像：整页 List 的滚动器（越界值驱动形变）、形变进度与展开态。
  private pageScroller: Scroller = new Scroller();
  @State avatarPull: number = 0;
  @State avatarExpanded: boolean = false;
  @State avatarAvailW: number = 0;
  private avatarSnapAt: number = 0;
  private tabXs: number[] = [];
  private tabWs: number[] = [];
  private tabViewW: number = 0;
  private pinnedTabXs: number[] = [];
  private pinnedTabWs: number[] = [];
  private pinnedTabViewW: number = 0;

  @Styles
  tabNormalStyle() {
    .opacity(1)
  }

  @Styles
  tabPressedStyle() {
    .opacity(0.62)
  }

  @Styles
  // 行的常态必须透明：刷成 CARD_BG 会把底下整块卡片的玻璃盖住，列表看起来
  // 就是一块实心板。按压态用半透明高光，压在玻璃上仍然看得见。
  sharedRowNormalStyle() {
    .backgroundColor(Color.Transparent)
  }

  @Styles
  sharedRowPressedStyle() {
    .backgroundColor($r('app.color.press_overlay'))
  }

  // 迁移前 aboutToAppear 的**全部**内容都吃路由参数（userId 一路渗透到建
  // ProfileStore），所以整段搬进了 applyRouteParams()，这里没有留下任何一行。
  // 保留空方法是为了让这条注释有地方待着：读代码的人会先来找 aboutToAppear。
  aboutToAppear(): void {
  }

  // 路由参数就绪后的初始化。就是迁移前 aboutToAppear 的全部内容，顺序一字未改，
  // 只是改由 onReady 触发——onReady 才是拿得到 pathInfo.param 的第一个时机。
  private applyRouteParams(): void {
    if (this.paramsApplied) {
      return;
    }
    this.paramsApplied = true;
    const params = this.navParams;
    this.userId = params !== undefined
      ? ((params['userId'] as number | undefined) ?? 0) : 0;
    this.pendingDraftText = params !== undefined
      ? ((params['draftText'] as string | undefined) ?? '') : '';
    this.pendingStartParam = params !== undefined
      ? ((params['startParam'] as string | undefined) ?? '') : '';
    this.fromChatId = params !== undefined
      ? ((params['fromChatId'] as number | undefined) ?? 0) : 0;
    this.pendingJumpTo = params !== undefined
      ? ((params['jumpTo'] as number | undefined) ?? 0) : 0;
    // 首次进来要落到哪个页签（issue #166 的「显示所有图片」），用一次即清。
    this.pendingTabKey = params !== undefined
      ? ((params['tab'] as string | undefined) ?? '') : '';
    const store = new ProfileStore(getTdClient(), this.userId);
    this.store = store;
    this.unsub = store.subscribe((): void => { this.onProfileStoreChanged(); });
    store.open();
  }

  private onProfileStoreChanged(): void {
    this.profileRefreshPending = true;
    this.scheduleProfileRefresh();
  }

  private scheduleProfileRefresh(): void {
    if (!this.profileShown || !this.profileRefreshPending || this.profileRefreshTimer !== -1) {
      return;
    }
    this.profileRefreshTimer = setTimeout((): void => {
      this.profileRefreshTimer = -1;
      if (!this.profileShown || !this.profileRefreshPending) {
        return;
      }
      this.profileRefreshPending = false;
      this.refresh();
      this.profileContentReady = true;
    }, PROFILE_REFRESH_COALESCE_MS);
  }

  private handleShown(): void {
    this.profileShown = true;
    this.scheduleProfileRefresh();
    if (!this.profileEffectsReady && this.profileEffectsTimer === -1) {
      this.profileEffectsTimer = setTimeout((): void => {
        this.profileEffectsTimer = -1;
        if (this.profileShown) {
          this.profileEffectsReady = true;
        }
      }, PROFILE_EFFECTS_AFTER_SHOWN_MS);
    }
  }

  private handleWillHide(): void {
    // Stop consuming store publications before the destination starts moving
    // underneath the next page. The newest snapshot is applied once on return.
    this.profileShown = false;
    if (this.profileRefreshTimer !== -1) {
      clearTimeout(this.profileRefreshTimer);
      this.profileRefreshTimer = -1;
    }
    if (this.profileEffectsTimer !== -1) {
      clearTimeout(this.profileEffectsTimer);
      this.profileEffectsTimer = -1;
    }
    if (this.tabScrollRestoreTimer !== -1) {
      clearTimeout(this.tabScrollRestoreTimer);
      this.tabScrollRestoreTimer = -1;
    }
  }

  // 返回上一层。**不能用 this.getUIContext().getRouter().back()**：本页是 HdsNavDestination，router 页栈里
  // 只剩 Index 一层，this.getUIContext().getRouter().back() 弹掉的是 Index——平板模拟器实测（Task 7 修复轮 1）
  // 的现象是「点返回箭头直接退到桌面」。要出的是 Navigation 栈。
  private moreMenuItems(): string[] {
    const self: number = getChatStore().selfUserId();
    return profileMenuItems({
      isSelf: self !== 0 && self === this.userId,
      isBlocked: this.isBlocked,
      isContact: this.isContact
    });
  }

  private openMoreMenu(): void {
    showProfileMoreMenu(this.moreMenuItems(),
      { userId: this.userId, name: this.name, ui: this.getUIContext() });
  }

  private goBack(): void {
    if (this.viewerAvatarPath !== '') { this.viewerAvatarPath = ''; return; }
    const stack = this.navStack;
    if (stack === undefined) {
      // navStack 由 onReady(ctx.pathStack) 填，而 onReady 必先于本页可见，所以
      // 这一支不该发生。这里**故意不回退到 this.getUIContext().getRouter().back()**：那正是会退出应用的
      // 那条路，把返回键做成"什么都不做 + 一条日志"远比把应用关掉好。
      logE('ProfilePage.goBack: navStack missing, back ignored');
      return;
    }
    // pop() 弹的就是本页这一层。栈空时它返回 undefined，但那意味着"本页正显示
    // 却不在栈里"，不可能发生，故不另做处理。
    stack.pop();
  }

  private qrScanner: TelegramQrScanner = new TelegramQrScanner();

  aboutToDisappear(): void {
    markChatDestHidden(this.chatDestToken, true);
    this.qrScanner.cancel();
    this.qrCtrl.close();
    if (this.profileRefreshTimer !== -1) {
      clearTimeout(this.profileRefreshTimer);
      this.profileRefreshTimer = -1;
    }
    if (this.profileEffectsTimer !== -1) {
      clearTimeout(this.profileEffectsTimer);
      this.profileEffectsTimer = -1;
    }
    if (this.tabScrollRestoreTimer !== -1) {
      clearTimeout(this.tabScrollRestoreTimer);
      this.tabScrollRestoreTimer = -1;
    }
    this.profileShown = false;
    if (this.unsub !== null) { this.unsub(); this.unsub = null; }
    if (this.store !== null) { this.store.close(); this.store = null; }
    if (this.sharedUnsub !== null) { this.sharedUnsub(); this.sharedUnsub = null; }
    if (this.sharedStore !== null) { this.sharedStore.close(); this.sharedStore = null; }
  }

  @State qrLink: string = '';
  private qrCtrl: CustomDialogController = new CustomDialogController({
    builder: QrDialog({ link: this.qrLink, title: this.name,
      onScan: (): void => { this.qrScanner.start(this.getUIContext().getHostContext() as common.UIAbilityContext); } }),
    customStyle: true,
    alignment: DialogAlignment.Center,
    autoCancel: true
  });

  private openQr(username: string): void {
    if (username === '') {
      return;
    }
    this.qrLink = publicLink(username);
    this.qrCtrl.open();
  }

  private visibleProfileTabs(): UserProfileTab[] {
    return USER_PROFILE_TABS.filter((tab: UserProfileTab): boolean => {
      if (tab.key === PROFILE_TAB_STORIES) {
        return this.stories.length > 0;
      }
      if (tab.key === PROFILE_TAB_RECEIVED_GIFTS) {
        return this.gifts.length > 0;
      }
      if (tab.key === PROFILE_TAB_GROUPS) {
        return this.groups.length > 0;
      }
      return this.sharedTabsState === 'ready' &&
        tab.key !== PROFILE_TAB_MEMBERS && tab.key !== PROFILE_TAB_GIFTS &&
        this.sharedTabKeys.indexOf(tab.key) >= 0;
    });
  }

  private currentProfileTabKey(): string {
    const tabs = this.visibleProfileTabs();
    return tabs.length > 0 && this.profTab < tabs.length ? tabs[this.profTab].key : '';
  }

  private isSharedProfileTab(key: string): boolean {
    return key !== '' && key !== PROFILE_TAB_STORIES &&
      key !== PROFILE_TAB_RECEIVED_GIFTS && key !== PROFILE_TAB_GROUPS;
  }

  private reconcileProfileTab(preferredKey: string): void {
    const tabs = this.visibleProfileTabs();
    if (tabs.length === 0) {
      this.profTab = 0;
      return;
    }
    const wantedKey: string = this.pendingTabKey !== '' ? this.pendingTabKey : preferredKey;
    const found = wantedKey !== ''
      ? tabs.findIndex((tab: UserProfileTab): boolean => tab.key === wantedKey) : -1;
    if (this.pendingTabKey !== '' && found >= 0) {
      this.pendingTabKey = '';
    }
    this.profTab = found >= 0 ? found : 0;
    const selectedKey = tabs[this.profTab].key;
    if (this.isSharedProfileTab(selectedKey) && this.sharedStore !== null &&
      this.sharedStore.contentTab !== selectedKey) {
      this.sharedStore.selectContentTab(selectedKey);
    }
    this.moveProfileTabIndicator(this.profTab);
  }

  private startSharedStore(chatId: number): void {
    if (chatId <= 0 || (chatId === this.privateChatId && this.sharedStore !== null)) {
      return;
    }
    if (this.sharedUnsub !== null) {
      this.sharedUnsub();
      this.sharedUnsub = null;
    }
    if (this.sharedStore !== null) {
      this.sharedStore.close();
    }
    this.privateChatId = chatId;
    const store = new ChatProfileStore(getTdClient(), chatId);
    this.sharedStore = store;
    this.sharedUnsub = store.subscribe((): void => { this.refreshSharedContent(); });
    store.open();
  }

  private refreshSharedContent(): void {
    const store = this.sharedStore;
    if (store === null) {
      return;
    }
    const beforeKey = this.currentProfileTabKey();
    this.sharedTabKeys = store.availableTabs;
    this.sharedTabsState = store.tabsState;
    this.sharedItems = store.contentItems;
    this.sharedState = store.contentState;
    this.sharedErrorText = store.contentErrorText;
    this.sharedHasMore = store.contentHasMore;
    this.sharedPaging = store.contentPaging;
    this.sharedPagingError = store.contentPagingError;
    this.reconcileProfileTab(beforeKey);
  }

  // Copy the store snapshot into @State so every card re-renders on updates.
  private refresh(): void {
    const s = this.store;
    if (s === null) {
      return;
    }
    const beforeKey = this.currentProfileTabKey();
    this.name = s.name;
    this.initials = s.initials;
    this.avatarPath = s.avatarPath;
    this.avatarAnimPath = s.avatarAnimPath;
    this.statusEmojiPath = s.statusEmojiPath;
    this.statusEmojiFormat = s.statusEmojiFormat;
    this.statusEmojiUid = s.statusEmojiUid;
    this.statusText = s.statusText;
    this.phone = s.phone;
    this.usernames = s.usernames;
    this.isContact = s.isContact;
    this.isBlocked = s.isBlocked;
    this.hasMainApp = s.hasMainApp;
    this.bio = s.bio;
    this.bioEntities = s.bioEntities;
    this.personalChatId = s.personalChatId;
    this.bizOpen = s.bizOpen;
    this.bizHoursText = s.bizHoursText;
    this.bizAddress = s.bizAddress;
    this.bizLat = s.bizLat;
    this.bizLng = s.bizLng;
    this.chTitle = s.chTitle;
    this.chInitials = s.chInitials;
    this.chAvatarPath = s.chAvatarPath;
    this.chSubs = s.chSubs;
    this.chPreview = s.chPreview;
    this.groups = s.groups;
    this.stories = s.stories;
    this.gifts = s.gifts;
    this.availGifts = s.availableGifts;
    if (s.privateChatId > 0) {
      this.startSharedStore(s.privateChatId);
    }
    this.reconcileProfileTab(beforeKey);
  }

  private sendGift(g: AvailGift): void {
    if (this.store === null) {
      return;
    }
    this.store.sendGift(g.id, (error: string) => {
      if (error === '') {
        this.showGiftPicker = false;
        showToast($r('app.string.pp_gift_sent'));
      } else if (error.indexOf('BALANCE') >= 0) {
        showToast($r('app.string.pp_not_enough_stars'));
      } else {
        showToast(str('pp_send_failed_msg', error));
      }
    });
  }

  private openChat(chatId: number): void {
    const params: Record<string, Object> = { 'chatId': chatId };
    if (this.pendingDraftText !== '') {
      params['draftText'] = this.pendingDraftText;
    }
    if (this.pendingJumpTo > 0) {
      params['jumpTo'] = this.pendingJumpTo;
    }
    navigateToChat(params, 'content').catch(logChatNavFailure);
  }

  private startCall(isVideo: boolean): void {
    if (this.userId <= 0) {
      return;
    }
    getCallSession().startCall(this.userId, isVideo);
    this.getUIContext().getRouter().pushUrl({ url: 'pages/call/CallPage' }).catch((error: Error): void => {
      logE(`ProfilePage.startCall navigation failed: ${error.message}`);
    });
  }

  // 打开机器人的主小程序（#201 第 2 条）。从群里进来就在那个群里开，否则在私聊里开；
  // 私聊可能还没建过，先 createPrivateChat（force=false，不凭空造会话列表条目）。
  // 打开方式与 t.me 小程序链接一致（util/openTelegramLink.openMiniAppLink）。
  private openMainApp(): void {
    const botId: number = this.userId;
    let ensureChat: Promise<number>;
    if (this.fromChatId !== 0) {
      ensureChat = Promise.resolve(mainAppChatId(this.fromChatId, botId));
    } else {
      const req: TdRequest = { '@type': 'createPrivateChat' };
      req['user_id'] = botId;
      req['force'] = false;
      ensureChat = getTdClient().send(req)
        .then((chat: TdObject): number => (chat['id'] as number | undefined) ?? mainAppChatId(0, botId));
    }
    ensureChat.then((chatId: number): void => {
        openMiniAppPage({ kind: 'main', chatId, botUserId: botId, title: this.name });
      }).catch((e: TdError): void => {
        logE(`ProfilePage.openMainApp failed: ${e.code} ${e.message}`);
        showToast(str('tglink_cannot_open_miniapp'), 1700);
      });
  }

  private sendMessage(): void {
    // Ensure the private chat exists before navigating into it.
    const req: TdRequest = { '@type': 'createPrivateChat' };
    req['user_id'] = this.userId;
    req['force'] = false;
    getTdClient().send(req).then((chat: TdObject) => {
      const id = chat['id'] as number | undefined;
      if (id !== undefined) {
        this.openChat(id);
        if (this.pendingStartParam !== '') {
          const start: TdRequest = { '@type': 'sendBotStartMessage' };
          start['bot_user_id'] = this.userId;
          start['chat_id'] = id;
          start['parameter'] = this.pendingStartParam;
          this.pendingStartParam = '';
          getTdClient().send(start).catch((e: TdError): void => {
            logE(`ProfilePage.sendBotStartMessage failed: ${e.message}`);
            showToast($r('app.string.pp_start_failed'), 1500);
          });
        }
      }
    }).catch((e: TdError) => {
      logE(`ProfilePage.createPrivateChat failed: ${e.message}`);
    });
  }

  private addContact(): void {
    this.sendAddContact().then(() => {
      this.isContact = true;
      showToast($r('app.string.pp_added_contact'), 1500);
    }).catch((e: TdError) => {
      // min user：本地没有对方的 access hash（只在群消息里见过对方时的常态），
      // addContact 按 id 直发会报 400 User not found。电话可见时按 TDLib 推荐
      // 路径先 searchUserByPhoneNumber 取回完整用户，再重试一次。
      if (e.code === 400 && this.phone !== '') {
        getTdClient().send(searchUserByPhoneNumberRequest(this.phone))
          .then(() => this.sendAddContact())
          .then(() => {
            this.isContact = true;
            showToast($r('app.string.pp_added_contact'), 1500);
          })
          .catch((retryError: TdError) => {
            logE(`ProfilePage.addContact retry failed(code=${retryError.code}): ` +
              `${retryError.message} userId=${this.userId}`);
            this.importContactFallback();
          });
        return;
      }
      // 手机号和姓名是对方的个人信息，不进日志——userId 已经足够把这条
      // 失败对上号了。
      logE(`ProfilePage.addContact failed(code=${e.code}): ${e.message} ` +
        `userId=${this.userId} hasPhone=${this.phone !== ''}`);
      showToast(e.code === 400 ? $r('app.string.pp_add_incomplete') : $r('app.string.pp_add_failed'), 1700);
    });
  }

  // 最后一层回退：按手机号导入通讯录（官方客户端处理分享名片同款路径）。
  // 服务器能解析该号码时对方直接成为联系人；解析不到（对方隐私限制）则
  // user_ids 返回 0 —— 平台层面无法添加，只能如实提示。
  private importContactFallback(): void {
    const req: TdRequest = importContactsRequest(this.phone, this.contactFirstName(), '');
    getTdClient().send(req).then((res: TdObject) => {
      const userIds: number[] = (res['user_ids'] as number[] | undefined) ?? [];
      if (userIds.length > 0 && userIds[0] > 0) {
        this.isContact = true;
        showToast($r('app.string.pp_added_contact'), 1500);
        return;
      }
      showToast($r('app.string.pp_privacy_blocks_add'), 2000);
    }).catch((e: TdError) => {
      logE(`ProfilePage.importContacts failed(code=${e.code}): ${e.message}`);
      showToast($r('app.string.pp_add_failed'), 1700);
    });
  }

  private sendAddContact(): Promise<TdObject> {
    return getTdClient().send(addContactRequest(this.userId, this.phone, this.contactFirstName(), ''));
  }

  // importedContact 的 first_name 必须是**非空字符串**（TDLib 会校验），所以资料页
  // 没有名字时退到一个可读的占位。原来这里写的是 $r(...)——那是个 Resource 对象，
  // 序列化进 JSON 只会变成空对象，等于既没名字也没提示。
  private contactFirstName(): string {
    return this.name !== '' ? this.name : str('tab_contacts');
  }

  private toggleMute(): void {
    setMute(this.userId, MUTE_LONG);
  }

  // 位置 tap → system map app via geo: URI (coordinates when TDLib provides
  // them, otherwise an address query).
  private openMap(): void {
    const hasCoords = this.bizLat !== 0 || this.bizLng !== 0;
    const q = encodeURIComponent(this.bizAddress);
    const uri = hasCoords ? `geo:${this.bizLat},${this.bizLng}?q=${q}` : `geo:0,0?q=${q}`;
    openUrl(this.getUIContext().getHostContext() as common.UIAbilityContext, uri);
  }

  private moveProfileTabIndicator(index: number): void {
    const tabs = this.visibleProfileTabs();
    if (index < 0 || index >= tabs.length) {
      return;
    }
    const width = this.tabWs[index] ?? 0;
    if (width <= 0) {
      return;
    }
    this.tabIndicatorX = this.tabXs[index] ?? 8;
    this.tabIndicatorW = width;
  }

  private ensureProfileTabVisible(index: number): void {
    const x = this.tabXs[index] ?? 0;
    const width = this.tabWs[index] ?? 0;
    if (width <= 0 || this.tabViewW <= 0) {
      return;
    }
    const cur = this.tabScroller.currentOffset();
    if (cur === undefined) {
      return;
    }
    const offset = cur.xOffset;
    let target = -1;
    if (x < offset + 8) {
      target = Math.max(0, x - 8);
    } else if (x + width > offset + this.tabViewW - 8) {
      target = x + width - this.tabViewW + 8;
    }
    if (target >= 0) {
      this.tabScroller.scrollTo({
        xOffset: target,
        yOffset: 0,
        animation: { duration: 200, curve: Curve.EaseOut }
      });
    }
  }

  private movePinnedProfileTabIndicator(index: number): void {
    const width = this.pinnedTabWs[index] ?? 0;
    if (width <= 0) {
      return;
    }
    this.pinnedTabIndicatorX = this.pinnedTabXs[index] ?? 8;
    this.pinnedTabIndicatorW = width;
  }

  private ensurePinnedProfileTabVisible(index: number): void {
    if (!this.tabsPinned) {
      return;
    }
    const x = this.pinnedTabXs[index] ?? 0;
    const width = this.pinnedTabWs[index] ?? 0;
    if (width <= 0 || this.pinnedTabViewW <= 0) {
      return;
    }
    const cur = this.pinnedTabScroller.currentOffset();
    if (cur === undefined) {
      return;
    }
    const offset = cur.xOffset;
    let target = -1;
    if (x < offset + 8) {
      target = Math.max(0, x - 8);
    } else if (x + width > offset + this.pinnedTabViewW - 8) {
      target = x + width - this.pinnedTabViewW + 8;
    }
    if (target >= 0) {
      this.pinnedTabScroller.scrollTo({
        xOffset: target,
        yOffset: 0,
        animation: { duration: 200, curve: Curve.EaseOut }
      });
    }
  }

  private pinThresholdY(): number {
    return Math.max(0, this.profileHeadH + GLASS_GAP - (this.topSafe + 58));
  }

  private pinnedClipTopY(): number {
    return this.topSafe + 58 + PROFILE_TAB_BAR_HEIGHT;
  }

  private pinnedTailSpacerH(): number {
    if (!this.tabsPinned || this.listViewH <= 0) {
      return 0;
    }
    const key: string = this.currentProfileTabKey();
    let estBodyH: number = 168;
    if (key === PROFILE_TAB_STORIES) {
      const sCols: number = this.storyCols();
      estBodyH = this.stories.length > 0 ? Math.ceil(this.stories.length / sCols) * (this.storyCell() * 1.33 + 4) : 100;
    } else if (key === PROFILE_TAB_RECEIVED_GIFTS) {
      const rowH: number = mediaRowHeight(this.sharedRowW > 0 ? this.sharedRowW : mediaFallbackContentWidth(this.screenW));
      estBodyH = this.gifts.length > 0 ? Math.ceil(this.gifts.length / 3) * rowH : 100;
    } else if (key === PROFILE_TAB_GROUPS) {
      estBodyH = this.groups.length > 0 ? this.groups.length * 58 : 100;
    } else if (this.sharedState === 'ready' && this.sharedItems.length > 0) {
      const cols: number = this.sharedMediaCols();
      const rowH: number = mediaRowHeight(
        this.sharedRowW > 0 ? this.sharedRowW : mediaFallbackContentWidth(this.screenW), cols);
      estBodyH = (key === PROFILE_TAB_MEDIA || key === PROFILE_TAB_GIFS)
        ? Math.ceil(this.sharedItems.length / cols) * rowH
        : this.sharedItems.length * 68;
    }
    const needed: number = this.listViewH - (this.topSafe + 8) - PROFILE_TAB_BAR_HEIGHT;
    return Math.max(0, Math.ceil(needed - estBodyH));
  }

  private restoreScrollAfterTabSwitch(targetY: number): void {
    if (this.tabScrollRestoreTimer !== -1) {
      clearTimeout(this.tabScrollRestoreTimer);
    }
    this.tabScrollRestoreTimer = setTimeout((): void => {
      this.tabScrollRestoreTimer = -1;
      this.pageScroller.scrollTo({ xOffset: 0, yOffset: targetY, animation: false });
    }, 16);
  }

  private updateTabsPinned(y: number): void {
    const threshold: number = this.pinThresholdY();
    const shouldPin: boolean = this.profileHeadH > 0 &&
      this.profileContentReady && this.visibleProfileTabs().length > 0 &&
      y >= threshold;
    if (!shouldPin && Date.now() < this.pinLockUntil) {
      return;
    }
    if (this.tabsPinned !== shouldPin) {
      this.tabsPinned = shouldPin;
      if (!shouldPin) {
        this.pinnedTabViewW = 0;
      }
    }
  }

  private selectProfileTab(index: number): void {
    const tabs = this.visibleProfileTabs();
    if (index < 0 || index >= tabs.length || index === this.profTab) {
      this.resetProfileTabSlide();
      return;
    }
    const prevY: number = this.pageScroller.currentOffset()?.yOffset ?? 0;
    const wasPinned: boolean = this.tabsPinned;
    if (wasPinned) {
      this.pinLockUntil = Date.now() + 260;
    }
    const dir: number = index > this.profTab ? 1 : -1;
    const key = tabs[index].key;
    // 切换内容不参与布局补间，仅对指示器和列表内容做纯 GPU translate/opacity 滑入过渡。
    this.profTab = index;
    this.tabSlideX = dir * 28;
    this.tabSlideOpacity = 0.35;
    this.getUIContext().animateTo({ duration: 210, curve: Curve.EaseOut }, (): void => {
      this.tabSlideX = 0;
      this.tabSlideOpacity = 1;
      this.moveProfileTabIndicator(index);
      this.movePinnedProfileTabIndicator(index);
    });
    this.ensureProfileTabVisible(index);
    this.ensurePinnedProfileTabVisible(index);
    if (this.isSharedProfileTab(key) && this.sharedStore !== null) {
      this.sharedStore.selectContentTab(key);
    }
    const targetY: number = wasPinned ? this.pinThresholdY() : prevY;
    if (targetY > 0) {
      this.restoreScrollAfterTabSwitch(targetY);
    }
  }

  private handleProfileTabPanUpdate(offsetX: number): void {
    const tabs = this.visibleProfileTabs();
    if (tabs.length <= 1) {
      return;
    }
    const atEdge: boolean = (offsetX > 0 && this.profTab <= 0) ||
      (offsetX < 0 && this.profTab >= tabs.length - 1);
    const clamped: number = Math.max(-44, Math.min(44, offsetX * (atEdge ? 0.12 : 0.28)));
    if (Math.abs(clamped - this.tabSlideX) > 0.5) {
      this.tabSlideX = clamped;
    }
  }

  private resetProfileTabSlide(): void {
    if (this.tabSlideX === 0 && this.tabSlideOpacity === 1) {
      return;
    }
    this.getUIContext().animateTo({
      duration: 180,
      curve: curves.springMotion(0.32, 0.92)
    }, (): void => {
      this.tabSlideX = 0;
      this.tabSlideOpacity = 1;
    });
  }

  private handleProfileTabPan(offsetX: number): void {
    const tabs = this.visibleProfileTabs();
    if (Math.abs(offsetX) < 42) {
      this.resetProfileTabSlide();
      return;
    }
    const next: number = offsetX < 0 ? this.profTab + 1 : this.profTab - 1;
    if (next < 0 || next >= tabs.length) {
      this.resetProfileTabSlide();
      return;
    }
    this.selectProfileTab(next);
  }

  private openSharedMessage(messageId: number): void {
    if (this.privateChatId > 0 && messageId > 0) {
      // 曾经是 this.getUIContext().getRouter().pushUrl('pages/chat/ChatPage')——ChatPage 迁成
      // HdsNavDestination 后已从 main_pages.json 摘掉，直连 router 会跳不动。
      // 走 navigateToChat 这个唯一漏斗，由它决定推栈还是回退整页路由。
      const params: Record<string, Object> = {
        'chatId': this.privateChatId, 'jumpTo': messageId
      };
      navigateToChat(params, 'content').catch(logChatNavFailure);
    }
  }

  private syncGroupsData(): void {
    this.groupsData.update(this.groups,
      this.groups.map((g: CommonGroup): string => `${g.id}`),
      this.groups.map((g: CommonGroup): string => `${g.id}_${g.title}_${g.avatarPath}`));
  }

  // 网格行以位置为身份：追加只会让最后一个不满的行变内容、后面加新行（CHANGE + ADD）。
  private giftRowKey(row: GiftItem[], index: number): string {
    return `gifts_${index}_` + row.map((g: GiftItem): string => `${g.id}_${g.stickerPath}`).join('|');
  }

  private syncGiftsData(): void {
    const rows: GiftItem[][] = chunkRows(this.gifts, PROFILE_GIFT_COLS);
    this.giftRowsData.update(rows,
      rows.map((_row: GiftItem[], index: number): string => `gifts_${index}`),
      rows.map((row: GiftItem[], index: number): string => this.giftRowKey(row, index)));
  }

  private sharedRowKey(row: ProfileContentItem[], index: number): string {
    return `row_${index}_` + row.map((it: ProfileContentItem): string =>
      `${it.messageId}_${it.thumbPath}_${it.duration}`).join('|');
  }

  private syncSharedData(): void {
    const items: ProfileContentItem[] = this.sharedItems;
    this.sharedData.update(items,
      items.map((it: ProfileContentItem): string => `${it.messageId}`),
      items.map((it: ProfileContentItem): string => profileContentKey(it)));
    const rows: ProfileContentItem[][] = chunkRows(items, this.sharedMediaCols());
    this.sharedRowsData.update(rows,
      rows.map((_row: ProfileContentItem[], index: number): string => `row_${index}`),
      rows.map((row: ProfileContentItem[], index: number): string => this.sharedRowKey(row, index)));
  }

  private sharedMediaCols(): number {
    const w: number = this.sharedRowW > 0 ? this.sharedRowW : mediaFallbackContentWidth(this.screenW);
    return adaptiveMediaGridColumns(w);
  }

  // 共享媒体网格的行宽（= 玻璃卡内容宽），格子边长按它算。没真的变就不写回状态。
  private noteSharedRowWidth(width: number): void {
    if (width > 0 && Math.abs(width - this.sharedRowW) > 0.5) {
      const prevCols: number = this.sharedMediaCols();
      this.sharedRowW = width;
      if (this.sharedMediaCols() !== prevCols && this.sharedItems.length > 0) {
        this.syncSharedData();
      }
    }
  }

  private storyCols(): number {
    const innerW: number = this.sharedRowW > 0
      ? this.sharedRowW
      : Math.max(120, this.screenW - this.pageMargin() * 2 - 2);
    return adaptiveMediaGridColumns(innerW);
  }

  private storyCell(): number {
    const innerW: number = this.sharedRowW > 0
      ? this.sharedRowW
      : Math.max(120, this.screenW - this.pageMargin() * 2 - 2);
    const cols: number = adaptiveMediaGridColumns(innerW);
    return Math.floor((innerW - 18 - (cols - 1) * 4 - 2) / cols);
  }

  private formatDuration(totalSeconds: number): string {
    const m = Math.floor(totalSeconds / 60);
    const s = totalSeconds % 60;
    return `${m}:${`${s}`.padStart(2, '0')}`;
  }

  // 与群组资料页和气泡保持一致：整体材质只改变填色透明度，不附加采样层。
  private glassOn(): boolean {
    return this.surfaceGlassOn && this.surfaceGlassEpoch >= 0;
  }

  private profileGlassFill(): ResourceColor {
    return this.glassOn() ? surfaceGlassFill($r('app.color.surface')) : $r('app.color.surface');
  }

  private profileAvatarShadowRadius(): number {
    return !this.glassOn() && this.profileEffectsReady ? GLASS_SHADOW_RADIUS : 0;
  }

  private profileAvatarShadowY(): number {
    return !this.glassOn() && this.profileEffectsReady ? GLASS_SHADOW_Y : 0;
  }

  @Styles
  glassCard() {
    .backgroundColor(this.profileGlassFill())
    .borderRadius(GLASS_RADIUS_CARD)
    .border({ width: 0.7, color: $r('app.color.home_row_divider') })
  }

  @Builder
  infoRow(value: string, label: string, valueColor: ResourceColor) {
    Column({ space: 2 }) {
      Text(value).fontSize(15).fontColor(valueColor).copyOption(CopyOptions.LocalDevice);
      Text(label).fontSize(12.5).fontColor($r('app.color.home_preview_text'));
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding({ top: 10, bottom: 10 });
  }

  // ── 下拉放大头像（与「我的资料」共用 util/avatarMorph 的几何）──────────
  // 与那一页唯一的差别是页面容器：这里是整页 List，头像上方还有一行 44vp 的
  // 返回/更多占位，所以抵消量里多算「那一行 + 间距」，不含 EDGE_OVERLAY_VP。
  private canMorphAvatar(): boolean {
    return canExpandAvatar(this.avatarPath, this.avatarAnimPath);
  }

  private effectiveAvatarPull(): number {
    return this.canMorphAvatar() ? this.avatarPull : 0;
  }

  private isAvatarExpanded(): boolean {
    return this.avatarExpanded && this.canMorphAvatar();
  }

  private avatarRatio(): number {
    return avatarRatioOf(this.effectiveAvatarPull(), this.isAvatarExpanded());
  }

  private avatarMaxWidth(): number {
    return this.avatarAvailW > 0 ? this.avatarAvailW : this.screenW;
  }

  private avatarCardInset(): number {
    return avatarUsesCardLayout(this.widthBp, this.heightBp, this.forceSingleColumn)
      ? this.pageMargin() : 0;
  }

  private avatarTargetWidth(): number {
    return Math.max(AVATAR_PROFILE_BASE, this.avatarMaxWidth() - this.avatarCardInset() * 2);
  }

  private avatarPhotoW(): number {
    return avatarWidthOf(this.effectiveAvatarPull(), this.isAvatarExpanded(),
      this.avatarTargetWidth(), AVATAR_PROFILE_BASE);
  }

  private avatarPhotoH(): number {
    return avatarHeightOf(this.effectiveAvatarPull(), this.isAvatarExpanded(), AVATAR_PROFILE_BASE);
  }

  private avatarPhotoRadius(): number {
    return avatarRadiusOf(this.effectiveAvatarPull(), this.isAvatarExpanded(),
      this.avatarCardInset() > 0 ? AVATAR_CARD_RADIUS : 0, AVATAR_PROFILE_BASE);
  }

  private avatarRing(): number {
    return avatarRingOf(this.effectiveAvatarPull(), this.isAvatarExpanded(), AVATAR_PROFILE_RING,
      this.avatarTargetWidth() - this.avatarPhotoW());
  }

  private avatarBoxW(): number {
    return this.avatarPhotoW() + this.avatarRing() * 2;
  }

  private avatarBoxH(): number {
    return this.avatarPhotoH() + this.avatarRing() * 2;
  }

  private avatarBoxRadius(): number {
    return this.avatarPhotoRadius() + this.avatarRing();
  }

  private avatarTopPad(): number {
    return Math.max(0, this.topSafe + 8 - AVATAR_TOP_LIFT);
  }

  private avatarTopInset(): number {
    const align: number = this.avatarCardInset() > 0 ? this.topSafe : 0;
    return this.avatarTopPad() + AVATAR_HEAD_ROW + AVATAR_HEAD_GAP - align;
  }

  private avatarOffsetY(): number {
    return avatarOffsetYOf(this.effectiveAvatarPull(), this.isAvatarExpanded(), this.avatarTopInset());
  }

  private avatarTextTop(): number {
    if (this.isAvatarExpanded()) {
      return this.avatarBoxH() - AVATAR_TEXT_H - AVATAR_TEXT_BOTTOM;
    }
    return this.avatarBoxH() + 8;
  }

  private avatarBlockH(): number {
    const text: number = this.isAvatarExpanded() ? 0 : 8 + AVATAR_TEXT_H;
    return Math.max(0, this.avatarBoxH() + this.avatarOffsetY() + text);
  }

  private avatarDecodeW(): number {
    return avatarDecodeWidthOf(this.effectiveAvatarPull(), this.isAvatarExpanded(),
      this.avatarTargetWidth(), AVATAR_PROFILE_BASE);
  }

  private avatarDecodeH(): number {
    return avatarDecodeHeightOf(this.effectiveAvatarPull(), this.isAvatarExpanded(), AVATAR_PROFILE_BASE);
  }

  private handlePageScroll(): void {
    const y = this.pageScroller.currentOffset()?.yOffset;
    if (y === undefined) { return; }
    this.updateTabsPinned(y);
    if (!this.canMorphAvatar()) {
      if (this.avatarPull !== 0) { this.avatarPull = 0; }
      if (this.avatarExpanded) { this.avatarExpanded = false; }
      return;
    }
    if (y < 0) {
      const pull: number = Math.abs(y);
      if (this.avatarPull !== pull) {
        this.avatarPull = pull;
      }
      if (!this.avatarExpanded && pull > AVATAR_EXPAND_AT) {
        this.getUIContext().animateTo({
          duration: AVATAR_SNAP_MS,
          curve: curves.springMotion(0.36, 0.90)
        }, (): void => {
          this.avatarExpanded = true;
          this.avatarSnapAt = Date.now();
        });
      }
      return;
    }
    if (this.avatarPull !== 0) {
      this.avatarPull = 0;
    }
    if (this.avatarExpanded && y > AVATAR_COLLAPSE_AT &&
      Date.now() - this.avatarSnapAt > AVATAR_SNAP_MS + 120) {
      this.getUIContext().animateTo({
        duration: AVATAR_SNAP_MS + 60,
        curve: curves.springMotion(0.40, 0.78)
      }, (): void => {
        this.avatarExpanded = false;
      });
    }
  }

  @Builder
  header() {
    Column({ space: AVATAR_HEAD_GAP }) {
      // 返回/更多按钮画在 build() 的 Stack 浮层里，这里只留同高占位。
      Row().width('100%').height(AVATAR_HEAD_ROW).padding({ left: this.pageMargin(), right: this.pageMargin() });
      // 最外只挂尺寸与上移 —— **绝对不能加 .animation()**，否则下拉会变成橡皮筋。
      Stack({ alignContent: Alignment.Top }) {
        Stack({ alignContent: Alignment.Center }) {
          Stack({ alignContent: Alignment.Center }) {
            AvatarView({
              avatarPath: this.avatarPath, initials: this.initials,
              colorSeed: this.userId, avatarSize: 116,
              animPath: this.avatarAnimPath,
              animationPaused: this.viewerAvatarPath !== '',
              // 绘制尺寸逐帧跟手；解码尺寸只在收起/展开两个稳定态切换。
              boxWidth: this.avatarPhotoW(),
              boxHeight: this.avatarPhotoH(),
              boxRadius: this.avatarPhotoRadius(),
              decodeWidth: this.avatarDecodeW(),
              decodeHeight: this.avatarDecodeH()
            });
            ProfileHeroScrim({ visible: this.isAvatarExpanded() });
          }
          .width(this.avatarPhotoW())
          .height(this.avatarPhotoH())
          .borderRadius(this.avatarPhotoRadius())
          .clip(true);
        }
        .width('100%')
        .height('100%')
        .padding(this.avatarRing())
        .backgroundColor(this.profileGlassFill())
        // 展开态环宽与圆角都收成 0 了，只剩这圈 0.7vp 描边压在照片四边——
        // 屏幕顶部与左右那条白线就是它。跟着环一起淡掉，别裁照片。
        .border({ width: 0.7 * (1 - this.avatarRatio()), color: $r('app.color.home_row_divider') })
        .borderRadius(this.avatarBoxRadius())
        .shadow({
          radius: this.profileAvatarShadowRadius() * (1 - this.avatarRatio()),
          color: this.glassOn() ? Color.Transparent : GLASS_SHADOW_COLOR,
          offsetX: 0,
          offsetY: this.profileAvatarShadowY() * (1 - this.avatarRatio())
        })
        // 没有头像文件时（仅首字母占位）点击无意义，不给反馈。
        // 记下点击处的屏幕坐标，查看器据此决定放大/缩回的中心点。
        .onClick((event: ClickEvent): void => {
          if (this.avatarPath !== '') {
            this.avatarTapX = event.windowX;
            this.avatarTapY = event.windowY;
            this.viewerAvatarPath = this.avatarPath;
          }
        })
        .width(this.avatarBoxW())
        .height(this.avatarBoxH())
        .offset({ x: 0, y: this.avatarOffsetY() });
        // 名字 / 状态：展开态变白、压在照片左下（ArkGram 就是这么排的）。
        Column({ space: 6 }) {
          Row({ space: 5 }) {
            Text(this.name)
              .fontSize(24).fontWeight(FontWeight.Bold)
              .fontColor(this.isAvatarExpanded() ? Color.White : COLOR_TEXT_PRIMARY)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .flexShrink(1);
            if (emojiStatusVisible(this.statusEmojiPath, this.statusEmojiUid)) {
              this.statusEmoji();
            }
          }
          .alignItems(VerticalAlign.Center)
          .constraintSize({ maxWidth: '86%' });
          if (isOnlineStatusText(this.statusText)) {
            Row({ space: 6 }) {
              Circle({ width: 7, height: 7 })
                .fill(this.isAvatarExpanded() ? '#6AEFB3' : '#25A473');
              Text(this.statusText)
                .fontSize(13.5)
                .fontColor(this.isAvatarExpanded() ? '#F2FFFFFF' : $r('app.color.home_online_text'));
            }
            .alignItems(VerticalAlign.Center);
          } else if (this.statusText !== '') {
            Text(this.statusText)
              .fontSize(13.5)
              .fontColor(this.isAvatarExpanded() ? '#E6FFFFFF' : $r('app.color.home_preview_text'));
          }
        }
        .width('100%')
        .height(AVATAR_TEXT_H)
        .alignItems(this.isAvatarExpanded() ? HorizontalAlign.Start : HorizontalAlign.Center)
        .padding({
          left: this.isAvatarExpanded() ? AVATAR_TEXT_INSET + this.avatarCardInset() : 0,
          right: this.isAvatarExpanded() ? AVATAR_TEXT_INSET + this.avatarCardInset() : 0
        })
        .margin({ top: this.avatarTextTop() })
        .offset({ x: 0, y: this.avatarOffsetY() })
        .zIndex(1)
        .hitTestBehavior(HitTestMode.Transparent);
      }
      .width('100%')
      .height(this.avatarBlockH())
      .zIndex(1);
    }
    .width('100%')
    .padding({ top: this.avatarTopPad() });
  }

  @Builder
  actionsRow() {
    Row({ space: 8 }) {
      ProfileActionTile({
        icon: 'sys.symbol.message',
        label: str('cps_messages'),
        fillColor: this.profileGlassFill(),
        iconColor: COLOR_TEXT_PRIMARY,
        labelColor: COLOR_TEXT_PRIMARY,
        accentColor: COLOR_PRIMARY,
        onTap: (): void => { this.sendMessage(); }
      })
        .layoutWeight(1);
      if (this.hasMainApp) {
        // 机器人打不了电话，电话/视频两格换成「打开应用」，按钮数不变。
        ProfileActionTile({
          label: str('pp_open_app'),
          fillColor: this.profileGlassFill(),
          iconColor: COLOR_TEXT_PRIMARY,
          labelColor: COLOR_TEXT_PRIMARY,
          accentColor: COLOR_PRIMARY,
          showMiniAppGlyph: true,
          onTap: (): void => { this.openMainApp(); }
        })
          .layoutWeight(1);
      }
      ProfileActionTile({
        icon: 'sys.symbol.bell',
        label: str('cp_mute'),
        fillColor: this.profileGlassFill(),
        iconColor: COLOR_TEXT_PRIMARY,
        labelColor: COLOR_TEXT_PRIMARY,
        accentColor: COLOR_PRIMARY,
        onTap: (): void => { this.toggleMute(); }
      })
        .layoutWeight(1);
      if (!this.hasMainApp) {
        ProfileActionTile({
          icon: 'sys.symbol.phone',
          label: str('pp_call'),
          fillColor: this.profileGlassFill(),
          iconColor: COLOR_TEXT_PRIMARY,
          labelColor: COLOR_TEXT_PRIMARY,
          accentColor: COLOR_PRIMARY,
          onTap: (): void => { this.startCall(false); }
        })
          .layoutWeight(1);
        ProfileActionTile({
          icon: 'sys.symbol.video',
          label: str('storage_video'),
          fillColor: this.profileGlassFill(),
          iconColor: COLOR_TEXT_PRIMARY,
          labelColor: COLOR_TEXT_PRIMARY,
          accentColor: COLOR_PRIMARY,
          onTap: (): void => { this.startCall(true); }
        })
          .layoutWeight(1);
      }
      ProfileActionTile({
        icon: 'sys.symbol.gift',
        label: str('cpp_gifts'),
        fillColor: this.profileGlassFill(),
        iconColor: COLOR_TEXT_PRIMARY,
        labelColor: COLOR_TEXT_PRIMARY,
        accentColor: COLOR_PRIMARY,
        onTap: (): void => {
          if (this.store !== null) {
            this.store.loadAvailableGifts();
          }
          this.showGiftPicker = true;
        }
      })
        .layoutWeight(1);
    }
    .width('100%').padding({ left: this.pageMargin(), right: this.pageMargin(), top: 14 });
  }

  @Builder
  channelCard() {
    // Outer wrapper carries the margins — width('100%') and horizontal margin
    // on the same node conflict in ArkUI (the margin is swallowed).
    Column() {
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Text($r('app.string.gn_channel')).fontSize(14).fontColor(COLOR_PRIMARY).fontWeight(FontWeight.Bold);
          Text(this.chSubs).fontSize(13).fontColor(COLOR_PRIMARY);
          Blank().layoutWeight(1);
        }.width('100%');
        Row({ space: 10 }) {
          AvatarView({
            avatarPath: this.chAvatarPath, initials: this.chInitials,
            colorSeed: this.personalChatId, avatarSize: 46
          });
          Column({ space: 2 }) {
            Text(this.chTitle).fontSize(15).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
            Text(this.chPreview).fontSize(13).fontColor($r('app.color.home_preview_text'))
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis });
          }.alignItems(HorizontalAlign.Start).layoutWeight(1);
        }.width('100%');
      }
      .width('100%').padding(16)
      .glassCard()
      .alignItems(HorizontalAlign.Start)
      .onClick(() => { this.openChat(this.personalChatId); });
    }
    .margin({ left: this.pageMargin(), right: this.pageMargin(), top: GLASS_GAP });
  }

  @Builder
  sectionDivider() {
    Divider().color($r('app.color.home_row_divider')).strokeWidth(0.5);
  }

  @Builder
  infoCard() {
    Column() {
      Column() {
        if (this.phone !== '') {
          this.infoRow(`+${this.phone}`, this.phone.startsWith('888') ? str('pp_anonymous_number') : str('ct_phone'), COLOR_TEXT_PRIMARY);
        }
        if (this.bio !== '') {
          if (this.phone !== '') {
            this.sectionDivider();
          }
          Column({ space: 2 }) {
            ExpandableText({ content: this.bio, entities: this.bioEntities });
            Text($r('app.string.ae_bio')).fontSize(12.5).fontColor($r('app.color.home_preview_text'));
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding({ top: 10, bottom: 10 });
        }
        if (this.usernames.length > 0) {
          if (this.phone !== '' || this.bio !== '') {
            this.sectionDivider();
          }
          Row() {
            Column({ space: 2 }) {
              Text(`@${this.usernames[0]}`).fontSize(15).fontColor(COLOR_PRIMARY).copyOption(CopyOptions.LocalDevice);
              if (this.usernames.length > 1) {
                Text(str('pp_also_usernames', this.usernames.slice(1).map((u: string) => `@${u}`).join(', ')))
                  .fontSize(12.5).fontColor($r('app.color.home_preview_text'));
              } else {
                Text($r('app.string.ae_username')).fontSize(12.5).fontColor($r('app.color.home_preview_text'));
              }
            }.alignItems(HorizontalAlign.Start).layoutWeight(1);
            Row() {
              SymbolGlyph($r('sys.symbol.qrcode')).fontSize(22).fontColor([COLOR_PRIMARY]);
            }
            .width(44).height(44).margin({ right: -9 }).justifyContent(FlexAlign.Center)
            .accessibilityText($r('app.string.mp_show_qr'))
            .onClick(() => { this.openQr(this.usernames.length > 0 ? this.usernames[0] : ''); });
          }
          .width('100%').padding({ top: 8, bottom: 8 })
          .alignItems(VerticalAlign.Center);
        }
        if (this.bizHoursText !== '') {
          if (this.phone !== '' || this.bio !== '' || this.usernames.length > 0) {
            this.sectionDivider();
          }
          Row() {
            Column({ space: 2 }) {
              Text(this.bizOpen ? $r('app.string.pp_open_now') : $r('app.string.pp_closed_now'))
                .fontSize(15).fontColor(this.bizOpen ? $r('app.color.home_online_text') : '#FF3B30');
              Text($r('app.string.pp_opening_hours')).fontSize(12.5).fontColor($r('app.color.home_preview_text'));
            }.alignItems(HorizontalAlign.Start).layoutWeight(1);
            Text(this.bizHoursText).fontSize(14).fontColor(COLOR_TEXT_PRIMARY);
          }
          .width('100%').padding({ top: 10, bottom: 10 })
          .alignItems(VerticalAlign.Center);
        }
        if (this.bizAddress !== '') {
          if (this.phone !== '' || this.bio !== '' || this.usernames.length > 0 || this.bizHoursText !== '') {
            this.sectionDivider();
          }
          Column({ space: 2 }) {
            Text(this.bizAddress).fontSize(15).fontColor(COLOR_PRIMARY)
              .copyOption(CopyOptions.LocalDevice);
            Text($r('app.string.pp_location_tap')).fontSize(12.5).fontColor($r('app.color.home_preview_text'));
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding({ top: 10, bottom: 10 })
          .onClick(() => { this.openMap(); });
        }
        if (this.phone === '' && this.bio === '' && this.usernames.length === 0
          && this.bizHoursText === '' && this.bizAddress === '') {
          Text($r('app.string.cpp_no_profile')).fontSize(14).fontColor($r('app.color.home_preview_text'))
            .padding({ top: 12, bottom: 12 });
        }
      }
      .width('100%').padding({ left: 18, right: 18, top: 4, bottom: 4 })
      .alignItems(HorizontalAlign.Start);
      Divider().color($r('app.color.home_row_divider')).strokeWidth(0.5).margin({ left: 18, right: 18 });
      Row() {
        if (!this.isContact) {
          Column() { this.addContactCard(); }.layoutWeight(1);
          Divider().vertical(true).height(22).color($r('app.color.home_row_divider')).strokeWidth(0.7);
        }
        Column() { this.secretChatCard(); }.layoutWeight(1);
      }
      .width('100%')
      .constraintSize({ minHeight: 50 })
      .alignItems(VerticalAlign.Center);
    }
    .glassCard()
    .clip(true)
    .margin({ left: this.pageMargin(), right: this.pageMargin(), top: GLASS_GAP });
  }

  private creatingSecretChat: boolean = false;

  // 端到端加密会话：createNewSecretChat 返回新的 secret chat 会话。
  private startSecretChat(): void {
    if (this.userId <= 0 || this.creatingSecretChat) {
      return;
    }
    this.creatingSecretChat = true;
    const req: TdRequest = { '@type': 'createNewSecretChat' };
    req['user_id'] = this.userId;
    getTdClient().send(req).then((chat: TdObject): void => {
      this.creatingSecretChat = false;
      const chatId: number = (chat['id'] as number | undefined) ?? 0;
      if (chatId === 0) {
        showToast($r('app.string.pp_secret_failed'), 1700);
        return;
      }
      const params: Record<string, Object> = { 'chatId': chatId };
      navigateToChat(params, 'content').catch(logChatNavFailure);
    }).catch((e: TdError): void => {
      this.creatingSecretChat = false;
      logE(`ProfilePage.createNewSecretChat failed: ${e.message}`);
      showToast($r('app.string.pp_secret_failed_retry'), 1700);
    });
  }

  @Builder
  secretChatCard() {
    Column() {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.lock_fill'))
          .fontSize(18)
          .fontColor([COLOR_PRIMARY]);
        Text($r('app.string.pp_start_secret'))
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .maxLines(2)
          .textAlign(TextAlign.Center)
          .flexShrink(1)
          .fontColor(COLOR_PRIMARY);
      }
      .width('100%')
      .constraintSize({ minHeight: 50 })
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .padding({ left: 10, right: 10, top: 10, bottom: 10 })
      .onClick((): void => { this.startSecretChat(); });
    }
    .width('100%');
  }

  @Builder
  addContactCard() {
    Column() {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.person_badge_plus'))
          .fontSize(18)
          .fontColor([COLOR_TEXT_PRIMARY]);
        Text($r('app.string.pp_add_contact'))
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .maxLines(2)
          .textAlign(TextAlign.Center)
          .flexShrink(1)
          .fontColor(COLOR_TEXT_PRIMARY);
      }
      .width('100%')
      .constraintSize({ minHeight: 50 })
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .padding({ left: 10, right: 10, top: 10, bottom: 10 })
      .onClick((): void => { this.addContact(); });
    }
    .width('100%');
  }

  @Builder
  tabsBar(pinned: boolean) {
    Column() {
      Scroll(pinned ? this.pinnedTabScroller : this.tabScroller) {
        Stack({ alignContent: Alignment.TopStart }) {
          Row()
            .width(Math.max(18, (pinned ? this.pinnedTabIndicatorW : this.tabIndicatorW) - 18))
            .height(PROFILE_TAB_INDICATOR_HEIGHT)
            .borderRadius(PROFILE_TAB_INDICATOR_HEIGHT / 2)
            .backgroundColor(COLOR_TEXT_PRIMARY)
            .position({
              x: (pinned ? this.pinnedTabIndicatorX : this.tabIndicatorX) + 9,
              y: PROFILE_TAB_BAR_HEIGHT - 8
            });
          Row() {
            ForEach(this.visibleProfileTabs(), (tab: UserProfileTab, index: number) => {
              Row() {
                Text(tab.label)
                  .fontSize(this.profTab === index ? 16 : 14.5)
                  .fontWeight(this.profTab === index ? FontWeight.Bold : FontWeight.Normal)
                  .fontColor(this.profTab === index ? COLOR_TEXT_PRIMARY : $r('app.color.home_preview_text'))
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
              }
              .height(PROFILE_TAB_BAR_HEIGHT)
              .padding({ left: 12, right: 12 }).margin({ right: 2 })
              .borderRadius(PROFILE_TAB_BAR_HEIGHT / 2)
              .stateStyles({ normal: this.tabNormalStyle, pressed: this.tabPressedStyle })
              .onAreaChange((_old: Area, area: Area): void => {
                const nextX: number = area.position.x as number;
                const nextW: number = area.width as number;
                if (pinned) {
                  const changed: boolean = Math.abs((this.pinnedTabXs[index] ?? -1) - nextX) > 0.5 ||
                    Math.abs((this.pinnedTabWs[index] ?? -1) - nextW) > 0.5;
                  if (!changed) { return; }
                  this.pinnedTabXs[index] = nextX;
                  this.pinnedTabWs[index] = nextW;
                  if (index === this.profTab) {
                    this.movePinnedProfileTabIndicator(index);
                    this.ensurePinnedProfileTabVisible(index);
                  }
                } else {
                  const changed: boolean = Math.abs((this.tabXs[index] ?? -1) - nextX) > 0.5 ||
                    Math.abs((this.tabWs[index] ?? -1) - nextW) > 0.5;
                  if (!changed) { return; }
                  this.tabXs[index] = nextX;
                  this.tabWs[index] = nextW;
                  if (index === this.profTab) {
                    this.moveProfileTabIndicator(index);
                    this.ensureProfileTabVisible(index);
                  }
                }
              })
              .onClick((): void => { this.selectProfileTab(index); });
            }, (tab: UserProfileTab) => tab.key);
          }
          .height(PROFILE_TAB_BAR_HEIGHT).padding({ left: 10, right: 10 });
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .align(Alignment.Start).width('100%')
      .height(PROFILE_TAB_BAR_HEIGHT)
      .clip(true)
      .onAreaChange((_old: Area, area: Area): void => {
        const nextW: number = area.width as number;
        if (pinned) {
          if (Math.abs(this.pinnedTabViewW - nextW) <= 0.5) { return; }
          this.pinnedTabViewW = nextW;
          this.ensurePinnedProfileTabVisible(this.profTab);
        } else {
          if (Math.abs(this.tabViewW - nextW) <= 0.5) { return; }
          this.tabViewW = nextW;
          this.ensureProfileTabVisible(this.profTab);
        }
      });
      Divider().strokeWidth(0.5).color($r('app.color.home_row_divider'));
    }
    .width('100%');
  }

  @Builder
  emptyHint(text: string) {
    Text(text).fontSize(14).fontColor($r('app.color.home_preview_text'))
      .width('100%').textAlign(TextAlign.Center)
      .padding({ top: 30, bottom: 30 });
  }

  @Builder
  storiesGrid() {
    if (this.stories.length === 0) {
      this.emptyHint(str('mp_no_stories'));
    } else {
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.stories, (it: StoryItem, index: number) => {
          Stack({ alignContent: Alignment.BottomStart }) {
            if (it.thumbPath !== '') {
              Image(it.thumbPath.startsWith('/') ? `file://${it.thumbPath}` : it.thumbPath).draggable(false)
                .width('100%').height('100%').objectFit(ImageFit.Cover);
            } else {
              Column().width('100%').height('100%').backgroundColor($r('app.color.home_search_fill'));
            }
            if (it.isVideo) {
              Text(`▶ ${this.formatDuration(it.duration)}`)
                .fontSize(11).fontColor(Color.White)
                .backgroundColor('#840B1218').borderRadius(6)
                .padding({ left: 5, right: 5, top: 2, bottom: 2 })
                .margin({ left: 7, bottom: 7 });
            }
          }
          .width(this.storyCell()).height(this.storyCell() * 1.33)
          .borderRadius(9)
          .clip(true)
          .margin({ right: index % this.storyCols() === this.storyCols() - 1 ? 0 : 4, bottom: 4 });
        }, (it: StoryItem) => `story_${it.id}_${it.thumbPath}`);
      }
      .width('100%')
      .padding({ left: 9, right: 9, top: 6, bottom: 16 });
    }
  }

  // 收到的礼物：按三格一行走 LazyForEach，直接嵌在合并后的大玻璃卡内。
  @Builder
  giftsBodyItems() {
    if (this.gifts.length === 0) {
      ListItem() {
        this.emptyHint(str('pp_no_gifts'));
      }
      .translate({ x: this.tabSlideX })
      .opacity(this.tabSlideOpacity)
      .priorityGesture(
        PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 12 })
          .onActionUpdate((event: GestureEvent): void => {
            this.handleProfileTabPanUpdate(event.offsetX);
          })
          .onActionEnd((event: GestureEvent): void => {
            this.handleProfileTabPan(event.offsetX);
          })
          .onActionCancel((): void => {
            this.resetProfileTabSlide();
          })
      )
    } else {
      LazyForEach(this.giftRowsData, (row: GiftItem[], index: number) => {
        ListItem() {
          ProfileGiftRow({ gifts: row });
        }
        .onSizeChange((_old: SizeOptions, size: SizeOptions): void => {
          this.noteSharedRowWidth(Number(size.width));
        })
        .translate({ x: this.tabSlideX })
        .opacity(this.tabSlideOpacity)
        .priorityGesture(
          PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 12 })
            .onActionUpdate((event: GestureEvent): void => {
              this.handleProfileTabPanUpdate(event.offsetX);
            })
            .onActionEnd((event: GestureEvent): void => {
              this.handleProfileTabPan(event.offsetX);
            })
            .onActionCancel((): void => {
              this.resetProfileTabSlide();
            })
        )
      }, (row: GiftItem[], index: number): string =>
        guardKey(this.giftRowsData.keyTableId, index, this.giftRowKey(row, index)));
    }
  }

  // 共同群组：LazyForEach + 复用行 CommonGroupRow，嵌在合并后的大玻璃卡内。
  @Builder
  groupsBodyItems() {
    if (this.groups.length === 0) {
      ListItem() {
        this.emptyHint(str('pp_no_common_groups'));
      }
      .translate({ x: this.tabSlideX })
      .opacity(this.tabSlideOpacity)
      .priorityGesture(
        PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 12 })
          .onActionUpdate((event: GestureEvent): void => {
            this.handleProfileTabPanUpdate(event.offsetX);
          })
          .onActionEnd((event: GestureEvent): void => {
            this.handleProfileTabPan(event.offsetX);
          })
          .onActionCancel((): void => {
            this.resetProfileTabSlide();
          })
      )
    } else {
      LazyForEach(this.groupsData, (g: CommonGroup, index: number) => {
        ListItem() {
          Column() {
            CommonGroupRow({ group: g });
            if (index < this.groups.length - 1) {
              Divider().strokeWidth(0.5).color($r('app.color.home_row_divider')).margin({ left: 68, right: 16 });
            }
          }
          .width('100%');
        }
        .onClick(() => { this.openChat(g.id); })
        .translate({ x: this.tabSlideX })
        .opacity(this.tabSlideOpacity)
        .priorityGesture(
          PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 12 })
            .onActionUpdate((event: GestureEvent): void => {
              this.handleProfileTabPanUpdate(event.offsetX);
            })
            .onActionEnd((event: GestureEvent): void => {
              this.handleProfileTabPan(event.offsetX);
            })
            .onActionCancel((): void => {
              this.resetProfileTabSlide();
            })
        );
      }, (g: CommonGroup, index: number): string =>
        guardKey(this.groupsData.keyTableId, index, `${g.id}_${g.title}_${g.avatarPath}`));
    }
  }

  private sharedMediaCell(): number {
    // 按量到的内容宽算，不是按窗口宽——描边不算在父容器内容区里，按
    // screenW 算出来的三格会比内容区宽 1.4vp，第三格永远掉行。见 util/mediaGrid。
    return mediaGridCellSize(
      this.sharedRowW > 0 ? this.sharedRowW : mediaFallbackContentWidth(this.screenW),
      this.sharedMediaCols());
  }

  private sharedContentIcon(item: ProfileContentItem): string {
    if (item.contentType === 'messageDocument') {
      return 'sys.symbol.doc_text';
    }
    if (item.contentType === 'messageAudio') {
      return 'sys.symbol.play_fill';
    }
    if (item.contentType === 'messageVoiceNote') {
      return 'sys.symbol.mic';
    }
    if (item.contentType === 'messagePoll') {
      return 'sys.symbol.checkmark_circle';
    }
    if (item.contentType === 'messageAnimation' || item.contentType === 'messageVideoNote') {
      return 'sys.symbol.video';
    }
    if (this.currentProfileTabKey() === PROFILE_TAB_LINKS) {
      return 'sys.symbol.link';
    }
    return 'sys.symbol.message';
  }

  @Builder
  sharedPlaceholder() {
    Column({ space: 10 }) {
      if (this.sharedState === 'loading' || this.sharedState === 'idle') {
        LoadingProgress().width(28).height(28).color(COLOR_PRIMARY);
        Text($r('app.string.pp_loading_shared')).fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
      } else if (this.sharedState === 'error') {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
          .fontSize(28).fontColor([COLOR_ICON_SECONDARY]);
        Text(this.sharedErrorText !== '' ? this.sharedErrorText : $r('app.string.load_failed'))
          .fontSize(14).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
        Text($r('app.string.settings_retry')).fontSize(14).fontColor(COLOR_PRIMARY)
          .height(34).padding({ left: 16, right: 16 }).textAlign(TextAlign.Center)
          .backgroundColor('#123390EC').borderRadius(17)
          .onClick((): void => {
            if (this.sharedStore !== null) {
              this.sharedStore.retryContent();
            }
          });
      } else {
        SymbolGlyph($r('sys.symbol.message')).fontSize(27).fontColor([COLOR_ICON_SECONDARY]);
        Text($r('app.string.pp_no_shared')).fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
      }
    }
    .width('100%').height(168)
    .padding({ left: 24, right: 24 }).justifyContent(FlexAlign.Center);
  }

  // 共享媒体网格：按三格一行走 LazyForEach（ProfileMediaRow，与群资料页共用），嵌在合并大卡内。
  @Builder
  sharedMediaBodyItems() {
    LazyForEach(this.sharedRowsData, (row: ProfileContentItem[], index: number) => {
      ListItem() {
        ProfileMediaRow({
          items: row,
          columns: this.sharedMediaCols(),
          cellSize: this.sharedMediaCell(),
          pressedOpacity: 0.62,
          onOpen: (messageId: number): void => { this.openSharedMessage(messageId); }
        });
      }
      .onSizeChange((_old: SizeOptions, size: SizeOptions): void => {
        this.noteSharedRowWidth(Number(size.width));
      })
      .translate({ x: this.tabSlideX })
      .opacity(this.tabSlideOpacity)
      .priorityGesture(
        PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 12 })
          .onActionUpdate((event: GestureEvent): void => {
            this.handleProfileTabPanUpdate(event.offsetX);
          })
          .onActionEnd((event: GestureEvent): void => {
            this.handleProfileTabPan(event.offsetX);
          })
          .onActionCancel((): void => {
            this.resetProfileTabSlide();
          })
      );
    }, (row: ProfileContentItem[], index: number): string =>
      guardKey(this.sharedRowsData.keyTableId, index, this.sharedRowKey(row, index)));
  }

  // 共享内容列表：LazyForEach（ProfileContentRow，与群资料页共用），嵌在合并大卡内。
  @Builder
  sharedContentBodyItems() {
    LazyForEach(this.sharedData, (item: ProfileContentItem, index: number) => {
      ListItem() {
        Column() {
          ProfileContentRow({
            item: item,
            icon: this.sharedContentIcon(item),
            fileActions: false,
            onOpen: (messageId: number): void => { this.openSharedMessage(messageId); }
          });
          if (index < this.sharedItems.length - 1) {
            Divider().strokeWidth(0.7).color($r('app.color.divider')).margin({ left: 69 });
          }
        }
        .width('100%');
      }
      .translate({ x: this.tabSlideX })
      .opacity(this.tabSlideOpacity)
      .priorityGesture(
        PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 12 })
          .onActionUpdate((event: GestureEvent): void => {
            this.handleProfileTabPanUpdate(event.offsetX);
          })
          .onActionEnd((event: GestureEvent): void => {
            this.handleProfileTabPan(event.offsetX);
          })
          .onActionCancel((): void => {
            this.resetProfileTabSlide();
          })
      );
    }, (item: ProfileContentItem, index: number): string =>
      guardKey(this.sharedData.keyTableId, index, profileContentKey(item)));
  }

  @Builder
  sharedPaginationFooter() {
    Row({ space: 8 }) {
      if (this.sharedPaging) {
        LoadingProgress().width(18).height(18).color(COLOR_PRIMARY);
        Text($r('app.string.cpp_loading_more')).fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
      } else if (this.sharedPagingError) {
        SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(16).fontColor([COLOR_PRIMARY]);
        Text($r('app.string.load_failed_tap')).fontSize(13).fontColor(COLOR_PRIMARY);
      } else if (!this.sharedHasMore && this.sharedItems.length > 0) {
        Text($r('app.string.cpp_end_of_list')).fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
      }
    }
    .width('100%').height(this.sharedItems.length > 0 ? 52 : 0)
    .justifyContent(FlexAlign.Center)
    .onClick((): void => {
      if (this.sharedPagingError && this.sharedStore !== null) {
        this.sharedStore.loadMoreContent();
      }
    });
  }

  // 页签横条 + 页签内容合并为同一张玻璃大卡（ListItemGroup）。左右滑切页签的手势只挂在内容行上，
  // 不挂在页签横条上，避免抢占横向 Scroll；滚到顶部后由浮层 tabsBar(true) 无缝接管吸顶。
  @Builder
  unifiedProfileTabSection() {
    ListItemGroup() {
      ListItem() {
        this.tabsBar(false);
      }
      .opacity(this.tabsPinned ? 0 : 1);
      if (this.currentProfileTabKey() === PROFILE_TAB_STORIES) {
        ListItem() {
          this.storiesGrid();
        }
        .onSizeChange((_old: SizeOptions, size: SizeOptions): void => {
          this.noteSharedRowWidth(Number(size.width));
        })
        .translate({ x: this.tabSlideX })
        .opacity(this.tabSlideOpacity)
        .priorityGesture(
          PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 12 })
            .onActionUpdate((event: GestureEvent): void => {
              this.handleProfileTabPanUpdate(event.offsetX);
            })
            .onActionEnd((event: GestureEvent): void => {
              this.handleProfileTabPan(event.offsetX);
            })
            .onActionCancel((): void => {
              this.resetProfileTabSlide();
            })
        )
      } else if (this.currentProfileTabKey() === PROFILE_TAB_RECEIVED_GIFTS) {
        this.giftsBodyItems();
      } else if (this.currentProfileTabKey() === PROFILE_TAB_GROUPS) {
        this.groupsBodyItems();
      } else if (this.sharedState === 'loading' || this.sharedState === 'idle' ||
        this.sharedState === 'error' || this.sharedItems.length === 0) {
        ListItem() {
          this.sharedPlaceholder();
        }
        .translate({ x: this.tabSlideX })
        .opacity(this.tabSlideOpacity)
        .priorityGesture(
          PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 12 })
            .onActionUpdate((event: GestureEvent): void => {
              this.handleProfileTabPanUpdate(event.offsetX);
            })
            .onActionEnd((event: GestureEvent): void => {
              this.handleProfileTabPan(event.offsetX);
            })
            .onActionCancel((): void => {
              this.resetProfileTabSlide();
            })
        )
      } else if (this.currentProfileTabKey() === PROFILE_TAB_MEDIA ||
        this.currentProfileTabKey() === PROFILE_TAB_GIFS) {
        this.sharedMediaBodyItems();
      } else {
        this.sharedContentBodyItems();
      }
    }
    .width(`calc(100% - ${this.pageMargin() * 2}vp)`)
    .margin({ left: this.pageMargin(), right: this.pageMargin(), top: GLASS_GAP })
    .glassCard().clip(true);
    if (this.isSharedProfileTab(this.currentProfileTabKey()) && this.sharedItems.length > 0) {
      ListItem() {
        this.sharedPaginationFooter();
      }
      .translate({ x: this.tabSlideX })
      .opacity(this.tabSlideOpacity)
      .priorityGesture(
        PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 12 })
          .onActionUpdate((event: GestureEvent): void => {
            this.handleProfileTabPanUpdate(event.offsetX);
          })
          .onActionEnd((event: GestureEvent): void => {
            this.handleProfileTabPan(event.offsetX);
          })
          .onActionCancel((): void => {
            this.resetProfileTabSlide();
          })
      )
    }
    if (this.pinnedTailSpacerH() > 0) {
      ListItem() {
        Column().width('100%').height(this.pinnedTailSpacerH());
      }
      .translate({ x: this.tabSlideX })
      .opacity(this.tabSlideOpacity)
      .priorityGesture(
        PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 12 })
          .onActionUpdate((event: GestureEvent): void => {
            this.handleProfileTabPanUpdate(event.offsetX);
          })
          .onActionEnd((event: GestureEvent): void => {
            this.handleProfileTabPan(event.offsetX);
          })
          .onActionCancel((): void => {
            this.resetProfileTabSlide();
          })
      )
    }
  }

  // Bottom sheet with the sendable gift catalog (paid with Telegram Stars).
  @Builder
  giftPicker() {
    Column() {
      // Dim area above the sheet — tap to dismiss.
      Column().width('100%').layoutWeight(1)
        .onClick(() => { this.showGiftPicker = false; });
      Column({ space: 10 }) {
        Text($r('app.string.pp_send_gift')).fontSize(16).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
        Text($r('app.string.pp_pay_with_stars')).fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
        Scroll() {
          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
            ForEach(this.availGifts, (g: AvailGift) => {
              Column({ space: 4 }) {
                if (g.stickerPath !== '') {
                  Image(g.stickerPath.startsWith('/') ? `file://${g.stickerPath}` : g.stickerPath).draggable(false)
                    .width(56).height(56).objectFit(ImageFit.Contain);
                } else {
                  Text('🎁').fontSize(40).width(56).height(56).textAlign(TextAlign.Center);
                }
                Text(`⭐ ${g.stars}`).fontSize(12).fontColor(COLOR_TEXT_SECONDARY);
              }
              .width((this.screenW - 48) / 4)
              .padding({ top: 8, bottom: 8 })
              .onClick(() => { this.sendGift(g); });
            }, (g: AvailGift) => `avail_${g.id}_${g.stickerPath}`);
          }.width('100%');
        }.constraintSize({ maxHeight: 360 }).scrollBar(BarState.Off);
        if (this.availGifts.length === 0) {
          Text($r('app.string.pp_loading_gifts')).fontSize(13).fontColor(COLOR_TEXT_SECONDARY).padding(16);
        }
      }
      .width('100%').padding({ left: 12, right: 12, top: 14, bottom: 24 })
      .backgroundColor($r('app.color.surface'))
      .borderRadius({ topLeft: 18, topRight: 18 });
    }
    .width('100%').height('100%')
    .backgroundColor('#00000066');
  }

  // Premium emoji status beside the name (animated custom emoji).
  @Builder
  statusEmoji() {
    if (this.statusEmojiFormat === 'tgs') {
      TgsStickerView({
        tgsPath: this.statusEmojiPath, boxWidth: 24, boxHeight: 24, powerCategory: 'emojiStatus'
      });
    } else if (this.statusEmojiFormat === 'webm') {
      WebmStickerView({
        webmPath: this.statusEmojiPath, stickerUid: this.statusEmojiUid,
        boxWidth: 24, boxHeight: 24, powerCategory: 'emojiStatus'
      });
    } else {
      Image(`file://${this.statusEmojiPath}`).draggable(false).width(24).height(24).objectFit(ImageFit.Contain);
    }
  }

  @Builder
  profileTransitionShell() {
    Column({ space: 10 }) {
      Row() {
        Row() {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(22).fontColor([COLOR_TEXT_PRIMARY]);
        }
        .width(44).height(44).borderRadius(22)
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.surface'))
        .onClick((): void => { this.goBack(); });
        Blank().layoutWeight(1);
        Row() {
          SymbolGlyph($r('sys.symbol.more')).fontSize(22).fontColor([COLOR_TEXT_PRIMARY]);
        }
        .width(44).height(44).borderRadius(22)
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.surface'));
      }
      .width('100%').padding({ left: this.pageMargin(), right: this.pageMargin() });
      Circle({ width: 116, height: 116 }).fill($r('app.color.surface_alt'));
      Rect({ width: 132, height: 20, radius: 10 }).fill($r('app.color.surface_alt'));
      Rect({ width: 86, height: 12, radius: 6 }).fill($r('app.color.surface_alt'));
      Row({ space: 8 }) {
        ForEach(PROFILE_TRANSITION_ACTIONS, (index: number): void => {
          Rect({ width: (this.screenW - 64) / 5, height: 72, radius: GLASS_RADIUS_TILE })
            .fill($r('app.color.surface'));
        }, (index: number): string => `${index}`);
      }
      .width('100%').padding({ left: 12, right: 12, top: 12 });
    }
    .width('100%')
    .padding({ top: this.topSafe + 8 });
  }

  // 页面边距（util/pageMargin，SPEC-07）：手机 12，折叠屏 16，平板 20。
  private pageMargin(): number {
    return pageMarginVp(this.widthBp);
  }

  build() {
    HdsNavDestination() {
    Stack({ alignContent: Alignment.TopStart }) {
      // 壁纸在最底，其余内容画在它之上。分栏下 AppBackdrop 自己什么都不画
      // （见 util/localWallpaper.appWallpaperActive），与主界面同一条规则。
      AppBackdrop({ split: isSplitByBreakpoint(this.widthBp, this.heightBp, this.forceSingleColumn, this.windowPortrait) });
      // 整页是一个 List（原来是 Scroll > Column）：资料部分在第一项、页签条与页签内容合并进
      // 同一个 ListItemGroup。外层 Column 仅在吸顶态裁剪 List 顶边，避免列表内容穿过吸顶栏。
      Column() {
      List({ scroller: this.pageScroller }) {
        ListItem() {
          Column() {
            if (!this.profileContentReady) {
              this.profileTransitionShell();
            } else {
              this.header();
              this.actionsRow();
              if (this.personalChatId !== 0 && this.chTitle !== '') {
                this.channelCard();
              }
              this.infoCard();
            }
          }
          .width('100%')
          .onAreaChange((_old: Area, area: Area): void => {
            const h: number = Number(area.height);
            if (h > 0 && Math.abs(h - this.profileHeadH) > 0.5) {
              this.profileHeadH = h;
              const y = this.pageScroller.currentOffset()?.yOffset;
              if (y !== undefined) { this.updateTabsPinned(y); }
            }
          });
        }
        if (this.profileContentReady && this.visibleProfileTabs().length > 0) {
          this.unifiedProfileTabSection();
        }
      }
      .width('100%').height('100%')
      .cachedCount(PROFILE_LIST_CACHED_COUNT)
      .contentEndOffset(24)
      .clip(false)
      // 下拉放大头像：越界回弹 + 逐帧回调（与「我的资料」同一套判定）。
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      .onAreaChange((_o: Area, n: Area): void => {
        const h: number = n.height as number;
        if (h > 0 && Math.abs(h - this.listViewH) > 0.5) { this.listViewH = h; }
        const w: number = n.width as number;
        if (w > 0 && Math.abs(w - this.avatarAvailW) > 0.5) { this.avatarAvailW = w; }
      })
      .onDidScroll((): void => { this.handlePageScroll(); })

      // 壁纸生效时整页底必须透明，否则壁纸被这一层盖死（同 util/theme.mainPageFill 的理由）。
      // 卡片自己是毛玻璃（profileGlassFill），压在壁纸上仍然读得清。
      .backgroundColor(this.appWallpaperOn ? Color.Transparent : PAGE_BG)
      .onReachEnd((): void => {
        if (this.isSharedProfileTab(this.currentProfileTabKey()) && this.sharedStore !== null) {
          this.sharedStore.loadMoreContent();
        }
      })
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
      }
      .width('100%').height('100%')
      .clipShape(this.tabsPinned && this.listViewH > 0
        ? new RectShape({
          width: '100%',
          height: Math.max(100, this.listViewH - this.pinnedClipTopY())
        }).position({ x: 0, y: this.pinnedClipTopY() })
        : undefined)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);

      if (this.tabsPinned) {
        Column() {
          this.tabsBar(true);
        }
        .width(`calc(100% - ${this.pageMargin() * 2}vp)`)
        .margin({
          left: this.pageMargin(),
          right: this.pageMargin(),
          top: this.topSafe + 58
        })
        .backgroundColor(this.profileGlassFill())
        .borderRadius({ topLeft: GLASS_RADIUS_CARD, topRight: GLASS_RADIUS_CARD, bottomLeft: 0, bottomRight: 0 })
        .border({
          width: { top: 0.7, left: 0.7, right: 0.7, bottom: 0 },
          color: $r('app.color.home_row_divider')
        })
        .clip(true)
        .zIndex(8);
      }

      if (this.viewerAvatarPath !== '') {
        AvatarViewer({
          imagePath: this.viewerAvatarPath,
          videoPath: this.avatarPath === this.viewerAvatarPath ? this.avatarAnimPath : '',
          imageFileId: this.store?.avatarFileId ?? 0,
          userId: this.userId,
          originX: this.avatarTapX,
          originY: this.avatarTapY,
          onClose: (): void => { this.viewerAvatarPath = ''; }
        }).zIndex(20);
      }
      if (this.showGiftPicker) {
        this.giftPicker();
      }

      // 返回 / 更多按钮的浮层：画在 List 之外，不参与列表的边缘虚化。
      // 展开态照片顶边在安全区下沿、左右各让出 pageMargin，两颗钮跟着 ratio 再往里让
      // AVATAR_BUTTON_INSET，正好落在照片的两个上角里面、不超出（用户 2026-11-25）。
      Row() {
        TopGlassAction({
          actionSize: 44,
          icon: 'sys.symbol.chevron_left',
          dark: this.appDark,
          overPhoto: this.isAvatarExpanded(),
          iconColor: this.isAvatarExpanded() ? '#FFFFFF' : COLOR_TEXT_PRIMARY,
          accentColor: COLOR_PRIMARY,
          label: $r('app.string.back'),
          onTap: (): void => { this.goBack(); }
        });
        Blank().layoutWeight(1);
        if (this.moreMenuItems().length > 0) {
          TopGlassAction({
            actionSize: 44,
            icon: 'sys.symbol.more',
            dark: this.appDark,
            overPhoto: this.isAvatarExpanded(),
            iconColor: this.isAvatarExpanded() ? '#FFFFFF' : COLOR_TEXT_PRIMARY,
            accentColor: COLOR_PRIMARY,
            label: $r('app.string.mp_more_actions'),
            onTap: (): void => { this.openMoreMenu(); }
          });
        }
      }
      .width('100%')
      .align(Alignment.TopStart)
      .padding({
        left: this.pageMargin() + AVATAR_BUTTON_INSET * this.avatarRatio(),
        right: this.pageMargin() + AVATAR_BUTTON_INSET * this.avatarRatio(),
        top: this.topSafe + 8 + AVATAR_BUTTON_INSET * this.avatarRatio()
      })
      .zIndex(10)
      .hitTestBehavior(HitTestMode.Transparent);
    }.width('100%').height('100%');
    }
    // 本页自绘标题栏（头图上那一行返回/更多），不要 HDS 的。
    .hideTitleBar(true)
    .onBackPressed((): boolean => {
      if (this.viewerAvatarPath !== '') { this.viewerAvatarPath = ''; return true; }
      return collapseFloatingVideo();
    })
    .onReady((ctx: NavDestinationContext): void => {
      this.navStack = ctx.pathStack;
      this.inChatStack = (ctx.pathStack as Object) === (stackOf('chat') as Object);
      if (this.inChatStack && this.willShowSeen) {
        markChatDestShown(this.chatDestToken);
      }
      this.navParams = ctx.pathInfo.param as Record<string, Object> | undefined;
      // 必须在这里调而不是等 aboutToAppear：实测 onReady 晚于 aboutToAppear。
      this.applyRouteParams();
    })
    .onWillShow((): void => {
      this.willShowSeen = true;
      if (this.inChatStack) {
        markChatDestShown(this.chatDestToken);
      }
    })
    .onShown((): void => {
      this.willShowSeen = true;
      if (this.inChatStack) {
        markChatDestShown(this.chatDestToken);
      }
      this.handleShown();
    })
    .onWillHide((): void => { this.handleWillHide(); })
    .onHidden((): void => {
      this.viewerAvatarPath = '';
      this.willShowSeen = false;
      markChatDestHidden(this.chatDestToken);
    })
    .width('100%').height('100%');
  }
}

// 共同群组的一行（原 groupsList 里 ForEach 的行）。复用组件；点击在页面的 ListItem 上。
@Reusable
@Component
struct CommonGroupRow {
  @Prop group: CommonGroup;

  build() {
    Row({ space: 12 }) {
      AvatarView({
        avatarPath: this.group.avatarPath, initials: this.group.initials,
        colorSeed: this.group.id, avatarSize: 40
      });
      Text(this.group.title).fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1);
    }
    .width('100%').padding({ left: 16, right: 16, top: 10, bottom: 10 });
  }
}

// 收到的礼物网格的一行（三格）。复用组件。
@Reusable
@Component
struct ProfileGiftRow {
  @Prop gifts: GiftItem[] = [];

  build() {
    Row({ space: 4 }) {
      ForEach(this.gifts, (g: GiftItem) => {
        Stack({ alignContent: Alignment.Center }) {
          if (g.stickerPath !== '') {
            Image(g.stickerPath.startsWith('/') ? `file://${g.stickerPath}` : g.stickerPath).draggable(false)
              .width('100%').height('100%').objectFit(ImageFit.Contain)
              .padding(10);
          } else {
            // 没有位图缩略图的动态贴纸（TGS/WEBM）Image 画不出来，给一个礼物符号而不是空格子。
            Text('🎁').fontSize(40)
              .textAlign(TextAlign.Center);
          }
        }
        .layoutWeight(1)
        .aspectRatio(1);
      }, (g: GiftItem): string => `gift_${g.id}_${g.stickerPath}`);
      if (this.gifts.length < 3) {
        Blank().layoutWeight(1);
      }
      if (this.gifts.length < 2) {
        Blank().layoutWeight(1);
      }
    }
    .width('100%')
    .padding({ left: 9, right: 9, bottom: 4 })
    .justifyContent(FlexAlign.Start);
  }
}
