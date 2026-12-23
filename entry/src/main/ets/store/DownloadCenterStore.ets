import { common } from '@kit.AbilityKit';
import { fileIo as fs, storageStatistics } from '@kit.CoreFileKit';
import { getChatStore, getTdClient } from '../tdkit/Globals';
import { TdClient } from '../tdkit/TdClient';
import { TdError, TdObject, TdRequest } from '../tdkit/TdTypes';
import { ChatEntry } from './ChatEntry';
import {
  DownloadEntry, DownloadPage, DownloadQuery, defaultDownloadQuery, parseDownloadEntry, removeDownload, searchDownloads,
  setAllDownloadsPaused, setDownloadPaused
} from './DownloadApi';
import {
  CACHE_CLEAR_BLOCKED_ERR, clearCacheAndGetFreedBytes, DetailedStorageUsage, getDetailedStorageUsage
} from './StorageApi';
import {
  cacheRecordFor, cachedMediaRecords, currentCacheSlot, ensureCacheRegistry, forgetCachedMedia, isBackgroundCaching,
  markCachedMediaComplete, pruneUnprotectedCacheRecords, subscribeCachedMedia
} from './CacheRegistry';
import {
  canDestructiveCacheActionProceed, ensureProtectedChats, isCacheFileProtected,
  otherProtectedSourceForFile, protectedChatIdSet, protectedChatIds, protectedChatsState,
  subscribeProtectedChats
} from './ProtectedChatsStore';
import { collectSourceChatIds } from '../util/protectedChatsModel';
import {
  ensureSavedLocalRegistry, isSavedLocal, savedLocalTotalBytes, subscribeSavedLocal
} from './SavedLocalRegistry';
import { CacheRecord } from '../util/cacheRegistryModel';
import {
  afterBackgroundCacheRemoval, allowCellularForBackgroundCache, backgroundCacheWaitReason, registerMediaCache, stopBackgroundCache,
  subscribeBackgroundCache
} from '../services/BackgroundCache';
import {
  acquireTransferKeepAlive, downloadSaveService, releaseTransferKeepAlive
} from '../services/DownloadSaveNotification';
import { subscribeNetworkType } from '../services/NetworkStateService';
import { manualDownloadNotifications } from '../services/ManualDownloadNotifications';
import { KEY_CURRENT_NETWORK_TYPE } from './AppSettings';
import { BG_WAIT_NETWORK, BG_WAIT_WIFI } from '../util/backgroundCacheModel';
import { FileSaveProgress, saveFileToDownloads, saveMediaToGallery } from '../util/mediaSaver';
import { GallerySaveEntry, saveMediaBatchToGallery } from '../util/batchGallerySave';
import {
  copyDownloadCenterItem, DC_KIND_PHOTO, DC_KIND_VIDEO, DC_SOURCE_CACHE, DC_SOURCE_MANAGER,
  DC_STATE_COMPLETE, DC_STATE_DOWNLOADING, DC_STATE_FAILED, DC_STATE_PARTIAL, DC_STATE_PAUSED, DC_STATE_QUEUED,
  DC_TAB_ALL, DownloadCenterItem, kindOfTdContentType, mergeDownloadCenterItems, nextSpeed, refineKindByName,
  SPEED_MIN_INTERVAL_MS, DC_STATE_WAITING_NETWORK, DC_STATE_WAITING_WIFI
} from '../util/downloadCenterModel';
import { applyDoneWatermark, DcSourceWindow, doneWatermark, oldestMtime } from '../util/downloadCenterPaging';
import { logE, logI, logW } from '../util/log';

// 下载中心的数据（2026-09-15；第三版加了速度、排队 / 失败、已存本地、存储占用；第四版分页）。列表有两路来源：
//   · TDLib 下载管理器（searchFileDownloads）——进行中的（含暂停）一次拉全，已完成的每页 100 条续拉；
//   · 缓存记录（store/CacheRegistry）——边看边缓存、点过「后台缓存」的；每页只向 getFile 查 100 条的进度，
//     点过「后台缓存」的第一页就全部带上（它们是用户在意的「进行中」）；
// 缓存总量由 TDLib 独立统计。没有下载来源的磁盘文件不参与列表及其分页。
// 「已完成」按时间合并，用水位线挡住还没翻到的那一截（util/downloadCenterPaging），续拉只会接在末尾。
// 另外两块：「已存本地」（store/SavedLocalRegistry），缓存总占用与设备可用空间（存储卡片）。
// 进度靠 updateFile 实时推，页面刷新有节流。

const PAGE_SIZE: number = 100;
const MANAGER_ACTIVE_MAX_PAGES: number = 5;
const LOAD_ALL_MAX_ROUNDS: number = 60;
const GETFILE_BATCH: number = 16;
const NOTIFY_THROTTLE_MS: number = 250;
const MANAGER_RETRY_PRIORITY: number = 24;
const MANAGER_RETRY_TIMEOUT_MS: number = 30000;

function extractFileId(node: Object | undefined): number {
  if (node === undefined || (node as Object | null) === null || typeof node !== 'object') {
    return 0;
  }
  const id = (node as Record<string, Object>)['id'] as number | undefined;
  return typeof id === 'number' && Number.isSafeInteger(id) && id > 0 ? id : 0;
}

function messageContainsFileId(node: Object | undefined, fileId: number, depth: number = 0): boolean {
  if (node === undefined || (node as Object | null) === null || typeof node !== 'object' || depth > 8) {
    return false;
  }
  if (Array.isArray(node)) {
    for (const child of (node as Object[])) {
      if (messageContainsFileId(child, fileId, depth + 1)) { return true; }
    }
    return false;
  }
  const obj = node as Record<string, Object>;
  if ((obj['@type'] as string | undefined) === 'file' && (obj['id'] as number | undefined) === fileId) {
    return true;
  }
  for (const key of Object.keys(obj)) {
    if (messageContainsFileId(obj[key], fileId, depth + 1)) { return true; }
  }
  return false;
}

function refreshedMediaFileId(content: Object | undefined, currentFileId: number): number {
  if (content === undefined || (content as Object | null) === null || typeof content !== 'object') {
    return currentFileId;
  }
  if (messageContainsFileId(content, currentFileId)) {
    return currentFileId;
  }
  const obj = content as Record<string, Object>;
  const type = obj['@type'] as string | undefined;
  let next: number = 0;
  if (type === 'messageVideo') {
    next = extractFileId((obj['video'] as Record<string, Object> | undefined)?.['video']);
  } else if (type === 'messageDocument') {
    next = extractFileId((obj['document'] as Record<string, Object> | undefined)?.['document']);
  } else if (type === 'messageAnimation') {
    next = extractFileId((obj['animation'] as Record<string, Object> | undefined)?.['animation']);
  } else if (type === 'messageVideoNote') {
    next = extractFileId((obj['video_note'] as Record<string, Object> | undefined)?.['video']);
  } else if (type === 'messageAudio') {
    next = extractFileId((obj['audio'] as Record<string, Object> | undefined)?.['audio']);
  } else if (type === 'messageVoiceNote') {
    next = extractFileId((obj['voice_note'] as Record<string, Object> | undefined)?.['voice']);
  } else if (type === 'messagePhoto') {
    const photo = obj['photo'] as Record<string, Object> | undefined;
    const sizes = photo?.['sizes'] as Array<Record<string, Object>> | undefined;
    if (Array.isArray(sizes) && sizes.length > 0) {
      next = extractFileId(sizes[sizes.length - 1]?.['photo']);
    }
  }
  return next > 0 ? next : currentFileId;
}

interface SpeedSample {
  bytes: number;
  at: number;
}

const MISSING_FILE_ERROR_RE: RegExp =
  /FILE_ID_INVALID|Invalid file identifier|File identifier is invalid|Wrong file identifier|Unknown file ID|Unknown file identifier|Unknown file_id|File not found/i;

function isDefinitiveMissingFileError(error: Object): boolean {
  const tdError = error as TdError | undefined;
  const code: number = tdError !== undefined && typeof tdError.code === 'number' ? tdError.code : 0;
  const message: string = tdError !== undefined && typeof tdError.message === 'string' ? tdError.message : '';
  return code === 404 || (code === 400 && MISSING_FILE_ERROR_RE.test(message));
}

function withFileState(it: DownloadCenterItem, path: string, size: number, downloaded: number,
  state: string): DownloadCenterItem {
  const out: DownloadCenterItem = copyDownloadCenterItem(it);
  out.path = path;
  out.size = size;
  out.downloaded = downloaded;
  out.state = state;
  return out;
}

// 下载管理器条目的状态：完成 > 被暂停 > 正在传 > 排队（没暂停也没在传）。
function managerState(done: boolean, active: boolean, paused: boolean): string {
  if (done) {
    return DC_STATE_COMPLETE;
  }
  if (paused) {
    return DC_STATE_PAUSED;
  }
  return active ? DC_STATE_DOWNLOADING : DC_STATE_QUEUED;
}

// saveFileToDownloads 只给回调，这里转成一次性的结果。
class SaveOutcome implements FileSaveProgress {
  private readonly settle: (ok: boolean) => void;

  constructor(settle: (ok: boolean) => void) {
    this.settle = settle;
  }

  onSaving(_percent: number): void {
  }

  onSaved(_destination: string): void {
    this.settle(true);
  }

  onCancelled(): void {
    this.settle(false);
  }

  onFailed(): void {
    this.settle(false);
  }
}

export class DownloadCenterStore {
  // The undo window may flush this page's old rows after the active account has already changed.
  private readonly ownerClient: TdClient = getTdClient();
  loading: boolean = false;
  loadingMore: boolean = false;
  // TDLib 缓存总占用，-1 表示还未取得统计。
  totalCacheBytes: number = -1;
  // 设备可用空间，-1 = 取不到。
  freeBytes: number = -1;
  // 「已存本地」累计字节。
  savedBytes: number = 0;
  private managerActive: DownloadCenterItem[] = [];
  private managerDone: DownloadCenterItem[] = [];
  private managerDoneOffset: string = '';
  private managerDoneMore: boolean = true;
  private managerActiveFailed: boolean = false;
  // null = no failed page; true retries the first page, false retries the saved cursor.
  private managerDoneRetry: boolean | null = null;
  private managerUpdateSeq: number = 0;
  private removalSeq: number = 0;
  private pendingRemovals: Map<number, number> = new Map<number, number>();
  private activeRequestSeq: number = 0;
  private doneRequestSeq: number = 0;
  private managerEventsOff: Array<() => void> = [];
  private emptyCachedIds: Set<number> = new Set<number>();
  private unreadableFileIds: Set<number> = new Set<number>();
  private fileRequestSeq: number = 0;
  private fileRequests: Map<number, number> = new Map<number, number>();
  private records: CacheRecord[] = [];
  private cachedLoaded: number = 0;
  private cached: DownloadCenterItem[] = [];
  private initialLoad: Promise<void> = Promise.resolve();
  private moreInFlight: Promise<void> | null = null;
  private loadAllRunning: boolean = false;
  private pausedIds: Set<number> = new Set<number>();
  private backgroundIds: Set<number> = new Set<number>();
  private failedIds: Set<number> = new Set<number>();
  private speeds: Map<number, number> = new Map<number, number>();
  private samples: Map<number, SpeedSample> = new Map<number, SpeedSample>();
  private unsubFile: (() => void) | null = null;
  private unsubSaved: (() => void) | null = null;
  private unsubRecords: (() => void) | null = null;
  private unsubCache: (() => void) | null = null;
  private unsubNetwork: (() => void) | null = null;
  private unsubProtected: (() => void) | null = null;
  private notifyTimer: number = -1;
  private cacheStatsRevision: number = 0;
  private cacheStatsTimer: number = -1;
  private cacheStatsReading: boolean = false;
  private cacheRemovalBatches: number = 0;
  private disposed: boolean = false;
  private readonly onChange: () => void;

  constructor(onChange: () => void) {
    this.onChange = onChange;
  }

  items(): DownloadCenterItem[] {
    const merged: DownloadCenterItem[] = mergeDownloadCenterItems(this.managerItems(), this.visibleCachedItems())
      .map((it: DownloadCenterItem): DownloadCenterItem => this.decorate(it));
    return applyDoneWatermark(merged, doneWatermark(this.windows()));
  }

  private visibleCachedItems(): DownloadCenterItem[] {
    return this.cached.filter((it: DownloadCenterItem): boolean => !this.emptyCachedIds.has(it.fileId));
  }

  hasListError(): boolean {
    return this.managerActiveFailed || this.managerDoneRetry !== null || this.unreadableFileIds.size > 0;
  }

  hasListErrorForTab(tab: string): boolean {
    if (this.managerActiveFailed || this.managerDoneRetry !== null) {
      return true;
    }
    if (this.unreadableFileIds.size === 0) {
      return false;
    }
    if (tab === DC_TAB_ALL) {
      return true;
    }
    for (const id of this.unreadableFileIds) {
      const item: DownloadCenterItem | undefined = this.findManager(id) ??
        this.cached.find((m: DownloadCenterItem): boolean => m.fileId === id);
      if (item === undefined || item.kind === tab) {
        return true;
      }
    }
    return false;
  }

  async retryList(_context: common.Context): Promise<void> {
    if (this.disposed || this.loading || this.loadingMore || !this.hasListError()) { return; }
    this.loadingMore = true;
    this.notifyNow();
    try {
      const jobs: Promise<void>[] = [];
      if (this.managerActiveFailed) { jobs.push(this.loadManagerActive()); }
      if (this.managerDoneRetry !== null) {
        const reset: boolean = this.managerDoneRetry;
        this.managerDoneMore = true;
        jobs.push(this.loadManagerDonePage(reset));
      }
      if (this.unreadableFileIds.size > 0) { jobs.push(this.refreshFiles(Array.from(this.unreadableFileIds))); }
      await Promise.all(jobs);
    } finally {
      this.loadingMore = false;
      this.notifyNow();
    }
  }

  hasMore(): boolean {
    return this.managerDoneMore || this.cachedLoaded < this.records.length;
  }

  load(context: common.Context): void {
    this.loading = true;
    this.watchManagerEvents();
    this.watchFiles();
    this.watchSaved(context);
    if (this.unsubRecords === null) {
      const slot = currentCacheSlot();
      this.unsubRecords = subscribeCachedMedia((record: CacheRecord): void => {
        if (currentCacheSlot() === slot) { this.refreshCacheRecord(record); }
      });
    }
    this.watchCacheState();
    this.watchProtected(context);
    this.notifyNow();
    this.initialLoad = this.reload(context).then((): void => {
      this.loading = false;
      this.notifyNow();
    });
  }

  // 续拉下一页（滑到底、条目太少时自动补）。同一时刻只跑一轮，重复调用拿到的是同一个 Promise。
  // 先登记在途再通知页面：页面在通知里可能马上又来要下一页。
  loadMore(context: common.Context): Promise<void> {
    if (this.moreInFlight !== null) {
      return this.moreInFlight;
    }
    if (this.disposed || this.loading || this.loadingMore || !this.hasMore()) {
      return Promise.resolve();
    }
    this.loadingMore = true;
    const run: Promise<void> = this.loadNextPages(context).catch((e: Object): void => {
      logE(`DownloadCenterStore.loadMore failed: ${JSON.stringify(e)}`);
    }).finally((): void => {
      this.moreInFlight = null;
      this.loadingMore = false;
      this.notifyNow();
    });
    this.moreInFlight = run;
    this.notifyNow();
    return run;
  }

  // 搜索要覆盖全部：把各路翻到底（轮数有上限）。
  async loadAll(context: common.Context): Promise<void> {
    if (this.loadAllRunning) {
      return;
    }
    this.loadAllRunning = true;
    try {
      await this.initialLoad;
      for (let round = 0; round < LOAD_ALL_MAX_ROUNDS && !this.disposed && this.hasMore(); round++) {
        await this.loadMore(context);
      }
    } finally {
      this.loadAllRunning = false;
    }
  }

  dispose(): void {
    this.disposed = true;
    for (const off of this.managerEventsOff) { off(); }
    this.managerEventsOff = [];
    this.fileRequests.clear();
    this.unsubRecords?.();
    this.unsubRecords = null;
    if (this.cacheStatsTimer !== -1) {
      clearTimeout(this.cacheStatsTimer);
      this.cacheStatsTimer = -1;
    }
    if (this.unsubFile !== null) {
      this.unsubFile();
      this.unsubFile = null;
    }
    if (this.unsubSaved !== null) {
      this.unsubSaved();
      this.unsubSaved = null;
    }
    if (this.unsubProtected !== null) {
      this.unsubProtected();
      this.unsubProtected = null;
    }
    if (this.unsubCache !== null) {
      this.unsubCache();
      this.unsubCache = null;
    }
    if (this.unsubNetwork !== null) {
      this.unsubNetwork();
      this.unsubNetwork = null;
    }
    if (this.notifyTimer !== -1) {
      clearTimeout(this.notifyTimer);
      this.notifyTimer = -1;
    }
  }

  // —— 单条操作 ——

  // 暂停：下载管理器里的走 toggleDownloadIsPaused；缓存记录里的停掉后台缓存（记成暂停，重启后不自动续上）。
  async pause(item: DownloadCenterItem): Promise<void> {
    if (item.fileId === 0 || item.state === DC_STATE_COMPLETE || this.ownerClient !== getTdClient()) {
      return;
    }
    const client = getTdClient();
    if (item.source === DC_SOURCE_MANAGER) {
      const updateSave = downloadSaveService.afterManagerPause(client, item.fileId, true);
      if (manualDownloadNotifications.paused(client, item.fileId) !== undefined) {
        await manualDownloadNotifications.control(client, item.fileId, true);
      } else {
        await setDownloadPaused(client, item.fileId, true);
      }
      updateSave();
      this.syncManagerPause(client, item.fileId, true);
    } else {
      await stopBackgroundCache(item.fileId, true);
      this.setCachedState(item.fileId, DC_STATE_PARTIAL);
    }
    this.clearSpeed(item.fileId);
    this.notifyNow();
  }

  // 继续 / 重试。报错的记成失败，界面给「重试」。
  async resume(context: common.UIAbilityContext, item: DownloadCenterItem): Promise<void> {
    if (item.fileId === 0 || item.state === DC_STATE_COMPLETE || this.ownerClient !== getTdClient()) {
      return;
    }
    this.failedIds.delete(item.fileId);
    const client = getTdClient();
    try {
      if (item.source === DC_SOURCE_MANAGER) {
        const updateSave = downloadSaveService.afterManagerPause(client, item.fileId, false);
        await this.resumeManaged(context, client, item);
        updateSave();
        this.syncManagerPause(client, item.fileId, false);
      } else {
        this.backgroundIds.add(item.fileId);
        await registerMediaCache(context, this.cacheRecordOf(item));
      }
    } catch (e) {
      this.failedIds.add(item.fileId);
      throw e as Error;
    } finally {
      this.notifyNow();
    }
  }

  private async resumeManaged(context: common.UIAbilityContext, client: TdClient, item: DownloadCenterItem): Promise<void> {
    const manualPaused = manualDownloadNotifications.paused(client, item.fileId);
    const needRestart: boolean = item.state === DC_STATE_FAILED ||
      (item.state !== DC_STATE_PAUSED && !this.pausedIds.has(item.fileId));
    if (manualPaused !== undefined) {
      if (needRestart) {
        await this.restartManagedDownload(client, item, item.state === DC_STATE_FAILED);
        return;
      }
      await this.resumeOrRestartManaged(client, item, (): Promise<void> =>
        manualDownloadNotifications.control(client, item.fileId, false));
      return;
    }
    if (downloadSaveService.handlesTransfer(client, item.fileId)) {
      if (needRestart) {
        await this.restartManagedDownload(client, item, item.state === DC_STATE_FAILED);
        return;
      }
      await this.resumeOrRestartManaged(client, item, (): Promise<void> =>
        setDownloadPaused(client, item.fileId, false));
      return;
    }
    const attempt = manualDownloadNotifications.start(context, client, item.fileId, item.name, item.size, item.downloaded);
    try {
      const file: TdObject | undefined = needRestart
        ? await this.restartManagedDownload(client, item, item.state === DC_STATE_FAILED)
        : await this.resumeOrRestartManaged(client, item, (): Promise<void> =>
          setDownloadPaused(client, item.fileId, false));
      const actualId: number = file !== undefined ? ((file['id'] as number | undefined) ?? item.fileId) : item.fileId;
      if (actualId > 0 && actualId !== item.fileId) {
        manualDownloadNotifications.failed(client, item.fileId, attempt);
        const migrated = manualDownloadNotifications.start(context, client, actualId, item.name, item.size, item.downloaded);
        manualDownloadNotifications.accepted(client, actualId, migrated, file);
      } else {
        manualDownloadNotifications.accepted(client, item.fileId, attempt, file);
      }
    } catch (e) {
      manualDownloadNotifications.failed(client, item.fileId, attempt);
      throw e as Error;
    }
  }

  private async resumeOrRestartManaged(
    client: TdClient, item: DownloadCenterItem, primary: () => Promise<void>
  ): Promise<TdObject | undefined> {
    try {
      await primary();
      return undefined;
    } catch (_e) {
      return await this.restartManagedDownload(client, item, true);
    }
  }

  // 下载中断或管理器条目失效时，toggleDownloadIsPaused(false) 要么报错（不在列表/文件引用过期），
  // 要么在 is_paused 本来就是 false 时空转。重取来源消息刷新文件引用，再重新 addFileToDownloads。
  private async restartManagedDownload(
    client: TdClient, item: DownloadCenterItem, refreshMessage: boolean
  ): Promise<TdObject> {
    let targetFileId: number = item.fileId;
    if (item.chatId !== 0 && item.messageId > 0) {
      if (refreshMessage) {
        const msgReq: TdRequest = { '@type': 'getMessage' };
        msgReq['chat_id'] = item.chatId;
        msgReq['message_id'] = item.messageId;
        try {
          const msg: TdObject = await client.send(msgReq);
          targetFileId = refreshedMediaFileId(msg['content'] as Object | undefined, item.fileId);
        } catch (e) {
          logW(`DownloadCenterStore.restartManagedDownload getMessage(${item.chatId},${item.messageId}) failed: ${JSON.stringify(e)}`);
        }
      }
      const addReq: TdRequest = { '@type': 'addFileToDownloads' };
      addReq['file_id'] = targetFileId;
      addReq['chat_id'] = item.chatId;
      addReq['message_id'] = item.messageId;
      addReq['priority'] = MANAGER_RETRY_PRIORITY;
      const file: TdObject = await client.send(addReq, MANAGER_RETRY_TIMEOUT_MS);
      if (targetFileId !== item.fileId) {
        this.dropFile(item.fileId);
      }
      this.applyFile(file);
      return file;
    }
    const dlReq: TdRequest = { '@type': 'downloadFile' };
    dlReq['file_id'] = targetFileId;
    dlReq['priority'] = MANAGER_RETRY_PRIORITY;
    dlReq['offset'] = 0;
    dlReq['limit'] = 0;
    dlReq['synchronous'] = false;
    const file: TdObject = await client.send(dlReq, MANAGER_RETRY_TIMEOUT_MS);
    this.applyFile(file);
    return file;
  }

  // 保护状态统一判定：结合条目主 chatId、多源 sourceChatIds 以及 CacheRegistry 中的已知来源。
  isItemProtected(item: DownloadCenterItem): boolean {
    if (protectedChatsState() !== 'ready') {
      return true;
    }
    const rec: CacheRecord | undefined = item.fileId > 0 ? cacheRecordFor(item.fileId) : undefined;
    const sources: number[] = collectSourceChatIds(item.chatId, item.sourceChatIds);
    if (rec !== undefined) {
      const recSources: number[] = collectSourceChatIds(rec.chatId, rec.sourceChatIds);
      for (let i: number = 0; i < recSources.length; i++) {
        if (sources.indexOf(recSources[i]) < 0) { sources.push(recSources[i]); }
      }
    }
    return isCacheFileProtected(item.chatId, sources);
  }

  otherProtectedSourceOf(item: DownloadCenterItem): number {
    if (protectedChatsState() !== 'ready') { return 0; }
    const rec: CacheRecord | undefined = item.fileId > 0 ? cacheRecordFor(item.fileId) : undefined;
    const sources: number[] = collectSourceChatIds(item.chatId, item.sourceChatIds);
    if (rec !== undefined) {
      const recSources: number[] = collectSourceChatIds(rec.chatId, rec.sourceChatIds);
      for (let i: number = 0; i < recSources.length; i++) {
        if (sources.indexOf(recSources[i]) < 0) { sources.push(recSources[i]); }
      }
    }
    return otherProtectedSourceForFile(item.chatId, sources);
  }

  // 取消：停下并丢掉已缓存的部分，条目随之消失。受保护群条目禁止取消并删除（只能暂停）。
  async cancel(item: DownloadCenterItem): Promise<void> {
    if (item.fileId === 0 || this.ownerClient !== getTdClient()) { return; }
    if (!canDestructiveCacheActionProceed() || this.isItemProtected(item)) {
      logW(`[DC] cancel blocked by protected group rule file=${item.fileId} chat=${item.chatId}`);
      return;
    }
    await this.removeFile(item, true);
    this.scheduleCacheStatsRefresh();
  }

  // 删缓存：有 fileId 的交给 TDLib（下载管理器里的顺带摘掉）；只有路径的直接删文件。
  // 受保护群（含多源共享同一 fileId 的情况）与名单读取失败时一律拒绝删除。
  async deleteCache(item: DownloadCenterItem): Promise<void> {
    if (this.ownerClient !== getTdClient()) { return; }
    if (!canDestructiveCacheActionProceed() || this.isItemProtected(item)) {
      logW(`[DC] deleteCache blocked by protected group rule file=${item.fileId} chat=${item.chatId}`);
      return;
    }
    if (item.fileId !== 0) {
      await this.removeFile(item, false);
    } else if (item.path !== '') {
      await fs.unlink(item.path);
    }
    this.scheduleCacheStatsRefresh();
    this.notifyNow();
  }

  // 存本地：图片视频进相册（系统确认框），其余进下载目录；接入后台传输保活防止导出大视频被挂起。
  async saveToLocal(context: common.UIAbilityContext, item: DownloadCenterItem): Promise<boolean> {
    if (item.state !== DC_STATE_COMPLETE || item.path === '') {
      return false;
    }
    const path: string = item.path;
    const lease: number = acquireTransferKeepAlive(context);
    try {
      if (item.kind === DC_KIND_PHOTO || item.kind === DC_KIND_VIDEO) {
        await saveMediaToGallery(context, path, item.kind === DC_KIND_VIDEO);
        return isSavedLocal(path);
      }
      return await new Promise<boolean>((resolve: (value: boolean) => void): void => {
        saveFileToDownloads(context, path, item.name, new SaveOutcome(resolve));
      });
    } finally {
      releaseTransferKeepAlive(lease);
    }
  }

  // 「用流量继续」：这一条不再受「只在 Wi‑Fi 下后台缓存」限制。
  async allowCellular(context: common.UIAbilityContext, item: DownloadCenterItem): Promise<void> {
    if (item.fileId === 0 || item.state === DC_STATE_COMPLETE || item.source === DC_SOURCE_MANAGER) {
      return;
    }
    await allowCellularForBackgroundCache(context, this.cacheRecordOf(item));
    this.notifyNow();
  }

  // —— 批量 ——

  // 「全部暂停 / 全部开始」。全部开始只拉起下载管理器里的、失败的、和点过「后台缓存」的；
  // 看视频时顺带缓存了一半的不在其列——几百条记录一起开下，流量和存储都扛不住。
  async toggleAll(context: common.UIAbilityContext, pauseAll: boolean): Promise<void> {
    const client = getTdClient();
    if (this.ownerClient !== client) { return; }
    const updateNotices = manualDownloadNotifications.afterManagerPauseAll(client, pauseAll);
    const updateSaves = downloadSaveService.afterManagerPause(client, null, pauseAll);
    await setAllDownloadsPaused(client, pauseAll);
    updateNotices();
    updateSaves();
    if (this.ownerClient !== getTdClient()) { return; }
    for (const it of this.items()) {
      if (it.fileId === 0) {
        continue;
      }
      if (it.source === DC_SOURCE_MANAGER) {
        if (!pauseAll && it.state === DC_STATE_FAILED) {
          try {
            await this.resume(context, it);
          } catch (e) {
            logE(`DownloadCenterStore.toggleAll resume(${it.fileId}) failed: ${JSON.stringify(e)}`);
          }
        }
        continue;
      }
      if (pauseAll && (it.state === DC_STATE_DOWNLOADING || it.state === DC_STATE_WAITING_WIFI ||
        it.state === DC_STATE_WAITING_NETWORK)) {
        await this.pause(it);
      } else if (!pauseAll && (it.state === DC_STATE_PARTIAL || it.state === DC_STATE_FAILED) &&
        (this.backgroundIds.has(it.fileId) || this.failedIds.has(it.fileId))) {
        try {
          await this.resume(context, it);
        } catch (e) {
          logE(`DownloadCenterStore.toggleAll resume(${it.fileId}) failed: ${JSON.stringify(e)}`);
        }
      }
    }
    await this.loadManagerActive();
  }

  // 批量存本地：没下完的、已经存过的跳过。返回存成功的条数。
  async saveBatchToLocal(context: common.UIAbilityContext, items: DownloadCenterItem[]): Promise<number> {
    const media: GallerySaveEntry[] = [];
    const files: DownloadCenterItem[] = [];
    for (const it of items) {
      if (it.state !== DC_STATE_COMPLETE || it.path === '' || it.savedLocal) {
        continue;
      }
      if (it.kind === DC_KIND_PHOTO || it.kind === DC_KIND_VIDEO) {
        media.push({ path: it.path, isVideo: it.kind === DC_KIND_VIDEO });
      } else {
        files.push(it);
      }
    }
    let saved: number = 0;
    if (media.length > 0) {
      saved += (await saveMediaBatchToGallery(context, media)).length;
    }
    for (const it of files) {
      if (await this.saveToLocal(context, it)) {
        saved++;
      }
    }
    return saved;
  }

  // 批量删除：真正执行前再次核对例外群名单（防止 4 秒撤销期内新加保护被误删）。
  async deleteBatch(items: DownloadCenterItem[]): Promise<number> {
    if (!canDestructiveCacheActionProceed()) {
      logW('[DC] deleteBatch blocked: protected groups unavailable');
      return 0;
    }
    this.cacheRemovalBatches++;
    let removed: number = 0;
    try {
      for (const it of items) {
        if (this.ownerClient !== getTdClient()) { break; }
        if (!canDestructiveCacheActionProceed() || this.isItemProtected(it)) {
          continue;
        }
        try {
          if (it.state === DC_STATE_COMPLETE) {
            await this.deleteCache(it);
          } else {
            await this.cancel(it);
          }
          removed++;
        } catch (e) {
          logE(`DownloadCenterStore.deleteBatch(${downloadIdOf(it)}) failed: ${JSON.stringify(e)}`);
        }
      }
    } finally {
      this.cacheRemovalBatches--;
      this.scheduleCacheStatsRefresh();
    }
    return removed;
  }

  // 清理缓存（存储卡片右上角）：严格排除例外群（读取失败时中止）；清理后同步剔除非保护陈旧记录，跳过进行中任务。
  async clearAllCache(context: common.Context): Promise<number> {
    if (this.ownerClient !== getTdClient()) { return 0; }
    const ok: boolean = await ensureProtectedChats(context);
    if (!ok || !canDestructiveCacheActionProceed()) {
      throw new Error(CACHE_CLEAR_BLOCKED_ERR);
    }
    const excludeIds: number[] = protectedChatIds();
    const activeIds = new Set<number>();
    for (const m of this.managerActive) {
      if (m.fileId > 0) { activeIds.add(m.fileId); }
    }
    for (const c of this.cached) {
      if (c.fileId > 0 && c.state !== DC_STATE_COMPLETE && c.state !== DC_STATE_PARTIAL) {
        activeIds.add(c.fileId);
      }
    }
    const freed: number = await clearCacheAndGetFreedBytes(excludeIds);
    pruneUnprotectedCacheRecords(protectedChatIdSet(), activeIds);
    if (!this.disposed && this.ownerClient === getTdClient()) {
      this.totalCacheBytes = -1;
      this.initialLoad = this.reload(context);
      this.notifyNow();
      await this.initialLoad;
      this.notifyNow();
    }
    return freed;
  }

  // 从「存储使用情况」返回后复刷缓存占用、剩余空间和列表状态（用户可能按类型或会话清掉了部分缓存）。
  refreshAfterStorageVisit(context: common.Context): void {
    if (this.disposed || this.ownerClient !== getTdClient()) { return; }
    if (this.loading || this.loadingMore) {
      this.loadStats();
      return;
    }
    this.initialLoad = this.reload(context).then((): void => {
      if (!this.disposed && this.ownerClient === getTdClient()) {
        this.notifyNow();
      }
    });
  }

  // —— 加载 ——

  private reload(context: common.Context): Promise<void> {
    this.loadStats();
    return Promise.all([
      this.loadManagerActive(), this.loadManagerDonePage(true), this.loadCachedPage(context, true)
    ]).then((): void => {});
  }

  private async loadNextPages(context: common.Context): Promise<void> {
    const jobs: Promise<void>[] = [];
    if (this.managerDoneMore) {
      jobs.push(this.loadManagerDonePage(false));
    }
    if (this.cachedLoaded < this.records.length) {
      jobs.push(this.loadCachedPage(context, false));
    }
    await Promise.all(jobs);
  }

  // 每一路「已加载到哪儿、还有没有下一页」，算「已完成」的水位线用。
  private windows(): DcSourceWindow[] {
    const loaded: number = Math.min(this.cachedLoaded, this.records.length);
    return [
      { hasMore: this.managerDoneMore, loadedCount: this.managerDone.length, oldestLoadedMtime: oldestMtime(this.managerDone) },
      {
        hasMore: loaded < this.records.length, loadedCount: loaded,
        oldestLoadedMtime: this.records[loaded - 1]?.addedAt ?? 0
      }
    ];
  }

  private decorate(it: DownloadCenterItem): DownloadCenterItem {
    const out: DownloadCenterItem = copyDownloadCenterItem(it);
    out.session = this.sessionOf(it.chatId);
    out.savedLocal = isSavedLocal(it.path);
    out.speed = it.state === DC_STATE_DOWNLOADING ? (this.speeds.get(it.fileId) ?? 0) : 0;
    const stalled: boolean = it.state !== DC_STATE_COMPLETE && it.state !== DC_STATE_DOWNLOADING;
    if (stalled && it.fileId !== 0 && this.failedIds.has(it.fileId)) {
      out.state = DC_STATE_FAILED;
    }
    out.state = this.waitingState(it, out.state);
    if (protectedChatsState() === 'ready') {
      const rec: CacheRecord | undefined = it.fileId > 0 ? cacheRecordFor(it.fileId) : undefined;
      const sources: number[] = collectSourceChatIds(it.chatId, it.sourceChatIds);
      if (rec !== undefined) {
        const recSources: number[] = collectSourceChatIds(rec.chatId, rec.sourceChatIds);
        for (let i: number = 0; i < recSources.length; i++) {
          if (sources.indexOf(recSources[i]) < 0) { sources.push(recSources[i]); }
        }
      }
      out.sourceChatIds = sources.length > 0 ? sources : undefined;
      out.protectedByRule = isCacheFileProtected(it.chatId, sources);
      out.otherProtectedChatId = otherProtectedSourceForFile(it.chatId, sources);
    } else {
      out.protectedByRule = false;
      out.otherProtectedChatId = 0;
    }
    return out;
  }

  // 等 Wi‑Fi（后台缓存被「只在 Wi‑Fi 下后台缓存」挡住）/ 等网络（断网时本该在下的）。
  private waitingState(it: DownloadCenterItem, state: string): string {
    if (state === DC_STATE_COMPLETE || it.fileId === 0) {
      return state;
    }
    if (it.source !== DC_SOURCE_MANAGER) {
      const reason: string = backgroundCacheWaitReason(it.fileId);
      if (reason === BG_WAIT_WIFI) {
        return DC_STATE_WAITING_WIFI;
      }
      if (reason === BG_WAIT_NETWORK) {
        return DC_STATE_WAITING_NETWORK;
      }
    }
    const offline: boolean = (AppStorage.get<string>(KEY_CURRENT_NETWORK_TYPE) ?? '') === 'none';
    if (offline && (state === DC_STATE_DOWNLOADING || state === DC_STATE_QUEUED)) {
      return DC_STATE_WAITING_NETWORK;
    }
    return state;
  }

  private sessionOf(chatId: number): string {
    if (chatId === 0) {
      return '';
    }
    const entry: ChatEntry | undefined = getChatStore().entryOf(chatId);
    return entry !== undefined ? entry.title : '';
  }

  // 后台缓存的等待原因、网络类型一变，「等 Wi‑Fi / 等网络」的显示跟着变。
  private watchCacheState(): void {
    if (this.unsubCache === null) {
      this.unsubCache = subscribeBackgroundCache((): void => { this.scheduleNotify(); });
    }
    if (this.unsubNetwork === null) {
      this.unsubNetwork = subscribeNetworkType((_network: string): void => { this.scheduleNotify(); });
    }
  }

  private watchProtected(context: common.Context): void {
    if (this.unsubProtected !== null) {
      return;
    }
    this.unsubProtected = subscribeProtectedChats((): void => {
      this.notifyNow();
    });
    ensureProtectedChats(context).then((): void => {
      if (!this.disposed) {
        this.notifyNow();
      }
    });
  }

  private watchSaved(context: common.Context): void {
    if (this.unsubSaved !== null) {
      return;
    }
    this.unsubSaved = subscribeSavedLocal((): void => {
      this.savedBytes = savedLocalTotalBytes();
      this.scheduleNotify();
    });
    ensureSavedLocalRegistry(context).then((): void => {
      this.savedBytes = savedLocalTotalBytes();
      this.notifyNow();
    });
  }

  private managerItems(): DownloadCenterItem[] {
    return this.managerActive.concat(this.managerDone);
  }

  private findManager(fileId: number): DownloadCenterItem | undefined {
    return this.managerActive.find((m: DownloadCenterItem): boolean => m.fileId === fileId) ??
      this.managerDone.find((m: DownloadCenterItem): boolean => m.fileId === fileId);
  }

  // 进度 / 路径沿用已知的，免得重新拉列表时进度条闪回 0。
  private withKnownProgress(it: DownloadCenterItem, paused: Set<number>): DownloadCenterItem {
    const prev: DownloadCenterItem | undefined = this.findManager(it.fileId);
    if (prev === undefined) {
      return it;
    }
    const done: boolean = it.state === DC_STATE_COMPLETE || prev.state === DC_STATE_COMPLETE;
    return withFileState(it, prev.path, prev.size, prev.downloaded,
      managerState(done, prev.state === DC_STATE_DOWNLOADING, paused.has(it.fileId)));
  }

  // 进行中的（含暂停）数量不大，一次拉全：它们永远该在最上面，不能埋进后几页。
  private async loadManagerActive(): Promise<void> {
    const request: number = ++this.activeRequestSeq;
    const client: TdClient = getTdClient();
    try {
      // A membership event can precede an older search response. Re-read the snapshot
      // in that case instead of publishing rows which would undo the event.
      let revision: number;
      let entries: DownloadEntry[];
      do {
        revision = this.managerUpdateSeq;
        entries = [];
        let offset: string = '';
        for (let page = 0; page < MANAGER_ACTIVE_MAX_PAGES; page++) {
          const query: DownloadQuery = defaultDownloadQuery();
          query.onlyActive = true;
          query.offset = offset;
          query.limit = PAGE_SIZE;
          const res: DownloadPage = await searchDownloads(client, query);
          if (this.disposed || client !== getTdClient() || request !== this.activeRequestSeq) { return; }
          for (const entry of res.entries) { entries.push(entry); }
          if (res.nextOffset === '' || revision !== this.managerUpdateSeq) { break; }
          offset = res.nextOffset;
        }
      } while (revision !== this.managerUpdateSeq);
      const paused: Set<number> = new Set<number>();
      for (const entry of entries) {
        if (entry.isPaused) { paused.add(entry.fileId); }
      }
      this.pausedIds = paused;
      this.managerActive = entries.map((entry: DownloadEntry): DownloadCenterItem =>
        this.withKnownProgress(this.managerItem(entry), paused));
      this.managerActiveFailed = false;
      this.notifyNow();
      await this.refreshFiles(entries.map((e: DownloadEntry): number => e.fileId));
    } catch (e) {
      if (this.disposed || client !== getTdClient() || request !== this.activeRequestSeq) { return; }
      this.managerActiveFailed = true;
      this.notifyNow();
      logE(`DownloadCenterStore.loadManagerActive failed: ${JSON.stringify(e)}`);
    }
  }

  private async loadManagerDonePage(reset: boolean): Promise<void> {
    if (!reset && !this.managerDoneMore) { return; }
    const request: number = ++this.doneRequestSeq;
    const client: TdClient = getTdClient();
    try {
      const query: DownloadQuery = defaultDownloadQuery();
      query.onlyCompleted = true;
      query.offset = reset ? '' : this.managerDoneOffset;
      query.limit = PAGE_SIZE;
      let revision: number;
      let res: DownloadPage;
      do {
        revision = this.managerUpdateSeq;
        res = await searchDownloads(client, query);
        if (this.disposed || client !== getTdClient() || request !== this.doneRequestSeq) { return; }
      } while (revision !== this.managerUpdateSeq);
      const base: DownloadCenterItem[] = reset ? [] : this.managerDone;
      const seen: Set<number> = new Set<number>(base.map((m: DownloadCenterItem): number => m.fileId));
      const next: DownloadCenterItem[] = base.slice();
      const fresh: number[] = [];
      for (const entry of res.entries) {
        if (seen.has(entry.fileId)) { continue; }
        seen.add(entry.fileId);
        next.push(this.withKnownProgress(this.managerItem(entry), this.pausedIds));
        fresh.push(entry.fileId);
      }
      this.managerDone = next;
      this.managerDoneOffset = res.nextOffset;
      this.managerDoneMore = res.nextOffset !== '';
      this.managerDoneRetry = null;
      this.notifyNow();
      await this.refreshFiles(fresh);
    } catch (e) {
      if (this.disposed || client !== getTdClient() || request !== this.doneRequestSeq) { return; }
      this.managerDoneMore = false;
      this.managerDoneRetry = reset;
      this.notifyNow();
      logE(`DownloadCenterStore.loadManagerDonePage failed: ${JSON.stringify(e)}`);
    }
  }

  private watchManagerEvents(): void {
    if (this.managerEventsOff.length > 0) { return; }
    const client: TdClient = getTdClient();
    this.managerEventsOff.push(client.onUpdate('updateFileAddedToDownloads', (u: TdObject): void => {
      const raw = u['file_download'] as TdObject | undefined;
      if (raw === undefined || this.disposed || client !== getTdClient()) { return; }
      const entry: DownloadEntry = parseDownloadEntry(raw);
      if (entry.fileId === 0) { return; }
      this.pendingRemovals.delete(entry.fileId);
      this.managerUpdateSeq++;
      this.setManagerMembership(this.managerItem(entry), entry.completeDate, entry.isPaused);
      this.refreshFiles([entry.fileId]);
      if (entry.completeDate > 0) { this.scheduleCacheStatsRefresh(); }
    }));
    this.managerEventsOff.push(client.onUpdate('updateFileDownload', (u: TdObject): void => {
      if (this.disposed || client !== getTdClient()) { return; }
      const id: number = (u['file_id'] as number | undefined) ?? 0;
      if (id === 0) { return; }
      this.managerUpdateSeq++;
      const done: number = (u['complete_date'] as number | undefined) ?? 0;
      const item: DownloadCenterItem | undefined = this.findManager(id);
      if (item !== undefined) {
        this.setManagerMembership(item, done, (u['is_paused'] as boolean | undefined) ?? false);
        if (done > 0 && item.path === '') { this.refreshFiles([id]); }
      }
      if (done > 0) { this.scheduleCacheStatsRefresh(); }
    }));
    this.managerEventsOff.push(client.onUpdate('updateFileRemovedFromDownloads', (u: TdObject): void => {
      if (this.disposed || client !== getTdClient()) { return; }
      const id: number = (u['file_id'] as number | undefined) ?? 0;
      if (id === 0) { return; }
      this.managerUpdateSeq++;
      this.managerActive = this.managerActive.filter((m: DownloadCenterItem): boolean => m.fileId !== id);
      this.managerDone = this.managerDone.filter((m: DownloadCenterItem): boolean => m.fileId !== id);
      this.pausedIds.delete(id);
      if (!this.cached.some((m: DownloadCenterItem): boolean => m.fileId === id)) {
        this.unreadableFileIds.delete(id);
        this.fileRequests.delete(id);
      }
      this.scheduleCacheStatsRefresh();
      this.notifyNow();
    }));
  }

  private setManagerMembership(item: DownloadCenterItem, completeDate: number, paused: boolean): void {
    const id: number = item.fileId;
    if (paused) { this.pausedIds.add(id); } else { this.pausedIds.delete(id); }
    const next: DownloadCenterItem = copyDownloadCenterItem(item);
    next.state = managerState(completeDate > 0, item.state === DC_STATE_DOWNLOADING, paused);
    this.managerActive = this.managerActive.filter((m: DownloadCenterItem): boolean => m.fileId !== id);
    this.managerDone = this.managerDone.filter((m: DownloadCenterItem): boolean => m.fileId !== id);
    if (completeDate > 0) {
      next.mtime = completeDate * 1000;
      this.managerDone.unshift(next);
    } else {
      this.managerActive.unshift(next);
    }
    this.notifyNow();
  }

  private managerItem(entry: DownloadEntry): DownloadCenterItem {
    const completed: boolean = entry.completeDate > 0;
    return {
      fileId: entry.fileId, path: '', name: entry.fileName !== '' ? entry.fileName : entry.preview,
      kind: refineKindByName(kindOfTdContentType(entry.contentType ?? ''), entry.fileName), size: 0, downloaded: 0,
      state: completed ? DC_STATE_COMPLETE : (entry.isPaused ? DC_STATE_PAUSED : DC_STATE_QUEUED),
      source: DC_SOURCE_MANAGER, mtime: (completed ? entry.completeDate : entry.addDate) * 1000,
      preview: entry.preview, chatId: entry.chatId, messageId: entry.messageId, mimeType: '',
      session: '', savedLocal: false, speed: 0,
      thumbFileId: entry.thumbFileId ?? 0, thumbPath: entry.thumbPath ?? '', miniThumb: entry.miniThumb ?? ''
    };
  }

  private async loadCachedPage(context: common.Context, reset: boolean): Promise<void> {
    try {
      if (reset) {
        const client: TdClient = getTdClient();
        await ensureCacheRegistry(context);
        if (this.disposed || client !== getTdClient()) { return; }
        this.records = cachedMediaRecords();
        this.cachedLoaded = 0;
        this.backgroundIds = new Set<number>(this.records
          .filter((r: CacheRecord): boolean => r.background).map((r: CacheRecord): number => r.fileId));
      }
      const start: number = this.cachedLoaded;
      const end: number = Math.min(this.records.length, start + PAGE_SIZE);
      const batch: CacheRecord[] = this.records.slice(start, end)
        .concat(reset ? this.records.slice(end).filter((r: CacheRecord): boolean => r.background) : []);
      const prev: Map<number, DownloadCenterItem> = new Map<number, DownloadCenterItem>();
      for (const m of this.cached) {
        prev.set(m.fileId, m);
      }
      const base: DownloadCenterItem[] = reset ? [] : this.cached;
      const seen: Set<number> = new Set<number>(base.map((m: DownloadCenterItem): number => m.fileId));
      const next: DownloadCenterItem[] = base.slice();
      const fresh: number[] = [];
      for (const r of batch) {
        if (seen.has(r.fileId)) {
          continue;
        }
        seen.add(r.fileId);
        next.push(this.cachedItem(r, prev.get(r.fileId)));
        fresh.push(r.fileId);
      }
      this.setCachedRows(next);
      this.notifyNow();
      await this.refreshFiles(fresh);
    } catch (e) {
      logE(`DownloadCenterStore.loadCachedPage failed: ${JSON.stringify(e)}`);
    }
  }

  // Background transfers can already have rows beyond the current page. Only the
  // contiguous prefix of registered file IDs with loaded rows is safe to skip.
  private setCachedRows(rows: DownloadCenterItem[]): void {
    this.cached = rows;
    const loadedIds: Set<number> = new Set<number>(rows.map((row: DownloadCenterItem): number => row.fileId));
    const firstMissing: number = this.records.findIndex((r: CacheRecord): boolean => !loadedIds.has(r.fileId));
    this.cachedLoaded = firstMissing < 0 ? this.records.length : firstMissing;
  }

  refreshCacheRecord(record: CacheRecord): void {
    if (this.disposed) { return; }
    const id: number = record.fileId;
    this.records = cachedMediaRecords();
    const retained: Set<number> = new Set<number>(this.records.map((r: CacheRecord): number => r.fileId));
    for (const item of this.cached) {
      if (!retained.has(item.fileId) && this.findManager(item.fileId) === undefined) {
        this.fileRequests.delete(item.fileId);
        this.unreadableFileIds.delete(item.fileId);
        this.emptyCachedIds.delete(item.fileId);
        this.backgroundIds.delete(item.fileId);
      }
    }
    if (record.background) { this.backgroundIds.add(id); }
    const previous: DownloadCenterItem | undefined = this.cached.find((m: DownloadCenterItem): boolean => m.fileId === id);
    this.setCachedRows([this.cachedItem(record, previous), ...this.cached.filter((m: DownloadCenterItem): boolean =>
      m.fileId !== id && retained.has(m.fileId))]);
    this.notifyNow();
    this.refreshFiles([id]);
    this.scheduleCacheStatsRefresh();
  }

  private cachedItem(r: CacheRecord, prev: DownloadCenterItem | undefined): DownloadCenterItem {
    const recordThumbId: number = r.thumbFileId ?? 0;
    const prevThumbId: number = prev?.thumbFileId ?? 0;
    const it: DownloadCenterItem = {
      fileId: r.fileId, path: '', name: r.name !== '' ? r.name : r.preview, kind: refineKindByName(r.kind, r.name),
      size: r.size, downloaded: 0, state: DC_STATE_PARTIAL, source: DC_SOURCE_CACHE, mtime: r.addedAt,
      preview: r.preview, chatId: r.chatId, messageId: r.messageId, mimeType: r.mimeType,
      session: '', savedLocal: false, speed: 0,
      thumbFileId: recordThumbId > 0 ? recordThumbId : prevThumbId,
      thumbPath: prev?.thumbPath ?? '',
      miniThumb: prev?.miniThumb ?? '',
      sourceChatIds: r.sourceChatIds !== undefined ? r.sourceChatIds.slice() : undefined
    };
    return prev === undefined ? it
      : withFileState(it, prev.path, prev.size > 0 ? prev.size : it.size, prev.downloaded, prev.state);
  }

  // 存储卡片的两个数：缓存总占用（getStorageStatistics 可能要几秒）和设备可用空间，各跑各的，回来再刷。
  private loadStats(): void {
    this.scheduleCacheStatsRefresh(0);
    storageStatistics.getFreeSize().then((free: number): void => {
      if (this.disposed) { return; }
      this.freeBytes = free;
      this.notifyNow();
    }).catch((e: Object): void => {
      logE(`DownloadCenterStore.freeSize failed: ${JSON.stringify(e)}`);
    });
  }

  // Several files can finish or be deleted together. Keep at most one TDLib scan in flight.
  private scheduleCacheStatsRefresh(delayMs: number = NOTIFY_THROTTLE_MS): void {
    if (this.disposed || this.ownerClient !== getTdClient()) { return; }
    this.cacheStatsRevision++;
    if (this.cacheRemovalBatches > 0 || this.cacheStatsReading || this.cacheStatsTimer !== -1) { return; }
    this.cacheStatsTimer = setTimeout((): void => {
      this.cacheStatsTimer = -1;
      if (this.cacheRemovalBatches === 0) { this.readCacheStats(); }
    }, delayMs);
  }

  private async readCacheStats(): Promise<void> {
    const revision: number = this.cacheStatsRevision;
    this.cacheStatsReading = true;
    try {
      const usage: DetailedStorageUsage = await getDetailedStorageUsage(0);
      if (!this.disposed && revision === this.cacheStatsRevision) {
        this.totalCacheBytes = usage.size;
        this.notifyNow();
      }
    } catch (e) {
      logE(`DownloadCenterStore.readCacheStats failed: ${JSON.stringify(e)}`);
    } finally {
      this.cacheStatsReading = false;
      if (revision !== this.cacheStatsRevision) { this.scheduleCacheStatsRefresh(); }
    }
  }

  // A failed probe says nothing about the file's presence on disk. Keep its provenance
  // and retry it explicitly. A new updateFile or probe supersedes older replies.
  private async refreshFiles(ids: number[]): Promise<void> {
    const client: TdClient = getTdClient();
    for (let i = 0; i < ids.length && !this.disposed && client === getTdClient(); i += GETFILE_BATCH) {
      const batch: number[] = ids.slice(i, i + GETFILE_BATCH);
      await Promise.all(batch.map(async (id: number): Promise<void> => {
        if (this.findManager(id) === undefined && !this.cached.some((item: DownloadCenterItem): boolean =>
          item.fileId === id)) { return; }
        const seq: number = ++this.fileRequestSeq;
        this.fileRequests.set(id, seq);
        const req: TdRequest = { '@type': 'getFile' };
        req['file_id'] = id;
        try {
          const f: TdObject = await client.send(req);
          if (this.fileRequests.get(id) !== seq || client !== getTdClient()) { return; }
          this.applyFile(f);
        } catch (error) {
          if (this.fileRequests.get(id) !== seq || client !== getTdClient()) { return; }
          if (isDefinitiveMissingFileError(error as Object)) {
            this.unreadableFileIds.delete(id);
            this.emptyCachedIds.add(id);
            if (this.ownerClient === getTdClient() && this.findManager(id) === undefined &&
              !isBackgroundCaching(id) && !this.backgroundIds.has(id)) {
              forgetCachedMedia(id);
            }
          } else {
            this.unreadableFileIds.add(id);
            const tdError = error as TdError | undefined;
            const code: number = tdError !== undefined && typeof tdError.code === 'number' ? tdError.code : 0;
            const message: string = tdError !== undefined && typeof tdError.message === 'string' ? tdError.message : '';
            logW(`DownloadCenterStore.refreshFiles(${id}) failed: code=${code} msg=${message}`);
          }
        } finally {
          if (this.fileRequests.get(id) === seq) { this.fileRequests.delete(id); }
        }
      }));
      this.scheduleNotify();
    }
  }

  private watchFiles(): void {
    if (this.unsubFile !== null) {
      return;
    }
    const client: TdClient = getTdClient();
    this.unsubFile = client.onUpdate('updateFile', (u: TdObject): void => {
      if (this.disposed || client !== getTdClient()) { return; }
      const f = u['file'] as TdObject | undefined;
      if (f !== undefined && this.tracks(f)) {
        this.applyFile(f, true);
        this.scheduleNotify();
      }
    });
  }

  // 只关心下载中心列出来的文件：应用里别处的缩略图、头像更新不必让页面重算。
  private tracks(file: TdObject): boolean {
    const id: number = (file['id'] as number | undefined) ?? 0;
    return id !== 0 && (this.findManager(id) !== undefined ||
      this.cached.some((m: DownloadCenterItem): boolean => m.fileId === id));
  }

  // 零字节且未在后台缓存的普通观看记录暂不入列，保留来源，后续文件进度可以让它重新出现。
  private applyFile(file: TdObject, fromUpdate: boolean = false): void {
    const id: number = (file['id'] as number | undefined) ?? 0;
    if (id === 0) {
      return;
    }
    const manager = this.findManager(id);
    const cached = this.cached.find((m: DownloadCenterItem): boolean => m.fileId === id);
    const previous = manager ?? cached;
    if (previous === undefined) {
      return;
    }
    this.fileRequests.delete(id);
    this.unreadableFileIds.delete(id);
    const local = file['local'] as TdObject | undefined;
    const done: boolean = local !== undefined && ((local['is_downloading_completed'] as boolean | undefined) ?? false);
    if (fromUpdate && done !== (previous.state === DC_STATE_COMPLETE)) { this.scheduleCacheStatsRefresh(); }
    const active: boolean = local !== undefined && ((local['is_downloading_active'] as boolean | undefined) ?? false);
    const size: number = Math.max((file['size'] as number | undefined) ?? 0, (file['expected_size'] as number | undefined) ?? 0);
    const got: number = local !== undefined
      ? Math.max((local['downloaded_size'] as number | undefined) ?? 0, (local['downloaded_prefix_size'] as number | undefined) ?? 0)
      : 0;
    const path: string = done && local !== undefined ? ((local['path'] as string | undefined) ?? '') : '';
    this.trackSpeed(id, got, active && !done);
    if (active) {
      this.failedIds.delete(id);
    }
    if (manager !== undefined) {
      const paused: boolean = this.pausedIds.has(id);
      const update = (m: DownloadCenterItem): DownloadCenterItem => m.fileId !== id ? m
        : withFileState(m, path, size, done ? size : got, managerState(done, active, paused));
      this.managerActive = this.managerActive.map(update);
      this.managerDone = this.managerDone.map(update);
    }
    if (cached !== undefined) {
      if (done && this.backgroundIds.delete(id)) { markCachedMediaComplete(id); }
      this.cached = this.cached.map((m: DownloadCenterItem): DownloadCenterItem => m.fileId !== id ? m
        : withFileState(m, path, size > 0 ? size : m.size, done ? size : got,
          done ? DC_STATE_COMPLETE : (active ? DC_STATE_DOWNLOADING : DC_STATE_PARTIAL)));
      const empty: boolean = !done && !active && got <= 0 && !this.failedIds.has(id) && !isBackgroundCaching(id) &&
        !(this.backgroundIds.has(id) && cacheRecordFor(id)?.paused === true);
      if (empty) { this.emptyCachedIds.add(id); } else { this.emptyCachedIds.delete(id); }
    }
  }

  private trackSpeed(id: number, bytes: number, active: boolean): void {
    if (!active) {
      this.clearSpeed(id);
      return;
    }
    const now: number = Date.now();
    const prev: SpeedSample | undefined = this.samples.get(id);
    if (prev === undefined) {
      this.samples.set(id, { bytes: bytes, at: now });
      return;
    }
    const elapsed: number = now - prev.at;
    if (elapsed < SPEED_MIN_INTERVAL_MS) {
      return;
    }
    this.speeds.set(id, nextSpeed(this.speeds.get(id) ?? 0, bytes - prev.bytes, elapsed));
    this.samples.set(id, { bytes: bytes, at: now });
  }

  private clearSpeed(id: number): void {
    this.speeds.delete(id);
    this.samples.delete(id);
  }

  private syncManagerPause(client: TdClient, fileId: number, requested: boolean): void {
    if (client !== getTdClient() || this.disposed) { return; }
    const item = this.findManager(fileId);
    if (item === undefined || item.state === DC_STATE_COMPLETE) { return; }
    const paused = manualDownloadNotifications.paused(client, fileId) ?? requested;
    if (paused) { this.pausedIds.add(fileId); } else { this.pausedIds.delete(fileId); }
    const state = managerState(false, item.state === DC_STATE_DOWNLOADING, paused);
    const update = (m: DownloadCenterItem): DownloadCenterItem => m.fileId !== fileId ? m
      : withFileState(m, m.path, m.size, m.downloaded, state);
    this.managerActive = this.managerActive.map(update);
  }

  private setCachedState(fileId: number, state: string): void {
    this.cached = this.cached.map((m: DownloadCenterItem): DownloadCenterItem => m.fileId !== fileId ? m
      : withFileState(m, m.path, m.size, m.downloaded, state));
  }

  private cacheRecordOf(it: DownloadCenterItem): CacheRecord {
    const thumbFileId: number = it.thumbFileId ?? 0;
    return {
      fileId: it.fileId, chatId: it.chatId, messageId: it.messageId, kind: it.kind, name: it.name, size: it.size,
      mimeType: it.mimeType, preview: it.preview, background: true, addedAt: Date.now(),
      thumbFileId: thumbFileId > 0 ? thumbFileId : undefined
    };
  }

  private async removeFile(item: DownloadCenterItem, cancelTransfer: boolean): Promise<void> {
    const client = getTdClient();
    const id = item.fileId;
    const seq = ++this.removalSeq;
    this.pendingRemovals.set(id, seq);
    const removeManual = manualDownloadNotifications.afterFileRemoval(client, id);
    const removeSave = downloadSaveService.afterFileRemoval(client, id);
    const removeBackground = afterBackgroundCacheRemoval(id);
    try {
      if (item.source === DC_SOURCE_MANAGER || this.findManager(id) !== undefined ||
        manualDownloadNotifications.paused(client, id) !== undefined) {
        await removeDownload(client, id, true);
      } else {
        if (cancelTransfer) { await stopBackgroundCache(id, false); }
        const req: TdRequest = { '@type': 'deleteFile' };
        req['file_id'] = id;
        await client.send(req);
      }
      if (client !== getTdClient()) { return; }
      removeManual();
      removeSave();
      removeBackground();
      if (this.pendingRemovals.get(id) === seq && !isBackgroundCaching(id) &&
        manualDownloadNotifications.paused(client, id) === undefined) {
        this.managerUpdateSeq++;
        this.dropFile(id);
      }
    } finally {
      if (this.pendingRemovals.get(id) === seq) { this.pendingRemovals.delete(id); }
    }
  }

  private dropFile(fileId: number): void {
    forgetCachedMedia(fileId);
    this.fileRequests.delete(fileId);
    this.unreadableFileIds.delete(fileId);
    this.emptyCachedIds.delete(fileId);
    this.failedIds.delete(fileId);
    this.pausedIds.delete(fileId);
    this.backgroundIds.delete(fileId);
    this.clearSpeed(fileId);
    this.managerActive = this.managerActive.filter((m: DownloadCenterItem): boolean => m.fileId !== fileId);
    this.managerDone = this.managerDone.filter((m: DownloadCenterItem): boolean => m.fileId !== fileId);
    this.records = this.records.filter((r: CacheRecord): boolean => r.fileId !== fileId);
    this.setCachedRows(this.cached.filter((m: DownloadCenterItem): boolean => m.fileId !== fileId));
    this.notifyNow();
  }

  private scheduleNotify(): void {
    if (this.disposed || this.notifyTimer !== -1) {
      return;
    }
    this.notifyTimer = setTimeout((): void => {
      this.notifyTimer = -1;
      if (!this.disposed) {
        this.onChange();
      }
    }, NOTIFY_THROTTLE_MS);
  }

  private notifyNow(): void {
    if (this.disposed) {
      return;
    }
    if (this.notifyTimer !== -1) {
      clearTimeout(this.notifyTimer);
      this.notifyTimer = -1;
    }
    this.onChange();
  }
}

function downloadIdOf(it: DownloadCenterItem): string {
  return it.fileId !== 0 ? `${it.fileId}` : it.path;
}
