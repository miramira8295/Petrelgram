import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { downloadFileName, setDownloadPaused } from '../store/DownloadApi';
import { TdClient } from '../tdkit/TdClient';
import { TdObject, TdRequest } from '../tdkit/TdTypes';
import { progressPercent } from '../util/downloadCenterModel';
import { DOWNLOAD_NOTICE_PROGRESS_INTERVAL_MS } from '../util/downloadNotify';
import { displayFileName } from '../util/fileMessage';
import { logW } from '../util/log';
import { acquireTransferKeepAlive, releaseTransferKeepAlive } from './DownloadSaveNotification';
import { manualDownloadNotifier, ManualDownloadNotice, manualDownloadProgressText } from './ManualDownloadNotifier';

const PROGRESS_MAX_WAIT_MS: number = 15000;
const PROGRESS_PERCENT_STEP: number = 5;
const UNKNOWN_SIZE_STEP_BYTES: number = 1024 * 1024;
const COMPLETION_DISPLAY_MS: number = 5000;

type StateListener = (fileId: number, paused: boolean | undefined) => void;

class ManualTask {
  fileId: number;
  token: string = util.generateRandomUUID(true);
  name: string = '';
  total: number = 0;
  downloaded: number = 0;
  paused: boolean = false;
  active: boolean = true;
  completed: boolean = false;
  confirmed: boolean = false;
  attempt: number = 0;
  attemptRevision: number = 0;
  revision: number = 0;
  membership: number = 0;
  removalPending: boolean = false;
  controlling: Promise<void> | null = null;
  controlTarget: boolean = false;
  lease: number = 0;
  timer: number = -1;
  progressDue: number = 0;
  lastPublish: number = 0;
  lastNotice: ManualDownloadNotice | null = null;
  lastProgressText: string = '';

  constructor(fileId: number) {
    this.fileId = fileId;
  }
}

function byteCount(raw: Object | undefined): number {
  return typeof raw === 'number' && Number.isFinite(raw) && raw > 0 ? raw : 0;
}

class ManualDownloadNotifications {
  private client: TdClient | null = null;
  private context: common.UIAbilityContext | null = null;
  private tasks: Map<number, ManualTask> = new Map<number, ManualTask>();
  private subscriptions: Array<() => void> = [];
  private listeners: Map<TdClient, Set<StateListener>> = new Map<TdClient, Set<StateListener>>();
  private nextAttempt: number = 0;

  // Only an explicit user action enrolls a file. TDLib also sends updateFile for streamed ranges and prefetch.
  start(context: common.UIAbilityContext, client: TdClient, fileId: number, fileName: string, totalBytes: number,
    downloadedBytes: number = 0): number {
    if (!Number.isSafeInteger(fileId) || fileId <= 0) { return 0; }
    if (this.client !== null && this.client !== client) { this.reset(); }
    this.client = client;
    this.context = context;
    let task = this.tasks.get(fileId);
    if (task !== undefined && (task.completed || task.removalPending)) {
      this.discard(task);
      task = undefined;
    }
    const fresh: boolean = task === undefined;
    if (task === undefined) {
      task = new ManualTask(fileId);
      this.tasks.set(fileId, task);
      this.subscribe(client);
    }
    const attempt: number = ++this.nextAttempt;
    task.membership++;
    task.attempt = attempt;
    task.attemptRevision = ++task.revision;
    task.active = true;
    if (fileName.trim() !== '') { task.name = fileName.trim(); }
    task.total = Math.max(task.total, byteCount(totalBytes));
    task.downloaded = Math.max(task.downloaded, byteCount(downloadedBytes));
    this.updateLease(task);
    if (fresh) {
      this.show(task);
      this.emit(task.fileId, false);
    } else {
      this.progress(task);
    }
    return attempt;
  }

  accepted(client: TdClient, fileId: number, attempt: number, file?: TdObject): void {
    const task = this.pending(client, fileId, attempt);
    if (task === undefined) { return; }
    const revision = task.attemptRevision;
    task.attempt = 0;
    task.confirmed = true;
    if (file !== undefined && file['id'] === fileId) { this.updateFile(file, false); }
    if (task.paused && !task.completed && task.revision === revision) { this.applyPaused(task, false); }
  }

  failed(client: TdClient, fileId: number, attempt: number): void {
    const task = this.pending(client, fileId, attempt);
    if (task === undefined) { return; }
    task.attempt = 0;
    if (!task.confirmed && !task.completed) { this.discard(task); }
  }

  private pending(client: TdClient, id: number, attempt: number): ManualTask | undefined {
    const task = this.tasks.get(id);
    return this.client === client && attempt > 0 && task !== undefined && task.attempt === attempt
      ? task : undefined;
  }

  paused(client: TdClient, fileId: number): boolean | undefined {
    const task = this.tasks.get(fileId);
    return this.client === client && task !== undefined && !task.completed ? task.paused : undefined;
  }

  isActive(client: TdClient, fileId: number): boolean {
    const task = this.tasks.get(fileId);
    return this.client === client && task !== undefined && !task.completed && !task.paused && task.active;
  }

  onState(client: TdClient, listener: StateListener): () => void {
    let set = this.listeners.get(client);
    if (set === undefined) {
      set = new Set<StateListener>();
      this.listeners.set(client, set);
    }
    const listeners: Set<StateListener> = set;
    listeners.add(listener);
    return (): void => {
      listeners.delete(listener);
      if (listeners.size === 0 && this.listeners.get(client) === listeners) { this.listeners.delete(client); }
    };
  }

  private emit(id: number, paused: boolean | undefined): void {
    if (this.client === null) { return; }
    this.listeners.get(this.client)?.forEach((listener: StateListener): void => { listener(id, paused); });
  }

  private subscribe(client: TdClient): void {
    if (this.subscriptions.length > 0) { return; }
    this.subscriptions.push(client.onUpdate('updateFile', (u: TdObject): void => {
      const file = u['file'] as TdObject | undefined;
      if (this.client === client && file !== undefined) { this.updateFile(file); }
    }));
    this.subscriptions.push(client.onUpdate('updateFileDownload', (u: TdObject): void => {
      if (this.client === client) { this.managerUpdate(u); }
    }));
    this.subscriptions.push(client.onUpdate('updateFileAddedToDownloads', (u: TdObject): void => {
      const file = u['file_download'] as TdObject | undefined;
      if (this.client !== client || file === undefined) { return; }
      const task = this.tasks.get(file['file_id'] as number);
      if (task !== undefined) {
        const wasPending = task.removalPending;
        task.membership++;
        task.removalPending = false;
        this.managerUpdate(file);
        if (wasPending && !task.completed) { this.progress(task); }
      }
    }));
    this.subscriptions.push(client.onUpdate('updateFileRemovedFromDownloads', (u: TdObject): void => {
      const task = this.tasks.get(u['file_id'] as number);
      if (this.client !== client || task === undefined || task.removalPending) { return; }
      // TDLib re-registers an existing file by emitting Removed and Added in the
      // same manager operation. Both updates precede a subsequent local getFile reply.
      const finish = this.afterFileRemoval(client, task.fileId);
      task.removalPending = true;
      const req: TdRequest = { '@type': 'getFile' };
      req['file_id'] = task.fileId;
      client.send(req).then(finish, finish);
    }));
  }

  // Capture at the start of deletion. A late success must not remove a new enrollment of this file.
  afterFileRemoval(client: TdClient, fileId: number): () => void {
    const task = this.tasks.get(fileId);
    const membership = task?.membership;
    return (): void => {
      if (this.client === client && task !== undefined && this.tasks.get(fileId) === task &&
        task.membership === membership) { this.discard(task); }
    };
  }

  private managerUpdate(file: TdObject): void {
    const task = this.tasks.get(file['file_id'] as number);
    if (task === undefined || task.removalPending || task.completed) { return; }
    task.confirmed = true;
    const name = downloadFileName(file['message'] as TdObject | undefined, task.fileId);
    const renamed = name !== '' && name !== task.name;
    if (renamed) { task.name = name; }
    if (byteCount(file['complete_date']) > 0) { this.complete(task); return; }
    if (typeof file['is_paused'] === 'boolean') {
      this.applyPaused(task, file['is_paused'] as boolean);
    }
    if (renamed) { this.progress(task); }
  }

  private updateFile(file: TdObject, fromUpdate: boolean = true): void {
    const task = this.tasks.get(file['id'] as number);
    const local = file['local'] as TdObject | undefined;
    if (task === undefined || task.removalPending || local === undefined) { return; }
    const done: boolean = local['is_downloading_completed'] === true;
    if (task.completed && !done) { return; }
    const rawActive = local['is_downloading_active'];
    if (done) {
      task.active = false;
    } else if (typeof rawActive === 'boolean' &&
      (fromUpdate ? ((rawActive as boolean) || task.attempt === 0) : (rawActive as boolean))) {
      task.active = rawActive as boolean;
    }
    const bytes = Math.max(byteCount(local['downloaded_size']), byteCount(local['downloaded_prefix_size']));
    const downloaded = Math.max(task.downloaded, bytes);
    // Done files with an unknown advertised size still carry their actual byte count.
    const total = byteCount(file['size']) || (done ? bytes : 0) || byteCount(file['expected_size']) || task.total;
    const changed: boolean = downloaded !== task.downloaded || total !== task.total;
    task.downloaded = downloaded;
    task.total = total;
    if (done && !task.completed) { this.complete(task); }
    else if (changed && task.completed) { this.show(task); } // Manager completion sometimes arrives first.
    else if (changed) { this.progress(task); }
  }

  private complete(task: ManualTask): void {
    this.clearTimer(task);
    task.completed = true;
    task.paused = false;
    this.updateLease(task);
    this.show(task);
    task.timer = setTimeout((): void => {
      if (this.tasks.get(task.fileId) === task) { this.discard(task); }
    }, COMPLETION_DISPLAY_MS);
    this.emit(task.fileId, undefined);
  }

  private applyPaused(task: ManualTask, paused: boolean): void {
    task.revision++;
    if (task.paused === paused) { return; }
    task.paused = paused;
    task.active = !paused;
    this.updateLease(task);
    this.show(task);
    this.emit(task.fileId, paused);
  }

  // Capture before sending an external manager request. A newer manager push or a new task using
  // the same file ID takes precedence over the eventual 'ok' (which carries no state of its own).
  afterManagerPauseAll(client: TdClient, paused: boolean): () => void {
    const revisions: Map<ManualTask, number> = new Map<ManualTask, number>();
    if (client === this.client) {
      this.tasks.forEach((task: ManualTask): void => {
        if (!task.completed) {
          revisions.set(task, ++task.revision);
        }
      });
    }
    return (): void => {
      if (this.client !== client) { return; }
      revisions.forEach((revision: number, task: ManualTask): void => {
        if (this.tasks.get(task.fileId) === task && !task.completed && task.revision === revision) {
          this.applyPaused(task, paused);
        }
      });
    };
  }

  async action(fileId: number, token: string, paused: boolean): Promise<void> {
    const task = this.tasks.get(fileId);
    if (this.client === null || task === undefined || task.token !== token) { return; }
    await this.control(this.client, fileId, paused);
  }

  async control(client: TdClient, fileId: number, paused: boolean, force: boolean = false): Promise<void> {
    const task = this.tasks.get(fileId);
    if (this.client !== client || task === undefined || task.completed) { return; }
    if (!force && task.controlling !== null && task.controlTarget === paused) { await task.controlling; return; }
    if (!force && task.controlling === null && task.paused === paused) { return; }
    // The manager can publish the new state before replying to the request. A tap on the new
    // button must send the opposite command immediately, without waiting for the older reply.
    const revision: number = ++task.revision;
    task.controlTarget = paused;
    const work: Promise<void> = setDownloadPaused(client, fileId, paused);
    task.controlling = work;
    if (paused) {
      // TDLib gives downloadFile (preview/prefetch) owner 0 while the manager holds a separate
      // internal download ID. Dispatch both stops together before any subsequent resume.
      const cancel: TdRequest = { '@type': 'cancelDownloadFile' };
      cancel['file_id'] = fileId;
      cancel['only_if_pending'] = false;
      client.send(cancel).catch((e: Error): void => { logW(`Manual download cancel active transfer: ${e.message}`); });
    }
    try {
      await work;
      if (this.tasks.get(fileId) === task && !task.completed && task.revision === revision) {
        this.applyPaused(task, paused);
      }
    } finally {
      if (task.controlling === work) { task.controlling = null; }
    }
  }

  private updateLease(task: ManualTask): void {
    if (task.completed || task.paused) {
      if (task.lease !== 0) { releaseTransferKeepAlive(task.lease); task.lease = 0; }
    } else if (task.lease === 0 && this.context !== null) {
      task.lease = acquireTransferKeepAlive(this.context);
    }
  }

  private clearTimer(task: ManualTask): void {
    if (task.timer !== -1) { clearTimeout(task.timer); task.timer = -1; }
  }

  private progress(task: ManualTask): void {
    const previous = task.lastNotice;
    if (previous === null) { this.show(task); return; }
    const knownSize = task.total > 0;
    const significant = knownSize !== (previous.total > 0) || (knownSize ?
      Math.abs(progressPercent(task.downloaded, task.total, false) -
        progressPercent(previous.downloaded, previous.total, false)) >= PROGRESS_PERCENT_STEP :
      task.downloaded - previous.downloaded >= UNKNOWN_SIZE_STEP_BYTES);
    const due = task.lastPublish + (significant ? DOWNLOAD_NOTICE_PROGRESS_INTERVAL_MS : PROGRESS_MAX_WAIT_MS);
    // Keep the existing deadline through a burst. A milestone can bring a pending
    // small update forward. Its callback always reads the latest byte counters.
    if (task.timer !== -1 && task.progressDue <= due) { return; }
    if (displayFileName(task.name) === previous.fileName &&
      manualDownloadProgressText(task.downloaded, task.total, false) === task.lastProgressText) { return; }
    this.clearTimer(task);
    const delay = due - Date.now();
    if (delay <= 0) { this.show(task); return; }
    task.progressDue = due;
    task.timer = setTimeout((): void => {
      task.timer = -1;
      if (this.tasks.get(task.fileId) === task && !task.completed && !task.removalPending) { this.show(task); }
    }, delay);
  }

  private show(task: ManualTask): void {
    if (!task.completed) { this.clearTimer(task); }
    const name = displayFileName(task.name);
    const progressText = manualDownloadProgressText(task.downloaded, task.total, task.completed);
    const previous = task.lastNotice;
    if (previous !== null && name === previous.fileName && task.paused === previous.paused &&
      task.completed === previous.completed && progressText === task.lastProgressText) { return; }
    const notice: ManualDownloadNotice = {
      fileId: task.fileId, fileName: name, total: task.total,
      downloaded: task.downloaded, paused: task.paused, completed: task.completed, token: task.token
    };
    task.lastPublish = Date.now();
    task.lastNotice = notice;
    task.lastProgressText = progressText;
    manualDownloadNotifier.show(notice).catch((e: Error): void => {
      if (task.lastNotice === notice) { task.lastProgressText = ''; }
      logW(`Manual download notice: ${e.message}`);
    });
  }

  private discard(task: ManualTask): void {
    this.tasks.delete(task.fileId);
    this.clearTimer(task);
    if (task.lease !== 0) { releaseTransferKeepAlive(task.lease); task.lease = 0; }
    manualDownloadNotifier.remove(task.fileId).catch((e: Error): void => { logW(`Manual download notice removal: ${e.message}`); });
    if (this.tasks.size === 0) { this.unsubscribe(); }
    if (!task.completed) { this.emit(task.fileId, undefined); }
  }

  private unsubscribe(): void {
    this.subscriptions.forEach((unsubscribe: () => void): void => { unsubscribe(); });
    this.subscriptions = [];
  }

  reset(): void {
    this.tasks.forEach((task: ManualTask): void => { this.discard(task); });
    if (this.client !== null) { this.listeners.delete(this.client); }
    this.context = null;
    this.client = null;
  }
}

export const manualDownloadNotifications: ManualDownloadNotifications = new ManualDownloadNotifications();
