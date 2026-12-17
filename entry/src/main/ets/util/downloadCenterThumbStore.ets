import { getTdClient } from '../tdkit/Globals';
import { TdClient } from '../tdkit/TdClient';
import { TdError, TdObject, TdRequest } from '../tdkit/TdTypes';
import { DownloadThumbInfo, extractDownloadThumb } from '../store/DownloadApi';
import { publishThumbPath, thumbPathFor } from './mediaThumbChannel';
import { THUMBNAIL_PRIORITY } from './downloadPriority';
import { logW } from './log';

// 下载中心可见行的缩略图懒加载器（按需拉取，受限于 4 路并发 + 账号纪元隔离）。
//
// 职责：
//   1. requestThumbFile(fileId)：先 getFile 查本地是否已下完（秒命中，不发 downloadFile），
//      未完成则按 THUMBNAIL_PRIORITY(16) 发起 downloadFile，通过 updateFile 收路径写入 mediaThumbChannel；
//   2. requestMessageThumb(chatId, messageId, fileId)：对历史缓存（仅有 chatId/messageId 而无缩略图）
//      调用 getMessage 补提取 thumbFileId / thumbPath / miniThumb，并在必要时串联下载缩略图；
//   3. 切换账号（TdClient 实例变化）时自动丢弃旧请求并重置队列、租赁定时器与本地缓存。

export interface ResolvedMsgThumb {
  thumbFileId: number;
  thumbPath: string;
  miniThumb: string;
}

export interface ThumbLoaderDeps {
  getClient?: () => TdClient;
  lookupThumb?: (fileId: number) => string;
  publishThumb?: (fileId: number, path: string) => void;
  extractThumb?: (message: TdObject | undefined, fileId: number) => DownloadThumbInfo;
}

interface MsgThumbJob {
  key: string;
  chatId: number;
  messageId: number;
  fileId: number;
}

const MAX_CONCURRENT_MSG: number = 4;
const MAX_CONCURRENT_FILE: number = 4;
const MSG_CACHE_CAP: number = 512;
const DOWNLOAD_LEASE_MS: number = 15000;
const DC_THUMB_PRIORITY: number = THUMBNAIL_PRIORITY;

function msgKey(chatId: number, messageId: number, fileId: number): string {
  return `${chatId}:${messageId}:${fileId}`;
}

function completedPathOf(file: TdObject | undefined): string {
  if (file === undefined) {
    return '';
  }
  const local = file['local'] as TdObject | undefined;
  if (local === undefined || (local['is_downloading_completed'] as boolean | undefined) !== true) {
    return '';
  }
  const path = local['path'] as string | undefined;
  return typeof path === 'string' ? path : '';
}

function isDownloadingActiveOf(file: TdObject | undefined): boolean {
  if (file === undefined) {
    return false;
  }
  const local = file['local'] as TdObject | undefined;
  return local !== undefined && (local['is_downloading_active'] as boolean | undefined) === true;
}

export class DownloadCenterThumbLoader {
  private readonly getClient: () => TdClient;
  private readonly lookupThumb: (fileId: number) => string;
  private readonly publishThumb: (fileId: number, path: string) => void;
  private readonly extractThumb: (message: TdObject | undefined, fileId: number) => DownloadThumbInfo;

  private boundClient: TdClient | null = null;
  private unsubFile: (() => void) | null = null;

  private msgCache: Map<string, ResolvedMsgThumb> = new Map<string, ResolvedMsgThumb>();
  private msgInFlight: Set<string> = new Set<string>();
  private msgQueued: Set<string> = new Set<string>();
  private msgQueue: MsgThumbJob[] = [];
  private msgSubs: Map<string, Set<(info: ResolvedMsgThumb) => void>> =
    new Map<string, Set<(info: ResolvedMsgThumb) => void>>();

  private fileInFlight: Set<number> = new Set<number>();
  private fileQueued: Set<number> = new Set<number>();
  private fileQueue: number[] = [];
  private fileFailed: Set<number> = new Set<number>();
  private fileFailSubs: Map<number, Set<(fileId: number) => void>> =
    new Map<number, Set<(fileId: number) => void>>();
  private activeDownloads: Map<number, number> = new Map<number, number>();

  constructor(deps?: ThumbLoaderDeps) {
    this.getClient = deps?.getClient ?? ((): TdClient => getTdClient());
    this.lookupThumb = deps?.lookupThumb ?? ((fileId: number): string => thumbPathFor(fileId));
    this.publishThumb = deps?.publishThumb ?? ((fileId: number, path: string): void => {
      publishThumbPath(fileId, path);
    });
    this.extractThumb = deps?.extractThumb ??
      ((message: TdObject | undefined, fileId: number): DownloadThumbInfo => extractDownloadThumb(message, fileId));
  }

  private ensureClient(): TdClient {
    const client: TdClient = this.getClient();
    if (client === this.boundClient) {
      return client;
    }
    this.resetForClient(client);
    return client;
  }

  private resetForClient(client: TdClient): void {
    this.unsubFile?.();
    this.unsubFile = null;
    this.activeDownloads.forEach((timerId: number): void => {
      clearTimeout(timerId);
    });
    this.activeDownloads.clear();
    this.msgCache.clear();
    this.msgInFlight.clear();
    this.msgQueued.clear();
    this.msgQueue = [];
    this.msgSubs.clear();
    this.fileInFlight.clear();
    this.fileQueued.clear();
    this.fileQueue = [];
    this.fileFailed.clear();
    this.fileFailSubs.clear();
    this.boundClient = client;
    this.unsubFile = client.onUpdate('updateFile', (u: TdObject): void => {
      if (client !== this.boundClient) {
        return;
      }
      const file = u['file'] as TdObject | undefined;
      if (file === undefined) {
        return;
      }
      const id: number = (file['id'] as number | undefined) ?? 0;
      if (id <= 0 || !this.activeDownloads.has(id)) {
        return;
      }
      const path: string = completedPathOf(file);
      if (path !== '') {
        this.publishThumb(id, path);
        this.finishFile(client, id);
        return;
      }
      if (!isDownloadingActiveOf(file)) {
        this.markFileFailed(client, id);
        this.finishFile(client, id);
      }
    });
  }

  isThumbFileFailed(fileId: number): boolean {
    if (fileId <= 0) {
      return false;
    }
    this.ensureClient();
    return this.fileFailed.has(fileId);
  }

  subscribeThumbFileFailed(fileId: number, cb: (fileId: number) => void): () => void {
    if (fileId <= 0) {
      return (): void => {};
    }
    this.ensureClient();
    let listeners: Set<(fileId: number) => void> | undefined = this.fileFailSubs.get(fileId);
    if (listeners === undefined) {
      listeners = new Set<(fileId: number) => void>();
      this.fileFailSubs.set(fileId, listeners);
    }
    listeners.add(cb);
    return (): void => {
      const current: Set<(fileId: number) => void> | undefined = this.fileFailSubs.get(fileId);
      if (current !== undefined) {
        current.delete(cb);
        if (current.size === 0) {
          this.fileFailSubs.delete(fileId);
        }
      }
    };
  }

  requestThumbFile(fileId: number): void {
    if (fileId <= 0) {
      return;
    }
    const client: TdClient = this.ensureClient();
    if (this.lookupThumb(fileId) !== '') {
      return;
    }
    if (this.fileFailed.has(fileId)) {
      this.notifyFileFailed(client, fileId);
      return;
    }
    if (this.fileInFlight.has(fileId) || this.fileQueued.has(fileId)) {
      return;
    }
    this.fileQueued.add(fileId);
    this.fileQueue.push(fileId);
    this.pumpFiles();
  }

  private notifyFileFailed(client: TdClient, fileId: number): void {
    if (client !== this.boundClient) {
      return;
    }
    const listeners: Set<(fileId: number) => void> | undefined = this.fileFailSubs.get(fileId);
    if (listeners !== undefined) {
      Array.from(listeners).forEach((cb: (id: number) => void): void => { cb(fileId); });
    }
  }

  private markFileFailed(client: TdClient, fileId: number): void {
    if (client !== this.boundClient) {
      return;
    }
    this.fileFailed.add(fileId);
    this.notifyFileFailed(client, fileId);
  }

  private pumpFiles(): void {
    const client: TdClient | null = this.boundClient;
    if (client === null) {
      return;
    }
    while (this.fileInFlight.size < MAX_CONCURRENT_FILE && this.fileQueue.length > 0) {
      const id: number | undefined = this.fileQueue.shift();
      if (id === undefined) {
        break;
      }
      this.fileQueued.delete(id);
      if (this.lookupThumb(id) !== '' || this.fileFailed.has(id) || this.fileInFlight.has(id)) {
        continue;
      }
      this.fileInFlight.add(id);
      this.runThumbFile(client, id);
    }
  }

  private runThumbFile(client: TdClient, fileId: number): void {
    const getReq: TdRequest = { '@type': 'getFile' };
    getReq['file_id'] = fileId;
    client.send(getReq).then((fileObj: TdObject): void => {
      if (client !== this.boundClient) {
        return;
      }
      const existingPath: string = completedPathOf(fileObj);
      if (existingPath !== '') {
        this.publishThumb(fileId, existingPath);
        this.finishFile(client, fileId);
        return;
      }
      const dlReq: TdRequest = { '@type': 'downloadFile' };
      dlReq['file_id'] = fileId;
      dlReq['priority'] = DC_THUMB_PRIORITY;
      dlReq['offset'] = 0;
      dlReq['limit'] = 0;
      dlReq['synchronous'] = false;
      client.send(dlReq).then((dlObj: TdObject): void => {
        if (client !== this.boundClient) {
          return;
        }
        const dlPath: string = completedPathOf(dlObj);
        if (dlPath !== '') {
          this.publishThumb(fileId, dlPath);
          this.finishFile(client, fileId);
          return;
        }
        if (this.lookupThumb(fileId) !== '') {
          this.finishFile(client, fileId);
          return;
        }
        const timerId: number = setTimeout((): void => {
          if (client !== this.boundClient || !this.activeDownloads.has(fileId)) {
            return;
          }
          this.markFileFailed(client, fileId);
          this.finishFile(client, fileId);
        }, DOWNLOAD_LEASE_MS);
        this.activeDownloads.set(fileId, timerId);
      }).catch((err: Object): void => {
        this.handleFileRpcError(client, fileId, err);
      });
    }).catch((err: Object): void => {
      this.handleFileRpcError(client, fileId, err);
    });
  }

  private handleFileRpcError(client: TdClient, fileId: number, err: Object): void {
    if (client !== this.boundClient) {
      return;
    }
    const tdError = err as TdError | undefined;
    const code: number = tdError !== undefined && typeof tdError.code === 'number' ? tdError.code : 0;
    const msg: string = tdError !== undefined && typeof tdError.message === 'string' ? tdError.message : '';
    if (code !== 404 && code !== 400) {
      logW(`DownloadCenterThumbLoader.file(${fileId}) failed: code=${code} msg=${msg}`);
    }
    this.markFileFailed(client, fileId);
    this.finishFile(client, fileId);
  }

  private finishFile(client: TdClient, fileId: number): void {
    if (client !== this.boundClient) {
      return;
    }
    const timerId: number | undefined = this.activeDownloads.get(fileId);
    if (timerId !== undefined) {
      clearTimeout(timerId);
      this.activeDownloads.delete(fileId);
    }
    this.fileInFlight.delete(fileId);
    this.pumpFiles();
  }

  cachedMessageThumb(chatId: number, messageId: number, fileId: number = 0): ResolvedMsgThumb | undefined {
    if (chatId === 0 || messageId === 0) {
      return undefined;
    }
    this.ensureClient();
    const cached: ResolvedMsgThumb | undefined = this.msgCache.get(msgKey(chatId, messageId, fileId));
    if (cached === undefined) {
      return undefined;
    }
    if (cached.thumbPath === '' && cached.thumbFileId > 0) {
      const knownPath: string = this.lookupThumb(cached.thumbFileId);
      if (knownPath !== '') {
        return { thumbFileId: cached.thumbFileId, thumbPath: knownPath, miniThumb: cached.miniThumb };
      }
    }
    return cached;
  }

  subscribeMessageThumb(
    chatId: number, messageId: number, fileId: number, cb: (info: ResolvedMsgThumb) => void
  ): () => void {
    if (chatId === 0 || messageId === 0) {
      return (): void => {};
    }
    this.ensureClient();
    const key: string = msgKey(chatId, messageId, fileId);
    const cached: ResolvedMsgThumb | undefined = this.cachedMessageThumb(chatId, messageId, fileId);
    if (cached !== undefined) {
      cb(cached);
    }
    let listeners: Set<(info: ResolvedMsgThumb) => void> | undefined = this.msgSubs.get(key);
    if (listeners === undefined) {
      listeners = new Set<(info: ResolvedMsgThumb) => void>();
      this.msgSubs.set(key, listeners);
    }
    listeners.add(cb);
    return (): void => {
      const current: Set<(info: ResolvedMsgThumb) => void> | undefined = this.msgSubs.get(key);
      if (current !== undefined) {
        current.delete(cb);
        if (current.size === 0) {
          this.msgSubs.delete(key);
        }
      }
    };
  }

  requestMessageThumb(chatId: number, messageId: number, fileId: number = 0): void {
    if (chatId === 0 || messageId === 0) {
      return;
    }
    this.ensureClient();
    const key: string = msgKey(chatId, messageId, fileId);
    if (this.msgCache.has(key) || this.msgInFlight.has(key) || this.msgQueued.has(key)) {
      return;
    }
    this.msgQueued.add(key);
    this.msgQueue.push({ key: key, chatId: chatId, messageId: messageId, fileId: fileId });
    this.pumpMessages();
  }

  private pumpMessages(): void {
    const client: TdClient | null = this.boundClient;
    if (client === null) {
      return;
    }
    while (this.msgInFlight.size < MAX_CONCURRENT_MSG && this.msgQueue.length > 0) {
      const job = this.msgQueue.shift();
      if (job === undefined) {
        break;
      }
      this.msgQueued.delete(job.key);
      if (this.msgCache.has(job.key) || this.msgInFlight.has(job.key)) {
        continue;
      }
      this.msgInFlight.add(job.key);
      this.runMessageLookup(client, job.key, job.chatId, job.messageId, job.fileId);
    }
  }

  private runMessageLookup(client: TdClient, key: string, chatId: number, messageId: number, fileId: number): void {
    const req: TdRequest = { '@type': 'getMessage' };
    req['chat_id'] = chatId;
    req['message_id'] = messageId;
    client.send(req).then((msg: TdObject): void => {
      if (client !== this.boundClient) {
        return;
      }
      const extracted: DownloadThumbInfo = this.extractThumb(msg, fileId);
      let thumbPath: string = extracted.path;
      if (extracted.fileId > 0) {
        if (thumbPath !== '') {
          this.publishThumb(extracted.fileId, thumbPath);
        } else {
          thumbPath = this.lookupThumb(extracted.fileId);
        }
      }
      const resolved: ResolvedMsgThumb = {
        thumbFileId: extracted.fileId,
        thumbPath: thumbPath,
        miniThumb: extracted.miniThumb
      };
      this.storeAndNotifyMsg(client, key, resolved);
      if (resolved.thumbFileId > 0 && resolved.thumbPath === '') {
        this.requestThumbFile(resolved.thumbFileId);
      }
      this.msgInFlight.delete(key);
      this.pumpMessages();
    }).catch((_err: Object): void => {
      if (client !== this.boundClient) {
        return;
      }
      this.storeAndNotifyMsg(client, key, { thumbFileId: 0, thumbPath: '', miniThumb: '' });
      this.msgInFlight.delete(key);
      this.pumpMessages();
    });
  }

  private storeAndNotifyMsg(client: TdClient, key: string, resolved: ResolvedMsgThumb): void {
    if (client !== this.boundClient) {
      return;
    }
    if (this.msgCache.size >= MSG_CACHE_CAP && !this.msgCache.has(key)) {
      const oldest = this.msgCache.keys().next();
      if (!oldest.done) {
        this.msgCache.delete(oldest.value);
      }
    }
    this.msgCache.set(key, resolved);
    const listeners: Set<(info: ResolvedMsgThumb) => void> | undefined = this.msgSubs.get(key);
    if (listeners !== undefined) {
      Array.from(listeners).forEach((cb: (info: ResolvedMsgThumb) => void): void => { cb(resolved); });
    }
  }
}

const defaultLoader: DownloadCenterThumbLoader = new DownloadCenterThumbLoader();

export function requestThumbFile(fileId: number): void {
  defaultLoader.requestThumbFile(fileId);
}

export function isThumbFileFailed(fileId: number): boolean {
  return defaultLoader.isThumbFileFailed(fileId);
}

export function subscribeThumbFileFailed(fileId: number, cb: (fileId: number) => void): () => void {
  return defaultLoader.subscribeThumbFileFailed(fileId, cb);
}

export function cachedMessageThumb(chatId: number, messageId: number, fileId: number = 0): ResolvedMsgThumb | undefined {
  return defaultLoader.cachedMessageThumb(chatId, messageId, fileId);
}

export function subscribeMessageThumb(
  chatId: number, messageId: number, fileId: number, cb: (info: ResolvedMsgThumb) => void
): () => void {
  return defaultLoader.subscribeMessageThumb(chatId, messageId, fileId, cb);
}

export function requestMessageThumb(chatId: number, messageId: number, fileId: number = 0): void {
  defaultLoader.requestMessageThumb(chatId, messageId, fileId);
}
