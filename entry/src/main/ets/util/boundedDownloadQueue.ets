import { TdClient } from '../tdkit/TdClient';
import { TdError, TdObject, TdRequest } from '../tdkit/TdTypes';

export interface QueuedDownloadCallback {
  tag: string;
  onSuccess?: (file: TdObject) => void;
  onError?: (err: TdError) => void;
  onCancel?: () => void;
}

export interface BoundedDownloadEntry {
  fileId: number;
  priority: number;
  tag: string;
  distance: number;
  order: number;
  synchronous: boolean;
  timeoutMs: number;
  callbacks: QueuedDownloadCallback[];
}

export interface BoundedDownloadRequest {
  fileId: number;
  priority: number;
  tag: string;
  distance?: number;
  synchronous?: boolean;
  timeoutMs?: number;
  onSuccess?: (file: TdObject) => void;
  onError?: (err: TdError) => void;
  onCancel?: () => void;
}

export interface BoundedDownloadQueueOptions {
  client: () => TdClient;
  maxActive: () => number;
  leaseMs?: number;
  canStart?: (entry: BoundedDownloadEntry) => boolean;
  compare?: (a: BoundedDownloadEntry, b: BoundedDownloadEntry) => number;
}

interface ActiveEntry {
  entry: BoundedDownloadEntry;
  leaseTimer: number;
  generation: number;
}

const DEFAULT_LEASE_MS: number = 15000;

function defaultCompare(a: BoundedDownloadEntry, b: BoundedDownloadEntry): number {
  if (a.priority !== b.priority) {
    return b.priority - a.priority;
  }
  if (a.distance !== b.distance) {
    return a.distance - b.distance;
  }
  return a.order - b.order;
}

// 通用有界可取消下载队列：用于外围面板、状态图标与联想面板，避免无上限并发冲刷连接池。
export class BoundedDownloadQueue {
  private readonly options: BoundedDownloadQueueOptions;
  private readonly leaseMs: number;
  private pending: BoundedDownloadEntry[] = [];
  private active: Map<number, ActiveEntry> = new Map<number, ActiveEntry>();
  private seqCounter: number = 0;
  private generationCounter: number = 0;
  private cleared: boolean = false;

  constructor(options: BoundedDownloadQueueOptions) {
    this.options = options;
    this.leaseMs = options.leaseMs ?? DEFAULT_LEASE_MS;
  }

  activeCount(): number {
    return this.active.size;
  }

  pendingCount(): number {
    return this.pending.length;
  }

  enqueue(req: BoundedDownloadRequest): void {
    if (req.fileId <= 0) {
      return;
    }
    this.cleared = false;
    const cb: QueuedDownloadCallback = {
      tag: req.tag,
      onSuccess: req.onSuccess,
      onError: req.onError,
      onCancel: req.onCancel
    };
    const activeItem: ActiveEntry | undefined = this.active.get(req.fileId);
    if (activeItem !== undefined) {
      if (req.onSuccess !== undefined || req.onError !== undefined || req.onCancel !== undefined) {
        activeItem.entry.callbacks.push(cb);
      }
      if (req.priority > activeItem.entry.priority) {
        activeItem.entry.priority = req.priority;
        this.sendDownloadPriorityBump(req.fileId, req.priority, req.synchronous ?? activeItem.entry.synchronous);
      }
      return;
    }
    const existingIdx: number = this.findPendingIndex(req.fileId);
    if (existingIdx >= 0) {
      const existing: BoundedDownloadEntry = this.pending[existingIdx];
      if (req.priority > existing.priority) {
        existing.priority = req.priority;
      }
      if (req.distance !== undefined) {
        existing.distance = req.distance;
      }
      existing.tag = req.tag;
      existing.order = ++this.seqCounter;
      if (req.onSuccess !== undefined || req.onError !== undefined || req.onCancel !== undefined) {
        existing.callbacks.push(cb);
      }
      this.sortPending();
      this.pump();
      return;
    }
    const entry: BoundedDownloadEntry = {
      fileId: req.fileId,
      priority: req.priority,
      tag: req.tag,
      distance: req.distance ?? 0,
      order: ++this.seqCounter,
      synchronous: req.synchronous ?? true,
      timeoutMs: req.timeoutMs ?? 0,
      callbacks: (req.onSuccess !== undefined || req.onError !== undefined || req.onCancel !== undefined) ? [cb] : []
    };
    this.pending.push(entry);
    this.sortPending();
    this.pump();
  }

  reprioritize(distanceOf?: (entry: BoundedDownloadEntry) => number): void {
    if (distanceOf !== undefined) {
      for (const entry of this.pending) {
        entry.distance = distanceOf(entry);
      }
    }
    this.sortPending();
    this.pump();
  }

  pump(): void {
    if (this.cleared || this.pending.length === 0) {
      return;
    }
    const cap: number = Math.max(1, this.options.maxActive());
    while (this.active.size < cap && this.pending.length > 0) {
      const idx: number = this.findNextEligibleIndex();
      if (idx < 0) {
        break;
      }
      const entry: BoundedDownloadEntry = this.pending.splice(idx, 1)[0];
      this.startEntry(entry);
    }
  }

  cancelByTag(tag: string, cancelActive: boolean = true): void {
    if (tag === '') {
      return;
    }
    const toCancel: number[] = [];
    this.active.forEach((item: ActiveEntry, fileId: number): void => {
      const kept: QueuedDownloadCallback[] = [];
      for (const cb of item.entry.callbacks) {
        if (cb.tag === tag) {
          if (cancelActive) {
            cb.onCancel?.();
          } else {
            kept.push(cb);
          }
        } else {
          kept.push(cb);
        }
      }
      if (!cancelActive) {
        return;
      }
      item.entry.callbacks = kept;
      if (item.entry.tag === tag && item.entry.callbacks.length === 0) {
        toCancel.push(fileId);
      } else if (item.entry.tag === tag && item.entry.callbacks.length > 0) {
        item.entry.tag = item.entry.callbacks[0].tag;
      }
    });
    for (let i: number = 0; i < this.pending.length; i++) {
      const entry: BoundedDownloadEntry = this.pending[i];
      const kept: QueuedDownloadCallback[] = [];
      for (const cb of entry.callbacks) {
        if (cb.tag === tag) {
          cb.onCancel?.();
        } else {
          kept.push(cb);
        }
      }
      entry.callbacks = kept;
      if (entry.tag === tag && entry.callbacks.length === 0) {
        this.pending.splice(i, 1);
        i--;
      } else if (entry.tag === tag && entry.callbacks.length > 0) {
        entry.tag = entry.callbacks[0].tag;
      }
    }
    if (cancelActive) {
      for (const fileId of toCancel) {
        this.cancelActiveFile(fileId);
      }
      if (toCancel.length > 0) {
        this.pump();
      }
    }
  }

  cancelFile(fileId: number): void {
    const idx: number = this.findPendingIndex(fileId);
    if (idx >= 0) {
      const removed: BoundedDownloadEntry = this.pending.splice(idx, 1)[0];
      for (const cb of removed.callbacks) {
        cb.onCancel?.();
      }
    }
    if (this.active.has(fileId)) {
      const item: ActiveEntry | undefined = this.active.get(fileId);
      if (item !== undefined) {
        for (const cb of item.entry.callbacks) {
          cb.onCancel?.();
        }
      }
      this.cancelActiveFile(fileId);
      this.pump();
    }
  }

  clear(cancelActive: boolean = true): void {
    this.cleared = true;
    const oldPending: BoundedDownloadEntry[] = this.pending;
    this.pending = [];
    for (const entry of oldPending) {
      for (const cb of entry.callbacks) {
        cb.onCancel?.();
      }
    }
    const activeIds: number[] = Array.from(this.active.keys());
    for (const fileId of activeIds) {
      const item: ActiveEntry | undefined = this.active.get(fileId);
      if (item === undefined) {
        continue;
      }
      clearTimeout(item.leaseTimer);
      this.active.delete(fileId);
      for (const cb of item.entry.callbacks) {
        cb.onCancel?.();
      }
      if (cancelActive) {
        this.sendCancelDownload(fileId);
      }
    }
  }

  private findPendingIndex(fileId: number): number {
    for (let i: number = 0; i < this.pending.length; i++) {
      if (this.pending[i].fileId === fileId) {
        return i;
      }
    }
    return -1;
  }

  private sortPending(): void {
    if (this.pending.length < 2) {
      return;
    }
    const cmp = this.options.compare ?? defaultCompare;
    this.pending.sort(cmp);
  }

  private findNextEligibleIndex(): number {
    if (this.options.canStart === undefined) {
      return this.pending.length > 0 ? 0 : -1;
    }
    for (let i: number = 0; i < this.pending.length; i++) {
      if (this.options.canStart(this.pending[i])) {
        return i;
      }
    }
    return -1;
  }

  private sendDownloadPriorityBump(fileId: number, priority: number, synchronous: boolean): void {
    try {
      const req: TdRequest = { '@type': 'downloadFile' };
      req['file_id'] = fileId;
      req['priority'] = priority;
      req['synchronous'] = synchronous;
      this.options.client().send(req).catch((): void => {});
    } catch (_e) {
    }
  }

  private sendCancelDownload(fileId: number): void {
    try {
      const cancelReq: TdRequest = { '@type': 'cancelDownloadFile' };
      cancelReq['file_id'] = fileId;
      cancelReq['only_if_pending'] = false;
      this.options.client().send(cancelReq).catch((): void => {});
    } catch (_e) {
    }
  }

  private cancelActiveFile(fileId: number): void {
    const item: ActiveEntry | undefined = this.active.get(fileId);
    if (item === undefined) {
      return;
    }
    clearTimeout(item.leaseTimer);
    this.active.delete(fileId);
    this.sendCancelDownload(fileId);
  }

  private startEntry(entry: BoundedDownloadEntry): void {
    const gen: number = ++this.generationCounter;
    const leaseTimer: number = setTimeout((): void => {
      const current: ActiveEntry | undefined = this.active.get(entry.fileId);
      if (current !== undefined && current.generation === gen) {
        this.active.delete(entry.fileId);
        this.pump();
      }
    }, this.leaseMs);
    const activeItem: ActiveEntry = { entry, leaseTimer, generation: gen };
    this.active.set(entry.fileId, activeItem);

    const req: TdRequest = { '@type': 'downloadFile' };
    req['file_id'] = entry.fileId;
    req['priority'] = entry.priority;
    req['synchronous'] = entry.synchronous;

    const client: TdClient = this.options.client();
    const promise: Promise<TdObject> = entry.timeoutMs > 0
      ? client.send(req, entry.timeoutMs)
      : client.send(req);

    promise.then((file: TdObject): void => {
      const current: ActiveEntry | undefined = this.active.get(entry.fileId);
      const stillCurrent: boolean = current !== undefined && current.generation === gen;
      if (stillCurrent) {
        clearTimeout(current!.leaseTimer);
        this.active.delete(entry.fileId);
      }
      if (!this.cleared && stillCurrent) {
        for (const cb of entry.callbacks) {
          cb.onSuccess?.(file);
        }
      }
      if (!this.cleared) {
        this.pump();
      }
    }).catch((err: TdError): void => {
      const current: ActiveEntry | undefined = this.active.get(entry.fileId);
      const stillCurrent: boolean = current !== undefined && current.generation === gen;
      if (stillCurrent) {
        clearTimeout(current!.leaseTimer);
        this.active.delete(entry.fileId);
      }
      if (!this.cleared && stillCurrent) {
        for (const cb of entry.callbacks) {
          cb.onError?.(err);
        }
      }
      if (!this.cleared) {
        this.pump();
      }
    });
  }
}
