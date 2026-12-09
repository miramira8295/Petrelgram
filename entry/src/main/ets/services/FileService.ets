import { TdClient, TimerFns } from '../tdkit/TdClient';
import { TdObject, TdRequest, TdError } from '../tdkit/TdTypes';
import { ChatStore } from '../store/ChatStore';
import { AVATAR_DOWNLOAD_PRIORITY } from '../util/downloadPriority';
import { dcIdOfFile, pickNextFileForDc, recordFileDc } from '../util/fileDcHint';
import { transferCoordinator } from './TransferCoordinator';
import { logE } from '../util/log';
import { publishAvatarFile } from '../util/avatarFileChannel';

const AVATAR_PRIORITY: number = AVATAR_DOWNLOAD_PRIORITY;
const RETRY_DELAYS_MS: number[] = [2000, 5000, 15000];
const COMPLETED_AVATAR_CAP: number = 2048;
const MAX_ACTIVE_AVATARS: number = 8;
const MAX_ACTIVE_AVATARS_SLOW: number = 4;
const MAX_ACTIVE_AVATARS_PER_DC: number = 4;
const MAX_ACTIVE_AVATARS_PER_DC_SLOW: number = 2;
const AVATAR_INFLIGHT_LEASE_MS: number = 15000;

export class FileService {
  private client: TdClient;
  private store: ChatStore;
  // A TDLib file can be reused by more than one chat. Keeping only one chat
  // here makes the last request steal the update, leaving earlier rows on
  // initials until their detail page downloads the same file again.
  private fileToChats: Map<number, Set<number>> = new Map();
  private requested: Set<number> = new Set();
  private activeAvatars: Map<number, number> = new Map();
  private avatarQueue: number[] = [];
  private avatarQueued: Set<number> = new Set();
  private completedPaths: Map<number, string> = new Map();
  // updateFile 是全局的（视频、图片、文档都会来），只有这里认领过的 file id
  // 才记路径 —— 否则 completedPaths 会把整个会话的媒体全存进来。
  private avatarFiles: Set<number> = new Set();
  private chatToFile: Map<number, number> = new Map();
  private prefetchedFiles: Set<number> = new Set();
  private retryTimers: Map<number, number> = new Map();
  private failures: Map<number, number> = new Map();
  private timer: TimerFns;
  private closed: boolean = false;
  private batchingAvatars: boolean = false;
  private connectionReady: boolean = false;
  private offFile: () => void;
  private offAvatars: () => void;
  private offConnection: () => void;
  private offSlowNetwork: () => void;
  private offFullscreenFocus: () => void;

  constructor(client: TdClient, store: ChatStore, timer?: TimerFns) {
    this.client = client;
    this.store = store;
    this.timer = timer ?? {
      setTimeout: (cb: () => void, ms: number): number => setTimeout(cb, ms),
      clearTimeout: (id: number): void => clearTimeout(id)
    };
    this.offFile = client.onUpdate('updateFile', (u: TdObject) => this.onFile(u));
    this.offConnection = client.onUpdate('updateConnectionState', (u: TdObject): void => {
      const state = u['state'] as TdObject | undefined;
      const ready: boolean = state?.['@type'] === 'connectionStateReady';
      const recovered: boolean = ready && !this.connectionReady;
      this.connectionReady = ready;
      if (recovered) { this.retryFailedAvatars(); }
    });
    this.offAvatars = store.subscribeAvatars((ids: number[]): void => {
      this.batchingAvatars = true;
      try {
        for (const id of ids) { this.syncChatAvatar(id); }
      } finally {
        this.batchingAvatars = false;
      }
      this.pumpAvatars();
    });
    this.offSlowNetwork = transferCoordinator.subscribeSlowNetwork((): void => {
      if (!this.closed) { this.pumpAvatars(); }
    });
    this.offFullscreenFocus = transferCoordinator.subscribeFullscreenFocus((active: boolean): void => {
      if (!this.closed && !active) { this.pumpAvatars(); }
    });
  }

  close(): void {
    if (this.closed) { return; }
    this.closed = true;
    this.offFullscreenFocus();
    this.offSlowNetwork();
    this.offAvatars();
    this.offFile();
    this.offConnection();
    this.activeAvatars.forEach((timerId: number): void => this.timer.clearTimeout(timerId));
    this.activeAvatars.clear();
    this.avatarQueue = [];
    this.avatarQueued.clear();
    this.retryTimers.forEach((id: number): void => this.timer.clearTimeout(id));
    this.retryTimers.clear();
    this.failures.clear();
    this.fileToChats.clear();
    this.chatToFile.clear();
    this.requested.clear();
    this.completedPaths.clear();
    this.avatarFiles.clear();
    this.prefetchedFiles.clear();
  }

  private syncChatAvatar(chatId: number): void {
    const entry = this.store.entryOf(chatId);
    this.detachPreviousPhoto(chatId, entry?.photoFileId ?? 0);
    if (entry !== undefined && entry.photoFileId !== 0 && entry.avatarPath === '') {
      this.requestAvatar(chatId, entry.photoFileId);
    }
  }

  private detachPreviousPhoto(chatId: number, fileId: number): void {
    const previous = this.chatToFile.get(chatId);
    if (previous === undefined || previous === fileId) { return; }
    this.chatToFile.delete(chatId);
    const ids = this.fileToChats.get(previous);
    ids?.delete(chatId);
    if (ids?.size === 0) { this.fileToChats.delete(previous); }
    if (!this.hasConsumer(previous)) {
      this.cancelRetry(previous);
      this.failures.delete(previous);
      if (this.avatarQueued.delete(previous)) {
        const qIdx: number = this.avatarQueue.indexOf(previous);
        if (qIdx >= 0) { this.avatarQueue.splice(qIdx, 1); }
        this.requested.delete(previous);
      }
    }
  }

  private hasConsumer(fileId: number): boolean {
    return this.prefetchedFiles.has(fileId) || (this.fileToChats.get(fileId)?.size ?? 0) > 0;
  }

  // 头像文件的本地路径（''=还没下完）。按 file id 直接取，不经会话条目 ——
  // 群消息通知要的是发信人头像，而发信人未必有对应的私聊会话。
  avatarPathOf(fileId: number): string {
    return this.completedPaths.get(fileId) ?? '';
  }

  // 只下载、不绑定任何会话条目。下完后 avatarPathOf 就能取到。
  prefetchAvatar(fileId: number): void {
    if (this.closed || fileId === 0) { return; }
    this.prefetchedFiles.add(fileId);
    this.avatarFiles.add(fileId);
    this.ensureDownload(fileId);
  }

  requestAvatar(chatId: number, fileId: number): void {
    if (this.closed || fileId === 0) {
      return;
    }
    this.detachPreviousPhoto(chatId, fileId);
    this.chatToFile.set(chatId, fileId);
    this.avatarFiles.add(fileId);
    let chatIds = this.fileToChats.get(fileId);
    if (chatIds === undefined) {
      chatIds = new Set<number>();
      this.fileToChats.set(fileId, chatIds);
    }
    chatIds.add(chatId);
    const completedPath = this.completedPaths.get(fileId) ?? '';
    if (completedPath !== '') {
      if (this.store.photoFileIdOf(chatId) === fileId) {
        this.store.setAvatarPath(chatId, completedPath);
      }
      return;
    }
    this.ensureDownload(fileId);
  }

  private ensureDownload(fileId: number): void {
    if (this.closed || this.completedPaths.has(fileId) || this.requested.has(fileId) ||
      this.activeAvatars.has(fileId) || this.avatarQueued.has(fileId) ||
      this.retryTimers.has(fileId) || (this.failures.get(fileId) ?? 0) > RETRY_DELAYS_MS.length) { return; }
    this.requested.add(fileId);
    this.avatarQueued.add(fileId);
    this.avatarQueue.push(fileId);
    if (!this.batchingAvatars) {
      this.pumpAvatars();
    }
  }

  private pumpAvatars(): void {
    if (transferCoordinator.isFullscreenFocus()) {
      return;
    }
    const slow: boolean = transferCoordinator.downloadSpeed.isSlowNetwork();
    const maxActive: number = slow ? MAX_ACTIVE_AVATARS_SLOW : MAX_ACTIVE_AVATARS;
    const maxPerDc: number = slow ? MAX_ACTIVE_AVATARS_PER_DC_SLOW : MAX_ACTIVE_AVATARS_PER_DC;
    const activeDcCounts: Map<number, number> = new Map<number, number>();
    this.activeAvatars.forEach((_timerId: number, activeFileId: number): void => {
      const dc: number = dcIdOfFile(activeFileId);
      if (dc > 0) {
        activeDcCounts.set(dc, (activeDcCounts.get(dc) ?? 0) + 1);
      }
    });
    while (!this.closed && this.activeAvatars.size < maxActive && this.avatarQueue.length > 0) {
      const idx: number = pickNextFileForDc(this.avatarQueue, (id: number): number => id, activeDcCounts, maxPerDc);
      if (idx < 0) {
        break;
      }
      const fileId: number = this.avatarQueue.splice(idx, 1)[0];
      this.avatarQueued.delete(fileId);
      if (!this.hasConsumer(fileId) || this.completedPaths.has(fileId)) {
        this.requested.delete(fileId);
        continue;
      }
      const dc: number = dcIdOfFile(fileId);
      if (dc > 0) {
        activeDcCounts.set(dc, (activeDcCounts.get(dc) ?? 0) + 1);
      }
      this.download(fileId);
    }
  }

  private settleAvatar(fileId: number): void {
    const timerId: number | undefined = this.activeAvatars.get(fileId);
    if (timerId === undefined) {
      return;
    }
    this.timer.clearTimeout(timerId);
    this.activeAvatars.delete(fileId);
    this.pumpAvatars();
  }

  private cancelRetry(fileId: number): void {
    const id = this.retryTimers.get(fileId);
    if (id !== undefined) {
      this.timer.clearTimeout(id);
      this.retryTimers.delete(fileId);
    }
  }

  private retryFailedAvatars(): void {
    const ids = Array.from(this.failures.keys());
    for (const id of ids) {
      this.cancelRetry(id);
      this.failures.delete(id);
      if (this.hasConsumer(id)) { this.ensureDownload(id); }
    }
  }

  private scheduleRetry(fileId: number): void {
    if (!this.hasConsumer(fileId) || this.completedPaths.has(fileId)) { return; }
    const failures = (this.failures.get(fileId) ?? 0) + 1;
    this.failures.set(fileId, failures);
    if (failures > RETRY_DELAYS_MS.length) { return; }
    this.retryTimers.set(fileId, this.timer.setTimeout((): void => {
      this.retryTimers.delete(fileId);
      if (this.hasConsumer(fileId)) { this.ensureDownload(fileId); }
    }, RETRY_DELAYS_MS[failures - 1]));
  }

  private download(fileId: number): void {
    const req: TdRequest = { '@type': 'downloadFile' };
    req['file_id'] = fileId;
    req['priority'] = AVATAR_PRIORITY;
    const leaseId: number = this.timer.setTimeout((): void => {
      this.settleAvatar(fileId);
    }, AVATAR_INFLIGHT_LEASE_MS);
    this.activeAvatars.set(fileId, leaseId);
    // The response carries the file's current state. Files TDLib already
    // downloaded (e.g. small profile photos fetched during loadChats) come
    // back complete here and emit NO further updateFile, so we must apply the
    // response directly — relying on updateFile alone would miss them.
    this.client.send(req).then((file: TdObject) => {
      if (this.closed) { return; }
      this.applyFile(file);
      if (this.activeAvatars.get(fileId) === leaseId) {
        const local = file['local'] as TdObject | undefined;
        const done: boolean = local !== undefined && local['is_downloading_completed'] === true;
        const inactive: boolean = local !== undefined && local['is_downloading_active'] === false;
        if (local === undefined || done || inactive) {
          this.settleAvatar(fileId);
        }
      }
    }).catch((e: TdError) => {
      if (this.closed) { return; }
      logE(`FileService.downloadFile ${fileId} failed: ${e.message}`);
      this.requested.delete(fileId);
      if (this.activeAvatars.get(fileId) === leaseId) {
        this.settleAvatar(fileId);
      }
      this.scheduleRetry(fileId);
    });
  }

  private onFile(update: TdObject): void {
    const file = update['file'] as TdObject | undefined;
    if (file === undefined) {
      return;
    }
    recordFileDc(file);
    this.applyFile(file);
  }

  private applyFile(file: TdObject): void {
    if (this.closed) { return; }
    recordFileDc(file);
    const id = file['id'] as number | undefined;
    if (id === undefined) {
      return;
    }
    if (!this.avatarFiles.has(id)) {
      return; // 不是我们认领的头像文件（updateFile 是全局的）
    }
    const local = file['local'] as TdObject | undefined;
    if (local === undefined) {
      return;
    }
    const done = (local['is_downloading_completed'] as boolean | undefined) ?? false;
    const path = (local['path'] as string | undefined) ?? '';
    if (this.activeAvatars.has(id) && ((done && path !== '') || local['is_downloading_active'] === false)) {
      this.settleAvatar(id);
    }
    if (!done || path === '') {
      return;
    }
    // 路径先记下来：prefetchAvatar 拉的头像没有绑定会话，下面的循环走不到，
    // 但 avatarPathOf 得能取到它。
    this.completedPaths.delete(id);
    this.completedPaths.set(id, path);
    this.trimCompletedAvatars();
    this.requested.delete(id);
    this.cancelRetry(id);
    this.failures.delete(id);
    // 按 file id 发一条：prefetchAvatar 拉来的头像不绑任何会话，下面那个循环
    // 走不到，订阅方（如 @ 弹窗的 LiveUserAvatar）只能从这里知道图到了。
    publishAvatarFile(id, path);
    const chatIds = this.fileToChats.get(id);
    if (chatIds === undefined) {
      return;
    }
    for (const chatId of chatIds) {
      // Ignore a late completion from the chat's previous photo.
      if (this.store.photoFileIdOf(chatId) === id) {
        this.store.setAvatarPath(chatId, path);
      }
    }
  }

  private trimCompletedAvatars(): void {
    if (this.completedPaths.size <= COMPLETED_AVATAR_CAP) {
      return;
    }
    const iter = this.completedPaths.keys();
    while (this.completedPaths.size > COMPLETED_AVATAR_CAP) {
      const step = iter.next();
      if (step.done) { break; }
      const candidate: number = step.value;
      if (!this.fileToChats.has(candidate) && !this.requested.has(candidate) &&
        !this.retryTimers.has(candidate)) {
        this.completedPaths.delete(candidate);
        this.avatarFiles.delete(candidate);
        this.prefetchedFiles.delete(candidate);
      }
    }
  }
}
