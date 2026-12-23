import { curves } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { showToast } from '../../util/toast';
import { TdObject, TdRequest } from '../../tdkit/TdTypes';
import { sharedSendPermissions } from '../../util/sendPermissions';
import { TargetSendFilter } from '../../services/TargetSendFilter';
import { TargetFolderTabs } from '../common/TargetFolderTabs';
import { FolderInfo } from '../../store/FolderStore';
import { ALL_FOLDER_ID, forwardListKey } from '../../util/forwardFolders';
import { TargetGrid, TargetGridModel, TargetRecentCell, TargetRowState } from '../common/TargetGrid';
import { SendProgress } from '../../util/sendProgress';
import {
  pickerChatRows, pickerRows, ensureSavedTarget, localShareRows, searchShareRows,
  searchShareRowsDetailed, DetailedShareSearchResult
} from '../../services/ShareChatSearch';
import {
  clearPendingShareIf, onPendingShareChanged, peekPendingShare, stashPendingShare,
  isQuickShareRecovery, markQuickShareRecovery, pendingShareGeneration
} from '../../services/ShareInbox';
import { ChatEntry } from '../../store/ChatEntry';
import { AvatarView } from '../chatlist/AvatarView';
import {
  getActiveTdAccountSlot, getChatStore, getFolderStore, getTdClient, getUserStore
} from '../../tdkit/Globals';
import { TD_SESSION_EPOCH, TD_ACCOUNT_SWITCHING } from '../../tdkit/AccountRegistry';
import {
  COLOR_ON_PRIMARY, COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_ICON_SECONDARY, COLOR_TEXT_SECONDARY,
  KEY_APP_DARK
} from '../../util/theme';
import {
  KEY_POWER_EFFECT_REPLY, KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration
} from '../../store/AppSettings';
import { SHARE_TARGET_LIMIT, ShareTarget, orderShareTargets } from '../../util/shareTargets';
import { recentOutgoingChats } from '../../util/recentOutgoing';
import { ShareRow } from '../../util/shareSearch';
import { MediaSendItem, MessageStore } from '../../store/MessageStore';
import { ShareArrivalHost, sendShareDirectly } from '../../util/shareArrival';
import { SharedItem, SharedPayload } from '../../util/sharedContent';
import { ShareMediaGeometry, upgradeLivePhotos } from '../../util/shareLivePhoto';
import { toggleTarget } from '../../util/targetSelection';
import { FanoutResult, fanoutShare } from '../../util/shareFanout';
import { str } from '../../util/strings';
import { logE } from '../../util/log';
import {
  ShareCapacityPlan, SharePrimaryActionState, ShareSummaryModel, ShareTargetProgressRow,
  computeShareCapacityPlan, computeSharePrimaryAction, knownChatStagedMediaCount,
  summarizeSharedPayload, trimPayloadForSingleStage
} from '../../util/shareSheetModel';
import {
  ShareCapacityConfirmSubView, ShareContentPreviewSubView, ShareProgressSubView,
  ShareSelectedChatsSubView, ShareSelectedRowDisplay
} from './ShareSheetSubViews';
import { ForwardChatCapabilities, inspectForwardChat } from '../../services/ForwardTargetInspector';

const SEARCH_DEBOUNCE_MS: number = 220;
const PICKER_WINDOW_SIZE: number = 48;
const AUTO_PAGE_MIN_ALLOWED_ALL: number = 36;
const AUTO_PAGE_MIN_ALLOWED_FOLDER: number = PICKER_WINDOW_SIZE;
const AUTO_PAGE_SCROLL_STEP: number = 24;
const MAX_AUTO_PAGES: number = 24;
const MAX_EMPTY_LOAD_RETRIES: number = 3;
const FILTER_NOTIFY_COALESCE_MS: number = 60;
const DRAG_DISMISS_THRESHOLD_VP: number = 96;

const RECENT_ROW_HEIGHT: number = 92;
const RECENT_CELL_WIDTH: number = 70;
const RECENT_AVATAR: number = 50;

type ShareSubViewMode = 'main' | 'preview' | 'selected' | 'capacity' | 'progress';

@Component
export struct ShareTargetSheet {
  @Prop preview: string = '';
  @Prop initialCapacityChatId: number = 0;
  @Prop capacityTriggerNonce: number = 0;
  onPick: (chatId: number) => void = (): void => {};
  onCancel: () => void = (): void => {};
  onOpenChatToCheck: (chatId: number) => void = (_id: number): void => {};
  onRegisterBackHandler: (handler: (() => boolean) | null) => void =
    (_h: (() => boolean) | null): void => {};

  // 静态快照池（打开面板/切文件夹时拍一次，不实时跟随消息重排）与当前窗口切片。
  private snapshotPool: ChatEntry[] = [];
  private snapshotIds: Set<number> = new Set<number>();
  private visibleWindow: number = PICKER_WINDOW_SIZE;
  private chats: ChatEntry[] = [];
  private recentPool: ShareTarget[] = [];
  @State private query: string = '';
  @State private loadState: 'loading' | 'ready' | 'error' = 'loading';
  private results: ShareRow[] = [];
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @StorageProp('keyboardHeightVp') keyboardH: number = 0;
  @StorageProp(KEY_APP_DARK) appDark: boolean = false;
  @StorageProp('screenWidthVp') screenW: number = 360;
  @StorageProp('screenHeightVp') screenH: number = 780;
  @StorageProp(TD_SESSION_EPOCH) sessionEpoch: number = 0;
  @StorageProp(TD_ACCOUNT_SWITCHING) accountSwitching: boolean = false;

  @State private selectedIds: number[] = [];
  @State private sending: boolean = false;
  private sendingChatId: number = 0;
  @State private searching: boolean = false;
  @State private folderId: number = ALL_FOLDER_ID;
  @State private folders: FolderInfo[] = [];
  private unsubFolders: (() => void) | null = null;
  private seq: number = 0;
  private sendSeq: number = 0;
  private unsubPayload: (() => void) | null = null;
  private progress: Map<number, SendProgress> = new Map<number, SendProgress>();
  private taskPayload: SharedPayload | null = null;
  private searchSeq: number = 0;
  private searchTimer: number = -1;
  private gridModel: TargetGridModel = new TargetGridModel();
  private recentModel: TargetGridModel = new TargetGridModel();
  private cachedRawRows: ShareRow[] = [];
  @State private hasDisplayRows: boolean = false;
  @State private hasRecentRows: boolean = false;

  private allowedTargetSet: Set<number> = new Set<number>();
  @State private checkingTargets: boolean = true;
  @State private checkingVisible: boolean = true;
  @State private targetCheckFailed: boolean = false;
  private targetFilter: TargetSendFilter | null = null;
  private targetFilterReady: boolean = false;
  private autoPageTimer: number = -1;
  private autoPageSeq: number = -1;
  private autoPagesUsed: number = 0;
  private emptyMoreCount: number = 0;
  private autoPageExhausted: boolean = false;
  private minAllowedTargets: number = AUTO_PAGE_MIN_ALLOWED_ALL;
  @State private loadingMore: boolean = false;

  // ====== UED 增强状态（在 @Styles 之后初始化/消费，保持既有 VM 单测零破坏） ======
  @State private subView: ShareSubViewMode = 'main';
  @State private searchExpanded: boolean = false;
  @State private searchDisplayRows: ShareRow[] = [];
  @State private searchPartialFailed: boolean = false;
  @State private searchHasMoreLocal: boolean = false;
  @State private payloadRevision: number = 0;
  @State private summary: ShareSummaryModel = {
    category: 'text', totalCount: 0, photoCount: 0, videoCount: 0, fileCount: 0, audioCount: 0,
    stageableMedia: [], immediateMedia: [], firstThumbUri: '', firstReadableName: '',
    caption: '', hasStageable: false, hasImmediate: false, isMixed: false, hasLink: false,
    batchCountForDirect: 0
  };
  @State private orderedItems: SharedItem[] = [];
  @State private isRecoveryBanner: boolean = false;
  @State private progressRows: ShareTargetProgressRow[] = [];
  @State private activeSendingTitle: string = '';
  @State private capacityChatId: number = 0;
  @State private capacityPlan: ShareCapacityPlan = {
    maxSlots: 9, existingKnown: false, existingCount: 0, remainingSlots: 9,
    incomingCount: 0, willAdd: [], willDrop: [], zeroSlots: false, mixedCaptionNeedsConfirm: false
  };
  @State private dragOffsetY: number = 0;
  @State private capsVersion: number = 0;

  private entryEpoch: number = -1;
  private enhancedReady: boolean = false;
  private summaryGeneration: number = -1;
  private handledCapacityNonce: number = 0;
  private lastKeyboardOpen: boolean = false;
  private searchLocalLimit: number = 120;
  private countFlipTransition: ContentTransition | null = null;
  private selectedMetaCache: Map<number, ShareRow> = new Map<number, ShareRow>();
  private chatCapsCache: Map<number, ForwardChatCapabilities> = new Map<number, ForwardChatCapabilities>();
  private chatCapsPending: Set<number> = new Set<number>();
  private preparedGeometry: Map<string, ShareMediaGeometry> | null = null;
  private preparedForPayload: SharedPayload | null = null;

  private isTargetAllowed(chatId: number): boolean {
    return this.allowedTargetSet.has(chatId);
  }

  private syncGridSelection(): void {
    this.gridModel.setSelection(this.selectedIds, this.sendingChatId);
    this.recentModel.setSelection(this.selectedIds, this.sendingChatId);
  }

  private startTargetFilter(): void {
    this.targetFilter?.dispose();
    this.targetFilterReady = false;
    const client = getTdClient();
    const filter: TargetSendFilter = new TargetSendFilter(
      (request: TdRequest): Promise<TdObject> => client.send(request, 15000),
      async (): Promise<string[]> => {
        const payload = peekPendingShare();
        if (payload === null) { throw new Error('share ended'); }
        return sharedSendPermissions(payload);
      },
      (): void => {
        if (this.targetFilter !== filter) { return; }
        this.allowedTargetSet = filter.allowedSet();
        this.targetFilterReady = filter.isReady();
        const nextChecking: boolean = filter.checking();
        const nextFailed: boolean = filter.failed();
        if (this.checkingTargets !== nextChecking) { this.checkingTargets = nextChecking; }
        if (this.targetCheckFailed !== nextFailed) { this.targetCheckFailed = nextFailed; }
        this.syncCheckingVisible();
        this.rebuildDisplayRows();
        if (!this.sending && this.targetFilterReady && !nextFailed) {
          if (!filter.checkingIds(this.selectedIds)) {
            const pruned: number[] = this.selectedIds.filter((id: number): boolean => this.allowedTargetSet.has(id));
            if (pruned.length !== this.selectedIds.length) {
              this.selectedIds = pruned;
              this.syncGridSelection();
            }
          }
          if (!this.checkingVisible) {
            this.scheduleAutoPageCheck();
          }
        }
      }, (): boolean => client === getTdClient(), FILTER_NOTIFY_COALESCE_MS);
    this.targetFilter = filter;
    filter.reload();
    this.refreshTargets();
  }

  private syncCheckingVisible(): void {
    const ids: number[] = this.cachedRawRows.map((row: ShareRow): number => row.chatId);
    const next: boolean = this.targetFilter !== null && this.targetFilter.checkingIds(ids);
    if (this.checkingVisible !== next) {
      this.checkingVisible = next;
    }
  }

  private refreshTargets(): void {
    this.cachedRawRows = this.rawRows();
    const ids: number[] = this.cachedRawRows.map((row: ShareRow): number => row.chatId);
    for (let i: number = 0; i < this.recentPool.length; i++) {
      ids.push(this.recentPool[i].chatId);
    }
    for (let i: number = 0; i < this.selectedIds.length; i++) {
      ids.push(this.selectedIds[i]);
    }
    this.targetFilter?.include(ids, true);
    this.syncCheckingVisible();
    this.rebuildDisplayRows();
    if (!this.sending && this.targetFilterReady && !this.checkingVisible && !this.targetCheckFailed) {
      this.scheduleAutoPageCheck();
    }
  }

  private rebuildDisplayRows(): void {
    // 仅在常用栏实际可见（全部文件夹 + 空词 + 键盘未升起）时展示并去重「我的收藏」，
    // 防止键盘升起藏掉常用栏后又把网格里的收藏过滤掉导致虚假空态。
    const showRecent: boolean = this.folderId === ALL_FOLDER_ID && this.query.trim() === '' && this.keyboardH <= 0;
    const allowedRecent: ShareTarget[] = showRecent ? this.recent() : [];
    const recentRows: ShareRow[] = allowedRecent.map((target: ShareTarget): ShareRow => ({
      chatId: target.chatId,
      title: target.isSavedMessages ? str('cl_saved_messages') : target.title,
      subtitle: '',
      avatarPath: target.avatarPath,
      initials: target.initials,
      isSavedMessages: target.isSavedMessages
    }));
    this.recentModel.setRows(recentRows);
    const nextHasRecent: boolean = recentRows.length > 0;
    if (this.hasRecentRows !== nextHasRecent) {
      this.hasRecentRows = nextHasRecent;
    }
    const savedInRecent: boolean = nextHasRecent &&
      allowedRecent.some((target: ShareTarget): boolean => target.isSavedMessages);
    const baseRows: ShareRow[] = this.query.trim() === ''
      ? (this.folderId === ALL_FOLDER_ID ? pickerChatRows(this.chats)
        : this.chats.filter((c: ChatEntry): boolean => c.id !== 0).map((c: ChatEntry): ShareRow => ({
            chatId: c.id, title: c.title, subtitle: c.lastMessageText,
            avatarPath: c.avatarPath, initials: c.initials, isSavedMessages: c.isSavedMessages
          })))
      : this.results;
    const filtered: ShareRow[] = [];
    for (let i: number = 0; i < baseRows.length; i++) {
      const row: ShareRow = baseRows[i];
      if (!this.isTargetAllowed(row.chatId)) { continue; }
      if (savedInRecent && row.isSavedMessages) { continue; }
      filtered.push(row);
    }
    this.gridModel.setRows(filtered);
    this.searchDisplayRows = filtered;
    const nextHasRows: boolean = filtered.length > 0;
    if (this.hasDisplayRows !== nextHasRows) {
      this.hasDisplayRows = nextHasRows;
    }
  }

  aboutToAppear(): void {
    this.startTargetFilter();
    this.unsubFolders = getFolderStore().subscribe((folders: FolderInfo[]): void => {
      this.folders = folders;
      if (this.folderId !== ALL_FOLDER_ID && !folders.some((folder: FolderInfo): boolean => folder.id === this.folderId)) {
        this.selectFolder(ALL_FOLDER_ID);
      }
    });
    this.captureSnapshot();
    this.loadChats();
    this.unsubPayload = onPendingShareChanged((): void => {
      this.sendSeq++;
      this.sending = false;
      this.sendingChatId = 0;
      this.selectedIds = [];
      this.selectedMetaCache.clear();
      this.syncGridSelection();
      this.progress.clear();
      this.taskPayload = null;
      this.progressRows = [];
      this.searchExpanded = false;
      this.query = '';
      this.results = [];
      this.searching = false;
      this.searchPartialFailed = false;
      this.searchHasMoreLocal = false;
      this.searchLocalLimit = 120;
      if (this.searchTimer !== -1) {
        clearTimeout(this.searchTimer);
        this.searchTimer = -1;
      }
      this.searchSeq++;
      this.capacityChatId = 0;
      this.subView = 'main';
      this.payloadRevision++;
      this.resetAutoPageState();
      this.startTargetFilter();
    });
  }

  aboutToDisappear(): void {
    this.targetFilter?.dispose();
    this.targetFilter = null;
    this.targetFilterReady = false;
    this.clearAutoPageTimer();
    this.sendSeq++;
    this.unsubFolders?.();
    this.unsubFolders = null;
    this.unsubPayload?.();
    this.unsubPayload = null;
    this.searchSeq++;
    this.searching = false;
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.seq++;
    this.onRegisterBackHandler(null);
  }

  private listKeys(): string[] {
    return this.folderId === ALL_FOLDER_ID ? ['main', 'archive'] : [forwardListKey(this.folderId)];
  }

  private captureSnapshot(): void {
    const store = getChatStore();
    const seen: Set<number> = new Set<number>();
    const rows: ChatEntry[] = [];
    for (const key of this.listKeys()) {
      for (const chat of store.getChats(key)) {
        if (chat.id !== 0 && !seen.has(chat.id)) {
          seen.add(chat.id);
          rows.push(chat);
        }
      }
    }
    this.snapshotPool = rows;
    this.snapshotIds = seen;
    this.visibleWindow = PICKER_WINDOW_SIZE;
    this.recentPool = this.folderId === ALL_FOLDER_ID ? this.rawRecent() : [];
    this.applyVisibleSlice();
  }

  private appendNewFromStore(): boolean {
    const store = getChatStore();
    let added: boolean = false;
    for (const key of this.listKeys()) {
      for (const chat of store.getChats(key)) {
        if (chat.id !== 0 && !this.snapshotIds.has(chat.id)) {
          this.snapshotIds.add(chat.id);
          this.snapshotPool.push(chat);
          added = true;
        }
      }
    }
    return added;
  }

  private applyVisibleSlice(): void {
    const slice: ChatEntry[] = this.snapshotPool.slice(0, this.visibleWindow);
    this.chats = slice;
    if (this.chats.length > 0 && this.loadState !== 'ready') {
      this.loadState = 'ready';
    }
    this.refreshTargets();
  }

  private async loadListPages(more: boolean): Promise<boolean> {
    const store = getChatStore();
    const loaded = await Promise.all(this.listKeys().map((key: string): Promise<boolean> =>
      more ? store.loadMore(key) : store.ensureLoaded(key)));
    const ok: boolean = loaded.some((item: boolean): boolean => item);
    if (ok) {
      await store.flushChatListSnapshot();
    }
    return ok;
  }

  private initialAutoPageTarget(): number {
    return this.folderId === ALL_FOLDER_ID ? AUTO_PAGE_MIN_ALLOWED_ALL : AUTO_PAGE_MIN_ALLOWED_FOLDER;
  }

  private clearAutoPageTimer(): void {
    if (this.autoPageTimer !== -1) {
      clearTimeout(this.autoPageTimer);
      this.autoPageTimer = -1;
    }
    this.autoPageSeq = -1;
  }

  private resetAutoPageState(): void {
    this.clearAutoPageTimer();
    this.autoPagesUsed = 0;
    this.emptyMoreCount = 0;
    this.autoPageExhausted = false;
    this.minAllowedTargets = this.initialAutoPageTarget();
    this.loadingMore = false;
  }

  private scheduleAutoPageCheck(): void {
    if (this.autoPageTimer !== -1) {
      if (this.autoPageSeq === this.seq) { return; }
      this.clearAutoPageTimer();
    }
    const seq: number = this.seq;
    this.autoPageSeq = seq;
    this.autoPageTimer = setTimeout((): void => {
      this.autoPageTimer = -1;
      this.autoPageSeq = -1;
      if (seq !== this.seq) { return; }
      this.maybeAutoPageTargets();
    }, 0);
  }

  private allowedChatCount(): number {
    let count: number = 0;
    for (let i: number = 0; i < this.chats.length; i++) {
      if (this.allowedTargetSet.has(this.chats[i].id)) { count++; }
    }
    return count;
  }

  private allListsExhausted(): boolean {
    const store = getChatStore();
    return this.listKeys().every((key: string): boolean => store.isListExhausted(key));
  }

  private maybeAutoPageTargets(): void {
    if (this.sending || this.query.trim() !== '' || !this.targetFilterReady || this.checkingVisible ||
      this.targetCheckFailed || this.loadingMore || this.autoPageExhausted || this.loadState === 'loading') {
      return;
    }
    if (this.autoPagesUsed >= MAX_AUTO_PAGES || this.allowedChatCount() >= this.minAllowedTargets) {
      return;
    }
    if (this.visibleWindow < this.snapshotPool.length) {
      this.autoPagesUsed++;
      this.visibleWindow += PICKER_WINDOW_SIZE;
      this.applyVisibleSlice();
      return;
    }
    if (this.allListsExhausted()) {
      this.autoPageExhausted = true;
      return;
    }
    this.autoPagesUsed++;
    this.loadMoreTargetsInternal(true);
  }

  private loadMoreTargets(): void {
    if (this.query.trim() !== '') { return; }
    this.autoPagesUsed = 0;
    this.emptyMoreCount = 0;
    this.autoPageExhausted = false;
    this.minAllowedTargets = Math.max(this.minAllowedTargets, this.allowedChatCount() + AUTO_PAGE_SCROLL_STEP);
    this.loadMoreTargetsInternal(false);
  }

  private loadMoreTargetsInternal(fromAutoPage: boolean): void {
    if (this.query.trim() !== '') { return; }
    if (this.visibleWindow < this.snapshotPool.length) {
      this.visibleWindow += PICKER_WINDOW_SIZE;
      this.applyVisibleSlice();
      return;
    }
    if (this.loadingMore) { return; }
    this.loadingMore = true;
    const seq: number = this.seq;
    this.loadListPages(true).then((ok: boolean): void => {
      if (seq !== this.seq) { return; }
      this.loadingMore = false;
      if (this.appendNewFromStore()) {
        this.emptyMoreCount = 0;
        this.visibleWindow += PICKER_WINDOW_SIZE;
        this.applyVisibleSlice();
      } else if (!ok || this.allListsExhausted()) {
        this.autoPageExhausted = true;
      } else {
        this.emptyMoreCount++;
        if (this.emptyMoreCount >= MAX_EMPTY_LOAD_RETRIES) {
          this.autoPageExhausted = true;
        } else if (fromAutoPage) {
          this.scheduleAutoPageCheck();
        }
      }
    }).catch((): void => {
      if (seq !== this.seq) { return; }
      this.loadingMore = false;
      this.autoPageExhausted = true;
    });
  }

  private selectFolder(id: number): void {
    if (this.sending || id === this.folderId) { return; }
    this.folderId = id;
    this.resetAutoPageState();
    this.captureSnapshot();
    this.loadChats();
    if (this.query.trim() !== '') {
      this.onQueryChanged(this.query);
    }
  }

  private onQueryChanged(value: string): void {
    this.query = value;
    const trimmed: string = value.trim();
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.searchSeq++;
    if (trimmed === '') {
      this.searching = false;
      this.results = [];
      this.refreshTargets();
      return;
    }
    this.searching = true;
    this.results = localShareRows(trimmed, this.folderId, true);
    this.refreshTargets();
    const seq: number = this.searchSeq;
    const folderId: number = this.folderId;
    this.searchTimer = setTimeout((): void => {
      this.searchTimer = -1;
      searchShareRows(trimmed, folderId, true).then((rows: ShareRow[]): void => {
        if (seq === this.searchSeq) {
          this.searching = false;
          this.results = rows;
          this.refreshTargets();
        }
      }).catch((): void => {
        if (seq === this.searchSeq) { this.searching = false; }
      });
    }, SEARCH_DEBOUNCE_MS);
  }

  private loadChats(): void {
    this.clearAutoPageTimer();
    if (this.targetCheckFailed) { this.startTargetFilter(); }
    this.loadState = this.chats.length > 0 ? 'ready' : 'loading';
    const seq: number = ++this.seq;
    Promise.all([this.loadListPages(false), ensureSavedTarget().then((): boolean => true).catch((): boolean => false)])
      .then((loaded: boolean[]): void => {
      const success: boolean = loaded[0] || loaded[1];
      if (seq !== this.seq) { return; }
      const hadFullWindow: boolean = this.chats.length >= this.visibleWindow;
      const appended: boolean = this.appendNewFromStore();
      if (this.recentPool.length === 0) {
        this.recentPool = this.rawRecent();
      }
      if (appended && !hadFullWindow) {
        this.applyVisibleSlice();
      } else if (this.chats.length === 0 && this.snapshotPool.length > 0) {
        this.applyVisibleSlice();
      }
      this.loadState = !success && this.chats.length === 0 ? 'error' : 'ready';
      if (this.loadState === 'ready') {
        this.scheduleAutoPageCheck();
      }
    });
  }

  private recent(): ShareTarget[] {
    return this.recentPool.filter((row: ShareTarget): boolean => this.isTargetAllowed(row.chatId));
  }

  private rawRecent(): ShareTarget[] {
    const store = getChatStore();
    const recentIds: number[] = recentOutgoingChats();
    const pool: ChatEntry[] = store.getChats('main').slice();
    const seen: Set<number> = new Set<number>(pool.map((chat: ChatEntry): number => chat.id));
    for (let i = 0; i < recentIds.length; i++) {
      const id: number = recentIds[i];
      if (id !== 0 && !seen.has(id)) {
        const entry = store.entryOf(id);
        if (entry !== undefined && entry.id !== 0) {
          seen.add(id);
          pool.push(entry);
        }
      }
    }
    return pickerRows(orderShareTargets(pool, recentIds, SHARE_TARGET_LIMIT)
      .map((target: ShareTarget): ShareRow => ({ chatId: target.chatId, title: target.title,
        subtitle: '', avatarPath: target.avatarPath, initials: target.initials,
        isSavedMessages: target.isSavedMessages }))).slice(0, SHARE_TARGET_LIMIT);
  }

  private rawRows(): ShareRow[] {
    if (this.query.trim() === '') {
      const rows: ShareRow[] = this.folderId === ALL_FOLDER_ID
        ? pickerChatRows(this.chats)
        : this.chats.filter((c: ChatEntry): boolean => c.id !== 0).map((c: ChatEntry): ShareRow => ({
            chatId: c.id, title: c.title, subtitle: c.lastMessageText,
            avatarPath: c.avatarPath, initials: c.initials, isSavedMessages: c.isSavedMessages
          }));
      const savedInRecent: boolean = this.folderId === ALL_FOLDER_ID && this.keyboardH <= 0 &&
        this.recent().some((target: ShareTarget): boolean => target.isSavedMessages);
      return savedInRecent ? rows.filter((row: ShareRow): boolean => !row.isSavedMessages) : rows;
    }
    return this.results;
  }

  @Styles
  closeNormalStyle() {
    .backgroundColor(Color.Transparent)
    .borderRadius(22)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  closePressedStyle() {
    .backgroundColor($r('app.color.press_overlay'))
    .borderRadius(22)
    .scale({ x: 0.92, y: 0.92 })
  }

  // ==================== UED 增强交互、子视图与批量直发编排 ====================

  private initEnhancedShareSheet(): void {
    if (this.enhancedReady) { return; }
    this.enhancedReady = true;
    this.entryEpoch = this.sessionEpoch;
    this.lastKeyboardOpen = this.keyboardH > 0;
    this.refreshSummaryFromInbox();
    this.openPendingCapacityIfRequested();
    this.onRegisterBackHandler((): boolean => this.handleLayeredBack());
  }

  private refreshSummaryFromInbox(): void {
    const payload: SharedPayload | null = peekPendingShare();
    this.summary = summarizeSharedPayload(payload);
    this.orderedItems = payload !== null ? payload.media.slice() : [];
    this.isRecoveryBanner = isQuickShareRecovery();
    this.summaryGeneration = pendingShareGeneration();
    this.preparedForPayload = null;
    this.preparedGeometry = null;
  }

  private openPendingCapacityIfRequested(): void {
    if (this.initialCapacityChatId === 0 || this.capacityTriggerNonce === this.handledCapacityNonce) {
      return;
    }
    this.handledCapacityNonce = this.capacityTriggerNonce;
    const cid: number = this.initialCapacityChatId;
    this.capacityChatId = cid;
    this.selectedIds = [cid];
    this.rememberSelectedMeta(cid);
    this.syncGridSelection();
    this.capacityPlan = computeShareCapacityPlan(this.summary, knownChatStagedMediaCount(cid));
    this.subView = 'capacity';
  }

  private sessionGuardOpacity(): number {
    if (this.enhancedReady) {
      if (this.accountSwitching || (this.entryEpoch >= 0 && this.entryEpoch !== this.sessionEpoch)) {
        setTimeout((): void => { this.onCancel(); }, 0);
      }
      // 按批次代数判断换批（不再只比对数量与配文，确保同数同文换图/换 PDF 立即全量刷新）。
      const liveGen: number = pendingShareGeneration();
      if (this.summaryGeneration !== liveGen) {
        this.summaryGeneration = liveGen;
        setTimeout((): void => {
          this.refreshSummaryFromInbox();
          this.openPendingCapacityIfRequested();
        }, 0);
      } else if (this.initialCapacityChatId !== 0 && this.capacityTriggerNonce !== this.handledCapacityNonce) {
        setTimeout((): void => { this.openPendingCapacityIfRequested(); }, 0);
      }
      // 键盘显隐切换时同步刷新常用栏与网格的「我的收藏」去重状态。
      const kbOpen: boolean = this.keyboardH > 0;
      if (kbOpen !== this.lastKeyboardOpen) {
        this.lastKeyboardOpen = kbOpen;
        setTimeout((): void => { this.rebuildDisplayRows(); }, 0);
      }
      // 搜索命中被权限滤空但本地仍有未检查候选时自动继续查下一批，避免过早提示无匹配。
      if (this.query.trim() !== '' && this.searchHasMoreLocal && !this.searching &&
        !this.checkingVisible && this.searchDisplayRows.length === 0 && this.searchLocalLimit < 600) {
        setTimeout((): void => { this.loadMoreSearchCandidates(); }, 0);
      }
    }
    return 1;
  }

  private handleLayeredBack(): boolean {
    if (this.subView === 'preview' || this.subView === 'selected' || this.subView === 'capacity') {
      this.subView = 'main';
      return true;
    }
    if (this.subView === 'progress') {
      this.onCancel();
      return true;
    }
    if (this.searchExpanded) {
      this.searchExpanded = false;
      this.onQueryChanged('');
      return true;
    }
    this.onCancel();
    return true;
  }

  private numericTransition(): ContentTransition | undefined {
    if (powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180) <= 0) {
      return undefined;
    }
    if (this.countFlipTransition === null) {
      this.countFlipTransition = new NumericTextTransition({ flipDirection: FlipDirection.UP, enableBlur: false });
    }
    return this.countFlipTransition;
  }

  private subViewTransition(): TransitionEffect {
    const dur: number = powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180);
    if (dur <= 0) { return TransitionEffect.IDENTITY; }
    return TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: 18 }))
      .animation({ duration: dur, curve: Curve.EaseOut });
  }

  private isLockedTarget(chatId: number): boolean {
    for (let i: number = 0; i < this.progressRows.length; i++) {
      const row: ShareTargetProgressRow = this.progressRows[i];
      if (row.chatId === chatId && (row.status === 'submitted' || row.status === 'uncertain')) {
        return true;
      }
    }
    return false;
  }

  private pendingRetryTargets(): number[] {
    return this.selectedIds.filter((cid: number): boolean => !this.isLockedTarget(cid));
  }

  private hasNewlyAddedInRetry(): boolean {
    if (this.taskPayload === null) { return false; }
    const pending: number[] = this.pendingRetryTargets();
    for (let i: number = 0; i < pending.length; i++) {
      const cid: number = pending[i];
      if (!this.progressRows.some((r: ShareTargetProgressRow): boolean => r.chatId === cid)) {
        return true;
      }
    }
    return false;
  }

  private rememberSelectedMeta(chatId: number): void {
    const fromResults = this.results.find((r: ShareRow): boolean => r.chatId === chatId);
    const fromGrid = this.gridModel.stateOf(chatId)?.row ?? this.recentModel.stateOf(chatId)?.row;
    const entry = getChatStore().entryOf(chatId);
    const prev = this.selectedMetaCache.get(chatId);
    const src = fromResults ?? fromGrid;
    const isSaved: boolean = src?.isSavedMessages ?? entry?.isSavedMessages ?? prev?.isSavedMessages ?? false;
    const title: string = isSaved
      ? str('cl_saved_messages')
      : (src?.title || entry?.title || prev?.title || '');
    const avatarPath: string = src?.avatarPath || entry?.avatarPath || prev?.avatarPath || '';
    const initials: string = src?.initials || entry?.initials || prev?.initials || (title !== '' ? title.slice(0, 1) : '?');
    const subtitle: string = src?.subtitle || prev?.subtitle || '';
    if (title !== '' || isSaved) {
      this.selectedMetaCache.set(chatId, {
        chatId, title, subtitle, avatarPath, initials, isSavedMessages: isSaved
      });
    }
  }

  private toggle(chatId: number): void {
    if (!this.isTargetAllowed(chatId) || this.sending) { return; }
    // 已提交或待核对的收件人锁定不可重复提交，防止误重发或空转提示。
    if (this.isLockedTarget(chatId)) {
      showToast($r('app.string.ss_target_already_locked'), 1600);
      return;
    }
    const adding: boolean = this.selectedIds.indexOf(chatId) < 0;
    if (adding) {
      this.rememberSelectedMeta(chatId);
    }
    this.selectedIds = toggleTarget(this.selectedIds, chatId);
    // 本批每个收件人的既有提交进度保留到本批明确结束，取消勾选绝不销毁 progress，
    // 防止清空再选时重发已提交步骤。
    this.syncGridSelection();
  }

  private hasAnyUncertainTask(): boolean {
    let uncertain: boolean = false;
    this.progress.forEach((p: SendProgress): void => {
      if (p.hasUncertain()) { uncertain = true; }
    });
    return uncertain;
  }

  private hasAnyRetryableTask(): boolean {
    if (this.taskPayload === null) { return false; }
    return this.pendingRetryTargets().length > 0;
  }

  private chatMetaOf(chatId: number): ShareSelectedRowDisplay {
    const fromGrid = this.gridModel.stateOf(chatId)?.row ?? this.recentModel.stateOf(chatId)?.row;
    const fromResults = this.results.find((r: ShareRow): boolean => r.chatId === chatId);
    const cached = this.selectedMetaCache.get(chatId);
    const entry = getChatStore().entryOf(chatId);
    const caps: ForwardChatCapabilities | undefined = this.chatCapsCache.get(chatId);
    const isSaved: boolean = fromGrid?.isSavedMessages ?? fromResults?.isSavedMessages ??
      cached?.isSavedMessages ?? entry?.isSavedMessages ?? false;
    const title: string = isSaved
      ? str('cl_saved_messages')
      : (fromGrid?.title || fromResults?.title || cached?.title || entry?.title || '');
    const avatarPath: string = fromGrid?.avatarPath || fromResults?.avatarPath ||
      cached?.avatarPath || entry?.avatarPath || '';
    const initials: string = fromGrid?.initials || fromResults?.initials ||
      cached?.initials || entry?.initials || (title !== '' ? title.slice(0, 1) : '?');
    const subParts: string[] = [];
    if (isSaved) {
      subParts.push(str('fw_saved_only_self'));
    } else if (caps !== undefined) {
      if (caps.username !== '') { subParts.push(`@${caps.username}`); }
      if (caps.memberCount > 0) { subParts.push(str('ss_members_count', caps.memberCount)); }
      if (caps.isArchived) { subParts.push(str('cl_archive')); }
    }
    return {
      chatId,
      title,
      subtitle: subParts.join(' · '),
      avatarPath,
      initials,
      isSavedMessages: isSaved,
      locked: this.isLockedTarget(chatId)
    };
  }

  private prefetchMetaForIds(ids: number[]): void {
    const client = getTdClient();
    const port = (r: TdRequest): Promise<TdObject> => client.send(r, 6000);
    const selfId: number = getChatStore().selfUserId();
    for (let i: number = 0; i < ids.length && i < 16; i++) {
      const cid: number = ids[i];
      if (cid === 0 || this.chatCapsCache.has(cid) || this.chatCapsPending.has(cid)) { continue; }
      this.chatCapsPending.add(cid);
      inspectForwardChat(port, cid, selfId).then((caps: ForwardChatCapabilities): void => {
        this.chatCapsPending.delete(cid);
        this.chatCapsCache.set(cid, caps);
        this.capsVersion++;
      }).catch((): void => {
        this.chatCapsPending.delete(cid);
      });
    }
  }

  private selectedDisplayRows(): ShareSelectedRowDisplay[] {
    const _v: number = this.capsVersion;
    const out: ShareSelectedRowDisplay[] = [];
    for (let i: number = 0; i < this.selectedIds.length; i++) {
      out.push(this.chatMetaOf(this.selectedIds[i]));
    }
    return out;
  }

  private currentPrimaryAction(): SharePrimaryActionState {
    const effectiveSelected: number[] = this.taskPayload !== null ? this.pendingRetryTargets() : this.selectedIds;
    const singleExisting: number | null = effectiveSelected.length === 1
      ? knownChatStagedMediaCount(effectiveSelected[0])
      : null;
    const action: SharePrimaryActionState = computeSharePrimaryAction(
      this.summary,
      effectiveSelected.length,
      this.taskPayload !== null,
      this.hasAnyUncertainTask(),
      this.hasAnyRetryableTask(),
      singleExisting
    );
    if (this.taskPayload !== null && action.kind === 'retry_send' && this.hasNewlyAddedInRetry()) {
      return {
        kind: action.kind,
        labelKey: action.labelKey,
        arrow: action.arrow,
        enabled: action.enabled,
        hintKey: 'ss_adjust_added_full_content_hint',
        hintCount: 0
      };
    }
    return action;
  }

  private confirm(): void {
    if (this.sending) { return; }
    const action: SharePrimaryActionState = this.currentPrimaryAction();
    if (!action.enabled) { return; }

    if (action.kind === 'check_chat') {
      const uncertainRow = this.progressRows.find(
        (r: ShareTargetProgressRow): boolean => r.status === 'uncertain'
      );
      if (uncertainRow !== undefined) {
        this.onOpenChatToCheck(uncertainRow.chatId);
      }
      return;
    }

    if (this.selectedIds.length === 0 ||
      !this.selectedIds.every((id: number): boolean => this.isTargetAllowed(id))) {
      return;
    }

    if (action.kind === 'confirm_capacity' && this.selectedIds.length === 1) {
      const targetId: number = this.selectedIds[0];
      this.capacityChatId = targetId;
      this.capacityPlan = computeShareCapacityPlan(this.summary, knownChatStagedMediaCount(targetId));
      this.subView = 'capacity';
      return;
    }

    if (this.selectedIds.length === 1 && this.taskPayload === null) {
      markQuickShareRecovery(false);
      this.onPick(this.selectedIds[0]);
      return;
    }
    this.fanout();
  }

  private confirmCapacityTrimmed(dropCaption: boolean): void {
    const payload: SharedPayload | null = peekPendingShare();
    if (payload === null || this.capacityChatId === 0) {
      this.subView = 'main';
      return;
    }
    // 确认前再按目标会话最新余量复核一次：若余量在确认前又缩小（例如 7→9），立即刷新确认页而不放行。
    const freshPlan: ShareCapacityPlan = computeShareCapacityPlan(
      this.summary, knownChatStagedMediaCount(this.capacityChatId)
    );
    if (freshPlan.remainingSlots < this.capacityPlan.remainingSlots) {
      this.capacityPlan = freshPlan;
      return;
    }
    const trimmed: SharedPayload = trimPayloadForSingleStage(
      payload, freshPlan.remainingSlots, dropCaption
    );
    stashPendingShare(trimmed, getActiveTdAccountSlot());
    this.onPick(this.capacityChatId);
  }

  private hostFor(chatId: number, active?: () => boolean): ShareArrivalHost {
    const store: MessageStore = new MessageStore(getTdClient(), getUserStore(), chatId, 0, 30, 0, 0);
    return {
      checkPermissions: (payload: SharedPayload): Promise<void> => store.checkSharePermissions(payload),
      appendMedia: (_items: MediaSendItem[]): number => 0,
      setDraft: (_text: string): void => {},
      draftText: (): string => '',
      scrollToBottom: (): void => {},
      sendDocument: (path: string, caption: string): Promise<void> =>
        store.sendDocumentAsync(path, caption, [], false, active),
      sendAudio: (path: string, caption: string): Promise<void> =>
        store.sendAudioAsync(path, caption, [], false, active),
      sendMedia: (items: MediaSendItem[], caption: string): Promise<void> =>
        store.sendMedia(items, caption, 0, [], false, active),
      sendText: (text: string): Promise<void> =>
        store.sendAsync(text, 0, [], { active })
    };
  }

  private async ensurePreparedGeometry(payload: SharedPayload): Promise<Map<string, ShareMediaGeometry>> {
    if (this.preparedForPayload === payload && this.preparedGeometry !== null) {
      return this.preparedGeometry;
    }
    const hasVideo: boolean = payload.media.some((it): boolean => it.kind === 'video');
    if (!hasVideo) {
      const empty = new Map<string, ShareMediaGeometry>();
      this.preparedForPayload = payload;
      this.preparedGeometry = empty;
      return empty;
    }
    try {
      // 批量直发只需对视频准备一次几何与封面元数据（竖拍不横置、带封面与时长），所有目标共享。
      const videoOnlyPayload: SharedPayload = {
        caption: '',
        media: payload.media.filter((it): boolean => it.kind === 'video')
      };
      const hostCtx = this.getUIContext().getHostContext() as common.Context;
      const upgraded = await upgradeLivePhotos(hostCtx, videoOnlyPayload);
      this.preparedForPayload = payload;
      this.preparedGeometry = upgraded.geometry;
      return upgraded.geometry;
    } catch (_e) {
      return new Map<string, ShareMediaGeometry>();
    }
  }

  private updateProgressRowStatus(
    chatId: number, status: 'pending' | 'sending' | 'submitted' | 'failed' | 'uncertain', errMsg: string = ''
  ): void {
    this.progressRows = this.progressRows.map((row: ShareTargetProgressRow): ShareTargetProgressRow => {
      if (row.chatId !== chatId) { return row; }
      return {
        chatId: row.chatId,
        title: row.title,
        avatarPath: row.avatarPath,
        initials: row.initials,
        isSavedMessages: row.isSavedMessages,
        status,
        errorMessage: errMsg
      };
    });
  }

  private fanout(): void {
    const payload: SharedPayload | null = peekPendingShare();
    if (payload === null) { return; }
    const isFreshTask: boolean = payload !== this.taskPayload;
    if (isFreshTask) {
      this.progress.clear();
      this.progressRows = [];
      this.taskPayload = payload;
    }
    const targets: number[] = this.pendingRetryTargets();
    if (targets.length === 0) {
      return;
    }
    const seq: number = ++this.sendSeq;
    const active = (): boolean => seq === this.sendSeq && peekPendingShare() === payload;

    // 构建或增量同步进度行：已提交与待核对行锁定不变，待重试失败行复位 pending，
    // 调整选择中新增的收件人必须在提交前写入进度行，保证所有尝试过的会话都可查结果。
    if (isFreshTask || this.progressRows.length === 0) {
      this.progressRows = targets.map((cid: number): ShareTargetProgressRow => {
        const meta: ShareSelectedRowDisplay = this.chatMetaOf(cid);
        return {
          chatId: cid,
          title: meta.title,
          avatarPath: meta.avatarPath,
          initials: meta.initials,
          isSavedMessages: meta.isSavedMessages,
          status: 'pending',
          errorMessage: ''
        };
      });
    } else {
      const targetSet = new Set<number>(targets);
      const existingIds = new Set<number>();
      const updated: ShareTargetProgressRow[] = this.progressRows.map((row: ShareTargetProgressRow): ShareTargetProgressRow => {
        existingIds.add(row.chatId);
        if (targetSet.has(row.chatId) && row.status === 'failed') {
          return {
            chatId: row.chatId, title: row.title, avatarPath: row.avatarPath,
            initials: row.initials, isSavedMessages: row.isSavedMessages,
            status: 'pending', errorMessage: ''
          };
        }
        return row;
      });
      for (let i: number = 0; i < targets.length; i++) {
        const cid: number = targets[i];
        if (!existingIds.has(cid)) {
          const meta: ShareSelectedRowDisplay = this.chatMetaOf(cid);
          updated.push({
            chatId: cid,
            title: meta.title,
            avatarPath: meta.avatarPath,
            initials: meta.initials,
            isSavedMessages: meta.isSavedMessages,
            status: 'pending',
            errorMessage: ''
          });
        }
      }
      this.progressRows = updated;
    }

    this.sending = true;
    this.subView = 'progress';

    this.ensurePreparedGeometry(payload).then((geometry: Map<string, ShareMediaGeometry>): Promise<FanoutResult> => {
      if (!active()) {
        const aborted: FanoutResult = { ok: 0, failed: targets.length, failedIds: targets };
        return Promise.resolve(aborted);
      }
      return fanoutShare(targets, (chatId: number): Promise<void> => {
        if (!active()) { return Promise.reject(new Error('share closed')); }
        const existingProg: SendProgress | undefined = this.progress.get(chatId);
        if (existingProg !== undefined && existingProg.hasUncertain()) {
          this.updateProgressRowStatus(chatId, 'uncertain');
          return Promise.reject(new Error('uncertain'));
        }
        this.sendingChatId = chatId;
        this.activeSendingTitle = this.chatMetaOf(chatId).title;
        this.updateProgressRowStatus(chatId, 'sending');
        this.syncGridSelection();
        let progress: SendProgress | undefined = this.progress.get(chatId);
        if (progress === undefined) { progress = new SendProgress(); this.progress.set(chatId, progress); }
        return sendShareDirectly(payload, this.hostFor(chatId, active), geometry, progress, active)
          .then((): void => {
            if (active()) { this.updateProgressRowStatus(chatId, 'submitted'); }
          })
          .catch((err: Error): Promise<void> => {
            if (active()) {
              const isUncertain: boolean = progress!.hasUncertain();
              this.updateProgressRowStatus(chatId, isUncertain ? 'uncertain' : 'failed', err.message ?? '');
            }
            return Promise.reject(err);
          });
      });
    }).then((result: FanoutResult): void => {
      if (!active()) { return; }
      const retryableFailed: number[] = result.failedIds.filter((cid: number): boolean => {
        const p = this.progress.get(cid);
        return p === undefined || !p.hasUncertain();
      });
      this.selectedIds = retryableFailed;
      this.sending = false;
      this.sendingChatId = 0;
      this.syncGridSelection();
      const anyFailedOrUncertain: boolean = this.progressRows.some(
        (r: ShareTargetProgressRow): boolean => r.status === 'failed' || r.status === 'uncertain'
      );
      if (!anyFailedOrUncertain && !this.hasAnyUncertainTask()) {
        // 全部提交成功：释放待分享载荷，同时保留结果页与「完成」按钮供用户确认并点击查看。
        clearPendingShareIf(payload);
        return;
      }
      logE(`ShareTargetSheet.fanout incomplete for ${result.failedIds.join(',')}`);
    });
  }

  private handleEnhancedSearch(value: string, keepLimit: boolean = false): void {
    this.query = value;
    this.searchPartialFailed = false;
    if (!keepLimit) {
      this.searchLocalLimit = 120;
      this.searchHasMoreLocal = false;
    }
    const trimmed: string = value.trim();
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.searchSeq++;
    if (trimmed === '') {
      this.searching = false;
      this.searchHasMoreLocal = false;
      this.results = [];
      this.refreshTargets();
      return;
    }
    this.searching = true;
    this.results = localShareRows(trimmed, this.folderId, true);
    this.refreshTargets();
    const seq: number = this.searchSeq;
    const folderId: number = this.folderId;
    const limit: number = this.searchLocalLimit;
    this.searchTimer = setTimeout((): void => {
      this.searchTimer = -1;
      searchShareRowsDetailed(trimmed, folderId, true, limit).then((res: DetailedShareSearchResult): void => {
        if (seq === this.searchSeq) {
          this.searching = false;
          this.results = res.rows;
          this.searchHasMoreLocal = res.hasMoreLocal;
          this.searchPartialFailed = res.remoteFailed || res.partialDetailFailure;
          this.refreshTargets();
          this.prefetchMetaForIds(res.rows.map((r: ShareRow): number => r.chatId));
        }
      }).catch((): void => {
        if (seq === this.searchSeq) {
          this.searching = false;
          this.searchPartialFailed = true;
        }
      });
    }, SEARCH_DEBOUNCE_MS);
  }

  private loadMoreSearchCandidates(): void {
    if (this.query.trim() === '' || this.searching || !this.searchHasMoreLocal) { return; }
    this.searchLocalLimit += 120;
    this.handleEnhancedSearch(this.query, true);
  }

  private summaryHeadline(): string {
    const s: ShareSummaryModel = this.summary;
    if (s.totalCount === 0) {
      return s.hasLink ? str('ss_sub_text_and_link') : str('ss_sub_text');
    }
    if (s.category === 'photos') {
      return str('ss_count_photos', s.photoCount);
    }
    if (s.category === 'videos') {
      return str('ss_count_videos', s.videoCount);
    }
    if (s.category === 'media') {
      return str('ss_count_media_mixed', s.photoCount, s.videoCount);
    }
    if (s.isMixed) {
      return str('ss_mixed_headline', s.immediateMedia.length, s.stageableMedia.length);
    }
    if (s.totalCount === 1 && s.firstReadableName !== '') {
      return s.firstReadableName;
    }
    if (s.category === 'audios') {
      return str('ss_count_audios', s.audioCount);
    }
    return str('ss_count_files', s.totalCount);
  }

  private summarySubline(): string {
    if (this.isRecoveryBanner && this.summary.totalCount > 0) {
      return str('ss_recovery_remaining_sub', this.summary.totalCount);
    }
    if (this.summary.caption.trim() !== '') {
      return this.summary.caption.trim();
    }
    if (this.summary.totalCount > 1 && this.summary.firstReadableName !== '') {
      return this.summary.firstReadableName;
    }
    if (this.summary.totalCount === 1) {
      return str('ss_tap_to_preview');
    }
    return this.preview !== '' ? this.preview : str('ss_tap_to_preview');
  }

  private bottomPaddingVp(): number {
    if (this.keyboardH > 0) {
      return Math.max(this.keyboardH, this.bottomSafe) + 6;
    }
    return Math.max(12, this.bottomSafe);
  }

  private sheetHeightPercent(): string {
    return this.screenH < 640 ? '92%' : '85%';
  }

  private isShortWindow(): boolean {
    return this.screenH < 640 || this.keyboardH > 0;
  }

  // ==================== 主面板 Builders ====================

  @Builder
  summaryCard(compact: boolean) {
    if (compact) {
      Row({ space: 8 }) {
        Text(this.summaryHeadline())
          .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
          .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(13).fontColor([COLOR_ICON_SECONDARY]);
      }
      .width('100%').constraintSize({ minHeight: 44 })
      .padding({ left: 12, right: 10, top: 6, bottom: 6 })
      .borderRadius(12).backgroundColor($r('app.color.surface_alt'))
      .accessibilityText(str('ss_preview_card_a11y', this.summaryHeadline()))
      .onClick((): void => { this.subView = 'preview'; });
    } else {
      Row({ space: 10 }) {
        if (this.summary.firstThumbUri !== '') {
          Image(this.summary.firstThumbUri.startsWith('file://')
            ? this.summary.firstThumbUri : `file://${this.summary.firstThumbUri}`)
            .width(44).height(44).borderRadius(11).objectFit(ImageFit.Cover);
        } else {
          Row() {
            SymbolGlyph($r(this.summary.category === 'audios'
              ? 'sys.symbol.music_note_list'
              : (this.summary.hasImmediate ? 'sys.symbol.doc_plaintext' : 'sys.symbol.text_bubble')))
              .fontSize(20)
              .fontColor([this.summary.category === 'audios' ? '#6D5BD0' : COLOR_PRIMARY]);
          }
          .width(44).height(44).borderRadius(11)
          .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0')
          .justifyContent(FlexAlign.Center);
        }

        Column({ space: 2 }) {
          Text(this.summaryHeadline())
            .fontSize(15).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          Text(this.summarySubline())
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Start);

        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([COLOR_ICON_SECONDARY]);
      }
      .width('100%').constraintSize({ minHeight: 60 })
      .padding({ left: 10, right: 12, top: 8, bottom: 8 })
      .borderRadius(16).backgroundColor($r('app.color.surface_alt'))
      .onClick((): void => { this.subView = 'preview'; });
    }
  }

  @Builder
  headerArea() {
    if (!this.searchExpanded) {
      Row({ space: 8 }) {
        Text($r('app.string.share_to'))
          .fontSize(22).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
          .layoutWeight(1).maxLines(1);

        Row() {
          SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(18).fontColor([COLOR_TEXT_PRIMARY]);
        }
        .width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.surface_alt'))
        .accessibilityText($r('app.string.fw_search'))
        .onClick((): void => { this.searchExpanded = true; });

        Row() {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(17).fontColor([COLOR_ICON_SECONDARY]);
        }
        .width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.surface_alt'))
        .accessibilityText($r('app.string.close'))
        .stateStyles({
          normal: this.closeNormalStyle,
          pressed: this.closePressedStyle
        })
        .animation({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 110),
          curve: Curve.EaseOut
        })
        .onClick((): void => { this.onCancel(); });
      }
      .width('100%');

      if (!this.isShortWindow()) {
        this.summaryCard(false);
      } else {
        this.summaryCard(true);
      }
    } else {
      Row({ space: 8 }) {
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(16).fontColor([COLOR_ICON_SECONDARY]);
          TextInput({ text: this.query, placeholder: $r('app.string.fw_search') })
            .layoutWeight(1).height(40).backgroundColor(Color.Transparent).padding({ left: 0, right: 0 })
            .defaultFocus(true)
            .onChange((value: string): void => { this.handleEnhancedSearch(value); });
          if (this.query !== '') {
            Row() {
              SymbolGlyph($r('sys.symbol.xmark_circle_fill')).fontSize(16).fontColor([COLOR_ICON_SECONDARY]);
            }
            .width(44).height(44).justifyContent(FlexAlign.Center)
            .accessibilityText($r('app.string.ss_clear_search'))
            .onClick((): void => { this.handleEnhancedSearch(''); });
          }
        }
        .layoutWeight(1).height(44).padding({ left: 12, right: 2 })
        .borderRadius(14).backgroundColor($r('app.color.surface_alt'));

        Row() {
          Text($r('app.string.cancel'))
            .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY);
        }
        .constraintSize({ minWidth: 44, minHeight: 44 }).padding({ left: 6, right: 4 })
        .justifyContent(FlexAlign.Center)
        .onClick((): void => {
          this.searchExpanded = false;
          this.handleEnhancedSearch('');
        });
      }
      .width('100%');

      if (this.keyboardH <= 0) {
        this.summaryCard(true);
      }
    }
  }

  @Builder
  skeletonLoadingView() {
    Column({ space: 14 }) {
      Grid() {
        ForEach([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11], (idx: number): void => {
          GridItem() {
            Column({ space: 6 }) {
              Column()
                .width(54).height(54).borderRadius(18)
                .backgroundColor($r('app.color.surface_alt'));
              Column()
                .width(42).height(10).borderRadius(5)
                .backgroundColor($r('app.color.surface_alt'));
            }
            .alignItems(HorizontalAlign.Center);
          }
        }, (idx: number): string => `sk_${idx}`);
      }
      .columnsTemplate('1fr 1fr 1fr 1fr')
      .rowsGap(14).columnsGap(8)
      .width('100%').layoutWeight(1);

      Row({ space: 8 }) {
        LoadingProgress().width(16).height(16).color(COLOR_PRIMARY);
        Text($r('app.string.ss_checking_available'))
          .fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
      }
      .padding({ bottom: 8 });
    }
    .layoutWeight(1).width('100%').padding({ top: 8 });
  }

  @Builder
  searchListArea() {
    if (this.searchDisplayRows.length === 0 && (this.searching || this.checkingVisible)) {
      this.skeletonLoadingView();
    } else if (this.searchDisplayRows.length === 0 && this.searchHasMoreLocal) {
      Column({ space: 10 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(24).fontColor([COLOR_PRIMARY]);
        }
        .width(52).height(52).borderRadius(16)
        .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0')
        .justifyContent(FlexAlign.Center);
        Text($r('app.string.ss_search_more_candidates_title'))
          .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
        Text($r('app.string.ss_search_more_candidates_hint'))
          .fontSize(13).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
        Button($r('app.string.ss_search_continue'))
          .height(44).padding({ left: 22, right: 22 }).borderRadius(22)
          .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
          .onClick((): void => { this.loadMoreSearchCandidates(); });
      }
      .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center).padding({ left: 20, right: 20 });
    } else if (this.searchDisplayRows.length === 0 && this.searchPartialFailed) {
      Column({ space: 10 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.exclamationmark_triangle')).fontSize(24).fontColor([COLOR_PRIMARY]);
        }
        .width(52).height(52).borderRadius(16)
        .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0')
        .justifyContent(FlexAlign.Center);
        Text($r('app.string.ss_search_failed_title'))
          .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
        Text($r('app.string.ss_search_failed_hint'))
          .fontSize(13).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
        Button($r('app.string.ss_retry'))
          .height(44).padding({ left: 22, right: 22 }).borderRadius(22)
          .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
          .onClick((): void => { this.handleEnhancedSearch(this.query, true); });
      }
      .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center).padding({ left: 20, right: 20 });
    } else if (this.searchDisplayRows.length === 0) {
      Column({ space: 10 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(24).fontColor([COLOR_PRIMARY]);
        }
        .width(52).height(52).borderRadius(16)
        .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0')
        .justifyContent(FlexAlign.Center);
        Text($r('app.string.fw_no_match'))
          .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
        Text(this.folderId !== ALL_FOLDER_ID ? $r('app.string.fw_folder_only_hint') : $r('app.string.ss_no_match_hint'))
          .fontSize(13).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);
        Row({ space: 10 }) {
          Button($r('app.string.ss_clear_search'))
            .height(44).padding({ left: 20, right: 20 }).borderRadius(22)
            .backgroundColor($r('app.color.surface_alt')).fontColor(COLOR_PRIMARY)
            .onClick((): void => { this.handleEnhancedSearch(''); });
          if (this.folderId !== ALL_FOLDER_ID) {
            Button($r('app.string.fw_search_all_chats'))
              .height(44).padding({ left: 20, right: 20 }).borderRadius(22)
              .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
              .onClick((): void => {
                const keep: string = this.query;
                this.folderId = ALL_FOLDER_ID;
                this.resetAutoPageState();
                this.captureSnapshot();
                this.handleEnhancedSearch(keep);
              });
          }
        }
      }
      .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center).padding({ left: 20, right: 20 });
    } else {
      List({ space: 2 }) {
        ListItem() {
          Text(this.folderId === ALL_FOLDER_ID
            ? $r('app.string.ss_search_scope_all')
            : $r('app.string.ss_search_scope_folder'))
            .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
            .padding({ left: 6, top: 2, bottom: 4 });
        }
        if (this.searchPartialFailed) {
          ListItem() {
            Row({ space: 8 }) {
              Text($r('app.string.ss_search_partial_failed_inline'))
                .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY).layoutWeight(1);
              Button($r('app.string.ss_retry'))
                .height(34).padding({ left: 12, right: 12 }).borderRadius(17)
                .backgroundColor($r('app.color.surface_alt')).fontColor(COLOR_PRIMARY)
                .fontSize(12.5)
                .onClick((): void => { this.handleEnhancedSearch(this.query, true); });
            }
            .width('100%').padding({ left: 10, right: 8, top: 6, bottom: 6 }).borderRadius(12)
            .backgroundColor($r('app.color.surface_alt'));
          }
        }
        ForEach(this.searchDisplayRows, (row: ShareRow): void => {
          ListItem() {
            Row({ space: 12 }) {
              AvatarView({
                avatarPath: row.avatarPath,
                initials: row.initials,
                colorSeed: row.chatId,
                savedMessages: row.isSavedMessages,
                avatarSize: 44
              });
              Column({ space: 2 }) {
                Text(row.title)
                  .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                if (this.chatMetaOf(row.chatId).subtitle !== '') {
                  Text(this.chatMetaOf(row.chatId).subtitle)
                    .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                }
              }
              .layoutWeight(1).alignItems(HorizontalAlign.Start);

              if (this.selectedIds.indexOf(row.chatId) >= 0) {
                SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(22).fontColor([COLOR_PRIMARY]);
              } else {
                SymbolGlyph($r('sys.symbol.circle')).fontSize(22).fontColor([COLOR_ICON_SECONDARY]);
              }
            }
            .width('100%').constraintSize({ minHeight: 56 })
            .padding({ left: 6, right: 6, top: 5, bottom: 5 })
            .borderRadius(12)
            .accessibilityText(str(
              this.selectedIds.indexOf(row.chatId) >= 0 ? 'ss_row_selected_a11y' : 'ss_row_unselected_a11y',
              row.title
            ))
            .onClick((): void => { this.toggle(row.chatId); });
          }
        }, (row: ShareRow): string => `ss_sr_${row.chatId}_${this.capsVersion}`);
        if (this.searchHasMoreLocal) {
          ListItem() {
            Row() {
              Button($r('app.string.ss_search_continue'))
                .height(44).padding({ left: 20, right: 20 }).borderRadius(22)
                .backgroundColor($r('app.color.surface_alt')).fontColor(COLOR_PRIMARY)
                .onClick((): void => { this.loadMoreSearchCandidates(); });
            }
            .width('100%').justifyContent(FlexAlign.Center).padding({ top: 8, bottom: 8 });
          }
        }
      }
      .layoutWeight(1).width('100%').cachedCount(6);
    }
  }

  @Builder
  sendBar() {
    Column({ space: 6 }) {
      if (this.currentPrimaryAction().hintKey !== '') {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(14).fontColor([COLOR_TEXT_SECONDARY]);
          Text(this.currentPrimaryAction().hintCount > 0
            ? str(this.currentPrimaryAction().hintKey, this.currentPrimaryAction().hintCount)
            : str(this.currentPrimaryAction().hintKey))
            .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
        }
        .width('100%').padding({ left: 2, right: 2, top: 2 });
      }

      Row({ space: 10 }) {
        if (this.selectedIds.length === 0) {
          Text($r('app.string.ss_can_pick_multiple'))
            .fontSize(14).fontColor(COLOR_TEXT_SECONDARY)
            .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 4 });
        } else {
          Row({ space: 8 }) {
            Stack() {
              if (this.selectedIds.length > 1 && this.screenW >= 340) {
                Row() {
                  AvatarView({
                    avatarPath: this.chatMetaOf(this.selectedIds[1]).avatarPath,
                    initials: this.chatMetaOf(this.selectedIds[1]).initials,
                    colorSeed: this.selectedIds[1],
                    savedMessages: this.chatMetaOf(this.selectedIds[1]).isSavedMessages,
                    avatarSize: 28
                  });
                }
                .margin({ left: 16 });
              }
              AvatarView({
                avatarPath: this.chatMetaOf(this.selectedIds[0]).avatarPath,
                initials: this.chatMetaOf(this.selectedIds[0]).initials,
                colorSeed: this.selectedIds[0],
                savedMessages: this.chatMetaOf(this.selectedIds[0]).isSavedMessages,
                avatarSize: 28
              });
            }
            .width(this.selectedIds.length > 1 && this.screenW >= 340 ? 46 : 30).height(30);

            Text(this.selectedIds.length === 1
              ? this.chatMetaOf(this.selectedIds[0]).title
              : str('ss_selected_n_chats', this.selectedIds.length))
              .fontSize(14.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
              .contentTransition(this.numericTransition())
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1);

            SymbolGlyph($r('sys.symbol.chevron_up')).fontSize(12).fontColor([COLOR_TEXT_SECONDARY]);
          }
          .layoutWeight(1).constraintSize({ minHeight: 44 })
          .padding({ left: 2, right: 4 })
          .onClick((): void => {
            this.prefetchMetaForIds(this.selectedIds);
            this.subView = 'selected';
          });
        }

        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: 6 }) {
            Text(str(this.currentPrimaryAction().labelKey))
              .fontSize(15).fontWeight(FontWeight.Medium)
              .fontColor(this.currentPrimaryAction().enabled ? COLOR_ON_PRIMARY : COLOR_TEXT_SECONDARY)
              .maxLines(1);
            if (this.currentPrimaryAction().arrow === 'right') {
              SymbolGlyph($r('sys.symbol.arrow_right'))
                .fontSize(14)
                .fontColor([this.currentPrimaryAction().enabled ? COLOR_ON_PRIMARY : COLOR_TEXT_SECONDARY]);
            } else if (this.currentPrimaryAction().arrow === 'up') {
              SymbolGlyph($r('sys.symbol.arrow_up')).fontSize(14).fontColor([COLOR_ON_PRIMARY]);
            } else if (this.currentPrimaryAction().arrow === 'chevron') {
              SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([COLOR_ON_PRIMARY]);
            }
          }
          .padding({ left: 16, right: 16 });
        }
        .height(46).constraintSize({ minWidth: 104 }).borderRadius(23)
        .backgroundColor(this.currentPrimaryAction().enabled ? COLOR_PRIMARY : $r('app.color.surface_alt'))
        .enabled(this.currentPrimaryAction().enabled && !this.sending)
        .onClick((): void => { this.confirm(); });
      }
      .width('100%').alignItems(VerticalAlign.Center);
    }
    .width('100%').padding({ top: 6 });
  }

  build() {
    Column() {
      Column().width('100%').layoutWeight(1).onClick((): void => { this.onCancel(); });

      Column({ space: 8 }) {
        // 顶部可下拉抓手（PanGesture 跟手下拉关闭 + 弹簧回弹）
        Row() {
          Row().width(40).height(4).borderRadius(2).backgroundColor('#C8CDD3');
        }
        .width('100%').height(18).justifyContent(FlexAlign.Center)
        .gesture(
          PanGesture({ direction: PanDirection.Vertical })
            .onActionUpdate((event: GestureEvent): void => {
              if (event.offsetY > 0) {
                this.dragOffsetY = Math.min(260, event.offsetY * 0.85);
              }
            })
            .onActionEnd((): void => {
              if (this.dragOffsetY >= DRAG_DISMISS_THRESHOLD_VP) {
                this.dragOffsetY = 0;
                this.handleLayeredBack();
              } else {
                const dur: number = powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 260);
                if (dur > 0) {
                  this.getUIContext().animateTo(
                    { curve: curves.interpolatingSpring(0, 1, 260, 28) },
                    (): void => { this.dragOffsetY = 0; }
                  );
                } else {
                  this.dragOffsetY = 0;
                }
              }
            })
        );

        if (this.subView === 'preview') {
          ShareContentPreviewSubView({
            summary: this.summary,
            orderedItems: this.orderedItems,
            selectedCount: this.selectedIds.length,
            isRetryMode: this.taskPayload !== null,
            appDark: this.appDark,
            onBack: (): void => { this.subView = 'main'; }
          })
            .layoutWeight(1).width('100%').transition(this.subViewTransition());
        } else if (this.subView === 'selected') {
          ShareSelectedChatsSubView({
            rows: this.selectedDisplayRows(),
            primaryAction: this.currentPrimaryAction(),
            hasNewlyAddedInRetry: this.hasNewlyAddedInRetry(),
            appDark: this.appDark,
            onBack: (): void => { this.subView = 'main'; },
            onRemove: (chatId: number): void => {
              this.toggle(chatId);
              if (this.selectedIds.length === 0) { this.subView = 'main'; }
            },
            onConfirmAction: (): void => { this.confirm(); }
          })
            .layoutWeight(1).width('100%').transition(this.subViewTransition());
        } else if (this.subView === 'capacity') {
          ShareCapacityConfirmSubView({
            chatTitle: this.chatMetaOf(this.capacityChatId).title,
            isMixed: this.summary.isMixed,
            onlyAudioImmediate: this.summary.fileCount === 0 && this.summary.audioCount > 0,
            plan: this.capacityPlan,
            appDark: this.appDark,
            onBack: (): void => { this.subView = 'main'; },
            onConfirmTrimmed: (dropCaption: boolean): void => { this.confirmCapacityTrimmed(dropCaption); }
          })
            .layoutWeight(1).width('100%').transition(this.subViewTransition());
        } else if (this.subView === 'progress') {
          ShareProgressSubView({
            sending: this.sending,
            itemSummaryText: this.summaryHeadline(),
            rows: this.progressRows,
            retryableCount: this.pendingRetryTargets().length,
            activeChatTitle: this.activeSendingTitle,
            appDark: this.appDark,
            onClose: (): void => { this.onCancel(); },
            onRetryFailed: (): void => { this.fanout(); },
            onAdjustSelection: (): void => { this.subView = 'main'; },
            onOpenChatToCheck: (chatId: number): void => { this.onOpenChatToCheck(chatId); }
          })
            .layoutWeight(1).width('100%').transition(this.subViewTransition());
        } else {
          // ====== 主选择界面 ======
          this.headerArea();

          if (this.folders.length > 0) {
            TargetFolderTabs({
              folders: this.folders,
              folderId: this.folderId,
              onSelect: (id: number): void => {
                if (this.sending || id === this.folderId) { return; }
                this.folderId = id;
                this.resetAutoPageState();
                this.captureSnapshot();
                this.loadChats();
                if (this.query.trim() !== '') {
                  this.handleEnhancedSearch(this.query);
                }
              }
            });
          }

          if (this.isRecoveryBanner && this.query.trim() === '') {
            Row({ space: 10 }) {
              SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(17).fontColor([COLOR_PRIMARY]);
              Column({ space: 2 }) {
                Text($r('app.string.ss_quick_share_incomplete_title'))
                  .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
                Text($r('app.string.ss_quick_share_incomplete_body'))
                  .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
              }
              .layoutWeight(1).alignItems(HorizontalAlign.Start);
            }
            .width('100%').padding(12).borderRadius(14)
            .backgroundColor(this.appDark ? '#172722' : '#ECF6F2');
          }

          if (this.query.trim() !== '') {
            this.searchListArea();
          } else {
            if (this.folderId === ALL_FOLDER_ID && this.hasRecentRows && this.keyboardH <= 0) {
              List({ space: 10 }) {
                LazyForEach(this.recentModel.data, (item: TargetRowState): void => {
                  ListItem() {
                    TargetRecentCell({
                      target: item,
                      avatarSize: RECENT_AVATAR,
                      cellWidth: RECENT_CELL_WIDTH,
                      onToggle: (id: number): void => { this.toggle(id); }
                    });
                  }
                }, (item: TargetRowState): string => `share_recent_${item.id}`);
              }
              .listDirection(Axis.Horizontal)
              .height(RECENT_ROW_HEIGHT).width('100%')
              .scrollBar(BarState.Off);
            }

            if (!this.hasDisplayRows && (this.loadState === 'loading' || this.loadingMore || this.searching ||
              this.checkingVisible || this.checkingTargets)) {
              this.skeletonLoadingView();
            } else if (this.loadState === 'error' || this.targetCheckFailed) {
              Column({ space: 10 }) {
                Row() {
                  SymbolGlyph($r('sys.symbol.exclamationmark_triangle')).fontSize(24).fontColor([COLOR_PRIMARY]);
                }
                .width(52).height(52).borderRadius(16)
                .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0')
                .justifyContent(FlexAlign.Center);
                Text($r('app.string.fw_load_failed'))
                  .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
                Text($r('app.string.ss_load_failed_keep_selected_hint'))
                  .fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
                Button($r('app.string.ss_reload'))
                  .height(44).padding({ left: 22, right: 22 }).borderRadius(22)
                  .backgroundColor($r('app.color.surface_alt')).fontColor(COLOR_PRIMARY)
                  .onClick((): void => {
                    this.resetAutoPageState();
                    this.loadChats();
                  });
              }
              .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
            } else if (!this.hasDisplayRows) {
              Column({ space: 10 }) {
                Row() {
                  SymbolGlyph($r('sys.symbol.nosign')).fontSize(24).fontColor([COLOR_PRIMARY]);
                }
                .width(52).height(52).borderRadius(16)
                .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0')
                .justifyContent(FlexAlign.Center);
                Text($r('app.string.ss_no_available_chats_title'))
                  .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
                Text($r('app.string.ss_no_available_chats_body'))
                  .fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
                Button($r('app.string.close'))
                  .height(44).padding({ left: 22, right: 22 }).borderRadius(22)
                  .backgroundColor($r('app.color.surface_alt')).fontColor(COLOR_PRIMARY)
                  .onClick((): void => { this.onCancel(); });
              }
              .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
            } else {
              TargetGrid({
                model: this.gridModel,
                horizontalInsetVp: 28,
                onToggle: (id: number): void => { this.toggle(id); },
                onMore: (): void => { this.loadMoreTargets(); }
              }).layoutWeight(1).width('100%');
            }
          }

          this.sendBar();
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: 520 })
      .height(this.sheetHeightPercent())
      .padding({ left: 14, right: 14, top: 6, bottom: this.bottomPaddingVp() })
      .backgroundColor($r('app.color.surface'))
      .borderRadius({ topLeft: 28, topRight: 28, bottomLeft: 0, bottomRight: 0 })
      .shadow({ radius: 14, color: '#26000000', offsetX: 0, offsetY: -2 })
      .translate({ y: this.dragOffsetY });
    }
    .width('100%').height('100%')
    .opacity(this.sessionGuardOpacity())
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('#00000066')
    .onAppear((): void => { this.initEnhancedShareSheet(); })
    .transition(
      TransitionEffect.translate({ y: 24 })
        .combine(TransitionEffect.OPACITY)
        .animation({
          duration: powerAnimationDuration(KEY_POWER_EFFECT_REPLY, 220), curve: Curve.EaseOut
        })
    );
  }
}
