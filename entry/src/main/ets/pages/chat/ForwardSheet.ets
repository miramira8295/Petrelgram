import { curves } from '@kit.ArkUI';
import { showToast } from '../../util/toast';
import { acquireBannerQuietReason } from '../../services/InAppBannerContext';
import { copyPlainText } from '../../util/clipboard';
import { TargetSendFilter } from '../../services/TargetSendFilter';
import { TargetFolderTabs } from '../common/TargetFolderTabs';
import { sendWithChatPermissions, requireForwardPermissions, readForwardPermissionKeys } from '../../store/SendPermissionApi';
import { TargetGrid, TargetGridModel } from '../common/TargetGrid';
import {
  ForwardBatchDispatchResult, ForwardSendTask, ForwardTargetSendOptions, ForwardTargetSendOutcome
} from '../../util/forwardSendTask';
import { ShareRow } from '../../util/shareSearch';
import {
  DetailedShareSearchResult, pickerChatRows, localShareRows, searchShareRows,
  searchShareRowsDetailed, ensureSavedTarget, selfTargetId
} from '../../services/ShareChatSearch';
import { FolderInfo } from '../../store/FolderStore';
import { ALL_FOLDER_ID, forwardListKey } from '../../util/forwardFolders';
import { ChatEntry } from '../../store/ChatEntry';
import { AvatarView } from '../chatlist/AvatarView';
import { getChatStore, getFolderStore, getTdClient } from '../../tdkit/Globals';
import { TD_SESSION_EPOCH, TD_ACCOUNT_SWITCHING } from '../../tdkit/AccountRegistry';
import { TdClient } from '../../tdkit/TdClient';
import { TdObject, TdRequest } from '../../tdkit/TdTypes';
import {
  COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_ICON_SECONDARY, COLOR_TEXT_SECONDARY, COLOR_ON_PRIMARY,
  KEY_APP_DARK
} from '../../util/theme';
import { isKeyboardAvoidNoneActive } from '../../util/keyboardAvoidRuntime';
import {
  KEY_POWER_EFFECT_REPLY, KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration
} from '../../store/AppSettings';
import { plural, str } from '../../util/strings';
import { LANGUAGE_EPOCH } from '../../util/appLanguage';
import { selectionCount, toggleTarget } from '../../util/targetSelection';
import { FanoutResult, fanoutShare } from '../../util/shareFanout';
import {
  ForwardCostSummary, ForwardPreflightIssue, ForwardPriceQuote, ForwardSendOptionsState, ForwardTarget,
  ForwardTargetProgress, ForwardTopicKind, buildForwardPriceQuote, computeForwardCostSummary,
  countRetryableComments, countRetryableMessages, createInitialTargetProgress, evaluateForwardPreflight,
  forwardTargetDisplayPath, forwardTargetKey, hasAllTargetsSucceeded, hasAnyPendingReceipt,
  isPriceQuoteStillValid, isScheduleExpired, resolveScheduleUnixSec
} from '../../util/forwardTargetModel';
import {
  ForwardSourceItemInfo, ForwardSourceVerifyResult, allItemsCanBeCopied,
  allItemsCanBeCopiedToSecret, verifyForwardSources
} from '../../services/ForwardSourceVerifier';
import {
  ForwardChatCapabilities, ForwardContactCandidate, ForwardDirectMessagesTopicsPage,
  ForwardForumTopicsPage, ForwardTopicOption, clearDirectMessagesTopicCaches,
  collectTargetPreflightSnapshots, fetchForwardMessageLink, inspectForwardChat,
  loadDirectMessagesTopicOptionsPage, loadForumTopicOptionsPage, searchUnchattedContacts,
  verifyAndResolveContactTarget
} from '../../services/ForwardTargetInspector';
import { forwardCaptionRemovable } from '../../util/forwardMessagesRequest';
import {
  ForwardCostConfirmSubView, ForwardPreviewSubView, ForwardResultSubView,
  ForwardSelectedTargetsSubView, ForwardSendOptionsSubView, ForwardSourceReviewSubView,
  ForwardTopicPickerSubView, formatScheduleLabel
} from './ForwardSubViews';

const FORWARD_SHEET_TOP_GAP: number = 8;
const PICKER_WINDOW_SIZE: number = 48;
const AUTO_PAGE_MIN_ALLOWED_ALL: number = 36;
const AUTO_PAGE_MIN_ALLOWED_FOLDER: number = PICKER_WINDOW_SIZE;
const AUTO_PAGE_SCROLL_STEP: number = 24;
const MAX_AUTO_PAGES: number = 24;
const MAX_EMPTY_LOAD_RETRIES: number = 3;
const FILTER_NOTIFY_COALESCE_MS: number = 60;
const SEARCH_LOCAL_PAGE_STEP: number = 60;
const DRAG_DISMISS_THRESHOLD_VP: number = 96;

type ForwardSubViewMode =
  'main' | 'source_review' | 'preview' | 'topics' | 'selected' |
  'send_options' | 'cost_confirm' | 'sending' | 'results';

interface ForwardSubmissionSnapshot {
  accountEpoch: number;
  sourceChatId: number;
  messageIds: number[];
  targets: ForwardTarget[];
  sendOptions: ForwardSendOptionsState;
  commentText: string;
  sendCopy: boolean;
  removeCaption: boolean;
  canRemoveCaption: boolean;
  albumMap: Record<number, string>;
}

interface EarlyReceiptEvent {
  succeeded: boolean;
  errorMsg: string;
}

@Component
export struct ForwardSheet {
  @StorageProp(LANGUAGE_EPOCH) langEpoch: number = 0;
  @StorageProp(KEY_APP_DARK) appDark: boolean = false;
  @StorageProp('screenWidthVp') screenW: number = 360;
  @StorageProp(TD_SESSION_EPOCH) sessionEpoch: number = 0;
  @StorageProp(TD_ACCOUNT_SWITCHING) accountSwitching: boolean = false;

  // 单向入 + 回调出（兼容 V2 父组件）。
  @Prop show: boolean;
  onShowChange: (show: boolean) => void = (): void => {};

  messageIds: number[] = [];
  sourceChatId: number = 0;
  threadRootId: number = 0;
  sourceForumTopicId: number = 0;
  sourceDirectMessagesTopicId: number = 0;
  sourceChatTitle: string = '';
  @Prop canRemoveCaption: boolean = false;
  @Prop defaultRemoveCaption: boolean = false;
  @Prop topInset: number = 0;

  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  @StorageProp('keyboardHeightVp') keyboardH: number = 0;

  effectDuration: (key: string, ms: number) => number =
    (_key: string, ms: number): number => ms;
  onSent: () => void = (): void => {};
  onInspectTargetChat: (chatId: number, topicKind: string, topicId: number) => void =
    (_c: number, _k: string, _t: number): void => {};
  onRegisterBackHandler: (handler: (() => boolean) | null) => void =
    (_h: (() => boolean) | null): void => {};

  // 静态快照池（打开面板/切文件夹时拍一次，不实时跟随消息重排）与当前窗口切片。
  private snapshotPool: ChatEntry[] = [];
  private snapshotIds: Set<number> = new Set<number>();
  private visibleWindow: number = PICKER_WINDOW_SIZE;
  private chats: ChatEntry[] = [];
  @State folderId: number = ALL_FOLDER_ID;
  @State folders: FolderInfo[] = [];
  private unsubFolders: (() => void) | null = null;
  @State query: string = '';
  @State loadState: string = 'ready'; // loading | ready | error
  private sendingChatId: number = 0;
  @State selectedIds: number[] = [];
  @State sending: boolean = false;
  @State sendCopy: boolean = false;
  @State removeCaption: boolean = false;

  private seq: number = 0;
  private sendSeq: number = 0;
  private searchSeq: number = 0;
  private searchTimer: number = -1;
  private results: ShareRow[] = [];
  @State private searching: boolean = false;
  @State private optionsLocked: boolean = false;
  private sendTask: ForwardSendTask | null = null;
  private gridModel: TargetGridModel = new TargetGridModel();
  private cachedRawRows: ShareRow[] = [];
  @State private hasDisplayRows: boolean = false;

  private allowedTargetSet: Set<number> = new Set<number>();
  @State private checkingTargets: boolean = true;
  @State private checkingVisible: boolean = true;
  @State private targetCheckFailed: boolean = false;
  @State private partialTargetCheckFailed: boolean = false;
  private targetFilter: TargetSendFilter | null = null;
  private targetFilterReady: boolean = false;
  private autoPageTimer: number = -1;
  private autoPageSeq: number = -1;
  private autoPagesUsed: number = 0;
  private emptyMoreCount: number = 0;
  private autoPageExhausted: boolean = false;
  private minAllowedTargets: number = AUTO_PAGE_MIN_ALLOWED_ALL;
  @State private loadingMore: boolean = false;

  // ====== 完整 UED 交互状态（全部在 build / 增强路径下生效，不破坏既有单测） ======
  @State private subView: ForwardSubViewMode = 'main';
  @State private searchExpanded: boolean = false;
  @State private searchDisplayRows: ShareRow[] = [];
  @State private searchHasMoreLocal: boolean = false;
  @State private searchPartialFailed: boolean = false;
  private searchLocalLimit: number = SEARCH_LOCAL_PAGE_STEP;
  @State private unchattedContacts: ForwardContactCandidate[] = [];
  @State private pendingContactCandidate: ForwardContactCandidate | null = null;
  @State private contactVerifying: boolean = false;
  @State private contactVerifyError: string = '';

  @State private activeMessageIds: number[] = [];
  @State private sourceItems: ForwardSourceItemInfo[] = [];
  @State private sourceVerifyState: string = 'idle'; // idle | loading | ready | partial | blocked | error | copy_restricted
  @State private sourceReviewMode: string = ''; // '' | 'partial' | 'blocked' | 'error' | 'copy_restricted'
  @State private sourceForwardableIds: number[] = [];
  @State private resolvedCanRemoveCaption: boolean = false;
  @State private copyLinkBusy: boolean = false;
  private sourceVerifySeq: number = 0;
  private pendingCopyIntent: boolean = false;

  @State private selectedTargets: ForwardTarget[] = [];
  @State private preflightIssues: ForwardPreflightIssue[] = [];
  @State private pendingSecretTarget: ForwardTarget | null = null;
  @State private preflightBusy: boolean = false;
  @State private capsVersion: number = 0;
  @State private inspectingChat: boolean = false;
  @State private sheetHostWidthVp: number = 0;

  @State private topicPickerChatId: number = 0;
  @State private topicPickerTitle: string = '';
  @State private topicPickerIsDm: boolean = false;
  @State private topicPickerLoading: boolean = false;
  @State private topicPickerLoadingMore: boolean = false;
  @State private topicPickerHasMore: boolean = false;
  @State private topicPickerError: string = '';
  @State private topicPickerOptions: ForwardTopicOption[] = [];
  private topicPickerQuery: string = '';
  private topicForumOffsetDate: number = 0;
  private topicForumOffsetMsgId: number = 0;
  private topicForumOffsetTopicId: number = 0;
  private topicLoadSeq: number = 0;
  private replacingTargetKey: string = '';

  @State private commentText: string = '';
  @State private sendOptions: ForwardSendOptionsState = {
    silent: false,
    schedulePreset: 'now',
    scheduleUnixSec: 0
  };
  @State private costSummary: ForwardCostSummary = {
    paidLines: [], freeTargetCount: 0, totalStars: 0, hasPaidTargets: false
  };
  @State private priceChangedOld: number = 0;
  @State private priceChangedNew: number = 0;
  private authorizedUnitPrices: Map<string, number> = new Map<string, number>();
  private authorizedPriceQuote: ForwardPriceQuote | null = null;
  private pendingCostQuote: ForwardPriceQuote | null = null;
  private pendingSubmitSnapshot: ForwardSubmissionSnapshot | null = null;
  private pendingRetryCommentsOnly: boolean = false;
  private pendingRetryMode: boolean = false;

  @State private progressList: ForwardTargetProgress[] = [];
  @State private currentTargetIndex: number = 0;
  @State private showStopConfirm: boolean = false;
  @State private dragOffsetY: number = 0;

  private entryClient: TdClient | null = null;
  private entryEpoch: number = -1;
  private chatCapsCache: Map<number, ForwardChatCapabilities> = new Map<number, ForwardChatCapabilities>();
  private chatCapsPending: Set<number> = new Set<number>();
  private sendUpdateUnsubs: (() => void)[] = [];
  private earlyReceipts: Map<string, EarlyReceiptEvent> = new Map<string, EarlyReceiptEvent>();
  private gridScroller: Scroller | null = null;
  private stopRequested: boolean = false;
  private sheetClosed: boolean = false;
  private submitSeq: number = 0;
  private contactVerifySeq: number = 0;
  private enhancedInitialized: boolean = false;
  private countFlipTransition: ContentTransition | null = null;

  private setAllowedTargetIds(ids: number[]): void {
    this.allowedTargetSet = new Set<number>(ids);
  }

  private isTargetAllowed(chatId: number): boolean {
    return this.allowedTargetSet.has(chatId);
  }

  private syncGridSelection(): void {
    if (this.selectedTargets.length > 0) {
      const counts: Map<number, number> = new Map<number, number>();
      for (let i: number = 0; i < this.selectedTargets.length; i++) {
        const cid: number = this.selectedTargets[i].chatId;
        counts.set(cid, (counts.get(cid) ?? 0) + 1);
      }
      this.gridModel.setSelectionCounts(counts, this.sendingChatId);
      return;
    }
    this.gridModel.setSelection(this.selectedIds, this.sendingChatId);
  }

  private startTargetFilter(): void {
    this.targetFilter?.dispose();
    this.targetFilterReady = false;
    const client = getTdClient();
    const idsForCheck: number[] = this.activeMessageIds.length > 0 ? this.activeMessageIds : this.messageIds;
    const filter: TargetSendFilter = new TargetSendFilter(
      (request: TdRequest): Promise<TdObject> => client.send(request, 15000),
      (): Promise<string[]> => readForwardPermissionKeys(
        (request: TdRequest): Promise<TdObject> => client.send(request, 15000), this.sourceChatId, idsForCheck),
      (): void => {
        if (this.targetFilter !== filter) { return; }
        this.allowedTargetSet = filter.allowedSet();
        this.targetFilterReady = filter.isReady();
        const nextChecking: boolean = filter.checking();
        const nextFailed: boolean = filter.failed();
        const nextPartial: boolean = filter.hasPartialFailures();
        if (this.checkingTargets !== nextChecking) { this.checkingTargets = nextChecking; }
        if (this.targetCheckFailed !== nextFailed) { this.targetCheckFailed = nextFailed; }
        if (this.partialTargetCheckFailed !== nextPartial) { this.partialTargetCheckFailed = nextPartial; }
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
    this.cachedRawRows = this.query.trim() === '' ? pickerChatRows(this.chats) : this.results;
    const ids: number[] = this.cachedRawRows.map((row: ShareRow): number => row.chatId);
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
    const filtered: ShareRow[] = this.filteredChats();
    this.gridModel.setRows(filtered);
    this.searchDisplayRows = filtered;
    const hasRows: boolean = filtered.length > 0;
    if (this.hasDisplayRows !== hasRows) {
      this.hasDisplayRows = hasRows;
    }
  }

  private releaseForwardQuiet: (() => void) | null = null;

  aboutToAppear(): void {
    if (this.releaseForwardQuiet === null) {
      this.releaseForwardQuiet = acquireBannerQuietReason('forward');
    }
    this.activeMessageIds = this.messageIds.slice();
    this.resolvedCanRemoveCaption = this.canRemoveCaption;
    this.removeCaption = this.defaultRemoveCaption && this.canRemoveCaption;
    this.sendCopy = this.removeCaption;
    this.startTargetFilter();
    this.unsubFolders = getFolderStore().subscribe((folders: FolderInfo[]): void => {
      this.folders = folders;
      if (this.folderId !== ALL_FOLDER_ID && !folders.some((folder: FolderInfo): boolean => folder.id === this.folderId)) {
        this.selectFolder(ALL_FOLDER_ID);
      }
    });
    this.captureSnapshot();
    this.loadChats();
  }

  aboutToDisappear(): void {
    if (this.releaseForwardQuiet !== null) {
      this.releaseForwardQuiet();
      this.releaseForwardQuiet = null;
    }
    this.sheetClosed = true;
    this.preflightBusy = false;
    this.submitSeq++;
    this.contactVerifySeq++;
    this.topicLoadSeq++;
    this.sourceVerifySeq++;
    this.onRegisterBackHandler(null);
    this.targetFilter?.dispose();
    this.targetFilter = null;
    this.targetFilterReady = false;
    this.clearAutoPageTimer();
    this.sendSeq++;
    this.searchSeq++;
    this.searching = false;
    if (this.searchTimer !== -1) { clearTimeout(this.searchTimer); this.searchTimer = -1; }
    this.seq++;
    if (this.unsubFolders !== null) {
      this.unsubFolders();
      this.unsubFolders = null;
    }
    for (let i: number = 0; i < this.sendUpdateUnsubs.length; i++) {
      this.sendUpdateUnsubs[i]();
    }
    this.sendUpdateUnsubs = [];
    this.earlyReceipts.clear();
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
      if (this.autoPageSeq === this.seq) {
        return;
      }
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
      if (this.allowedTargetSet.has(this.chats[i].id)) {
        count++;
      }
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
    if (this.query.trim() !== '') {
      return;
    }
    this.autoPagesUsed = 0;
    this.emptyMoreCount = 0;
    this.autoPageExhausted = false;
    this.minAllowedTargets = Math.max(this.minAllowedTargets, this.allowedChatCount() + AUTO_PAGE_SCROLL_STEP);
    this.loadMoreTargetsInternal(false);
  }

  private loadMoreTargetsInternal(fromAutoPage: boolean): void {
    if (this.query.trim() !== '') {
      return;
    }
    if (this.visibleWindow < this.snapshotPool.length) {
      this.visibleWindow += PICKER_WINDOW_SIZE;
      this.applyVisibleSlice();
      return;
    }
    if (this.loadingMore) {
      return;
    }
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
    if (this.sending || id === this.folderId) {
      return;
    }
    this.folderId = id;
    this.searchLocalLimit = SEARCH_LOCAL_PAGE_STEP;
    this.resetAutoPageState();
    this.captureSnapshot();
    this.loadChats();
    if (this.query.trim() !== '') {
      this.onQueryChanged(this.query);
    }
  }

  private bottomInset(): number {
    return this.keyboardH > 0 ? Math.max(this.keyboardH, this.bottomSafe) : this.bottomSafe;
  }

  private loadChats(): void {
    this.clearAutoPageTimer();
    this.loadState = this.chats.length > 0 ? 'ready' : 'loading';
    const seq: number = ++this.seq;
    Promise.all([this.loadListPages(false), ensureSavedTarget().then((): boolean => true).catch((): boolean => false)])
      .then((loaded: boolean[]): void => {
      const success: boolean = loaded[0] || loaded[1];
      if (seq !== this.seq) {
        return;
      }
      const hadFullWindow: boolean = this.chats.length >= this.visibleWindow;
      const appended: boolean = this.appendNewFromStore();
      if (appended && !hadFullWindow) {
        this.applyVisibleSlice();
      } else if (this.chats.length === 0 && this.snapshotPool.length > 0) {
        this.applyVisibleSlice();
      }
      if (!success && this.chats.length === 0) {
        this.loadState = 'error';
      } else {
        this.loadState = 'ready';
        this.scheduleAutoPageCheck();
      }
    });
  }

  private retryChats(): void {
    this.startTargetFilter();
    if (this.loadState === 'loading') {
      return;
    }
    this.resetAutoPageState();
    this.loadState = 'loading';
    const seq: number = ++this.seq;
    this.loadListPages(true).then((): void => {
      if (seq !== this.seq) {
        return;
      }
      this.captureSnapshot();
      this.loadState = this.chats.length > 0 ? 'ready' : 'error';
      if (this.loadState === 'ready') {
        this.scheduleAutoPageCheck();
      }
    });
  }

  private close(): void {
    this.sheetClosed = true;
    this.preflightBusy = false;
    this.inspectingChat = false;
    this.submitSeq++;
    this.contactVerifySeq++;
    this.topicLoadSeq++;
    this.sourceVerifySeq++;
    this.onRegisterBackHandler(null);
    this.clearAutoPageTimer();
    this.sendSeq++;
    this.searchSeq++;
    this.seq++;
    for (let i: number = 0; i < this.sendUpdateUnsubs.length; i++) {
      this.sendUpdateUnsubs[i]();
    }
    this.sendUpdateUnsubs = [];
    this.earlyReceipts.clear();
    this.show = false;
    this.onShowChange(false);
  }

  private filteredChats(): ShareRow[] {
    const rows: ShareRow[] = this.query.trim() === '' ? pickerChatRows(this.chats) : this.results;
    return rows.filter((row: ShareRow): boolean => this.isTargetAllowed(row.chatId));
  }

  private onQueryChanged(query: string): void {
    this.query = query;
    this.searchLocalLimit = SEARCH_LOCAL_PAGE_STEP;
    this.searchPartialFailed = false;
    this.searchHasMoreLocal = false;
    const seq: number = ++this.searchSeq;
    if (this.searchTimer !== -1) { clearTimeout(this.searchTimer); this.searchTimer = -1; }
    if (query.trim() === '') {
      this.searching = false;
      this.results = [];
      this.unchattedContacts = [];
      this.refreshTargets();
      return;
    }
    this.searching = true;
    this.results = localShareRows(query, this.folderId, true);
    this.refreshTargets();
    const folderId: number = this.folderId;
    this.searchTimer = setTimeout((): void => {
      this.searchTimer = -1;
      searchShareRows(query, folderId, true).then((rows: ShareRow[]): void => {
        if (seq === this.searchSeq) {
          this.searching = false;
          this.results = rows;
          this.refreshTargets();
        }
      }).catch((): void => {
        if (seq === this.searchSeq) {
          this.searching = false;
          this.searchPartialFailed = true;
        }
      });
    }, 220);
  }

  private toggleTarget(chatId: number): void {
    if (this.sending || !this.isTargetAllowed(chatId)) {
      return;
    }
    this.selectedIds = toggleTarget(this.selectedIds, chatId);
    this.syncGridSelection();
  }

  private titleOf(chatId: number): string {
    const fromGrid: string | undefined = this.gridModel.stateOf(chatId)?.row.title;
    if (fromGrid !== undefined && fromGrid !== '') { return fromGrid; }
    for (let i: number = 0; i < this.snapshotPool.length; i++) {
      if (this.snapshotPool[i].id === chatId) {
        return this.snapshotPool[i].isSavedMessages ? str('cl_saved_messages') : this.snapshotPool[i].title;
      }
    }
    return getChatStore().entryOf(chatId)?.title ?? '';
  }

  // 兼容既有编译测试（test-viewer-forward.mjs）的直接发送路径；
  // 新 UI 按钮通过 submitForwardFlow() 走完整 Preflight + 多话题 + 附言 + 费用 + 结果页管线。
  private sendToSelected(): void {
    if (this.sending || this.selectedIds.length === 0 || this.messageIds.length === 0 ||
      !this.selectedIds.every((id: number): boolean => this.isTargetAllowed(id))) {
      return;
    }
    const seq: number = ++this.sendSeq;
    const targets: number[] = this.selectedIds.slice();
    if (this.sendTask === null) {
      this.sendTask = new ForwardSendTask({ toChatId: 0, fromChatId: this.sourceChatId,
        messageIds: this.messageIds, threadRootId: this.threadRootId,
        sourceForumTopicId: this.sourceForumTopicId,
        sourceDirectMessagesTopicId: this.sourceDirectMessagesTopicId,
        sendCopy: this.sendCopy,
        removeCaption: this.removeCaption, canRemoveCaption: this.canRemoveCaption });
    }
    const task: ForwardSendTask = this.sendTask;
    this.optionsLocked = true;
    this.sending = true;
    const originClient = getTdClient();
    fanoutShare(targets, (chatId: number): Promise<void> => {
      if (seq !== this.sendSeq || originClient !== getTdClient()) {
        return Promise.reject(new Error('forward closed'));
      }
      this.sendingChatId = chatId;
      this.syncGridSelection();
      return task.send(chatId, (request: TdRequest): Promise<TdObject> => sendWithChatPermissions(
        originClient, request, undefined,
        (): boolean => seq === this.sendSeq && originClient === getTdClient()),
        (): boolean => seq === this.sendSeq && originClient === getTdClient());
    }).then((result: FanoutResult): void => {
      if (seq !== this.sendSeq) {
        return;
      }
      this.selectedIds = result.failedIds;
      this.sending = false;
      this.sendingChatId = 0;
      this.syncGridSelection();
      if (result.failed === 0) {
        this.close();
        this.onSent();
      }
      showToast(task.hasUncertain() ? str('share_result_unknown') : this.resultMessage(result, targets), 1800);
    });
  }

  private resultMessage(result: FanoutResult, targets: number[]): string {
    if (result.failed === 0) {
      return targets.length === 1
        ? str('fw_forwarded_to', this.titleOf(targets[0]))
        : str('fw_sent_to_n', result.ok);
    }
    if (result.ok === 0) {
      return str('fw_failed');
    }
    return str('fw_sent_partial', result.ok, result.failed);
  }

  private toggleHideSource(): void {
    if (this.optionsLocked) { return; }
    this.sendCopy = !this.sendCopy;
    if (!this.sendCopy) {
      this.removeCaption = false;
    }
  }

  private toggleRemoveCaption(): void {
    if (this.optionsLocked) { return; }
    this.removeCaption = !this.removeCaption;
  }

  @Styles
  rowNormalStyle() {
    .backgroundColor(Color.Transparent)
    .borderRadius(17)
    .opacity(1)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  rowPressedStyle() {
    .backgroundColor($r('app.color.press_overlay'))
    .borderRadius(17)
    .opacity(0.85)
    .scale({ x: 0.92, y: 0.92 })
  }

  // ==================== 增强 UED 编排逻辑（在 @Styles 之后，保持旧 VM 单测隔离） ====================

  private onSessionChanged(): void {
    if (!this.enhancedInitialized) { return; }
    if (this.accountSwitching || this.entryEpoch !== this.sessionEpoch ||
      (this.entryClient !== null && this.entryClient !== getTdClient())) {
      this.stopRequested = true;
      clearDirectMessagesTopicCaches();
      this.close();
    }
  }

  private isSessionValid(): boolean {
    if (this.sheetClosed || !this.show) { return false; }
    if (this.accountSwitching) { return false; }
    if (this.entryEpoch >= 0 && this.entryEpoch !== this.sessionEpoch) { return false; }
    if (this.entryClient !== null && this.entryClient !== getTdClient()) { return false; }
    return true;
  }

  private resolvedBottomInset(): number {
    // 仅在宿主窗口处于 KeyboardAvoidMode.NONE（如 ChatPage）时按键盘高度抬升；
    // 宿主窗口已处于 RESIZE 模式（如音乐/下载/资料/搜索）时不重复累加键盘高度。
    // 键盘关闭时紧贴手势条上方（减掉冗余留白），避免底部出现过宽空白。
    if (this.keyboardH > 0 && isKeyboardAvoidNoneActive()) {
      return Math.max(this.keyboardH, this.bottomSafe) + 6;
    }
    return Math.max(12, this.bottomSafe - 10);
  }

  private initEnhancedSheet(): void {
    if (this.enhancedInitialized) { return; }
    this.enhancedInitialized = true;
    this.sheetClosed = false;
    this.entryClient = getTdClient();
    this.entryEpoch = this.sessionEpoch;
    this.pendingCopyIntent = this.sendCopy || (this.defaultRemoveCaption && this.canRemoveCaption);
    this.onRegisterBackHandler((): boolean => this.handleSystemBackPress());
    this.runSourceVerification();
    this.prefetchVisibleChatCapabilities();
  }

  // 分层系统返回消费：确认浮层 → 核对中返回结果 → 搜索栏 → 子视图 → 发送中停止确认 → 主面板关闭。
  private handleSystemBackPress(): boolean {
    if (this.sheetClosed || !this.show) {
      return false;
    }
    if (this.inspectingChat) {
      this.inspectingChat = false;
      return true;
    }
    if (this.pendingSecretTarget !== null) {
      this.pendingSecretTarget = null;
      return true;
    }
    if (this.pendingContactCandidate !== null) {
      this.cancelContactVerifyOverlay();
      return true;
    }
    if (this.showStopConfirm) {
      this.showStopConfirm = false;
      return true;
    }
    if (this.sending) {
      this.showStopConfirm = true;
      return true;
    }
    if (this.subView === 'topics') {
      this.subView = this.replacingTargetKey !== '' ? 'selected' : 'main';
      this.replacingTargetKey = '';
      return true;
    }
    if (this.subView === 'preview' || this.subView === 'selected' ||
      this.subView === 'send_options' || this.subView === 'cost_confirm') {
      this.subView = 'main';
      return true;
    }
    if (this.subView === 'source_review') {
      this.close();
      return true;
    }
    if (this.subView === 'results') {
      this.close();
      return true;
    }
    if (this.searchExpanded) {
      this.searchExpanded = false;
      this.handleEnhancedSearch('', false);
      return true;
    }
    this.close();
    return true;
  }

  private runSourceVerification(): void {
    const client: TdClient = this.entryClient ?? getTdClient();
    const epoch: number = this.entryEpoch;
    const ids: number[] = this.messageIds.slice();
    if (this.sourceChatId === 0 || ids.length === 0) {
      this.sourceVerifyState = 'ready';
      return;
    }
    const verifySeq: number = ++this.sourceVerifySeq;
    this.sourceVerifyState = 'loading';
    verifyForwardSources(
      (req: TdRequest): Promise<TdObject> => client.send(req, 12000),
      this.sourceChatId,
      ids,
      (): boolean => this.isSessionValid() && epoch === this.entryEpoch && verifySeq === this.sourceVerifySeq
    ).then((res: ForwardSourceVerifyResult): void => {
      if (!this.isSessionValid() || verifySeq !== this.sourceVerifySeq) { return; }
      this.sourceItems = res.items;
      this.sourceForwardableIds = res.forwardableIds;
      if (res.status === 'error') {
        this.sourceVerifyState = 'error';
        this.sourceReviewMode = 'error';
        this.subView = 'source_review';
        return;
      }
      if (res.status === 'blocked') {
        this.sourceVerifyState = 'blocked';
        this.sourceReviewMode = 'blocked';
        this.subView = 'source_review';
        return;
      }
      if (res.status === 'partial') {
        this.sourceVerifyState = 'partial';
        this.sourceReviewMode = 'partial';
        this.subView = 'source_review';
        return;
      }
      // 网络失败重查成功后清理旧错误态并自动回到主面板。
      this.applyActiveItems(res.items);
      if (this.sourceVerifyState !== 'copy_restricted') {
        this.sourceReviewMode = '';
        if (this.subView === 'source_review') {
          this.subView = 'main';
        }
      }
    });
  }

  private applyActiveItems(items: ForwardSourceItemInfo[], allowAttributedFallback: boolean = false): void {
    this.sourceItems = items;
    this.activeMessageIds = items.map((it: ForwardSourceItemInfo): number => it.messageId);
    let anyCaption: boolean = false;
    for (let i: number = 0; i < items.length; i++) {
      if (forwardCaptionRemovable(items[i].contentType, items[i].text)) {
        anyCaption = true;
        break;
      }
    }
    this.resolvedCanRemoveCaption = anyCaption || (items.length === 0 && this.canRemoveCaption);
    if (!this.resolvedCanRemoveCaption) {
      this.removeCaption = false;
    }
    const wantsCopy: boolean = this.sendCopy || this.pendingCopyIntent;
    if (wantsCopy && items.length > 0 && !allItemsCanBeCopied(items, this.activeMessageIds)) {
      if (!allowAttributedFallback) {
        // 绝不静默复位“仅图片/隐藏来源”变成带署名与配文的普通转发：暂停并请用户明确确认。
        this.sourceVerifyState = 'copy_restricted';
        this.sourceReviewMode = 'copy_restricted';
        this.subView = 'source_review';
        return;
      }
      this.pendingCopyIntent = false;
      this.sendCopy = false;
      this.removeCaption = false;
    }
    this.sourceVerifyState = 'ready';
    this.sourceReviewMode = '';
  }

  private excludeSourceItem(messageId: number): void {
    if (this.optionsLocked || this.activeMessageIds.length <= 1) { return; }
    const next: ForwardSourceItemInfo[] = this.sourceItems.filter(
      (it: ForwardSourceItemInfo): boolean => it.messageId !== messageId
    );
    if (next.length === 0) { return; }
    this.applyActiveItems(next);
    this.startTargetFilter();
  }

  private prefetchVisibleChatCapabilities(): void {
    const client: TdClient = this.entryClient ?? getTdClient();
    const port = (req: TdRequest): Promise<TdObject> => client.send(req, 8000);
    const selfId: number = selfTargetId();
    const candidates: ShareRow[] = this.searchDisplayRows.slice(0, 24);
    for (let i: number = 0; i < candidates.length; i++) {
      const cid: number = candidates[i].chatId;
      if (cid === 0 || this.chatCapsCache.has(cid) || this.chatCapsPending.has(cid)) { continue; }
      this.chatCapsPending.add(cid);
      inspectForwardChat(port, cid, selfId).then((caps: ForwardChatCapabilities): void => {
        this.chatCapsPending.delete(cid);
        if (!this.isSessionValid()) { return; }
        this.chatCapsCache.set(cid, caps);
        this.capsVersion++;
        if (caps.isForum) {
          this.gridModel.setBadgeKind(cid, 'forum');
        } else if (caps.isDirectMessagesGroup && caps.canManageDirectMessages) {
          this.gridModel.setBadgeKind(cid, 'dm');
        }
      }).catch((): void => {
        this.chatCapsPending.delete(cid);
      });
    }
  }

  private async ensureChatCaps(chatId: number): Promise<ForwardChatCapabilities | null> {
    const cached: ForwardChatCapabilities | undefined = this.chatCapsCache.get(chatId);
    if (cached !== undefined && !cached.capabilitiesUnknown) { return cached; }
    const client: TdClient = this.entryClient ?? getTdClient();
    try {
      const caps: ForwardChatCapabilities = await inspectForwardChat(
        (req: TdRequest): Promise<TdObject> => client.send(req, 10000),
        chatId,
        selfTargetId()
      );
      if (this.isSessionValid()) {
        if (!caps.capabilitiesUnknown) {
          this.chatCapsCache.set(chatId, caps);
        }
        this.capsVersion++;
        if (caps.isForum) { this.gridModel.setBadgeKind(chatId, 'forum'); }
        else if (caps.isDirectMessagesGroup && caps.canManageDirectMessages) { this.gridModel.setBadgeKind(chatId, 'dm'); }
      }
      return caps;
    } catch (_e) {
      return null;
    }
  }

  private buildForwardTargetFromRow(
    row: ShareRow,
    caps: ForwardChatCapabilities | null,
    topicKind: ForwardTopicKind = 'none',
    topicId: number = 0,
    topicTitle: string = ''
  ): ForwardTarget {
    const epoch: number = this.entryEpoch >= 0 ? this.entryEpoch : this.sessionEpoch;
    return {
      key: forwardTargetKey(epoch, row.chatId, topicKind, topicId),
      accountEpoch: epoch,
      chatId: row.chatId,
      title: row.isSavedMessages ? str('cl_saved_messages') : (row.title !== '' ? row.title : (caps?.title ?? '')),
      avatarPath: row.avatarPath !== '' ? row.avatarPath : (caps?.avatarPath ?? ''),
      initials: row.initials !== '' ? row.initials : (caps?.initials ?? ''),
      isSavedMessages: row.isSavedMessages,
      isSecret: caps?.isSecret ?? false,
      isArchived: caps?.isArchived ?? false,
      isForum: caps?.isForum ?? false,
      isDirectMessagesGroup: caps?.isDirectMessagesGroup ?? false,
      topicKind,
      topicId,
      topicTitle,
      username: caps?.username ?? '',
      memberCount: caps?.memberCount ?? 0,
      slowModeDelay: caps?.slowModeDelay ?? 0,
      slowModeDelayExpiresIn: caps?.slowModeDelayExpiresIn ?? 0,
      paidMessageStarCount: caps?.paidMessageStarCount ?? 0,
      secretCopyConfirmed: false
    };
  }

  private syncSelectedIdsFromTargets(): void {
    const ids: number[] = [];
    for (let i: number = 0; i < this.selectedTargets.length; i++) {
      const cid: number = this.selectedTargets[i].chatId;
      if (ids.indexOf(cid) < 0) { ids.push(cid); }
    }
    this.selectedIds = ids;
    this.syncGridSelection();
  }

  private findShareRow(chatId: number): ShareRow {
    const fromGrid = this.gridModel.stateOf(chatId)?.row;
    if (fromGrid !== undefined) { return fromGrid; }
    for (let i: number = 0; i < this.searchDisplayRows.length; i++) {
      if (this.searchDisplayRows[i].chatId === chatId) { return this.searchDisplayRows[i]; }
    }
    const entry = getChatStore().entryOf(chatId);
    if (entry !== undefined) {
      return {
        chatId: entry.id,
        title: entry.isSavedMessages ? str('cl_saved_messages') : entry.title,
        subtitle: entry.lastMessageText,
        avatarPath: entry.avatarPath,
        initials: entry.initials,
        isSavedMessages: entry.isSavedMessages
      };
    }
    return {
      chatId,
      title: this.titleOf(chatId),
      subtitle: '',
      avatarPath: '',
      initials: '?',
      isSavedMessages: chatId === selfTargetId()
    };
  }

  private async handleGridTargetTap(chatId: number): Promise<void> {
    if (this.sending || this.preflightBusy || !this.isTargetAllowed(chatId)) { return; }
    const tapEpoch: number = this.entryEpoch;
    const row: ShareRow = this.findShareRow(chatId);
    const caps: ForwardChatCapabilities | null = await this.ensureChatCaps(chatId);
    if (!this.isSessionValid() || this.sending || this.preflightBusy || tapEpoch !== this.entryEpoch) { return; }

    // 论坛或本人具备管理权限的频道私信：进入话题/来信者选择器（非管理员直接作为普通目标处理）
    if (caps !== null && (caps.isForum || (caps.isDirectMessagesGroup && caps.canManageDirectMessages))) {
      this.openTopicPicker(chatId, row.title, caps.isDirectMessagesGroup, '');
      return;
    }

    // 首次查询超级群能力失败时绝不静默降级为普通会话，提示重试。
    if (caps !== null && caps.capabilitiesUnknown) {
      showToast(str('fw_target_caps_unknown_retry'), 2000);
      return;
    }

    // 普通目标：已选则取消，未选则加入（密聊需核验 can_be_copied_to_secret_chat 并解释副本例外）
    const existingIdx: number = this.selectedTargets.findIndex((t: ForwardTarget): boolean =>
      t.chatId === chatId && t.topicKind === 'none');
    if (existingIdx >= 0) {
      const next: ForwardTarget[] = this.selectedTargets.slice();
      next.splice(existingIdx, 1);
      this.selectedTargets = next;
      this.authorizedPriceQuote = null;
      this.syncSelectedIdsFromTargets();
      return;
    }

    const candidate: ForwardTarget = this.buildForwardTargetFromRow(row, caps);
    if (candidate.isSecret) {
      if (this.sourceItems.length > 0 && !allItemsCanBeCopiedToSecret(this.sourceItems, this.activeMessageIds)) {
        showToast(str('fw_secret_copy_forbidden'), 2200);
        return;
      }
      if (!this.sendCopy) {
        this.pendingSecretTarget = candidate;
        return;
      }
      candidate.secretCopyConfirmed = true;
    }
    this.selectedTargets = [...this.selectedTargets, candidate];
    this.authorizedPriceQuote = null;
    this.syncSelectedIdsFromTargets();
  }

  private openTopicPicker(chatId: number, title: string, isDm: boolean, replaceKey: string): void {
    this.topicPickerChatId = chatId;
    this.topicPickerTitle = title;
    this.topicPickerIsDm = isDm;
    this.replacingTargetKey = replaceKey;
    this.topicPickerOptions = [];
    this.topicPickerError = '';
    this.topicPickerQuery = '';
    this.topicPickerHasMore = false;
    this.topicPickerLoadingMore = false;
    this.topicForumOffsetDate = 0;
    this.topicForumOffsetMsgId = 0;
    this.topicForumOffsetTopicId = 0;
    this.subView = 'topics';
    this.loadTopicOptions('', false);
  }

  private loadTopicOptions(query: string, appendMore: boolean = false): void {
    const client: TdClient = this.entryClient ?? getTdClient();
    const chatId: number = this.topicPickerChatId;
    const isDm: boolean = this.topicPickerIsDm;
    const loadSeq: number = ++this.topicLoadSeq;
    this.topicPickerQuery = query;
    if (!appendMore) {
      this.topicPickerLoading = true;
      this.topicPickerLoadingMore = false;
      this.topicForumOffsetDate = 0;
      this.topicForumOffsetMsgId = 0;
      this.topicForumOffsetTopicId = 0;
    } else {
      this.topicPickerLoadingMore = true;
    }
    this.topicPickerError = '';
    const epoch: number = this.entryEpoch >= 0 ? this.entryEpoch : this.sessionEpoch;
    if (isDm) {
      loadDirectMessagesTopicOptionsPage(client, epoch, chatId, query, appendMore)
        .then((page: ForwardDirectMessagesTopicsPage): void => {
          if (!this.isSessionValid() || this.topicPickerChatId !== chatId || loadSeq !== this.topicLoadSeq) { return; }
          this.topicPickerLoading = false;
          this.topicPickerLoadingMore = false;
          this.topicPickerOptions = page.topics;
          this.topicPickerHasMore = page.hasMore;
          if (page.failed && page.topics.length === 0) {
            this.topicPickerError = page.errorMessage !== '' ? page.errorMessage : 'load topics failed';
          }
        }).catch((e: Error): void => {
          if (!this.isSessionValid() || this.topicPickerChatId !== chatId || loadSeq !== this.topicLoadSeq) { return; }
          this.topicPickerLoading = false;
          this.topicPickerLoadingMore = false;
          this.topicPickerError = e.message ?? 'load topics failed';
        });
      return;
    }
    loadForumTopicOptionsPage(
      client, chatId, query,
      appendMore ? this.topicForumOffsetDate : 0,
      appendMore ? this.topicForumOffsetMsgId : 0,
      appendMore ? this.topicForumOffsetTopicId : 0
    ).then((page: ForwardForumTopicsPage): void => {
      if (!this.isSessionValid() || this.topicPickerChatId !== chatId || loadSeq !== this.topicLoadSeq) { return; }
      this.topicPickerLoading = false;
      this.topicPickerLoadingMore = false;
      this.topicPickerHasMore = page.hasMore;
      this.topicForumOffsetDate = page.nextOffsetDate;
      this.topicForumOffsetMsgId = page.nextOffsetMessageId;
      this.topicForumOffsetTopicId = page.nextOffsetForumTopicId;
      if (appendMore) {
        const seen: Set<number> = new Set<number>(this.topicPickerOptions.map((o: ForwardTopicOption): number => o.topicId));
        const merged: ForwardTopicOption[] = this.topicPickerOptions.slice();
        for (let i: number = 0; i < page.topics.length; i++) {
          if (!seen.has(page.topics[i].topicId)) { merged.push(page.topics[i]); }
        }
        this.topicPickerOptions = merged;
      } else {
        this.topicPickerOptions = page.topics;
      }
    }).catch((e: Error): void => {
      if (!this.isSessionValid() || this.topicPickerChatId !== chatId || loadSeq !== this.topicLoadSeq) { return; }
      this.topicPickerLoading = false;
      this.topicPickerLoadingMore = false;
      this.topicPickerError = e.message ?? 'load topics failed';
    });
  }

  private selectedTopicIdsForCurrentPicker(): number[] {
    const out: number[] = [];
    for (let i: number = 0; i < this.selectedTargets.length; i++) {
      if (this.selectedTargets[i].chatId === this.topicPickerChatId && this.selectedTargets[i].topicId !== 0) {
        out.push(this.selectedTargets[i].topicId);
      }
    }
    return out;
  }

  private handlePickTopicOption(opt: ForwardTopicOption): void {
    if (opt.isClosed) {
      showToast(str('fw_topic_closed_cannot_send'), 1800);
      return;
    }
    const row: ShareRow = this.findShareRow(this.topicPickerChatId);
    const caps: ForwardChatCapabilities | null = this.chatCapsCache.get(this.topicPickerChatId) ?? null;
    const target: ForwardTarget = this.buildForwardTargetFromRow(row, caps, opt.topicKind, opt.topicId, opt.title);
    let next: ForwardTarget[] = this.selectedTargets.slice();

    if (this.replacingTargetKey !== '') {
      next = next.filter((t: ForwardTarget): boolean => t.key !== this.replacingTargetKey && t.key !== target.key);
      next.push(target);
      this.replacingTargetKey = '';
      this.selectedTargets = next;
      this.syncSelectedIdsFromTargets();
      this.subView = 'selected';
      return;
    }

    const idx: number = next.findIndex((t: ForwardTarget): boolean => t.key === target.key);
    if (idx >= 0) {
      next.splice(idx, 1);
    } else {
      next.push(target);
    }
    this.selectedTargets = next;
    this.syncSelectedIdsFromTargets();
    this.subView = 'main';
  }

  private handleEnhancedSearch(query: string, expandMore: boolean = false): void {
    this.query = query;
    if (!expandMore) {
      this.searchLocalLimit = SEARCH_LOCAL_PAGE_STEP;
      // 换词或换文件夹时立即清空上一轮未聊过联系人，避免过期候选仍可点击。
      this.unchattedContacts = [];
    } else {
      this.searchLocalLimit += SEARCH_LOCAL_PAGE_STEP;
    }
    const seq: number = ++this.searchSeq;
    if (this.searchTimer !== -1) { clearTimeout(this.searchTimer); this.searchTimer = -1; }
    if (query.trim() === '') {
      this.searching = false;
      this.results = [];
      this.searchHasMoreLocal = false;
      this.searchPartialFailed = false;
      this.unchattedContacts = [];
      this.refreshTargets();
      return;
    }
    this.searching = true;
    this.searchPartialFailed = false;
    this.results = localShareRows(query, this.folderId, true);
    this.refreshTargets();
    const folderId: number = this.folderId;
    const limit: number = this.searchLocalLimit;
    const client: TdClient = this.entryClient ?? getTdClient();
    const runSearch = (): void => {
      searchShareRowsDetailed(query, folderId, true, limit).then((res: DetailedShareSearchResult): void => {
        if (seq !== this.searchSeq || !this.isSessionValid()) { return; }
        this.searching = false;
        this.results = res.rows;
        this.searchHasMoreLocal = res.hasMoreLocal;
        this.searchPartialFailed = res.remoteFailed || res.partialDetailFailure;
        this.refreshTargets();
        this.prefetchVisibleChatCapabilities();
        if (folderId === ALL_FOLDER_ID) {
          const existingSet: Set<number> = new Set<number>(res.rows.map((r: ShareRow): number => r.chatId));
          searchUnchattedContacts(client, query, existingSet, selfTargetId()).then(
            (contacts: ForwardContactCandidate[]): void => {
              if (seq === this.searchSeq && this.isSessionValid()) {
                this.unchattedContacts = contacts;
              }
            }
          );
        } else {
          this.unchattedContacts = [];
        }
      }).catch((): void => {
        if (seq === this.searchSeq) {
          this.searching = false;
          this.searchPartialFailed = true;
        }
      });
    };
    if (expandMore) {
      runSearch();
    } else {
      this.searchTimer = setTimeout((): void => {
        this.searchTimer = -1;
        runSearch();
      }, 220);
    }
  }

  private openCustomDateTimePicker(): void {
    const baseMs: number = this.sendOptions.scheduleUnixSec > 0
      ? this.sendOptions.scheduleUnixSec * 1000
      : Date.now() + 3600 * 1000;
    const initialDate: Date = new Date(baseMs);
    const startDate: Date = new Date();
    const endDate: Date = new Date(Date.now() + 365 * 86400 * 1000);
    try {
      this.getUIContext().showDatePickerDialog({
        start: startDate,
        end: endDate,
        selected: initialDate,
        onDateAccept: (pickedDate: Date): void => {
          this.getUIContext().showTimePickerDialog({
            selected: initialDate,
            useMilitaryTime: true,
            onAccept: (pickedTime: TimePickerResult): void => {
              const combined: Date = new Date(
                pickedDate.getFullYear(),
                pickedDate.getMonth(),
                pickedDate.getDate(),
                pickedTime.hour ?? initialDate.getHours(),
                pickedTime.minute ?? initialDate.getMinutes(),
                0
              );
              const unixSec: number = Math.floor(combined.getTime() / 1000);
              if (unixSec <= Math.floor(Date.now() / 1000) + 15) {
                showToast(str('fw_schedule_must_be_future'), 2000);
                return;
              }
              this.sendOptions = {
                silent: this.sendOptions.silent,
                schedulePreset: 'custom',
                scheduleUnixSec: unixSec
              };
            }
          });
        }
      });
    } catch (_e) {
      showToast(str('fw_schedule_picker_unavailable'), 1800);
    }
  }

  private handleCopyMessageLink(messageId: number, forAlbum: boolean): void {
    const client: TdClient = this.entryClient ?? getTdClient();
    this.copyLinkBusy = true;
    fetchForwardMessageLink(client, this.sourceChatId, messageId, forAlbum).then((res): void => {
      this.copyLinkBusy = false;
      if (!this.isSessionValid()) { return; }
      if (res.ok) {
        copyPlainText(res.link, str('link_copied'));
      } else {
        showToast(str('fw_copy_link_failed'), 2000);
      }
    });
  }

  private cancelContactVerifyOverlay(): void {
    this.contactVerifySeq++;
    this.contactVerifying = false;
    this.pendingContactCandidate = null;
    this.contactVerifyError = '';
  }

  private async verifyAndAddContact(): Promise<void> {
    const cand: ForwardContactCandidate | null = this.pendingContactCandidate;
    if (cand === null || this.contactVerifying) { return; }
    const verifySeq: number = ++this.contactVerifySeq;
    this.contactVerifying = true;
    this.contactVerifyError = '';
    const client: TdClient = this.entryClient ?? getTdClient();
    const idsForCheck: number[] = this.activeMessageIds.length > 0 ? this.activeMessageIds : this.messageIds;
    let reqKeys: string[] = ['sendMessages'];
    try {
      reqKeys = await readForwardPermissionKeys(
        (r: TdRequest): Promise<TdObject> => client.send(r, 10000), this.sourceChatId, idsForCheck
      );
    } catch (_e) { /* 降级默认 */ }
    if (!this.isSessionValid() || verifySeq !== this.contactVerifySeq) { return; }
    const res = await verifyAndResolveContactTarget(
      client, cand, reqKeys, this.entryEpoch >= 0 ? this.entryEpoch : this.sessionEpoch, selfTargetId()
    );
    if (!this.isSessionValid() || verifySeq !== this.contactVerifySeq) { return; }
    this.contactVerifying = false;
    if (!res.ok || res.target === null) {
      if (res.errorReason === 'restricts_new_chats') {
        this.contactVerifyError = str('fw_contact_restricts_new_chats');
      } else if (res.errorReason === 'user_deleted') {
        this.contactVerifyError = str('fw_contact_user_deleted');
      } else {
        this.contactVerifyError = res.errorReason !== '' ? res.errorReason : str('fw_contact_verify_failed');
      }
      return;
    }
    this.pendingContactCandidate = null;
    this.allowedTargetSet.add(res.target.chatId);
    if (!this.selectedTargets.some((t: ForwardTarget): boolean => t.key === res.target!.key)) {
      this.selectedTargets = [...this.selectedTargets, res.target];
      this.authorizedPriceQuote = null;
      this.syncSelectedIdsFromTargets();
    }
    this.unchattedContacts = this.unchattedContacts.filter(
      (c: ForwardContactCandidate): boolean => c.userId !== cand.userId
    );
    showToast(str('fw_contact_added_to_list', res.target.title), 1600);
  }

  // ==================== 完整发送前复核 → 费用确认 → 分批执行与状态监听 ====================

  private cloneTarget(t: ForwardTarget): ForwardTarget {
    return {
      key: t.key, accountEpoch: t.accountEpoch, chatId: t.chatId, title: t.title,
      avatarPath: t.avatarPath, initials: t.initials, isSavedMessages: t.isSavedMessages,
      isSecret: t.isSecret, isArchived: t.isArchived, isForum: t.isForum,
      isDirectMessagesGroup: t.isDirectMessagesGroup, topicKind: t.topicKind,
      topicId: t.topicId, topicTitle: t.topicTitle, username: t.username,
      memberCount: t.memberCount, slowModeDelay: t.slowModeDelay,
      slowModeDelayExpiresIn: t.slowModeDelayExpiresIn,
      paidMessageStarCount: t.paidMessageStarCount,
      secretCopyConfirmed: t.secretCopyConfirmed
    };
  }

  private captureSubmissionSnapshot(targetsSource: ForwardTarget[]): ForwardSubmissionSnapshot {
    const activeIds: number[] = (this.activeMessageIds.length > 0 ? this.activeMessageIds : this.messageIds).slice();
    const albumMap: Record<number, string> = {};
    for (let i: number = 0; i < this.sourceItems.length; i++) {
      if (this.sourceItems[i].mediaAlbumId !== '') {
        albumMap[this.sourceItems[i].messageId] = this.sourceItems[i].mediaAlbumId;
      }
    }
    return {
      accountEpoch: this.entryEpoch >= 0 ? this.entryEpoch : this.sessionEpoch,
      sourceChatId: this.sourceChatId,
      messageIds: activeIds,
      targets: targetsSource.map((t: ForwardTarget): ForwardTarget => this.cloneTarget(t)),
      sendOptions: {
        silent: this.sendOptions.silent,
        schedulePreset: this.sendOptions.schedulePreset,
        scheduleUnixSec: this.sendOptions.scheduleUnixSec
      },
      commentText: this.commentText.trim(),
      sendCopy: this.sendCopy,
      removeCaption: this.removeCaption,
      canRemoveCaption: this.resolvedCanRemoveCaption,
      albumMap
    };
  }

  private async submitForwardFlow(
    costAlreadyAuthorized: boolean = false,
    isRetry: boolean = false,
    commentsOnly: boolean = false
  ): Promise<void> {
    if (this.sending || this.preflightBusy || !this.isSessionValid()) { return; }
    // 来源核验尚未完成或被拦停时，禁止提前发请求。
    if (!isRetry && this.sourceChatId !== 0 && this.messageIds.length > 0 &&
      this.sourceVerifyState !== 'ready' && this.sourceVerifyState !== 'idle') {
      if (this.sourceVerifyState === 'loading') {
        showToast(str('fw_verifying_source_wait'), 1600);
      } else {
        this.subView = 'source_review';
      }
      return;
    }

    // 锁定本次操作的不可变快照，预检期间不允许收件人/选项被替换。
    const baseSnapshot: ForwardSubmissionSnapshot = (costAlreadyAuthorized && this.pendingSubmitSnapshot !== null)
      ? this.pendingSubmitSnapshot
      : this.captureSubmissionSnapshot(this.selectedTargets);
    if (baseSnapshot.messageIds.length === 0 || baseSnapshot.targets.length === 0) { return; }

    // 若是重试，仅对尚未完成的目标做复核与报价。
    const retryTargets: ForwardTarget[] = isRetry
      ? baseSnapshot.targets.filter((t: ForwardTarget): boolean => {
        const p: ForwardTargetProgress | undefined = this.progressList.find(
          (row: ForwardTargetProgress): boolean => row.targetKey === t.key
        );
        if (p === undefined) { return false; }
        if (commentsOnly) {
          return p.failedIds.length === 0 && p.notAttemptedIds.length === 0 && p.uncertainIds.length === 0 &&
            (p.commentStatus === 'failed' || p.commentStatus === 'deferred' || p.commentStatus === 'pending');
        }
        return p.failedIds.length > 0 || p.notAttemptedIds.length > 0 ||
          (baseSnapshot.commentText !== '' && p.commentStatus === 'failed');
      })
      : baseSnapshot.targets;
    if (retryTargets.length === 0) { return; }

    if (isScheduleExpired(baseSnapshot.sendOptions, Date.now())) {
      showToast(str('fw_schedule_must_be_future'), 2000);
      this.subView = 'send_options';
      return;
    }

    // 秘密聊天发送前复核 can_be_copied_to_secret_chat。
    if (retryTargets.some((t: ForwardTarget): boolean => t.isSecret) &&
      this.sourceItems.length > 0 && !allItemsCanBeCopiedToSecret(this.sourceItems, baseSnapshot.messageIds)) {
      showToast(str('fw_secret_copy_forbidden'), 2200);
      return;
    }

    const mySubmitSeq: number = ++this.submitSeq;
    this.preflightBusy = true;
    const stillAlive = (): boolean => this.isSessionValid() && mySubmitSeq === this.submitSeq;

    try {
      const client: TdClient = this.entryClient ?? getTdClient();
      const port = (req: TdRequest): Promise<TdObject> => client.send(req, 12000);
      const hasComment: boolean = baseSnapshot.commentText !== '';

      let requiredKeys: string[] = ['sendMessages'];
      try {
        requiredKeys = await readForwardPermissionKeys(port, baseSnapshot.sourceChatId, baseSnapshot.messageIds);
      } catch (_e) {
        if (stillAlive()) {
          showToast(str('cp_send_permission_check_failed'), 2000);
        }
        return;
      }
      if (!stillAlive()) { return; }

      const snapshots = await collectTargetPreflightSnapshots(
        port, retryTargets, requiredKeys, hasComment, selfTargetId()
      );
      if (!stillAlive()) { return; }

      // 同步实时价格、论坛/私信与慢速参数到本次快照副本（不读取可变 UI 列表）。
      const refreshedTargets: ForwardTarget[] = retryTargets.map((t: ForwardTarget): ForwardTarget => {
        const snap = snapshots.get(t.key);
        if (snap === undefined) { return t; }
        const copy: ForwardTarget = this.cloneTarget(t);
        copy.isForum = snap.isForum === true || t.isForum;
        copy.isDirectMessagesGroup = snap.isDirectMessagesGroup === true || t.isDirectMessagesGroup;
        copy.slowModeDelay = snap.slowModeDelay;
        copy.slowModeDelayExpiresIn = snap.slowModeDelayExpiresIn;
        copy.paidMessageStarCount = snap.paidMessageStarCount;
        return copy;
      });

      // 把实时单价同步回主选中名单（仅更新仍存在的同 key 项，不改成员集合）。
      const priceMapByKey: Map<string, ForwardTarget> = new Map<string, ForwardTarget>();
      for (let i: number = 0; i < refreshedTargets.length; i++) {
        priceMapByKey.set(refreshedTargets[i].key, refreshedTargets[i]);
      }
      this.selectedTargets = this.selectedTargets.map((t: ForwardTarget): ForwardTarget =>
        priceMapByKey.get(t.key) ?? t);

      // 若本次已由用户点过费用确认页，则拿那份逐目标报价作为比对基线。
      const compareUnits: Map<string, number> = new Map<string, number>();
      if (costAlreadyAuthorized && this.authorizedPriceQuote !== null) {
        const qKeys: string[] = Object.keys(this.authorizedPriceQuote.perTargetUnitStars);
        for (let i: number = 0; i < qKeys.length; i++) {
          compareUnits.set(qKeys[i], this.authorizedPriceQuote.perTargetUnitStars[qKeys[i]]);
        }
      }

      const issues: ForwardPreflightIssue[] = evaluateForwardPreflight(
        refreshedTargets, snapshots, baseSnapshot.sendOptions, hasComment, compareUnits, Date.now()
      );

      // 定时在预检耗时期间过期：回到时间选择页，绝不静默降级为立即发送。
      if (issues.some((it: ForwardPreflightIssue): boolean => it.kind === 'schedule_expired')) {
        showToast(str('fw_schedule_must_be_future'), 2000);
        this.subView = 'send_options';
        return;
      }

      // 首次查论坛失败降级但复核发现必选话题：直接回到话题选择器，绝不缺 topic_id 发送。
      const needsTopicIssue: ForwardPreflightIssue | undefined = issues.find(
        (it: ForwardPreflightIssue): boolean => it.kind === 'needs_topic'
      );
      if (needsTopicIssue !== undefined) {
        const targetNeedingTopic: ForwardTarget | undefined = refreshedTargets.find(
          (t: ForwardTarget): boolean => t.key === needsTopicIssue.targetKey
        );
        if (targetNeedingTopic !== undefined) {
          this.preflightIssues = issues;
          this.openTopicPicker(
            targetNeedingTopic.chatId,
            targetNeedingTopic.title,
            targetNeedingTopic.isDirectMessagesGroup,
            targetNeedingTopic.key
          );
          return;
        }
      }

      // 重试时只对剩余待发条数/附言计算星币总额，绝不重复计费已完成部分。
      let quoteMsgCount: number = commentsOnly ? 0 : baseSnapshot.messageIds.length;
      if (isRetry && !commentsOnly) {
        const remMsgs: number = countRetryableMessages(this.progressList);
        quoteMsgCount = Math.max(0, Math.min(baseSnapshot.messageIds.length, remMsgs));
      }
      const quoteHasComment: boolean = commentsOnly
        ? true
        : (hasComment && (!isRetry || countRetryableComments(this.progressList) > 0 || quoteMsgCount > 0));
      const cost: ForwardCostSummary = computeForwardCostSummary(refreshedTargets, quoteMsgCount, quoteHasComment);

      // 价格变动（含免费变付费或单价上涨）：必须回到费用确认页，二次确认前零请求。
      const priceIssue: ForwardPreflightIssue | undefined = issues.find(
        (it: ForwardPreflightIssue): boolean => it.kind === 'price_changed'
      );
      const quoteMatches: boolean = costAlreadyAuthorized && isPriceQuoteStillValid(
        this.authorizedPriceQuote, baseSnapshot.accountEpoch, refreshedTargets,
        quoteMsgCount, quoteHasComment, cost
      );

      if (priceIssue !== undefined || (cost.hasPaidTargets && !quoteMatches)) {
        this.priceChangedOld = priceIssue !== undefined ? priceIssue.oldPrice : 0;
        this.priceChangedNew = priceIssue !== undefined ? priceIssue.newPrice : 0;
        this.costSummary = cost;
        this.pendingCostQuote = buildForwardPriceQuote(
          baseSnapshot.accountEpoch, refreshedTargets, quoteMsgCount, quoteHasComment, cost
        );
        const frozenForConfirm: ForwardSubmissionSnapshot = {
          accountEpoch: baseSnapshot.accountEpoch,
          sourceChatId: baseSnapshot.sourceChatId,
          messageIds: baseSnapshot.messageIds.slice(),
          targets: refreshedTargets,
          sendOptions: {
            silent: baseSnapshot.sendOptions.silent,
            schedulePreset: baseSnapshot.sendOptions.schedulePreset,
            scheduleUnixSec: baseSnapshot.sendOptions.scheduleUnixSec
          },
          commentText: baseSnapshot.commentText,
          sendCopy: baseSnapshot.sendCopy,
          removeCaption: baseSnapshot.removeCaption,
          canRemoveCaption: baseSnapshot.canRemoveCaption,
          albumMap: baseSnapshot.albumMap
        };
        this.pendingSubmitSnapshot = frozenForConfirm;
        this.pendingRetryMode = isRetry;
        this.pendingRetryCommentsOnly = commentsOnly;
        this.subView = 'cost_confirm';
        return;
      }

      if (issues.length > 0) {
        this.preflightIssues = issues;
        this.subView = 'selected';
        return;
      }

      // 执行前最后一次校验定时未过期（防预检临界秒跨过）。
      if (isScheduleExpired(baseSnapshot.sendOptions, Date.now())) {
        showToast(str('fw_schedule_must_be_future'), 2000);
        this.subView = 'send_options';
        return;
      }

      // 清空临时授权快照并执行本次冻结提交。
      this.pendingSubmitSnapshot = null;
      this.pendingCostQuote = null;
      this.authorizedPriceQuote = null;
      for (let i: number = 0; i < cost.paidLines.length; i++) {
        this.authorizedUnitPrices.set(cost.paidLines[i].targetKey, cost.paidLines[i].unitStars);
      }

      const finalSnapshot: ForwardSubmissionSnapshot = {
        accountEpoch: baseSnapshot.accountEpoch,
        sourceChatId: baseSnapshot.sourceChatId,
        messageIds: baseSnapshot.messageIds.slice(),
        targets: refreshedTargets,
        sendOptions: {
          silent: baseSnapshot.sendOptions.silent,
          schedulePreset: baseSnapshot.sendOptions.schedulePreset,
          scheduleUnixSec: baseSnapshot.sendOptions.scheduleUnixSec
        },
        commentText: baseSnapshot.commentText,
        sendCopy: baseSnapshot.sendCopy,
        removeCaption: baseSnapshot.removeCaption,
        canRemoveCaption: baseSnapshot.canRemoveCaption,
        albumMap: baseSnapshot.albumMap
      };
      this.preflightBusy = false;
      await this.executeTargetsForward(finalSnapshot, isRetry, commentsOnly);
    } finally {
      if (mySubmitSeq === this.submitSeq) {
        this.preflightBusy = false;
      }
    }
  }

  private receiptCompositeKey(epoch: number, chatId: number, tempId: number): string {
    return `${epoch}:${chatId}:${tempId}`;
  }

  private bindSendConfirmationListeners(client: TdClient, runSeq: number, accountEpoch: number): void {
    for (let i: number = 0; i < this.sendUpdateUnsubs.length; i++) {
      this.sendUpdateUnsubs[i]();
    }
    this.sendUpdateUnsubs = [];
    if (!this.isSessionValid()) { return; }
    const onSucceeded = client.onUpdate('updateMessageSendSucceeded', (update: TdObject): void => {
      if (runSeq !== this.sendSeq || !this.isSessionValid()) { return; }
      const oldId: number = (update['old_message_id'] as number | undefined) ?? 0;
      const msgObj = update['message'] as TdObject | undefined;
      const chatId: number = (msgObj?.['chat_id'] as number | undefined) ?? 0;
      if (oldId === 0 || chatId === 0) { return; }
      this.applySendConfirmationUpdate(accountEpoch, chatId, oldId, true, '');
    });
    const onFailed = client.onUpdate('updateMessageSendFailed', (update: TdObject): void => {
      if (runSeq !== this.sendSeq || !this.isSessionValid()) { return; }
      const oldId: number = (update['old_message_id'] as number | undefined) ?? 0;
      const msgObj = update['message'] as TdObject | undefined;
      const chatId: number = (msgObj?.['chat_id'] as number | undefined) ?? 0;
      const err = update['error'] as TdObject | undefined;
      const msg: string = (err?.['message'] as string | undefined) ?? '';
      if (oldId === 0 || chatId === 0) { return; }
      this.applySendConfirmationUpdate(accountEpoch, chatId, oldId, false, msg);
    });
    this.sendUpdateUnsubs.push(onSucceeded, onFailed);
  }

  private applySendConfirmationUpdate(
    accountEpoch: number, chatId: number, tempId: number, succeeded: boolean, errorMsg: string
  ): void {
    if (accountEpoch !== (this.entryEpoch >= 0 ? this.entryEpoch : this.sessionEpoch)) { return; }
    const key: string = `${tempId}`;
    let mutated: boolean = false;
    let requeueTargetKey: string = '';
    let requeueChatId: number = 0;
    let requeueTopicKind: ForwardTopicKind = 'none';
    let requeueTopicId: number = 0;
    let requeueSourceId: number = 0;
    let failedCommentTargetKey: string = '';

    const next: ForwardTargetProgress[] = this.progressList.map((p: ForwardTargetProgress): ForwardTargetProgress => {
      // 必须严格匹配 chatId，避免两个不同会话产生相同临时 ID 时串台误判。
      if (p.chatId !== chatId) { return p; }

      if (p.commentTempId === tempId) {
        mutated = true;
        const copy: ForwardTargetProgress = this.cloneProgress(p);
        copy.commentTempId = 0;
        copy.commentStatus = succeeded ? 'confirmed' : 'failed';
        if (!succeeded) {
          failedCommentTargetKey = copy.targetKey;
          copy.status = 'comment_failed';
          copy.errorMessage = errorMsg;
        } else if (copy.confirmedIds.length >= copy.totalMessages &&
          copy.failedIds.length === 0 && copy.notAttemptedIds.length === 0 && copy.uncertainIds.length === 0) {
          copy.status = 'confirmed';
        }
        return copy;
      }

      const srcId: number | undefined = p.tempToSourceId[key];
      if (srcId === undefined) { return p; }
      mutated = true;
      const copy: ForwardTargetProgress = this.cloneProgress(p);
      const nextMap: Record<string, number> = {};
      const existingKeys: string[] = Object.keys(copy.tempToSourceId);
      for (let idx: number = 0; idx < existingKeys.length; idx++) {
        if (existingKeys[idx] !== key) {
          nextMap[existingKeys[idx]] = copy.tempToSourceId[existingKeys[idx]];
        }
      }
      copy.tempToSourceId = nextMap;
      if (succeeded) {
        if (copy.confirmedIds.indexOf(srcId) < 0) { copy.confirmedIds.push(srcId); }
        if (copy.confirmedIds.length >= copy.totalMessages && copy.failedIds.length === 0 &&
          copy.notAttemptedIds.length === 0 && copy.uncertainIds.length === 0 &&
          (copy.commentStatus === 'none' || copy.commentStatus === 'confirmed')) {
          copy.status = 'confirmed';
        }
      } else {
        requeueTargetKey = copy.targetKey;
        requeueChatId = copy.chatId;
        requeueTopicKind = copy.topicKind;
        requeueTopicId = copy.topicId;
        requeueSourceId = srcId;
        if (copy.failedIds.indexOf(srcId) < 0) { copy.failedIds.push(srcId); }
        copy.status = copy.confirmedIds.length > 0 ? 'partial' : 'failed';
        copy.errorMessage = errorMsg;
      }
      return copy;
    });

    if (!mutated) {
      // 回执早于批次登记到达：按 (accountEpoch, chatId, tempId) 暂存，批次登记时立刻补对。
      this.earlyReceipts.set(this.receiptCompositeKey(accountEpoch, chatId, tempId), { succeeded, errorMsg });
      return;
    }

    if (requeueTargetKey !== '' && requeueSourceId > 0 && this.sendTask !== null) {
      const targetMeta = this.selectedTargets.find(
        (t: ForwardTarget): boolean => t.key === requeueTargetKey
      );
      this.sendTask.requeueFailedFromReceipt({
        targetKey: requeueTargetKey,
        chatId: requeueChatId,
        topicKind: requeueTopicKind,
        topicId: requeueTopicId,
        sendCopyOverride: targetMeta?.isSecret === true ? true : undefined,
        paidMessageStarCount: targetMeta !== undefined && targetMeta.paidMessageStarCount > 0
          ? targetMeta.paidMessageStarCount : undefined
      }, [requeueSourceId]);
    }
    if (failedCommentTargetKey !== '' && this.sendTask !== null) {
      this.sendTask.markCommentFailedFromReceipt(failedCommentTargetKey);
    }
    this.progressList = next;
  }

  private drainEarlyReceiptsForTarget(accountEpoch: number, chatId: number, tempToSourceId: Record<string, number>): void {
    const tKeys: string[] = Object.keys(tempToSourceId);
    for (let i: number = 0; i < tKeys.length; i++) {
      const tempId: number = Number(tKeys[i]);
      if (!Number.isFinite(tempId) || tempId <= 0) { continue; }
      const cKey: string = this.receiptCompositeKey(accountEpoch, chatId, tempId);
      const early: EarlyReceiptEvent | undefined = this.earlyReceipts.get(cKey);
      if (early !== undefined) {
        this.earlyReceipts.delete(cKey);
        this.applySendConfirmationUpdate(accountEpoch, chatId, tempId, early.succeeded, early.errorMsg);
      }
    }
  }

  private cloneProgress(p: ForwardTargetProgress): ForwardTargetProgress {
    const mapCopy: Record<string, number> = {};
    const keys: string[] = Object.keys(p.tempToSourceId);
    for (let i: number = 0; i < keys.length; i++) { mapCopy[keys[i]] = p.tempToSourceId[keys[i]]; }
    return {
      targetKey: p.targetKey,
      chatId: p.chatId,
      topicKind: p.topicKind,
      topicId: p.topicId,
      displayPath: p.displayPath,
      avatarPath: p.avatarPath,
      initials: p.initials,
      isSavedMessages: p.isSavedMessages,
      totalMessages: p.totalMessages,
      submittedIds: p.submittedIds.slice(),
      confirmedIds: p.confirmedIds.slice(),
      failedIds: p.failedIds.slice(),
      notAttemptedIds: p.notAttemptedIds.slice(),
      uncertainIds: p.uncertainIds.slice(),
      tempToSourceId: mapCopy,
      commentTempId: p.commentTempId,
      commentStatus: p.commentStatus,
      status: p.status,
      errorMessage: p.errorMessage,
      scheduledUnixSec: p.scheduledUnixSec
    };
  }

  private async executeTargetsForward(
    snapshot: ForwardSubmissionSnapshot, isRetry: boolean, commentsOnly: boolean = false
  ): Promise<void> {
    if (!this.isSessionValid()) { return; }
    const targets: ForwardTarget[] = snapshot.targets;
    const activeIds: number[] = snapshot.messageIds;
    const runSeq: number = ++this.sendSeq;
    const client: TdClient = this.entryClient ?? getTdClient();
    const scheduleUnix: number = resolveScheduleUnixSec(snapshot.sendOptions, Date.now());
    const trimmedComment: string = snapshot.commentText;
    const hasComment: boolean = trimmedComment !== '';

    if (this.sendTask === null || !isRetry) {
      this.earlyReceipts.clear();
      this.sendTask = new ForwardSendTask({
        toChatId: 0,
        fromChatId: snapshot.sourceChatId,
        messageIds: activeIds,
        threadRootId: this.threadRootId,
        sourceForumTopicId: this.sourceForumTopicId,
        sourceDirectMessagesTopicId: this.sourceDirectMessagesTopicId,
        sendCopy: snapshot.sendCopy,
        removeCaption: snapshot.removeCaption,
        canRemoveCaption: snapshot.canRemoveCaption,
        albumIdByMessageId: snapshot.albumMap,
        silent: snapshot.sendOptions.silent,
        scheduleDate: scheduleUnix,
        paidMessageStarCount: 0
      });
      this.progressList = targets.map((t: ForwardTarget): ForwardTargetProgress =>
        createInitialTargetProgress(t, activeIds, hasComment, scheduleUnix));
    }

    const task: ForwardSendTask = this.sendTask;
    this.optionsLocked = true;
    this.sending = true;
    this.stopRequested = false;
    this.showStopConfirm = false;
    this.currentTargetIndex = 0;
    this.subView = 'sending';
    this.bindSendConfirmationListeners(client, runSeq, snapshot.accountEpoch);

    const activeCheck = (): boolean => runSeq === this.sendSeq && !this.stopRequested && this.isSessionValid();
    const port = (request: TdRequest): Promise<TdObject> => client.send(request, 20000);

    for (let i: number = 0; i < targets.length; i++) {
      const target: ForwardTarget = targets[i];
      const existing: ForwardTargetProgress | undefined = this.progressList.find(
        (p: ForwardTargetProgress): boolean => p.targetKey === target.key
      );
      if (existing === undefined) { continue; }
      const needsCommentRetry: boolean = hasComment && existing.failedIds.length === 0 &&
        existing.notAttemptedIds.length === 0 && existing.uncertainIds.length === 0 &&
        (existing.commentStatus === 'failed' || existing.commentStatus === 'deferred' || existing.commentStatus === 'pending');
      const needsMessageSend: boolean = !commentsOnly &&
        (existing.status === 'pending' || existing.failedIds.length > 0 || existing.notAttemptedIds.length > 0);
      if (!needsMessageSend && !needsCommentRetry) { continue; }

      if (!activeCheck()) {
        this.markRemainingStopped(i, targets);
        break;
      }

      this.currentTargetIndex = i;
      this.updateProgressItem(target.key, (p: ForwardTargetProgress): void => {
        if (needsMessageSend) { p.status = 'sending'; }
      });

      const sendOpts: ForwardTargetSendOptions = {
        targetKey: target.key,
        chatId: target.chatId,
        topicKind: target.topicKind,
        topicId: target.topicId,
        sendCopyOverride: target.isSecret ? true : undefined,
        paidMessageStarCount: target.paidMessageStarCount > 0 ? target.paidMessageStarCount : 0
      };

      if (needsMessageSend) {
        const outcome: ForwardTargetSendOutcome = await task.sendForTarget(
          sendOpts,
          port,
          activeCheck,
          (batch: ForwardBatchDispatchResult): void => {
            if (runSeq !== this.sendSeq || !this.isSessionValid()) { return; }
            // 每批返回立即登记：既记录当场确认项，又立刻登记临时 ID 并回放早期回执！
            this.updateProgressItem(target.key, (p: ForwardTargetProgress): void => {
              for (let k: number = 0; k < batch.acceptedSourceIds.length; k++) {
                const sid: number = batch.acceptedSourceIds[k];
                if (p.submittedIds.indexOf(sid) < 0) { p.submittedIds.push(sid); }
                const fIdx: number = p.failedIds.indexOf(sid);
                if (fIdx >= 0) { p.failedIds.splice(fIdx, 1); }
                const nIdx: number = p.notAttemptedIds.indexOf(sid);
                if (nIdx >= 0) { p.notAttemptedIds.splice(nIdx, 1); }
              }
              for (let k: number = 0; k < batch.confirmedSourceIds.length; k++) {
                const cid: number = batch.confirmedSourceIds[k];
                if (p.confirmedIds.indexOf(cid) < 0) { p.confirmedIds.push(cid); }
              }
              const tKeys: string[] = Object.keys(batch.acceptedTempMessageIds);
              for (let k: number = 0; k < tKeys.length; k++) {
                p.tempToSourceId[tKeys[k]] = batch.acceptedTempMessageIds[tKeys[k]];
              }
            });
            this.drainEarlyReceiptsForTarget(snapshot.accountEpoch, target.chatId, batch.acceptedTempMessageIds);
          }
        );
        if (runSeq !== this.sendSeq || !this.isSessionValid()) { return; }

        // 绝不在零请求且无成功证据时把失败目标升为 confirmed！
        if (outcome.executedAnyRequest) {
          this.updateProgressItem(target.key, (p: ForwardTargetProgress): void => {
            for (let k: number = 0; k < outcome.failedSourceIds.length; k++) {
              const fid: number = outcome.failedSourceIds[k];
              if (p.failedIds.indexOf(fid) < 0) { p.failedIds.push(fid); }
            }
            p.notAttemptedIds = outcome.notAttemptedSourceIds.slice();
            for (let k: number = 0; k < outcome.uncertainSourceIds.length; k++) {
              const uid: number = outcome.uncertainSourceIds[k];
              if (p.uncertainIds.indexOf(uid) < 0) { p.uncertainIds.push(uid); }
            }
            p.errorMessage = outcome.errorMessage;
            const hasPendingTemp: boolean = Object.keys(p.tempToSourceId).length > 0;
            if (outcome.isTimeout || p.uncertainIds.length > 0) {
              p.status = 'uncertain';
              if (hasComment && p.commentStatus === 'pending') { p.commentStatus = 'deferred'; }
            } else if (outcome.stopped) {
              p.status = p.submittedIds.length > 0 ? 'partial' : 'stopped';
              if (hasComment && p.commentStatus === 'pending') { p.commentStatus = 'deferred'; }
            } else if (p.failedIds.length > 0 || p.notAttemptedIds.length > 0) {
              p.status = p.confirmedIds.length > 0 || p.submittedIds.length > 0 ? 'partial' : 'failed';
              if (hasComment && p.commentStatus === 'pending') { p.commentStatus = 'deferred'; }
            } else if (scheduleUnix > 0) {
              p.status = 'scheduled';
            } else if (p.confirmedIds.length >= p.totalMessages && !hasPendingTemp) {
              p.status = 'confirmed';
            } else {
              p.status = 'submitted';
            }
          });
        }
      }

      // 独立检查是否需要发送附言：只在该目标正文已无失败/未开始/不确定项、且附言尚未发送/确认/不确定时才发送！
      const afterMsg = this.progressList.find((p: ForwardTargetProgress): boolean => p.targetKey === target.key);
      const commentStillNeeded: boolean = hasComment && afterMsg !== undefined &&
        afterMsg.failedIds.length === 0 && afterMsg.notAttemptedIds.length === 0 && afterMsg.uncertainIds.length === 0 &&
        (afterMsg.status === 'confirmed' || afterMsg.status === 'submitted' || afterMsg.status === 'scheduled' ||
          afterMsg.status === 'comment_failed') &&
        (afterMsg.commentStatus === 'pending' || afterMsg.commentStatus === 'failed' || afterMsg.commentStatus === 'deferred') &&
        !task.isCommentCompletedOrUncertain(target.key);

      if (commentStillNeeded && activeCheck()) {
        const cRes = await task.sendCommentForTarget(sendOpts, trimmedComment, port);
        if (runSeq !== this.sendSeq || !this.isSessionValid()) { return; }
        this.updateProgressItem(target.key, (p: ForwardTargetProgress): void => {
          if (cRes.ok) {
            p.commentTempId = cRes.tempMessageId;
            p.commentStatus = cRes.confirmed ? 'confirmed' : 'submitted';
            if (p.confirmedIds.length >= p.totalMessages && p.failedIds.length === 0 &&
              p.notAttemptedIds.length === 0 && p.uncertainIds.length === 0 && cRes.confirmed) {
              p.status = 'confirmed';
            } else if (p.status === 'comment_failed') {
              p.status = 'submitted';
            }
          } else if (cRes.uncertain) {
            // 附言超时（-1）：标为不确定，禁止盲重发，引导用户进会话核对。
            p.commentStatus = 'uncertain';
            p.status = 'uncertain';
            p.errorMessage = cRes.errorMessage;
          } else {
            p.commentStatus = 'failed';
            p.status = 'comment_failed';
            p.errorMessage = cRes.errorMessage;
          }
        });
        if (cRes.ok && cRes.tempMessageId > 0) {
          const cKey: string = this.receiptCompositeKey(snapshot.accountEpoch, target.chatId, cRes.tempMessageId);
          const early: EarlyReceiptEvent | undefined = this.earlyReceipts.get(cKey);
          if (early !== undefined) {
            this.earlyReceipts.delete(cKey);
            this.applySendConfirmationUpdate(snapshot.accountEpoch, target.chatId, cRes.tempMessageId, early.succeeded, early.errorMsg);
          }
        }
      }
    }

    if (runSeq !== this.sendSeq || !this.isSessionValid()) { return; }
    this.sending = false;
    this.showStopConfirm = false;

    // 仅当全部目标已真正 confirmed 或 scheduled（绝非仍在等回执的 submitted）才自动关闭并报成功。
    if (!this.stopRequested && hasAllTargetsSucceeded(this.progressList) && !hasAnyPendingReceipt(this.progressList)) {
      const toastMsg: string = scheduleUnix > 0
        ? str('fw_scheduled_toast', targets.length)
        : (targets.length === 1
          ? str('fw_forwarded_to', forwardTargetDisplayPath(targets[0]))
          : str('fw_sent_to_n', targets.length));
      this.close();
      this.onSent();
      showToast(toastMsg, 1800);
      return;
    }
    this.subView = 'results';
  }

  private markRemainingStopped(startIndex: number, targets: ForwardTarget[]): void {
    for (let j: number = startIndex; j < targets.length; j++) {
      this.updateProgressItem(targets[j].key, (p: ForwardTargetProgress): void => {
        if (p.status === 'pending') {
          p.status = 'stopped';
        }
      });
    }
  }

  private updateProgressItem(targetKey: string, mutator: (p: ForwardTargetProgress) => void): void {
    this.progressList = this.progressList.map((p: ForwardTargetProgress): ForwardTargetProgress => {
      if (p.targetKey !== targetKey) { return p; }
      const copy: ForwardTargetProgress = this.cloneProgress(p);
      mutator(copy);
      return copy;
    });
  }

  private handleCloseRequest(): void {
    if (this.sending) {
      this.showStopConfirm = true;
      return;
    }
    this.close();
  }

  private resolvedGridScroller(): Scroller {
    if (this.gridScroller === null) {
      this.gridScroller = new Scroller();
    }
    return this.gridScroller;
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
    if (dur <= 0) {
      return TransitionEffect.IDENTITY;
    }
    return TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: 18 }))
      .animation({ duration: dur, curve: Curve.EaseOut });
  }

  private summarySubtitle(): string {
    const items: ForwardSourceItemInfo[] = this.sourceItems;
    if (items.length === 0) {
      return this.activeMessageIds.length > 1
        ? plural('fw_forward_n', this.activeMessageIds.length, this.activeMessageIds.length)
        : str('fw_tap_preview_options');
    }
    if (items.length === 1) {
      const it: ForwardSourceItemInfo = items[0];
      if (this.sendCopy && this.removeCaption && it.contentType !== 'text') {
        if (it.contentType === 'photo') { return str('fw_photo_only'); }
        if (it.contentType === 'video') { return str('fw_video_only'); }
        return str('fw_media_only');
      }
      if (it.text.trim() !== '') { return it.text.trim(); }
      if (it.fileName !== '') { return it.fileName; }
      return it.contentType === 'photo' ? str('preview_photo')
        : (it.contentType === 'video' ? str('preview_video') : str('preview_file'));
    }
    let photos: number = 0;
    let videos: number = 0;
    let texts: number = 0;
    let others: number = 0;
    for (let i: number = 0; i < items.length; i++) {
      const k: string = items[i].contentType;
      if (k === 'photo') { photos++; }
      else if (k === 'video') { videos++; }
      else if (k === 'text') { texts++; }
      else { others++; }
    }
    const parts: string[] = [];
    if (photos > 0) { parts.push(str('fw_summary_photos_n', photos)); }
    if (videos > 0) { parts.push(str('fw_summary_videos_n', videos)); }
    if (texts > 0) { parts.push(str('fw_summary_texts_n', texts)); }
    if (others > 0) { parts.push(str('fw_summary_others_n', others)); }
    return parts.join(' · ');
  }

  private primarySendLabel(): string {
    if (this.selectedTargets.length === 0) {
      return str('fw_send_btn');
    }
    const cost = computeForwardCostSummary(
      this.selectedTargets,
      this.activeMessageIds.length > 0 ? this.activeMessageIds.length : this.messageIds.length,
      this.commentText.trim() !== ''
    );
    if (cost.hasPaidTargets) {
      return str('fw_pay_stars_short', cost.totalStars);
    }
    if (this.sendOptions.schedulePreset !== 'now') {
      return str('fw_schedule_send_btn');
    }
    return str('fw_send_btn');
  }

  private searchRowSubtitle(row: ShareRow): string {
    const _v: number = this.capsVersion;
    const caps: ForwardChatCapabilities | undefined = this.chatCapsCache.get(row.chatId);
    const parts: string[] = [];
    if (row.isSavedMessages) { return str('fw_saved_only_self'); }
    if (caps !== undefined && _v >= 0) {
      if (caps.username !== '') { parts.push(`@${caps.username}`); }
      if (caps.isArchived) { parts.push(str('cl_archive')); }
      if (caps.isForum) { parts.push(str('fw_forum_tag')); }
      if (caps.isDirectMessagesGroup && caps.canManageDirectMessages) { parts.push(str('fw_dm_tag')); }
    }
    return parts.join(' · ');
  }

  private canToggleHideSourceNow(): boolean {
    if (this.optionsLocked || this.sending || this.preflightBusy) { return false; }
    return this.sourceItems.length === 0 || allItemsCanBeCopied(this.sourceItems, this.activeMessageIds);
  }

  private isChatSelectedInTargets(chatId: number): boolean {
    return this.selectedTargets.some((t: ForwardTarget): boolean => t.chatId === chatId);
  }

  // ==================== 三个主操作区 Builders（对齐 Overview.png / Search.png / Sending.png） ====================

  @Builder
  mainHeaderAndSummary() {
    if (!this.searchExpanded) {
      Row({ space: 8 }) {
        Text((this.activeMessageIds.length > 0 ? this.activeMessageIds.length : this.messageIds.length) > 1
          ? plural('fw_forward_n',
            this.activeMessageIds.length > 0 ? this.activeMessageIds.length : this.messageIds.length,
            this.activeMessageIds.length > 0 ? this.activeMessageIds.length : this.messageIds.length)
          : $r('app.string.fw_title'))
          .fontSize(22).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY)
          .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });

        Row() {
          SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(18).fontColor([COLOR_TEXT_PRIMARY]);
        }
        .width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.surface_alt'))
        .accessibilityText($r('app.string.fw_search'))
        .onClick((): void => {
          this.searchExpanded = true;
        });

        Row() {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(17).fontColor([COLOR_TEXT_SECONDARY]);
        }
        .width(44).height(44).borderRadius(22).justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.surface_alt'))
        .accessibilityText($r('app.string.close'))
        .onClick((): void => { this.handleCloseRequest(); });
      }
      .width('100%');

      // 摘要卡片：搜索展开或软键盘弹出时自动折叠，把空间留给输入与候选名单。
      // 右侧直接内嵌「隐藏来源」开关，无需单独跳进二级选项页；开启后若含可去配文，就地展开「移除配文」开关。
      if (this.keyboardH <= 0) {
        Column({ space: 6 }) {
          Row({ space: 10 }) {
            Row({ space: 10 }) {
              if (this.sourceItems.length > 0 && this.sourceItems[0].thumbPath !== '') {
                Image('file://' + this.sourceItems[0].thumbPath)
                  .width(40).height(40).borderRadius(10).objectFit(ImageFit.Cover);
              } else {
                Row() {
                  SymbolGlyph($r(this.sendCopy ? 'sys.symbol.eye_slash' : 'sys.symbol.arrowshape_turn_up_right'))
                    .fontSize(17).fontColor([COLOR_PRIMARY]);
                }
                .width(40).height(40).borderRadius(10)
                .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0')
                .justifyContent(FlexAlign.Center);
              }

              Column({ space: 2 }) {
                Text(this.sendCopy
                  ? $r('app.string.fw_source_hidden_label')
                  : str('fw_forwarded_from_header',
                    this.sourceChatTitle !== '' ? this.sourceChatTitle : str('fw_source_unknown')))
                  .fontSize(13).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                Text(this.summarySubtitle())
                  .fontSize(13).fontColor(COLOR_TEXT_SECONDARY)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
              }
              .layoutWeight(1).alignItems(HorizontalAlign.Start);
            }
            .layoutWeight(1).alignItems(VerticalAlign.Center)
            .onClick((): void => {
              this.subView = 'preview';
            });

            Row({ space: 6 }) {
              Text($r('app.string.fw_hide_source'))
                .fontSize(12.5).fontWeight(FontWeight.Medium)
                .fontColor(this.canToggleHideSourceNow() ? COLOR_TEXT_PRIMARY : COLOR_TEXT_SECONDARY)
                .maxLines(1);
              Toggle({ type: ToggleType.Switch, isOn: this.sendCopy })
                .selectedColor(COLOR_PRIMARY)
                .enabled(this.canToggleHideSourceNow())
                .accessibilityText($r('app.string.fw_hide_source'))
                .onChange((isOn: boolean): void => {
                  if (isOn !== this.sendCopy && this.canToggleHideSourceNow()) {
                    this.toggleHideSource();
                  }
                });
            }
            .alignItems(VerticalAlign.Center)
            .opacity(this.canToggleHideSourceNow() ? 1 : 0.45);
          }
          .width('100%').alignItems(VerticalAlign.Center);

          if (this.sendCopy && this.resolvedCanRemoveCaption) {
            Divider().color($r('app.color.divider')).strokeWidth(0.5);
            Row({ space: 8 }) {
              Text($r('app.string.fw_remove_caption'))
                .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                .layoutWeight(1);
              Toggle({ type: ToggleType.Switch, isOn: this.removeCaption })
                .selectedColor(COLOR_PRIMARY)
                .enabled(!this.optionsLocked && !this.sending && !this.preflightBusy)
                .accessibilityText($r('app.string.fw_remove_caption'))
                .onChange((isOn: boolean): void => {
                  if (isOn !== this.removeCaption && !this.optionsLocked && !this.sending && !this.preflightBusy) {
                    this.toggleRemoveCaption();
                  }
                });
            }
            .width('100%').alignItems(VerticalAlign.Center);
          }
        }
        .width('100%').padding({ left: 10, right: 10, top: 8, bottom: 8 })
        .borderRadius(14).backgroundColor($r('app.color.surface_alt'));
      }
    } else {
      // 原位展开单实例搜索栏
      Row({ space: 8 }) {
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(16).fontColor([COLOR_ICON_SECONDARY]);
          TextInput({ text: this.query, placeholder: $r('app.string.fw_search') })
            .layoutWeight(1).height(40).fontSize(15)
            .fontColor(COLOR_TEXT_PRIMARY)
            .placeholderColor(COLOR_TEXT_SECONDARY)
            .placeholderFont({ size: 15 })
            .caretColor(COLOR_PRIMARY)
            .borderRadius(0)
            .backgroundColor(Color.Transparent).padding({ left: 0, right: 0 })
            .defaultFocus(true)
            .onChange((value: string): void => { this.handleEnhancedSearch(value, false); });
          if (this.query !== '') {
            Row() {
              SymbolGlyph($r('sys.symbol.xmark_circle_fill')).fontSize(16).fontColor([COLOR_ICON_SECONDARY]);
            }
            .width(34).height(34).justifyContent(FlexAlign.Center)
            .accessibilityText($r('app.string.close'))
            .onClick((): void => { this.handleEnhancedSearch('', false); });
          }
        }
        .layoutWeight(1).height(42).padding({ left: 14, right: 6 })
        .borderRadius(21).clip(true).backgroundColor($r('app.color.surface_alt'));

        Row() {
          Text($r('app.string.cancel'))
            .fontSize(15).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY);
        }
        .constraintSize({ minWidth: 44, minHeight: 44 }).padding({ left: 6, right: 4 })
        .justifyContent(FlexAlign.Center)
        .onClick((): void => {
          this.searchExpanded = false;
          this.handleEnhancedSearch('', false);
        });
      }
      .width('100%');
    }
  }

  @Builder
  searchResultsList() {
    if (this.searchDisplayRows.length === 0 && this.unchattedContacts.length === 0 &&
      (this.searching || this.checkingVisible)) {
      Column({ space: 10 }) {
        LoadingProgress().width(26).height(26).color(COLOR_PRIMARY);
        Text($r('app.string.fw_checking_available_title'))
          .fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
      }
      .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
    } else if (this.searchDisplayRows.length === 0 && this.unchattedContacts.length === 0) {
      Column({ space: 10 }) {
        Row() {
          SymbolGlyph($r(this.searchPartialFailed ? 'sys.symbol.exclamationmark_circle' : 'sys.symbol.magnifyingglass'))
            .fontSize(24).fontColor([COLOR_PRIMARY]);
        }
        .width(52).height(52).borderRadius(16)
        .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0')
        .justifyContent(FlexAlign.Center);

        Text(this.searchPartialFailed
          ? $r('app.string.fw_search_partial_title')
          : (this.searchHasMoreLocal ? $r('app.string.fw_no_match_yet_title') : $r('app.string.fw_no_match')))
          .fontSize(16).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
        Text(this.searchPartialFailed
          ? $r('app.string.fw_search_partial_body')
          : (this.searchHasMoreLocal
            ? $r('app.string.fw_no_match_yet_body')
            : (this.folderId !== ALL_FOLDER_ID ? $r('app.string.fw_folder_only_hint') : $r('app.string.fw_try_fuller_name'))))
          .fontSize(13).fontColor(COLOR_TEXT_SECONDARY).textAlign(TextAlign.Center);

        if (this.searchPartialFailed) {
          Button($r('app.string.fw_retry_search'))
            .height(44).padding({ left: 22, right: 22 }).borderRadius(22)
            .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
            .onClick((): void => { this.handleEnhancedSearch(this.query, false); });
        } else if (this.searchHasMoreLocal) {
          Button($r('app.string.fw_continue_search'))
            .height(44).padding({ left: 22, right: 22 }).borderRadius(22)
            .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
            .onClick((): void => { this.handleEnhancedSearch(this.query, true); });
        } else if (this.folderId !== ALL_FOLDER_ID) {
          Button($r('app.string.fw_search_all_chats'))
            .height(44).padding({ left: 22, right: 22 }).borderRadius(22)
            .backgroundColor($r('app.color.surface_alt')).fontColor(COLOR_TEXT_PRIMARY)
            .onClick((): void => {
              const keepQuery: string = this.query;
              this.folderId = ALL_FOLDER_ID;
              this.resetAutoPageState();
              this.captureSnapshot();
              this.handleEnhancedSearch(keepQuery, false);
            });
        }
      }
      .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center).padding({ left: 20, right: 20 });
    } else {
      List({ space: 2 }) {
        if (this.searchDisplayRows.length > 0) {
          ListItem() {
            Text($r('app.string.fw_section_chats'))
              .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_SECONDARY)
              .padding({ left: 6, top: 4, bottom: 4 });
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
                  if (this.searchRowSubtitle(row) !== '') {
                    Text(this.searchRowSubtitle(row))
                      .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                  }
                }
                .layoutWeight(1).alignItems(HorizontalAlign.Start);

                if (this.isChatSelectedInTargets(row.chatId)) {
                  SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(22).fontColor([COLOR_PRIMARY]);
                } else {
                  SymbolGlyph($r('sys.symbol.circle')).fontSize(22).fontColor([COLOR_ICON_SECONDARY]);
                }
              }
              .width('100%').constraintSize({ minHeight: 56 })
              .padding({ left: 6, right: 6, top: 5, bottom: 5 })
              .borderRadius(12)
              .onClick((): void => { this.handleGridTargetTap(row.chatId); });
            }
          }, (row: ShareRow): string => `sr:${row.chatId}:${this.capsVersion}`);
        }

        if (this.unchattedContacts.length > 0) {
          ListItem() {
            Text($r('app.string.fw_section_contacts'))
              .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_SECONDARY)
              .padding({ left: 6, top: 10, bottom: 4 });
          }
          ForEach(this.unchattedContacts, (cand: ForwardContactCandidate): void => {
            ListItem() {
              Row({ space: 12 }) {
                AvatarView({
                  avatarPath: cand.avatarPath,
                  initials: cand.initials,
                  colorSeed: cand.userId,
                  savedMessages: false,
                  avatarSize: 44
                });
                Column({ space: 2 }) {
                  Text(cand.title)
                    .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                  Text(cand.username !== ''
                    ? str('fw_contact_unchatted_with_user', cand.username)
                    : $r('app.string.fw_contact_unchatted'))
                    .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
                }
                .layoutWeight(1).alignItems(HorizontalAlign.Start);

                SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([COLOR_ICON_SECONDARY]);
              }
              .width('100%').constraintSize({ minHeight: 56 })
              .padding({ left: 6, right: 6, top: 5, bottom: 5 })
              .borderRadius(12)
              .onClick((): void => {
                this.contactVerifyError = '';
                this.pendingContactCandidate = cand;
              });
            }
          }, (cand: ForwardContactCandidate): string => `uc:${cand.userId}`);
        }

        if (this.searchPartialFailed) {
          ListItem() {
            Column({ space: 4 }) {
              Text($r('app.string.fw_search_partial_title'))
                .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
              Text($r('app.string.fw_search_partial_body'))
                .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY);
              Text($r('app.string.fw_retry_search'))
                .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY)
                .padding({ top: 4, bottom: 4 })
                .onClick((): void => { this.handleEnhancedSearch(this.query, false); });
            }
            .width('100%').padding(12).margin({ top: 8 }).borderRadius(14)
            .backgroundColor(this.appDark ? '#2E2519' : '#FFF6E8')
            .alignItems(HorizontalAlign.Start);
          }
        } else if (this.searchHasMoreLocal) {
          ListItem() {
            Row() {
              Button($r('app.string.fw_continue_search'))
                .height(36).padding({ left: 18, right: 18 }).borderRadius(18)
                .backgroundColor($r('app.color.surface_alt')).fontColor(COLOR_TEXT_PRIMARY)
                .fontSize(13.5)
                .onClick((): void => { this.handleEnhancedSearch(this.query, true); });
            }
            .width('100%').justifyContent(FlexAlign.Center).padding({ top: 10, bottom: 10 });
          }
        }
      }
      .layoutWeight(1).width('100%').cachedCount(6);
    }
  }

  @Builder
  pinnedBottomComposerAndSendBar() {
    Column({ space: 8 }) {
      // 行 1：独立附言框（1-4 行自适应，遵循 HarmonyOS TextArea 圆角胶囊适配规范）+ 定时/静音触发器
      Row({ space: 8 }) {
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.plus_square')).fontSize(16).fontColor([COLOR_ICON_SECONDARY]);
          TextArea({ text: this.commentText, placeholder: $r('app.string.fw_comment_placeholder') })
            .layoutWeight(1)
            .constraintSize({ maxHeight: 88 })
            .fontSize(15)
            .fontColor(COLOR_TEXT_PRIMARY)
            .placeholderColor(COLOR_TEXT_SECONDARY)
            .placeholderFont({ size: 15 })
            .caretColor(COLOR_PRIMARY)
            .borderRadius(0)
            .barState(BarState.Auto)
            .backgroundColor(Color.Transparent)
            .padding({ left: 0, right: 8, top: 10, bottom: 10 })
            .onChange((val: string): void => { this.commentText = val; });
        }
        .layoutWeight(1)
        .constraintSize({ minHeight: 42 })
        .padding({ left: 14, right: 6 })
        .borderRadius(21)
        .clip(true)
        .backgroundColor($r('app.color.surface_alt'))
        .alignItems(VerticalAlign.Center);

        if (this.sendOptions.silent || this.sendOptions.schedulePreset !== 'now') {
          Row({ space: 4 }) {
            SymbolGlyph($r(this.sendOptions.silent ? 'sys.symbol.bell_slash' : 'sys.symbol.clock'))
              .fontSize(14).fontColor([COLOR_PRIMARY]);
            Text(this.sendOptions.schedulePreset !== 'now'
              ? formatScheduleLabel(this.sendOptions)
              : $r('app.string.fw_silent_short'))
              .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY)
              .maxLines(1);
          }
          .constraintSize({ minHeight: 42 }).padding({ left: 12, right: 12 })
          .borderRadius(21)
          .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0')
          .justifyContent(FlexAlign.Center)
          .onClick((): void => { this.subView = 'send_options'; });
        } else {
          Row() {
            SymbolGlyph($r('sys.symbol.clock')).fontSize(18).fontColor([COLOR_TEXT_SECONDARY]);
          }
          .width(42).height(42).borderRadius(21)
          .backgroundColor($r('app.color.surface_alt'))
          .justifyContent(FlexAlign.Center)
          .accessibilityText($r('app.string.fw_send_mode_title'))
          .onClick((): void => { this.subView = 'send_options'; });
        }
      }
      .width('100%').alignItems(VerticalAlign.Center);

      // 行 2：已选收件人入口 + 主发送按钮（46vp 高，零选择占位不挤动网格）
      Row({ space: 10 }) {
        if (this.selectedTargets.length === 0) {
          Text($r('app.string.fw_pick_targets_short'))
            .fontSize(14.5).fontColor(COLOR_TEXT_SECONDARY)
            .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 4 });
        } else {
          Row({ space: 8 }) {
            Stack() {
              if (this.selectedTargets.length > 2) {
                Row() {
                  AvatarView({
                    avatarPath: this.selectedTargets[2].avatarPath,
                    initials: this.selectedTargets[2].initials,
                    colorSeed: this.selectedTargets[2].chatId,
                    savedMessages: this.selectedTargets[2].isSavedMessages,
                    avatarSize: 28
                  });
                }
                .margin({ left: 30 });
              }
              if (this.selectedTargets.length > 1) {
                Row() {
                  AvatarView({
                    avatarPath: this.selectedTargets[1].avatarPath,
                    initials: this.selectedTargets[1].initials,
                    colorSeed: this.selectedTargets[1].chatId,
                    savedMessages: this.selectedTargets[1].isSavedMessages,
                    avatarSize: 28
                  });
                }
                .margin({ left: 15 });
              }
              AvatarView({
                avatarPath: this.selectedTargets[0].avatarPath,
                initials: this.selectedTargets[0].initials,
                colorSeed: this.selectedTargets[0].chatId,
                savedMessages: this.selectedTargets[0].isSavedMessages,
                avatarSize: 28
              });
            }
            .width(this.selectedTargets.length > 2 ? 60 : (this.selectedTargets.length > 1 ? 45 : 30)).height(30);

            Text(this.selectedTargets.length === 1
              ? forwardTargetDisplayPath(this.selectedTargets[0])
              : str('fw_selected_targets_count', this.selectedTargets.length))
              .fontSize(14.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY)
              .contentTransition(this.numericTransition())
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1);

            SymbolGlyph($r('sys.symbol.chevron_up')).fontSize(12).fontColor([COLOR_TEXT_SECONDARY]);
          }
          .layoutWeight(1).constraintSize({ minHeight: 44 })
          .padding({ left: 2, right: 6 })
          .accessibilityText(this.selectedTargets.length === 1
            ? forwardTargetDisplayPath(this.selectedTargets[0])
            : str('fw_selected_targets_count', this.selectedTargets.length))
          .onClick((): void => {
            if (this.preflightBusy || this.sending) { return; }
            this.preflightIssues = [];
            this.subView = 'selected';
          });
        }

        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: 6 }) {
            if (this.preflightBusy || this.sourceVerifyState === 'loading') {
              LoadingProgress().width(15).height(15).color(COLOR_ON_PRIMARY);
            }
            Text(this.primarySendLabel())
              .fontSize(15).fontWeight(FontWeight.Medium)
              .fontColor(this.selectedTargets.length === 0 ? COLOR_TEXT_SECONDARY : COLOR_ON_PRIMARY)
              .maxLines(1);
            if (this.selectedTargets.length > 0 && !this.preflightBusy &&
              this.sourceVerifyState !== 'loading' && this.sendOptions.schedulePreset === 'now') {
              SymbolGlyph($r('sys.symbol.arrow_up')).fontSize(14).fontColor([COLOR_ON_PRIMARY]);
            }
          }
          .padding({ left: 18, right: 18 });
        }
        .height(46).constraintSize({ minWidth: 108 }).borderRadius(23)
        .backgroundColor(this.selectedTargets.length === 0 ? $r('app.color.surface_alt') : COLOR_PRIMARY)
        .enabled(this.selectedTargets.length > 0 && !this.sending && !this.preflightBusy &&
          this.sourceVerifyState !== 'loading')
        .accessibilityText(this.primarySendLabel())
        .onClick((): void => { this.submitForwardFlow(false, false, false); });
      }
      .width('100%').alignItems(VerticalAlign.Center);
    }
    .width('100%').padding({ top: 6 });
  }

  @Builder
  secretAndContactOverlays() {
    // 秘密聊天副本例外确认（对齐 Cost.png 右屏）
    if (this.pendingSecretTarget !== null) {
      Column() {
        Column({ space: 12 }) {
          Row() {
            SymbolGlyph($r('sys.symbol.lock')).fontSize(22).fontColor([COLOR_PRIMARY]);
          }
          .width(48).height(48).borderRadius(16)
          .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0')
          .justifyContent(FlexAlign.Center);

          Text($r('app.string.fw_secret_confirm_title'))
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          Text(str('fw_secret_confirm_body', this.pendingSecretTarget.title))
            .fontSize(13.5).lineHeight(20).fontColor(COLOR_TEXT_SECONDARY)
            .textAlign(TextAlign.Center);

          Button($r('app.string.fw_confirm_select'))
            .width('100%').height(46).borderRadius(23)
            .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
            .fontSize(15.5).fontWeight(FontWeight.Medium)
            .onClick((): void => {
              const target = this.pendingSecretTarget!;
              target.secretCopyConfirmed = true;
              this.pendingSecretTarget = null;
              if (!this.selectedTargets.some((t: ForwardTarget): boolean => t.key === target.key)) {
                this.selectedTargets = [...this.selectedTargets, target];
                this.syncSelectedIdsFromTargets();
              }
            });

          Button($r('app.string.cancel'))
            .width('100%').height(42).borderRadius(21)
            .backgroundColor(Color.Transparent).fontColor(COLOR_TEXT_SECONDARY)
            .fontSize(15)
            .onClick((): void => { this.pendingSecretTarget = null; });
        }
        .width('100%').padding({ left: 18, right: 18, top: 20, bottom: 12 })
        .borderRadius(22).backgroundColor($r('app.color.surface'))
        .shadow({ radius: 18, color: '#33000000', offsetX: 0, offsetY: -4 });
      }
      .width('100%').height('100%').backgroundColor('#55000000')
      .justifyContent(FlexAlign.End)
      .onClick((): void => { this.pendingSecretTarget = null; });
    }

    // 未聊过的联系人身份核对与检查加入弹窗（对齐 Contacts.png 中/右屏）
    if (this.pendingContactCandidate !== null) {
      Column() {
        Column({ space: 12 }) {
          AvatarView({
            avatarPath: this.pendingContactCandidate.avatarPath,
            initials: this.pendingContactCandidate.initials,
            colorSeed: this.pendingContactCandidate.userId,
            savedMessages: false,
            avatarSize: 54
          });
          Text(this.pendingContactCandidate.title)
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
          Text(this.pendingContactCandidate.username !== ''
            ? str('fw_contact_verify_subtitle_user', this.pendingContactCandidate.username)
            : $r('app.string.fw_contact_verify_subtitle'))
            .fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
          Text($r('app.string.fw_contact_verify_body'))
            .fontSize(13.5).lineHeight(20).fontColor(COLOR_TEXT_SECONDARY)
            .textAlign(TextAlign.Center);

          if (this.contactVerifyError !== '') {
            Text(this.contactVerifyError)
              .fontSize(13).fontColor('#E53935').textAlign(TextAlign.Center)
              .padding({ left: 10, right: 10, top: 6, bottom: 6 })
              .borderRadius(10).backgroundColor(this.appDark ? '#3D1E1E' : '#FDECEC');
          }

          Button(this.contactVerifying
            ? $r('app.string.fw_checking_short')
            : (this.contactVerifyError !== '' ? $r('app.string.fw_recheck_permissions') : $r('app.string.fw_check_and_add')))
            .width('100%').height(46).borderRadius(23)
            .backgroundColor(COLOR_PRIMARY).fontColor(COLOR_ON_PRIMARY)
            .fontSize(15.5).fontWeight(FontWeight.Medium)
            .enabled(!this.contactVerifying)
            .onClick((): void => { this.verifyAndAddContact(); });

          Button($r('app.string.cancel'))
            .width('100%').height(44).borderRadius(22)
            .backgroundColor(Color.Transparent).fontColor(COLOR_TEXT_SECONDARY)
            .fontSize(15)
            .onClick((): void => {
              this.cancelContactVerifyOverlay();
            });
        }
        .width('100%').padding({ left: 18, right: 18, top: 20, bottom: 12 })
        .borderRadius(22).backgroundColor($r('app.color.surface'))
        .shadow({ radius: 18, color: '#33000000', offsetX: 0, offsetY: -4 });
      }
      .width('100%').height('100%').backgroundColor('#55000000')
      .justifyContent(FlexAlign.End)
      .onClick((): void => {
        this.cancelContactVerifyOverlay();
      });
    }
  }

  private sessionOpacityGuard(): number {
    if (this.enhancedInitialized && (this.accountSwitching ||
      (this.entryEpoch >= 0 && this.entryEpoch !== this.sessionEpoch))) {
      setTimeout((): void => { this.onSessionChanged(); }, 0);
    }
    return 1;
  }

  build() {
    if (this.inspectingChat) {
      // 核对目标会话期间保留完整任务、进度与回执监听，点击悬浮条一键回到转发结果页继续补发。
      Column() {
        Row({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.arrowshape_turn_up_right')).fontSize(16).fontColor([COLOR_ON_PRIMARY]);
          Text($r('app.string.fw_return_to_results'))
            .fontSize(14).fontWeight(FontWeight.Medium).fontColor(COLOR_ON_PRIMARY).layoutWeight(1);
          Text($r('app.string.close'))
            .fontSize(13).fontColor(COLOR_ON_PRIMARY).opacity(0.85)
            .padding({ left: 8, right: 4, top: 6, bottom: 6 })
            .onClick((): void => { this.close(); });
        }
        .width('calc(100% - 32vp)').constraintSize({ maxWidth: 460, minHeight: 46 })
        .padding({ left: 16, right: 14, top: 8, bottom: 8 })
        .borderRadius(23).backgroundColor(COLOR_PRIMARY)
        .shadow({ radius: 12, color: '#33000000', offsetX: 0, offsetY: 4 })
        .onClick((): void => { this.inspectingChat = false; });
      }
      .width('100%').height('100%')
      .padding({ top: this.topInset + 10 })
      .justifyContent(FlexAlign.Start)
      .alignItems(HorizontalAlign.Center)
      .hitTestBehavior(HitTestMode.Transparent);
    } else {
    Column() {
      // 顶部透出原会话标题胶囊轮廓（点击遮罩分层返回或发送中弹出停止确认）
      Column().width('100%').height('12%')
        .constraintSize({ minHeight: this.topInset + FORWARD_SHEET_TOP_GAP })
        .onClick((): void => { this.handleSystemBackPress(); });

      Stack({ alignContent: Alignment.Bottom }) {
        Column({ space: 8 }) {
          // 顶部可下拉灰色把手（PanGesture 跟手阻尼 + 弹簧回弹；子页下拉先退回上一层，不直接销毁整张面板）
          Row() {
            Row().width(40).height(4).borderRadius(2).backgroundColor('#C8CDD3');
          }
          .width('100%').height(20).justifyContent(FlexAlign.Center)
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
                  this.handleSystemBackPress();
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

          if (this.subView === 'source_review') {
            ForwardSourceReviewSubView({
              mode: this.sourceReviewMode,
              items: this.sourceItems,
              forwardableCount: this.sourceForwardableIds.length,
              appDark: this.appDark,
              onClose: (): void => { this.close(); },
              onConfirmPartial: (): void => {
                const allowed: ForwardSourceItemInfo[] = this.sourceItems.filter(
                  (it: ForwardSourceItemInfo): boolean => it.canBeForwarded
                );
                this.applyActiveItems(allowed, false);
                if (this.sourceVerifyState !== 'copy_restricted') {
                  this.subView = 'main';
                  this.startTargetFilter();
                }
              },
              onRetryVerify: (): void => { this.runSourceVerification(); },
              onAcceptAttributedFallback: (): void => {
                this.applyActiveItems(this.sourceItems, true);
                this.subView = 'main';
                this.startTargetFilter();
              }
            })
              .layoutWeight(1).width('100%').transition(this.subViewTransition());
          } else if (this.subView === 'preview') {
            ForwardPreviewSubView({
              items: this.sourceItems,
              sourceTitle: this.sourceChatTitle,
              sendCopy: this.sendCopy,
              removeCaption: this.removeCaption,
              canRemoveCaption: this.resolvedCanRemoveCaption,
              canCopyAll: this.sourceItems.length === 0 || allItemsCanBeCopied(this.sourceItems, this.activeMessageIds),
              optionsLocked: this.optionsLocked,
              copyLinkBusy: this.copyLinkBusy,
              appDark: this.appDark,
              onBack: (): void => { this.subView = 'main'; },
              onToggleHideSource: (): void => { this.toggleHideSource(); },
              onToggleRemoveCaption: (): void => { this.toggleRemoveCaption(); },
              onExcludeItem: (id: number): void => { this.excludeSourceItem(id); },
              onCopyLink: (id: number, forAlbum: boolean): void => { this.handleCopyMessageLink(id, forAlbum); }
            })
              .layoutWeight(1).width('100%').transition(this.subViewTransition());
          } else if (this.subView === 'topics') {
            ForwardTopicPickerSubView({
              chatTitle: this.topicPickerTitle,
              isDirectMessages: this.topicPickerIsDm,
              loading: this.topicPickerLoading,
              loadingMore: this.topicPickerLoadingMore,
              hasMore: this.topicPickerHasMore,
              errorMessage: this.topicPickerError,
              options: this.topicPickerOptions,
              selectedTopicIds: this.selectedTopicIdsForCurrentPicker(),
              onBack: (): void => {
                this.subView = this.replacingTargetKey !== '' ? 'selected' : 'main';
                this.replacingTargetKey = '';
              },
              onSearch: (q: string): void => { this.loadTopicOptions(q, false); },
              onRetry: (q: string): void => { this.loadTopicOptions(q, false); },
              onLoadMore: (q: string): void => { this.loadTopicOptions(q, true); },
              onPick: (opt: ForwardTopicOption): void => { this.handlePickTopicOption(opt); }
            })
              .layoutWeight(1).width('100%').transition(this.subViewTransition());
          } else if (this.subView === 'selected') {
            ForwardSelectedTargetsSubView({
              targets: this.selectedTargets,
              issues: this.preflightIssues,
              appDark: this.appDark,
              onBack: (): void => { this.subView = 'main'; },
              onRemoveTarget: (targetKey: string): void => {
                if (this.preflightBusy || this.sending) { return; }
                this.selectedTargets = this.selectedTargets.filter((t: ForwardTarget): boolean => t.key !== targetKey);
                this.preflightIssues = this.preflightIssues.filter((it: ForwardPreflightIssue): boolean => it.targetKey !== targetKey);
                this.authorizedPriceQuote = null;
                this.syncSelectedIdsFromTargets();
                if (this.selectedTargets.length === 0) { this.subView = 'main'; }
              },
              onReplaceTopic: (target: ForwardTarget): void => {
                if (this.preflightBusy || this.sending) { return; }
                this.openTopicPicker(target.chatId, target.title,
                  target.topicKind === 'directMessages' || target.isDirectMessagesGroup, target.key);
              },
              onClearAll: (): void => {
                if (this.preflightBusy || this.sending) { return; }
                this.selectedTargets = [];
                this.preflightIssues = [];
                this.authorizedPriceQuote = null;
                this.syncSelectedIdsFromTargets();
                this.subView = 'main';
              },
              onCancelSchedule: (): void => {
                this.sendOptions = { silent: this.sendOptions.silent, schedulePreset: 'now', scheduleUnixSec: 0 };
                this.preflightIssues = this.preflightIssues.filter((it: ForwardPreflightIssue): boolean =>
                  it.kind !== 'schedule_incompatible' && it.kind !== 'comment_schedule_incompatible' &&
                  it.kind !== 'schedule_expired');
              },
              onClearComment: (): void => {
                this.commentText = '';
                this.authorizedPriceQuote = null;
                this.preflightIssues = this.preflightIssues.filter((it: ForwardPreflightIssue): boolean =>
                  it.kind !== 'comment_permission_denied' && it.kind !== 'comment_schedule_incompatible');
              }
            })
              .layoutWeight(1).width('100%').transition(this.subViewTransition());
          } else if (this.subView === 'send_options') {
            ForwardSendOptionsSubView({
              options: this.sendOptions,
              onBack: (): void => { this.subView = 'main'; },
              onUpdate: (next: ForwardSendOptionsState): void => { this.sendOptions = next; },
              onPickCustomDateTime: (): void => { this.openCustomDateTimePicker(); }
            })
              .layoutWeight(1).width('100%').transition(this.subViewTransition());
          } else if (this.subView === 'cost_confirm') {
            ForwardCostConfirmSubView({
              summary: this.costSummary,
              priceChangedOld: this.priceChangedOld,
              priceChangedNew: this.priceChangedNew,
              appDark: this.appDark,
              onBack: (): void => {
                this.pendingCostQuote = null;
                this.pendingSubmitSnapshot = null;
                this.subView = this.pendingRetryMode ? 'results' : 'main';
              },
              onConfirmPay: (): void => {
                this.authorizedPriceQuote = this.pendingCostQuote;
                this.submitForwardFlow(true, this.pendingRetryMode, this.pendingRetryCommentsOnly);
              }
            })
              .layoutWeight(1).width('100%').transition(this.subViewTransition());
          } else if (this.subView === 'sending' || this.subView === 'results') {
            ForwardResultSubView({
              sending: this.sending,
              messageCount: this.activeMessageIds.length > 0 ? this.activeMessageIds.length : this.messageIds.length,
              progressList: this.progressList,
              commentText: this.commentText,
              currentTargetIndex: this.currentTargetIndex,
              showStopConfirm: this.showStopConfirm,
              appDark: this.appDark,
              onCloseRequest: (): void => { this.handleCloseRequest(); },
              onStopConfirm: (): void => {
                this.stopRequested = true;
                this.showStopConfirm = false;
              },
              onStopCancel: (): void => { this.showStopConfirm = false; },
              onRetryRemaining: (): void => {
                this.submitForwardFlow(false, true, false);
              },
              onRetryCommentsOnly: (): void => {
                this.submitForwardFlow(false, true, true);
              },
              onInspectChat: (chatId: number, topicKind: string, topicId: number): void => {
                this.inspectingChat = true;
                this.onInspectTargetChat(chatId, topicKind, topicId);
              },
              onDone: (): void => {
                this.close();
                this.onSent();
              }
            })
              .layoutWeight(1).width('100%').transition(this.subViewTransition());
          } else {
            // ====== 主面板：三段固定结构 ======
            this.mainHeaderAndSummary();

            if (this.folders.length > 0) {
              TargetFolderTabs({
                folders: this.folders,
                folderId: this.folderId,
                onSelect: (id: number): void => {
                  if (this.sending || this.preflightBusy || id === this.folderId) { return; }
                  this.folderId = id;
                  this.unchattedContacts = [];
                  this.resetAutoPageState();
                  this.captureSnapshot();
                  this.loadChats();
                  if (this.query.trim() !== '') {
                    this.handleEnhancedSearch(this.query, false);
                  }
                }
              });
            }

            if (this.partialTargetCheckFailed && this.query.trim() === '') {
              Row({ space: 8 }) {
                SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(15).fontColor([COLOR_PRIMARY]);
                Text($r('app.string.fw_partial_check_banner'))
                  .fontSize(12.5).fontColor(COLOR_TEXT_SECONDARY).layoutWeight(1);
                Text($r('app.string.settings_retry'))
                  .fontSize(13).fontWeight(FontWeight.Medium).fontColor(COLOR_PRIMARY)
                  .constraintSize({ minHeight: 36 }).padding({ left: 8, right: 4, top: 8, bottom: 8 })
                  .onClick((): void => { this.targetFilter?.retryFailedChats(); });
              }
              .width('100%').padding({ left: 10, right: 10, top: 4, bottom: 4 })
              .borderRadius(10).backgroundColor($r('app.color.surface_alt'));
            }

            if (this.query.trim() !== '') {
              this.searchResultsList();
            } else if (!this.hasDisplayRows && (this.loadState === 'loading' || this.loadingMore || this.searching ||
              this.checkingVisible || this.checkingTargets)) {
              Column({ space: 10 }) {
                Row() {
                  SymbolGlyph($r('sys.symbol.checkmark_shield')).fontSize(24).fontColor([COLOR_PRIMARY]);
                }
                .width(52).height(52).borderRadius(16)
                .backgroundColor(this.appDark ? '#1B312B' : '#E7F5F0')
                .justifyContent(FlexAlign.Center);
                Text($r('app.string.fw_checking_available_title'))
                  .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(COLOR_TEXT_PRIMARY);
                Text($r('app.string.fw_checking_available_body'))
                  .fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
              }
              .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
            } else if (this.loadState === 'error' || this.targetCheckFailed) {
              Column({ space: 10 }) {
                SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
                  .fontSize(28).fontColor([COLOR_ICON_SECONDARY]);
                Text($r('app.string.fw_load_failed')).fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
                Button($r('app.string.settings_retry'))
                  .fontSize(14).fontColor(COLOR_ON_PRIMARY)
                  .height(44).padding({ left: 22, right: 22 })
                  .backgroundColor(COLOR_PRIMARY).borderRadius(22)
                  .onClick((): void => { this.retryChats(); });
              }
              .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
            } else if (!this.hasDisplayRows) {
              Column({ space: 8 }) {
                SymbolGlyph($r('sys.symbol.magnifyingglass'))
                  .fontSize(28).fontColor([COLOR_ICON_SECONDARY]);
                Text($r('app.string.fw_empty')).fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
              }
              .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
            } else {
              TargetGrid({
                model: this.gridModel,
                useContainerColumns: true,
                hostWidthVp: this.sheetHostWidthVp > 0 ? this.sheetHostWidthVp : Math.min(this.screenW, 520),
                scroller: this.resolvedGridScroller(),
                onToggle: (id: number): void => { this.handleGridTargetTap(id); },
                onMore: (): void => { this.loadMoreTargets(); }
              }).layoutWeight(1).width('100%');
            }

            this.pinnedBottomComposerAndSendBar();
          }
        }
        .width('100%').height('100%');

        this.secretAndContactOverlays();
      }
      .width('100%')
      .constraintSize({ maxWidth: 520 })
      .layoutWeight(1)
      .padding({ left: 14, right: 14, top: 4, bottom: this.resolvedBottomInset() })
      .backgroundColor($r('app.color.surface'))
      .borderRadius({ topLeft: 28, topRight: 28, bottomLeft: 0, bottomRight: 0 })
      .shadow({ radius: 14, color: '#26000000', offsetX: 0, offsetY: -2 })
      .translate({ y: this.dragOffsetY });
    }
    .width('100%').height('100%')
    .opacity(this.sessionOpacityGuard())
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('#00000066')
    .onAreaChange((_oldArea: Area, newArea: Area): void => {
      const w: number = Number(newArea.width);
      if (Number.isFinite(w) && w > 0 && Math.abs(w - this.sheetHostWidthVp) >= 4) {
        this.sheetHostWidthVp = Math.min(w, 520);
      }
    })
    .onAppear((): void => { this.initEnhancedSheet(); })
    .transition(
      TransitionEffect.translate({ y: 24 })
        .combine(TransitionEffect.OPACITY)
        .animation({ duration: this.effectDuration(KEY_POWER_EFFECT_REPLY, 220), curve: Curve.EaseOut })
    );
    }
  }
}
