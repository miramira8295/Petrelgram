import { navigationHaptics } from '../../services/NavigationHaptics';
import { OneShotFrameCallback } from '../../util/oneShotFrameCallback';
import { ChatListRowState, ChatRowFlags } from './ChatListRowState';
import { computePinnedBoundaries, isNarrowChatListWidth } from '../../util/chatRowPresentation';
import { FOLDER_TAGS_ENABLED, FolderInfo } from '../../store/FolderStore';
import { EDGE_OVERLAY_VP, edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_FORCE_OFF, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_LIST_BOTTOM, KEY_EDGE_BLUR_LIST_TOP, KEY_EDGE_BLUR_ON,
  KEY_EDGE_BLUR_TOP_ON,
  edgeBlurPageBottomOn, edgeBlurPageTopOn
} from '../../util/edgeBlurSetting';
import { ChatListSubscription } from '../../store/ChatListSubscription';
import { homeCardMarginVp } from '../../util/pageMargin';
import {
  ImmersiveBarsState, KEY_IMMERSIVE_BARS_HIDDEN, nextImmersiveBars
} from '../../util/immersiveBars';
import {
  HEIGHT_BP_LG, KEY_HEIGHT_BREAKPOINT, KEY_WINDOW_PORTRAIT, KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM, isSplitByBreakpoint
} from '../../util/layoutBreakpoint';
import { isCompactHeightImmersive } from '../../util/wideFoldableAdapt';
import { computeListRestoreIndex } from '../../util/foldContinuity';
import { curves } from '@kit.ArkUI';
import {
  ArchiveRevealGesture, archiveLogicalIndex
} from '../../util/archiveReveal';
import { getChatStore, getFolderStore } from '../../tdkit/Globals';
import { ChatEntry, effectiveMuted } from '../../store/ChatEntry';
import { CHAT_ROW_VERTICAL_GUTTER, ChatRow } from './ChatRow';
import { ChatRowSpec, chatRowSpec } from '../../util/chatRowMetrics';
import { KEY_APP_BG_ON, KEY_FORCE_SINGLE_COLUMN } from '../../store/AppSettings';
import { MATERIAL_EPOCH } from '../../util/overlayMaterial';
import {
  KEY_SURFACE_GLASS_ON, SURFACE_GLASS_EPOCH, SURFACE_GLASS_ON_DEFAULT, surfaceGlassFill
} from '../../util/surfaceGlass';
import { GLASS_OUTLINE_COLOR } from '../../util/bubbleTail';
import { mainCardFill } from '../../util/theme';
import { formatTime } from '../../util/formatTime';
import { ChatListDataSource } from './ChatListDataSource';
import { ChatListRowKeyCache } from './chatListRowKeys';
import { guardKey } from '../../util/keyGuard';
import { HOME_CARD_INSET_VP } from '../../util/listCardGeometry';
import { CHAT_LIST_TOUCH_HOLD, CHAT_MENU_OPEN, chatListInForeground, chatListPublicationMode, ChatListFreeze, chatOrderUnchanged, chatRevisionsUnchanged, contentOnlyUpdate, updateTouchHold } from './ChatListFreeze';
import { CHAT_LIST_FLUSH_EPOCH, CHAT_LIST_RENDER_ACTIVE_KEY } from '../../util/chatListRenderGate';
import {
  KEY_POWER_SMOOTH_TRANSITIONS, KEY_ROW_SWIPE_ACTIONS, powerAnimationDuration
} from '../../store/AppSettings';
import {
  COLOR_MUTED_BADGE, COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY,
  ROW_PAD_H
} from '../../util/theme';
import { SCOPE_MUTE_EPOCH, scopeMutedForKind } from '../../store/ScopeMuteStore';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { rememberListPosition, recallListPosition } from '../../util/chatListPosition';
import { APPEARANCE_EPOCH } from '../../util/appearance';
import {
  isPriorityUnread, TAB_RETAP_EPOCH, TAB_RETAP_INDEX, nextUnreadIndex, reTapAction,
  RETAP_SMOOTH_SPAN, smoothJumpStage
} from '../../util/tabReTap';
import { markAsRead, markUnread, setArchived, setMute, MUTE_LONG } from '../../store/ChatActions';

import {
  CHAT_SWIPE_ACTION_HEIGHT, CHAT_SWIPE_BUTTON_VP, CHAT_SWIPE_COMMIT_DELAY_MS, CHAT_SWIPE_EDGE_EFFECT,
  CHAT_SWIPE_RADIUS_VP, CHAT_SWIPE_TRIGGER_VP, CHAT_SWIPE_VERTICAL_GUTTER_VP,
  ChatSwipeActionVisual,
  archiveSwipeVisual, muteSwipeVisual, readSwipeVisual
} from '../../util/chatListSwipe';

// Index 0 is a resident archive row, hidden behind the first chat until pulled.
// Its geometry never changes during a drag, including asynchronous archive loading.
const EMPTY_FOLDER_IDS: number[] = [];
const FLUSH_BYPASS_DEFER_MS: number = 32;

@Preview
@Component
export struct MainTabBody {
  // Homepage shares one surface; standalone archive retains individual cards.
  @Prop continuousPanel: boolean = false;
  onOpenArchive: () => void = (): void => {};
  @Prop @Watch('onOpenChatChanged') openChatId: number = 0;
  @State private fixedChannel: ChatListRowState | undefined = undefined;
  private fixedScroller: ListScroller = new ListScroller();

  private onOpenChatChanged(): void {
    this.chatsData.setOpenChat(this.openChatId);
    this.fixedChannel = this.chatsData.fixedChannel;
    this.chatCount = this.chatsData.totalCount();
  }
  @StorageProp(APPEARANCE_EPOCH) appearanceEpoch: number = 0;
  // 归档入口要和会话卡片长一样，就得订阅同样这两个：壁纸开关决定给不给玻璃，
  // 材质纪元让用户改厚度/光感后这一行跟着重绘（同 ChatRow）。
  @StorageProp(MATERIAL_EPOCH) private materialEpoch: number = 0;
  @StorageProp(KEY_APP_BG_ON) private appWallpaperOn: boolean = false;
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  // 归档卡片跟会话卡片走同一个「界面模糊质感」开关（见 archiveGlassOn）。
  @StorageProp(KEY_SURFACE_GLASS_ON) private surfaceGlass: boolean = SURFACE_GLASS_ON_DEFAULT;
  @StorageProp(SURFACE_GLASS_EPOCH) private surfaceGlassEpoch: number = 0;
  @Prop effectsActive: boolean = true;
  @Prop imagesActive: boolean = true;
  @Prop @Watch('onUpdatesActiveChanged') updatesActive: boolean = true;
  // 仅展开时取已排序缓存的首项，隐藏期间不订阅摘要内容。
  @State private archiveTop: ChatEntry | null = null;
  @StorageProp(KEY_ROW_SWIPE_ACTIONS) rowSwipeEnabled: boolean = false;
  // 分组标签开关（第二层 B3：行渲染状态随快照下发，不在 build 里查 store）。
  @StorageProp(FOLDER_TAGS_ENABLED) folderTagsEnabled: boolean = false;
  // 会话行走紧凑档还是宽松档。喂的必须是**窗口**宽高（AppStorage 里存的正是窗口
  // 尺寸，分屏/悬浮窗/折叠屏由 EntryAbility 的 windowSizeChange 刷新）。判据整条
  // 复用 splitMetrics，和 dock 那次「只分手机与平板分栏、强制单栏算手机」同一条线。
  // 三份订阅挂在列表上而不是每一行上——同屏十来行，逐行订阅是十倍的绑定。
  @StorageProp('screenWidthVp') private screenW: number = 360;
  @StorageProp('screenHeightVp') private screenH: number = 780;
  // 系统断点（util/layoutBreakpoint）：分栏判据读它，不再按窗口宽高自己算。
  @StorageProp(KEY_WIDTH_BREAKPOINT) @Watch('onFoldLayoutChanged') widthBp: number = WIDTH_BP_SM;
  @StorageProp(KEY_HEIGHT_BREAKPOINT) @Watch('onFoldLayoutChanged') heightBp: number = HEIGHT_BP_LG;
  @StorageProp(KEY_WINDOW_PORTRAIT) @Watch('onFoldLayoutChanged') windowPortrait: boolean = true;
  private foldRestoreTimer: number = -1;

  private onFoldLayoutChanged(): void {
    const target: number = computeListRestoreIndex(this.firstVisibleIndex, this.chats.length, 1);
    if (target < 0) {
      return;
    }
    if (this.foldRestoreTimer !== -1) {
      clearTimeout(this.foldRestoreTimer);
    }
    this.foldRestoreTimer = setTimeout((): void => {
      this.foldRestoreTimer = -1;
      const idx: number = computeListRestoreIndex(this.firstVisibleIndex, this.chats.length, 1);
      if (idx >= 0 && !this.listMoving) {
        this.listScroller.scrollToIndex(idx, false, ScrollAlign.START);
      }
    }, 48);
  }
  // 小方形屏沉浸式浏览的滚动累计（util/immersiveBars）。不是状态变量：只在
  // 「隐藏 / 显示」真的翻转时才写一次 AppStorage，滚动过程中不触发任何重绘。
  private immersive: ImmersiveBarsState = new ImmersiveBarsState();
  @StorageProp(KEY_FORCE_SINGLE_COLUMN) private forceSingleColumn: boolean = false;
  // “所有”页使用独立列表组件，也要单独响应底栏重复点击（issue #35）。
  @StorageProp(TAB_RETAP_EPOCH) @Watch('onTabReTap') tabReTapEpoch: number = 0;
  private topVisible: boolean = true;
  private firstVisibleIndex: number = 0;
  // 强调色是 theme 里的活绑定，读一次 epoch 让 ArkUI 记下依赖，用户改色后即时重绘。
  private accent(): ResourceColor {
    return this.appearanceEpoch < 0 ? Color.Transparent : COLOR_PRIMARY;
  }

  // See ChatPage: the row key embeds this, so the data source must be told.
  @StorageProp(LANGUAGE_EPOCH) @Watch('onLanguageEpochChanged') langEpoch: number = 0;
  // 见 ChatListView 上的同名字段。
  @StorageProp(SCOPE_MUTE_EPOCH) @Watch('onLanguageEpochChanged') scopeMuteEpoch: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  // Set when the floating folder bar overlays this list (see ChatListView).
  // 顶部悬浮 chrome（顶栏 + 文件夹条）的总高度。改成数值是因为顶栏也浮起来
  // 了：列表从它底下穿过去，才有玻璃透隐可看。原来是个布尔，只够表达"有没有
  // 文件夹条"。
  @Prop contentTopInset: number = 0;
  // 由 ChatListPage 传进来，每个文件夹页签一个。HdsNavigation 靠它拿到滚动量
  // 才能驱动标题栏收缩与渐变模糊；页签里的列表在子组件内部，父层拿不到，
  // 只能这样把控制器递下来。
  listScroller: ListScroller = new ListScroller();
  // 列表实测高度（vp）：linearGradientBlur 的 fractionStops 要按实际高度归一化。
  @State private listViewH: number = 0;
  // 屏幕顶/底边缘虚化的统一开关（设置页），以及「聊天列表」页的三态覆盖。
  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_TOP_ON) private edgeBlurTopOn: boolean = EDGE_BLUR_TOP_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) private edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_LIST_TOP) private edgeBlurListTop: string = EDGE_BLUR_FORCE_OFF;
  @StorageProp(KEY_EDGE_BLUR_LIST_BOTTOM) private edgeBlurListBottom: string = EDGE_BLUR_FORCE_OFF;
  // 每帧滚动量往上抱给 ChatListPage，文件夹条据此收起/展开（util/folderBarCollapse）。
  // **普通成员，不能用 @Prop**：@Prop 跨组件边界是深拷贝，函数会被丢掉，症状是
  // 回调永远不触发而编译、单测都看不出来（见 memory arkui-prop-deepcopy-drops-closures）。
  onScrollForFolderBar?: (delta: number, atTop: boolean) => void;
  // Rebuilding rows while a row's context menu is open would close it.
  @StorageProp(CHAT_MENU_OPEN) @Watch('onMenuToggle') menuOpen: boolean = false;
  // 手指按在列表上时同样缓冲发布（长按跑行的根修，见 ChatListFreeze）。
  @StorageProp(CHAT_LIST_TOUCH_HOLD) @Watch('onTouchHoldToggle') touchHold: boolean = false;
  @StorageProp(CHAT_LIST_RENDER_ACTIVE_KEY) @Watch('onRenderGateChanged')
  private renderActive: boolean = true;
  @StorageProp(CHAT_LIST_FLUSH_EPOCH) @Watch('onFlushRequested')
  private flushEpoch: number = 0;
  // Store publishes immutable snapshots. Keep the full array out of ArkUI's
  // observed state; LazyForEach receives changes through chatsData.
  private chats: ChatEntry[] = [];
  private chatsData: ChatListDataSource = new ChatListDataSource();
  private rowKeyCache: ChatListRowKeyCache = new ChatListRowKeyCache();
  @State @Watch('onArchiveAvailabilityChanged') showArchive: boolean = false;
  @State @Watch('onArchiveAvailabilityChanged') archiveLoadFailed: boolean = false;
  @StorageProp('appIsForeground') @Watch('onForegroundChanged')
  private appIsForeground: boolean = true;
  private rowReloadPending: boolean = false;
  private updateGate: ChatListFreeze = new ChatListFreeze();
  // 返回转场那扇窗是否开着（issue #159）。由 onFlushRequested 开、闸开时关。
  private flushBypass: boolean = false;
  private listSubscription: ChatListSubscription | null = null;
  private unsubArchive: (() => void) | null = null;
  private archiveGesture: ArchiveRevealGesture = new ArchiveRevealGesture();
  @State private archivePulling: boolean = false;
  @State private archiveReady: boolean = false;
  @State private archiveRevealed: boolean = false;
  private archiveHintTimer: number = -1;
  private archiveSnapTarget: number | null = null;
  @State private archivePositionInitialized: boolean = false;
  private archivePositionScheduled: boolean = false;
  private archiveInitialRestorePending: boolean = false;
  private archivePositionEpoch: number = 0;
  // Capture before initial onScrollIndex can overwrite the saved logical index.
  private archiveInitialChatIndex: number = recallListPosition('main');
  @State private chatCount: number = 0;
  // 纯发布闸，不参与绘制：滚动期间只缓存最新会话快照，停下后一次性发布。
  private listMoving: boolean = false;
  private scrollSettleTimer: number = -1;
  private flushBypassTimer: number = -1;
  private archiveRefreshPending: boolean = false;

  private updateScrollActivity(state: ScrollState): void {
    if (state !== ScrollState.Idle) {
      if (this.scrollSettleTimer !== -1) {
        clearTimeout(this.scrollSettleTimer);
        this.scrollSettleTimer = -1;
      }
      this.listMoving = true;
      this.listSubscription?.refresh();
      return;
    }
    if (!this.listMoving || this.scrollSettleTimer !== -1) {
      return;
    }
    this.scrollSettleTimer = setTimeout((): void => {
      this.scrollSettleTimer = -1;
      this.listMoving = false;
      this.listSubscription?.refresh();
      if (this.flushBypass && !this.renderActive) {
        this.drainContentOnly();
      } else {
        this.flushBufferedChats();
      }
      if (this.archiveRefreshPending) {
        this.archiveRefreshPending = false;
        this.refreshArchiveState();
      }
    }, 120);
  }

  private liveEffects(): boolean {
    // 滚动薄纱降级暂时停用；listMoving 现在只冻结数据发布。
    return this.effectsActive;
  }

  private publishingActive(): boolean {
    return chatListInForeground() && this.renderActive && this.updatesActive && !this.listMoving;
  }

  private onUpdatesActiveChanged(): void {
    this.flushBufferedChats();
    if (this.updatesActive) {
      if (this.archiveRefreshPending) {
        this.archiveRefreshPending = false;
        this.refreshArchiveState();
      }
    }
  }

  private onTabReTap(): void {
    if ((AppStorage.get<number>(TAB_RETAP_INDEX) ?? 0) !== 0) {
      return;
    }
    const unread: boolean[] = this.chats.filter((item: ChatEntry): boolean => item.id !== this.fixedChannel?.id).map((chat: ChatEntry): boolean =>
      isPriorityUnread(chat.unreadCount, chat.isMarkedUnread, this.rowMuted(chat)));
    const action: string = reTapAction(this.topVisible,
      unread.some((value: boolean): boolean => value));
    if (action === 'top') {
      this.jumpToRow(0);
      return;
    }
    if (action === 'none') {
      return;
    }
    const target: number = nextUnreadIndex(unread, this.firstVisibleIndex);
    this.jumpToRow(target >= 0 ? target : 0);
  }

  // 见 ChatListView.jumpToRow 同款注释：远距离平滑滚动逐行构建沿途内容
  //（实测跳 169 行 = 单帧 618ms），先无动画中转再平滑最后一屏。
  private jumpToRow(index: number): void {
    this.archiveGesture.settling = false;
    this.archiveSnapTarget = null;
    const stage = smoothJumpStage(this.firstVisibleIndex, index, RETAP_SMOOTH_SPAN);
    if (stage >= 0) {
      this.listScroller.scrollToIndex(stage + 1, false, ScrollAlign.START);
    }
    this.listScroller.scrollToIndex(index + 1, true, ScrollAlign.START);
  }

  private onLanguageEpochChanged(): void {
    if (!chatListInForeground()) {
      this.rowReloadPending = true;
      return;
    }
    this.rowReloadPending = false;
    this.chatsData.reload(this.keysFor(this.chats), this.flagsFor(this.chats));
  }

  private onForegroundChanged(): void {
    if (!chatListInForeground()) {
      this.flushBypass = false;
      this.listSubscription?.refresh();
      return;
    }
    this.flushBufferedChats();
  }

  private flushBufferedChats(): void {
    this.listSubscription?.refresh();
    if (!chatListInForeground() || this.menuOpen || this.touchHold || this.listMoving || !this.renderActive || !this.updatesActive) {
      return;
    }
    const next = this.updateGate.flush();
    if (next !== null) {
      this.applyChats(next);
    }
    if (this.rowReloadPending) { this.onLanguageEpochChanged(); }
    if (this.archiveRefreshPending) { this.refreshArchiveState(); }
  }

  private onMenuToggle(): void {
    this.flushBufferedChats();
  }

  private onTouchHoldToggle(): void {
    this.flushBufferedChats();
  }

  private onRenderGateChanged(): void {
    // 闸开了就关窗：往后走正常路（含重排动画），不再需要旁路。
    if (this.renderActive) {
      if (this.flushBypassTimer !== -1) {
        clearTimeout(this.flushBypassTimer);
        this.flushBypassTimer = -1;
      }
      this.flushBypass = false;
    }
    this.flushBufferedChats();
  }

  // 闸还关着时的旁路（issue #159，见 util/chatListRenderGate）：只发内容变更
  // （身份顺序没变），顺序变了的放回缓冲等闸开。闸开着时走正常路。
  //
  // 【为什么是"一段窗口"而不是"一次刷新"】第一版只在纪元 bump 的那一刻刷一次。
  // 但返回转场有 ~640ms，而群未读清零真正到账靠的是 TDLib 回来的
  // updateChatReadInbox——它多半**晚于**那一下 bump。那份快照被 accept 收进
  // 缓冲，照旧要等闸开才出来，"慢半拍"于是只修掉了运气好的一半。
  // 所以 bump 改成开一扇窗：窗开着的期间内容变更随到随发，闸开时关窗。
  private onFlushRequested(): void {
    if (!chatListInForeground() || this.menuOpen || this.renderActive) {
      return;
    }
    this.flushBypass = true;
    if (!this.updatesActive) {
      return;
    }
    if (AppStorage.get<boolean>('chatDetailHiding') === true) {
      if (this.flushBypassTimer !== -1) {
        clearTimeout(this.flushBypassTimer);
      }
      this.flushBypassTimer = setTimeout((): void => {
        this.flushBypassTimer = -1;
        if (!chatListInForeground() || this.menuOpen || this.renderActive || !this.flushBypass) {
          return;
        }
        this.listSubscription?.refresh();
        if (!this.listMoving) {
          this.drainContentOnly();
        }
      }, FLUSH_BYPASS_DEFER_MS);
      return;
    }
    this.listSubscription?.refresh();
    if (!this.listMoving) {
      this.drainContentOnly();
    }
  }

  // 把缓冲里那份快照发出去，但只发内容变更。
  //
  // 顺序变了时**不再整份扣住**：先把新内容贴到当前顺序上发出去（角标就在内容
  // 里，用户等的就是它），再把原快照放回缓冲，等闸开了做真正的重排——那一下
  // 要带 180ms 动画，"别在转场里重排"正是这道闸存在的理由。
  //
  // 拆开之前，只要退出会话这期间**任何一个别的会话**来了条新消息，列表顺序
  // 就变了，你刚读完那个群的角标也跟着一起等 640ms。用户报的"有时候快有时候
  // 要等一会"就是这个分岔。
  private drainContentOnly(): void {
    if (!chatListInForeground() || this.menuOpen || this.touchHold ||
      this.listMoving || !this.updatesActive) { return; }
    const next = this.updateGate.flush();
    if (next === null) {
      return;
    }
    if (chatOrderUnchanged(this.chats, next)) {
      if (!chatRevisionsUnchanged(this.chats, next)) {
        this.publishChats(next);
      }
      return;
    }
    const merged: ChatEntry[] | null = contentOnlyUpdate(this.chats, next);
    if (merged !== null) {
      this.publishChats(merged);
    }
    this.updateGate.accept(next, false);
  }

  aboutToAppear(): void {
    this.onOpenChatChanged();
    const store = getChatStore();
    this.listSubscription = store.subscribeList((list: ChatEntry[]) => {
      // “所有”可被服务器配置到非首位，并作为隐藏页首次预载。先允许它发布
      // 一份非空初始快照，即使此刻横滑的全局触摸闸仍关着；之后再按
      // updatesActive 保持静态。
      const forceInitial: boolean = this.chats.length === 0 && list.length > 0;
      const next = this.updateGate.accept(list,
        this.publishingActive() || this.chats.length === 0, forceInitial);
      if (next !== null) {
        this.applyChats(next);
      } else if (this.updatesActive && this.flushBypass && !this.menuOpen && !this.touchHold &&
        !this.listMoving) {
        // 转场窗口里到货的内容变更：accept 已经把它收进缓冲了，这里立刻取出来发。
        this.drainContentOnly();
      }
    }, 'main', () => chatListPublicationMode(this.updatesActive, this.renderActive,
      this.listMoving, this.flushBypass, this.chats.length === 0 && store.hasChats('main')));
    this.refreshArchiveState();
    // The archive shortcut only needs an invalidation signal. Avoid sorting the
    // whole archive bucket for every update just to derive one boolean.
    this.unsubArchive = store.subscribeChanges(() => {
      if (this.listMoving || !this.updatesActive) {
        this.archiveRefreshPending = true;
        return;
      }
      this.refreshArchiveState();
    });
    store.ensureLoaded('main');
    store.ensureLoaded('archive').then((success: boolean): void => {
      this.archiveLoadFailed = !success;
    });
  }

  aboutToDisappear(): void {
    if (this.foldRestoreTimer !== -1) {
      clearTimeout(this.foldRestoreTimer);
      this.foldRestoreTimer = -1;
    }
    this.archivePositionEpoch++;
    this.archivePositionScheduled = false;
    this.clearArchiveHint();
    this.rowKeyCache.clear();
    if (this.scrollSettleTimer !== -1) {
      clearTimeout(this.scrollSettleTimer);
      this.scrollSettleTimer = -1;
    }
    if (this.flushBypassTimer !== -1) {
      clearTimeout(this.flushBypassTimer);
      this.flushBypassTimer = -1;
    }
    this.listMoving = false;
    this.archiveRefreshPending = false;
    this.listSubscription?.close();
    this.listSubscription = null;
    if (this.unsubArchive !== null) { this.unsubArchive(); this.unsubArchive = null; }
  }

  private applyChats(next: ChatEntry[]): void {
    if (!chatListInForeground()) {
      this.updateGate.accept(next, false);
      return;
    }
    const structureChanged: boolean = !chatOrderUnchanged(this.chats, next);
    if (structureChanged && this.chats.length > 0) {
      this.getUIContext().animateTo({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
        curve: Curve.EaseOut
      }, (): void => { this.publishChats(next); });
    } else {
      this.publishChats(next);
    }
  }

  private publishChats(next: ChatEntry[]): void {
    this.chats = next;
    this.chatsData.update(next, this.keysFor(next), this.flagsFor(next));
    this.fixedChannel = this.chatsData.fixedChannel;
    this.chatCount = this.chatsData.totalCount();
    this.scheduleArchiveInitialPosition();
  }

  // 第二层 B3：与 ChatListView.flagsFor 同一份语义（主列表 listKey='main'）。
  private flagsFor(items: ChatEntry[]): ChatRowFlags[] {
    const store = getChatStore();
    const folderIds: number[] = this.folderTagsEnabled
      ? getFolderStore().getFolders().map((f: FolderInfo): number => f.id) : EMPTY_FOLDER_IDS;
    const chatIds: number[] = items.map((item: ChatEntry): number => item.id);
    const memberships: Map<number, number[]> = store.folderIdsForChats(folderIds, chatIds);
    const archived: Set<number> = store.listMembership('archive', chatIds);
    const pinnedList: boolean[] = items.map((item: ChatEntry): boolean => store.isPinned('main', item.id));
    const boundaries: boolean[] = computePinnedBoundaries(pinnedList);
    const flags: ChatRowFlags[] = [];
    for (let i = 0; i < items.length; i++) {
      const item: ChatEntry = items[i];
      const inFolders: number[] = memberships.get(item.id) ?? EMPTY_FOLDER_IDS;
      flags.push({
        pinned: pinnedList[i],
        archived: archived.has(item.id),
        folderIds: inFolders,
        pinnedBoundary: boundaries[i]
      });
    }
    return flags;
  }

  private keysFor(items: ChatEntry[]): string[] {
    // Snapshot reactive key context once per publication, not once per row.
    const languageEpoch: number = this.langEpoch;
    const muteEpoch: number = this.scopeMuteEpoch;
    const listKey: string = 'main';
    const store = getChatStore();
    return this.rowKeyCache.keys(items, listKey, languageEpoch, muteEpoch, store.pinEpoch(listKey),
      (id: number): boolean => store.isPinned(listKey, id));
  }

  private rowUnread(chat: ChatEntry): boolean {
    return chat.unreadCount > 0 || chat.isMarkedUnread;
  }

  private rowMuted(chat: ChatEntry): boolean {
    return effectiveMuted(chat, scopeMutedForKind(chat.kind));
  }

  private toggleRead(chat: ChatEntry): void {
    if (this.rowUnread(chat)) {
      markAsRead(chat.id, chat.lastMessageId);
    } else {
      markUnread(chat.id, true);
    }
  }

  private toggleArchive(chat: ChatEntry): void {
    setArchived(chat.id, true);
  }

  private toggleMute(chat: ChatEntry): void {
    setMute(chat.id, this.rowMuted(chat) ? 0 : MUTE_LONG);
  }

  private commitSwipeAction(action: () => void): void {
    setTimeout((): void => {
      action();
      this.listScroller.closeAllSwipeActions();
      if (this.fixedChannel !== undefined) { this.fixedScroller.closeAllSwipeActions(); }
    }, CHAT_SWIPE_COMMIT_DELAY_MS);
  }

  @Builder
  readSwipe(row: ChatListRowState) {
    Row() {
      this.swipeButton(
        this.rowUnread(row.snapshot.chat) ? $r('app.string.cl_mark_read') : $r('app.string.cl_mark_unread'),
        readSwipeVisual(this.rowUnread(row.snapshot.chat)),
        (): void => this.toggleRead(row.snapshot.chat));
    }
    .height(CHAT_SWIPE_ACTION_HEIGHT)
    .margin({
      left: this.cardGutter(),
      top: this.continuousPanel ? 0 : CHAT_SWIPE_VERTICAL_GUTTER_VP,
      bottom: this.continuousPanel ? 0 : CHAT_SWIPE_VERTICAL_GUTTER_VP
    })
    .backgroundColor(readSwipeVisual(this.rowUnread(row.snapshot.chat)).background)
    .borderRadius(this.continuousPanel ? 0 : CHAT_SWIPE_RADIUS_VP)
    .clip(true);
  }

  @Builder
  endSwipe(row: ChatListRowState) {
    Row() {
      this.swipeButton(
        this.rowMuted(row.snapshot.chat) ? $r('app.string.cp_unmute') : $r('app.string.cp_mute'),
        muteSwipeVisual(this.rowMuted(row.snapshot.chat)),
        (): void => this.toggleMute(row.snapshot.chat));
      this.swipeButton(
        $r('app.string.cl_archive'),
        archiveSwipeVisual(false),
        (): void => this.toggleArchive(row.snapshot.chat));
    }
    .height(CHAT_SWIPE_ACTION_HEIGHT)
    .margin({
      right: this.cardGutter(),
      top: this.continuousPanel ? 0 : CHAT_SWIPE_VERTICAL_GUTTER_VP,
      bottom: this.continuousPanel ? 0 : CHAT_SWIPE_VERTICAL_GUTTER_VP
    })
    .backgroundColor(archiveSwipeVisual(false).background)
    .borderRadius(this.continuousPanel ? 0 : CHAT_SWIPE_RADIUS_VP)
    .clip(true);
  }

  @Builder
  swipeButton(label: ResourceStr, visual: ChatSwipeActionVisual, action: () => void) {
    Column({ space: 4 }) {
      SymbolGlyph($r(visual.symbol)).fontSize(20).fontColor([Color.White]);
      Text(label)
        .width('100%')
        .fontSize(11).fontColor(Color.White)
        .textAlign(TextAlign.Center)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
    }
    .width(CHAT_SWIPE_BUTTON_VP).height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(visual.background)
    .onClick((): void => {
      this.listScroller.closeAllSwipeActions();
      if (this.fixedChannel !== undefined) { this.fixedScroller.closeAllSwipeActions(); }
      action();
    });
  }

  private isCompactRow(): boolean {
    return !isSplitByBreakpoint(this.widthBp, this.heightBp, this.forceSingleColumn, this.windowPortrait);
  }

  // 当前档位：手机（含平板强制单栏）紧凑 62，平板分栏宽松 72。
  private spec(): ChatRowSpec {
    return chatRowSpec(!this.isCompactRow());
  }

  // 归档入口和会话行一样高，跟着档位走（连续面板紧凑态 68，与 ChatRow 对齐）。
  private archiveRowHeight(): number {
    return this.continuousPanel && this.isCompactRow() ? 68 : this.spec().minHeight;
  }

  private archiveAvatarSize(): number {
    return this.continuousPanel && this.isCompactRow() ? 48 : this.spec().avatar;
  }

  private archiveExtent(): number {
    return this.archiveRowHeight() + (this.continuousPanel ? 0 : 2 * CHAT_ROW_VERTICAL_GUTTER);
  }

  private listStartInset(): number {
    return this.contentTopInset + (this.continuousPanel ? 0 : EDGE_OVERLAY_VP);
  }

  private archiveOffset(): number | undefined {
    // currentOffset is measured from content origin, including start inset.
    const y = this.listScroller.currentOffset()?.yOffset;
    return y === undefined ? undefined : y + this.listStartInset();
  }

  private listEndInset(): number {
    // Even one chat must be able to keep index 0 above the viewport. O(1),
    // using the minimum row height; never measure or iterate all chat rows.
    const end = Math.max(this.bottomSafe + 88,
      this.listViewH - this.listStartInset() - this.chatCount * this.archiveRowHeight());
    return this.listViewH > 0 ? Math.min(end, Math.max(0, this.listViewH - this.listStartInset())) : end;
  }

  private scheduleArchiveInitialPosition(): void {
    if (this.archivePositionScheduled || this.listViewH <= 0 ||
      (this.archivePositionInitialized && (!this.archiveInitialRestorePending || this.chatCount === 0))) { return; }
    this.archivePositionScheduled = true;
    const epoch = this.archivePositionEpoch;
    // initialIndex can be clamped to 0 while LazyForEach is still empty. Repair
    // after measured viewport + end inset are available, even without scrolling.
    // One coalesced frame task; never a timer loop or per-frame list correction.
    this.getUIContext().postDelayedFrameCallback(new OneShotFrameCallback((): void => {
      if (epoch !== this.archivePositionEpoch) { return; }
      this.archivePositionScheduled = false;
      if (this.archivePositionInitialized && !this.archiveInitialRestorePending) { return; }
      // An empty LazyForEach can clamp the initial scroll back to the archive.
      // Restore even logical index zero when the first chat actually arrives.
      this.archiveInitialRestorePending = this.chatCount === 0;
      if (this.chatCount > 0) {
        const index = Math.min(this.archiveInitialChatIndex, this.chatCount - 1);
        this.listScroller.scrollToIndex(index + 1, false, ScrollAlign.START);
      } else {
        this.listScroller.scrollTo({ xOffset: 0,
          yOffset: this.archiveExtent() - this.listStartInset(), animation: false });
      }
      this.archivePositionInitialized = true;
    }), 1);
  }

  private clearArchiveHint(): void {
    if (this.archiveHintTimer !== -1) {
      clearTimeout(this.archiveHintTimer);
      this.archiveHintTimer = -1;
    }
  }

  private updateArchiveGesture(y: number): void {
    const gesture = this.archiveGesture;
    gesture.observe(y, this.archiveExtent(), Date.now());
    if (this.archiveRevealed !== gesture.revealed) { this.archiveRevealed = gesture.revealed; }
    const pulling = gesture.touching && !gesture.revealed && this.archiveRowShown() &&
      y < this.archiveExtent() - 4;
    if (pulling !== this.archivePulling) {
      this.archivePulling = pulling;
      this.clearArchiveHint();
      if (pulling) {
        this.archiveHintTimer = setTimeout((): void => {
          this.archiveHintTimer = -1;
          if (this.archiveGesture.touching) {
            const y = this.archiveOffset();
            if (y === undefined) { return; }
            const nextReady = this.archiveGesture.ready(y, this.archiveExtent(), Date.now());
            if (!this.archiveReady && nextReady) {
              navigationHaptics.play('folder');
            }
            this.archiveReady = nextReady;
          }
        }, 220);
      }
    }
    const ready = pulling && gesture.ready(y, this.archiveExtent(), Date.now());
    if (this.archiveReady !== ready) {
      if (!this.archiveReady && ready) {
        navigationHaptics.play('folder');
      }
      this.archiveReady = ready;
    }
  }

  private finishArchivePull(cancelled: boolean): void {
    this.clearArchiveHint();
    const wasRevealed: boolean = this.archiveRevealed;
    const wasReady: boolean = this.archiveReady;
    const extent = this.archiveExtent();
    // Releasing after the list detached must end the touch without starting a snap.
    const target = this.archiveGesture.release(this.archiveOffset() ?? extent, extent,
      Date.now(), this.archiveRowShown(), cancelled);
    if (this.archiveRevealed !== this.archiveGesture.revealed) { this.archiveRevealed = this.archiveGesture.revealed; }
    if (this.archivePulling) { this.archivePulling = false; }
    if (this.archiveReady) { this.archiveReady = false; }
    if (target === null) { return; }
    if (this.archiveRevealed) {
      if (!wasRevealed && !wasReady) {
        navigationHaptics.play('folder');
      }
      this.refreshArchiveTop();
    }
    this.archiveSnapTarget = target;
    const duration = powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 250);
    this.listScroller.scrollTo({ xOffset: 0, yOffset: target - this.listStartInset(),
      animation: duration > 0 ? { duration, curve: curves.cubicBezierCurve(0.23, 1, 0.32, 1) } : false });
    if (duration === 0) { this.archiveGesture.settling = false; }
  }

  private onArchiveAvailabilityChanged(): void {
    if (!this.archiveRowShown() && (this.archiveRevealed || this.archivePulling)) {
      this.finishArchivePull(true);
      this.archiveTop = null;
    }
  }

  private archiveRowShown(): boolean {
    return this.showArchive || this.archiveLoadFailed;
  }

  private retryArchive(): void {
    this.archiveLoadFailed = false;
    getChatStore().ensureLoaded('archive').then((success: boolean): void => {
      this.archiveLoadFailed = !success;
    });
  }

  // Read one cached summary only after commit; the pull hint does not need it.
  private refreshArchiveTop(): void {
    if (!this.archiveRowShown() || !this.archiveRevealed) {
      this.archiveTop = null;
      return;
    }
    this.archiveTop = getChatStore().firstChat('archive');
  }

  private refreshArchiveState(): void {
    if (!this.publishingActive()) {
      this.archiveRefreshPending = true;
      return;
    }
    this.archiveRefreshPending = false;
    this.showArchive = getChatStore().hasArchive();
    this.refreshArchiveTop();
  }

  // 归档与会话卡片共用整体材质开关和颜色透明度。
  // 读取纪元以便切换档位后立即刷新复用卡片。
  private archiveGlassOn(): boolean {
    return this.surfaceGlass && this.surfaceGlassEpoch >= 0 && this.materialEpoch >= 0;
  }

  private archiveFill(pressed: boolean): ResourceColor {
    if (this.continuousPanel) { return pressed ? $r('app.color.press_overlay') : Color.Transparent; }
    if (!this.archiveGlassOn()) {
      return pressed ? $r('app.color.surface_alt') : $r('app.color.surface');
    }
    return surfaceGlassFill(mainCardFill(this.appWallpaperOn, pressed));
  }

  @Styles
  archiveNormalStyle() {
    .backgroundColor(this.archiveFill(false))
  }

  @Styles
  archivePressedStyle() {
    .backgroundColor(this.archiveFill(true))
  }

  @Builder
  archiveHeader() {
    Row({ space: 14 }) {
      // 照会话行的头像规格画一颗"归档头像"：灰底圆角方形，白色归档图标。
      // 出错态换成红一点的底和感叹号，一眼能分出"这行现在是重试"。
      Row() {
        SymbolGlyph(this.archiveLoadFailed
          ? $r('sys.symbol.exclamationmark_circle') : this.archivePulling
            ? $r('sys.symbol.arrow_down') : $r('sys.symbol.archivebox'))
          .fontSize(26).fontColor([Color.White])
          .rotate({ angle: this.archivePulling && this.archiveReady ? 180 : 0 })
          .animation({ duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 250), curve: Curve.EaseOut });
      }
      .width(this.archiveAvatarSize()).height(this.archiveAvatarSize())
      .borderRadius(this.archiveAvatarSize() / 3)
      .justifyContent(FlexAlign.Center).alignItems(VerticalAlign.Center)
      .backgroundColor(this.archiveLoadFailed ? '#E64646' : this.archiveReady ? this.accent() : COLOR_MUTED_BADGE)
      .animation({ duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 230), curve: Curve.EaseOut });
      // 标题 + 最新消息预览，字号/颜色与普通会话行逐项相同（17 中粗 / 14 次级，
      // 发送者用强调色）。取不到最新一条时只有标题，行高不变。
      Column({ space: 6 }) {
        Row({ space: 8 }) {
          Text(this.archiveLoadFailed ? $r('app.string.cl_archive_failed_tap') : this.archivePulling
            ? (this.archiveReady ? $r('app.string.cl_archive_release') : $r('app.string.cl_archive_pull'))
            : $r('app.string.ap_title'))
            .fontSize(17).fontWeight(FontWeight.Medium)
            .fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
          if (!this.archivePulling && !this.archiveLoadFailed && this.archiveTop !== null) {
            Text(formatTime(this.archiveTop?.lastMessageDate ?? 0, Math.floor(Date.now() / 1000)))
              .fontSize(12).fontColor(this.continuousPanel ? $r('app.color.home_meta_text') : COLOR_TEXT_SECONDARY)
              .flexShrink(0);
          }
        }.width('100%').alignItems(VerticalAlign.Center);
        if (!this.archivePulling && !this.archiveLoadFailed && this.archiveTop !== null) {
          Row() {
            Text(`${this.archiveTop?.title ?? ''}: `)
              .fontSize(14).fontColor(COLOR_PRIMARY)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .flexShrink(0);
            Text(this.archiveTop?.lastMessageText ?? '')
              .fontSize(14).fontColor(this.continuousPanel ? $r('app.color.home_preview_text') : COLOR_TEXT_SECONDARY)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1);
          }.width('100%');
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);
    }
    // 与 ChatRow 的卡片同一套规格：同样的左右收进、外边距、头像内缩（对齐顶部标题）、圆角 16、0.5 描边、
    // 玻璃与按压态。
    .width(`calc(100% - ${this.cardGutter() * 2}vp)`)
    .margin({
      left: this.cardGutter(), right: this.cardGutter(),
      top: this.continuousPanel ? 0 : CHAT_ROW_VERTICAL_GUTTER,
        bottom: this.continuousPanel ? 0 : CHAT_ROW_VERTICAL_GUTTER
    })
    .height(this.archiveRowHeight())
    .padding(this.continuousPanel ? { left: 17, right: 17 } : { left: HOME_CARD_INSET_VP, right: ROW_PAD_H })
    .borderRadius(this.continuousPanel ? 0 : 16)
    .border({
      // 只有玻璃档才描边，理由见 ChatRow 那一处：`appWallpaperOn` 对纯色背景
      // 也成立，白色背景下这圈灰线会变成整页唯一看得见的卡片轮廓。
      width: !this.continuousPanel && this.archiveGlassOn() ? 0.5 : 0,
      color: GLASS_OUTLINE_COLOR
    })
    .clip(true)
    .stateStyles({ normal: this.archiveNormalStyle, pressed: this.archivePressedStyle })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      if (this.archiveLoadFailed) { this.retryArchive(); } else { this.onOpenArchive(); }
    });
  }

  @Builder
  chatItem(item: ChatListRowState) {
    ListItem() {
      ChatRow({
        openInDetail: this.openChatId !== 0 && this.openChatId === item.snapshot.chat.id,
        compact: !isSplitByBreakpoint(this.widthBp, this.heightBp, this.forceSingleColumn, this.windowPortrait),
        narrow: isNarrowChatListWidth(this.screenW),
        continuousPanel: this.continuousPanel,
        row: item,
        listKey: 'main',
        liveEffects: this.liveEffects(),
        loadImages: this.imagesActive
      });
    }
      .swipeAction(this.rowSwipeEnabled ? {
        start: {
          builder: (): void => { this.readSwipe(item); },
          actionAreaDistance: CHAT_SWIPE_TRIGGER_VP,
          onAction: (): void => {
            this.commitSwipeAction((): void => this.toggleRead(item.snapshot.chat));
          }
        },
        end: {
          builder: (): void => { this.endSwipe(item); },
          actionAreaDistance: CHAT_SWIPE_TRIGGER_VP,
          onAction: (): void => {
            this.commitSwipeAction((): void => this.toggleArchive(item.snapshot.chat));
          }
        },
        edgeEffect: CHAT_SWIPE_EDGE_EFFECT
      } as SwipeActionOptions : {} as SwipeActionOptions)
      .transition(
        TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: 12 })).animation({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
          curve: Curve.EaseOut
        })
      );
  }

  @Builder
  chatList() {
    // initialIndex：「所有」页签也可能被 Tabs.cachedMaxCount 释放（用户滑到
    // 3 个文件夹以外时），重建时回到原来的行。见 util/chatListPosition。
    List({ scroller: this.listScroller, initialIndex: this.archiveInitialChatIndex + 1 }) {
      ListItem() {
        if (this.archiveRowShown()) { this.archiveHeader(); }
      }
      .height(this.archiveExtent())
      .visibility(this.archivePositionInitialized && (!this.archiveInitialRestorePending || this.archivePulling)
        ? Visibility.Visible : Visibility.Hidden)
      .accessibilityLevel(this.archiveRowShown() && this.archiveRevealed ? 'auto' : 'no-hide-descendants');
      // LazyForEach, not ForEach: ForEach builds every row up front, which for
      // a real account meant hundreds of live ChatRow components for the eight
      // that are visible.
      LazyForEach(this.chatsData, (item: ChatListRowState) => {
        this.chatItem(item);
      }, (_item: ChatListRowState, index: number) =>
        guardKey(this.chatsData.keyTableId, index, this.chatsData.getKey(index)));
    }
    .width('100%').height('100%')
    // Retain two reusable cached rows; the panel never paints them outside its viewport.
    .cachedCount(2, !this.continuousPanel)
    // cachedCount 的第二个参数 true 与这里的 clip(false) 是一对：前者让滚出
    // 视口的行不被回收，后者让它画得出来。官方《设置动态模糊样式》点名过——
    // 列表穿透到标题栏下方时缺了任一个，标题栏底下就是空的，渐变模糊没有
    // 东西可糊。
    .clip(this.continuousPanel)
    // 归档入口依赖顶部回弹位移；即使会话不足一屏，也要允许下拉展开。
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .enableScrollInteraction(!this.menuOpen)
    .scrollBar(BarState.Off)
    // 给底部 dock 留 88（手机 HdsTabs 胶囊 / 平板分栏左栏底部的自绘胶囊）。
    .contentEndOffset(this.listEndInset())
    // 容器上顶了 EDGE_OVERLAY_VP（见 build 里的负 margin），列表内容的起点跟着
    // 一起上移了；这里补回来，首行才不会被屏幕顶边切掉（之前只露出未读数角标）。
    .contentStartOffset(this.listStartInset())
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
    .onWillScroll((offset: number, _state: ScrollState, source: ScrollSource): ScrollResult => {
      if (this.archiveGesture.settling) {
        return { offsetRemain: source === ScrollSource.SCROLLER_ANIMATION || source === ScrollSource.SCROLLER ? offset : 0 };
      }
      const y = this.archiveOffset();
      if (y === undefined) { return { offsetRemain: offset }; }
      return { offsetRemain: this.archiveGesture.filter(offset, y, this.archiveExtent(),
        source === ScrollSource.DRAG, this.archiveRowShown()) };
    })
    .onDidScroll((offset: number, state: ScrollState): void => {
      this.updateScrollActivity(state);
      const y = this.archiveOffset();
      if (y === undefined) { return; }
      this.updateImmersiveBars(offset, y <= this.archiveExtent());
      // 复用同一帧已经取到的 y，不再多调一次 currentOffset()（这个回调每帧都跑）。
      const report: ((delta: number, atTop: boolean) => void) | undefined = this.onScrollForFolderBar;
      if (report !== undefined) {
        report(offset, y <= this.archiveExtent());
      }
      this.updateArchiveGesture(y);
    })
    .onScrollIndex((start: number): void => {
      this.firstVisibleIndex = archiveLogicalIndex(start);
      this.topVisible = start <= 1;
      if (this.archivePositionInitialized && !this.archiveInitialRestorePending) {
        rememberListPosition('main', this.firstVisibleIndex);
      }
    })
    // 指尖按下就关发布闸（抬手/被抢手势即开），见 ChatListView 同款注释。
    .onTouch((event: TouchEvent): void => {
      updateTouchHold(event.type);
      if (event.type === TouchType.Down) {
        this.archivePositionEpoch++;
        this.archivePositionScheduled = false;
        this.archiveInitialRestorePending = false;
        this.archivePositionInitialized = true;
        this.archiveSnapTarget = null;
        this.archiveGesture.begin();
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.finishArchivePull(event.type === TouchType.Cancel);
      }
    })
    .onScrollStop((): void => {
      const y = this.archiveOffset();
      if (this.archiveSnapTarget === null || y === undefined || Math.abs(y - this.archiveSnapTarget) < 1) {
        this.archiveGesture.settling = false;
        this.archiveSnapTarget = null;
      }
      this.updateScrollActivity(ScrollState.Idle);
    })
    .onReachEnd(() => { getChatStore().loadMore('main'); });
  }

  // 小方形屏 / 紧凑高度阔屏（Pura X 折叠 326×326、展开 440×707、Pura X Max 折叠 459×672）：
  // 上滑隐藏标题栏与底部页签，下滑或回到顶部恢复；离开该形态时立刻放出来。
  private updateImmersiveBars(delta: number, atTop: boolean): void {
    const prev: ImmersiveBarsState = this.immersive;
    const prevHidden: boolean = prev.hidden;
    if (!isCompactHeightImmersive(this.widthBp, this.heightBp, this.screenH)) {
      // 其他形态一律显示：只在确实藏着（或还有累计量）时才换新对象。
      if (prev.hidden || prev.accumulated !== 0) {
        this.immersive = new ImmersiveBarsState();
      }
    } else {
      const next: ImmersiveBarsState = nextImmersiveBars(prev, delta, atTop);
      // 数值没变化就不要换引用：@State 一旦指向新对象，整条列表会重绘一次。
      if (next.hidden !== prev.hidden || next.accumulated !== prev.accumulated) {
        this.immersive = next;
      }
    }
    if (this.immersive.hidden !== prevHidden) {
      AppStorage.setOrCreate(KEY_IMMERSIVE_BARS_HIDDEN, this.immersive.hidden);
    }
  }

  // 首页会话卡片外沿（util/pageMargin）：手机 6，折叠屏 10，平板 14。
  private cardGutter(): number {
    return this.continuousPanel ? 0 : homeCardMarginVp(this.widthBp);
  }

  // 首页会话列表顶部：总开关 + 顶部子开关 + 「聊天列表」的页面级设置。
  private edgeBlurTopEnabled(): boolean {
    // 首页按用户要求保持顶部清晰；独立归档页仍遵循顶部模糊设置。
    return !this.continuousPanel && edgeBlurPageTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurListTop);
  }

  private edgeBlurBottomEnabled(): boolean {
    return edgeBlurPageBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurListBottom);
  }

  private edgeBlurTopActive(): boolean {
    return this.renderActive !== false && this.edgeBlurTopEnabled();
  }

  private edgeBlurBottomActive(): boolean {
    return this.renderActive !== false && this.edgeBlurBottomEnabled();
  }

  build() {
    Column() {
      if (this.fixedChannel !== undefined) {
        List({ scroller: this.fixedScroller }) {
          ForEach([this.fixedChannel], (row: ChatListRowState) => {
            this.chatItem(row);
          }, (row: ChatListRowState): string => row.id.toString());
        }
        .width('100%').edgeEffect(EdgeEffect.None).scrollBar(BarState.Off)
        .onTouch((event: TouchEvent): void => { updateTouchHold(event.type); });
      }
      // Fixed viewport: archive and chats move together inside the same list.
      Stack() {
        this.chatList();
      }
      .width('100%')
      // 边缘虚化遵循用户设置与转场渲染门控；关闭或转场期间通过 ScrollEdgeBlurBinder 彻底摘除 linearGradientBlur。
      .attributeModifier(this.edgeBlur.bind(
        edgeBlurRadiusOf(this.edgeBlurTopActive() || this.edgeBlurBottomActive()),
        this.listViewH, this.edgeBlurTopActive(), this.edgeBlurBottomActive()))
      .onAreaChange((_old: Area, area: Area): void => {
        const h: number = Number(area.height);
        if (h > 0 && Math.abs(h - this.listViewH) > 0.5) {
          this.listViewH = h;
        }
        this.scheduleArchiveInitialPosition();
      })
      // 高度要比父容器多出 EDGE_OVERLAY_VP，再用 offset 把整块上提同样的量：
      // 视觉范围 = [内容区顶 - 95, 屏幕底]，顶部渐变的原点仍在屏幕最上沿、
      // 底部渐变的终点落到屏幕最底沿。若只用 offset 不改高度，下沿会跟着上移，
      // 底部虚化就停在悬浮胶囊上方；若改用负 margin 上提，又会把布局高度吃掉。
      .height(this.continuousPanel ? '100%' : 'calc(100% + ' + EDGE_OVERLAY_VP + 'vp)')
      .layoutWeight(this.continuousPanel ? 1 : 0)
      .offset({ y: this.continuousPanel ? 0 : -EDGE_OVERLAY_VP })
      .clip(this.continuousPanel);
    }
    .width('100%').layoutWeight(1)
    // A panel must not let archive reveal or spring overscroll paint into its header.
    .clip(this.continuousPanel);
  }
}
