import { showToast } from '../../util/toast';
import { TdObject, TdRequest } from '../../tdkit/TdTypes';
import { sharedSendPermissions } from '../../util/sendPermissions';
import { TargetSendFilter } from '../../services/TargetSendFilter';
import { TargetFolderTabs } from '../common/TargetFolderTabs';
import { FolderInfo } from '../../store/FolderStore';
import { ALL_FOLDER_ID, forwardListKey } from '../../util/forwardFolders';
import { TargetGrid, TargetGridModel, TargetRecentCell, TargetRowState } from '../common/TargetGrid';
import { SendProgress } from '../../util/sendProgress';
import { pickerChatRows, pickerRows, ensureSavedTarget } from '../../services/ShareChatSearch';
import { clearPendingShareIf, onPendingShareChanged } from '../../services/ShareInbox';
import { ChatEntry } from '../../store/ChatEntry';
import { getChatStore, getFolderStore } from '../../tdkit/Globals';
import {
  COLOR_PRIMARY, COLOR_TEXT_PRIMARY, COLOR_ICON_SECONDARY, COLOR_TEXT_SECONDARY
} from '../../util/theme';
import {
  KEY_POWER_EFFECT_REPLY, KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration
} from '../../store/AppSettings';
import { SHARE_TARGET_LIMIT, ShareTarget, orderShareTargets } from '../../util/shareTargets';
import { recentOutgoingChats } from '../../util/recentOutgoing';
import { ShareRow } from '../../util/shareSearch';
import { localShareRows, searchShareRows } from '../../services/ShareChatSearch';
import { getTdClient, getUserStore } from '../../tdkit/Globals';
import { MediaSendItem, MessageStore } from '../../store/MessageStore';
import { ShareArrivalHost, sendShareDirectly } from '../../util/shareArrival';
import { peekPendingShare } from '../../services/ShareInbox';
import { SharedPayload } from '../../util/sharedContent';
import { selectionCount, toggleTarget } from '../../util/targetSelection';
import { FanoutResult, fanoutShare } from '../../util/shareFanout';
import { str } from '../../util/strings';
import { logE } from '../../util/log';

// 「分享到…」的会话选择器。系统分享把内容送进来之后由 Index 弹出。
//
// 【和 ForwardSheet 的区别不只是文案】转发的选择器按会话列表原样排（用户找的
// 是"某个群"），而分享的目标几乎总是"我常联系的人"。所以这里最上面单独有一
// 段「常用」：我的收藏置顶，后面是我主动发过消息的会话（见 util/shareTargets）。
// 下面才是完整会话列表。搜索时两段合一，只按标题过滤。

// 输入到发起搜索之间的静默期。每敲一下就查一次会把请求队列打满，而用户
// 打完一个词也就 200ms 左右。
const SEARCH_DEBOUNCE_MS: number = 220;
const PICKER_WINDOW_SIZE: number = 48;
const AUTO_PAGE_MIN_ALLOWED_ALL: number = 36;
const AUTO_PAGE_MIN_ALLOWED_FOLDER: number = PICKER_WINDOW_SIZE;
const AUTO_PAGE_SCROLL_STEP: number = 24;
const MAX_AUTO_PAGES: number = 24;
const MAX_EMPTY_LOAD_RETRIES: number = 3;
const FILTER_NOTIFY_COALESCE_MS: number = 60;

const RECENT_ROW_HEIGHT: number = 92;
const RECENT_CELL_WIDTH: number = 70;
const RECENT_AVATAR: number = 50;

@Component
export struct ShareTargetSheet {
  // 面板上给用户看的一行摘要（"IMG_0042.JPG +2" 之类）。
  @Prop preview: string = '';
  // 选中一个会话。**一律走"进会话编辑"**：内容落到输入框上方，用户配完字
  // 自己按发送。"直接发送"那一档的代码还在（ChatPage.sendSharedDirectly +
  // 路由参数 shareAutoSend），只是没有任何入口把它置位了。
  onPick: (chatId: number) => void = (): void => {};
  onCancel: () => void = (): void => {};

  // 静态快照池（打开面板/切文件夹时拍一次，不实时跟随消息重排）与当前窗口切片。
  private snapshotPool: ChatEntry[] = [];
  private snapshotIds: Set<number> = new Set<number>();
  private visibleWindow: number = PICKER_WINDOW_SIZE;
  private chats: ChatEntry[] = [];
  private recentPool: ShareTarget[] = [];
  @State private query: string = '';
  @State private loadState: 'loading' | 'ready' | 'error' = 'loading';
  // 搜索结果。空查询时不用它，直接渲染 chats（当前静态快照窗口）。
  private results: ShareRow[] = [];
  @StorageProp('bottomSafeHeight') bottomSafe: number = 0;
  // 选中的目标会话（util/targetSelection）。选 1 个仍走 onPick 进会话、可以再编辑；
  // 选 2 个以上才直接群发——发单个人时先写句话是常用的，不该因为加了多选就丢掉。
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
    // 静态快照面板不订阅实时群权限更新，避免活跃账号整表重查；实际发送前仍会校验权限。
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
    const showRecent: boolean = this.folderId === ALL_FOLDER_ID && this.query.trim() === '';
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
    const baseRows: ShareRow[] = this.query.trim() === '' ? pickerChatRows(this.chats) : this.results;
    const filtered: ShareRow[] = [];
    for (let i: number = 0; i < baseRows.length; i++) {
      const row: ShareRow = baseRows[i];
      if (!this.isTargetAllowed(row.chatId)) { continue; }
      if (savedInRecent && row.isSavedMessages) { continue; }
      filtered.push(row);
    }
    this.gridModel.setRows(filtered);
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
      this.syncGridSelection();
      this.progress.clear();
      this.taskPayload = null;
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
    this.seq++;
    this.searchSeq++;
    this.searching = false;
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
  }

  private listKeys(): string[] {
    return this.folderId === ALL_FOLDER_ID ? ['main', 'archive'] : [forwardListKey(this.folderId)];
  }

  // 从 ChatStore 一次性拍下当前静态快照与「常用」池，不实时跟随消息跳动。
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
    this.recentPool = this.rawRecent();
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
    this.chats = this.snapshotPool.slice(0, this.visibleWindow);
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
    if (this.sending || id === this.folderId) { return; }
    this.folderId = id;
    this.resetAutoPageState();
    this.captureSnapshot();
    this.loadChats();
    if (this.query.trim() !== '') {
      this.onQueryChanged(this.query);
    }
  }

  // 输入变化。**先同步出本机结果再去查远端**：本机那一层不用等，输入过程中
  // 列表始终有内容，远端回来只是往后追加（见 services/ShareChatSearch）。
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
        // 结果回来时用户可能已经改了词，认序号不认时间。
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
      if (seq !== this.seq) {
        return;
      }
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
      const rows: ShareRow[] = pickerChatRows(this.chats);
      const savedInRecent: boolean = this.folderId === ALL_FOLDER_ID &&
        this.recent().some((target: ShareTarget): boolean => target.isSavedMessages);
      return savedInRecent ? rows.filter((row: ShareRow): boolean => !row.isSavedMessages) : rows;
    }
    return this.results;
  }

  @Styles
  closeNormalStyle() {
    .backgroundColor(Color.Transparent)
    .borderRadius(17)
    .scale({ x: 1, y: 1 })
  }

  @Styles
  closePressedStyle() {
    .backgroundColor($r('app.color.press_overlay'))
    .borderRadius(17)
    .scale({ x: 0.92, y: 0.92 })
  }

  private toggle(chatId: number): void {
    if (!this.isTargetAllowed(chatId)) { return; }
    if (this.sending) {
      return;
    }
    this.selectedIds = toggleTarget(this.selectedIds, chatId);
    this.syncGridSelection();
  }

  // 选 1 个：原样走 onPick——进会话、内容落输入框，用户还能再写一句。
  // 选 2 个以上：没有输入框可进了，直接群发。
  private confirm(): void {
    if (this.sending || this.selectedIds.length === 0 ||
      !this.selectedIds.every((id: number): boolean => this.isTargetAllowed(id))) {
      return;
    }
    if (this.selectedIds.length === 1 && this.taskPayload === null) {
      this.onPick(this.selectedIds[0]);
      return;
    }
    this.fanout();
  }

  // 每个目标一个**只用来发送**的 MessageStore：构造是纯赋值（不订阅、不拉历史），
  // 订阅发生在 open() 里，所以这里不 open；close() 对没 open 过的实例是安全的
  // （chatOpened 为假就不发 closeChat，unsubs 是空数组）。
  private hostFor(chatId: number): ShareArrivalHost {
    const store: MessageStore = new MessageStore(getTdClient(), getUserStore(), chatId, 0, 30, 0, 0);
    return {
      checkPermissions: (payload: SharedPayload): Promise<void> => store.checkSharePermissions(payload),
      // 直发这一档不碰输入框暂存区，这四个用不上（见 util/shareArrival 的说明）。
      appendMedia: (_items: MediaSendItem[]): number => 0,
      setDraft: (_text: string): void => {},
      draftText: (): string => '',
      scrollToBottom: (): void => {},
      sendDocument: (path: string, caption: string): Promise<void> => store.sendDocumentAsync(path, caption),
      sendAudio: (path: string, caption: string): Promise<void> => store.sendAudioAsync(path, caption),
      sendMedia: (items: MediaSendItem[], caption: string): Promise<void> =>
        store.sendMedia(items, caption),
      sendText: (text: string): Promise<void> => store.sendAsync(text)
    };
  }

  private fanout(): void {
    // peek 不取走：全部成功之后才清，有失败就留着让用户重来（取走是破坏性的，
    // 见 services/ShareInbox）。
    const payload: SharedPayload | null = peekPendingShare();
    if (payload === null) {
      return;
    }
    if (payload !== this.taskPayload) {
      this.progress.clear();
      this.taskPayload = payload;
    }
    const seq: number = ++this.sendSeq;
    const targets: number[] = this.selectedIds.slice();
    const active = (): boolean => seq === this.sendSeq && peekPendingShare() === payload;
    this.sending = true;
    fanoutShare(targets, (chatId: number): Promise<void> => {
      if (!active()) { return Promise.reject(new Error('share closed')); }
      this.sendingChatId = chatId;
      this.syncGridSelection();
      let progress: SendProgress | undefined = this.progress.get(chatId);
      if (progress === undefined) { progress = new SendProgress(); this.progress.set(chatId, progress); }
      return sendShareDirectly(payload, this.hostFor(chatId), new Map(), progress, active);
    }).then((result: FanoutResult): void => {
      if (!active()) { return; }
      this.selectedIds = result.failedIds;
      this.sending = false;
      this.sendingChatId = 0;
      this.syncGridSelection();
      if (result.failed === 0) {
        clearPendingShareIf(payload);
        showToast(str('fw_sent_to_n', result.ok), 1800);
        this.onCancel();
        return;
      }
      logE(`ShareTargetSheet.fanout failed for ${result.failedIds.join(',')}`);
      let uncertain: boolean = false;
      this.progress.forEach((progress: SendProgress): void => { uncertain = uncertain || progress.hasUncertain(); });
      showToast(uncertain ? str('share_result_unknown') : result.ok === 0
          ? str('fw_sent_none')
          : str('fw_sent_partial', result.ok, result.failed), 2400);
    });
  }

  @Builder
  sendBar() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Row({ space: 8 }) {
        Text(this.selectedIds.length === 0
          ? str('fw_pick_targets')
          : str('fw_send_n', selectionCount(this.selectedIds)))
          .fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor(this.selectedIds.length === 0 ? COLOR_TEXT_SECONDARY : Color.White)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
        if (this.sending) {
          LoadingProgress().width(18).height(18).color(Color.White);
        }
      }
      .width('100%').justifyContent(FlexAlign.Center);
    }
    .width('100%').height(44)
    .borderRadius(12)
    .backgroundColor(this.selectedIds.length === 0 ? $r('app.color.surface_alt') : COLOR_PRIMARY)
    .enabled(this.selectedIds.length > 0 && !this.sending)
    .onClick((): void => { this.confirm(); });
  }

  build() {
    Column() {
      // **宽度必须写死 100%**：Column 的交叉轴默认居中、不拉伸，空 Column 量出来
      // 就是 0 宽——这块遮罩于是只有高度没有宽度，点"抽屉外面"什么都打不中，
      // 只剩右上角那个 ✕ 能关（用户 2026-10-30）。ForwardSheet 那版一直是对的，
      // 因为它写的是 width('100%') + height('14%')。
      Column().width('100%').layoutWeight(1).onClick((): void => this.onCancel());
      Column({ space: 10 }) {
        // 抓手/标题/关闭这一段**逐字照抄 ForwardSheet**：那一份在真机上是
        // 好用的，我原来手写的版本用户反馈"✕ 点不动"。少一层居中的 Row、
        // 少一句 .animation，就不再和已知可用的结构一致——这种地方不值得自创。
        Row({ space: 10 }) {
          Row().width(40).height(4).borderRadius(2).backgroundColor('#D0D0D0');
        }
        .width('100%').justifyContent(FlexAlign.Center);
        Row() {
          Column({ space: 2 }) {
            Text($r('app.string.share_to'))
              .fontSize(17).fontWeight(FontWeight.Bold).fontColor(COLOR_TEXT_PRIMARY);
            Text(this.preview !== '' ? this.preview : $r('app.string.fw_pick_chat'))
              .fontSize(12).fontColor(COLOR_TEXT_SECONDARY)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis });
          }
          .alignItems(HorizontalAlign.Start).layoutWeight(1);
          Row() {
            SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([COLOR_ICON_SECONDARY]);
          }
          .width(34).height(34).borderRadius(17).justifyContent(FlexAlign.Center)
          .stateStyles({
            normal: this.closeNormalStyle,
            pressed: this.closePressedStyle
          })
          .animation({
            duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 110),
            curve: Curve.EaseOut
          })
          .onClick(() => { this.onCancel(); });
        }
        .width('100%');

        TextInput({ text: this.query, placeholder: $r('app.string.fw_search') })
          .width('100%').height(40)
          .padding({ left: 14, right: 14 })
          .backgroundColor($r('app.color.surface_alt')).borderRadius(20)
          .onChange((value: string): void => this.onQueryChanged(value));

        if (this.folders.length > 0) {
          TargetFolderTabs({ folders: this.folders, folderId: this.folderId,
            onSelect: (id: number): void => { this.selectFolder(id); } });
        }

        // 常用一排。搜索时收起——那时用户心里已经有目标，横排只会挡住结果。
        if (this.folderId === ALL_FOLDER_ID && this.query.trim() === '' && this.hasRecentRows) {
          List({ space: 10 }) {
            LazyForEach(this.recentModel.data, (item: TargetRowState): void => {
              ListItem() {
                TargetRecentCell({
                  target: item,
                  avatarSize: RECENT_AVATAR,
                  cellWidth: RECENT_CELL_WIDTH,
                  onToggle: (id: number): void => this.toggle(id)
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
          Column({ space: 10 }) {
            LoadingProgress().width(26).height(26).color(COLOR_PRIMARY);
            Text($r('app.string.fw_loading')).fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
          }
          .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
        } else if (this.loadState === 'error' || this.targetCheckFailed) {
          Column({ space: 10 }) {
            Text($r('app.string.fw_load_failed')).fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
            Button($r('app.string.settings_retry')).onClick((): void => {
              this.resetAutoPageState();
              this.loadChats();
            });
          }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
        } else if (!this.hasDisplayRows) {
          Column({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.magnifyingglass'))
              .fontSize(28).fontColor([COLOR_ICON_SECONDARY]);
            Text(this.query.trim() === '' ? $r('app.string.fw_empty') : $r('app.string.fw_no_match'))
              .fontSize(14).fontColor(COLOR_TEXT_SECONDARY);
          }
          .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center);
        } else {
          // 头像网格：零拷贝 TargetGridModel + @Reusable 格子，点选 O(1)。
          TargetGrid({
            model: this.gridModel,
            onToggle: (id: number): void => { this.toggle(id); },
            onMore: (): void => { this.loadMoreTargets(); }
          }).layoutWeight(1).width('100%');
        }
        this.sendBar();
      }
      .width('calc(100% - 16vp)').height('72%')
      .padding({ left: 12, right: 12, top: 10, bottom: 12 + this.bottomSafe })
      .backgroundColor($r('app.color.surface')).borderRadius(20)
      .shadow({ radius: 12, color: '#26000000', offsetX: 0, offsetY: -2 })
      .margin({ left: 8, right: 8, bottom: 8 });
    }
    .width('100%').height('100%')
    .backgroundColor('#00000066')
    .transition(
      TransitionEffect.translate({ y: 24 })
        .combine(TransitionEffect.OPACITY)
        .animation({
          duration: powerAnimationDuration(KEY_POWER_EFFECT_REPLY, 220), curve: Curve.EaseOut
        })
    );
  }
}
