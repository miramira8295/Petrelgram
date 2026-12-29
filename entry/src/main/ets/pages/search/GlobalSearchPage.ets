import { ForwardSheet } from '../chat/ForwardSheet';
import { HomeConversationPanel } from '../chatlist/HomeConversationPanel';
import { homeCardBottomMarginVp, homeCardMarginVp } from '../../util/pageMargin';
import {
  DESKTOP_DECOR_HEIGHT_VP, KEY_WINDOW_DECOR_HEIGHT_VP, KEY_WINDOW_TITLE_AVOID_RIGHT_VP
} from '../../util/windowDecorPolicy';
import { splitNavMaxWidth } from '../../util/splitMetrics';
import { contentSideGutter } from '../../util/contentWidth';
import { showToast } from '../../util/toast';
import { ShatterDeleteOverlay } from '../common/ShatterDeleteOverlay';
import { SearchChannelPicker } from './SearchChannelPicker';
import { GlobalSearchBar } from './GlobalSearchBar';
import { SearchScopeBar } from './SearchScopeBar';
import { SearchStateCard } from './SearchStateCard';
import {
  messageScopeRequest, channelSearchCursor, messageMatch, MessageMatch,
  SEARCH_TAB_RECENT, searchTabForQuery, SearchBarAvoidance, searchBarWindowAvoid, searchHit
} from '../../util/searchPresentation';
import { emptySearchPageAction, SEARCH_PAGE_EMPTY, SEARCH_PAGE_FETCH, SEARCH_PAGE_MORE } from '../../util/searchPresentation';
import { collapseFloatingVideo } from '../../util/floatingVideoRuntime';
import {
  HEIGHT_BP_LG, KEY_HEIGHT_BREAKPOINT, KEY_WINDOW_PORTRAIT, KEY_WIDTH_BREAKPOINT, WIDTH_BP_SM, isSplitByBreakpoint
} from '../../util/layoutBreakpoint';
import { adaptiveSheetPreferType } from '../../util/adaptiveSheet';
import { adaptiveMediaGridColumns, mediaGridColumnsTemplate } from '../../util/wideFoldableAdapt';
import { computeGridRestoreIndex } from '../../util/foldContinuity';
import { promptAction, router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { getTdClient } from '../../tdkit/Globals';
import { TdObject, TdRequest, TdError } from '../../tdkit/TdTypes';
import { GlobalSearchStore, SearchRow } from '../../store/GlobalSearchStore';
import { AvatarView } from '../chatlist/AvatarView';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { guardKey } from '../../util/keyGuard';
import {
  SearchAppRow, SearchChatRow, SearchFrequentCell, SearchMediaCell, SearchMessageRow
} from './SearchResultRows';
import { formatPreview } from '../../util/formatPreview';
import { formatTime } from '../../util/formatTime';
import {
  COLOR_PRIMARY,
  COLOR_TEXT_PRIMARY,
  COLOR_ICON_SECONDARY, COLOR_TEXT_SECONDARY,
  mainCardFill, mainPageFill
} from '../../util/theme';
import {
  KEY_APP_BG_ON, KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration, KEY_FORCE_SINGLE_COLUMN
} from '../../store/AppSettings';
import { plural, str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM,
  edgeBlurOtherBottomOn
} from '../../util/edgeBlurSetting';
import { logChatNavFailure } from '../../util/chatNav';
import { openConversationTarget } from '../../util/chatEntryNav';
import {
  SearchSession, forgetSearchSession, rememberSearchSession, takeSearchSession
} from '../../util/searchSession';
import { SEARCH_DEST_NAME } from '../../util/searchNav';
import { allocChatDestToken, markChatDestHidden, markChatDestShown } from '../../util/chatDestTracker';
import { NavStackLike, lastParamOfDest, stackOf } from '../../util/navStacks';
import { logE, logI } from '../../util/log';
import { readableContentWidth } from '../../util/contentWidth';
import { AppBackdrop } from '../common/AppBackdrop';
import { acquireKeyboardAvoidNone, releaseKeyboardAvoidNone } from '../../util/keyboardAvoidRuntime';

interface FoundItem {
  match?: MessageMatch;
  chatId: number;
  messageId: number;
  chatTitle: string;
  preview: string;
  date: number;
  // 媒体 tab extras (unused elsewhere).
  thumbPath: string;
  isVideo: boolean;
  duration: string;
  // chat avatar for list rows
  avatarPath: string;
  initials: string;
  isChannelChat: boolean; // resolved chat type — 频道 tab filters messages by it
  isGroupChat: boolean;
}

// Telegram global-search categories. Public post search belongs to 帖子;
// hashtag search is a mode of that tab, not a second visible category.
const TAB_COUNT: number = 10;
const TAB_CHATS: number = 0;
const TAB_MESSAGES: number = 1;
const TAB_DOWNLOADS: number = 9;
const TAB_APPS: number = 2;
const TAB_POSTS: number = 3;
const TAB_MEDIA: number = 4;
// 原来的「下载」页签（下标 5）搬去了「设置 › 下载中心」（2026-09-15），后面几个依次前移。
const TAB_LINKS: number = 5;
const TAB_FILES: number = 6;
const TAB_AUDIO: number = 7;
const TAB_VOICE: number = 8;
const SEARCH_PAGE_INSET: number = 12;
const SEARCH_RESULT_DIVIDER_INSET: number = 81;
const SEARCH_MSG_DIVIDER_INSET: number = 77;

// TDLib message filter for the typed-message tabs ('' = no filter).
function filterTypeForTab(tab: number): string {
  if (tab === TAB_MEDIA) {
    return 'searchMessagesFilterPhotoAndVideo';
  } else if (tab === TAB_LINKS) {
    return 'searchMessagesFilterUrl';
  } else if (tab === TAB_FILES) {
    return 'searchMessagesFilterDocument';
  } else if (tab === TAB_AUDIO) {
    return 'searchMessagesFilterAudio';
  } else if (tab === TAB_VOICE) {
    return 'searchMessagesFilterVoiceNote';
  }
  return '';
}

// mm:ss badge for video thumbnails.
function durationLabel(totalSeconds: number): string {
  const m = Math.floor(totalSeconds / 60);
  const s = totalSeconds % 60;
  return `${m}:${`${s}`.padStart(2, '0')}`;
}
const SEARCH_DEBOUNCE_MS: number = 300;
// Cap on pages fetched automatically when a tab's filter hides every hit.
const MAX_AUTO_PAGES: number = 5;

// 结果列表 LazyForEach 的身份与内容签名（见 KeyedListDataSource）。内容签名沿用原来 ForEach
// key 的字段，去掉了各容器自己的前缀——现在每个容器各有各的数据源，不会串。
function searchRowId(r: SearchRow): string {
  return `${r.chatId}`;
}

function searchRowKey(r: SearchRow): string {
  return `${r.chatId}_${r.title}_${r.subtitle}_${r.avatarPath}`;
}

// 应用行按机器人 userId 认。
function appRowId(r: SearchRow): string {
  return `${r.userId}`;
}

function appRowKey(r: SearchRow): string {
  return `${r.userId}_${r.title}_${r.subtitle}_${r.avatarPath}`;
}

function frequentCellKey(r: SearchRow): string {
  return `${r.chatId}_${r.title}_${r.avatarPath}`;
}

function foundItemId(it: FoundItem): string {
  return `${it.chatId}_${it.messageId}`;
}

function foundItemKey(it: FoundItem): string {
  return `${it.chatId}_${it.messageId}_${it.chatTitle}_${it.avatarPath}`;
}

function mediaItemKey(it: FoundItem): string {
  return `${it.chatId}_${it.messageId}_${it.chatTitle}_${it.thumbPath}`;
}

// Global search (Telegram-style): an empty query shows frequent contacts and
// recently opened chats; a typed query searches chats/channels by name or
// message content separately from public posts.
// 路由表（router_map.json）的 buildFunction 指向这里：搜索页现在是**聊天页签栈
// 里的一层**（issue #129），栈是 聊天列表 → 搜索 → 会话，从会话返回天然回到
// 还活着的搜索结果页。原来它是整页 router 页、点结果必须自己弹掉，返回也就
// 回不来了。
@Builder
export function GlobalSearchPageBuilder(): void {
  GlobalSearchPage();
}

@Component({ freezeWhenInactive: true })
export struct GlobalSearchPage {
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) private edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_OTHER_BOTTOM) private edgeBlurOtherBottom: string = EDGE_BLUR_FOLLOW;
  // 本页在栈里的位置由外壳给（NavDestination 的 onReady），关闭 = 弹自己。
  private navStack: NavPathStack | null = null;
  private readonly chatDestToken: number = allocChatDestToken();
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp(KEY_APP_BG_ON) private appWallpaperOn: boolean = false;
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @StorageProp(KEY_WINDOW_TITLE_AVOID_RIGHT_VP) private titleButtonAvoidRightVp: number = 0;
  @StorageProp(KEY_WINDOW_DECOR_HEIGHT_VP) private windowDecorHeightVp: number = 0;
  // 窗口宽（不是屏幕宽），限宽用。平板上把结果列拉满 2880px，头像贴最左、时间
  // 贴最右，眼睛要横扫整屏才读得完一行（设备截图实测）。
  @StorageProp('screenWidthVp') screenW: number = 360;
  // 设置里的「强制单栏」（宽屏也当手机用）。
  @StorageProp(KEY_FORCE_SINGLE_COLUMN) forceSingleColumn: boolean = false;
  @StorageProp('screenHeightVp') screenH: number = 780;
  // 系统断点（util/layoutBreakpoint）：分栏判据读它，不再按窗口宽高自己算。
  @StorageProp(KEY_WIDTH_BREAKPOINT) widthBp: number = WIDTH_BP_SM;
  @StorageProp(KEY_HEIGHT_BREAKPOINT) heightBp: number = HEIGHT_BP_LG;
  @StorageProp(KEY_WINDOW_PORTRAIT) windowPortrait: boolean = true;
  @StorageProp('keyboardHeightVp') @Watch('onRawKeyboardHeightChanged') private rawKeyboardH: number = 0;
  @State private listKeyboardInsetVp: number = 0;
  private pageTransitionExiting: boolean = false;
  private pageVisible: boolean = true;
  private disposed: boolean = false;
  private openActionSeq: number = 0;
  private openingGuardKey: string = '';
  // 下载列表和应用榜按 query 过滤，query 变了要同步它们的数据源（见 syncQueryFilteredData）。
  @State @Watch('syncQueryFilteredData') query: string = '';
  @State @Watch('syncTabFilteredData') tab: number = SEARCH_TAB_RECENT;
  // 底部边缘虚化按裁剪后的列表视口归一化。
  @State private listViewH: number = 0;
  @State private mediaGridW: number = 0;
  @State objectScope: string = 'all';
  @State messageScope: string = 'all';
  @State channelId: number = 0;
  @State channelTitle: string = '';
  @State channelAvatarPath: string = '';
  @State channelInitials: string = '';
  @State channelPickerOpen: boolean = false;
  @State private forwardSheetOpen: boolean = false;
  private forwardBackHandler: (() => boolean) | null = null;
  @State private forwardChatId: number = 0;
  @State private forwardMessageIds: number[] = [];
  @State private forwardSourceTitle: string = '';
  private searchFocused: boolean = false;
  @State searchPending: boolean = false;
  @State closingSearch: boolean = false;
  @State searchHeaderVisible: boolean = false;
  @State resultOpeningKey: string = '';
  @State @Watch('syncTopUsersData') topUsers: SearchRow[] = [];
  // 「最近打开」要剔掉已在「最近搜索」里的会话，所以 recent 变了两块都要同步（见 syncRecentData）。
  @State @Watch('syncRecentData') recent: SearchRow[] = [];
  @State @Watch('syncRecentlyOpenedData') recentlyOpened: SearchRow[] = [];
  @State topLoaded: boolean = false;
  @State recentLoaded: boolean = false;
  @State openedLoaded: boolean = false;
  @State topFailed: boolean = false;
  @State recentFailed: boolean = false;
  @State openedFailed: boolean = false;
  @State clearingRecent: boolean = false;
  @State @Watch('syncChatResultsData') chatResults: SearchRow[] = [];
  @State chatSearching: boolean = false;
  @State chatSearchFailed: boolean = false;
  @State @Watch('syncJoinedChannelsData') joinedChannels: SearchRow[] = [];
  @State @Watch('syncSimilarChannelsData') similarChannels: SearchRow[] = [];
  @State @Watch('syncAppsData') apps: SearchRow[] = [];
  @State joinedLoaded: boolean = false;
  @State similarLoaded: boolean = false;
  @State appsLoaded: boolean = false;
  @State joinedFailed: boolean = false;
  @State similarFailed: boolean = false;
  @State appsFailed: boolean = false;
  // 帖子 (message) search state.
  @State @Watch('syncFoundItemsData') items: FoundItem[] = [];
  @State loading: boolean = false;
  @State pagingBusy: boolean = false;
  @State messageError: string = '';
  @State pagingError: boolean = false;
  @State loadedPageCount: number = 0;
  @State nextOffset: string = '';
  @State searchedOnce: boolean = false;
  private nowSec: number = Math.floor(Date.now() / 1000);
  private seq: number = 0;
  private searchTraceId: string = String(Date.now());
  private lastSearchTraceState: string = '';
  private failedPagingOffset: string = '';
  private autoPages: number = 0; // consecutive auto-fetched pages that rendered nothing
  private debounceTimer: number = -1;
  private searchHeaderTimer: number = -1;
  private closeSearchTimer: number = -1;
  private hashtagSearchSeq: number = 0;
  private postsQuotaSeq: number = 0;
  private resultOpeningTimer: number = -1;
  @State private deletingRecentKey: string = '';
  @State private deleteEffectVisible: boolean = false;
  @State private deleteSnapshotReady: boolean = false;
  private pendingRecentDelete: (() => void) | null = null;
  private landingScroller: ListScroller = new ListScroller();
  private clearRecentDialogOpen: boolean = false;
  private clearOpenedDialogOpen: boolean = false;
  private store: GlobalSearchStore | null = null;
  private unsub: (() => void) | null = null;
  // 各结果分组使用独立数据源，避免列表身份互相覆盖。
  private joinedChannelsData: KeyedListDataSource<SearchRow> = new KeyedListDataSource<SearchRow>('gs-joined');
  private similarChannelsData: KeyedListDataSource<SearchRow> = new KeyedListDataSource<SearchRow>('gs-similar');
  private combinedChatsData: KeyedListDataSource<SearchRow> = new KeyedListDataSource<SearchRow>('gs-chats');
  private messageItemsData: KeyedListDataSource<FoundItem> = new KeyedListDataSource<FoundItem>('gs-messages');
  private combinedMessagesData: KeyedListDataSource<FoundItem> = new KeyedListDataSource<FoundItem>('gs-combined-messages');
  private mediaItemsData: KeyedListDataSource<FoundItem> = new KeyedListDataSource<FoundItem>('gs-media');
  private topUsersData: KeyedListDataSource<SearchRow> = new KeyedListDataSource<SearchRow>('gs-top');
  private localNamesData: KeyedListDataSource<SearchRow> = new KeyedListDataSource<SearchRow>('gs-local-names');
  private publicNamesData: KeyedListDataSource<SearchRow> = new KeyedListDataSource<SearchRow>('gs-public-names');
  private recentData: KeyedListDataSource<SearchRow> = new KeyedListDataSource<SearchRow>('gs-recent');
  private recentlyOpenedData: KeyedListDataSource<SearchRow> = new KeyedListDataSource<SearchRow>('gs-opened');
  private appsData: KeyedListDataSource<SearchRow> = new KeyedListDataSource<SearchRow>('gs-apps');
  private combinedAppsData: KeyedListDataSource<SearchRow> = new KeyedListDataSource<SearchRow>('gs-combined-apps');

  @Styles
  resultRowNormalStyle() {
    .backgroundColor(Color.Transparent)
  }

  @Styles
  resultRowPressedStyle() {
    .backgroundColor(mainCardFill(this.appWallpaperOn, true))
  }

  @Styles
  mediaResultNormalStyle() {
    .opacity(1)
  }

  @Styles
  mediaResultPressedStyle() {
    .opacity(0.82)
  }

  @Styles
  landingActionNormalStyle() {
    .backgroundColor(Color.Transparent)
  }

  @Styles
  landingActionPressedStyle() {
    .backgroundColor(mainCardFill(this.appWallpaperOn, true))
  }

  @Styles
  retryActionNormalStyle() {
    .backgroundColor($r('app.color.search_chip_bg'))
    .opacity(1)
  }

  @Styles
  retryActionPressedStyle() {
    .backgroundColor($r('app.color.press_overlay'))
    .opacity(0.78)
  }

  private traceMessageSearch(event: string, detail: string = ''): void {
    logI(`[MessageSearch] trace=v2-${this.searchTraceId} seq=${this.seq} event=${event} ` + detail);
  }

  private traceMessageState(event: string): void {
    const state = `tab=${this.tab} scope=${this.messageScope} fixedChat=${this.channelId !== 0} ` +
      `rows=${this.items.length} visible=${this.visibleItems().length} ` +
      `unresolved=${this.items.filter((it: FoundItem): boolean => it.chatTitle === '').length} ` +
      `published=${this.messageItemsData.totalCount()} busy=${this.loading || this.pagingBusy} ` +
      `failed=${this.messageError !== '' || this.pagingError} searched=${this.searchedOnce} ` +
      `more=${this.nextOffset !== ''} autoPages=${this.autoPages} action=${this.emptyPageAction()}`;
    const signature = `${this.seq}:${state}`;
    if (signature === this.lastSearchTraceState) { return; }
    this.lastSearchTraceState = signature;
    this.traceMessageSearch(event, state);
  }

  private onTabSelected(index: number): void {
    if (this.debounceTimer !== -1) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = -1;
    }
    this.searchPending = false;
    this.tab = index;
    this.traceMessageSearch('select-tab', `tab=${index}`);
    this.hashtagSearchSeq++;
    this.postsQuotaSeq++;
    this.runSearch();
  }

  private onRawKeyboardHeightChanged(): void {
    if (!this.pageTransitionExiting) {
      this.listKeyboardInsetVp = this.rawKeyboardH;
    }
  }

  private panelBottomMarginVp(): number {
    return this.physicalEnvelope()
      ? 0
      : homeCardBottomMarginVp(this.widthBp, this.bottomSafe);
  }

  private listBottomOffset(base: number = 8): number {
    const restBase: number = this.physicalEnvelope() ? this.bottomSafe + base : base;
    if (this.listKeyboardInsetVp <= 0) {
      return restBase;
    }
    return Math.max(restBase, this.listKeyboardInsetVp - this.panelBottomMarginVp() + base);
  }

  aboutToAppear(): void {
    this.disposed = false;
    this.pageVisible = true;
    this.pageTransitionExiting = false;
    this.listKeyboardInsetVp = this.rawKeyboardH;
    acquireKeyboardAvoidNone(this.chatDestToken, this.getUIContext());
    this.traceMessageSearch('open', 'diagnostics=message-search-v2');
    if (this.closeSearchTimer !== -1) {
      clearTimeout(this.closeSearchTimer);
      this.closeSearchTimer = -1;
    }
    this.closingSearch = false;
    this.resetResultOpening();
    this.searchHeaderVisible = false;
    this.searchHeaderTimer = setTimeout((): void => {
      this.searchHeaderTimer = -1;
      this.searchHeaderVisible = true;
    }, powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 30));
    const store = new GlobalSearchStore(getTdClient());
    this.store = store;
    this.unsub = store.subscribe(() => {
      const removedRecent = store.recent.length < this.recent.length ||
        store.recentlyOpened.length < this.recentlyOpened.length;
      this.topUsers = store.topUsers;
      if (removedRecent && this.query.trim() === '' && !this.closingSearch) {
        // DELETE 通知与行退出在同一动画事务内发布，交给 List 保持存活行的位置。
        // 不再布局后 scrollTo 旧绝对偏移，避免先补位、再被拉回。
        this.getUIContext().animateTo({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
          curve: Curve.EaseOut
        }, (): void => {
          this.recent = store.recent;
          this.recentlyOpened = store.recentlyOpened;
        });
      } else {
        this.recent = store.recent;
        this.recentlyOpened = store.recentlyOpened;
      }
      this.topLoaded = store.topLoaded;
      this.recentLoaded = store.recentLoaded;
      this.openedLoaded = store.openedLoaded;
      this.topFailed = store.topFailed;
      this.recentFailed = store.recentFailed;
      this.openedFailed = store.openedFailed;
      this.chatResults = store.results;
      this.chatSearching = store.searching;
      this.chatSearchFailed = store.searchFailed;
      this.joinedChannels = store.joinedChannels;
      this.similarChannels = store.similarChannels;
      this.apps = store.apps;
      this.joinedLoaded = store.joinedLoaded;
      this.similarLoaded = store.similarLoaded;
      this.appsLoaded = store.appsLoaded;
      this.joinedFailed = store.joinedFailed;
      this.similarFailed = store.similarFailed;
      this.appsFailed = store.appsFailed;
    });
    store.open();
    const params: Record<string, Object> | undefined = this.entryParams();
    const q = params !== undefined ? (params['query'] as string | undefined) : undefined;
    if (q !== undefined && q !== '') {
      // Hashtag entry — straight into the 帖子 (global posts) tab.
      this.query = q;
      this.tab = TAB_POSTS;
      this.searchMessages('');
      forgetSearchSession(); // 带关键词进来的（话题跳转等），别被上次的覆盖
      return;
    }
    // 上次点开结果时记下的关键词与分页，时效内自动填回并重跑一次（issue #129）。
    // 结果本身不存快照——那些条目挂着实时订阅，存下来只会显示过期数据。
    const restored: SearchSession | null = takeSearchSession(Date.now());
    if (restored !== null) {
      this.query = restored.query;
      this.tab = searchTabForQuery(restored.query, restored.tab);
      this.objectScope = restored.objectScope ?? 'all'; this.messageScope = restored.messageScope ?? 'all';
      this.channelId = restored.channelId ?? 0;
      this.channelTitle = restored.channelTitle ?? '';
      const trimmedTitle: string = this.channelTitle.trim();
      this.channelInitials = trimmedTitle.length > 0 ? trimmedTitle.substring(0, 1).toUpperCase() : '';
      this.channelAvatarPath = this.channelId !== 0 ? (this.avatarCache.get(this.channelId) ?? '') : '';
      if (this.channelId !== 0) {
        this.resolveTitle(this.channelId);
      }
      this.runSearch();
    }
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.pageVisible = false;
    this.pageTransitionExiting = true;
    this.openActionSeq++;
    releaseKeyboardAvoidNone(this.chatDestToken, this.rawKeyboardH > 0 || this.searchFocused, this.getUIContext());
    markChatDestHidden(this.chatDestToken, true);
    this.traceMessageState('leave');
    // 离页不丢掉已经确认的删除操作，也不把旧动画带到下一次打开。
    this.finishRecentDeleteEffect();
    this.deletingRecentKey = '';

    this.channelPickerOpen = false;
    if (this.debounceTimer !== -1) { clearTimeout(this.debounceTimer); this.debounceTimer = -1; }
    if (this.searchHeaderTimer !== -1) {
      clearTimeout(this.searchHeaderTimer);
      this.searchHeaderTimer = -1;
    }
    if (this.closeSearchTimer !== -1) {
      clearTimeout(this.closeSearchTimer);
      this.closeSearchTimer = -1;
    }
    this.resetResultOpening();
    this.cancelInFlight();
    this.hashtagSearchSeq++;
    this.postsQuotaSeq++;
    this.searchPending = false;
    this.searchFocused = false;
    this.clearingRecent = false;
    this.clearRecentDialogOpen = false;
    this.clearOpenedDialogOpen = false;
    this.closingSearch = false;
    this.searchHeaderVisible = false;
    if (this.unsub !== null) { this.unsub(); this.unsub = null; }
    if (this.store !== null) { this.store.close(); this.store = null; }
  }

  private onQueryChanged(v: string): void {
    this.tab = searchTabForQuery(v, this.tab);
    this.query = v;
    this.traceMessageSearch('query-change', `length=${v.trim().length} tab=${this.tab}`);
    if (this.debounceTimer !== -1) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = -1;
    }
    this.hashtagSearchSeq++;
    this.postsQuotaSeq++;
    this.cancelInFlight();
    this.items = [];
    this.hashtagPosts = [];
    this.searchedOnce = false;
    this.autoPages = 0;
    this.postsQuota = '';
    if (this.store !== null) {
      this.store.searchChats('');
    }
    if (v.trim() === '') {
      this.searchPending = false;
      this.runSearch();
      return;
    }
    this.searchPending = true;
    this.debounceTimer = setTimeout(() => {
      this.debounceTimer = -1;
      this.searchPending = false;
      this.runSearch();
    }, SEARCH_DEBOUNCE_MS);
  }

  private submitSearch(): void {
    if (this.debounceTimer !== -1) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = -1;
    }
    this.searchPending = false;
    if (this.tab === TAB_POSTS && this.query.trim() !== '') {
      this.searchMessages('');
    } else {
      this.runSearch();
    }
  }

  private clearSearch(): void {
    if (this.query === '') {
      return;
    }
    if (this.debounceTimer !== -1) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = -1;
    }
    this.searchPending = false;
    this.hashtagSearchSeq++;
    this.postsQuotaSeq++;
    this.tab = SEARCH_TAB_RECENT;
    this.query = '';
    this.chatResults = [];
    this.items = [];
    this.hashtagPosts = [];
    this.searchedOnce = false;
    this.autoPages = 0;
    this.postsQuota = '';
    if (this.store !== null) {
      this.store.searchChats('');
    }
    this.runSearch();
  }

  private closeSearch(): void {
    if (this.closingSearch) {
      return;
    }
    this.pageTransitionExiting = true;
    this.openActionSeq++;
    this.resetResultOpening();
    if (this.debounceTimer !== -1) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = -1;
    }
    this.searchPending = false;
    this.hashtagSearchSeq++;
    this.postsQuotaSeq++;
    this.cancelInFlight();
    if (this.store !== null) {
      this.store.searchChats('');
    }
    // 点「取消」是明确要离开搜索，别在下次打开时把上次的关键词又端上来。
    forgetSearchSession();
    this.closingSearch = true;
    this.closeSearchTimer = setTimeout((): void => {
      this.closeSearchTimer = -1;
      this.closingSearch = false;
    }, 650);
    try {
      this.closeSelf();
    } catch (caught) {
      if (this.closeSearchTimer !== -1) {
        clearTimeout(this.closeSearchTimer);
        this.closeSearchTimer = -1;
      }
      this.closingSearch = false;
      logE(`GlobalSearchPage.closeSearch failed: ${caught}`);
    }
  }

  private searchPlaceholder(): string {
    if (this.tab === SEARCH_TAB_RECENT) { return str('fe_search_hint'); }
    if (this.tab === TAB_MEDIA) {
      return str('gs_search_media');
    }
    if (this.tab === TAB_LINKS) {
      return str('gs_search_links');
    }
    if (this.tab === TAB_FILES) {
      return str('gs_search_files');
    }
    if (this.tab === TAB_AUDIO || this.tab === TAB_VOICE) {
      return str('gs_search_audio');
    }
    if (this.tab === TAB_POSTS) {
      return str('gs_search_posts');
    }
    if (this.tab === TAB_MESSAGES) { return str('gs_search_message_content'); }
    if (this.tab === TAB_APPS) { return str('gs_search_app_names'); }
    if (this.tab === TAB_DOWNLOADS) { return str('gs_search_downloads'); }
    return str('gs_search_names');
  }

  private searchBusy(): boolean {
    if (this.searchPending) {
      return true;
    }
    if (this.tab === TAB_CHATS || this.tab === TAB_MESSAGES) {
      return this.chatSearching || this.loading;
    }
    return this.loading;
  }

  // Rows the current tab actually shows: the 频道 tab keeps only messages from
  // channels, so a page of hits can render as nothing at all.
  private visibleItems(): FoundItem[] {
    const resolved = this.items.filter((it: FoundItem) => it.chatTitle !== '');
    return resolved;
  }

  private visibleHashtagPosts(): FoundItem[] {
    return this.hashtagPosts.filter((it: FoundItem) => it.chatTitle !== '');
  }

  private resolvingMessageRows(): boolean {
    return this.items.some((it: FoundItem) => it.chatTitle === '');
  }

  private emptyPageAction(): string {
    return emptySearchPageAction({
      searched: this.searchedOnce, busy: this.loading || this.pagingBusy,
      failed: this.pagingError || this.messageError !== '', resolving: this.resolvingMessageRows(),
      visibleCount: this.visibleItems().length, nextOffset: this.nextOffset, automaticPages: this.autoPages
    }, MAX_AUTO_PAGES);
  }

  // Empty pages need continuation in every message scope, including All.
  private maybeAutoPage(): void {
    if (this.disposed || !this.pageVisible || this.closingSearch) { return; }
    if (this.tab !== TAB_MESSAGES && !this.isFilterTab()) { return; }
    if (this.emptyPageAction() !== SEARCH_PAGE_FETCH) { return; }
    this.traceMessageState('auto-page');
    this.autoPages += 1;
    this.searchMessages(this.nextOffset);
  }

  private searchExhausted(): boolean {
    return this.emptyPageAction() === SEARCH_PAGE_EMPTY;
  }

  private continueEmptySearch(): void {
    const action = this.emptyPageAction();
    if (action !== SEARCH_PAGE_FETCH && action !== SEARCH_PAGE_MORE) { return; }
    this.traceMessageState('manual-page');
    this.autoPages = 0;
    this.searchMessages(this.nextOffset);
  }

  private isFilterTab(): boolean {
    return filterTypeForTab(this.tab) !== '';
  }

  private mergeFoundItems(current: FoundItem[], fresh: FoundItem[], replace: boolean): FoundItem[] {
    const merged: FoundItem[] = replace ? [] : [...current];
    const seen: Set<string> = new Set<string>();
    for (const item of merged) {
      seen.add(`${item.chatId}:${item.messageId}`);
    }
    for (const item of fresh) {
      const key = `${item.chatId}:${item.messageId}`;
      if (!seen.has(key)) {
        seen.add(key);
        merged.push(item);
      }
    }
    return merged;
  }


  // Abandon whatever is in flight: the response of a superseded request must
  // neither land in the list nor leave the spinner running. Every path that
  // returns without starting a new request has to call this — a stale `loading`
  // is what makes a tab spin forever.
  private cancelInFlight(): void {
    this.traceMessageSearch('cancel', `busy=${this.loading || this.pagingBusy}`);
    this.seq++;
    this.pagingBusy = false;
    this.loading = false;
    this.messageError = '';
    this.pagingError = false;
    this.failedPagingOffset = '';
    this.loadedPageCount = 0;
    this.nextOffset = '';
  }

  private retryMessageSearch(): void {
    if (!this.loading) {
      this.searchMessages('');
    }
  }

  private retryPaging(): void {
    if (!this.loading && !this.pagingBusy && this.failedPagingOffset !== '') {
      this.searchMessages(this.failedPagingOffset);
    }
  }

  private retryChatSearch(): void {
    if (this.store !== null && this.query.trim() !== '') {
      this.store.searchChats(this.query, this.tab === TAB_APPS ? 'bot' : this.objectScope);
    }
  }

  private runSearch(): void {
    this.traceMessageSearch('dispatch', `tab=${this.tab} scope=${this.messageScope} length=${this.query.trim().length}`);
    if (this.query.trim() === '') {
      this.cancelInFlight();
      this.items = [];
      this.hashtagPosts = [];
      this.searchedOnce = false;
      this.store?.searchChats('');
      return;
    }
    if (this.tab === TAB_POSTS) {
      if (this.query.trim().startsWith('#') && this.query.trim().length > 1) {
        // A hashtag is another mode of the official 帖子 tab. It uses TDLib's
        // tag endpoint immediately and does not consume keyword-search quota.
        this.searchMessages('');
      } else {
        // Keyword post search burns server quota — never auto-fire; typing
        // resets back to the prompt with its explicit 搜索 button.
        this.cancelInFlight();
        this.searchedOnce = false;
        this.items = [];
        this.loadPostsQuota();
      }
    } else if (this.tab === TAB_MESSAGES || this.isFilterTab()) {
      this.searchMessages('');
    } else {
      this.cancelInFlight(); this.items = []; this.hashtagPosts = []; this.searchedOnce = false;
      if (this.tab === TAB_CHATS || this.tab === TAB_APPS) { this.store?.searchChats(this.query, this.tab === TAB_APPS ? 'bot' : this.objectScope); }
    }
  }

  @State postsQuota: string = '';

  // Remaining free public-post searches today (field names probed defensively —
  // the raw object is logged for calibration).
  private loadPostsQuota(): void {
    const requestSeq = ++this.postsQuotaSeq;
    const requestQuery = this.query.trim();
    const req: TdRequest = { '@type': 'getPublicPostSearchLimits' };
    req['query'] = requestQuery;
    getTdClient().send(req).then((res: TdObject) => {
      if (requestSeq !== this.postsQuotaSeq || this.query.trim() !== requestQuery) {
        return;
      }
      logI(`GlobalSearchPage.postSearchLimits: ${JSON.stringify(res)}`);
      const remaining = (res['remaining_free_query_count'] as number | undefined)
        ?? ((res['remaining_count'] as number | undefined)
          ?? ((res['free_query_count'] as number | undefined) ?? -1));
      this.postsQuota = remaining >= 0 ? plural('gs_free_left', remaining, remaining) : '';
    }).catch((e: TdError) => {
      logE(`GlobalSearchPage.getPublicPostSearchLimits failed: ${e.message}`);
    });
  }

  private searchMessages(offset: string): void {
    const q = this.query.trim();
    const filterType = filterTypeForTab(this.tab);
    // posts: quota-limited keyword post search; tagposts: hashtag mode of the
    // same 帖子 tab; filter: typed tabs (query optional); all: the 消息
    // section under 聊天/频道/应用.
    const mode: string = this.tab === TAB_POSTS
      ? (q.startsWith('#') ? 'tagposts' : 'posts')
      : (filterType !== '' ? 'filter' : 'all');
    if (q === '' && mode !== 'filter') {
      this.cancelInFlight();
      this.items = [];
      this.searchedOnce = false;
      return;
    }
    if (offset !== '') {
      // Scroll-driven pagination: one in-flight page at a time.
      if (this.loading || this.pagingBusy) {
        return;
      }
      this.pagingBusy = true;
      this.pagingError = false;
      this.failedPagingOffset = '';
    } else {
      // A category/query change is a new result set. Never expose rows from
      // the previous category if this first page subsequently fails.
      this.pagingBusy = false;
      this.pagingError = false;
      this.failedPagingOffset = '';
      this.messageError = '';
      this.items = [];
      this.nextOffset = '';
      this.searchedOnce = false;
      this.loadedPageCount = 0;
      this.autoPages = 0;
    }
    const seq = ++this.seq;
    this.loading = offset === '';
    const scoped = this.tab === TAB_MESSAGES && this.channelId !== 0;
    const req: TdRequest = mode === 'posts' ? { '@type': 'searchPublicPosts' }
      : (mode === 'tagposts' ? { '@type': 'searchPublicMessagesByTag' } :
        messageScopeRequest(q, this.tab === TAB_MESSAGES ? this.messageScope : 'all', scoped ? this.channelId : 0, offset));
    if (mode === 'filter' || mode === 'all') {
      // **不设 chat_list**（issue #139）：TDLib 省略这一项时搜的是**所有**会话
      // 列表，归档里的消息才搜得到。原来固定 chatListMain，归档会话的内容一条
      // 都出不来，而官方客户端的全局搜索是含归档的。
      if (filterType !== '') {
        req['filter'] = { '@type': filterType } as TdObject;
      }
    }
    if (mode === 'tagposts') {
      // The hashtag API wants a tag — prefix bare keywords with '#'.
      req['tag'] = q.startsWith('#') ? q : `#${q}`;
    } else {
      req['query'] = q;
    }
    if (!scoped) { req['offset'] = offset; }
    req['limit'] = 30;
    const startedAt = Date.now();
    this.traceMessageSearch('request', `type=${req['@type']} tab=${this.tab} scope=${this.messageScope} ` +
      `fixedChat=${scoped} first=${offset === ''} length=${q.length} filter=${filterType || 'none'}`);
    getTdClient().send(req).then((res: TdObject) => {
      if (seq !== this.seq) {
        this.traceMessageSearch('stale-response', `requestSeq=${seq} elapsedMs=${Date.now() - startedAt}`);
        return;
      }
      this.pagingBusy = false;
      this.loading = false;
      this.messageError = '';
      this.pagingError = false;
      this.failedPagingOffset = '';
      this.searchedOnce = true;
      const responseOffset = scoped ? channelSearchCursor(res, offset) : (res['next_offset'] as string | undefined) ?? '';
      // A non-advancing cursor would otherwise retrigger forever at the same
      // scroll position.
      this.nextOffset = responseOffset === offset ? '' : responseOffset;
      this.loadedPageCount = offset === '' ? 1 : this.loadedPageCount + 1;
      const msgs = (res['messages'] as TdObject[] | undefined) ?? [];
      const fresh: FoundItem[] = [];
      for (const m of msgs) {
        const item = this.parseFoundMessage(m);
        if (item === null) {
          continue;
        }
        if (this.tab === TAB_MEDIA) {
          this.parseMediaThumb(m, item);
        }
        fresh.push(item);
      }
      this.traceMessageSearch('response', `requestSeq=${seq} elapsedMs=${Date.now() - startedAt} ` +
        `type=${res['@type']} page=${this.loadedPageCount} returned=${msgs.length} accepted=${fresh.length} ` +
        `discarded=${msgs.length - fresh.length} total=${res['total_count']} ` +
        `rawMore=${responseOffset !== ''} repeatedCursor=${responseOffset !== '' && responseOffset === offset}`);
      this.items = this.mergeFoundItems(this.items, fresh, offset === '');
      if (mode === 'posts') {
        this.loadPostsQuota(); // a search just burned one — refresh the count
      }
      // getChat still resolves the title/avatar and defensively verifies the
      // type, while TDLib already limits the 频道 tab to channel messages.
      if (offset === '') {
        this.autoPages = 0;
      }
      this.traceMessageState('settled');
      this.maybeAutoPage();
    }).catch((e: TdError) => {
      if (seq !== this.seq) {
        this.traceMessageSearch('stale-error', `requestSeq=${seq} code=${e.code}`);
        return;
      }
      this.pagingBusy = false;
      this.loading = false;
      this.searchedOnce = true;
      if (offset === '') {
        this.messageError = str('gs_search_failed_network');
        this.nextOffset = '';
      } else {
        this.pagingError = true;
        this.failedPagingOffset = offset;
      }
      this.traceMessageSearch('request-error', `requestSeq=${seq} code=${e.code} elapsedMs=${Date.now() - startedAt}`);
      this.traceMessageState('failed');
      logE(`GlobalSearchPage.searchMessages failed: ${e.message}`);
    });
  }

  private parseFoundMessage(m: TdObject): FoundItem | null {
    const chatId = (m['chat_id'] as number | undefined) ?? 0;
    const messageId = (m['id'] as number | undefined) ?? 0;
    if (chatId === 0 || messageId === 0) {
      return null;
    }
    this.resolveTitle(chatId);
    const cachedTitle = this.titles.get(chatId) ?? '';
    return {
      chatId, messageId, chatTitle: cachedTitle,
      preview: formatPreview(m), match: messageMatch(m),
      date: (m['date'] as number | undefined) ?? 0,
      thumbPath: '', isVideo: false, duration: '',
      avatarPath: this.avatarCache.get(chatId) ?? '',
      initials: cachedTitle.length > 0 ? cachedTitle.substring(0, 1).toUpperCase() : '?',
      isChannelChat: this.channelFlags.get(chatId) ?? false,
      isGroupChat: this.groupFlags.get(chatId) ?? false
    };
  }

  // #tag queries: public posts carrying the hashtag, previewed above the
  // regular results ("公开贴文") with a 显示更多 expander.
  @State hashtagPosts: FoundItem[] = [];

  private loadHashtagPosts(offset: string): void {
    const tag = this.query.trim();
    const requestSeq = ++this.hashtagSearchSeq;
    const req: TdRequest = { '@type': 'searchPublicMessagesByTag' };
    req['tag'] = tag;
    req['offset'] = offset;
    req['limit'] = 5;
    getTdClient().send(req).then((res: TdObject) => {
      if (requestSeq !== this.hashtagSearchSeq || this.query.trim() !== tag) {
        return;
      }
      const msgs = (res['messages'] as TdObject[] | undefined) ?? [];
      const fresh: FoundItem[] = [];
      for (const m of msgs) {
        const item = this.parseFoundMessage(m);
        if (item !== null) {
          fresh.push(item);
        }
      }
      this.hashtagPosts = this.mergeFoundItems(this.hashtagPosts, fresh, offset === '');
    }).catch((e: TdError) => {
      logE(`GlobalSearchPage.searchPublicMessagesByTag failed: ${e.message}`);
    });
  }

  // 媒体 grid: extract the thumbnail file (photo 'm' size / video thumbnail)
  // and kick its download; the cell fills in when the file lands.
  private parseMediaThumb(m: TdObject, item: FoundItem): void {
    const content = m['content'] as TdObject | undefined;
    if (content === undefined) {
      return;
    }
    let thumbId = 0;
    const photo = content['photo'] as TdObject | undefined;
    if (photo !== undefined) {
      const sizes = (photo['sizes'] as TdObject[] | undefined) ?? [];
      let pick: TdObject | undefined = undefined;
      for (const s of sizes) {
        if ((s['type'] as string | undefined) === 'm') {
          pick = s;
        }
      }
      if (pick === undefined && sizes.length > 0) {
        pick = sizes[0];
      }
      const f = pick !== undefined ? (pick['photo'] as TdObject | undefined) : undefined;
      thumbId = f !== undefined ? ((f['id'] as number | undefined) ?? 0) : 0;
    }
    const video = content['video'] as TdObject | undefined;
    if (video !== undefined) {
      item.isVideo = true;
      item.duration = durationLabel((video['duration'] as number | undefined) ?? 0);
      const thumb = video['thumbnail'] as TdObject | undefined;
      const f = thumb !== undefined ? (thumb['file'] as TdObject | undefined) : undefined;
      thumbId = f !== undefined ? ((f['id'] as number | undefined) ?? 0) : 0;
    }
    if (thumbId === 0) {
      return;
    }
    const req: TdRequest = { '@type': 'downloadFile' };
    req['file_id'] = thumbId;
    req['priority'] = 1;
    req['synchronous'] = true;
    getTdClient().send(req).then((f: TdObject) => {
      if (this.disposed) {
        return;
      }
      const local = f['local'] as TdObject | undefined;
      const path = local !== undefined ? ((local['path'] as string | undefined) ?? '') : '';
      if (path === '') {
        return;
      }
      this.items = this.items.map((it: FoundItem): FoundItem =>
        it.chatId === item.chatId && it.messageId === item.messageId
        ? {
          chatId: it.chatId, messageId: it.messageId, chatTitle: it.chatTitle,
          preview: it.preview, match: it.match, date: it.date,
          thumbPath: path, isVideo: it.isVideo, duration: it.duration,
          avatarPath: it.avatarPath, initials: it.initials,
          isChannelChat: it.isChannelChat, isGroupChat: it.isGroupChat
        } : it);
    }).catch((e: TdError) => {
      logE(`GlobalSearchPage.mediaThumb failed: ${e.message}`);
    });
  }

  // Resolved-chat caches. All three must be cached together: resolveTitle()
  // short-circuits on a title cache hit, so anything it resolves but does not
  // cache (the channel flag, once) would stay at its default on every later
  // search — which silently emptied the 频道 tab, whose message section filters
  // on exactly that flag.
  private titles: Map<number, string> = new Map();
  private avatarCache: Map<number, string> = new Map();
  private channelFlags: Map<number, boolean> = new Map();
  private groupFlags: Map<number, boolean> = new Map();

  private resolveTitle(chatId: number): void {
    if (this.titles.has(chatId)) {
      return;
    }
    this.titles.set(chatId, '');
    const req: TdRequest = { '@type': 'getChat' };
    req['chat_id'] = chatId;
    getTdClient().send(req).then((chat: TdObject) => {
      if (this.disposed) {
        return;
      }
      const title = (chat['title'] as string | undefined) ?? '';
      this.titles.set(chatId, title);
      if (this.channelId === chatId) {
        if (this.channelTitle === '' && title !== '') {
          this.channelTitle = title;
        }
        const trimmed: string = (this.channelTitle !== '' ? this.channelTitle : title).trim();
        if ((this.channelInitials === '' || this.channelInitials === '?') && trimmed.length > 0) {
          this.channelInitials = trimmed.substring(0, 1).toUpperCase();
        }
      }
      this.traceMessageSearch('chat-resolved', `hasTitle=${title !== ''} ` +
        `affected=${this.items.filter((it: FoundItem): boolean => it.chatId === chatId).length}`);
      const type = chat['type'] as TdObject | undefined;
      const typeName = (type?.['@type'] as string | undefined) ?? '';
      const isChannel = typeName === 'chatTypeSupergroup' &&
        (((type as TdObject)['is_channel'] as boolean | undefined) ?? false);
      const isGroup = typeName === 'chatTypeBasicGroup' || (typeName === 'chatTypeSupergroup' && !isChannel);
      this.channelFlags.set(chatId, isChannel);
      this.groupFlags.set(chatId, isGroup);
      this.patchItems(chatId, (it: FoundItem): FoundItem => ({
        chatId: it.chatId, messageId: it.messageId, chatTitle: title,
        preview: it.preview, match: it.match, date: it.date,
        thumbPath: it.thumbPath, isVideo: it.isVideo, duration: it.duration,
        avatarPath: it.avatarPath,
        initials: title.length > 0 ? title.substring(0, 1).toUpperCase() : '?',
        isChannelChat: isChannel,
        isGroupChat: isGroup
      }));
      this.maybeAutoPage();
      const photo = chat['photo'] as TdObject | undefined;
      const small = photo !== undefined ? (photo['small'] as TdObject | undefined) : undefined;
      const fileId = small !== undefined ? ((small['id'] as number | undefined) ?? 0) : 0;
      if (fileId > 0) {
        const dl: TdRequest = { '@type': 'downloadFile' };
        dl['file_id'] = fileId;
        dl['priority'] = 1;
        dl['synchronous'] = true;
        getTdClient().send(dl).then((f: TdObject) => {
          if (this.disposed) {
            return;
          }
          const local = f['local'] as TdObject | undefined;
          const path = local !== undefined ? ((local['path'] as string | undefined) ?? '') : '';
          if (path !== '') {
            this.avatarCache.set(chatId, path);
            if (this.channelId === chatId) {
              this.channelAvatarPath = path;
            }
            this.patchItems(chatId, (it: FoundItem): FoundItem => ({
              chatId: it.chatId, messageId: it.messageId, chatTitle: it.chatTitle,
              preview: it.preview, match: it.match, date: it.date,
              thumbPath: it.thumbPath, isVideo: it.isVideo, duration: it.duration,
              avatarPath: path, initials: it.initials,
              isChannelChat: it.isChannelChat, isGroupChat: it.isGroupChat
            }));
          }
        }).catch((e: TdError) => {
          logE(`GlobalSearchPage.avatar download failed: ${e.message}`);
        });
      }
    }).catch((e: TdError) => {
      if (this.disposed) {
        return;
      }
      // A permanently unresolved row keeps the whole result screen in its
      // loading branch. Drop only that chat's unusable hits and allow paging or
      // the empty/error state to settle; a later search may resolve it again.
      this.traceMessageSearch('chat-error', `code=${e.code} ` +
        `dropped=${this.items.filter((it: FoundItem): boolean => it.chatId === chatId).length}`);
      this.titles.delete(chatId);
      this.channelFlags.delete(chatId);
      this.groupFlags.delete(chatId);
      this.items = this.items.filter((it: FoundItem) => it.chatId !== chatId);
      this.hashtagPosts = this.hashtagPosts.filter((it: FoundItem) => it.chatId !== chatId);
      this.maybeAutoPage();
      logE(`GlobalSearchPage.getChat failed: ${e.message}`);
    });
  }

  private patchItems(chatId: number, fn: (it: FoundItem) => FoundItem): void {
    this.items = this.items.map((it: FoundItem): FoundItem => it.chatId === chatId ? fn(it) : it);
    this.hashtagPosts = this.hashtagPosts.map((it: FoundItem): FoundItem => it.chatId === chatId ? fn(it) : it);
  }

  // 点搜索结果打开会话。**本页留在栈上，返回就回到搜索结果。**
  //
  // 【origin='search' 而不是默认的 navbar】navbar 的语义是"换一个会话看"，它既
  // 清栈、又对已在栈里的会话做去重出栈——两条都会把压在下面的本页一起弹掉，
  // 于是返回落到文件夹 tab。而"之前开没开过那个会话"决定走清栈还是出栈，两条
  // 又恰好一条能保住本页一条不能，用户看到的就是「有些可以回到搜索结果，有些
  // 会退回到文件夹」（2026-09-08 反馈）。判据与取舍见 util/splitRouting。
  //
  // 【不再自己弹本页】原来这里跟着一句 closingSearch = true，那是本页还是 router
  // 页、盖在聊天栈之上时的做法（弹掉自己才能露出会话）。改进 tab 栈之后它只剩
  // 副作用：这个标记没人复位，返回搜索页后「取消」按钮会被它挡住恒不生效。
  // 防连点由 beginResultOpening 的 900ms 定时器负责，不需要它。
  //
  // rememberSearchSession 保留：它管的是**另一条路**——用户按取消离开搜索、
  // 稍后再点搜索时把上次的关键词端回来（issue #129），和返回栈无关。
  private openChatAndClose(params: Record<string, Object>): void {
    this.pageTransitionExiting = true;
    openConversationTarget(params, 'search').then((): void => {
      rememberSearchSession(this.query, this.tab, Date.now(), this.objectScope, this.messageScope, this.channelId, this.channelTitle);
    }).catch(logChatNavFailure);
  }

  // 进来时带的参数（话题标签跳转会带 query）。
  //
  // 【三条路的顺序不能变】唯一的调用点在 aboutToAppear 里，而**那时 this.navStack
  // 还是 null**：官方生命周期写明「aboutToAppear 在 build() 执行之前调用」，
  // 而 navStack 是 build 里 NavDestination.onReady() 才交过来的。
  // 78026c9 把搜索页从 router.pushUrl 改成 tab 栈的 pushPath 之后，这里就只剩
  // this.getUIContext().getRouter().getParams() 那条兜底——它读的是 router 的参数，pushPath 根本不往那儿
  // 放，于是 `#话题标签` 跳进来关键词丢了、进页面不自动搜（1.4.3 起，用户报
  // 「点击搜索标签，跳转到搜索页面不会自动搜索了」）。
  // 中间这条从全局注册表取同一个栈：它在 pushPath 之前就注册好了，拿得到。
  private entryParams(): Record<string, Object> | undefined {
    const stack: NavPathStack | null = this.navStack;
    if (stack !== null) {
      const param: Object[] = stack.getParamByName(SEARCH_DEST_NAME) as Object[];
      return param.length === 0
        ? undefined : param[param.length - 1] as Record<string, Object>;
    }
    const registered: NavStackLike | undefined = stackOf('chat');
    if (registered !== undefined) {
      const fromStack: Object | undefined = lastParamOfDest(registered, SEARCH_DEST_NAME);
      if (fromStack !== undefined) {
        return fromStack as Record<string, Object>;
      }
    }
    // 整页路由那条路（stackOf('chat') 还没注册时 searchNav 会退回 pushUrl）。
    return this.getUIContext().getRouter().getParams() as Record<string, Object> | undefined;
  }

  // 关闭自己：栈里就弹一层，退回整页路由的那种情况才用 this.getUIContext().getRouter().back()。
  private closeSelf(): void {
    this.pageTransitionExiting = true;
    const stack: NavPathStack | null = this.navStack;
    if (stack !== null) {
      stack.pop(true);
      return;
    }
    this.getUIContext().getRouter().back();
  }

  private resetResultOpening(): void {
    if (this.resultOpeningTimer !== -1) {
      clearTimeout(this.resultOpeningTimer);
      this.resultOpeningTimer = -1;
    }
    this.openingGuardKey = '';
    this.resultOpeningKey = '';
  }

  private beginResultOpening(key: string, showSpinner: boolean = false): boolean {
    if (this.openingGuardKey !== '') {
      return false;
    }
    this.openActionSeq++;
    this.openingGuardKey = key;
    if (showSpinner) {
      this.resultOpeningKey = key;
    }
    // Route requests normally make this page disappear and reset the guard.
    // Keep a fallback in case the router accepts no navigation.
    this.resultOpeningTimer = setTimeout((): void => {
      this.resultOpeningTimer = -1;
      this.openingGuardKey = '';
      this.resultOpeningKey = '';
      if (this.pageVisible) {
        this.pageTransitionExiting = false;
        this.listKeyboardInsetVp = this.rawKeyboardH;
      }
    }, 900);
    return true;
  }

  // A chat-name result opens the conversation normally. Only message results
  // should enter in-chat search and jump to a concrete hit.
  private openChat(chatId: number): void {
    const openingKey = `chat:${chatId}`;
    if (!this.beginResultOpening(openingKey)) {
      return;
    }
    if (this.query.trim() !== '' && this.store !== null) {
      this.store.rememberFoundChat(chatId);
    }
    const params: Record<string, Object> = { 'chatId': chatId };
    this.openChatAndClose(params);
  }

  // App (mini-app bot) rows open the bot's chat — running the web app itself
  // needs a WebView container we don't have yet.
  private openApp(userId: number): void {
    const openingKey = `app:${userId}`;
    if (!this.beginResultOpening(openingKey, true)) {
      return;
    }
    const actionSeq: number = this.openActionSeq;
    const req: TdRequest = { '@type': 'createPrivateChat' };
    req['user_id'] = userId;
    req['force'] = false;
    getTdClient().send(req).then((chat: TdObject) => {
      if (this.disposed || !this.pageVisible || this.closingSearch || actionSeq !== this.openActionSeq) {
        return;
      }
      const id = (chat['id'] as number | undefined) ?? 0;
      if (id !== 0) {
        const params: Record<string, Object> = { 'chatId': id };
        this.openChatAndClose(params);
      } else {
        this.resetResultOpening();
      }
    }).catch((e: TdError) => {
      if (!this.disposed && actionSeq === this.openActionSeq) {
        this.resetResultOpening();
      }
      logE(`GlobalSearchPage.openApp failed: ${e.message}`);
    });
  }

  // A message hit lands on that message AND carries the query, so the chat opens
  // in its in-chat search with the tapped message as the current hit — ∧/∨ then
  // walk this chat's other hits for the same words.
  private openResult(it: FoundItem): void {
    const openingKey = `message:${it.chatId}:${it.messageId}`;
    if (!this.beginResultOpening(openingKey)) {
      return;
    }
    const params: Record<string, Object> = { 'chatId': it.chatId, 'jumpTo': it.messageId };
    const q = this.query.trim();
    if (q !== '') {
      params['searchQuery'] = q;
    }
    this.openChatAndClose(params);
  }

  private openResultActions(it: FoundItem): void {
    if (it.chatId === 0 || it.messageId <= 0) { return; }
    this.getUIContext().getPromptAction().showActionMenu({
      buttons: [
        { text: $r('app.string.dc_jump_to_message'), color: '#07735A' },
        { text: $r('app.string.fw_forward_original'), color: '#07735A' }
      ]
    }).then((res): void => {
      if (res.index === 0) {
        this.openResult(it);
      } else if (res.index === 1) {
        this.forwardChatId = it.chatId;
        this.forwardMessageIds = [it.messageId];
        this.forwardSourceTitle = it.chatTitle;
        this.forwardSheetOpen = true;
      }
    }).catch((): void => {});
  }

  private resolvedTopUsers(): SearchRow[] {
    return this.topUsers.filter((row: SearchRow) => row.title !== '');
  }

  private resolvedRecent(): SearchRow[] {
    return this.recent.filter((row: SearchRow) => row.title !== '');
  }

  private resolvedRecentlyOpened(): SearchRow[] {
    const foundIds = new Set<number>();
    for (const row of this.recent) {
      foundIds.add(row.chatId);
    }
    return this.recentlyOpened.filter((row: SearchRow) =>
      row.title !== '' && !foundIds.has(row.chatId));
  }

  private landingResolving(): boolean {
    return !this.topLoaded || !this.recentLoaded || !this.openedLoaded
      || this.topUsers.some((row: SearchRow) => row.title === '')
      || this.recent.some((row: SearchRow) => row.title === '')
      || this.recentlyOpened.some((row: SearchRow) => row.title === '');
  }

  private landingFailed(): boolean {
    return this.topFailed || this.recentFailed || this.openedFailed;
  }

  private retryLanding(): void {
    if (this.store !== null) {
      this.store.retryLanding();
    }
  }

  private retryChannels(): void {
    if (this.store !== null) {
      this.store.retryChannels();
    }
  }

  private retryApps(): void {
    if (this.store !== null) {
      this.store.retryApps();
    }
  }

  private confirmClearRecent(): void {
    if (this.clearRecentDialogOpen || this.clearingRecent || this.resolvedRecent().length === 0) {
      return;
    }
    this.clearRecentDialogOpen = true;
    this.getUIContext().getPromptAction().showDialog({
      title: $r('app.string.gs_clear_recent'),
      message: $r('app.string.gs_clear_recent_confirm'),
      buttons: [
        { text: $r('app.string.cancel'), color: COLOR_TEXT_SECONDARY as string },
        { text: $r('app.string.clear_all'), color: '#E64646' }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse): void => {
      this.clearRecentDialogOpen = false;
      if (result.index === 1) {
        this.performClearRecent();
      }
    }).catch((): void => {
      this.clearRecentDialogOpen = false;
    });
  }

  private confirmClearOpened(): void {
    const store = this.store;
    if (store === null || this.clearOpenedDialogOpen || this.resolvedRecentlyOpened().length === 0) { return; }
    this.clearOpenedDialogOpen = true;
    this.getUIContext().getPromptAction().showDialog({
      title: $r('app.string.gs_clear_opened'),
      message: $r('app.string.gs_clear_opened_confirm'),
      buttons: [
        { text: $r('app.string.cancel'), color: COLOR_TEXT_SECONDARY as string },
        { text: $r('app.string.clear_all'), color: '#E64646' }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse): void => {
      if (this.store !== store) { return; }
      this.clearOpenedDialogOpen = false;
      if (result.index === 1) {
        try { store.clearOpened(); }
        catch (_error) { showToast($r('app.string.gs_clear_failed'), 1800); }
      }
    }).catch((): void => {
      if (this.store === store) { this.clearOpenedDialogOpen = false; }
    });
  }

  private finishRecentDeleteEffect(): void {
    const action = this.pendingRecentDelete;
    this.pendingRecentDelete = null;
    this.deleteEffectVisible = false;
    if (action !== null) { action(); }
  }

  private playRecentDeleteEffect(key: string, action: () => void): void {
    if (this.deletingRecentKey !== '') { return; }
    const duration = powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 820);
    if (duration === 0 || this.query.trim() !== '') { action(); return; }
    this.pendingRecentDelete = action;
    this.deletingRecentKey = key;
    this.deleteSnapshotReady = false;
    this.deleteEffectVisible = true;
  }

  private removeRecent(chatId: number): void {
    const store = this.store;
    if (store === null) { return; }
    this.playRecentDeleteEffect('recent:' + chatId, (): void => {
      store.removeRecent(chatId).then((): void => {
        if (this.store === store) { this.deletingRecentKey = ''; }
      }).catch((): void => {
        if (this.store === store) {
          this.deletingRecentKey = '';
          showToast($r('app.string.gs_clear_failed'), 1800);
        }
      });
    });
  }

  private removeOpened(chatId: number): void {
    const store = this.store;
    if (store === null) { return; }
    this.playRecentDeleteEffect('opened:' + chatId, (): void => {
      try { store.removeOpened(chatId); }
      catch (_error) {
        if (this.store === store) {
          showToast($r('app.string.gs_clear_failed'), 1800);
        }
      } finally {
        if (this.store === store) { this.deletingRecentKey = ''; }
      }
    });
  }

  private performClearRecent(): void {
    if (this.store === null || this.clearingRecent) {
      return;
    }
    this.clearingRecent = true;
    this.store.clearRecent().then((): void => {
      this.clearingRecent = false;
    }).catch((): void => {
      this.clearingRecent = false;
      showToast($r('app.string.gs_clear_failed'), 1800);
    });
  }

  private topBarRightAvoid(): number {
    if (this.titleButtonAvoidRightVp <= 0) {
      return 0;
    }
    const split: boolean = isSplitByBreakpoint(
      this.widthBp, this.heightBp, this.forceSingleColumn, this.windowPortrait);
    return split
      ? this.titleButtonAvoidRightVp
      : Math.max(0, this.titleButtonAvoidRightVp - contentSideGutter(this.screenW));
  }

  private tabLabel(index: number): string {
    if (this.langEpoch < 0) {
      return '';
    }
    if (index === SEARCH_TAB_RECENT) {
      return str('gs_tab_recent');
    }
    if (index === TAB_CHATS) {
      return str('gs_tab_names');
    }
    if (index === TAB_MESSAGES) {
      return str('cps_messages');
    }
    if (index === TAB_APPS) {
      return str('gs_apps');
    }
    if (index === TAB_POSTS) {
      return str('gs_public_posts');
    }
    if (index === TAB_MEDIA) {
      return str('cpp_media');
    }
    if (index === TAB_LINKS) {
      return str('cpp_links');
    }
    if (index === TAB_FILES) {
      return str('storage_file');
    }
    if (index === TAB_AUDIO) {
      return str('storage_audio');
    }
    if (index === TAB_VOICE) {
      return str('storage_voice');
    }
    return str('gs_downloads');
  }

  private tabA11yLabel(index: number): string {
    if (index === TAB_CHATS) {
      return str('gs_objects');
    }
    return this.tabLabel(index);
  }

  private searchBarAvoidance(): SearchBarAvoidance {
    const inlineRight: number = this.topBarRightAvoid();
    if (inlineRight <= 0) {
      return { rightAvoidVp: 0, topAvoidVp: 0 };
    }
    const split: boolean = isSplitByBreakpoint(
      this.widthBp, this.heightBp, this.forceSingleColumn, this.windowPortrait);
    const paneWidth: number = split
      ? Math.max(0, this.screenW - splitNavMaxWidth(this.screenW))
      : Math.min(this.screenW, readableContentWidth(this.screenW));
    const topOffset: number = (this.physicalEnvelope() ? this.topSafe + 8 : this.topSafe + 10) + 4;
    const decorH: number = this.windowDecorHeightVp > 0 ? this.windowDecorHeightVp : DESKTOP_DECOR_HEIGHT_VP;
    return searchBarWindowAvoid(paneWidth, inlineRight, decorH, topOffset);
  }

  private chatResultA11ySuffix(row: SearchRow): string {
    const comma: string = str('gs_comma');
    const q: string = this.query.trim();
    const parts: string[] = [];
    if (q !== '' && (row.identity?.usernames.length ?? 0) > 0) {
      parts.push(row.identity!.usernames.map((name: string): string => '@' + name).join(' · '));
    }
    if (q !== '' && row.identity?.joined !== undefined) {
      parts.push(str(row.identity.joined ? 'gs_member_joined' : 'gs_member_not_joined'));
    }
    if (q !== '') {
      const reasons: string[] = [];
      if (searchHit(row.title, q)) {
        reasons.push(str(row.identity?.kind === 'channel' ? 'gs_hit_channel'
          : (row.identity?.kind === 'group' ? 'gs_hit_group' : 'gs_hit_name')));
      }
      if (row.identity?.usernames.some((name: string): boolean => searchHit('@' + name, q))) {
        reasons.push(str('gs_hit_username'));
      }
      if (reasons.length > 0) {
        parts.push(reasons.join(' · '));
      }
    }
    if (row.subtitle !== '') {
      parts.push(row.subtitle);
    }
    return parts.length > 0 ? comma + parts.join(comma) : '';
  }

  private chatResultA11y(row: SearchRow): string {
    return `${row.title}${this.chatResultA11ySuffix(row)}`;
  }

  private messageResultA11y(it: FoundItem): string {
    const comma: string = str('gs_comma');
    const q: string = this.query.trim();
    const parts: string[] = [];
    if (it.chatTitle !== '') {
      parts.push(it.chatTitle);
    }
    if (q !== '') {
      const bodyHit: boolean = searchHit(it.match?.body ?? '', q);
      const fileHit: boolean = searchHit(it.match?.fileName ?? '', q);
      const reasons: string[] = [];
      if (bodyHit || !fileHit) {
        reasons.push(str('gs_hit_message'));
      }
      if (fileHit) {
        reasons.push(str('gs_hit_filename'));
      }
      if (reasons.length > 0) {
        parts.push(reasons.join(' · '));
      }
    }
    const bodyText: string = it.match?.body || it.preview;
    if (bodyText !== '') {
      parts.push(bodyText);
    }
    const fileName: string = it.match?.fileName ?? '';
    if (fileName !== '' && fileName !== bodyText) {
      parts.push(fileName);
    }
    return parts.join(comma);
  }

  private appRemoteSearchActive(): boolean {
    return this.query.trim() !== '' &&
      (this.chatSearching || this.searchPending || this.chatSearchFailed ||
        this.chatResults.some((r: SearchRow): boolean => r.title === ''));
  }

  @Builder
  searchBar() {
    GlobalSearchBar({
      query: this.query,
      placeholder: this.searchPlaceholder(),
      busy: this.searchBusy(),
      closing: this.closingSearch,
      rightAvoidVp: this.searchBarAvoidance().rightAvoidVp,
      topAvoidVp: this.searchBarAvoidance().topAvoidVp,
      headerVisible: this.searchHeaderVisible,
      onQueryChange: (value: string): void => { this.onQueryChanged(value); },
      onSubmitSearch: (): void => { this.submitSearch(); },
      onClearSearch: (): void => { this.clearSearch(); },
      onCancel: (): void => { this.closeSearch(); },
      onFocusChange: (focused: boolean): void => {
        if (focused) {
          this.searchFocused = true;
        } else if (!this.pageTransitionExiting) {
          this.searchFocused = false;
        }
      }
    });
  }

  private categoryIds(showRecent: boolean): number[] {
    const ids: number[] = showRecent ? [SEARCH_TAB_RECENT] : [];
    for (let i = 0; i < TAB_COUNT; i++) { ids.push(i); }
    return ids;
  }

  @Builder
  searchCategoryTabs(showRecent: boolean) {
    List({ space: 4, initialIndex: Math.max(0, this.tab + (showRecent ? 1 : 0)) }) {
      ForEach(this.categoryIds(showRecent), (index: number) => {
        ListItem() {
          Column() {
            Text(this.tabLabel(index))
              .fontSize(this.tab === index ? 19 : 15)
              .fontWeight(this.tab === index ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.tab === index ? COLOR_TEXT_PRIMARY : $r('app.color.home_preview_text'))
              .maxLines(1)
              .animation({
                duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 160),
                curve: Curve.EaseOut
              });
            Row()
              .width(24)
              .height(3)
              .borderRadius(1.5)
              .backgroundColor(this.tab === index ? COLOR_TEXT_PRIMARY : Color.Transparent)
              .animation({
                duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
                curve: Curve.EaseOut
              });
          }
          .height(48)
          .padding({ left: 8, right: 8, top: 8, bottom: 2 })
          .justifyContent(FlexAlign.SpaceBetween)
          .alignItems(HorizontalAlign.Center);
        }
        .accessibilityText(this.tabA11yLabel(index))
        .accessibilitySelected(this.tab === index)
        .onClick((): void => { if (index !== this.tab) { this.onTabSelected(index); } });
      }, (index: number): string => String(index));
    }
    .listDirection(Axis.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(50)
    .margin({ top: 6 })
    .contentEndOffset(12);
  }

  @Builder
  chatRow(r: SearchRow, showDivider: boolean) {
    Column() {
      if (showDivider) {
        Divider().color($r('app.color.divider')).strokeWidth(0.7)
          .margin({ left: SEARCH_RESULT_DIVIDER_INSET });
      }
      Row({ space: 12 }) {
        AvatarView({
          avatarPath: r.avatarPath, initials: r.initials, colorSeed: r.chatId, avatarSize: 48,
          savedMessages: this.store !== null && r.chatId === this.store.selfChatId()
        });
        Column({ space: 3 }) {
          Text(r.title !== '' ? r.title : '…')
            .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          if (r.subtitle !== '') {
            Text(r.subtitle).fontSize(13).fontColor(COLOR_TEXT_SECONDARY)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1);
        if (this.resultOpeningKey === `chat:${r.chatId}`) {
          LoadingProgress().width(18).height(18).color(COLOR_PRIMARY);
        }
      }
      .width('100%')
      .constraintSize({ minHeight: 64 })
      .padding({ left: 14, right: 14, top: 8, bottom: 8 })
      .alignItems(VerticalAlign.Center)
      .stateStyles({
        normal: this.resultRowNormalStyle,
        pressed: this.resultRowPressedStyle
      })
      .accessibilityText(`${r.title}${r.subtitle !== '' ? '，' + r.subtitle : ''}`)
      .onClick(() => { this.openChat(r.chatId); });
    }
  }

  @Builder
  frequentSection() {
    Column() {
      Row({ space: 12 }) {
        Text($r('app.string.gs_frequent_contacts'))
          .fontSize(13.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.home_preview_text'));
        Row()
          .layoutWeight(1)
          .height(0.65)
          .backgroundColor($r('app.color.home_row_divider'));
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 10, bottom: 6 })
      .alignItems(VerticalAlign.Center);

      // 横向 List + LazyForEach + 复用格（SearchFrequentCell）；点击和按压态挂在 ListItem 上。
      List({ space: 10 }) {
        LazyForEach(this.topUsersData, (row: SearchRow) => {
          ListItem() {
            SearchFrequentCell({
              chatId: row.chatId, title: row.title, avatarPath: row.avatarPath, initials: row.initials,
              savedMessages: this.isSavedMessagesChat(row.chatId),
              opening: this.resultOpeningKey === `chat:${row.chatId}`
            });
          }
          .borderRadius(14)
          .stateStyles({
            normal: this.landingActionNormalStyle,
            pressed: this.landingActionPressedStyle
          })
          .accessibilityText(str('gs_frequent_a11y', row.title))
          .onClick((): void => { this.openChat(row.chatId); });
        }, (row: SearchRow, index: number): string =>
          guardKey(this.topUsersData.keyTableId, index, frequentCellKey(row)));
      }
      .listDirection(Axis.Horizontal)
      .width('100%').height(96)
      .contentStartOffset(16).contentEndOffset(16)
      .scrollBar(BarState.Off)
      .cachedCount(4);
    }
    .width('100%')
    .margin({ top: 4 })
    .backgroundColor(Color.Transparent)
    .borderRadius(0)
    .clip(true)
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ y: 5 }))
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
        curve: Curve.EaseOut
      }));
  }

  // 卡片标题放在 ListItemGroup 的 header 里；组的 divider 只画在行与行之间。
  @Builder
  recentHeader() {
    Row({ space: 12 }) {
      Text($r('app.string.gs_recent'))
        .fontSize(13.5)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.home_preview_text'));
      Row()
        .layoutWeight(1)
        .height(0.65)
        .backgroundColor($r('app.color.home_row_divider'));

      Row() {
        if (this.clearingRecent) {
          LoadingProgress().width(16).height(16).color(COLOR_PRIMARY);
        } else {
          Text($r('app.string.clear_all'))
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_PRIMARY);
        }
      }
      .height(38)
      .padding({ left: 8, right: 8 })
      .margin({ right: -8 })
      .borderRadius(16)
      .justifyContent(FlexAlign.Center)
      .stateStyles({
        normal: this.landingActionNormalStyle,
        pressed: this.landingActionPressedStyle
      })
      .enabled(!this.clearingRecent)
      .accessibilityText($r('app.string.gs_clear_recent'))
      .onClick((): void => { this.confirmClearRecent(); });
    }
    .width('100%')
    .height(38)
    .padding({ left: 20, right: 20 })
    .alignItems(VerticalAlign.Center);
  }

  @Builder
  recentSection() {
    ListItemGroup({ header: this.recentHeader() }) {
      LazyForEach(this.recentData, (r: SearchRow) => {
        ListItem() {
          Stack({ alignContent: Alignment.TopStart }) {
          Row() {
            SearchChatRow({ continuousPanel: true, compactPaddingRight: true,
              query: this.query,
              chatId: r.chatId, title: r.title, subtitle: r.subtitle, avatarPath: r.avatarPath,
              initials: r.initials, savedMessages: this.isSavedMessagesChat(r.chatId),
              opening: this.resultOpeningKey === `chat:${r.chatId}`, wallpaperOn: this.appWallpaperOn
            })
              .layoutWeight(1)
              .onClick((): void => { this.openChat(r.chatId); });
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.xmark'))
                .fontSize(15)
                .fontColor([$r('app.color.home_meta_text')]);
            }
            .width(43).height(43)
            .margin({ right: 8 })
            .backgroundColor(Color.Transparent)
            .enabled(!this.clearingRecent)
            .accessibilityText(str('delete') + ' ' + str('gs_recent') + ' ' + r.title)
            .onClick((): void => { this.removeRecent(r.chatId); });
          }.width('100%')
          .backgroundColor(Color.Transparent)
          .id('search-delete-recent-' + r.chatId)
          .opacity(this.deleteSnapshotReady && this.deletingRecentKey === 'recent:' + r.chatId ? 0 : 1);
          if (this.deleteEffectVisible && this.deletingRecentKey === 'recent:' + r.chatId) {
            ShatterDeleteOverlay({
              nodeId: 'search-delete-recent-' + r.chatId,
              onCaptured: (): void => { this.deleteSnapshotReady = true; },
              onFinish: (): void => { this.finishRecentDeleteEffect(); }
            }).position({ x: 0, y: 0 });
          }
          }.width('100%')
            .enabled(this.deletingRecentKey === '');
        }
        .transition(TransitionEffect.asymmetric(
          TransitionEffect.IDENTITY,
          TransitionEffect.OPACITY
        ))
        .accessibilityText(`${r.title}${r.subtitle !== '' ? '，' + r.subtitle : ''}`);
      }, (r: SearchRow, index: number): string =>
        guardKey(this.recentData.keyTableId, index, searchRowKey(r)));
    }
    .divider({ strokeWidth: 0.5, color: $r('app.color.home_row_divider'), startMargin: SEARCH_RESULT_DIVIDER_INSET, endMargin: 20 })
    .width('100%')
    .margin({ top: 4, bottom: 0 })
    .backgroundColor(Color.Transparent)
    .borderRadius(0)
    .clip(!this.deleteEffectVisible)
    .transition(TransitionEffect.asymmetric(
      TransitionEffect.IDENTITY,
      TransitionEffect.OPACITY
    ));
  }

  @Builder
  recentlyOpenedHeader() {
    Row({ space: 12 }) {
      Text($r('app.string.gs_recent_chats'))
        .fontSize(13.5)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.home_preview_text'));
      Row()
        .layoutWeight(1)
        .height(0.65)
        .backgroundColor($r('app.color.home_row_divider'));

      Row() {
        Text($r('app.string.clear_all'))
          .fontSize(13.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_PRIMARY);
      }
      .height(38)
      .padding({ left: 8, right: 8 })
      .margin({ right: -8 })
      .borderRadius(16)
      .justifyContent(FlexAlign.Center)
      .stateStyles({
        normal: this.landingActionNormalStyle,
        pressed: this.landingActionPressedStyle
      })
      .accessibilityText($r('app.string.gs_clear_opened'))
      .onClick((): void => { this.confirmClearOpened(); });
    }
    .width('100%')
    .height(38)
    .padding({ left: 20, right: 20 })
    .alignItems(VerticalAlign.Center);
  }

  @Builder
  recentlyOpenedSection() {
    ListItemGroup({ header: this.recentlyOpenedHeader() }) {
      LazyForEach(this.recentlyOpenedData, (r: SearchRow) => {
        ListItem() {
          Stack({ alignContent: Alignment.TopStart }) {
          Row() {
            SearchChatRow({ continuousPanel: true, compactPaddingRight: true,
              query: this.query,
              chatId: r.chatId, title: r.title, subtitle: r.subtitle, avatarPath: r.avatarPath,
              initials: r.initials, savedMessages: this.isSavedMessagesChat(r.chatId),
              opening: this.resultOpeningKey === `chat:${r.chatId}`, wallpaperOn: this.appWallpaperOn
            })
              .layoutWeight(1)
              .onClick((): void => { this.openChat(r.chatId); });
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.xmark'))
                .fontSize(15)
                .fontColor([$r('app.color.home_meta_text')]);
            }
            .width(43).height(43)
            .margin({ right: 8 })
            .backgroundColor(Color.Transparent)
            .accessibilityText(str('gs_remove_opened') + ' ' + r.title)
            .onClick((): void => { this.removeOpened(r.chatId); });
          }
          .width('100%')
          .backgroundColor(Color.Transparent)
          .id('search-delete-opened-' + r.chatId)
          .opacity(this.deleteSnapshotReady && this.deletingRecentKey === 'opened:' + r.chatId ? 0 : 1);
          if (this.deleteEffectVisible && this.deletingRecentKey === 'opened:' + r.chatId) {
            ShatterDeleteOverlay({
              nodeId: 'search-delete-opened-' + r.chatId,
              onCaptured: (): void => { this.deleteSnapshotReady = true; },
              onFinish: (): void => { this.finishRecentDeleteEffect(); }
            }).position({ x: 0, y: 0 });
          }
          }.width('100%')
            .enabled(this.deletingRecentKey === '');
        }
        .transition(TransitionEffect.asymmetric(
          TransitionEffect.IDENTITY,
          TransitionEffect.OPACITY
        ))
        .accessibilityText(`${r.title}${r.subtitle !== '' ? '，' + r.subtitle : ''}`);
      }, (r: SearchRow, index: number): string =>
        guardKey(this.recentlyOpenedData.keyTableId, index, searchRowKey(r)));
    }
    .divider({ strokeWidth: 0.5, color: $r('app.color.home_row_divider'), startMargin: SEARCH_RESULT_DIVIDER_INSET, endMargin: 20 })
    .width('100%')
    .margin({ top: 4, bottom: 0 })
    .backgroundColor(Color.Transparent)
    .borderRadius(0)
    .clip(!this.deleteEffectVisible)
    .transition(TransitionEffect.asymmetric(
      TransitionEffect.IDENTITY,
      TransitionEffect.OPACITY
    ));
  }

  @Builder
  inlineSourceRetry(label: ResourceStr, onRetry: () => void) {
    Row({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
        .fontSize(17)
        .fontColor(['#E64646']);
      Text(label)
        .fontSize(13)
        .fontColor(COLOR_TEXT_SECONDARY);
      Row() {
        Text($r('app.string.settings_retry'))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_PRIMARY);
      }
      .height(32)
      .padding({ left: 12, right: 12 })
      .borderRadius(16)
      .stateStyles({
        normal: this.retryActionNormalStyle,
        pressed: this.retryActionPressedStyle
      })
      .onClick((): void => { onRetry(); });
    }
    .width('100%')
    .height(52)
    .justifyContent(FlexAlign.Center);
  }

  @Builder
  landingLoadingState() {
    Row({ space: 10 }) {
      LoadingProgress().width(22).height(22).color(COLOR_PRIMARY);
      Text($r('app.string.gs_loading_recent'))
        .fontSize(14)
        .fontColor($r('app.color.home_preview_text'));
    }
    .width('100%')
    .height(140)
    .justifyContent(FlexAlign.Center);
  }

  @Builder
  landingEmptyState() {
    SearchStateCard({
      symbol: $r('sys.symbol.magnifyingglass'),
      title: $r('app.string.gs_search_chats'),
      detail: $r('app.string.gs_empty_hint'),
      fillParent: false,
      bottomPaddingVp: 32
    });
  }

  @Builder
  landingErrorState() {
    SearchStateCard({
      symbol: $r('sys.symbol.exclamationmark_circle'),
      title: $r('app.string.gs_recent_failed'),
      detail: $r('app.string.ct_service_unavailable'),
      primaryLabel: $r('app.string.settings_reload'),
      hasPrimaryIcon: true,
      primaryIcon: $r('sys.symbol.arrow_clockwise'),
      isError: true,
      fillParent: false,
      bottomPaddingVp: 32,
      onPrimary: (): void => { this.retryLanding(); }
    });
  }

  // Empty-query landing: frequent contacts, recently searched chats and a
  // useful first-run state once both sources have settled.
  // 整页一个 List：常用联系人一项、两张会话卡各一组，行走 LazyForEach + 复用行——原来是
  // Scroll 里的 ForEach，每次点开搜索都把几十行一次建完。
  @Builder
  landing() {
    List({ scroller: this.landingScroller }) {
      if (this.resolvedTopUsers().length > 0) {
        ListItem() {
          this.frequentSection();
        }
      }
      if (this.resolvedRecent().length > 0) {
        this.recentSection();
      }
      if (this.resolvedRecentlyOpened().length > 0) {
        this.recentlyOpenedSection();
      }
      if ((this.resolvedTopUsers().length > 0 || this.resolvedRecent().length > 0 ||
        this.resolvedRecentlyOpened().length > 0) && this.landingFailed()) {
        ListItem() {
          this.inlineSourceRetry($r('app.string.gs_recent_failed'), (): void => { this.retryLanding(); });
        }
      }
      if (this.resolvedTopUsers().length === 0 && this.resolvedRecent().length === 0 &&
        this.resolvedRecentlyOpened().length === 0) {
        ListItem() {
          if (this.landingResolving()) {
            this.landingLoadingState();
          } else if (this.landingFailed()) {
            this.landingErrorState();
          } else {
            this.landingEmptyState();
          }
        }
      }
    }
    .layoutWeight(1)
    .width('100%')
    .edgeEffect(EdgeEffect.Spring)
    .scrollBar(BarState.Off)
    .cachedCount(4)
    .maintainVisibleContentPosition(true)
    .contentStartOffset(0)
    // 单边（只底部）：搜索框与分类条由 panelHeader 常驻在列表之上，列表上沿不在屏幕顶，
    // 顶部带只会糊掉搜索框。布局决定的例外，不是参数没统一。
    .attributeModifier(this.edgeBlur.bind(edgeBlurRadiusOf(edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)), this.listViewH, false, edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)))
    .clip(true)
    .onAreaChange((_o: Area, n: Area): void => {
      if (this.pageTransitionExiting) {
        return;
      }
      const h: number = n.height as number;
      if (h > 0 && Math.abs(h - this.listViewH) > 0.5) { this.listViewH = h; }
    })
    // 底部留白原来是内容列的 padding（随内容滚动），在 List 上对应 contentEndOffset。
    .contentEndOffset(this.listBottomOffset(8));
  }

  @Builder
  sectionHeader(label: string) {
    Row({ space: 12 }) {
      Text(label)
        .fontSize(13.5)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.home_preview_text'));
      Row()
        .layoutWeight(1)
        .height(0.65)
        .backgroundColor($r('app.color.home_row_divider'));
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 12, bottom: 4 })
    .alignItems(VerticalAlign.Center);
  }

  @Builder
  catalogLoadingState(label: string) {
    Column({ space: 10 }) {
      LoadingProgress().width(32).height(32).color(COLOR_PRIMARY);
      Text(label)
        .fontSize(14)
        .fontColor($r('app.color.home_preview_text'));
    }
    .width('100%')
    .height(170)
    .justifyContent(FlexAlign.Center)
    .transition(TransitionEffect.OPACITY.animation({
      duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 160),
      curve: Curve.EaseOut
    }));
  }

  @Builder
  catalogErrorState(title: string, tab: number) {
    SearchStateCard({
      symbol: $r('sys.symbol.exclamationmark_circle'),
      title: title,
      detail: $r('app.string.ct_service_unavailable'),
      primaryLabel: $r('app.string.settings_reload'),
      hasPrimaryIcon: true,
      primaryIcon: $r('sys.symbol.arrow_clockwise'),
      isError: true,
      fillParent: false,
      bottomPaddingVp: 32,
      onPrimary: (): void => {
        if (tab === TAB_MESSAGES) {
          this.retryChannels();
        } else {
          this.retryApps();
        }
      }
    });
  }

  @Builder
  catalogEmptyState(title: string, detail: string, symbol: Resource) {
    SearchStateCard({
      symbol: symbol,
      title: title,
      detail: detail,
      fillParent: false,
      bottomPaddingVp: 32
    });
  }

  // 频道 tab landing: joined channels + server-recommended channels.
  // 两组各是「标题项 + ListItemGroup」，行走 LazyForEach + 复用行（SearchChatRow）。分隔线交给
  // 组的 divider：原来按 idx > 0 在行内画，LazyForEach 下删掉首行后，新的首行沿用旧节点，
  // 顶上会多一条线。点击和无障碍文本挂在 ListItem 上，闭包随行 key 重建。
  @Builder
  channelsLanding() {
    List() {
      if (this.joinedChannels.length > 0) {
        ListItem() {
          this.sectionHeader(str('gs_joined_channels'));
        }
        ListItemGroup() {
          LazyForEach(this.joinedChannelsData, (r: SearchRow) => {
            ListItem() {
              SearchChatRow({ continuousPanel: true,
                query: this.query,
                chatId: r.chatId, title: r.title, subtitle: r.subtitle, avatarPath: r.avatarPath,
                initials: r.initials, savedMessages: this.isSavedMessagesChat(r.chatId),
                opening: this.resultOpeningKey === `chat:${r.chatId}`, wallpaperOn: this.appWallpaperOn
              });
            }
            .accessibilityText(`${r.title}${r.subtitle !== '' ? '，' + r.subtitle : ''}`)
            .onClick(() => { this.openChat(r.chatId); });
          }, (r: SearchRow, index: number): string =>
            guardKey(this.joinedChannelsData.keyTableId, index, searchRowKey(r)));
        }
        .divider({ strokeWidth: 0.7, color: $r('app.color.divider'), startMargin: SEARCH_RESULT_DIVIDER_INSET })
        .backgroundColor(Color.Transparent);
      }
      if (this.similarChannels.length > 0) {
        ListItem() {
          this.sectionHeader(str('gs_similar_channels'));
        }
        ListItemGroup() {
          LazyForEach(this.similarChannelsData, (r: SearchRow) => {
            ListItem() {
              SearchChatRow({ continuousPanel: true,
                query: this.query,
                chatId: r.chatId, title: r.title, subtitle: r.subtitle, avatarPath: r.avatarPath,
                initials: r.initials, savedMessages: this.isSavedMessagesChat(r.chatId),
                opening: this.resultOpeningKey === `chat:${r.chatId}`, wallpaperOn: this.appWallpaperOn
              });
            }
            .accessibilityText(`${r.title}${r.subtitle !== '' ? '，' + r.subtitle : ''}`)
            .onClick(() => { this.openChat(r.chatId); });
          }, (r: SearchRow, index: number): string =>
            guardKey(this.similarChannelsData.keyTableId, index, searchRowKey(r)));
        }
        .divider({ strokeWidth: 0.7, color: $r('app.color.divider'), startMargin: SEARCH_RESULT_DIVIDER_INSET })
        .backgroundColor(Color.Transparent);
      }
      if ((this.joinedChannels.length > 0 || this.similarChannels.length > 0) &&
        (this.joinedFailed || this.similarFailed)) {
        ListItem() {
          this.inlineSourceRetry($r('app.string.gs_channels_failed'), (): void => { this.retryChannels(); });
        }
      }
      if (this.joinedChannels.length === 0 && this.similarChannels.length === 0) {
        ListItem() {
          if (!this.joinedLoaded || !this.similarLoaded) {
            this.catalogLoadingState(str('gs_loading_channels'));
          } else if (this.joinedFailed || this.similarFailed) {
            this.catalogErrorState(str('gs_channels_failed'), TAB_MESSAGES);
          } else {
            this.catalogEmptyState(
              str('gs_no_suggested'),
              str('gs_join_to_see'),
              $r('sys.symbol.message')
            );
          }
        }
      }
    }
    .layoutWeight(1).width('100%')
    .edgeEffect(EdgeEffect.Spring)
    .scrollBar(BarState.Off)
    .cachedCount(4)
    .contentEndOffset(this.listBottomOffset(8));
  }

  // 应用 tab: top-grossing mini apps; a typed query filters by name.
  // 标题一项、榜单一组（LazyForEach + 复用行 SearchAppRow），分隔线交给组的 divider。
  @Builder
  appsList() {
    List() {
      ListItem() {
        this.sectionHeader(str(this.query.trim() === '' ? 'gs_popular_apps' : 'gs_app_results'));
      }
      ListItemGroup() {
        LazyForEach(this.appsData, (r: SearchRow) => {
          ListItem() {
            SearchAppRow({ continuousPanel: true,
              query: this.query, identity: r.identity, userId: r.userId, title: r.title, subtitle: r.subtitle, avatarPath: r.avatarPath,
              initials: r.initials, opening: this.resultOpeningKey === `app:${r.userId}`,
              wallpaperOn: this.appWallpaperOn
            });
          }
          .accessibilityText(str('gs_open_a11y', r.title, this.chatResultA11ySuffix(r)))
          .onClick(() => { this.openApp(r.userId); });
        }, (r: SearchRow, index: number): string =>
          guardKey(this.appsData.keyTableId, index, appRowKey(r) + this.query + JSON.stringify(r.identity)));
      }
      .divider({ strokeWidth: 0.5, color: $r('app.color.home_row_divider'), startMargin: SEARCH_RESULT_DIVIDER_INSET, endMargin: 20 })
      .backgroundColor(Color.Transparent);
      if (this.appRemoteSearchActive()) {
        ListItem() { this.chatSearchInlineState(); }
      }
      if (this.filteredAppResults().length > 0 && this.appsFailed) {
        ListItem() {
          this.inlineSourceRetry($r('app.string.gs_apps_failed'), (): void => { this.retryApps(); });
        }
      }
      if (this.filteredAppResults().length === 0 && !this.appRemoteSearchActive()) {
        ListItem() {
          if (!this.appsLoaded || this.apps.some((row: SearchRow) => row.title === '')) {
            this.catalogLoadingState(str('gs_loading_apps'));
          } else if (this.appsFailed) {
            this.catalogErrorState(str('gs_apps_failed'), TAB_APPS);
          } else {
            this.catalogEmptyState(
              str('gs_no_apps'),
              str('gs_check_back'),
              $r('sys.symbol.dot_grid_1x2')
            );
          }
        }
      }
    }
    .layoutWeight(1).width('100%')
    .edgeEffect(EdgeEffect.Spring)
    .scrollBar(BarState.Off)
    .cachedCount(4)
    .attributeModifier(this.edgeBlur.bind(edgeBlurRadiusOf(edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)), this.listViewH, false, edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)))
    .clip(true)
    .onAreaChange((_o: Area, n: Area): void => {
      if (this.pageTransitionExiting) { return; }
      const h: number = n.height as number;
      if (h > 0 && Math.abs(h - this.listViewH) > 0.5) { this.listViewH = h; }
    })
    .contentEndOffset(this.listBottomOffset(8));
  }

  private filteredChatResults(): SearchRow[] {
    return this.chatResults.filter((row: SearchRow) =>
      row.title !== '' && (this.objectScope === 'all' || row.identity?.kind === this.objectScope));
  }

  private filteredAppResults(): SearchRow[] {
    const q = this.query.trim().toLowerCase();
    const rows = this.apps.filter((row: SearchRow): boolean => row.title !== '' &&
      (q === '' || row.title.toLowerCase().includes(q) ||
        row.identity?.usernames.some((name: string): boolean => ('@' + name).toLowerCase().includes(q)) === true));
    if (q !== '') {
      for (const row of this.chatResults) {
        if (row.title !== '' && row.identity?.isBot === true && row.userId > 0 &&
          !rows.some((item: SearchRow): boolean => item.userId === row.userId)) { rows.push(row); }
      }
    }
    return rows;
  }

  // —— 结果列表的 LazyForEach 数据源同步（@Watch 触发）——
  private syncJoinedChannelsData(): void {
    this.joinedChannelsData.update(this.joinedChannels,
      this.joinedChannels.map((r: SearchRow): string => searchRowId(r)),
      this.joinedChannels.map((r: SearchRow): string => searchRowKey(r)));
  }

  private syncSimilarChannelsData(): void {
    this.similarChannelsData.update(this.similarChannels,
      this.similarChannels.map((r: SearchRow): string => searchRowId(r)),
      this.similarChannels.map((r: SearchRow): string => searchRowKey(r)));
  }

  // 会话名结果按 tab 过滤（频道 tab 只留频道）：chatResults 和 tab 变了都走这里。
  private syncChatResultsData(): void {
    this.syncAppsData();
    const rows: SearchRow[] = this.filteredChatResults();
    const local = rows.filter((r: SearchRow): boolean => r.identity?.existing === true);
    const pub = rows.filter((r: SearchRow): boolean => r.identity?.existing !== true);
    this.localNamesData.update(local, local.map(searchRowId), local.map((r: SearchRow): string => searchRowKey(r) + this.query + JSON.stringify(r.identity)));
    this.publicNamesData.update(pub, pub.map(searchRowId), pub.map((r: SearchRow): string => searchRowKey(r) + this.query + JSON.stringify(r.identity)));
    this.combinedChatsData.update(rows,
      rows.map((r: SearchRow): string => searchRowId(r)),
      rows.map((r: SearchRow): string => searchRowKey(r)));
  }

  // 消息结果同样按 tab 过滤（频道 tab 只留频道消息）：items 和 tab 变了都走这里。
  private syncFoundItemsData(): void {
    const rows: FoundItem[] = this.visibleItems();
    const ids: string[] = rows.map((it: FoundItem): string => foundItemId(it));
    const keys: string[] = rows.map((it: FoundItem): string => foundItemKey(it) + this.query + JSON.stringify(it.match));
    this.messageItemsData.update(rows, ids, keys);
    this.combinedMessagesData.update(rows, ids, keys);
    this.mediaItemsData.update(rows, ids, rows.map((it: FoundItem): string => mediaItemKey(it)));
    this.traceMessageState('publish');
  }

  private syncTabFilteredData(): void {
    this.syncChatResultsData();
    this.syncFoundItemsData();
  }

  private syncQueryFilteredData(): void {
    this.syncChatResultsData();
    this.syncFoundItemsData();
  }

  // 应用榜按 query 过滤：应用 tab 和综合结果各一个容器。
  private syncAppsData(): void {
    const rows: SearchRow[] = this.filteredAppResults();
    const ids: string[] = rows.map((r: SearchRow): string => appRowId(r));
    const keys: string[] = rows.map((r: SearchRow): string => appRowKey(r) + this.query + JSON.stringify(r.identity));
    this.appsData.update(rows, ids, keys);
    this.combinedAppsData.update(rows, ids, keys);
  }

  // —— 搜索首页三块：常用联系人 / 最近搜索 / 最近打开 ——
  private syncTopUsersData(): void {
    const rows: SearchRow[] = this.resolvedTopUsers();
    this.topUsersData.update(rows,
      rows.map((r: SearchRow): string => searchRowId(r)),
      rows.map((r: SearchRow): string => frequentCellKey(r)));
  }

  private syncRecentData(): void {
    const rows: SearchRow[] = this.resolvedRecent();
    this.recentData.update(rows,
      rows.map((r: SearchRow): string => searchRowId(r)),
      rows.map((r: SearchRow): string => searchRowKey(r)));
    this.syncRecentlyOpenedData();
  }

  private syncRecentlyOpenedData(): void {
    const rows: SearchRow[] = this.resolvedRecentlyOpened();
    this.recentlyOpenedData.update(rows,
      rows.map((r: SearchRow): string => searchRowId(r)),
      rows.map((r: SearchRow): string => searchRowKey(r)));
  }

  private isSavedMessagesChat(chatId: number): boolean {
    return this.store !== null && chatId === this.store.selfChatId();
  }

  @Builder
  messageLoadingState(compact: boolean) {
    Column({ space: 10 }) {
      LoadingProgress()
        .width(compact ? 28 : 36)
        .height(compact ? 28 : 36)
        .color(COLOR_PRIMARY);
      Text($r('app.string.searching'))
        .fontSize(compact ? 13 : 15)
        .fontWeight(FontWeight.Medium)
        .fontColor(COLOR_TEXT_PRIMARY);
      if (!compact) {
        Text($r('app.string.gs_finding_messages'))
          .fontSize(13)
          .fontColor($r('app.color.home_preview_text'));
      }
    }
    .layoutWeight(compact ? 0 : 1)
    .width('100%')
    .height(compact ? 106 : '100%')
    .padding({ bottom: compact ? 0 : this.listBottomOffset(24) })
    .justifyContent(FlexAlign.Center)
    .backgroundColor(Color.Transparent)
    .borderRadius(0)
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ y: 3 }))
      .animation({
        duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 160),
        curve: Curve.EaseOut
      }));
  }

  @Builder
  messageErrorState(compact: boolean) {
    if (compact) {
      Column({ space: 8 }) {
        Stack({ alignContent: Alignment.Center }) {
          Circle({ width: 46, height: 46 }).fill('#18E64646');
          SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
            .fontSize(23)
            .fontColor(['#E64646']);
        }
        Text($r('app.string.gs_message_search_failed'))
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY);
        Text(this.messageError !== '' ? this.messageError : $r('app.string.ct_service_unavailable'))
          .fontSize(13)
          .fontColor($r('app.color.home_preview_text'));
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.arrow_clockwise'))
            .fontSize(15)
            .fontColor([COLOR_PRIMARY]);
          Text($r('app.string.gs_search_again'))
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_PRIMARY);
        }
        .height(38)
        .padding({ left: 16, right: 16 })
        .margin({ top: 3 })
        .borderRadius(19)
        .stateStyles({
          normal: this.retryActionNormalStyle,
          pressed: this.retryActionPressedStyle
        })
        .accessibilityText($r('app.string.gs_search_again'))
        .onClick((): void => { this.retryMessageSearch(); });
      }
      .width('100%')
      .height(166)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(Color.Transparent)
      .transition(TransitionEffect.OPACITY
        .combine(TransitionEffect.translate({ y: 3 }))
        .animation({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180),
          curve: Curve.EaseOut
        }));
    } else {
      SearchStateCard({
        symbol: $r('sys.symbol.exclamationmark_circle'),
        title: $r('app.string.gs_message_search_failed'),
        detail: this.messageError !== '' ? this.messageError : $r('app.string.ct_service_unavailable'),
        primaryLabel: $r('app.string.gs_search_again'),
        hasPrimaryIcon: true,
        primaryIcon: $r('sys.symbol.arrow_clockwise'),
        isError: true,
        fillParent: true,
        bottomPaddingVp: this.listBottomOffset(32),
        onPrimary: (): void => { this.retryMessageSearch(); }
      })
        .layoutWeight(1);
    }
  }

  @Builder
  paginationFooter() {
    if (this.pagingBusy) {
      Row({ space: 8 }) {
        LoadingProgress().width(20).height(20).color(COLOR_PRIMARY);
        Text($r('app.string.cpp_loading_more'))
          .fontSize(13)
          .fontColor(COLOR_TEXT_SECONDARY);
      }
      .width('100%')
      .height(54)
      .justifyContent(FlexAlign.Center)
      .accessibilityText($r('app.string.gs_loading_more_results'))
      .transition(TransitionEffect.OPACITY
        .combine(TransitionEffect.translate({ y: 4 }))
        .animation({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 150),
          curve: Curve.EaseOut
        }));
    } else if (this.pagingError) {
      Row({ space: 9 }) {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
          .fontSize(17)
          .fontColor(['#E64646']);
        Text($r('app.string.gs_load_more_failed'))
          .fontSize(13)
          .fontColor(COLOR_TEXT_SECONDARY);
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.arrow_clockwise'))
            .fontSize(13)
            .fontColor([COLOR_PRIMARY]);
          Text($r('app.string.settings_retry'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_PRIMARY);
        }
        .height(32)
        .padding({ left: 11, right: 11 })
        .borderRadius(16)
        .stateStyles({
          normal: this.retryActionNormalStyle,
          pressed: this.retryActionPressedStyle
        })
        .accessibilityText($r('app.string.gs_retry_more'))
        .onClick((): void => { this.retryPaging(); });
      }
      .width('100%')
      .height(58)
      .justifyContent(FlexAlign.Center)
      .transition(TransitionEffect.OPACITY
        .combine(TransitionEffect.translate({ y: 4 }))
        .animation({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 160),
          curve: Curve.EaseOut
        }));
    } else if (this.loadedPageCount > 1 && this.nextOffset === '') {
      Text($r('app.string.gs_all_results'))
        .width('100%')
        .height(48)
        .fontSize(12)
        .fontColor(COLOR_TEXT_SECONDARY)
        .textAlign(TextAlign.Center)
        .transition(TransitionEffect.OPACITY.animation({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 150),
          curve: Curve.EaseOut
        }));
    }
  }

  @Builder
  chatSearchInlineState() {
    if (this.chatSearching || this.searchPending || this.chatResults.some((r: SearchRow): boolean => r.title === '')) {
      Row({ space: 8 }) {
        LoadingProgress().width(19).height(19).color(COLOR_PRIMARY);
        Text(this.tab === TAB_MESSAGES ? $r('app.string.gs_searching_channels') : $r('app.string.gs_searching_chats'))
          .fontSize(13)
          .fontColor(COLOR_TEXT_SECONDARY);
      }
      .width('100%')
      .height(48)
      .justifyContent(FlexAlign.Center);
    } else if (this.chatSearchFailed) {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
          .fontSize(17)
          .fontColor(['#E64646']);
        Text(this.tab === TAB_MESSAGES ? $r('app.string.gs_channel_search_failed') : $r('app.string.gs_chat_search_failed'))
          .fontSize(13)
          .fontColor(COLOR_TEXT_SECONDARY);
        Row() {
          Text($r('app.string.settings_retry'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_PRIMARY);
        }
        .height(32)
        .padding({ left: 12, right: 12 })
        .borderRadius(16)
        .stateStyles({
          normal: this.retryActionNormalStyle,
          pressed: this.retryActionPressedStyle
        })
        .onClick((): void => { this.retryChatSearch(); });
      }
      .width('100%')
      .height(52)
      .justifyContent(FlexAlign.Center);
    }
  }

  @Builder
  appSearchInlineState() {
    if (!this.appsLoaded || this.apps.some((row: SearchRow) => row.title === '')) {
      Row({ space: 8 }) {
        LoadingProgress().width(19).height(19).color(COLOR_PRIMARY);
        Text($r('app.string.gs_searching_apps'))
          .fontSize(13)
          .fontColor(COLOR_TEXT_SECONDARY);
      }
      .width('100%')
      .height(48)
      .justifyContent(FlexAlign.Center);
    } else if (this.appsFailed) {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
          .fontSize(17)
          .fontColor(['#E64646']);
        Text($r('app.string.gs_apps_failed'))
          .fontSize(13)
          .fontColor(COLOR_TEXT_SECONDARY);
        Row() {
          Text($r('app.string.settings_retry'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_PRIMARY);
        }
        .height(32)
        .padding({ left: 12, right: 12 })
        .borderRadius(16)
        .stateStyles({
          normal: this.retryActionNormalStyle,
          pressed: this.retryActionPressedStyle
        })
        .onClick((): void => { this.retryApps(); });
      }
      .width('100%')
      .height(52)
      .justifyContent(FlexAlign.Center);
    }
  }

  // 聊天/频道 tabs: name-search results (频道 keeps only channels).
  @Builder
  chatResultsList() {
    if (this.chatSearching && this.chatResults.length === 0) {
      Column() {
        LoadingProgress().width(36).height(36).color(COLOR_ICON_SECONDARY);
      }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
    } else if (this.filteredChatResults().length === 0) {
      Column() {
        Text(this.tab === TAB_MESSAGES ? $r('app.string.gs_no_channels') : $r('app.string.gs_no_chats'))
          .fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
      }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
    } else {
      List() {
        ForEach(this.filteredChatResults(),
          (r: SearchRow, idx: number) => {
            ListItem() {
              this.chatRow(r, idx > 0);
            }.backgroundColor(Color.Transparent);
          }, (r: SearchRow) => `res_${r.chatId}_${r.title}_${r.subtitle}_${r.avatarPath}`);
      }
      .layoutWeight(1)
      .width('100%')
      .margin({ top: 0, bottom: 0 })
      .backgroundColor(Color.Transparent)
      .borderRadius(0)
      .clip(true)
      .contentEndOffset(this.listBottomOffset(8));
    }
  }

  // 媒体 tab: 3-column photo/video thumbnail grid.

  // 媒体 tab: 3-column photo/video thumbnail grid.
  @Builder
  mediaGrid() {
    if (this.messageError !== '') {
      this.messageErrorState(false);
    } else if (this.loading || (this.resolvingMessageRows() && this.visibleItems().length === 0)) {
      this.messageLoadingState(false);
    } else if (this.visibleItems().length === 0 && this.searchedOnce && this.searchExhausted()) {
      Column() {
        Text($r('app.string.gs_no_media')).fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
      }
      .layoutWeight(1)
      .width('100%')
      .margin({ top: 0, bottom: 0 })
      .justifyContent(FlexAlign.Center)
      .backgroundColor(Color.Transparent)
      .borderRadius(0);
    } else {
      Grid(this.mediaGridScroller) {
        // LazyForEach + 复用格（SearchMediaCell）：翻页结果不设上限，原来 ForEach 一次全建。
        // 点击和无障碍文本挂在 GridItem 上，闭包随格 key 重建。
        LazyForEach(this.mediaItemsData, (it: FoundItem) => {
          GridItem() {
            SearchMediaCell({
              thumbPath: it.thumbPath, isVideo: it.isVideo, duration: it.duration,
              wallpaperOn: this.appWallpaperOn
            });
          }
          .accessibilityText(str('gs_media_a11y', it.isVideo ? str('storage_video') : str('storage_photo'), it.chatTitle))
          .onClick(() => { this.openResult(it); })
          .gesture(LongPressGesture({ repeat: false }).onAction((): void => { this.openResultActions(it); }));
        }, (it: FoundItem, index: number): string =>
          guardKey(this.mediaItemsData.keyTableId, index, mediaItemKey(it)));
        if (this.pagingBusy || this.pagingError ||
          (this.loadedPageCount > 1 && this.nextOffset === '')) {
          GridItem() {
            this.paginationFooter();
          }
          .columnStart(0)
          .columnEnd(this.mediaGridColumns() - 1);
        }
      }
      .columnsTemplate(mediaGridColumnsTemplate(this.mediaGridColumns()))
      .columnsGap(2).rowsGap(2)
      .cachedCount(2)
      .layoutWeight(1)
      .width('100%')
      .margin({ top: 0, bottom: 0 })
      .backgroundColor(Color.Transparent)
      .borderRadius(0)
      .clip(true)
      .padding({ bottom: this.listBottomOffset(0) })
      .onScrollIndex((first: number): void => {
        this.mediaGridFirstIndex = first;
      })
      .onAreaChange((_old: Area, area: Area): void => {
        const w: number = Number(area.width);
        if (w > 0 && Math.abs(w - this.mediaGridW) > 1) {
          const prevCols: number = this.mediaGridColumns();
          this.mediaGridW = w;
          const nextCols: number = this.mediaGridColumns();
          if (prevCols > 0 && nextCols !== prevCols) {
            this.restoreMediaGridAnchor();
          }
        }
      })
      .onReachEnd(() => {
        if (this.nextOffset !== '' && !this.loading && !this.pagingError) {
          this.searchMessages(this.nextOffset);
        }
      });
    }
  }

  private mediaGridScroller: Scroller = new Scroller();
  private mediaGridFirstIndex: number = 0;

  private restoreMediaGridAnchor(): void {
    const idx: number = computeGridRestoreIndex(this.mediaGridFirstIndex, this.items.length);
    if (idx < 0) {
      return;
    }
    setTimeout((): void => {
      const safeIdx: number = computeGridRestoreIndex(this.mediaGridFirstIndex, this.items.length);
      if (safeIdx >= 0) {
        this.mediaGridScroller.scrollToIndex(safeIdx, false, ScrollAlign.START);
      }
    }, 32);
  }

  private mediaGridColumns(): number {
    return adaptiveMediaGridColumns(this.mediaGridW > 0 ? this.mediaGridW : this.screenW);
  }

  // 聊天/频道/应用 with a typed query: matched objects on top, hashtag public
  // posts (for #tags) above them, and a 消息 message-results section below —
  // Telegram's combined layout.
  // 整张卡是一个 List：标题、内联状态、翻页脚各占一项；会话名结果和消息结果各是
  // ListItemGroup + LazyForEach + 复用行，消息那段翻页不设上限，原来是 Scroll 里的
  // ForEach 一次全建。分隔线交给组的 divider（理由同 channelsLanding）。
  @Builder
  combinedResults() {
    List() {
      if (this.visibleHashtagPosts().length > 0) {
        ListItem() {
          Row() {
            Text($r('app.string.gs_public_posts')).fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_SECONDARY)
              .layoutWeight(1);
            Text($r('app.string.gs_show_more')).fontSize(14).fontColor(COLOR_PRIMARY)
              .onClick(() => {
                // Hashtag results expand into the official 帖子 category.
                this.onTabSelected(TAB_POSTS);
              });
          }.width('100%').padding({ left: 16, right: 16, top: 10, bottom: 6 });
        }
        ListItemGroup() {
          // 最多三条，ForEach 就够了。
          ForEach(this.visibleHashtagPosts().slice(0, 3), (it: FoundItem) => {
            ListItem() {
              SearchMessageRow({ continuousPanel: true,
                chatId: it.chatId, chatTitle: it.chatTitle, avatarPath: it.avatarPath, initials: it.initials,
                match: it.match, query: this.query, preview: it.preview, timeLabel: formatTime(it.date, this.nowSec),
                opening: this.resultOpeningKey === `message:${it.chatId}:${it.messageId}`,
                wallpaperOn: this.appWallpaperOn
              });
            }
            .accessibilityText(`${it.chatTitle}，${it.preview}`)
            .onClick(() => { this.openResult(it); })
            .gesture(LongPressGesture({ repeat: false }).onAction((): void => { this.openResultActions(it); }));
          }, (it: FoundItem) =>
            `ht_${it.chatId}_${it.messageId}_${it.chatTitle}_${it.avatarPath}`);
        }
        .divider({ strokeWidth: 0.7, color: $r('app.color.divider'), startMargin: SEARCH_RESULT_DIVIDER_INSET });
      }
      if (this.tab === TAB_APPS) {
        if (this.filteredAppResults().length > 0) {
          ListItem() {
            this.sectionHeader(str('gs_apps'));
          }
        }
        ListItemGroup() {
          LazyForEach(this.combinedAppsData, (r: SearchRow) => {
            ListItem() {
              SearchAppRow({ continuousPanel: true,
                query: this.query, identity: r.identity, userId: r.userId, title: r.title, subtitle: r.subtitle, avatarPath: r.avatarPath,
                initials: r.initials, opening: this.resultOpeningKey === `app:${r.userId}`,
                wallpaperOn: this.appWallpaperOn
              });
            }
            .accessibilityText(str('gs_open_a11y', r.title, r.subtitle !== '' ? str('gs_comma') + r.subtitle : ''))
            .onClick(() => { this.openApp(r.userId); });
          }, (r: SearchRow, index: number): string =>
            guardKey(this.combinedAppsData.keyTableId, index, appRowKey(r)));
        }
        .divider({ strokeWidth: 0.7, color: $r('app.color.divider'), startMargin: SEARCH_RESULT_DIVIDER_INSET })
        .backgroundColor(Color.Transparent);
        if (this.filteredAppResults().length === 0 &&
          (!this.appsLoaded || this.appsFailed ||
            this.apps.some((row: SearchRow) => row.title === ''))) {
          ListItem() {
            this.appSearchInlineState();
          }
        }
      } else {
        if (this.filteredChatResults().length > 0) {
          ListItem() {
            this.sectionHeader(this.tab === TAB_MESSAGES ? str('gn_channel') : str('gs_chats_and_contacts'));
          }
        }
        ListItemGroup() {
          LazyForEach(this.combinedChatsData, (r: SearchRow) => {
            ListItem() {
              SearchChatRow({ continuousPanel: true,
                query: this.query,
                chatId: r.chatId, title: r.title, subtitle: r.subtitle, avatarPath: r.avatarPath,
                initials: r.initials, savedMessages: this.isSavedMessagesChat(r.chatId),
                opening: this.resultOpeningKey === `chat:${r.chatId}`, wallpaperOn: this.appWallpaperOn
              });
            }
            .accessibilityText(`${r.title}${r.subtitle !== '' ? '，' + r.subtitle : ''}`)
            .onClick(() => { this.openChat(r.chatId); });
          }, (r: SearchRow, index: number): string =>
            guardKey(this.combinedChatsData.keyTableId, index, searchRowKey(r)));
        }
        .divider({ strokeWidth: 0.7, color: $r('app.color.divider'), startMargin: SEARCH_RESULT_DIVIDER_INSET })
        .backgroundColor(Color.Transparent);
        if (this.filteredChatResults().length === 0 &&
          (this.chatSearching || this.chatSearchFailed)) {
          ListItem() {
            this.chatSearchInlineState();
          }
        }
      }
      ListItem() {
        this.sectionHeader(str('cps_messages'));
      }
      if (this.messageError !== '') {
        ListItem() {
          this.messageErrorState(true);
        }
      } else if ((this.loading || this.resolvingMessageRows()) && this.visibleItems().length === 0) {
        ListItem() {
          this.messageLoadingState(true);
        }
      } else {
        ListItemGroup() {
          LazyForEach(this.combinedMessagesData, (it: FoundItem) => {
            ListItem() {
              SearchMessageRow({ continuousPanel: true,
                chatId: it.chatId, chatTitle: it.chatTitle, avatarPath: it.avatarPath, initials: it.initials,
                match: it.match, query: this.query, preview: it.preview, timeLabel: formatTime(it.date, this.nowSec),
                opening: this.resultOpeningKey === `message:${it.chatId}:${it.messageId}`,
                wallpaperOn: this.appWallpaperOn
              });
            }
            .accessibilityText(`${it.chatTitle}，${it.preview}`)
            .onClick(() => { this.openResult(it); })
            .gesture(LongPressGesture({ repeat: false }).onAction((): void => { this.openResultActions(it); }));
          }, (it: FoundItem, index: number): string =>
            guardKey(this.combinedMessagesData.keyTableId, index, foundItemKey(it)));
        }
        .divider({ strokeWidth: 0.7, color: $r('app.color.divider'), startMargin: SEARCH_RESULT_DIVIDER_INSET });
        if (this.visibleItems().length === 0 && this.searchedOnce && this.searchExhausted()) {
          ListItem() {
            Text($r('app.string.cp_no_messages_found')).fontSize(14).fontColor(COLOR_TEXT_SECONDARY)
              .width('100%').textAlign(TextAlign.Center).padding(16);
          }
        }
        if (this.pagingBusy || this.pagingError ||
          (this.loadedPageCount > 1 && this.nextOffset === '')) {
          ListItem() {
            this.paginationFooter();
          }
        }
      }
    }
    .layoutWeight(1)
    .width('100%')
    .margin({ top: 0, bottom: 0 })
    .edgeEffect(EdgeEffect.Spring)
    .scrollBar(BarState.Off)
    .backgroundColor(Color.Transparent)
    .borderRadius(0)
    .clip(true)
    .cachedCount(4)
    .contentEndOffset(this.listBottomOffset(8))
    .onReachEnd(() => {
      if (this.nextOffset !== '' && !this.loading && !this.pagingError) {
        this.searchMessages(this.nextOffset);
      }
    });
  }

  // 帖子 tab prompt: explicit search button (each run burns server quota).
  @Builder
  postsPrompt() {
    SearchStateCard({
      symbol: $r('sys.symbol.magnifyingglass'),
      title: $r('app.string.cl_global_search'),
      detail: $r('app.string.gs_search_public_hint'),
      primaryLabel: this.query.trim() !== '' ? str('gs_search_for', this.query.trim()) : '',
      hasPrimaryIcon: this.query.trim() !== '',
      primaryIcon: $r('sys.symbol.magnifyingglass'),
      primaryChevron: this.query.trim() !== '',
      footnote: this.postsQuota,
      fillParent: true,
      bottomPaddingVp: this.listBottomOffset(32),
      onPrimary: (): void => { this.submitSearch(); }
    })
      .layoutWeight(1);
  }

  @Builder
  messageResults() {
    if (this.messageError !== '') {
      this.messageErrorState(false);
    } else if (this.loading || (this.resolvingMessageRows() && this.visibleItems().length === 0)) {
      this.messageLoadingState(false);
    } else if (this.emptyPageAction() === SEARCH_PAGE_FETCH || this.emptyPageAction() === SEARCH_PAGE_MORE) {
      SearchStateCard({
        symbol: $r('sys.symbol.magnifyingglass'),
        title: $r('app.string.gs_finding_messages'),
        primaryLabel: $r('app.string.gs_show_more'),
        fillParent: true,
        bottomPaddingVp: this.listBottomOffset(32),
        onPrimary: (): void => { this.continueEmptySearch(); }
      })
        .layoutWeight(1);
    } else if (this.visibleItems().length === 0 && this.searchedOnce && this.searchExhausted()) {
      SearchStateCard({
        symbol: $r('sys.symbol.magnifyingglass'),
        title: this.tab === TAB_LINKS ? $r('app.string.gs_no_links')
          : (this.tab === TAB_FILES ? $r('app.string.gs_no_files')
            : (this.tab === TAB_AUDIO ? $r('app.string.gs_no_music')
              : (this.tab === TAB_VOICE ? $r('app.string.gs_no_voice') : $r('app.string.cp_no_messages_found')))),
        detail: $r('app.string.gs_empty_hint'),
        fillParent: true,
        bottomPaddingVp: this.listBottomOffset(32)
      })
        .layoutWeight(1);
    } else {
      List() {
        // LazyForEach + 复用行（SearchMessageRow）：翻页结果不设上限，原来 ForEach 一次全建。
        LazyForEach(this.messageItemsData, (it: FoundItem) => {
          ListItem() {
            SearchMessageRow({ continuousPanel: true,
              chatId: it.chatId, chatTitle: it.chatTitle,
              chatKind: it.isChannelChat ? 'channel' : (it.isGroupChat ? 'group' : ''),
              avatarPath: it.avatarPath, initials: it.initials,
              match: it.match, query: this.query, preview: it.preview, timeLabel: formatTime(it.date, this.nowSec),
              opening: this.resultOpeningKey === `message:${it.chatId}:${it.messageId}`,
              wallpaperOn: this.appWallpaperOn
            });
          }
          .accessibilityText(this.messageResultA11y(it))
          .onClick(() => { this.openResult(it); })
          .gesture(LongPressGesture({ repeat: false }).onAction((): void => { this.openResultActions(it); }));
        }, (it: FoundItem, index: number): string =>
          guardKey(this.messageItemsData.keyTableId, index, foundItemKey(it) + this.query + JSON.stringify(it.match)));
        if (this.pagingBusy || this.pagingError ||
          (this.loadedPageCount > 1 && this.nextOffset === '')) {
          ListItem() {
            this.paginationFooter();
          }
        }
      }
      .layoutWeight(1)
      .width('100%')
      .margin({ top: 0, bottom: 0 })
      .backgroundColor(Color.Transparent)
      .borderRadius(0)
      .edgeEffect(EdgeEffect.Spring)
      .scrollBar(BarState.Off)
      .cachedCount(4)
      .attributeModifier(this.edgeBlur.bind(edgeBlurRadiusOf(edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)), this.listViewH, false, edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)))
      .clip(true)
      .onAreaChange((_o: Area, n: Area): void => {
        if (this.pageTransitionExiting) { return; }
        const h: number = n.height as number;
        if (h > 0 && Math.abs(h - this.listViewH) > 0.5) { this.listViewH = h; }
      })
      .contentEndOffset(this.listBottomOffset(8))
      .divider({
        strokeWidth: 0.5,
        color: $r('app.color.home_row_divider'),
        startMargin: SEARCH_MSG_DIVIDER_INSET,
        endMargin: 20
      })
      // Prefetch the next page a few rows before the bottom (no tap needed).
      .onScrollIndex((_start: number, end: number) => {
        if (this.visibleItems().length > 0 && this.nextOffset !== '' && !this.loading && !this.pagingError &&
          end >= this.items.length - 5) {
          this.searchMessages(this.nextOffset);
        }
      });
    }
  }

  // Read reactive state here: a value parameter captures the tab from the first render.
  @Builder
  tabBody() {
    if (this.tab === SEARCH_TAB_RECENT) {
      this.landing();
    } else if (this.query.trim() === '' && this.tab !== TAB_APPS && this.tab !== TAB_DOWNLOADS && this.tab !== TAB_POSTS) {
      SearchStateCard({
        symbol: $r('sys.symbol.magnifyingglass'),
        title: this.tabLabel(this.tab),
        detail: $r('app.string.gs_empty_hint'),
        fillParent: true,
        bottomPaddingVp: this.listBottomOffset(32)
      })
        .layoutWeight(1);
    } else if (this.tab === TAB_DOWNLOADS) {
      SearchStateCard({
        symbol: $r('sys.symbol.arrow_down_circle'),
        title: $r('app.string.gs_downloads'),
        detail: $r('app.string.gs_download_scope'),
        primaryLabel: $r('app.string.dc_title'),
        hasPrimaryIcon: true,
        primaryIcon: $r('sys.symbol.arrow_down_to_line'),
        fillParent: true,
        bottomPaddingVp: this.listBottomOffset(32),
        onPrimary: (): void => {
          this.navStack?.pushPathByName('DownloadCenterPage', { 'query': this.query } as Record<string, Object>);
        }
      })
        .layoutWeight(1);
    } else if (this.tab === TAB_APPS) {
      this.appsList();
    } else if (this.tab === TAB_MEDIA) {
      if (this.query.trim() === '') { this.mediaGrid(); } else { this.messageResults(); }
    } else if (filterTypeForTab(this.tab) !== '') {
      this.messageResults();
    } else if (this.tab === TAB_POSTS) {
      if (this.loading || this.searchedOnce) { this.messageResults(); } else { this.postsPrompt(); }
    } else if (this.tab === TAB_MESSAGES) {
      this.messageResults();
    } else {
      this.nameResults();
    }
  }

  @Builder
  nameGroup(publicResults: boolean) {
    ListItemGroup({ header: this.sectionHeader(str(publicResults ? 'gs_public_names' : 'gs_existing_chats')) }) {
      LazyForEach(publicResults ? this.publicNamesData : this.localNamesData, (row: SearchRow) => {
        ListItem() {
          SearchChatRow({ continuousPanel: true, chatId: row.chatId, title: row.title, subtitle: row.subtitle,
            avatarPath: row.avatarPath, initials: row.initials, query: this.query, identity: row.identity,
            wallpaperOn: this.appWallpaperOn, savedMessages: this.isSavedMessagesChat(row.chatId) });
        }
          .accessibilityText(this.chatResultA11y(row))
          .onClick((): void => this.openChat(row.chatId));
      }, (row: SearchRow, index: number): string => guardKey(
        publicResults ? this.publicNamesData.keyTableId : this.localNamesData.keyTableId,
        index, searchRowKey(row) + this.query + JSON.stringify(row.identity)));
    }
    .divider({ strokeWidth: 0.5, color: $r('app.color.home_row_divider'), startMargin: SEARCH_RESULT_DIVIDER_INSET, endMargin: 20 })
    .backgroundColor(Color.Transparent);
  }

  @Builder
  nameResults() {
    List() {
      if (this.filteredChatResults().some((r: SearchRow): boolean => r.identity?.existing === true)) { this.nameGroup(false); }
      if (this.filteredChatResults().some((r: SearchRow): boolean => r.identity?.existing !== true)) { this.nameGroup(true); }
      if (this.chatSearching || this.searchPending || this.chatSearchFailed || this.chatResults.some((r: SearchRow): boolean => r.title === '')) {
        ListItem() { this.chatSearchInlineState(); }
      }
      if (!this.chatSearching && !this.searchPending && !this.chatSearchFailed &&
        !this.chatResults.some((r: SearchRow): boolean => r.title === '') && this.filteredChatResults().length === 0) {
        ListItem() {
          SearchStateCard({
            symbol: $r('sys.symbol.magnifyingglass'),
            title: $r('app.string.gs_no_chats'),
            detail: $r('app.string.gs_empty_hint'),
            fillParent: false,
            bottomPaddingVp: 32
          });
        }
      }
      ListItem() {
        Text($r('app.string.gs_public_name_limit'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .fontSize(12)
          .lineHeight(18)
          .fontColor($r('app.color.home_meta_text'))
          .padding({ left: 24, right: 24, top: 18, bottom: 16 });
      }
    }
    .layoutWeight(1).width('100%')
    .edgeEffect(EdgeEffect.Spring)
    .scrollBar(BarState.Off)
    .cachedCount(4)
    .attributeModifier(this.edgeBlur.bind(edgeBlurRadiusOf(edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)), this.listViewH, false, edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)))
    .clip(true)
    .onAreaChange((_o: Area, n: Area): void => {
      if (this.pageTransitionExiting) { return; }
      const h: number = n.height as number;
      if (h > 0 && Math.abs(h - this.listViewH) > 0.5) { this.listViewH = h; }
    })
    .contentEndOffset(this.listBottomOffset(8));
  }

  private chooseScope(scope: string): void {
    if (this.tab === TAB_CHATS) { this.objectScope = scope; this.syncChatResultsData(); this.runSearch(); }
    else {
      this.messageScope = scope;
      if (scope !== 'channel') {
        this.channelId = 0;
        this.channelTitle = '';
        this.channelAvatarPath = '';
        this.channelInitials = '';
      }
      this.runSearch();
    }
  }

  @Builder
  channelPicker() {
    SearchChannelPicker({ onPick: (id: number, title: string, avatarPath?: string, initials?: string): void => {
      this.channelId = id;
      this.channelTitle = title;
      this.channelAvatarPath = avatarPath ?? '';
      this.channelInitials = initials ?? '';
      this.messageScope = 'channel';
      this.channelPickerOpen = false;
      this.runSearch();
    } });
  }

  @Builder
  scopeControls() {
    if (this.tab === TAB_CHATS || this.tab === TAB_MESSAGES) {
      SearchScopeBar({
        isMessageTab: this.tab === TAB_MESSAGES,
        activeScope: this.tab === TAB_CHATS ? this.objectScope : this.messageScope,
        helperText: this.tab === TAB_CHATS ? str('gs_name_scope')
          : (this.channelId !== 0 ? str('gs_channel_scope', this.channelTitle) : str('gs_message_scope')),
        channelId: this.channelId,
        channelTitle: this.channelTitle,
        channelAvatarPath: this.channelAvatarPath,
        channelInitials: this.channelInitials,
        onSelectScope: (scope: string): void => { this.chooseScope(scope); },
        onOpenChannelPicker: (): void => { this.channelPickerOpen = true; },
        onClearChannel: (): void => {
          this.channelId = 0;
          this.channelTitle = '';
          this.channelAvatarPath = '';
          this.channelInitials = '';
          this.runSearch();
        }
      });
    }
  }

  build() {
    NavDestination() {
      this.body();
    }
    .hideTitleBar(true)
    .bindSheet($$this.channelPickerOpen, this.channelPicker(), {
      height: '80%',
      dragBar: true,
      preferType: adaptiveSheetPreferType(this.widthBp),
      enableHoverMode: true
    })
    .onBackPressed((): boolean => {
      if (this.forwardSheetOpen) {
        if (this.forwardBackHandler !== null && this.forwardBackHandler()) {
          return true;
        }
        this.forwardSheetOpen = false;
        return true;
      }
      return collapseFloatingVideo();
    })
    .onReady((context: NavDestinationContext): void => {
      this.navStack = context.pathStack;
    })
    .onWillShow((): void => {
      this.pageVisible = true;
      this.pageTransitionExiting = false;
      this.resetResultOpening();
      this.searchFocused = false;
      this.listKeyboardInsetVp = this.rawKeyboardH;
      acquireKeyboardAvoidNone(this.chatDestToken, this.getUIContext());
      markChatDestShown(this.chatDestToken);
    })
    .onShown((): void => { markChatDestShown(this.chatDestToken); })
    .onWillHide((): void => {
      this.pageVisible = false;
      this.pageTransitionExiting = true;
      releaseKeyboardAvoidNone(this.chatDestToken, this.rawKeyboardH > 0 || this.searchFocused, this.getUIContext());
    })
    .onHidden((): void => {
      releaseKeyboardAvoidNone(this.chatDestToken, this.rawKeyboardH > 0 || this.searchFocused, this.getUIContext());
      markChatDestHidden(this.chatDestToken);
    })
    .width('100%').height('100%')
    .backgroundColor(mainPageFill(this.appWallpaperOn));
  }

  @Builder
  panelHeader() {
    Column() {
      this.searchBar();
      // Keep the existing category-strip identity when Recent enters/leaves.
      if (this.query.trim() === '') {
        this.searchCategoryTabs(true);
      } else {
        this.searchCategoryTabs(false);
        this.scopeControls();
      }
    }
    .width('100%')
    .padding({ left: SEARCH_PAGE_INSET, right: SEARCH_PAGE_INSET, top: 4 });
  }

  @Builder
  panelContent() {
    Column() {
      this.tabBody();
    }.width('100%').height('100%').clip(true);
  }

  private physicalEnvelope(): boolean {
    return !isSplitByBreakpoint(this.widthBp, this.heightBp, this.forceSingleColumn, this.windowPortrait) &&
      this.screenW <= readableContentWidth(this.screenW);
  }

  @Builder
  body() {
    Stack({ alignContent: Alignment.TopStart }) {
      AppBackdrop({ split: isSplitByBreakpoint(this.widthBp, this.heightBp, this.forceSingleColumn, this.windowPortrait) });
      Column() {
        HomeConversationPanel({
          fullBleed: this.physicalEnvelope(),
          topInset: this.physicalEnvelope() ? this.topSafe + 8 : 0,
          matchTopCorners: false,
          matchBottomCorners: false,
          edgeMarginVp: this.physicalEnvelope() ? 0 : homeCardMarginVp(this.widthBp),
          // Keep page ownership: BuilderParam is called on the panel instance.
          header: (): void => { this.panelHeader(); },
          content: (): void => { this.panelContent(); }
        })
          .width('100%')
          .layoutWeight(1)
          .constraintSize({ maxWidth: readableContentWidth(this.screenW) });
      }
      .width('100%').height('100%')
      .alignItems(HorizontalAlign.Center)
      .padding({
        left: this.physicalEnvelope() ? 0 : homeCardMarginVp(this.widthBp),
        right: this.physicalEnvelope() ? 0 : homeCardMarginVp(this.widthBp),
        top: this.physicalEnvelope() ? 0 : this.topSafe + 10,
        bottom: this.physicalEnvelope() ? 0 : homeCardBottomMarginVp(this.widthBp, this.bottomSafe)
      });
      if (this.forwardSheetOpen && this.forwardChatId !== 0 && this.forwardMessageIds.length > 0) {
        ForwardSheet({
          show: this.forwardSheetOpen,
          onShowChange: (show: boolean): void => { this.forwardSheetOpen = show; },
          messageIds: this.forwardMessageIds,
          sourceChatId: this.forwardChatId,
          sourceChatTitle: this.forwardSourceTitle,
          canRemoveCaption: true,
          onRegisterBackHandler: (handler: (() => boolean) | null): void => {
            this.forwardBackHandler = handler;
          },
          onInspectTargetChat: (chatId: number, topicKind: string, topicId: number): void => {
            const params: Record<string, Object> = { 'chatId': chatId };
            if (topicKind === 'forum' && topicId > 0) { params['forumTopicId'] = topicId; }
            else if (topicKind === 'directMessages' && topicId !== 0) { params['directMessagesTopicId'] = topicId; }
            this.openChatAndClose(params);
          }
        });
      }
    }
    .width('100%').height('100%')
    .backgroundColor(mainPageFill(this.appWallpaperOn))
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]);
  }
}
