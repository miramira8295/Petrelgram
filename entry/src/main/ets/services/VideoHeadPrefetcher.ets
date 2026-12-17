import { TdClient } from '../tdkit/TdClient';
import { TdError, TdObject, TdRequest } from '../tdkit/TdTypes';
import { VIDEO_HEAD_PREFETCH_PRIORITY } from '../util/downloadPriority';
import {
  MAX_CONCURRENT_VIDEO_PREFETCH, VIDEO_PREFETCH_DWELL_MS, VideoPrefetchRange, prefetchRanges,
  prefetchRefusalReason
} from '../util/videoPrefetchPolicy';
import { Mp4ProbeResult, probeMp4FastStartFromFile } from '../util/mp4FastStart';
import { transferCoordinator } from './TransferCoordinator';
import { logW } from '../util/log';

// 视频气泡"出现即两阶段智能缓冲、划走即暂停、播放即精准让路"的驱动件。
//
// 【两阶段顺序】
// 1. 起播头块（0..2MB）落地 → 探测 MP4 moov 位置：
//    · faststart MP4：跳过 1MB 尾块，直接扩充到 20MB；
//    · 非 faststart MP4 / 其它容器：紧接着先拉 1MB 尾块（仅花 3MB 就达秒播就绪），再扩充到 20MB。
// 2. 优先级为 VIDEO_HEAD_PREFETCH_PRIORITY (12)，严格低于可见缩略图 (16) 与手动下载 (24) / 播放 (32)。
// 3. 播放器打开时调用 suspendForPlayback(activeFileId)：保留正在播放的 activeFileId，
//    精准取消屏幕上其余未认领视频的在途预取，把 100% 带宽让给当前视频。
export interface VideoRef {
  fileId: number;
  fileSize: number;   // 0 = 未知
  local: boolean;     // 整份已在本地
}

export interface VideoPrefetchHost {
  client: () => TdClient;
  // (messageId, albumIndex) → 这一格的视频；不是视频给 null。
  videoAt: (messageId: number, albumIndex: number) => VideoRef | null;
  fileClaimed: (fileId: number) => boolean;
  network: () => string;
  powerSaving: () => boolean;
  subscribeEnabled?: (listener: (enabled: boolean) => void) => () => void;
  subscribeNetwork?: (listener: (network: string) => void) => () => void;
  subscribeQuality?: (listener: (quality: number) => void) => () => void;
  viewportCenterY?: () => number;
}

const HEAD_REQUEST_TIMEOUT_MS: number = 120_000;

function keyOf(messageId: number, albumIndex: number): string {
  return `${messageId}:${albumIndex}`;
}

export class VideoHeadPrefetcher {
  private host: VideoPrefetchHost | null = null;
  private dwellMs: number = VIDEO_PREFETCH_DWELL_MS;
  private visible: Map<string, number> = new Map();
  private refs: Map<number, Set<string>> = new Map();
  private dwellTimers: Map<string, number> = new Map();
  private active: Set<number> = new Set();
  private completed: Set<number> = new Set();
  private chainSeq: Map<number, number> = new Map();
  private queue: number[] = [];
  private centers: Map<string, number> = new Map();
  private deferredExtend: Set<number> = new Set();
  private activeExtends: Set<number> = new Set();
  private enabled: boolean = true;
  private unsubscribeEnabled: (() => void) | null = null;
  private unsubscribeNetwork: (() => void) | null = null;
  private unsubscribeQuality: (() => void) | null = null;
  private unsubscribeViewportBusy: (() => void) | null = null;
  private unsubscribeSlowNetwork: (() => void) | null = null;
  private ownedFiles: Set<number> = new Set();
  private suspended: boolean = false;
  private playbackPreempted: boolean = false;
  private disposed: boolean = false;
  private skipLogged: boolean = false;
  private refusalLog: Map<number, string> = new Map();

  bind(host: VideoPrefetchHost, dwellMs: number = VIDEO_PREFETCH_DWELL_MS): void {
    this.host = host;
    this.dwellMs = Math.max(0, dwellMs);
    this.unsubscribeEnabled?.();
    this.unsubscribeEnabled = host.subscribeEnabled?.((enabled: boolean): void => this.setEnabled(enabled)) ?? null;
    this.unsubscribeNetwork?.();
    this.unsubscribeNetwork = host.subscribeNetwork?.((_network: string): void => this.retryVisible()) ?? null;
    this.unsubscribeQuality?.();
    this.unsubscribeQuality = host.subscribeQuality?.((_quality: number): void => this.retryVisible()) ?? null;
    this.unsubscribeViewportBusy?.();
    this.unsubscribeViewportBusy = transferCoordinator.subscribeViewportBusy((busy: boolean): void => {
      if (!busy) {
        this.flushDeferredExtends();
      }
    });
    this.unsubscribeSlowNetwork?.();
    this.unsubscribeSlowNetwork = transferCoordinator.subscribeSlowNetwork((slow: boolean): void => {
      if (!slow) {
        this.flushDeferredExtends();
      }
      this.pumpQueue();
    });
  }

  setEnabled(enabled: boolean): void {
    if (this.disposed || this.enabled === enabled) { return; }
    this.enabled = enabled;
    if (!enabled) {
      this.clearDwellTimers();
      this.queue = [];
      this.deferredExtend.clear();
      this.activeExtends.clear();
      const files: number[] = Array.from(this.ownedFiles);
      this.active.clear();
      this.ownedFiles.clear();
      for (const fileId of files) {
        this.bumpSeq(fileId);
        this.cancelUnlessClaimed(fileId);
      }
    } else if (!this.suspended) {
      this.resume();
    }
  }

  activeCount(): number {
    return this.active.size;
  }

  reportMedia(messageId: number, albumIndex: number, ratio: number, centerY: number = 0): void {
    if (this.disposed || this.host === null) {
      return;
    }
    if (ratio <= 0) {
      this.dropMedia(messageId, albumIndex);
      return;
    }
    const key: string = keyOf(messageId, albumIndex);
    this.centers.set(key, centerY);
    if (this.visible.has(key)) {
      return;
    }
    const ref: VideoRef | null = this.host.videoAt(messageId, albumIndex);
    if (ref === null || ref.fileId === 0) {
      if (!this.skipLogged) {
        this.skipLogged = true;
        logW(`[Prefetch] signal reached, first non-video msg=${messageId} idx=${albumIndex}`);
      }
      return;
    }
    this.visible.set(key, ref.fileId);
    let holders: Set<string> | undefined = this.refs.get(ref.fileId);
    if (holders === undefined) {
      holders = new Set();
      this.refs.set(ref.fileId, holders);
    }
    holders.add(key);
    if (this.suspended || this.playbackPreempted || !this.enabled) {
      return;
    }
    if (this.dwellMs === 0) {
      this.tryStart(ref);
      return;
    }
    const timer: number = setTimeout((): void => {
      this.dwellTimers.delete(key);
      if (this.disposed || this.suspended || this.playbackPreempted || !this.visible.has(key)) {
        return;
      }
      this.retryVisible();
    }, this.dwellMs);
    this.dwellTimers.set(key, timer);
  }

  dropMedia(messageId: number, albumIndex: number): void {
    const key: string = keyOf(messageId, albumIndex);
    this.centers.delete(key);
    const timer: number | undefined = this.dwellTimers.get(key);
    if (timer !== undefined) {
      clearTimeout(timer);
      this.dwellTimers.delete(key);
    }
    const fileId: number | undefined = this.visible.get(key);
    if (fileId === undefined) {
      return;
    }
    this.visible.delete(key);
    const holders: Set<string> | undefined = this.refs.get(fileId);
    if (holders !== undefined) {
      holders.delete(key);
      if (holders.size > 0) {
        return;
      }
      this.refs.delete(fileId);
    }
    this.completed.delete(fileId);
    this.deferredExtend.delete(fileId);
    this.release(fileId, true);
    this.pumpQueue();
  }

  // 页面隐藏 / 查看器打开：不再开新的，在途的**不取消**（保护刚点开的视频不被误掐）。
  suspend(): void {
    this.suspended = true;
    this.clearDwellTimers();
    const inflight: number[] = Array.from(this.active);
    this.active.clear();
    this.queue = [];
    this.deferredExtend.clear();
    this.activeExtends.clear();
    for (const fileId of inflight) {
      this.bumpSeq(fileId);
    }
  }

  // 播放器明确开始流式播放某一条视频时调用：
  // 保留 activeFileId（以及所有已被认领的文件）不受打扰，立即取消其余所有在途预取，
  // 避免屏幕上另两条视频继续后台拉 40MB 抢占当前播放带宽。
  suspendForPlayback(activeFileId: number): void {
    this.playbackPreempted = true;
    this.clearDwellTimers();
    const files: number[] = Array.from(this.ownedFiles);
    this.active.clear();
    this.queue = [];
    this.deferredExtend.clear();
    this.activeExtends.clear();
    for (const fileId of files) {
      this.bumpSeq(fileId);
      if (fileId !== activeFileId) {
        this.ownedFiles.delete(fileId);
        this.cancelUnlessClaimed(fileId);
      }
    }
  }

  resumeFromPlayback(): void {
    if (!this.playbackPreempted) {
      return;
    }
    this.playbackPreempted = false;
    if (this.disposed || this.host === null || this.suspended) {
      return;
    }
    this.retryVisible();
  }

  resume(): void {
    if (this.disposed || this.host === null) {
      return;
    }
    this.suspended = false;
    if (!this.playbackPreempted) {
      this.retryVisible();
    }
  }

  dispose(): void {
    this.clearDwellTimers();
    const inflight: number[] = Array.from(this.ownedFiles);
    this.unsubscribeEnabled?.();
    this.unsubscribeEnabled = null;
    this.unsubscribeNetwork?.();
    this.unsubscribeNetwork = null;
    this.unsubscribeQuality?.();
    this.unsubscribeQuality = null;
    this.unsubscribeViewportBusy?.();
    this.unsubscribeViewportBusy = null;
    this.unsubscribeSlowNetwork?.();
    this.unsubscribeSlowNetwork = null;
    this.ownedFiles.clear();
    this.suspend();
    for (const fileId of inflight) {
      this.cancelUnlessClaimed(fileId);
    }
    this.visible.clear();
    this.refs.clear();
    this.centers.clear();
    this.deferredExtend.clear();
    this.activeExtends.clear();
    this.completed.clear();
    this.disposed = true;
  }

  private distanceToCenter(fileId: number): number {
    if (this.host?.viewportCenterY === undefined) {
      return 0;
    }
    const vpCenter: number = this.host.viewportCenterY();
    const holders: Set<string> | undefined = this.refs.get(fileId);
    if (holders === undefined || holders.size === 0) {
      return Number.MAX_SAFE_INTEGER;
    }
    let best: number = Number.MAX_SAFE_INTEGER;
    holders.forEach((k: string): void => {
      const cy: number = this.centers.get(k) ?? 0;
      if (cy > 0) {
        const d: number = Math.abs(cy - vpCenter);
        if (d < best) {
          best = d;
        }
      }
    });
    return best;
  }

  private maxConcurrency(): number {
    if (transferCoordinator.downloadSpeed.isSlowNetwork()) {
      return 1;
    }
    if (this.host?.network() === 'mobile') {
      return 2;
    }
    return MAX_CONCURRENT_VIDEO_PREFETCH;
  }

  private clearDwellTimers(): void {
    this.dwellTimers.forEach((timer: number): void => { clearTimeout(timer); });
    this.dwellTimers.clear();
  }

  private bumpSeq(fileId: number): number {
    const next: number = (this.chainSeq.get(fileId) ?? 0) + 1;
    this.chainSeq.set(fileId, next);
    return next;
  }

  private retryVisible(): void {
    if (this.disposed || this.suspended || this.playbackPreempted || !this.enabled || this.host === null) { return; }
    const keys: string[] = Array.from(this.visible.keys());
    if (this.host.viewportCenterY !== undefined && keys.length > 1) {
      const vpCenter: number = this.host.viewportCenterY();
      keys.sort((a: string, b: string): number => {
        const ca: number = this.centers.get(a) ?? 0;
        const cb: number = this.centers.get(b) ?? 0;
        const da: number = ca > 0 ? Math.abs(ca - vpCenter) : Number.MAX_SAFE_INTEGER;
        const db: number = cb > 0 ? Math.abs(cb - vpCenter) : Number.MAX_SAFE_INTEGER;
        return da - db;
      });
    }
    for (const key of keys) {
      if (this.dwellTimers.has(key)) { continue; }
      const parts: string[] = key.split(':');
      const messageId: number = Number(parts[0]);
      const albumIndex: number = Number(parts[1]);
      const ref: VideoRef | null = this.host.videoAt(messageId, albumIndex);
      if (ref === null || ref.fileId !== this.visible.get(key)) {
        const prevCenter: number = this.centers.get(key) ?? 0;
        this.dropMedia(messageId, albumIndex);
        this.reportMedia(messageId, albumIndex, 1, prevCenter);
      } else {
        this.tryStart(ref);
      }
    }
    this.pumpQueue();
  }

  private tryStart(ref: VideoRef): void {
    if (!this.enabled || this.suspended || this.playbackPreempted || this.host === null || this.completed.has(ref.fileId) ||
      this.active.has(ref.fileId) || this.queue.indexOf(ref.fileId) >= 0) {
      return;
    }
    const host: VideoPrefetchHost = this.host;
    const network: string = host.network();
    const powerSaving: boolean = host.powerSaving();
    const claimed: boolean = host.fileClaimed(ref.fileId);
    const reason: string = prefetchRefusalReason({
      network: network,
      powerSaving: powerSaving,
      alreadyLocal: ref.local,
      fileClaimed: claimed,
      fileId: ref.fileId
    });
    if (reason !== '') {
      if (this.refusalLog.get(ref.fileId) !== reason) {
        this.refusalLog.set(ref.fileId, reason);
        logW(`[Prefetch] refuse file=${ref.fileId} size=${ref.fileSize} reason=${reason}` +
          ` network=${network} powerSaving=${powerSaving} claimed=${claimed}`);
      }
      return;
    }
    if (this.active.size >= this.maxConcurrency()) {
      this.queue.push(ref.fileId);
      return;
    }
    this.start(ref);
  }

  private start(ref: VideoRef): void {
    const host: VideoPrefetchHost | null = this.host;
    if (host === null) {
      return;
    }
    this.active.add(ref.fileId);
    this.ownedFiles.add(ref.fileId);
    const seq: number = this.bumpSeq(ref.fileId);
    const ranges: VideoPrefetchRange[] = prefetchRanges(ref.fileSize);
    logW(`[Prefetch] start file=${ref.fileId} size=${ref.fileSize} blocks=${ranges.length}` +
      ` network=${host.network()} active=${this.active.size}`);
    this.issueRange(ref.fileId, ranges, 0, seq);
  }

  private shouldSkipNextTail(completedRange: VideoPrefetchRange, nextRange: VideoPrefetchRange,
    replyFile: TdObject | undefined): boolean {
    if (completedRange.stage !== 'bootstrap' || nextRange.stage !== 'tail' || replyFile === undefined) {
      return false;
    }
    const local = replyFile['local'] as TdObject | undefined;
    const path: string = (local?.['path'] as string | undefined) ?? '';
    const prefix: number = (local?.['downloaded_prefix_size'] as number | undefined) ??
      ((local?.['downloaded_size'] as number | undefined) ?? 0);
    if (path === '' || prefix < 64 * 1024) {
      return false;
    }
    const probe: Mp4ProbeResult = probeMp4FastStartFromFile(path, prefix);
    return probe.kind === 'faststart';
  }

  private issueRange(fileId: number, ranges: VideoPrefetchRange[], index: number, seq: number): void {
    if (!this.enabled || this.host === null || index >= ranges.length) {
      return;
    }
    const r: VideoPrefetchRange = ranges[index];
    if (r.stage === 'extend') {
      if (transferCoordinator.downloadSpeed.isSlowNetwork()) {
        logW(`[Prefetch] slow network defer extend file=${fileId}`);
        this.deferredExtend.add(fileId);
        this.release(fileId, false);
        this.pumpQueue();
        return;
      }
      if (transferCoordinator.isViewportBusy()) {
        logW(`[Prefetch] defer extend while viewport busy file=${fileId}`);
        this.deferredExtend.add(fileId);
        this.release(fileId, false);
        this.pumpQueue();
        return;
      }
      if (this.host.network() === 'mobile' && this.activeExtends.size >= 1) {
        logW(`[Prefetch] defer extend under cellular cap file=${fileId}`);
        this.deferredExtend.add(fileId);
        this.release(fileId, false);
        this.pumpQueue();
        return;
      }
      this.activeExtends.add(fileId);
    }
    const req: TdRequest = { '@type': 'downloadFile' };
    req['file_id'] = fileId;
    req['priority'] = VIDEO_HEAD_PREFETCH_PRIORITY;
    req['offset'] = r.offset;
    req['limit'] = r.limit;
    req['synchronous'] = true;
    this.host.client().send(req, HEAD_REQUEST_TIMEOUT_MS).then((replyFile: TdObject): void => {
      if (this.chainSeq.get(fileId) !== seq || !this.active.has(fileId)) {
        return;
      }
      let nextIndex: number = index + 1;
      if (nextIndex < ranges.length && this.shouldSkipNextTail(r, ranges[nextIndex], replyFile)) {
        logW(`[Prefetch] faststart skip tail file=${fileId}`);
        nextIndex++;
      }
      if (nextIndex < ranges.length) {
        if (this.host?.fileClaimed(fileId)) {
          logW(`[Prefetch] handoff file=${fileId} after stage=${r.stage ?? index} (claimed by player)`);
          this.release(fileId, false);
          this.pumpQueue();
        } else {
          this.issueRange(fileId, ranges, nextIndex, seq);
        }
      } else {
        logW(`[Prefetch] done file=${fileId} blocks=${ranges.length}`);
        this.completed.add(fileId);
        this.release(fileId, false);
        this.pumpQueue();
      }
    }).catch((e: TdError): void => {
      if (this.chainSeq.get(fileId) !== seq || !this.active.has(fileId)) { return; }
      logW(`VideoHeadPrefetcher.downloadFile ${fileId}@${r.offset}+${r.limit} failed: ${e.message}`);
      this.release(fileId, true);
      this.pumpQueue();
    });
  }

  private release(fileId: number, cancel: boolean): void {
    const qi: number = this.queue.indexOf(fileId);
    if (qi >= 0) {
      this.queue.splice(qi, 1);
    }
    const wasExtend: boolean = this.activeExtends.delete(fileId);
    if (!this.active.has(fileId)) {
      return;
    }
    this.active.delete(fileId);
    this.ownedFiles.delete(fileId);
    this.bumpSeq(fileId);
    if (cancel) {
      this.cancelUnlessClaimed(fileId);
    }
    if (wasExtend && !transferCoordinator.isViewportBusy()) {
      this.flushDeferredExtends();
    }
  }

  private cancelUnlessClaimed(fileId: number): void {
    if (this.host === null || this.host.fileClaimed(fileId)) {
      return;
    }
    logW(`[Prefetch] cancel file=${fileId} (not claimed)`);
    const req: TdRequest = { '@type': 'cancelDownloadFile' };
    req['file_id'] = fileId;
    req['only_if_pending'] = false;
    this.host.client().send(req).catch((e: TdError): void => {
      logW(`VideoHeadPrefetcher.cancelDownloadFile ${fileId} failed: ${e.message}`);
    });
  }

  private flushDeferredExtends(): void {
    if (this.disposed || this.suspended || this.playbackPreempted || !this.enabled || this.host === null ||
      transferCoordinator.isViewportBusy() || transferCoordinator.downloadSpeed.isSlowNetwork() ||
      this.deferredExtend.size === 0) {
      return;
    }
    const candidates: number[] = Array.from(this.deferredExtend);
    if (this.host.viewportCenterY !== undefined && candidates.length > 1) {
      candidates.sort((a: number, b: number): number => this.distanceToCenter(a) - this.distanceToCenter(b));
    }
    const limit: number = this.maxConcurrency();
    for (const fileId of candidates) {
      if (this.active.size >= limit) {
        break;
      }
      if (this.host.network() === 'mobile' && this.activeExtends.size >= 1) {
        break;
      }
      this.deferredExtend.delete(fileId);
      if (this.completed.has(fileId) || this.active.has(fileId) || this.host.fileClaimed(fileId)) {
        continue;
      }
      const holders: Set<string> | undefined = this.refs.get(fileId);
      if (holders === undefined || holders.size === 0) {
        continue;
      }
      const anyKey: string = Array.from(holders)[0];
      const parts: string[] = anyKey.split(':');
      const ref: VideoRef | null = this.host.videoAt(Number(parts[0]), Number(parts[1]));
      if (ref === null || ref.fileId !== fileId) {
        continue;
      }
      const ranges: VideoPrefetchRange[] = prefetchRanges(ref.fileSize);
      const extendIdx: number = ranges.findIndex((item: VideoPrefetchRange): boolean => item.stage === 'extend');
      if (extendIdx < 0) {
        continue;
      }
      this.active.add(fileId);
      this.ownedFiles.add(fileId);
      const seq: number = this.bumpSeq(fileId);
      this.issueRange(fileId, ranges, extendIdx, seq);
    }
  }

  private pumpQueue(): void {
    if (!this.enabled || this.host === null || this.suspended || this.playbackPreempted) {
      return;
    }
    if (this.host.viewportCenterY !== undefined && this.queue.length > 1) {
      this.queue.sort((a: number, b: number): number => this.distanceToCenter(a) - this.distanceToCenter(b));
    }
    const limit: number = this.maxConcurrency();
    while (this.active.size < limit && this.queue.length > 0) {
      const fileId: number = this.queue.shift() as number;
      const holders: Set<string> | undefined = this.refs.get(fileId);
      if (holders === undefined || holders.size === 0) {
        continue;
      }
      const anyKey: string = Array.from(holders)[0];
      const parts: string[] = anyKey.split(':');
      const ref: VideoRef | null = this.host.videoAt(Number(parts[0]), Number(parts[1]));
      if (ref === null) {
        continue;
      }
      if (ref.fileId !== fileId) { continue; }
      this.tryStart(ref);
    }
    if (!transferCoordinator.isViewportBusy()) {
      this.flushDeferredExtends();
    }
  }
}
