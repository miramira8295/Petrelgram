import { HomeConversationPanel } from '../chatlist/HomeConversationPanel';
import { TopGlassAction } from '../chatlist/TopGlassAction';
import { ContactsSearchBar } from './ContactsSearchBar';
import { showToast } from '../../util/toast';
import { SplitPanePlaceholder } from '../common/SplitPanePlaceholder';
import { ContactAlphabetIndex } from '../../services/ContactAlphabetIndex';
import { homeCardBottomMarginVp, homeCardMarginVp } from '../../util/pageMargin';
import {
  KEY_WINDOW_DECOR_IMMERSIVE, KEY_WINDOW_TITLE_AVOID_RIGHT_VP, rightCornerAvoidForPane
} from '../../util/windowDecorPolicy';
import { edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, edgeBlurOtherBottomOn
} from '../../util/edgeBlurSetting';
import {
  HEIGHT_BP_LG, KEY_HEIGHT_BREAKPOINT, KEY_WINDOW_PORTRAIT, KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM, isSplitByBreakpoint
} from '../../util/layoutBreakpoint';
import { adaptiveSheetPreferType } from '../../util/adaptiveSheet';
import { computeListRestoreIndex } from '../../util/foldContinuity';
import { isFocusActivateKey, shouldConsumeFocusActivateKeyDown } from '../../util/focusKeyNav';
import { ChatHoldingHand } from '../chat/ChatHoldingHand';
import { getTdClient } from '../../tdkit/Globals';
import { flushPendingNavs } from '../../util/pendingNavFlush';
import {
  KEY_SURFACE_GLASS_ON, SURFACE_GLASS_EPOCH, SURFACE_GLASS_ON_DEFAULT,
  surfaceGlassFill
} from '../../util/surfaceGlass';
import { ContactsStore, ContactItem } from '../../store/ContactsStore';
import { ContactRowView } from './ContactRowView';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { guardKey } from '../../util/keyGuard';
import {
  COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_ICON_SECONDARY, COLOR_TEXT_SECONDARY
} from '../../util/theme';
import { TdRequest, TdObject, TdError } from '../../tdkit/TdTypes';
import {
  CONTACT_ERR_BAD_PHONE, CONTACT_ERR_NETWORK, CONTACT_ERR_NO_USER,
  contactAddErrorKind, contactErrorRecoverable
} from '../../util/contactAddError';
import { ComponentContent, promptAction, router, SymbolGlyphModifier } from '@kit.ArkUI';
import { HdsNavigation } from '@kit.UIDesignKit';
import { searchPublicUsers } from '../../store/PublicUserSearch';
import {
  KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration, KEY_SPLIT_NAV_WIDTH, KEY_FORCE_SINGLE_COLUMN,
  KEY_POWER_ACTIVE, KEY_POWER_PARTICLES
} from '../../store/AppSettings';
import { ConfirmedChatRemoval } from '../../util/confirmedChatRemoval';
import { DissolveDeleteEffect } from '../common/DissolveDeleteEffect';
import { showMenuDialog } from '../common/menuDialog';
import { isRightClickContextTrigger } from '../../util/mouseInteraction';
import {
  addContactRequest, importContactsRequest, searchUserByPhoneNumberRequest
} from '../../util/contactAddRequest';
import { plural, str } from '../../util/strings';
import { containerBlur, overlayMaterial, MATERIAL_EPOCH } from '../../util/overlayMaterial';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { logChatNavFailure, navigateToChat } from '../../util/chatNav';
import { logE, logW } from '../../util/log';
import { registerStack, unregisterStack, NavStackLike } from '../../util/navStacks';
import { navigateToProfile, navigateToProfileInRightPane } from '../../util/profileNav';
import { splitContentMinWidth, splitNavMaxWidth, splitNavMinWidth } from '../../util/splitMetrics';
import { SHEET_LIFECYCLE_MODIFIER } from '../../util/navSheetLifecycle';
import { SplitPlaceholderHolder } from '../../util/splitPlaceholderHolder';
import { KEY_APP_DARK } from '../../util/theme';

import { rememberSplitNavWidth, resolveSplitNavWidth } from '../../util/splitNavWidth';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import { mainPageFill } from '../../util/theme';
import { KEY_APP_BG_ON } from '../../store/AppSettings';

// 卡片与消息气泡使用同档透明度的颜色填充；关闭整体材质时保持实色。
const CARD_BG: ResourceColor = $r('app.color.surface');
// 行共用首页同款面板；仅长按预览保留独立圆角。
const CONTACT_CARD_RADIUS: number = 16;
const TOP_BAR_HEIGHT: number = 60;
const TOP_ACTION_SIZE: number = 46;
const SEARCH_DELAY_MS: number = 350;
const CONTACT_LONG_PRESS_MS: number = 500;
// 可视区外多备的行数。联系人行没有逐行玻璃，建一行很便宜（首页会话行有玻璃，只备 2 行）。
const CONTACT_LIST_CACHED_COUNT: number = 4;
const SKELETON_ROWS: number[] = [0, 1, 2, 3, 4];

// 联系人页签分栏时左栏的实际宽度，vp。与聊天页签的 NAV_BAR_WIDTH_KEY、设置
// 页签的 SETTINGS_NAV_BAR_WIDTH_KEY 同一个用途、**第三个键**：三个页签各有一个
// HdsNavigation、各自 enableDragBar(true)，用户把其中一条分割线拖开之后左栏
// 宽度就不再相等，共用一个键会让 dock 在另外两个页签上与左栏错开。
export const CONTACTS_NAV_BAR_WIDTH_KEY: string = 'contactsNavBarWidth';

// 联系人页签的 navBar 此刻是否可见。**等价于「不是（单栏且联系人栈非空）」**，
// 与 CHAT_NAV_BAR_VISIBLE_KEY / SETTINGS_NAV_BAR_VISIBLE_KEY 同构：分栏（平板）
// 下左栏常驻，恒为 true；单栏（手机）下推入 NavDestination 后 navBar 被系统隐藏，
// false。
// MainScreen 靠它决定悬浮 dock 藏不藏——NavDestination 不是盖住整个 MainScreen
// 的整页 router 页，dock 会浮在它上面，必须显式藏。
// 手机上本页**不推任何目的地**（见 openContact 的断点分流），所以这个键在手机
// 上恒为 true，dock 行为与改造前逐字相同。
export const CONTACTS_NAV_BAR_VISIBLE_KEY: string = 'contactsNavBarVisible';

// 分栏且右栏栈空时的占位。官方明确它仅在分栏模式下展示、不受路由栈管理、
// 不可获焦、不响应事件，是纯展示层；单栏模式（手机）下永远不出现。
//
// 写成模块级函数而不是 struct 里的 @Builder 成员：splitPlaceholder 收的是
// ComponentContent，要 wrapBuilder() 包一层，而 wrapBuilder 只接全局 @Builder。
// 与 ChatListPage 的 splitPanePlaceholder 同一个形状，只是文案不同。
@Builder
function contactsSplitPlaceholder(): void {
  SplitPanePlaceholder({ message: $r('app.string.split_pick_a_contact'), chatList: false });
}

// The contacts tab: search box, recent-calls shortcut, and the contact
// list sorted by name. Title shows 正在刷新... until getContacts resolves.
@Preview
// 组件冻结：这四个页签由 MainScreen 的 Tabs 保活，同一时刻只有一个在屏上，
// 其余三棵树却照样响应各自 store 的状态更新、照样重跑 build。冻结之后非
// 激活的页签不再刷新，切回来时框架补上延后的那次更新。
@Component({ freezeWhenInactive: true })
export struct ContactsPage {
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

  // 材质档位（厚度/光感）改变时重绘。overlayMaterial 是 util，订阅不了
  // AppStorage，只能由调用方订阅，同 LANGUAGE_EPOCH 的做法。
  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  // 整体颜色材质：开关和档位都要能立刻重绘。开关本身是 AppStorage 键，
  // 档位走 epoch（surfaceGlass 是 util，订阅不了 AppStorage，同 MATERIAL_EPOCH 的做法）。
  @StorageProp(KEY_SURFACE_GLASS_ON) private surfaceGlassOn: boolean = SURFACE_GLASS_ON_DEFAULT;
  @StorageProp(SURFACE_GLASS_EPOCH) private surfaceGlassEpoch: number = 0;
  @StorageProp(KEY_WINDOW_DECOR_IMMERSIVE) private windowDecorImmersive: boolean = false;
  @StorageProp(KEY_WINDOW_TITLE_AVOID_RIGHT_VP) private titleButtonAvoidRightVp: number = 0;

  // `this.surfaceGlassEpoch >= 0` 恒真，**但不能删**：@StorageProp 只有在 build
  // 链路里被真正读到才建立依赖，光声明不读，改设置时页面不会重绘。
  private glassOn(): boolean {
    return this.surfaceGlassOn && this.surfaceGlassEpoch >= 0;
  }

  private cardFill(): ResourceColor {
    return this.glassOn() ? surfaceGlassFill(CARD_BG) : CARD_BG;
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

  private contactsScroller: ListScroller = new ListScroller();
  // 列表实测高度（vp）：linearGradientBlur 的 fractionStops 要按实际高度归一化。
  @State private contactsViewH: number = 0;
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  private alphabet: ContactAlphabetIndex = new ContactAlphabetIndex();
  private orderedContacts: ContactItem[] = [];
  // 联系人卡片的 LazyForEach 数据源，喂的是 filtered() 那一份（见 onContactListInputChanged）。
  private contactsData: KeyedListDataSource<ContactItem> = new KeyedListDataSource<ContactItem>('contacts');
  // 联系人页签的路由栈。平板（分栏）上点一个联系人会把 ProfilePage 推进这里，
  // 它就是右栏；手机（单栏）上这个栈恒为空——见 openContact 的断点分流。
  private contactsStack: NavPathStack = new NavPathStack();
  // 右栏空态。ComponentContent 是节点实体，建一次留着——每次 build 都 new 一个
  // 等于每帧重建一棵子树。
  private splitPlaceholder: SplitPlaceholderHolder = new SplitPlaceholderHolder();
  // 右栏空态是一棵脱离主树的 ComponentContent，深浅色切换不会重解析它的资源
  // ——必须自己丢掉重建，否则夜间模式下左栏和会话页都变深、只有右栏空态还是
  // 浅色（平板实测）。详见 util/splitPlaceholderHolder。
  @StorageProp(KEY_APP_DARK) @Watch('onAppDarkChanged') private appDark: boolean = false;
  @StorageProp('topSafeHeight') private topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  // 用于分栏宽度计算。窗口宽（不是屏幕宽），
  // 分屏 / 悬浮窗 / 折叠屏改变窗口时 EntryAbility 的 windowSizeChange 会刷新它。
  @StorageProp('screenWidthVp') screenW: number = 360;
  // 设置里的「强制单栏」（宽屏也当手机用）。
  @StorageProp(KEY_FORCE_SINGLE_COLUMN) forceSingleColumn: boolean = false;
  // 分栏判据读系统横向 + 纵向断点（util/layoutBreakpoint.isSplitByBreakpoint）——只看宽的话
  // 手机一转横屏就被当成平板（#125）。
  @StorageProp('screenHeightVp') screenH: number = 780;
  // 系统断点（util/layoutBreakpoint）：分栏判据读它，不再按窗口宽高自己算。
  @StorageProp(KEY_WIDTH_BREAKPOINT) @Watch('onFoldLayoutChanged') widthBp: number = WIDTH_BP_SM;
  @StorageProp(KEY_HEIGHT_BREAKPOINT) @Watch('onFoldLayoutChanged') heightBp: number = HEIGHT_BP_LG;
  @StorageProp(KEY_WINDOW_PORTRAIT) @Watch('onFoldLayoutChanged') windowPortrait: boolean = true;
  private firstVisibleContactIdx: number = 0;
  private foldRestoreTimer: number = -1;
  @State private contactsScrolledDown: boolean = false;
  @State private holdingLeftHand: boolean = false;
  private holdingHand: ChatHoldingHand = new ChatHoldingHand((left: boolean): void => {
    this.holdingLeftHand = left;
  });

  private onFoldLayoutChanged(): void {
    const idx: number = computeListRestoreIndex(this.firstVisibleContactIdx, this.orderedContacts.length, 0);
    if (idx < 0) {
      return;
    }
    if (this.foldRestoreTimer !== -1) {
      clearTimeout(this.foldRestoreTimer);
    }
    this.foldRestoreTimer = setTimeout((): void => {
      this.foldRestoreTimer = -1;
      const target: number = computeListRestoreIndex(this.firstVisibleContactIdx, this.orderedContacts.length, 0);
      if (target >= 0) {
        this.contactsScroller.scrollToIndex(target, false, ScrollAlign.START);
      }
    }, 48);
  }
  // 平板分栏下记住的左栏宽度（issue #106），见 util/splitNavWidth。
  @StorageProp(KEY_SPLIT_NAV_WIDTH) private savedNavW: number = 0;
  // 左栏壳（分栏时铺在会话列表栏里，见 util/leftPaneState）：同一份内容、另一副
  // 壳——不注册页签级栈、不写 NAV_BAR 显隐键、行点击交给页签去接。
  @Prop paneMode: boolean = false;
  @State @Watch('onContactListInputChanged') contacts: ContactItem[] = [];
  @State loading: boolean = true;
  @State loadError: string = '';
  @State @Watch('onContactListInputChanged') query: string = '';
  @State @Watch('onContactListInputChanged') remoteUsers: ContactItem[] = [];
  @State remoteLoading: boolean = false;
  @State private titleBarWidthVp: number = 0;
  @State private visibleCount: number = 0;
  @State pressedContactId: number = 0;
  @State focusedContactId: number = 0;
  @State openingContactId: number = 0;
  @State deletingContactId: number = 0;
  // 正在消散的那一行：id + 强度。DissolveDeleteEffect 只认「这一行」，所以强度
  // 单独放一份，没被删的行拿到 0（见 listCard 里的接线）。
  @State private deleteLeavingId: number = 0;
  @State private deleteLeavingStrength: number = 0;
  @StorageProp(KEY_POWER_ACTIVE) powerSaving: boolean = false;
  @StorageProp(KEY_POWER_PARTICLES) particlesEnabled: boolean = true;
  @State contextMenuShown: boolean = false;
  @State menuContactId: number = 0;
  @State menuContactName: string = '';
  @State skeletonBright: boolean = false;
  @State addContactSheetOpen: boolean = false;
  @State addFirstName: string = '';
  @State addLastName: string = '';
  @State addPhone: string = '';
  @State addContactError: string = '';
  @State addContactSaving: boolean = false;
  private store: ContactsStore | null = null;
  private unsub: (() => void) | null = null;
  private searchTimer: number = -1;
  private searchSequence: number = 0;
  private remoteUsersQuery: string = '';
  private actionUnlockTimer: number = -1;
  private actionNavigationLocked: boolean = false;
  private chatOpenSequence: number = 0;
  private deleteSequence: number = 0;
  // 删除走的是会话列表那套「先等消散、再提交请求、失败复原」的通道
  // （util/confirmedChatRemoval + DissolveDeleteEffect），联系人页自己不再写一份。
  private contactRemoval: ConfirmedChatRemoval = new ConfirmedChatRemoval();
  private contactLeaveUnsub: (() => void) | null = null;
  // 对话框弹着 / 消散进行中的同步闸。deletingContactId 是给行看的状态，晚一步再置。
  private deleteInFlight: boolean = false;
  private addContactSequence: number = 0;
  private skeletonTimer: number = -1;
  private contactPressActive: boolean = false;
  // 按住 / 菜单期间被推迟的列表输入变化（见 onContactListInputChanged）。
  private listInputDirty: boolean = false;
  // 长按菜单对应的联系人，开菜单时记下、菜单收起时**不清**（见 confirmDeleteContact）。
  private deleteTargetId: number = 0;
  private deleteTargetName: string = '';
  private contactPressId: number = 0;
  private contactPressIndex: number = -1;
  private contactPressVersion: string = '';
  private contactPressConsumedByMenu: boolean = false;
  private pendingContacts: ContactItem[] | null = null;
  private pendingLoading: boolean = false;
  private pendingLoadError: string = '';

  // **常态不设 backgroundColor**：底色由上面的 overlayGlassFill 决定，
  // 这里再刷一次透明就把那层玻璃盖掉了（和首页 actionNormalStyle 一致）。
  @Styles
  topActionNormalStyle() {
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  topActionPressedStyle() {
    .backgroundColor($r('app.color.surface_alt'))
    .opacity(0.76)
    .scale({ x: 0.92, y: 0.92 })
  }

  @Styles
  retryNormalStyle() {
    .backgroundColor($r('app.color.selected_pill'))
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  retryPressedStyle() {
    .backgroundColor($r('app.color.selected_pill'))
    .opacity(0.72)
    .scale({ x: 0.96, y: 0.96 })
  }


  aboutToAppear(): void {
    // 左栏壳：栈与 NAV_BAR 键都是页签级的东西，壳里不该有第二份（注册进去会
    // 把 profileNav 的目的地推到一个看不见的栈上）。只做数据加载。
    if (this.paneMode) {
      this.releaseActionLock();
      this.bindContactsStore();
      return;
    }
    // 全局注册表取栈：与聊天/设置两个页签同构。本页目前只有一个入口
    // （openContact），但注册进去之后 profileNav 才能按 tab 参数推进来，
    // 也才有可能在页面之外触发（将来的「联系人」深链）。
    registerStack('contacts', this.contactsStack as NavStackLike);
    // 栈没注册时被挂起的跳转（冷启动点通知、登录前的深链）在这里放出去。
    // **延一拍**：官方明确"不建议在 aboutToAppear 中操作栈，此时页面还未构建
    // 完成"，而这里正是 aboutToAppear。见 util/pendingNav 的事故说明。
    setTimeout((): void => { flushPendingNavs('contacts', this.contactsStack as NavStackLike); }, 0);

    AppStorage.setOrCreate<boolean>(CONTACTS_NAV_BAR_VISIBLE_KEY, false);
    this.releaseActionLock();
    this.bindContactsStore();
  }

  private bindContactsStore(): void {
    const store = new ContactsStore(getTdClient());
    this.store = store;
    this.unsub = store.subscribe(() => {
      this.applyContacts(store.contacts, store.loading, store.errorMessage);
    });
    store.open();
    this.onContactListInputChanged();
  }

  // 夜间模式切换：右栏空态要整棵重建，见字段处的说明。
  private onAppDarkChanged(): void {
    this.splitPlaceholder.invalidate();
  }

  aboutToDisappear(): void {
    if (this.foldRestoreTimer !== -1) {
      clearTimeout(this.foldRestoreTimer);
      this.foldRestoreTimer = -1;
    }
    this.holdingHand.dispose();
    unregisterStack('contacts', this.contactsStack as NavStackLike);
    // 壳里不动页签级显隐键：本壳与页签实例可能同时存在，写 false 会把页签那
    // 一页的 NAV_BAR 状态（dock 宽度跟着它）弄坏。
    if (!this.paneMode) {
      AppStorage.setOrCreate<boolean>(CONTACTS_NAV_BAR_VISIBLE_KEY, false);
    }
    this.alphabet.clear();
    this.orderedContacts = [];
    // ComponentContent 是脱离组件树管理的节点实体，得自己释放。
    this.splitPlaceholder.dispose();
    this.stopSkeletonPulse();
    this.releaseActionLock();
    this.pressedContactId = 0;
    this.openingContactId = 0;
    this.deletingContactId = 0;
    this.addContactSheetOpen = false;
    this.addContactSaving = false;
    this.contextMenuShown = false;
    this.menuContactId = 0;
    this.contactPressActive = false;
    this.pendingContacts = null;
    this.listInputDirty = false;
    this.chatOpenSequence++;
    this.deleteSequence++;
    this.deleteInFlight = false;
    this.detachContactLeaving();
    this.addContactSequence++;
    this.searchSequence++;
    this.remoteUsersQuery = '';
    this.remoteLoading = false;
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    if (this.unsub !== null) { this.unsub(); this.unsub = null; }
    if (this.store !== null) { this.store.close(); this.store = null; }
  }

  private onQueryChanged(value: string): void {
    this.query = value;
    this.scheduleRemoteSearch(value, SEARCH_DELAY_MS);
  }

  private normalizedRemoteQuery(value: string): string {
    return value.trim().replace(/^@/, '').toLowerCase();
  }

  private scheduleRemoteSearch(value: string, delayMs: number): void {
    const sequence = ++this.searchSequence;
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    const normalized = this.normalizedRemoteQuery(value);
    if (normalized !== this.remoteUsersQuery) {
      this.remoteUsersQuery = '';
      if (this.remoteUsers.length > 0) {
        this.remoteUsers = [];
      }
    }
    if (normalized.length < 2) {
      this.remoteUsersQuery = '';
      this.remoteUsers = [];
      this.remoteLoading = false;
      return;
    }
    this.remoteLoading = true;
    const run = (): void => {
      this.searchTimer = -1;
      searchPublicUsers(getTdClient(), value).then((users: ContactItem[]): void => {
        if (sequence !== this.searchSequence ||
          normalized !== this.normalizedRemoteQuery(this.query)) {
          return;
        }
        this.remoteUsersQuery = normalized;
        this.remoteUsers = users;
        this.remoteLoading = false;
      }).catch((error: TdError): void => {
        if (sequence !== this.searchSequence) {
          return;
        }
        logW(`ContactsPage.searchPublicUsers failed: ${error.message}`);
        this.remoteUsersQuery = '';
        this.remoteUsers = [];
        this.remoteLoading = false;
      });
    };
    if (delayMs <= 0) {
      run();
    } else {
      this.searchTimer = setTimeout(run, delayMs);
    }
  }

  private submitSearch(): void {
    if (this.query.trim().replace(/^@/, '').length < 2) {
      return;
    }
    this.scheduleRemoteSearch(this.query, 0);
  }

  private clearSearch(): void {
    this.onQueryChanged('');
  }

  private startSkeletonPulse(): void {
    if (this.skeletonTimer !== -1 ||
      powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 1) === 0) {
      return;
    }
    this.skeletonTimer = setInterval((): void => {
      this.skeletonBright = !this.skeletonBright;
    }, 680);
  }

  private stopSkeletonPulse(): void {
    if (this.skeletonTimer !== -1) {
      clearInterval(this.skeletonTimer);
      this.skeletonTimer = -1;
    }
    this.skeletonBright = false;
  }

  private applyContacts(next: ContactItem[], nextLoading: boolean, nextError: string): void {
    // 手指按在行上时也先攒着：在线状态每 500ms 合批刷新一次、会整表按最近上线重排，
    // 而长按判定也是 500ms——按住期间有人上线，被按的行就挪位 / 重建，长按校验失败
    // 直接丢掉（「长按不好使」）。抬手（endContactPress）或菜单关掉时再一次性落地。
    if (this.contextMenuShown || this.contactPressActive) {
      this.pendingContacts = next;
      this.pendingLoading = nextLoading;
      this.pendingLoadError = nextError;
      return;
    }
    if (nextLoading && next.length === 0) {
      this.startSkeletonPulse();
    } else {
      this.stopSkeletonPulse();
    }
    // 换数据不再包进 animateTo：列表走 LazyForEach 之后，一次重排（有人上线挪到最前）
    // 在动画上下文里做，等于让整张列表的可视行一起进动画布局。几张状态卡片之间的切换
    // 各自带着 transition，淡入淡出不受影响。
    this.contacts = next;
    this.loading = nextLoading;
    this.loadError = nextError;
  }

  private flushPendingContacts(): void {
    const pending = this.pendingContacts;
    if (pending === null) {
      return;
    }
    const loading = this.pendingLoading;
    const error = this.pendingLoadError;
    this.pendingContacts = null;
    this.applyContacts(pending, loading, error);
  }

  private retryContacts(): void {
    if (this.store !== null && !this.loading) {
      this.store.reload();
    }
  }

  private openAddContactSheet(): void {
    if (this.contextMenuShown || this.addContactSaving) {
      return;
    }
    this.addFirstName = '';
    this.addLastName = '';
    this.addPhone = '';
    this.addContactError = '';
    this.addContactSheetOpen = true;
  }

  private phoneDigits(value: string): string {
    let digits = '';
    for (let index = 0; index < value.length; index++) {
      const code = value.charCodeAt(index);
      if (code >= 48 && code <= 57) {
        digits += value.charAt(index);
      }
    }
    return digits;
  }

  // 归类在 util/contactAddError（纯函数，带单测），这里只负责翻成文案。
  private contactErrorText(kind: string): string {
    if (kind === CONTACT_ERR_BAD_PHONE) {
      return str('ct_bad_phone');
    }
    if (kind === CONTACT_ERR_NO_USER) {
      return str('ct_no_user');
    }
    if (kind === CONTACT_ERR_NETWORK) {
      return str('network_failed_retry');
    }
    return str('ct_add_failed');
  }

  private finishContactAdded(sequence: number, name: string): void {
    if (sequence !== this.addContactSequence) {
      return;
    }
    this.addContactSaving = false;
    this.addContactSheetOpen = false;
    showToast(str('ct_added', name), 1800);
    if (this.store !== null) {
      this.store.reload();
    }
  }

  private failContactAdd(sequence: number, kind: string): void {
    if (sequence !== this.addContactSequence) {
      return;
    }
    this.addContactSaving = false;
    this.addContactError = this.contactErrorText(kind);
  }

  // 每一步失败的统一出口：能换条路就换，不能就报错收工。
  //
  // 日志带上 code——原来只记 message，2026-10-30 查「无法添加联系人，请重试」
  // 时手上什么错误码都没有，只能回头改代码加日志。
  private nextContactStep(error: TdError, step: string, sequence: number, next: () => void): void {
    if (sequence !== this.addContactSequence) {
      return;
    }
    const kind: string = contactAddErrorKind(error.message);
    logE(`ContactsPage.${step} failed(code=${error.code}) kind=${kind}`);
    if (contactErrorRecoverable(kind)) {
      next();
      return;
    }
    this.failContactAdd(sequence, kind);
  }

  private submitNewContact(): void {
    if (this.addContactSaving) {
      return;
    }
    const firstName: string = this.addFirstName.trim();
    const lastName: string = this.addLastName.trim();
    const phone: string = this.phoneDigits(this.addPhone);
    if (firstName === '') {
      this.addContactError = str('ct_enter_first_name');
      return;
    }
    if (phone.length < 6 || phone.length > 15) {
      this.addContactError = str('ct_enter_phone');
      return;
    }
    this.addContactError = '';
    this.addContactSaving = true;
    const sequence: number = ++this.addContactSequence;
    const name: string = firstName + (lastName !== '' ? ' ' + lastName : '');
    this.stepSearchUser(phone, firstName, lastName, name, sequence);
  }

  // 加号码到联系人：三步，一步比一步兜底。
  //
  //   1. searchUserByPhoneNumber  —— 按号码把人找回来
  //   2. addContact(user_id)      —— 拿着找到的 id 再加
  //   3. importContacts           —— 交给服务器按号码导入（官方客户端同款路径）
  //
  // 【为什么不是原来那一步】原来直接 addContact(user_id=0, phone)，等于把"按号码
  // 解析用户"整个甩给 TDLib；解析不到就报 400 User not found，而这条路一层兜底
  // 都没有。ProfilePage 早就踩过同一个坑（那边注释写着），这里照那边的做法补齐。
  // 第 3 步返回的 user_ids[0] > 0 才算真的加上了——为 0 表示服务器解析不到这个人
  // （对方隐私设置或号码没注册），此时该说"未找到使用此号码的用户"。
  private stepSearchUser(phone: string, first: string, last: string, name: string,
    sequence: number): void {
    const lookup: TdRequest = searchUserByPhoneNumberRequest(phone);
    getTdClient().send(lookup, 10000).then((user: TdObject): void => {
      if (sequence !== this.addContactSequence) {
        return;
      }
      const foundId: number | undefined = user['id'] as number | undefined;
      if (foundId === undefined || foundId <= 0) {
        this.stepImportContacts(phone, first, last, name, sequence);
        return;
      }
      this.stepAddKnownUser(phone, first, last, name, sequence, foundId);
    }).catch((error: TdError): void => {
      this.nextContactStep(error, 'searchUserByPhoneNumber', sequence,
        (): void => this.stepImportContacts(phone, first, last, name, sequence));
    });
  }

  private stepAddKnownUser(phone: string, first: string, last: string, name: string,
    sequence: number, userId: number): void {
    const request: TdRequest = addContactRequest(userId, phone, first, last);
    getTdClient().send(request, 10000).then((): void => {
      this.finishContactAdded(sequence, name);
    }).catch((error: TdError): void => {
      this.nextContactStep(error, 'addContact', sequence,
        (): void => this.stepImportContacts(phone, first, last, name, sequence));
    });
  }

  private stepImportContacts(phone: string, first: string, last: string, name: string,
    sequence: number): void {
    const request: TdRequest = importContactsRequest(phone, first, last);
    getTdClient().send(request, 15000).then((result: TdObject): void => {
      if (sequence !== this.addContactSequence) {
        return;
      }
      const userIds: number[] = (result['user_ids'] as number[] | undefined) ?? [];
      if (userIds.length > 0 && userIds[0] > 0) {
        this.finishContactAdded(sequence, name);
        return;
      }
      this.failContactAdd(sequence, CONTACT_ERR_NO_USER);
    }).catch((error: TdError): void => {
      if (sequence !== this.addContactSequence) {
        return;
      }
      logE(`ContactsPage.importContacts failed(code=${error.code}): ${error.message}`);
      this.failContactAdd(sequence, contactAddErrorKind(error.message));
    });
  }

  private releaseActionLock(): void {
    if (this.actionUnlockTimer !== -1) {
      clearTimeout(this.actionUnlockTimer);
      this.actionUnlockTimer = -1;
    }
    this.actionNavigationLocked = false;
  }

  private openRecentCalls(): void {
    if (this.actionNavigationLocked) {
      return;
    }
    this.actionNavigationLocked = true;
    // Guard the current page against a rapid double tap. The lock is also
    // released when this page disappears, so returning never leaves it stuck.
    this.actionUnlockTimer = setTimeout((): void => {
      this.actionUnlockTimer = -1;
      this.actionNavigationLocked = false;
    }, 500);
    this.getUIContext().getRouter().pushUrl({ url: 'pages/main/CallsPage' }).catch((error: Error): void => {
      logE(`ContactsPage.openRecentCalls failed: ${error.message}`);
      this.releaseActionLock();
    });
  }

  // 分栏的三个宽度。算法在 util/splitMetrics.ets（含 40% 上限、拖拽行程、
  // 与 minContentWidth 不打架三条约束的推导），这里只把当前窗口宽喂进去。
  // 与聊天/设置两个页签用的是同一组函数：三个页签的左栏静息宽度因此一致，
  // dock 在页签之间切换时不会跳一下。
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
    return this.splitPlaceholder.content(this.getUIContext(), wrapBuilder(contactsSplitPlaceholder));
  }

  // 点一个联系人。**按断点分流**，这是本页在平板上的核心行为差异：
  //
  //   单栏（手机、手机横屏）→ openChatWith()，直接开会话。
  //     与改造前**逐字相同**——它调的就是那个一个字没动的 openChatWith()。
  //   分栏（平板、折叠屏展开）→ 右栏开 ProfilePage，页内「发消息」再开会话。
  //     右栏放资料页符合官方《多设备即时通讯界面》范例（通讯录页 lg 断点的
  //     右栏就是联系人主页）。
  //
  // 为什么不统一成「都开资料页」：手机是单栏、右栏根本不存在，推 ProfilePage
  // 就是整页替换——用户点联系人会看到资料页而不是会话，要多点一次才能发消息。
  // 那是手机端的行为变更。官方《一次开发多端部署》4.2.1 明确认可按断点做差异化
  // 交互，所以这里是分流而不是取其一。
  //
  // 判据见 util/layoutBreakpoint.isSplitByBreakpoint（系统横向 + 纵向断点）。
  //
  // 【这里原先写的是"和 HdsNavigation 内部 NavigationMode.Auto 用的是同一条线"，
  // 那句话是错的，2026-08-22 手机模拟器上被推翻】440vp 的窗口 Auto 照样进分栏。
  // 现在 build() 里显式给了 .mode()，两边真的同源了——但同源的原因是我们自己
  // 把它钉死，不是 Auto 恰好也这么想。
  //
  // screenW 是**窗口宽**
  // 不是屏幕宽（AppStorage 'screenWidthVp'，见字段处的注释），分屏/悬浮窗下才不会
  // 与组件实际的单双栏状态相反。
  private openContact(contact: ContactItem): void {
    if (this.query.trim() !== '' && this.findLocalContact(contact.id) === undefined &&
      this.remoteUsersQuery !== this.normalizedRemoteQuery(this.query)) {
      return;
    }
    if (!isSplitByBreakpoint(this.widthBp, this.heightBp, this.forceSingleColumn, this.windowPortrait)) {
      this.openChatWith(contact.id);
      return;
    }
    // 与 openChatWith 同一道闸：正在开会话或正在删联系人时不接受新的点击。
    // 复制而不是共用，是因为 openChatWith 的函数体必须保持一个字不动。
    if (this.openingContactId !== 0 || this.deletingContactId !== 0) {
      return;
    }
    // 资料页只吃 userId，没有 createPrivateChat 那一步异步——所以既不需要
    // openingContactId 的 spinner，也不需要 chatOpenSequence 的乱序保护。
    // 左栏壳下**不能 closeLeftPane()**：右栏是会话栈上的一次原地替换，
    // 左栏本来就该停在联系人列表（和设置子项同一条规则）。收掉左栏的后果是
    // 左栏变成会话列表——用户看到的就是「点开一个联系人，页面自己跳到聊天」。
    const params: Record<string, Object> = { 'userId': contact.id };
    if (this.paneMode) {
      // 左栏壳：右栏只有会话栈这一份，资料页替换上去。不传 'contacts'——那条
      // 路会把目的地推进联系人页签的栈，而分栏下没有第二个右栏可放它。
      navigateToProfileInRightPane(params);
      return;
    }
    // 页签本体（窄屏/单栏）：仍按 'navbar' 语义清栈，连点两个联系人是替换右栏，
    // 不是叠第二层。
    navigateToProfile(params, 'contacts');
  }

  // Ensure the private chat exists (TDLib may not have it loaded yet), then
  // navigate into it — same pattern as ProfilePage.sendMessage.
  private openChatWith(userId: number): void {
    if (this.openingContactId !== 0 || this.deletingContactId !== 0) {
      return;
    }
    const sequence = ++this.chatOpenSequence;
    this.openingContactId = userId;
    const req: TdRequest = { '@type': 'createPrivateChat' };
    req['user_id'] = userId;
    req['force'] = false;
    getTdClient().send(req, 8000).then((chat: TdObject): void => {
      if (sequence !== this.chatOpenSequence) {
        return;
      }
      this.openingContactId = 0;
      const id = chat['id'] as number | undefined;
      if (id !== undefined) {
        const params: Record<string, Object> = { 'chatId': id };
        navigateToChat(params).catch(logChatNavFailure);
      }
    }).catch((e: TdError): void => {
      if (sequence !== this.chatOpenSequence) {
        return;
      }
      this.openingContactId = 0;
      logE(`ContactsPage.createPrivateChat failed: ${e.message}`);
      showToast($r('app.string.open_chat_failed'), 1800);
    });
  }

  private contactVersion(contact: ContactItem): string {
    return `${contact.id}_${contact.avatarPath}_${contact.name}_${contact.statusText}_${contact.online ? 1 : 0}`;
  }

  private contactListVersion(contact: ContactItem): string {
    const heading: string = this.query.trim() === '' ? this.alphabet.heading(contact.id) : '';
    const firstMark: string = heading !== '' && this.isFirstLetterGroup(heading) ? '1' : '0';
    return `${this.contactVersion(contact)}_${heading}_${firstMark}`;
  }

  private isFirstLetterGroup(heading: string): boolean {
    return heading !== '' && this.alphabet.positions.length > 0 && this.alphabet.positions[0].letter === heading;
  }

  private contactCountLabel(count: number): string {
    void this.langEpoch;
    return plural('ct_result_count', count, count);
  }

  private compactTitleBar(): boolean {
    return this.titleBarWidthVp > 0 && this.titleBarWidthVp < 280;
  }

  private findLocalContact(userId: number): ContactItem | undefined {
    return this.contacts.find((item: ContactItem): boolean => item.id === userId);
  }

  private visibleContactIndex(userId: number): number {
    return this.filtered().findIndex((contact: ContactItem): boolean => contact.id === userId);
  }

  private beginContactPress(contact: ContactItem): void {
    // 菜单真开着时有模态遮罩，手指碰不到行。能在这里收到按下，说明菜单早就不在了，
    // 只是 onDisappear 没来（宿主行在菜单开着时被重建等），标记卡成 true 会把行点击、
    // 添加按钮和列表滚动一起锁死（「按钮不好使」）。就地复位。
    if (this.contextMenuShown) {
      this.onContactMenuDisappear();
    }
    const local = this.findLocalContact(contact.id);
    this.contactPressConsumedByMenu = false;
    this.contactPressActive = local !== undefined && this.deletingContactId === 0;
    this.contactPressId = contact.id;
    this.contactPressIndex = this.visibleContactIndex(contact.id);
    this.contactPressVersion = local !== undefined ? this.contactVersion(local) : '';
  }

  private endContactPress(): void {
    if (!this.contactPressActive) {
      return;
    }
    this.contactPressActive = false;
    this.flushDeferredListUpdates();
  }

  // 按住 / 菜单期间攒下的联系人数据与列表输入，在松手或菜单关掉后一次落地。
  private flushDeferredListUpdates(): void {
    if (this.contextMenuShown || this.contactPressActive) {
      return;
    }
    this.flushPendingContacts();
    if (this.listInputDirty) {
      this.listInputDirty = false;
      this.onContactListInputChanged();
    }
  }

  // 按压态的 110ms 过渡。原来是行上常驻的 .animation()；行抽成复用组件后不再挂它
  // （复用时每换一次数据都会被同步冲刷，见 ContactRowView 的说明），改在按压态真正
  // 变化的那一刻驱动一次。
  private setPressedContact(id: number): void {
    if (this.pressedContactId === id) {
      return;
    }
    this.getUIContext().animateTo({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 110),
      curve: Curve.EaseOut
    }, (): void => {
      this.pressedContactId = id;
    });
  }

  private openContactMenuIfCurrent(contact: ContactItem): void {
    const current = this.findLocalContact(contact.id);
    const unchanged = this.contactPressActive
      && this.contactPressId === contact.id
      && current !== undefined
      && this.contactVersion(current) === this.contactPressVersion
      && this.visibleContactIndex(contact.id) === this.contactPressIndex;
    this.contactPressActive = false;
    this.pressedContactId = 0;
    if (!unchanged) {
      // A status/avatar/search refresh moved or rebuilt the row while the
      // recognizer was waiting. Ignore this hold instead of lifting stale UI.
      this.flushDeferredListUpdates();
      return;
    }
    this.contactPressConsumedByMenu = true;
    this.menuContactId = contact.id;
    this.menuContactName = current !== undefined ? current.name : contact.name;
    this.deleteTargetId = this.menuContactId;
    this.deleteTargetName = this.menuContactName;
    this.contextMenuShown = true;
  }

  private openContactMenuByMouse(contact: ContactItem): void {
    const current = this.findLocalContact(contact.id);
    this.contactPressActive = false;
    this.pressedContactId = 0;
    if (current === undefined || this.deletingContactId !== 0) {
      this.contactPressConsumedByMenu = false;
      return;
    }
    this.contactPressConsumedByMenu = true;
    this.menuContactId = current.id;
    this.menuContactName = current.name;
    this.deleteTargetId = this.menuContactId;
    this.deleteTargetName = this.menuContactName;
    this.contextMenuShown = true;
  }

  private onContactMenuDisappear(): void {
    this.contextMenuShown = false;
    this.menuContactId = 0;
    this.menuContactName = '';
    this.pressedContactId = 0;
    this.contactPressActive = false;
    this.flushDeferredListUpdates();
  }

  private confirmDeleteContact(): void {
    // 读开菜单时另存的那一份，不读 menuContactId：点菜单项时菜单同时收起，
    // onDisappear 可能先于这里的 onClick 跑完并把 menuContactId 清零，删除就静默没了。
    const userId = this.deleteTargetId;
    const name = this.deleteTargetName;
    if (userId <= 0 || name === '' || this.findLocalContact(userId) === undefined) {
      return;
    }
    // 走 showMenuDialog：菜单收起过程中直接调全局 promptAction.showDialog 会静默
    // 挂死（详见面数见 pages/common/menuDialog），界面上连确认框都不会出现。
    showMenuDialog(this.getUIContext(), {
      title: $r('app.string.ct_delete'),
      message: str('ct_delete_confirm', name),
      buttons: [
        { text: $r('app.string.cancel'), color: COLOR_TEXT_SECONDARY as string },
        { text: $r('app.string.delete'), color: '#E64646' }
      ]
    }, 'ContactsPage.deleteContact', (index: number): void => {
      if (index === 1) {
        this.deleteContact(userId, name);
      }
    });
  }

  // 确认删除：先让这一行消散（与会话列表同一套粒子），动画结束再提交请求；
  // 请求失败把行复原并提示，不留一个已经"看上去没了"却还在的联系人。
  private deleteContact(userId: number, name: string): void {
    if (this.store === null || this.deleteInFlight || this.findLocalContact(userId) === undefined) {
      return;
    }
    const store = this.store;
    const sequence = this.deleteSequence;
    this.deleteInFlight = true;
    this.attachContactLeaving(userId);
    const animate: boolean = !this.powerSaving && this.particlesEnabled &&
      powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 550) > 0;
    this.contactRemoval.perform(userId, animate,
      (): boolean => this.store === store && this.deleteSequence === sequence,
      (): Promise<boolean> => {
        this.deletingContactId = userId;
        return store.removeContact(userId).then((): boolean => true).catch((error: TdError): boolean => {
          logE(`ContactsPage.removeContact failed(code=${error.code}): ${error.message}`);
          return false;
        });
      })
      .then((success: boolean): void => {
        if (sequence !== this.deleteSequence) {
          return;
        }
        this.finishContactDelete(userId, name, success);
      })
      .catch((error: Object): void => {
        if (sequence !== this.deleteSequence) {
          return;
        }
        logE(`ContactsPage.deleteContact failed: ${JSON.stringify(error)}`);
        this.finishContactDelete(userId, name, false);
      });
  }

  private finishContactDelete(userId: number, name: string, success: boolean): void {
    this.deleteInFlight = false;
    this.deletingContactId = 0;
    // 失败时通道已经把 leaving 撤掉（行复原），这里只需断开订阅。
    this.detachContactLeaving();
    showToast(success ? str('ct_deleted', name) : $r('app.string.ct_delete_failed'), success ? 1600 : 1800);
  }

  // 订阅这一行的消散强度。必须在 perform 之前挂上：通道只等「有订阅者」的行，
  // 没订阅等于没挂载，play() 会直接返回、动画一步都不走。
  private attachContactLeaving(userId: number): void {
    this.detachContactLeaving();
    this.deleteLeavingId = userId;
    this.contactLeaveUnsub = this.contactRemoval.channel.subscribe(userId,
      (strength: number): void => { this.deleteLeavingStrength = strength; });
  }

  private detachContactLeaving(): void {
    if (this.contactLeaveUnsub !== null) {
      this.contactLeaveUnsub();
      this.contactLeaveUnsub = null;
    }
    this.deleteLeavingStrength = 0;
    this.deleteLeavingId = 0;
  }

  private filtered(): ContactItem[] {
    const q = this.query.trim().toLowerCase();
    if (q === '') {
      return this.orderedContacts;
    }
    const localQuery = q.replace(/^@/, '');
    const result = this.orderedContacts.filter((c: ContactItem): boolean =>
      c.name.toLowerCase().includes(localQuery) ||
        c.statusText.toLowerCase().includes(q)
    );
    const normalized = this.normalizedRemoteQuery(this.query);
    if (normalized.length >= 2 && this.remoteUsersQuery === normalized) {
      for (const user of this.remoteUsers) {
        if (!result.some((item: ContactItem): boolean => item.id === user.id)) {
          result.push(user);
        }
      }
    }
    return result;
  }

  // 联系人 / 搜索词 / 全网搜索结果任一变化：把「当下要显示的那一份」交给 LazyForEach。
  // key 用 contactVersion——与长按菜单的版本校验同一份签名，内容变了才会发 CHANGE。
  private onContactListInputChanged(): void {
    // 全网搜索结果可能在按住 / 菜单开着时到达：此刻换数据源会重建被按的行（菜单的
    // 宿主），onDisappear 就可能不来。记一笔，松手 / 关菜单后再换。
    if (this.contextMenuShown || this.contactPressActive) {
      this.listInputDirty = true;
      return;
    }
    this.orderedContacts = this.alphabet.sort(this.contacts);
    const list: ContactItem[] = this.filtered();
    this.visibleCount = list.length;
    this.contactsData.update(list,
      list.map((c: ContactItem): string => `${c.id}`),
      list.map((c: ContactItem): string => this.contactListVersion(c)));
  }

  @Builder
  searchBox() {
    ContactsSearchBar({
      query: this.query,
      remoteLoading: this.remoteLoading,
      accentColor: this.accent(),
      onQueryChange: (v: string): void => { this.onQueryChanged(v); },
      onSubmitSearch: (): void => { this.submitSearch(); },
      onClearSearch: (): void => { this.clearSearch(); }
    });
  }

  @Builder
  contactContextMenu() {
    Menu() {
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.trash')).fontColor([$r('app.color.home_draft_text')]),
        content: $r('app.string.ct_delete')
      })
        .contentFontColor($r('app.color.home_draft_text'))
        .onClick((): void => { this.confirmDeleteContact(); });
    }
  }

  @Builder
  skeletonRow(index: number) {
    Row({ space: 14 }) {
      Row()
        .width(48)
        .height(48)
        .borderRadius(16)
        .backgroundColor($r('app.color.surface_alt'));
      Column({ space: 8 }) {
        Rect({ width: index % 2 === 0 ? 142 : 108, height: 13, radius: 6.5 })
          .fill($r('app.color.surface_alt'));
        Rect({ width: index % 3 === 0 ? 196 : 158, height: 10, radius: 5 })
          .fill($r('app.color.surface_alt'));
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);
    }
    .width('100%')
    .height(64)
    .padding({ left: 17, right: 17 });
  }

  @Builder
  loadingCard() {
    Column() {
      Row() {
        Rect({ width: 16, height: 11, radius: 4 })
          .fill($r('app.color.surface_alt'));
      }
      .width('100%')
      .height(28)
      .padding({ left: 17, right: 17, top: 4 })
      .alignItems(VerticalAlign.Center);
      ForEach(SKELETON_ROWS, (index: number): void => {
        this.skeletonRow(index);
      }, (index: number): string => `${index}`);
    }
    .width('100%')
    .margin({ top: 4 })
    .padding({ bottom: 4 })
    .backgroundColor(Color.Transparent)
    .opacity(this.skeletonBright ? 0.56 : 0.92)
    .animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 640),
      curve: Curve.EaseInOut
    })
    .transition(TransitionEffect.OPACITY.animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 160),
      curve: Curve.EaseOut
    }));
  }

  @Builder
  emptyContactsCard() {
    Column({ space: 8 }) {
      Stack({ alignContent: Alignment.Center }) {
        Row()
          .width(58)
          .height(58)
          .borderRadius(58 / 3)
          .backgroundColor($r('app.color.surface_alt'));
        SymbolGlyph($r('sys.symbol.person_2'))
          .fontSize(28)
          .fontColor([COLOR_ICON_SECONDARY]);
      }
      Text($r('app.string.ct_empty'))
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(COLOR_TEXT_PRIMARY);
      Text($r('app.string.ct_empty_sub'))
        .fontSize(13)
        .fontColor($r('app.color.home_preview_text'))
        .textAlign(TextAlign.Center);
    }
    .width('100%')
    .height(190)
    .margin({ top: 12 })
    .justifyContent(FlexAlign.Center)
    .backgroundColor(Color.Transparent)
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.scale({ x: 0.97, y: 0.97 }))
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
        curve: Curve.EaseOut
      }));
  }

  @Builder
  errorContactsCard() {
    Column({ space: 8 }) {
      Stack({ alignContent: Alignment.Center }) {
        Row()
          .width(58)
          .height(58)
          .borderRadius(58 / 3)
          .backgroundColor('#18E64646');
        SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
          .fontSize(28)
          .fontColor(['#E64646']);
      }
      Text(this.loadError !== '' ? this.loadError : $r('app.string.contacts_load_failed'))
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(COLOR_TEXT_PRIMARY);
      Text($r('app.string.ct_service_unavailable'))
        .fontSize(13)
        .fontColor($r('app.color.home_preview_text'));
      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.arrow_clockwise'))
          .fontSize(15)
          .fontColor([this.accent()]);
        Text($r('app.string.settings_reload'))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.accent());
      }
      .height(38)
      .padding({ left: 16, right: 16 })
      .margin({ top: 4 })
      .borderRadius(19)
      .stateStyles({
        normal: this.retryNormalStyle,
        pressed: this.retryPressedStyle
      })
      .accessibilityText($r('app.string.ct_reload_contacts'))
      .onClick((): void => { this.retryContacts(); });
    }
    .width('100%')
    .height(220)
    .margin({ top: 12 })
    .justifyContent(FlexAlign.Center)
    .backgroundColor(Color.Transparent)
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.scale({ x: 0.97, y: 0.97 }))
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
        curve: Curve.EaseOut
      }));
  }

  @Builder
  searchEmptyState() {
    Column({ space: 6 }) {
      SymbolGlyph($r('sys.symbol.magnifyingglass'))
        .fontSize(26)
        .fontColor([COLOR_ICON_SECONDARY]);
      Text($r('app.string.ct_no_results'))
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(COLOR_TEXT_PRIMARY);
      Text($r('app.string.ct_no_results_sub'))
        .fontSize(12)
        .fontColor($r('app.color.home_preview_text'));
    }
    .width('100%')
    .height(116)
    .justifyContent(FlexAlign.Center)
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ y: 6 }))
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 160),
        curve: Curve.EaseOut
      }));
  }

  // 搜索结果标题行：仅在输入检索词时作为首行提示展示，常态直接进入字母分组。
  @Builder
  listCardHeader() {
    Row({ space: 8 }) {
      Text($r('app.string.ct_contacts_and_global'))
        .fontSize(13)
        .fontColor($r('app.color.home_meta_text'))
        .fontWeight(FontWeight.Medium)
        .layoutWeight(1);
      Text(this.remoteLoading
        ? $r('app.string.searching')
        : this.contactCountLabel(this.visibleCount))
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.home_meta_text'));
    }
    .width('100%')
    .height(34)
    .padding({ left: 17, right: 17 })
    .alignItems(VerticalAlign.Center);
  }

  // 联系人列表：透明行连续排列，共用固定面板底色。
  //
  // 原来是 Scroll 里的 Column + ForEach：几千个联系人一次性全建、全排版，每次上下线
  // 更新都整表比对（2026-09-14 用户：「翻联系人列表也很卡，点资料直接去卡死了」）。
  // 现在只建可视区和 cachedCount 那几行，其余滚动时逐帧补建，滚出去的行进复用池。
  //
  // 行内保留头像/文字 padding，外层不再重复填色、描边或添加卡片间距。
  // 点击、按压、长按菜单继续挂在 ListItem 上，避免复用旧闭包。
  @Builder
  listCard() {
    if (this.query.trim() !== '') {
      ListItem() {
        this.listCardHeader();
      }
      .width('100%');
    }
    LazyForEach(this.contactsData, (c: ContactItem) => {
      ListItem() {
        Column() {
          // 字母分组：第二组起先放一条 0.5vp 细分隔线，缩进对齐头像左沿。
          if (this.query.trim() === '' && this.alphabet.heading(c.id) !== '') {
            if (!this.isFirstLetterGroup(this.alphabet.heading(c.id))) {
              Row()
                .width('calc(100% - 34vp)')
                .height(0.5)
                .backgroundColor($r('app.color.home_row_divider'))
                .margin({ left: 17, right: 17, top: 6, bottom: 2 });
            }
            Text(this.alphabet.heading(c.id))
              .fontSize(13.5)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.home_preview_text'))
              .width('100%')
              .height(28)
              .padding({ left: 17, right: 17, top: 4 })
              .textAlign(TextAlign.Start);
          }
          // 删除时这一张卡片整体消散：与会话列表同一套（DissolveDeleteEffect +
          // 页面上的 RowLeaveChannel）。包的是联系人这一行，字母分组标题不跟着碎。
          DissolveDeleteEffect({
            instanceKey: 'contacts',
            rowId: c.id,
            leaving: this.deleteLeavingId === c.id ? this.deleteLeavingStrength : 0,
            channel: this.contactRemoval.channel
          }) {
            ContactRowView({
              contact: c,
              pressed: this.pressedContactId === c.id,
              busy: this.openingContactId === c.id || this.deletingContactId === c.id
            });
          }
        }
        .width('100%');
      }
      .width('100%')
      .border({
        width: this.focusedContactId === c.id ? 1.5 : 0,
        color: this.accent()
      })
      .borderRadius(12)
      .focusable(true)
      .onFocus((): void => { this.focusedContactId = c.id; })
      .onBlur((): void => {
        if (this.focusedContactId === c.id) {
          this.focusedContactId = 0;
        }
      })
      .onKeyEvent((event: KeyEvent): boolean => {
        if (shouldConsumeFocusActivateKeyDown(event.keyCode, Number(event.type))) {
          return true;
        }
        if (isFocusActivateKey(event.keyCode, Number(event.type))) {
          this.openContact(c);
          return true;
        }
        return false;
      })
      .accessibilityText(`${c.name}，${c.statusText}`)
      .onTouch((event: TouchEvent): void => {
        if (event.type === TouchType.Down) {
          this.setPressedContact(c.id);
          this.beginContactPress(c);
        } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
          if (this.pressedContactId === c.id) {
            this.setPressedContact(0);
          }
          this.endContactPress();
        }
      })
      .onClick((): void => {
        this.setPressedContact(0);
        if (this.contactPressConsumedByMenu || this.contextMenuShown) {
          this.contactPressConsumedByMenu = false;
          return;
        }
        this.openContact(c);
      })
      .hoverEffect(HoverEffect.Highlight)
      .onMouse((event: MouseEvent): void => {
        if (isRightClickContextTrigger(event.button === MouseButton.Right, event.action === MouseAction.Release)) {
          event.stopPropagation();
          this.openContactMenuByMouse(c);
        }
      })
      .parallelGesture(
        LongPressGesture({ fingers: 1, repeat: false, duration: CONTACT_LONG_PRESS_MS })
          .onAction((): void => { this.openContactMenuIfCurrent(c); })
          .onActionCancel((): void => { this.endContactPress(); })
      )
      .bindContextMenu(
        this.contextMenuShown && this.menuContactId === c.id,
        this.contactContextMenu,
        {
          preview: MenuPreviewMode.IMAGE,
          previewBorderRadius: CONTACT_CARD_RADIUS - 2,
          previewAnimationOptions: {
            scale: [0.98, 1.035],
            transition: TransitionEffect.OPACITY
              .combine(TransitionEffect.scale({ x: 0.98, y: 0.98 }))
              .animation({
                duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
                curve: Curve.FastOutSlowIn
              })
          },
          borderRadius: 16,
          backgroundColor: Color.Transparent,
          backgroundBlurStyle: containerBlur('menu'),
          systemMaterial: overlayMaterial('menu'),
          transition: TransitionEffect.OPACITY
            .combine(TransitionEffect.scale({ x: 0.96, y: 0.96 }))
            .animation({
              duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
              curve: Curve.FastOutSlowIn
            }),
          mask: {
            color: '#52000000',
            backgroundBlurStyle: BlurStyle.BACKGROUND_THIN
          },
          modalMode: ModalMode.TARGET_WINDOW,
          hapticFeedbackMode: HapticFeedbackMode.AUTO,
          onDisappear: (): void => { this.onContactMenuDisappear(); }
        }
      );
    }, (c: ContactItem, index: number): string =>
      guardKey(this.contactsData.keyTableId, index, this.contactListVersion(c)));
    // 全局搜索中 / 搜不到：在同一共享面板里显示状态行。
    if (this.remoteLoading) {
      ListItem() {
        Row({ space: 8 }) {
          LoadingProgress().width(18).height(18).color(this.accent());
          Text($r('app.string.ct_searching_global')).fontSize(13).fontColor($r('app.color.home_preview_text'));
        }
        .width('100%')
        .height(48)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(Color.Transparent);
      }
      .width('100%');
    } else if (this.query.trim() !== '' && this.visibleCount === 0) {
      ListItem() {
        Column() {
          this.searchEmptyState();
        }
        .width('100%')
        .backgroundColor(Color.Transparent)
        .clip(true);
      }
      .width('100%');
    }
  }

  @Builder
  addContactSheet() {
    Column({ space: 0 }) {
      Row() {
        Column({ space: 2 }) {
          Text($r('app.string.ct_new_contact'))
            .fontSize(21)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY);
          Text($r('app.string.ct_new_contact_sub'))
            .fontSize(13.5)
            .fontColor($r('app.color.home_preview_text'));
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1);
        Row() {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(18)
            .fontColor([COLOR_TEXT_PRIMARY]);
        }
        .width(38)
        .height(38)
        .borderRadius(19)
        .justifyContent(FlexAlign.Center)
        .stateStyles({
          normal: this.topActionNormalStyle,
          pressed: this.topActionPressedStyle
        })
        .enabled(!this.addContactSaving)
        .accessibilityText($r('app.string.ct_close_new_contact'))
        .onClick((): void => { this.addContactSheetOpen = false; });
      }
      .width('100%')
      .height(54)
      .alignItems(VerticalAlign.Center);

      Column({ space: 6 }) {
        Text($r('app.string.ct_name'))
          .width('100%')
          .fontSize(13.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.home_preview_text'))
          .padding({ left: 2 });
        Row({ space: 8 }) {
          TextInput({ text: this.addFirstName, placeholder: $r('app.string.ct_first_name') })
            .layoutWeight(1)
            .height(48)
            .fontSize(15)
            .fontColor(COLOR_TEXT_PRIMARY)
            .placeholderColor($r('app.color.home_meta_text'))
            .caretColor(this.accent())
            .backgroundColor(this.appDark ? $r('app.color.surface_alt') : '#E8EBEC')
            .borderRadius(15)
            .padding({ left: 14, right: 14 })
            .maxLength(64)
            .enabled(!this.addContactSaving)
            .enterKeyType(EnterKeyType.Next)
            .onChange((value: string): void => {
              this.addFirstName = value;
              this.addContactError = '';
            });
          TextInput({ text: this.addLastName, placeholder: $r('app.string.ct_last_name') })
            .layoutWeight(1)
            .height(48)
            .fontSize(15)
            .fontColor(COLOR_TEXT_PRIMARY)
            .placeholderColor($r('app.color.home_meta_text'))
            .caretColor(this.accent())
            .backgroundColor(this.appDark ? $r('app.color.surface_alt') : '#E8EBEC')
            .borderRadius(15)
            .padding({ left: 14, right: 14 })
            .maxLength(64)
            .enabled(!this.addContactSaving)
            .enterKeyType(EnterKeyType.Next)
            .onChange((value: string): void => {
              this.addLastName = value;
              this.addContactError = '';
            });
        }
        .width('100%');
      }
      .width('100%')
      .margin({ top: 14 });

      Column({ space: 6 }) {
        Text($r('app.string.ct_phone'))
          .width('100%')
          .fontSize(13.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.home_preview_text'))
          .padding({ left: 2 });
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.phone'))
            .fontSize(17)
            .fontColor([$r('app.color.home_preview_text')]);
          TextInput({ text: this.addPhone, placeholder: '+86 138 0000 0000' })
            .layoutWeight(1)
            .height(46)
            .fontSize(16)
            .fontColor(COLOR_TEXT_PRIMARY)
            .placeholderColor($r('app.color.home_meta_text'))
            .caretColor(this.accent())
            .backgroundColor(Color.Transparent)
            .padding(0)
            .type(InputType.PhoneNumber)
            .maxLength(24)
            .enabled(!this.addContactSaving)
            .enterKeyType(EnterKeyType.Done)
            .onSubmit((): void => { this.submitNewContact(); })
            .onChange((value: string): void => {
              this.addPhone = value;
              this.addContactError = '';
            });
        }
        .width('100%')
        .height(48)
        .padding({ left: 14, right: 12 })
        .backgroundColor(this.appDark ? $r('app.color.surface_alt') : '#E8EBEC')
        .borderRadius(15)
        .border({
          width: this.addContactError !== '' ? 1 : 0,
          color: this.addContactError !== '' ? '#E64646' : Color.Transparent
        });
      }
      .width('100%')
      .margin({ top: 14 });

      if (this.addContactError !== '') {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
            .fontSize(13)
            .fontColor(['#E64646']);
          Text(this.addContactError)
            .fontSize(12)
            .fontColor('#E64646')
            .layoutWeight(1);
        }
        .width('100%')
        .padding({ left: 4, right: 4, top: 8 })
        .transition(TransitionEffect.OPACITY
          .combine(TransitionEffect.translate({ y: -4 }))
          .animation({
            duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 150),
            curve: Curve.EaseOut
          }));
      }

      Button() {
        Row({ space: 8 }) {
          if (this.addContactSaving) {
            LoadingProgress().width(18).height(18).color(Color.White);
          }
          Text(this.addContactSaving ? $r('app.string.adding') : $r('app.string.ct_add_contact'))
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor(Color.White);
        }
      }
      .width('100%')
      .height(50)
      .margin({ top: 20 })
      .backgroundColor(this.accent())
      .opacity(this.addContactSaving ? 0.72 : 1)
      .borderRadius(25)
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 160),
        curve: Curve.EaseOut
      })
      .enabled(!this.addContactSaving)
      .onClick((): void => { this.submitNewContact(); });
    }
    .width('100%')
    .padding({
      left: 20,
      right: 20,
      top: 6,
      bottom: Math.max(18, this.bottomSafe + 10)
    })
    .backgroundColor(this.cardFill());
  }

  @Builder
  contactsTitle() {
    Row({ space: this.compactTitleBar() ? 6 : 10 }) {
      if (this.compactTitleBar()) {
        Column({ space: 1 }) {
          Text($r('app.string.tab_contacts'))
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
          if (this.loading) {
            Text($r('app.string.refreshing'))
              .fontSize(11.5)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.home_preview_text'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
          } else if (this.query.trim() === '' && this.contacts.length > 0) {
            Text(this.contactCountLabel(this.contacts.length))
              .fontSize(11.5)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.home_preview_text'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1);
      } else {
        Row({ space: 10 }) {
          Text($r('app.string.tab_contacts'))
            .fontSize(26)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(0);
          if (this.loading) {
            Text($r('app.string.refreshing'))
              .fontSize(13.5)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.home_preview_text'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ bottom: 2 })
              .flexShrink(1);
          } else if (this.query.trim() === '' && this.contacts.length > 0) {
            Text(this.contactCountLabel(this.contacts.length))
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.home_preview_text'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ bottom: 2 })
              .flexShrink(1);
          }
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Bottom);
      }
      TopGlassAction({
        actionSize: this.compactTitleBar() ? 38 : TOP_ACTION_SIZE,
        icon: 'sys.symbol.person_badge_plus',
        dark: this.appDark,
        iconColor: COLOR_TEXT_PRIMARY,
        accentColor: this.accent(),
        label: $r('app.string.ct_new_contact'),
        onTap: (): void => { this.openAddContactSheet(); }
      });
      TopGlassAction({
        actionSize: this.compactTitleBar() ? 38 : TOP_ACTION_SIZE,
        icon: 'sys.symbol.phone_arrow_up_right_fill',
        dark: this.appDark,
        iconColor: COLOR_TEXT_PRIMARY,
        accentColor: this.accent(),
        label: $r('app.string.ct_recent_calls'),
        onTap: (): void => { this.openRecentCalls(); }
      });
    }
    .width('100%')
    .constraintSize({ minHeight: TOP_BAR_HEIGHT })
    .padding({
      left: this.compactTitleBar() ? 12 : 17,
      right: (this.compactTitleBar() ? 12 : 17) + this.topBarRightAvoid(),
      top: this.compactTitleBar() ? 6 : 0,
      bottom: this.compactTitleBar() ? 6 : 0
    })
    .alignItems(VerticalAlign.Center)
    .onAreaChange((_old: Area, area: Area): void => {
      const w: number = Number(area.width);
      if (w > 0 && Math.abs(w - this.titleBarWidthVp) > 0.5) {
        this.titleBarWidthVp = w;
      }
    });
  }

  @Builder
  contactsPanelHeader() {
    Column() {
      this.contactsTitle();
      this.searchBox();
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start);
  }

  @Builder
  contactsList() {
    List({ scroller: this.contactsScroller }) {
      if (this.query.trim() === '' && this.loading && this.contacts.length === 0) {
        ListItem() { this.loadingCard(); }.width('100%');
      } else if (this.query.trim() === '' && this.loadError !== '' && this.contacts.length === 0) {
        ListItem() { this.errorContactsCard(); }.width('100%');
      } else if (this.query.trim() === '' && !this.loading && this.contacts.length === 0) {
        ListItem() { this.emptyContactsCard(); }.width('100%');
      } else {
        this.listCard();
      }
    }
    .width('100%').height('100%')
    .alignListItem(ListItemAlign.Center)
    .cachedCount(CONTACT_LIST_CACHED_COUNT, false)
    .contentEndOffset(this.bottomSafe + 88)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .scrollBar(BarState.Off)
    .enableScrollInteraction(!this.contextMenuShown)
    .onScrollIndex((start: number): void => {
      this.firstVisibleContactIdx = start;
      const scrolled: boolean = start > 3;
      if (this.contactsScrolledDown !== scrolled) {
        this.contactsScrolledDown = scrolled;
        this.holdingHand.setActive(scrolled);
      }
    })
    .onAreaChange((_old: Area, area: Area): void => {
      const h: number = Number(area.height);
      if (h > 0 && Math.abs(h - this.contactsViewH) > 0.5) { this.contactsViewH = h; }
    })
    // 单边（只底部）：contactsTitle 常驻在列表之上、列表上沿不在屏幕顶，顶部没有内容
    // 穿到状态栏下，开了只会把标题栏本身糊掉。其余页面都是双边，这里是布局决定的例外。
    .attributeModifier(this.edgeBlur.bind(
      edgeBlurRadiusOf(edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)),
      this.contactsViewH, false,
      edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)))
    .clip(true);
  }

  @Builder
  contactsPaneBody() {
    // 左栏壳：标题、搜索与列表共用连续面板（HomeConversationPanel），对齐分栏会话页。
    Stack({ alignContent: this.holdingLeftHand ? Alignment.BottomStart : Alignment.BottomEnd }) {
      HomeConversationPanel({
        header: (): void => { this.contactsPanelHeader(); },
        content: (): void => { this.contactsList(); }
      })
      .width('100%')
      .height('100%');
      if (this.contactsScrolledDown) {
        this.contactsHoldingFab();
      }
    }
    .width('100%')
    .height('100%');
  }

  // 智感握姿跟随浮钮：下滑联系人列表后出现，自动贴合左右握持手侧，一键回到顶部。
  @Builder
  private contactsHoldingFab() {
    Row() {
      TopGlassAction({
        actionSize: 44,
        icon: 'sys.symbol.chevron_up',
        dark: this.appDark,
        iconColor: COLOR_TEXT_PRIMARY,
        accentColor: this.accent(),
        label: $r('app.string.tab_contacts'),
        onTap: (): void => {
          this.contactsScroller.scrollToIndex(0, true, ScrollAlign.START);
        }
      });
    }
    .margin({
      left: this.holdingLeftHand ? 16 : 0,
      right: this.holdingLeftHand ? 0 : 16,
      bottom: this.bottomSafe + 94
    });
  }

  build() {
    Stack() {
      if (this.paneMode) {
        this.contactsPaneBody();
      } else {
      HdsNavigation(this.contactsStack) {
        Stack({ alignContent: this.holdingLeftHand ? Alignment.BottomStart : Alignment.BottomEnd }) {
          Column() {
            HomeConversationPanel({
              fullBleed: !this.isSplitLayout(),
              topInset: !this.isSplitLayout() ? (this.windowDecorImmersive ? 4 : this.topSafe) : 0,
              matchTopCorners: false,
              matchBottomCorners: false,
              edgeMarginVp: this.isSplitLayout() ? homeCardMarginVp(this.widthBp) : 0,
              header: (): void => { this.contactsPanelHeader(); },
              content: (): void => { this.contactsList(); }
            })
            .width(this.isSplitLayout() ? `calc(100% - ${homeCardMarginVp(this.widthBp) * 2}vp)` : '100%')
            .layoutWeight(1);
          }
          .width('100%').height('100%')
          .padding({
            top: this.isSplitLayout() ? (this.windowDecorImmersive ? 4 : this.topSafe) : 0,
            bottom: this.isSplitLayout() ? homeCardBottomMarginVp(this.widthBp, this.bottomSafe) : 0
          })
          .onAreaChange((_old: Area, area: Area): void => {
            // Dock/split navigation follows the full pane, never the inset panel.
            const w: number = Number(area.width);
            if (w > 0 && AppStorage.get<number>(CONTACTS_NAV_BAR_WIDTH_KEY) !== w) {
              AppStorage.setOrCreate<number>(CONTACTS_NAV_BAR_WIDTH_KEY, w);
              rememberSplitNavWidth(w,
                isSplitByBreakpoint(this.widthBp, this.heightBp, this.forceSingleColumn, this.windowPortrait),
                this.navBarMinWidth(), this.navBarMaxWidth());
            }
          });
          if (this.contactsScrolledDown) {
            this.contactsHoldingFab();
          }
        }
        .width('100%').height('100%');
      }
      .hideTitleBar(true, false)
      .hideBackButton(true)
      //
      // 【这里曾经是 .mode(NavigationMode.Stack)】原注释（保留在下面）说的是：
      // 「强制单栏：HdsNavigation 在宽屏（平板/横屏）会自动进分栏模式，我们只拿
      // 它当标题栏容器、不用 NavDestination——分栏的结果是整页内容挤进左列、
      // 右边一片空白（平板用户报"没法用了"）。」那条止血的前提是"不用
      // NavDestination"，本次改动起联系人页签在平板上会把 ProfilePage 推进右栏
      // （见 openContact），前提不再成立，止血可以拆。聊天/设置两个页签拆的是
      // 同一条。
      // 不显式设 mode：HdsNavigation 默认就是 Auto——窗口 < 600vp 走单栏（手机，
      // 观感与改造前一致，而且手机上本页压根不推目的地），≥600vp 自动分栏
      // （平板，左联系人列表右资料页）。
      // **不能靠 NavigationMode.Auto 自己判断。** 拆掉 .mode(Stack) 那几个 commit
      // 的前提是"Auto 的断点就是 600vp"，2026-08-22 手机模拟器实测推翻了它：
      // 窗口 1320px / density 3 = **440vp**（启动日志 [Layout] 那一行有据），远在
      // 600vp 之下，Auto 照样进了分栏——左栏挤成一条、会话名全没了、dock 揉成
      // 一团压在左下角。手机端被这条默认行为整个毁掉，而平板那台是 API 26、
      // 宽得多，整轮平板验证一次都没暴露。
      //
      // 所以分栏由我们自己说了算：isSplitByBreakpoint 读系统横向 + 纵向断点，
      // 手机横屏（md 宽 + 横向窗口）也判单栏（util/layoutBreakpoint）。
      // 显式给 mode 还有一个好处——分栏与否不再依赖某个 SDK 版本的内部阈值。
      .mode(isSplitByBreakpoint(this.widthBp, this.heightBp, this.forceSingleColumn, this.windowPortrait) ? NavigationMode.Split : NavigationMode.Stack)
      .navBarWidthRange({ minWidth: this.navBarMinWidth(), maxWidth: this.navBarMaxWidth() })
      // 启动时复原上次拖出来的宽度；首次进入时取窗口宽的 40%。
      .navBarWidth(resolveSplitNavWidth(this.savedNavW, this.navBarMinWidth(), this.navBarMaxWidth()))
      // 右栏栈空时的占位。仅分栏模式展示，手机单栏下永不出现。
      .splitPlaceholder(this.placeholderContent())
      .minContentWidth(this.contentMinWidth())

      .onNavBarStateChange((isVisible: boolean): void => {
        AppStorage.setOrCreate<boolean>(CONTACTS_NAV_BAR_VISIBLE_KEY, isVisible);
      })
      .enableDragBar(true)
      // 关掉全模态联动：默认 true 时，bindSheet 一拉起就会触发栈顶
      // HdsNavDestination 的 onHidden。**本页确实有 bindSheet**（build() 末尾那个
      // 「添加联系人」面板，绑在最外层 Stack 上），而右栏此刻很可能正站着
      // ProfilePage——它有 store 订阅和头像放大态，不该因为在左栏拉起一个面板
      // 就以为自己隐藏了。取值与聊天/设置两个页签一致。
      .attributeModifier(SHEET_LIFECYCLE_MODIFIER)
      .bindToScrollable([])
      .width('100%').height('100%');
      }
    }
    .width('100%').height('100%')
    .backgroundColor(mainPageFill(this.appWallpaperOn))
    .bindSheet($$this.addContactSheetOpen, this.addContactSheet(), {
      height: SheetSize.FIT_CONTENT,
      preferType: adaptiveSheetPreferType(this.widthBp),
      enableHoverMode: true,
      backgroundColor: CARD_BG,
      dragBar: true,
      // 同 BlockedUsersPage：面板自绘的 × 会被系统的那个盖住。
      showClose: false,
      blurStyle: containerBlur('dialog'), systemMaterial: overlayMaterial('dialog')
    });
  }
}
