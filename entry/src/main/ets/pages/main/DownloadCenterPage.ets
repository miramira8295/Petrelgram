import { showToast } from '../../util/toast';
import { common } from '@kit.AbilityKit';
import { HdsSubDestination } from '../common/HdsSubDestination';
import { EDGE_OVERLAY_VP, edgeBlurRadiusOf } from '../../util/scrollEdgeBlur';
import { ScrollEdgeBlurBinder } from '../../util/scrollEdgeBlurModifier';
import {
  EDGE_BLUR_BOTTOM_ON_DEFAULT, EDGE_BLUR_FOLLOW, EDGE_BLUR_ON_DEFAULT, EDGE_BLUR_TOP_ON_DEFAULT,
  KEY_EDGE_BLUR_BOTTOM_ON, KEY_EDGE_BLUR_ON, KEY_EDGE_BLUR_OTHER_BOTTOM, KEY_EDGE_BLUR_OTHER_TOP,
  KEY_EDGE_BLUR_TOP_ON, edgeBlurOtherBottomOn, edgeBlurOtherTopOn
} from '../../util/edgeBlurSetting';
import { KeyedListDataSource } from '../common/KeyedListDataSource';
import { initVideoPosterStore } from '../../util/videoPosterStore';
import { DownloadCenterList } from './DownloadCenterList';
import { DownloadCenterStorageCard } from './DownloadCenterStorageCard';
import {
  BatchDeleteConfirmSheet, CellularOnceSheet, ClearCacheConfirmSheet, ClearCacheResultSheet,
  DownloadItemActionSheet, DownloadOptionsSheet, MultiSourceConflictSheet
} from './DownloadProtectionSheets';
import { DownloadCenterStore } from '../../store/DownloadCenterStore';
import {
  addProtectedGroupsPersistent, canDestructiveCacheActionProceed, ensureProtectedChats,
  protectedChatsState, protectedChatsVersion, protectedGroupById, protectedGroups,
  subscribeProtectedChats
} from '../../store/ProtectedChatsStore';
import { isEligibleProtectedGroupKind, ProtectedGroupRecord } from '../../util/protectedChatsModel';
import { CACHE_LIMIT_DEFAULT } from '../../store/CacheLimit';
import {
  KEY_BG_CACHE_WIFI_ONLY, KEY_CACHE_LIMIT, KEY_CURRENT_NETWORK_TYPE, KEY_POWER_SMOOTH_TRANSITIONS,
  powerAnimationDuration, setBoolean
} from '../../store/AppSettings';
import { DownloadDeleteEffects } from '../../util/downloadDeleteEffects';
import { onBackgroundCachePolicyChanged } from '../../services/BackgroundCache';
import { logChatNavFailure, navigateToChat } from '../../util/chatNav';
import { getChatStore } from '../../tdkit/Globals';
import { ChatEntry } from '../../store/ChatEntry';
import { buildDownloadViewerSet, DownloadViewerSet } from '../../util/downloadViewerSet';
import { openLocalFile } from '../../util/openLocalFile';
import { str } from '../../util/strings';
import {
  accentSoft, COLOR_ON_PRIMARY, COLOR_PAGE_BG, COLOR_PRIMARY, COLOR_SURFACE,
  COLOR_TEXT_PRIMARY, COLOR_TEXT_SECONDARY
} from '../../util/theme';
import {
  copyDownloadCenterItem, DC_KIND_PHOTO, DC_KIND_VIDEO, DC_SORT_SIZE, DC_SORT_TIME, DC_SOURCE_MANAGER,
  DC_STATE_COMPLETE, DC_STATE_DOWNLOADING, DC_TABS, DownloadCenterItem, displayNameOf, downloadCenterItemId,
  filterDownloadCenterItems, groupDownloadCenterItems
} from '../../util/downloadCenterModel';
import { cachedMessageThumb } from '../../util/downloadCenterThumbStore';
import { thumbPathFor } from '../../util/mediaThumbChannel';
import { dcKindLabel } from '../../util/downloadCenterLabels';
import { ForwardSheet } from '../chat/ForwardSheet';
import {
  buildDownloadCenterRows, DC_ACTION_ALLOW_CELLULAR, DC_ACTION_CANCEL, DC_ACTION_DELETE,
  DC_ACTION_FORWARD, DC_ACTION_JUMP, DC_ACTION_MORE, DC_ACTION_OPEN, DC_ACTION_PAUSE,
  DC_ACTION_RESUME, DC_ACTION_RETRY, DC_ACTION_SAVE, DC_ACTION_SELECT, DcRow, DcRowOptions,
  dcRowId, dcRowLayout
} from '../../util/downloadCenterRows';
import { DcRowVM } from '../../util/downloadCenterRowVM';
import { shouldTopUp } from '../../util/downloadCenterPaging';
import { DeferredRemoval } from '../../util/deferredRemoval';
import { logE, logI } from '../../util/log';

// 下载中心 · 群缓存保护版：
// 实色背景覆盖全局壁纸；顶部集成搜索 + 下载选项菜单；搜索态收起存储卡片但保留 7 个分类页签；
// 23vp 顶部存储卡片集成「永不清除」例外群入口与 fail-safe 保护态；
// 清理缓存带快照版本复核与结果抽屉；单条操作统一走底部抽屉；批量删除跳过受保护群但仍可批量存本地。

const PAGE_INSET: number = 16;
const PILL_BAR_HEIGHT: number = 48;
const LIST_END_SPACE: number = 32;
const BATCH_BAR_SPACE: number = 128;
const UNDO_BAR_SPACE: number = 56;
const UNDO_BAR_FILL: string = '#EB2C2C2E';
const UNDO_ACTION_COLOR: string = '#7CC4FF';

@Builder
export function DownloadCenterPageBuilder(): void {
  DownloadCenterPage();
}

@Component
export struct DownloadCenterPage {
  private edgeBlur: ScrollEdgeBlurBinder = new ScrollEdgeBlurBinder();
  @StorageProp(KEY_EDGE_BLUR_ON) private edgeBlurOn: boolean = EDGE_BLUR_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_TOP_ON) private edgeBlurTopOn: boolean = EDGE_BLUR_TOP_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_BOTTOM_ON) private edgeBlurBottomOn: boolean = EDGE_BLUR_BOTTOM_ON_DEFAULT;
  @StorageProp(KEY_EDGE_BLUR_OTHER_TOP) private edgeBlurOtherTop: string = EDGE_BLUR_FOLLOW;
  @StorageProp(KEY_EDGE_BLUR_OTHER_BOTTOM) private edgeBlurOtherBottom: string = EDGE_BLUR_FOLLOW;
  @StorageProp('bottomSafeHeight') private bottomSafe: number = 0;
  @StorageProp(KEY_CACHE_LIMIT) private cacheLimit: number = CACHE_LIMIT_DEFAULT;
  @StorageProp(KEY_CURRENT_NETWORK_TYPE) private networkType: string = '';
  @StorageLink(KEY_BG_CACHE_WIFI_ONLY) private wifiOnly: boolean = true;

  @State private searching: boolean = false;
  @State private query: string = '';
  @State private currentTab: number = 0;
  @State private loading: boolean = true;
  @State private loadingMore: boolean = false;
  @State private tabLoadFailed: boolean[] = DC_TABS.map((_t: string): boolean => false);
  @State private batch: boolean = false;
  @State private selectedCount: number = 0;
  @State private selectedProtectedCount: number = 0;
  @State private selectedDeletableCount: number = 0;
  @State private selectedSavableCount: number = 0;
  @State private cacheBytes: number = -1;
  @State private localBytes: number = 0;
  @State private freeBytes: number = -1;
  @State private clearing: boolean = false;
  @State private protectedCount: number = 0;
  @State private protectedPreview: ProtectedGroupRecord[] = [];
  @State private protectedLoadError: boolean = false;

  // 底部抽屉状态
  @State private optionsSheetOpen: boolean = false;
  @State private clearConfirmOpen: boolean = false;
  @State private clearScopeChanged: boolean = false;
  @State private clearResultOpen: boolean = false;
  @State private clearResultFreed: number = 0;
  @State private clearResultKnown: boolean = true;
  @State private itemSheetId: string = '';
  @State private cellularItemId: string = '';
  @State private conflictFileName: string = '';
  @State private conflictGroupId: number = 0;
  @State private conflictGroupTitle: string = '';
  @State private batchConfirmOpen: boolean = false;
  @State private batchConfirmComplete: number = 0;
  @State private batchConfirmActive: number = 0;
  @State private batchConfirmSkipped: number = 0;

  @State private forwardSheetOpen: boolean = false;
  @State private forwardChatId: number = 0;
  @State private forwardMessageIds: number[] = [];
  @State private forwardSourceTitle: string = '';
  @State private viewportHeight: number = 0;
  @State private sortMode: string = DC_SORT_TIME;
  @State private undoMessage: string = '';
  @State private tabItemCounts: number[] = DC_TABS.map((_t: string): number => 0);

  private clearSnapshotVersion: number = -1;
  private items: DownloadCenterItem[] = [];
  private selected: Set<string> = new Set<string>();
  private busy: Set<string> = new Set<string>();
  private dirtyTabs: Set<number> = new Set<number>();
  private navStack: NavPathStack | undefined = undefined;
  private tabsController: TabsController = new TabsController();
  private scroller: Scroller = new Scroller();
  private pillScroller: Scroller = new Scroller();
  private pillXs: number[] = DC_TABS.map((_t: string): number => 0);
  private pillWs: number[] = DC_TABS.map((_t: string): number => 0);
  private pillViewportWidth: number = 0;
  private sources: KeyedListDataSource<DcRowVM>[] =
    DC_TABS.map((t: string): KeyedListDataSource<DcRowVM> => new KeyedListDataSource<DcRowVM>(`dc-${t}`));
  private rowModels: Map<string, DcRowVM>[] =
    DC_TABS.map((_t: string): Map<string, DcRowVM> => new Map<string, DcRowVM>());
  private removal: DeferredRemoval = new DeferredRemoval((): void => { this.onRemovalChanged(); });
  private deleteEffects: DownloadDeleteEffects = new DownloadDeleteEffects();
  private store: DownloadCenterStore = new DownloadCenterStore((): void => { this.onStoreChanged(); });
  private unsubProtected: (() => void) | null = null;
  private visitedExternalPage: boolean = false;
  private forwardBackHandler: (() => boolean) | null = null;
  private readonly countFlip: NumericTextTransition =
    new NumericTextTransition({ flipDirection: FlipDirection.UP, enableBlur: false });

  aboutToAppear(): void {
    initVideoPosterStore(this.ctx().cacheDir);
    this.unsubProtected = subscribeProtectedChats((): void => { this.syncProtectedState(); });
    ensureProtectedChats(this.ctx()).then((): void => { this.syncProtectedState(); });
    this.syncProtectedState();
    this.store.load(this.ctx());
  }

  aboutToDisappear(): void {
    this.unsubProtected?.();
    this.unsubProtected = null;
    this.deleteEffects.flush();
    this.removal.flush();
    this.store.dispose();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private syncProtectedState(): void {
    const st = protectedChatsState();
    this.protectedLoadError = st === 'error';
    const list: ProtectedGroupRecord[] = protectedGroups();
    this.protectedCount = list.length;
    this.protectedPreview = list.slice(0, 3);
    if (this.clearConfirmOpen && this.clearSnapshotVersion >= 0 &&
      protectedChatsVersion() !== this.clearSnapshotVersion) {
      this.clearScopeChanged = true;
    }
    this.recomputeSelectionStats();
  }

  private onPageShown(): void {
    this.syncProtectedState();
    if (!this.visitedExternalPage) {
      return;
    }
    this.visitedExternalPage = false;
    this.store.refreshAfterStorageVisit(this.ctx());
  }

  private openRouterPage(url: string, params?: Record<string, Object>): void {
    if (this.clearing) { return; }
    this.deleteEffects.flush();
    this.removal.flush();
    this.visitedExternalPage = true;
    this.getUIContext().getRouter().pushUrl(params !== undefined ? { url, params } : { url })
      .catch((e: Error): void => {
        this.visitedExternalPage = false;
        logE(`DownloadCenter.openRouterPage(${url}) failed: ${e.message}`);
      });
  }

  private openStorageUsage(): void {
    this.optionsSheetOpen = false;
    this.openRouterPage('pages/main/StorageUsagePage');
  }

  private openProtectedGroups(): void {
    this.optionsSheetOpen = false;
    this.clearConfirmOpen = false;
    this.openRouterPage('pages/main/ProtectedGroupsPage');
  }

  private openGroupDetail(chatId: number, fallbackTitle: string): void {
    this.itemSheetId = '';
    this.conflictGroupId = 0;
    const store = getChatStore();
    const selfId: number = store.selfUserId();
    const entry: ChatEntry | undefined = store.entryOf(chatId);
    const saved = protectedGroupById(chatId);
    const isSaved: boolean = (entry !== undefined && entry.isSavedMessages) ||
      (saved !== undefined && saved.isSavedMessages === true) || (selfId > 0 && chatId === selfId);
    const params: Record<string, Object> = {};
    params['chatId'] = chatId;
    params['title'] = isSaved ? str('cl_saved_messages') : (entry?.title ?? saved?.title ?? fallbackTitle);
    params['avatarPath'] = isSaved ? '' : (entry?.avatarPath ?? saved?.avatarPath ?? '');
    params['memberCount'] = isSaved ? 0 : (store.supergroupMemberCount(chatId) || saved?.memberCount || 0);
    params['isArchived'] = entry !== undefined ? store.isArchived(chatId) : (saved?.isArchived ?? false);
    params['isChannel'] = !isSaved && (entry !== undefined ? entry.kind === 'channel' : (saved?.isChannel === true));
    params['isPrivate'] = isSaved || (entry !== undefined ? entry.kind === 'private' : (saved?.isPrivate === true));
    params['isSavedMessages'] = isSaved;
    this.openRouterPage('pages/main/GroupCacheDetailPage', params);
  }

  // —— 数据 ——

  private onStoreChanged(): void {
    this.items = this.store.items();
    this.tabLoadFailed = DC_TABS.map((tab: string): boolean => this.store.hasListErrorForTab(tab));
    this.loading = this.store.loading;
    this.loadingMore = this.store.loadingMore;
    this.cacheBytes = this.store.totalCacheBytes;
    this.localBytes = this.store.savedBytes;
    this.freeBytes = this.store.freeBytes;
    this.removal.forgetMissing(new Set<string>(this.items.map((it: DownloadCenterItem): string => downloadCenterItemId(it))));
    this.pruneSelection();
    this.syncVisibleTabs();
    this.maybeTopUp();
  }

  private onRemovalChanged(): void {
    this.undoMessage = this.removal.message();
    this.markAllDirty();
    this.syncVisibleTabs();
  }

  private visibleItems(): DownloadCenterItem[] {
    return this.items.filter((it: DownloadCenterItem): boolean => !this.removal.isHidden(downloadCenterItemId(it)));
  }

  private rowOptions(): DcRowOptions {
    return {
      batch: this.batch, selectedIds: this.selected, sort: this.sortMode,
      collapseUnsourced: false, unsourcedExpanded: false
    };
  }

  private syncVisibleTabs(): void {
    const base: DownloadCenterItem[] = this.visibleItems();
    const counts: number[] = this.tabItemCounts.slice();
    for (let i = 0; i < DC_TABS.length; i++) {
      if (Math.abs(i - this.currentTab) <= 1) {
        this.syncTab(i, base, counts);
        this.dirtyTabs.delete(i);
      } else {
        this.dirtyTabs.add(i);
      }
    }
    this.tabItemCounts = counts;
  }

  private syncDirtyNeighbors(): void {
    const base: DownloadCenterItem[] = this.visibleItems();
    const counts: number[] = this.tabItemCounts.slice();
    let changed: boolean = false;
    for (let i = Math.max(0, this.currentTab - 1); i <= Math.min(DC_TABS.length - 1, this.currentTab + 1); i++) {
      if (this.dirtyTabs.has(i)) {
        this.syncTab(i, base, counts);
        this.dirtyTabs.delete(i);
        changed = true;
      }
    }
    if (changed) {
      this.tabItemCounts = counts;
    }
  }

  private syncTab(i: number, base: DownloadCenterItem[], counts: number[]): void {
    const filtered: DownloadCenterItem[] = filterDownloadCenterItems(base, DC_TABS[i], this.query);
    const rows: DcRow[] = buildDownloadCenterRows(groupDownloadCenterItems(filtered, this.sortMode), this.rowOptions());
    const prev: Map<string, DcRowVM> = this.rowModels[i];
    const next: Map<string, DcRowVM> = new Map<string, DcRowVM>();
    const models: DcRowVM[] = [];
    const ids: string[] = [];
    const keys: string[] = [];
    for (const r of rows) {
      const id: string = dcRowId(r);
      const layout: string = dcRowLayout(r);
      const known: DcRowVM | undefined = prev.get(id);
      const vm: DcRowVM = known !== undefined && known.layout === layout ? known : new DcRowVM(id, layout);
      vm.apply(r);
      next.set(id, vm);
      models.push(vm);
      ids.push(id);
      keys.push(`${id}|${layout}`);
    }
    this.rowModels[i] = next;
    this.sources[i].update(models, ids, keys);
    counts[i] = filtered.length;
  }

  private markAllDirty(): void {
    for (let i = 0; i < DC_TABS.length; i++) {
      this.dirtyTabs.add(i);
    }
  }

  private findItem(id: string): DownloadCenterItem | undefined {
    return this.items.find((it: DownloadCenterItem): boolean => downloadCenterItemId(it) === id);
  }

  // —— 搜索、分页、排序 ——

  private toggleSearch(): void {
    if (this.searching) {
      this.searching = false;
      if (this.query !== '') {
        this.onQueryChanged('');
      }
    } else {
      this.searching = true;
    }
  }

  private maybeTopUp(): void {
    if (shouldTopUp(this.tabItemCounts[this.currentTab], this.store.hasMore(),
      this.store.loading || this.store.loadingMore)) {
      this.store.loadMore(this.ctx());
    }
  }

  private onListEnd(): void {
    if (this.store.hasMore()) {
      this.store.loadMore(this.ctx());
    }
  }

  private onQueryChanged(value: string): void {
    this.deleteEffects.flush();
    this.query = value;
    if (value.trim() !== '') {
      this.store.loadAll(this.ctx());
    }
    this.markAllDirty();
    this.syncVisibleTabs();
  }

  private selectSortMode(mode: string): void {
    this.optionsSheetOpen = false;
    if (this.sortMode === mode) { return; }
    this.sortMode = mode;
    if (this.sortMode === DC_SORT_SIZE) {
      this.store.loadAll(this.ctx());
    }
    this.markAllDirty();
    this.syncVisibleTabs();
  }

  private toggleSort(): void {
    this.selectSortMode(this.sortMode === DC_SORT_SIZE ? DC_SORT_TIME : DC_SORT_SIZE);
  }

  private setWifiOnly(on: boolean): void {
    setBoolean(KEY_BG_CACHE_WIFI_ONLY, on);
    onBackgroundCachePolicyChanged();
  }

  // —— 页签 ——

  private pickTab(index: number): void {
    if (index !== this.currentTab) {
      this.tabsController.changeIndex(index);
    }
  }

  private onTabChanged(index: number): void {
    this.deleteEffects.flush();
    this.currentTab = index;
    this.syncDirtyNeighbors();
    this.maybeTopUp();
    const x: number = this.pillXs[index];
    const w: number = this.pillWs[index];
    if (w > 0 && this.pillViewportWidth > 0) {
      this.pillScroller.scrollTo({
        xOffset: Math.max(0, x + w / 2 - this.pillViewportWidth / 2), yOffset: 0,
        animation: { duration: 250, curve: Curve.EaseOut }
      });
    }
  }

  // —— 批量选择 ——

  private toggleBatch(): void {
    this.optionsSheetOpen = false;
    this.batch = !this.batch;
    this.setSelection(new Set<string>());
  }

  private handleBackPressed(): boolean {
    if (this.forwardSheetOpen) {
      if (this.forwardBackHandler !== null && this.forwardBackHandler()) {
        return true;
      }
      this.forwardSheetOpen = false;
      return true;
    }
    if (this.clearResultOpen) { this.clearResultOpen = false; return true; }
    if (this.clearConfirmOpen) { if (!this.clearing) { this.clearConfirmOpen = false; } return true; }
    if (this.batchConfirmOpen) { this.batchConfirmOpen = false; return true; }
    if (this.conflictGroupId !== 0) { this.conflictGroupId = 0; return true; }
    if (this.cellularItemId !== '') { this.cellularItemId = ''; return true; }
    if (this.itemSheetId !== '') { this.itemSheetId = ''; return true; }
    if (this.optionsSheetOpen) { this.optionsSheetOpen = false; return true; }
    if (this.batch) { this.toggleBatch(); return true; }
    if (this.searching) { this.toggleSearch(); return true; }
    return false;
  }

  private toggleSelect(id: string): void {
    const next: Set<string> = new Set<string>(this.selected);
    if (next.has(id)) { next.delete(id); } else { next.add(id); }
    this.setSelection(next);
  }

  private setSelection(next: Set<string>): void {
    this.selected = next;
    this.recomputeSelectionStats();
    this.markAllDirty();
    this.syncVisibleTabs();
  }

  private recomputeSelectionStats(): void {
    this.selectedCount = this.selected.size;
    let protectedN: number = 0;
    let deletableN: number = 0;
    let savableN: number = 0;
    const ready: boolean = canDestructiveCacheActionProceed();
    for (const it of this.items) {
      const id: string = downloadCenterItemId(it);
      if (!this.selected.has(id)) { continue; }
      if (it.state === DC_STATE_COMPLETE && it.path !== '' && !it.savedLocal) {
        savableN++;
      }
      if (!ready || this.store.isItemProtected(it)) {
        protectedN++;
      } else {
        deletableN++;
      }
    }
    this.selectedProtectedCount = protectedN;
    this.selectedDeletableCount = deletableN;
    this.selectedSavableCount = savableN;
  }

  private tabItemIds(): string[] {
    return filterDownloadCenterItems(this.visibleItems(), DC_TABS[this.currentTab], this.query)
      .map((it: DownloadCenterItem): string => downloadCenterItemId(it));
  }

  private allSelectedInTab(): boolean {
    const ids: string[] = this.tabItemIds();
    return ids.length > 0 && ids.every((id: string): boolean => this.selected.has(id));
  }

  private toggleSelectAll(): void {
    const next = new Set<string>(this.selected);
    const ids: string[] = this.tabItemIds();
    if (this.allSelectedInTab()) {
      for (const id of ids) { next.delete(id); }
    } else {
      for (const id of ids) { next.add(id); }
    }
    this.setSelection(next);
  }

  private pruneSelection(): void {
    if (this.selected.size === 0) {
      return;
    }
    const next: Set<string> = new Set<string>();
    for (const it of this.items) {
      const id: string = downloadCenterItemId(it);
      if (this.selected.has(id)) {
        next.add(id);
      }
    }
    this.selected = next;
    this.recomputeSelectionStats();
  }

  private selectedItems(): DownloadCenterItem[] {
    return this.items.filter((it: DownloadCenterItem): boolean => this.selected.has(downloadCenterItemId(it)));
  }

  private batchSave(): void {
    this.store.saveBatchToLocal(this.ctx(), this.selectedItems()).then((n: number): void => {
      if (n > 0) {
        showToast(str('dc_saved_n', n), 1800);
      }
      this.setSelection(new Set<string>());
    }).catch((e: Object): void => { this.reportFailure('batchSave', e); });
  }

  private askBatchDelete(): void {
    if (!canDestructiveCacheActionProceed()) {
      showToast(str('pg_card_error_banner'), 2000);
      return;
    }
    const picked: DownloadCenterItem[] = this.selectedItems();
    let completeN: number = 0;
    let activeN: number = 0;
    let skippedN: number = 0;
    for (const it of picked) {
      if (this.store.isItemProtected(it)) {
        skippedN++;
      } else if (it.state === DC_STATE_COMPLETE) {
        completeN++;
      } else {
        activeN++;
      }
    }
    if (completeN + activeN === 0) {
      return;
    }
    this.batchConfirmComplete = completeN;
    this.batchConfirmActive = activeN;
    this.batchConfirmSkipped = skippedN;
    this.batchConfirmOpen = true;
  }

  private confirmBatchDelete(): void {
    this.batchConfirmOpen = false;
    const picked: DownloadCenterItem[] = this.selectedItems()
      .filter((it: DownloadCenterItem): boolean => !this.store.isItemProtected(it));
    if (picked.length === 0) {
      return;
    }
    this.setSelection(new Set<string>());
    this.deferRemoval(picked, str('dc_deleted_n', picked.length),
      (): Promise<void> => this.store.deleteBatch(picked).then((_n: number): void => {}));
  }

  private deferRemoval(items: DownloadCenterItem[], message: string, run: () => Promise<void>): void {
    const ids: string[] = items.map((it: DownloadCenterItem): string => downloadCenterItemId(it));
    this.deleteEffects.start(this.currentTab, ids,
      powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 550) > 0, (): void => {
        this.getUIContext().animateTo({
          duration: powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180), curve: Curve.EaseOut
        }, (): void => {
          this.removal.schedule({
            ids: ids,
            message: message,
            commit: (): void => {
              run().catch((e: Object): void => {
                this.removal.restore(ids);
                this.reportFailure('remove', e);
              });
            }
          });
        });
      });
  }

  // —— 行操作 ——

  private onRowTap(itemId: string): void {
    if (this.deleteEffects.isPending(itemId)) { return; }
    const it: DownloadCenterItem | undefined = this.findItem(itemId);
    if (it === undefined) { return; }
    if (this.batch) {
      this.toggleSelect(itemId);
    } else {
      this.openItem(it);
    }
  }

  private onRowAction(itemId: string, action: string): void {
    if (this.deleteEffects.isPending(itemId)) { return; }
    const it: DownloadCenterItem | undefined = this.findItem(itemId);
    if (it === undefined) { return; }
    if (action === DC_ACTION_MORE) {
      this.itemSheetId = itemId;
      return;
    }
    if (action === DC_ACTION_SELECT) {
      this.toggleSelect(itemId);
      return;
    }
    if (action === DC_ACTION_ALLOW_CELLULAR) {
      this.cellularItemId = itemId;
      return;
    }
    if (action === DC_ACTION_OPEN) {
      this.openItem(it);
      return;
    }
    if (action === DC_ACTION_JUMP) {
      this.jumpToMessage(it);
      return;
    }
    if (action === DC_ACTION_FORWARD) {
      this.openForward(it);
      return;
    }
    if (action === DC_ACTION_CANCEL || action === DC_ACTION_DELETE) {
      this.attemptSingleDeleteOrCancel(it);
      return;
    }
    this.dispatchBusyAction(itemId, it, action);
  }

  private attemptSingleDeleteOrCancel(it: DownloadCenterItem): void {
    if (!canDestructiveCacheActionProceed()) {
      showToast(str('pg_card_error_banner'), 2000);
      return;
    }
    const otherProtectedId: number = this.store.otherProtectedSourceOf(it);
    if (otherProtectedId !== 0) {
      const entry = getChatStore().entryOf(otherProtectedId);
      const saved = protectedGroupById(otherProtectedId);
      this.conflictFileName = this.itemTitle(it);
      this.conflictGroupId = otherProtectedId;
      this.conflictGroupTitle = entry?.title ?? saved?.title ?? '';
      return;
    }
    if (this.store.isItemProtected(it)) {
      this.openGroupDetail(it.chatId, it.session);
      return;
    }
    if (it.state !== DC_STATE_COMPLETE) {
      this.deferRemoval([it], str('dc_cancelled', this.itemTitle(it)), (): Promise<void> => this.store.cancel(it));
    } else {
      this.deferRemoval([it], it.savedLocal ? str('dc_cache_deleted_keep_local') : str('dc_cache_deleted'),
        (): Promise<void> => this.store.deleteCache(it));
    }
  }

  private quickProtectItemGroup(it: DownloadCenterItem): void {
    this.itemSheetId = '';
    if (it.chatId === 0) { return; }
    const store = getChatStore();
    const selfId: number = store.selfUserId();
    const entry = store.entryOf(it.chatId);
    const isSaved: boolean = (entry !== undefined && entry.isSavedMessages) || (selfId > 0 && it.chatId === selfId);
    const title: string = isSaved
      ? str('cl_saved_messages') : (entry?.title ?? (it.session !== '' ? it.session : str('storage_untitled_chat')));
    addProtectedGroupsPersistent(this.ctx(), [{
      chatId: it.chatId,
      title,
      avatarPath: isSaved ? '' : (entry?.avatarPath ?? ''),
      memberCount: isSaved ? 0 : store.supergroupMemberCount(it.chatId),
      isArchived: entry !== undefined ? store.isArchived(it.chatId) : false,
      isChannel: !isSaved && entry !== undefined && entry.kind === 'channel',
      isPrivate: isSaved || (entry !== undefined && entry.kind === 'private'),
      isSavedMessages: isSaved,
      addedAt: Date.now()
    }]).then((ok: boolean): void => {
      showToast(ok ? str('pg_quick_enabled_toast', title) : str('dc_action_failed'), 1800);
    }).catch((_e: Object): void => {
      showToast(str('dc_action_failed'), 1800);
    });
  }

  private canProtectSourceGroup(it: DownloadCenterItem): boolean {
    if (it.chatId === 0) { return false; }
    const entry = getChatStore().entryOf(it.chatId);
    return entry !== undefined && isEligibleProtectedGroupKind(entry.kind);
  }

  private openForward(it: DownloadCenterItem): void {
    if (it.chatId !== 0 && it.messageId > 0) {
      this.forwardChatId = it.chatId;
      this.forwardMessageIds = [it.messageId];
      this.forwardSourceTitle = getChatStore().entryOf(it.chatId)?.title ?? '';
      this.forwardSheetOpen = true;
    }
  }

  private dispatchBusyAction(itemId: string, it: DownloadCenterItem, action: string): void {
    const key: string = `${itemId}|${action}`;
    if (this.busy.has(key)) { return; }
    this.busy.add(key);
    this.runAction(it, action).catch((e: Object): void => {
      this.reportFailure(action, e);
    }).finally((): void => { this.busy.delete(key); });
  }

  private runAction(it: DownloadCenterItem, action: string): Promise<void> {
    if (action === DC_ACTION_PAUSE) { return this.store.pause(it); }
    if (action === DC_ACTION_RESUME || action === DC_ACTION_RETRY) { return this.store.resume(this.ctx(), it); }
    if (action === DC_ACTION_ALLOW_CELLULAR) { return this.store.allowCellular(this.ctx(), it); }
    if (action === DC_ACTION_SAVE) {
      return this.store.saveToLocal(this.ctx(), it).then((saved: boolean): void => {
        if (saved) { showToast(str('dc_saved_n', 1), 1600); }
      });
    }
    return Promise.resolve();
  }

  private jumpToMessage(it: DownloadCenterItem): void {
    if (it.chatId === 0 || it.messageId === 0) { return; }
    const params: Record<string, Object> = { 'chatId': it.chatId, 'jumpTo': it.messageId };
    navigateToChat(params).catch(logChatNavFailure);
  }

  private reportFailure(action: string, e: Object): void {
    logE(`DownloadCenter.${action} failed: ${JSON.stringify(e)}`);
    showToast(str('dc_action_failed'), 1800);
  }

  private itemTitle(it: DownloadCenterItem): string {
    const named: string = displayNameOf(it.name, it.source);
    return named !== '' ? named : dcKindLabel(it.kind);
  }

  private toggleAll(pauseAll: boolean): void {
    this.store.toggleAll(this.ctx(), pauseAll).catch((e: Object): void => { this.reportFailure('toggleAll', e); });
  }

  // —— 清理缓存（含快照版本校验 + 完成抽屉） ——

  private askClearCache(): void {
    if (!canDestructiveCacheActionProceed()) {
      showToast(str('pg_card_error_banner'), 2000);
      return;
    }
    this.clearSnapshotVersion = protectedChatsVersion();
    this.clearScopeChanged = false;
    this.clearConfirmOpen = true;
  }

  private reverifyClearScope(): void {
    this.syncProtectedState();
    this.clearSnapshotVersion = protectedChatsVersion();
    this.clearScopeChanged = false;
  }

  private executeClearCache(): void {
    if (this.clearing) { return; }
    if (protectedChatsVersion() !== this.clearSnapshotVersion) {
      this.clearScopeChanged = true;
      return;
    }
    this.clearing = true;
    this.store.clearAllCache(this.ctx()).then((freed: number): void => {
      this.clearConfirmOpen = false;
      this.clearResultFreed = Math.max(0, freed);
      this.clearResultKnown = Number.isFinite(freed) && freed >= 0;
      this.clearResultOpen = true;
    }).catch((e: Object): void => {
      this.clearConfirmOpen = false;
      this.reportFailure('clearCache', e);
    }).finally((): void => {
      this.clearing = false;
    });
  }

  private openItem(it: DownloadCenterItem): void {
    logI(`[DC] open kind=${it.kind} state=${it.state} source=${it.source} path=${it.path !== ''} ` +
      `file=${it.fileId} stack=${this.navStack !== undefined}`);
    if (it.state === DC_STATE_COMPLETE && it.path !== '') {
      if ((it.kind === DC_KIND_PHOTO || it.kind === DC_KIND_VIDEO) && this.pushViewer(it)) {
        return;
      }
      openLocalFile(this.ctx(), it.path, it.mimeType).then((ok: boolean): void => {
        if (!ok) {
          showToast(str('media_file_unavailable'), 1800);
        }
      });
      return;
    }
    if (it.fileId === 0) { return; }
    if (it.kind === DC_KIND_VIDEO) {
      if (it.source !== DC_SOURCE_MANAGER || it.state !== DC_STATE_DOWNLOADING) {
        this.store.resume(this.ctx(), it).catch((e: Object): void => { this.reportFailure('resume', e); });
      }
      if (it.size > 0) {
        this.pushViewer(it);
      }
      return;
    }
    this.store.resume(this.ctx(), it).catch((e: Object): void => { this.reportFailure('resume', e); });
  }

  private pushViewer(it: DownloadCenterItem): boolean {
    const stack: NavPathStack | undefined = this.navStack;
    if (stack === undefined) {
      logE('[DC] viewer: navStack missing');
      return false;
    }
    const set: DownloadViewerSet | null =
      buildDownloadViewerSet(this.visibleItems(), it, DC_TABS[this.currentTab], this.query, this.sortMode);
    if (set === null) { return false; }
    const viewerItems: DownloadCenterItem[] = set.items.map((item: DownloadCenterItem): DownloadCenterItem => {
      const next: DownloadCenterItem = copyDownloadCenterItem(item);
      const cached = item.chatId !== 0 && item.messageId !== 0
        ? cachedMessageThumb(item.chatId, item.messageId, item.fileId) : undefined;
      if (cached !== undefined) {
        if ((next.thumbFileId ?? 0) === 0 && cached.thumbFileId > 0) { next.thumbFileId = cached.thumbFileId; }
        if ((next.thumbPath ?? '') === '' && cached.thumbPath !== '') { next.thumbPath = cached.thumbPath; }
        if ((next.miniThumb ?? '') === '' && cached.miniThumb !== '') { next.miniThumb = cached.miniThumb; }
      }
      const tid: number = next.thumbFileId ?? 0;
      if ((next.thumbPath ?? '') === '' && tid > 0) {
        const knownPath: string = thumbPathFor(tid);
        if (knownPath !== '') { next.thumbPath = knownPath; }
      }
      return next;
    });
    const param: Record<string, Object> = { 'items': viewerItems, 'startIndex': set.startIndex };
    stack.pushPathByName('DownloadPreviewPage', param);
    return true;
  }

  private listEndSpace(): number {
    return (this.batch ? BATCH_BAR_SPACE : LIST_END_SPACE) + (this.undoMessage !== '' ? UNDO_BAR_SPACE : 0) +
      this.bottomSafe;
  }

  private animateCount(): boolean {
    return powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 180) > 0;
  }

  build() {
    HdsSubDestination({
      title: $r('app.string.dc_title'),
      pageBackground: COLOR_PAGE_BG,
      scroller: this.scroller,
      secondaryActionIcon: this.batch ? ''
        : (this.searching ? $r('sys.symbol.xmark') : $r('sys.symbol.magnifyingglass')),
      secondaryActionLabel: this.searching ? $r('app.string.cancel') : $r('app.string.settings_search'),
      onSecondaryAction: (): void => { this.toggleSearch(); },
      actionIcon: this.batch ? $r('sys.symbol.checkmark') : $r('sys.symbol.dot_grid_1x2'),
      actionLabel: this.batch ? $r('app.string.dc_batch_done') : $r('app.string.dc_options_title'),
      onAction: (): void => {
        if (this.batch) { this.toggleBatch(); } else { this.optionsSheetOpen = true; }
      },
      onBackPressed: (): boolean => this.handleBackPressed(),
      onNavStack: (stack: NavPathStack): void => { this.navStack = stack; },
      onShown: (): void => { this.onPageShown(); },
      onRouteParams: (param: Object | undefined): void => {
        if (param === undefined || param === null) { return; }
        const q = (param as Record<string, Object>)['query'];
        if (typeof q === 'string' && q !== '') {
          this.searching = true;
          this.onQueryChanged(q as string);
        }
      }
    }) {
      Stack({ alignContent: Alignment.Bottom }) {
        Scroll(this.scroller) {
          Column() {
            if (!this.searching) {
              Column() {
                DownloadCenterStorageCard({
                  cacheBytes: this.cacheBytes,
                  localBytes: this.localBytes,
                  freeBytes: this.freeBytes,
                  ordinaryLimit: this.cacheLimit,
                  clearing: this.clearing,
                  protectedCount: this.protectedCount,
                  protectedPreview: this.protectedPreview,
                  protectedLoadError: this.protectedLoadError,
                  showStorageLink: true,
                  onClear: (): void => { this.askClearCache(); },
                  onOpenStorageUsage: (): void => { this.openStorageUsage(); },
                  onOpenProtectedGroups: (): void => { this.openProtectedGroups(); },
                  onRetryProtected: (): void => {
                    ensureProtectedChats(this.ctx(), true).then((): void => { this.syncProtectedState(); });
                  }
                });
              }
              .width('100%')
              .padding({ left: PAGE_INSET, right: PAGE_INSET, top: 6, bottom: 12 });
            } else {
              Column() {
                Search({ value: this.query, placeholder: $r('app.string.dc_search_hint') })
                  .width('100%')
                  .height(40)
                  .backgroundColor(COLOR_SURFACE)
                  .borderRadius(12)
                  .borderWidth('1px')
                  .borderColor($r('app.color.dc_line'))
                  .placeholderColor(COLOR_TEXT_SECONDARY)
                  .fontColor(COLOR_TEXT_PRIMARY)
                  .textFont({ size: 14.5 })
                  .searchIcon({ size: 16, color: COLOR_TEXT_SECONDARY })
                  .cancelButton({ style: CancelButtonStyle.INPUT })
                  .onChange((value: string): void => { this.onQueryChanged(value); });
              }
              .width('100%')
              .padding({ left: PAGE_INSET, right: PAGE_INSET, top: 4, bottom: 10 });
            }

            this.pillBar();

            Tabs({ controller: this.tabsController, index: this.currentTab }) {
              ForEach(DC_TABS, (_tab: string, i: number) => {
                TabContent() {
                  DownloadCenterList({
                    deleteEffects: this.deleteEffects,
                    listIndex: i,
                    source: this.sources[i],
                    query: this.query,
                    batch: this.batch,
                    loading: this.loading,
                    loadingMore: this.loadingMore,
                    loadFailed: this.tabLoadFailed[i],
                    hasCache: this.cacheBytes > 0,
                    empty: this.tabItemCounts[i] === 0,
                    offline: this.networkType === 'none',
                    endSpace: this.listEndSpace(),
                    onRetry: (): void => { this.store.retryList(this.ctx()); },
                    onOpenStorageUsage: (): void => { this.openStorageUsage(); },
                    onClearSearch: (): void => { this.onQueryChanged(''); },
                    onShowAllTab: (): void => { this.pickTab(0); },
                    onRowTap: (itemId: string): void => { this.onRowTap(itemId); },
                    onRowAction: (itemId: string, action: string): void => { this.onRowAction(itemId, action); },
                    onToggleAll: (pauseAll: boolean): void => { this.toggleAll(pauseAll); },
                    onToggleSort: (): void => { this.toggleSort(); },
                    onListEnd: (): void => { this.onListEnd(); }
                  });
                }
              }, (tab: string): string => tab)
            }
            .barHeight(0)
            .width('100%')
            .height(Math.max(0, this.viewportHeight - PILL_BAR_HEIGHT))
            .onChange((index: number): void => { this.onTabChanged(index); });
          }
          .width('100%')
          .padding({ top: EDGE_OVERLAY_VP });
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .onAreaChange((_old: Area, area: Area): void => { this.viewportHeight = area.height as number; })
        .attributeModifier(this.edgeBlur.bind(
          edgeBlurRadiusOf(
            edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop) ||
            edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)
          ),
          this.viewportHeight,
          edgeBlurOtherTopOn(this.edgeBlurOn, this.edgeBlurTopOn, this.edgeBlurOtherTop),
          edgeBlurOtherBottomOn(this.edgeBlurOn, this.edgeBlurBottomOn, this.edgeBlurOtherBottom)
        ));

        if (this.undoMessage !== '' || this.batch) {
          Column({ space: 8 }) {
            if (this.undoMessage !== '') {
              this.undoBar();
            }
            if (this.batch) {
              this.batchBar();
            }
          }
          .width('100%')
          .padding({ left: PAGE_INSET, right: PAGE_INSET, bottom: 16 + this.bottomSafe })
          .hitTestBehavior(HitTestMode.Transparent);
        }

        if (this.optionsSheetOpen) {
          DownloadOptionsSheet({
            wifiOnly: this.wifiOnly,
            protectedCount: this.protectedCount,
            sortMode: this.sortMode,
            onDismiss: (): void => { this.optionsSheetOpen = false; },
            onBatchSelect: (): void => { this.toggleBatch(); },
            onWifiOnlyChange: (on: boolean): void => { this.setWifiOnly(on); },
            onOpenProtected: (): void => { this.openProtectedGroups(); },
            onOpenStorageUsage: (): void => { this.openStorageUsage(); },
            onSelectSort: (mode: string): void => { this.selectSortMode(mode); }
          });
        }

        if (this.itemSheetId !== '') {
          this.buildItemActionSheet();
        }

        if (this.cellularItemId !== '') {
          this.buildCellularOnceSheet();
        }

        if (this.conflictGroupId !== 0) {
          MultiSourceConflictSheet({
            fileName: this.conflictFileName,
            otherGroupTitle: this.conflictGroupTitle,
            onDismiss: (): void => { this.conflictGroupId = 0; },
            onManageGroup: (): void => {
              this.openGroupDetail(this.conflictGroupId, this.conflictGroupTitle);
            }
          });
        }

        if (this.batchConfirmOpen) {
          BatchDeleteConfirmSheet({
            completeCount: this.batchConfirmComplete,
            activeCount: this.batchConfirmActive,
            skippedProtectedCount: this.batchConfirmSkipped,
            onDismiss: (): void => { this.batchConfirmOpen = false; },
            onConfirm: (): void => { this.confirmBatchDelete(); }
          });
        }

        if (this.clearConfirmOpen) {
          ClearCacheConfirmSheet({
            protectedCount: this.protectedCount,
            showLocalKeep: true,
            scopeChanged: this.clearScopeChanged,
            busy: this.clearing,
            onDismiss: (): void => { this.clearConfirmOpen = false; },
            onOpenProtected: (): void => { this.openProtectedGroups(); },
            onReverify: (): void => { this.reverifyClearScope(); },
            onConfirm: (): void => { this.executeClearCache(); }
          });
        }

        if (this.clearResultOpen) {
          ClearCacheResultSheet({
            freedBytes: this.clearResultFreed,
            freedKnown: this.clearResultKnown,
            protectedCount: this.protectedCount,
            onDismiss: (): void => { this.clearResultOpen = false; }
          });
        }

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
              navigateToChat(params, 'navbar').catch(logChatNavFailure);
            }
          });
        }
      }
      .width('100%')
      .height('100%');
    }
  }

  @Builder
  private buildItemActionSheet() {
    if (this.findItem(this.itemSheetId) !== undefined) {
      DownloadItemActionSheet({
        fileName: this.itemTitle(this.findItem(this.itemSheetId)!),
        sessionTitle: this.findItem(this.itemSheetId)!.session,
        sizeBytes: this.findItem(this.itemSheetId)!.size,
        state: this.findItem(this.itemSheetId)!.state,
        savedLocal: this.findItem(this.itemSheetId)!.savedLocal,
        canJump: this.findItem(this.itemSheetId)!.chatId !== 0 && this.findItem(this.itemSheetId)!.messageId !== 0,
        canProtectGroup: this.canProtectSourceGroup(this.findItem(this.itemSheetId)!),
        protectedByRule: this.findItem(this.itemSheetId)!.protectedByRule === true,
        otherProtectedChatId: this.findItem(this.itemSheetId)!.otherProtectedChatId ?? 0,
        onDismiss: (): void => { this.itemSheetId = ''; },
        onOpen: (): void => {
          const it = this.findItem(this.itemSheetId);
          this.itemSheetId = '';
          if (it !== undefined) { this.openItem(it); }
        },
        onSaveLocal: (): void => {
          const id = this.itemSheetId;
          const it = this.findItem(id);
          this.itemSheetId = '';
          if (it !== undefined) { this.dispatchBusyAction(id, it, DC_ACTION_SAVE); }
        },
        onPause: (): void => {
          const id = this.itemSheetId;
          const it = this.findItem(id);
          this.itemSheetId = '';
          if (it !== undefined) { this.dispatchBusyAction(id, it, DC_ACTION_PAUSE); }
        },
        onResume: (): void => {
          const id = this.itemSheetId;
          const it = this.findItem(id);
          this.itemSheetId = '';
          if (it !== undefined) { this.dispatchBusyAction(id, it, DC_ACTION_RESUME); }
        },
        onAllowCellular: (): void => {
          const id = this.itemSheetId;
          this.itemSheetId = '';
          this.cellularItemId = id;
        },
        onJump: (): void => {
          const it = this.findItem(this.itemSheetId);
          this.itemSheetId = '';
          if (it !== undefined) { this.jumpToMessage(it); }
        },
        onForward: (): void => {
          const it = this.findItem(this.itemSheetId);
          this.itemSheetId = '';
          if (it !== undefined) { this.openForward(it); }
        },
        onQuickProtect: (): void => {
          const it = this.findItem(this.itemSheetId);
          if (it !== undefined) { this.quickProtectItemGroup(it); }
        },
        onManageProtection: (): void => {
          const it = this.findItem(this.itemSheetId);
          if (it !== undefined) {
            const targetId: number = (it.otherProtectedChatId ?? 0) !== 0 ? (it.otherProtectedChatId ?? 0) : it.chatId;
            this.openGroupDetail(targetId, it.session);
          } else {
            this.itemSheetId = '';
          }
        },
        onDeleteOrCancel: (): void => {
          const it = this.findItem(this.itemSheetId);
          this.itemSheetId = '';
          if (it !== undefined) { this.attemptSingleDeleteOrCancel(it); }
        }
      });
    }
  }

  @Builder
  private buildCellularOnceSheet() {
    if (this.findItem(this.cellularItemId) !== undefined) {
      CellularOnceSheet({
        fileName: this.itemTitle(this.findItem(this.cellularItemId)!),
        sizeBytes: this.findItem(this.cellularItemId)!.size,
        onDismiss: (): void => { this.cellularItemId = ''; },
        onConfirm: (): void => {
          const id = this.cellularItemId;
          const it = this.findItem(id);
          this.cellularItemId = '';
          if (it !== undefined) {
            this.dispatchBusyAction(id, it, DC_ACTION_ALLOW_CELLULAR);
          }
        }
      });
    }
  }

  @Builder
  pillBar() {
    Scroll(this.pillScroller) {
      Row({ space: 8 }) {
        ForEach(DC_TABS, (tab: string, i: number) => {
          Text(dcKindLabel(tab))
            .fontSize(13.5)
            .fontWeight(600)
            .fontColor(this.currentTab === i ? COLOR_ON_PRIMARY : COLOR_TEXT_PRIMARY)
            .backgroundColor(this.currentTab === i ? COLOR_PRIMARY : $r('app.color.dc_chip'))
            .padding({ left: 14, right: 14, top: 7, bottom: 7 })
            .borderRadius(18)
            .onAreaChange((_old: Area, area: Area): void => {
              this.pillXs[i] = area.position.x as number;
              this.pillWs[i] = area.width as number;
            })
            .onClick((): void => { this.pickTab(i); });
        }, (tab: string): string => tab)
      }
      .padding({ left: PAGE_INSET, right: PAGE_INSET, top: 2, bottom: 13 });
    }
    .width('100%')
    .height(PILL_BAR_HEIGHT)
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .onAreaChange((_old: Area, area: Area): void => { this.pillViewportWidth = area.width as number; });
  }

  @Builder
  undoBar() {
    Row({ space: 12 }) {
      Text(this.undoMessage)
        .fontSize(13.5).fontColor(Color.White)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1);
      Text($r('app.string.dc_undo'))
        .fontSize(13.5).fontWeight(600).fontColor(UNDO_ACTION_COLOR)
        .padding({ left: 8, right: 4, top: 4, bottom: 4 })
        .onClick((): void => { this.removal.undo(); });
    }
    .width('100%')
    .padding({ left: 16, right: 12, top: 11, bottom: 11 })
    .backgroundColor(UNDO_BAR_FILL)
    .borderRadius(14)
    .shadow({ radius: 12, color: '#33000000', offsetY: 6 });
  }

  @Builder
  batchBar() {
    Column({ space: 8 }) {
      if (this.selectedProtectedCount > 0) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.checkmark_shield'))
            .fontSize(13).fontColor([$r('app.color.dc_ok')]);
          Text(str('dc_batch_skip_protected_bar', this.selectedProtectedCount))
            .fontSize(12).fontWeight(500).fontColor($r('app.color.dc_ok'))
            .layoutWeight(1);
        }
        .width('100%')
        .padding({ left: 8, right: 8, top: 5, bottom: 5 })
        .backgroundColor($r('app.color.dc_ok_soft'))
        .borderRadius(10);
      }

      Row({ space: 8 }) {
        Text(this.selectedCount > 0 && this.allSelectedInTab()
          ? $r('app.string.dc_deselect_all') : $r('app.string.dc_select_all'))
          .fontSize(13).fontWeight(600).fontColor(COLOR_PRIMARY)
          .onClick((): void => { this.toggleSelectAll(); });

        Row({ space: 2 }) {
          Text(`${this.selectedCount}`)
            .fontSize(13).fontWeight(600).fontColor(COLOR_TEXT_PRIMARY)
            .contentTransition(this.animateCount() ? this.countFlip : undefined);
          Text($r('app.string.dc_selected_suffix'))
            .fontSize(13).fontColor(COLOR_TEXT_SECONDARY);
        }
        .layoutWeight(1);

        Button(this.selectedSavableCount > 0
          ? str('dc_batch_save_n', this.selectedSavableCount) : str('dc_batch_save'))
          .height(34)
          .padding({ left: 12, right: 12 })
          .fontSize(13).fontWeight(600)
          .fontColor(COLOR_PRIMARY)
          .backgroundColor(accentSoft())
          .enabled(this.selectedSavableCount > 0)
          .onClick((): void => { this.batchSave(); });

        Button(this.selectedDeletableCount > 0
          ? str('dc_batch_delete_n', this.selectedDeletableCount) : str('dc_batch_delete'))
          .height(34)
          .padding({ left: 12, right: 12 })
          .fontSize(13).fontWeight(600)
          .fontColor($r('app.color.dc_err'))
          .backgroundColor($r('app.color.dc_err_soft'))
          .enabled(this.selectedDeletableCount > 0)
          .onClick((): void => { this.askBatchDelete(); });
      }
      .width('100%')
      .alignItems(VerticalAlign.Center);
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .backgroundColor(COLOR_SURFACE)
    .borderRadius(18)
    .borderWidth('1px')
    .borderColor($r('app.color.dc_line'))
    .shadow({ radius: 17, color: '#38000000', offsetY: 10 });
  }
}
