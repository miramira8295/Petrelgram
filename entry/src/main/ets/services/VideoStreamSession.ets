import fileIo from '@ohos.file.fs';
import { TdClient } from '../tdkit/TdClient';
import { TdObject, TdRequest, TdError } from '../tdkit/TdTypes';
import { logE, logW } from '../util/log';
import { Mp4ProbeResult, probeMp4FastStartFromFile } from '../util/mp4FastStart';
import { transferCoordinator } from './TransferCoordinator';

const STREAM_PRIORITY: number = 32;
const CHUNK_SIZE: number = 1024 * 1024;
const LOW_WATER_BYTES: number = 2 * CHUNK_SIZE;
// 导出给 util/videoPrefetchPolicy：起播保底高水位。
export const HIGH_WATER_BYTES: number = 6 * CHUNK_SIZE;
// 导出给 util/videoPrefetchPolicy：两阶段预取的起播头块与尾块尺寸。
export const PREPARE_HEAD_BYTES: number = 2 * CHUNK_SIZE;
export const PREPARE_TAIL_BYTES: number = CHUNK_SIZE;
const MAX_MOOV_TAIL_BYTES: number = 16 * CHUNK_SIZE;
const TAIL_ALIGN_BYTES: number = 256 * 1024;

// 连续滑动窗口参数：
// 1. 至少向 TDLib 申请 16 MiB 窗口（或直到 EOF），保证 Premium 8 连接 16 MiB 预算全程吃满；
// 2. 在下载前沿离窗口末端还剩 65%（或窗口可向前拓展 ≥ 4 MiB）时原地调用 downloadFile(..., synchronous=false)
//    触发 TDLib FileDownloadManager::update_downloaded_part() 原地滑窗——不销毁 FileDownloader、
//    不清空在途分片、消除旧版每 6 MiB 一次的停等锯齿排空。
const MIN_SLIDING_WINDOW_BYTES: number = 16 * CHUNK_SIZE;
const SLIDE_STEP_BYTES: number = 4 * CHUNK_SIZE;
const SLIDE_LOW_WATER_RATIO: number = 0.35;
const URGENT_NEAR_FRONTIER_BYTES: number = 2 * CHUNK_SIZE;

// MP4 faststart 智能起播探测参数：
// 超过 90% 的 Telegram 视频把 moov 放在文件头；前 64~256 KB 落地后即扫顶层 Box：
//   - faststart：跳过 1 MiB 尾块，moovEnd + 256 KB（最少 512 KB）即达起播就绪；
//   - moov_at_end / 非 MP4：立即原地切去拉 1 MiB 尾块，拿到后再切回头部继续滑窗。
const MP4_PROBE_MIN_BYTES: number = 64 * 1024;
const MP4_PROBE_FALLBACK_BYTES: number = 256 * 1024;
const FASTSTART_MIN_READY_BYTES: number = 512 * 1024;
const FASTSTART_PADDING_BYTES: number = 256 * 1024;

const STREAM_REQUEST_TIMEOUT_MS: number = 30000;
const MAX_REQUEST_RETRIES: number = 5;
const WATCHDOG_INTERVAL_MS: number = 1500;
const STALL_WATCHDOG_MS: number = 12000;

type TailPhase = 'idle' | 'pending_probe' | 'fetching_tail' | 'not_needed' | 'done';

interface ByteRange {
  start: number;
  end: number;
}

export type VideoStreamProgressListener = (buffered: number, total: number) => void;

export class VideoStreamSession {
  private client: TdClient;
  private fileId: number;
  private totalSize: number;
  private localPath: string = '';
  private ranges: ByteRange[] = [];

  // 当前在 TDLib 中处于活跃状态的连续滑动窗口 [activeStart, activeEnd)。
  private activeStart: number = -1;
  private activeEnd: number = -1;
  private tdActive: boolean = false;
  // 每次抢占 / 重试 / 关闭递增，屏蔽过期回调与定时器。
  private requestSeq: number = 0;
  private retryAttempt: number = 0;
  private retryTimer: number = -1;
  private watchdogTimer: number = -1;
  private closed: boolean = false;
  private readHead: number = 0;
  private highWaterBytes: number = HIGH_WATER_BYTES;

  // 智能尾块探测状态
  private tailPhase: TailPhase = 'idle';
  private fastStartReadyBytes: number = PREPARE_HEAD_BYTES;
  private resolvedTailStart: number = -1;
  private resolvedTailLength: number = 0;

  // 僵死自愈与传输诊断观测
  private connectionReady: boolean = true;
  private lastProgressBytes: number = 0;
  private lastProgressMs: number = 0;
  private stallRecoveries: number = 0;
  private startedAt: number = 0;
  private initialBufferedBytes: number = -1;
  private sessionDownloadedBytes: number = 0;
  private speedSampleBytes: number = 0;
  private speedSampleMs: number = 0;
  private peakBytesPerSec: number = 0;
  private slideCount: number = 0;
  private seekCount: number = 0;
  private readyLogged: boolean = false;

  private progressListeners: VideoStreamProgressListener[] = [];
  private unsubFile: (() => void) | null = null;
  private unsubConn: (() => void) | null = null;

  constructor(client: TdClient, fileId: number, totalSize: number) {
    this.client = client;
    this.fileId = fileId;
    this.totalSize = totalSize;
    this.lastProgressMs = Date.now();
    this.unsubFile = this.client.onUpdate('updateFile', (u: TdObject): void => this.onFileUpdate(u));
    this.unsubConn = this.client.onUpdate('updateConnectionState', (u: TdObject): void => this.onConnectionUpdate(u));
  }

  subscribeProgress(l: VideoStreamProgressListener): () => void {
    this.progressListeners = [...this.progressListeners, l];
    l(this.bufferedFrom(0), this.totalSize);
    return (): void => {
      this.progressListeners = this.progressListeners.filter((x: VideoStreamProgressListener): boolean => x !== l);
    };
  }

  start(): void {
    if (this.closed) {
      return;
    }
    this.readHead = 0;
    this.resolvedTailStart = -1;
    this.resolvedTailLength = 0;
    const now: number = Date.now();
    this.startedAt = now;
    this.lastProgressMs = now;
    this.speedSampleMs = now;
    this.readyLogged = false;
    if (this.totalSize > PREPARE_HEAD_BYTES && !this.hasTailBuffered()) {
      this.tailPhase = 'pending_probe';
    } else {
      this.tailPhase = 'not_needed';
      this.fastStartReadyBytes = this.totalSize > 0
        ? Math.min(PREPARE_HEAD_BYTES, this.totalSize)
        : PREPARE_HEAD_BYTES;
    }
    this.maybeResolveTailRequirement();
    this.maybeLogReady();
    if (!this.isFetchingTail()) {
      this.syncWindow(0, false);
    }
    this.armWatchdog();
  }

  async waitForReady(timeoutMs: number): Promise<boolean> {
    if (this.isReadyForPlayback()) {
      return true;
    }
    return new Promise<boolean>((resolve: (ok: boolean) => void): void => {
      let done: boolean = false;
      let unsub: () => void = (): void => {};
      let timerId: number = -1;
      const finish = (ok: boolean): void => {
        if (done) {
          return;
        }
        done = true;
        unsub();
        this.clearTimer(timerId);
        resolve(ok);
      };
      unsub = this.subscribeProgress((): void => {
        if (this.isReadyForPlayback()) {
          finish(true);
        }
      });
      timerId = setTimeout((): void => finish(this.isReadyForPlayback()), timeoutMs);
    });
  }

  waitForBuffered(offset: number, minBytes: number, timeoutMs: number): Promise<boolean> {
    if (this.hasRange(offset, minBytes)) {
      return Promise.resolve(true);
    }
    return new Promise<boolean>((resolve: (ok: boolean) => void): void => {
      let done: boolean = false;
      let unsub: () => void = (): void => {};
      let timerId: number = -1;
      const finish = (ok: boolean): void => {
        if (done) {
          return;
        }
        done = true;
        unsub();
        this.clearTimer(timerId);
        resolve(ok);
      };
      unsub = this.subscribeProgress((): void => {
        if (this.hasRange(offset, minBytes)) {
          finish(true);
        }
      });
      timerId = setTimeout((): void => finish(this.hasRange(offset, minBytes)), timeoutMs);
    });
  }

  close(): void {
    if (!this.closed && this.startedAt > 0) {
      const elapsedSec: number = Math.max(0.05, (Date.now() - this.startedAt) / 1000);
      const dlMb: number = this.sessionDownloadedBytes / CHUNK_SIZE;
      const avgMbps: number = dlMb / elapsedSec;
      const peakMbps: number = this.peakBytesPerSec / CHUNK_SIZE;
      logW(`[VideoStream] close file=${this.fileId} dl=${dlMb.toFixed(2)}MB in ${elapsedSec.toFixed(1)}s` +
        ` avg=${avgMbps.toFixed(2)}MB/s peak=${peakMbps.toFixed(2)}MB/s` +
        ` win=${Math.round(this.effectiveWindowBytes() / CHUNK_SIZE)}MB` +
        ` slides=${this.slideCount} seeks=${this.seekCount} stalls=${this.stallRecoveries}`);
    }
    this.closed = true;
    this.requestSeq++;
    this.clearRetryTimer();
    this.clearWatchdogTimer();
    this.activeStart = -1;
    this.activeEnd = -1;
    this.resolvedTailStart = -1;
    this.resolvedTailLength = 0;
    this.tdActive = false;
    transferCoordinator.downloadSpeed.forgetFile(this.fileId);
    if (this.unsubFile !== null) {
      this.unsubFile();
      this.unsubFile = null;
    }
    if (this.unsubConn !== null) {
      this.unsubConn();
      this.unsubConn = null;
    }
    this.progressListeners = [];
  }

  // 起播后播放器按码率与网络算好预读量设进来（util/streamReadAhead）。
  // 连续滑窗模式下会立即原地扩大窗口（零排空、零重建），并返回实际生效窗口字节数。
  setReadAheadBytes(bytes: number): number {
    if (bytes > 0) {
      this.highWaterBytes = Math.max(HIGH_WATER_BYTES, Math.floor(bytes));
      this.syncWindow(this.readHead, false);
    }
    return this.effectiveWindowBytes();
  }

  getEffectiveWindowBytes(): number {
    return this.effectiveWindowBytes();
  }

  fileSizeForPlayer(): number {
    return this.totalSize > 0 ? this.totalSize : -1;
  }

  playerFilePath(): string {
    return this.localPath;
  }

  bufferedRangesFlat(): number[] {
    const flat: number[] = [];
    for (const r of this.ranges) {
      flat.push(r.start, r.end);
    }
    return flat;
  }

  // 播放器报读取位置。urgent：读到了还没下载的地方、正在原地等——立刻原地抢占到该位置；
  // 否则正常往前滑动窗口。
  noteReadHead(offset: number, urgent: boolean): void {
    if (this.closed || offset < 0) {
      return;
    }
    this.readHead = offset;
    this.syncWindow(offset, urgent);
    this.armWatchdog();
  }

  async readRange(offset: number, length: number, timeoutMs: number): Promise<ArrayBuffer | null> {
    if (this.closed) {
      return null;
    }
    const wanted: number = this.clampLength(offset, length);
    if (wanted <= 0) {
      return new ArrayBuffer(0);
    }
    this.readHead = offset + wanted;
    this.ensureRange(offset, wanted, true);
    const deadline: number = Date.now() + timeoutMs;
    let attempt: number = 0;
    while (!this.closed) {
      const remaining: number = deadline - Date.now();
      if (remaining <= 0) {
        return null;
      }
      if (!await this.waitForBuffered(offset, wanted, remaining)) {
        return null;
      }
      if (this.localPath !== '') {
        try {
          const buffer: ArrayBuffer = new ArrayBuffer(wanted);
          const fd: number = fileIo.openSync(this.localPath, fileIo.OpenMode.READ_ONLY).fd;
          let readBytes: number = 0;
          try {
            readBytes = fileIo.readSync(fd, buffer, { offset, length: wanted });
          } finally {
            fileIo.closeSync(fd);
          }
          if (readBytes === wanted) {
            this.syncWindow(offset + readBytes, false);
            return buffer;
          }
        } catch (e) {
          logW(`VideoStreamSession.readRange retry(${attempt}): ${e}`);
        }
      }
      attempt++;
      if (attempt > 40) {
        return null;
      }
      await new Promise<void>((resolve: (v: void) => void): void => {
        setTimeout((): void => resolve(), 50);
      });
    }
    return null;
  }

  read(buffer: ArrayBuffer, length: number, pos?: number): number {
    if (this.closed) {
      return -2;
    }
    const offset: number = pos !== undefined ? pos : this.readHead;
    this.readHead = Math.max(this.readHead, offset + Math.max(0, length));
    this.syncWindow(offset, false);
    const wanted: number = this.clampLength(offset, length);
    if (wanted <= 0) {
      return -1;
    }
    if (this.localPath === '') {
      this.ensureRange(offset, Math.max(wanted, CHUNK_SIZE), true);
      return 0;
    }
    const buffered: number = this.bufferedFrom(offset);
    if (buffered <= 0) {
      this.ensureRange(offset, Math.max(wanted, CHUNK_SIZE), true);
      return 0;
    }
    try {
      const fd: number = fileIo.openSync(this.localPath, fileIo.OpenMode.READ_ONLY).fd;
      const readable: number = Math.min(wanted, buffered);
      let readBytes: number = 0;
      try {
        readBytes = fileIo.readSync(fd, buffer, { offset, length: readable });
      } finally {
        fileIo.closeSync(fd);
      }
      this.syncWindow(offset + readBytes, false);
      return readBytes;
    } catch (e) {
      logE(`VideoStreamSession.read failed: ${e}`);
      return -2;
    }
  }

  ensureRange(offset: number, length: number, urgent: boolean = false): void {
    if (this.closed || this.fileId === 0 || length <= 0) {
      return;
    }
    this.syncWindow(offset, urgent, length);
    this.armWatchdog();
  }

  // ── 核心：连续滑动窗口调度 ─────────────────────────────────────────────

  private isFetchingTail(): boolean {
    return this.tailPhase === 'fetching_tail';
  }

  private effectiveWindowBytes(): number {
    return Math.max(MIN_SLIDING_WINDOW_BYTES, this.highWaterBytes);
  }

  private alignDown(offset: number): number {
    return Math.max(0, Math.floor(offset / CHUNK_SIZE) * CHUNK_SIZE);
  }

  private tailOffset(): number {
    if (this.resolvedTailStart >= 0 && this.resolvedTailLength > 0) {
      return this.resolvedTailStart;
    }
    if (this.totalSize <= 0) {
      return 0;
    }
    const tailBytes: number = Math.min(PREPARE_TAIL_BYTES, this.totalSize);
    return Math.max(0, this.totalSize - tailBytes);
  }

  private tailLength(): number {
    if (this.resolvedTailStart >= 0 && this.resolvedTailLength > 0) {
      return this.resolvedTailLength;
    }
    if (this.totalSize <= 0) {
      return 0;
    }
    return Math.min(PREPARE_TAIL_BYTES, this.totalSize);
  }

  private hasTailBuffered(): boolean {
    const len: number = this.tailLength();
    if (len <= 0) {
      return true;
    }
    return this.hasRange(this.tailOffset(), len);
  }

  private isReadyForPlayback(): boolean {
    if (this.totalSize > 0 && this.totalSize <= PREPARE_HEAD_BYTES) {
      return this.hasRange(0, this.totalSize);
    }
    if (this.tailPhase === 'not_needed') {
      return this.bufferedFrom(0) >= this.fastStartReadyBytes;
    }
    const headNeeded: number = this.totalSize > 0
      ? Math.min(PREPARE_HEAD_BYTES, this.totalSize)
      : PREPARE_HEAD_BYTES;
    return this.bufferedFrom(0) >= headNeeded && this.hasTailBuffered();
  }

  // 前 64~256 KB 落地后立即探测 MP4 Box 布局：
  //   - faststart：跳过尾块，拿到 moovEnd + 256 KB 即可秒播；
  //   - moov_at_end / 非 MP4：不等头部下完 6 MB，立刻原地切换先拿 1 MB 尾块再切回头部。
  private maybeResolveTailRequirement(): void {
    if (this.closed || this.tailPhase !== 'pending_probe') {
      return;
    }
    if (this.totalSize <= PREPARE_HEAD_BYTES || this.hasTailBuffered()) {
      this.tailPhase = 'done';
      return;
    }
    if (this.readHead >= PREPARE_HEAD_BYTES) {
      // 用户已经主动拖动到后面了，不再强行插队拉尾块。
      this.tailPhase = 'done';
      return;
    }
    const headBuffered: number = this.bufferedFrom(0);
    if (headBuffered < MP4_PROBE_MIN_BYTES) {
      return;
    }
    const probe: Mp4ProbeResult = probeMp4FastStartFromFile(this.localPath, headBuffered);
    if (probe.kind === 'faststart') {
      this.tailPhase = 'not_needed';
      const target: number = Math.max(FASTSTART_MIN_READY_BYTES, probe.moovEnd + FASTSTART_PADDING_BYTES);
      this.fastStartReadyBytes = this.totalSize > 0 ? Math.min(this.totalSize, target) : target;
      logW(`[VideoStream] probe file=${this.fileId} verdict=faststart moovEnd=${probe.moovEnd}` +
        ` readyKB=${Math.round(this.fastStartReadyBytes / 1024)} headKB=${Math.round(headBuffered / 1024)}`);
      this.notifyProgress();
      return;
    }
    if (probe.kind === 'moov_at_end' || headBuffered >= MP4_PROBE_FALLBACK_BYTES) {
      if (probe.kind === 'moov_at_end' && probe.mdatEnd > 0 && this.totalSize > probe.mdatEnd) {
        const moovRemaining: number = this.totalSize - probe.mdatEnd;
        if (moovRemaining > 0 && moovRemaining <= MAX_MOOV_TAIL_BYTES) {
          const alignedStart: number = Math.max(0, Math.floor(probe.mdatEnd / TAIL_ALIGN_BYTES) * TAIL_ALIGN_BYTES);
          this.resolvedTailStart = alignedStart;
          this.resolvedTailLength = this.totalSize - alignedStart;
        }
      }
      if (this.hasTailBuffered()) {
        this.tailPhase = 'done';
        return;
      }
      this.tailPhase = 'fetching_tail';
      const fetchStart: number = this.tailOffset();
      const fetchLen: number = this.tailLength();
      logW(`[VideoStream] probe file=${this.fileId} verdict=${probe.kind}` +
        ` headKB=${Math.round(headBuffered / 1024)} -> fetchTail start=${fetchStart} lenKB=${Math.round(fetchLen / 1024)}`);
      this.issueDownload(fetchStart, fetchLen, true);
    }
  }

  private syncWindow(originOffset: number, urgent: boolean, minRequestedLen: number = 0): void {
    if (this.closed || this.fileId === 0) {
      return;
    }
    if (this.tailPhase === 'fetching_tail') {
      const tailStart: number = this.tailOffset();
      if (!urgent || originOffset >= tailStart) {
        return;
      }
      // 紧急读取/Seek 发生在尾块之外，立刻放弃尾块优先响应播放器。
      this.tailPhase = 'done';
    }

    const base: number = Math.max(0, originOffset);
    const windowBytes: number = Math.max(this.effectiveWindowBytes(), minRequestedLen);
    const desiredEnd: number = this.limitEnd(base + windowBytes);
    const frontier: number = base + this.bufferedFrom(base);
    if (frontier >= desiredEnd) {
      return;
    }

    const alignedOffset: number = this.alignDown(frontier);
    const requestLimit: number = Math.max(1, desiredEnd - alignedOffset);
    const hasActive: boolean = this.activeStart >= 0 && this.activeEnd > this.activeStart && this.tdActive;

    if (urgent) {
      if (hasActive) {
        const activeFrontier: number = this.activeStart + this.bufferedFrom(this.activeStart);
        const nearActiveFrontier: boolean =
          frontier >= this.activeStart &&
          frontier < Math.max(this.activeStart, activeFrontier) + URGENT_NEAR_FRONTIER_BYTES;
        if (nearActiveFrontier && frontier < this.activeEnd) {
          return;
        }
      }
      this.seekCount++;
      this.issueDownload(alignedOffset, requestLimit, true);
      return;
    }

    if (!hasActive) {
      this.issueDownload(alignedOffset, requestLimit, false);
      return;
    }

    // 下载前沿落到旧窗口外，必须重定位窗口。
    if (frontier < this.activeStart || frontier >= this.activeEnd) {
      this.seekCount++;
      this.issueDownload(alignedOffset, requestLimit, false);
      return;
    }

    // 仍在当前窗口内：只有当新窗口能显著延展（>= 4 MiB），或触及 EOF / 剩余已不足低水位，
    // 才原地滑窗，避免播放器每前进 32~64 KB 就高频轰炸 downloadFile。
    if (desiredEnd > this.activeEnd) {
      const remainingInActive: number = this.activeEnd - frontier;
      const extension: number = desiredEnd - this.activeEnd;
      const reachingEof: boolean = this.totalSize > 0 && desiredEnd >= this.totalSize && this.activeEnd < this.totalSize;
      const lowWater: number = Math.min(SLIDE_STEP_BYTES, Math.floor(windowBytes * SLIDE_LOW_WATER_RATIO));
      const nearEnd: boolean = remainingInActive <= lowWater;
      if (extension >= SLIDE_STEP_BYTES || (reachingEof && (nearEnd || extension >= CHUNK_SIZE)) ||
        (nearEnd && extension >= 2 * CHUNK_SIZE)) {
        this.slideCount++;
        this.issueDownload(alignedOffset, requestLimit, false);
      }
    }
  }

  private issueDownload(offset: number, length: number, resetRetry: boolean): void {
    if (this.closed || this.fileId === 0 || length <= 0) {
      return;
    }
    this.clearRetryTimer();
    if (resetRetry) {
      this.retryAttempt = 0;
    }
    const wasActive: boolean = this.tdActive;
    const seq: number = ++this.requestSeq;
    this.activeStart = offset;
    this.activeEnd = this.limitEnd(offset + length);
    this.tdActive = true;
    this.lastProgressMs = Date.now();
    if (!wasActive) {
      transferCoordinator.downloadSpeed.forgetFile(this.fileId);
    }

    const req: TdRequest = { '@type': 'downloadFile' };
    req['file_id'] = this.fileId;
    req['priority'] = STREAM_PRIORITY;
    req['offset'] = offset;
    req['limit'] = length;
    // synchronous=false：由 updateFile 持续驱动，使 TDLib FileDownloader 长存活，
    // 后续滑窗命中 update_downloaded_part() 原地更新，零排空、零重连。
    req['synchronous'] = false;

    this.client.send(req, STREAM_REQUEST_TIMEOUT_MS).then((f: TdObject): void => {
      if (this.closed || seq !== this.requestSeq) {
        return;
      }
      this.applyFile(f);
      if (this.closed || seq !== this.requestSeq) {
        return;
      }
      const local = f['local'] as TdObject | undefined;
      const completed: boolean = local !== undefined && local['is_downloading_completed'] === true;
      const explicitlyInactive: boolean = local !== undefined && local['is_downloading_active'] === false;
      if (completed) {
        this.tdActive = false;
        this.retryAttempt = 0;
        transferCoordinator.downloadSpeed.forgetFile(this.fileId);
        return;
      }
      if (explicitlyInactive) {
        this.tdActive = false;
        transferCoordinator.downloadSpeed.forgetFile(this.fileId);
        this.handleInactiveWindow(offset, length, seq, 'downloadFile returned inactive');
      }
    }).catch((e: TdError): void => {
      if (this.closed || seq !== this.requestSeq) {
        return;
      }
      this.tdActive = false;
      this.scheduleRetry(offset, length, seq, e.message);
    });
  }

  private completeTailFetch(): void {
    const tailStart: number = this.tailOffset();
    this.tailPhase = 'done';
    if (this.readHead >= tailStart) {
      this.readHead = 0;
    }
    this.syncWindow(this.readHead, false);
  }

  private handleInactiveWindow(offset: number, length: number, seq: number, reason: string): void {
    if (this.closed || seq !== this.requestSeq) {
      return;
    }
    if (this.tailPhase === 'fetching_tail') {
      if (this.hasTailBuffered()) {
        this.completeTailFetch();
      } else {
        this.scheduleRetry(this.tailOffset(), this.tailLength(), seq, reason);
      }
      return;
    }
    const frontier: number = this.readHead + this.bufferedFrom(this.readHead);
    const desiredEnd: number = this.limitEnd(this.readHead + this.effectiveWindowBytes());
    if (frontier >= desiredEnd) {
      this.retryAttempt = 0;
      return;
    }
    // 窗口本身已经下到 activeEnd：立刻平滑推进下一段，不需要退避等待。
    if (this.activeEnd > 0 && frontier >= this.activeEnd) {
      this.retryAttempt = 0;
      this.syncWindow(this.readHead, false);
      return;
    }
    this.scheduleRetry(this.alignDown(frontier), Math.max(1, desiredEnd - this.alignDown(frontier)), seq, reason);
  }

  private scheduleRetry(offset: number, length: number, seq: number, reason: string): void {
    if (this.closed || seq !== this.requestSeq) {
      return;
    }
    this.retryAttempt++;
    if (this.retryAttempt > MAX_REQUEST_RETRIES) {
      logE(`VideoStreamSession.download ${this.fileId}@${offset}+${length} failed after retries: ${reason}`);
      return;
    }
    const delayMs: number = Math.min(4000, 300 * Math.pow(2, this.retryAttempt - 1));
    logW(`VideoStreamSession.download ${this.fileId}@${offset}+${length} retry ${this.retryAttempt}: ${reason}`);
    this.clearRetryTimer();
    this.retryTimer = setTimeout((): void => {
      this.retryTimer = -1;
      if (this.closed || seq !== this.requestSeq) {
        return;
      }
      if (this.tailPhase === 'fetching_tail') {
        if (this.hasTailBuffered()) {
          this.completeTailFetch();
        } else {
          this.issueDownload(this.tailOffset(), this.tailLength(), false);
        }
        return;
      }
      const frontier: number = this.readHead + this.bufferedFrom(this.readHead);
      const desiredEnd: number = this.limitEnd(this.readHead + this.effectiveWindowBytes());
      if (frontier < desiredEnd) {
        const nextOffset: number = this.alignDown(frontier);
        this.issueDownload(nextOffset, Math.max(1, desiredEnd - nextOffset), false);
      }
    }, delayMs);
  }

  private onConnectionUpdate(update: TdObject): void {
    const state = update['state'] as TdObject | undefined;
    const ready: boolean = state?.['@type'] === 'connectionStateReady';
    const recovered: boolean = ready && !this.connectionReady;
    this.connectionReady = ready;
    if (recovered && !this.closed) {
      this.retryAttempt = 0;
      this.stallRecoveries = 0;
      this.lastProgressMs = Date.now();
      if (!this.tdActive) {
        if (this.tailPhase === 'fetching_tail' && !this.hasTailBuffered()) {
          this.issueDownload(this.tailOffset(), this.tailLength(), true);
        } else {
          this.syncWindow(this.readHead, false);
        }
      }
    }
  }

  private armWatchdog(): void {
    if (this.closed || this.watchdogTimer !== -1) {
      return;
    }
    this.watchdogTimer = setTimeout((): void => {
      this.watchdogTimer = -1;
      if (this.closed) {
        return;
      }
      this.checkProgressAndStall();
      if (!this.closed) {
        this.armWatchdog();
      }
    }, WATCHDOG_INTERVAL_MS);
  }

  private checkProgressAndStall(): void {
    const totalNow: number = this.totalBufferedBytes();
    if (totalNow > this.lastProgressBytes) {
      this.lastProgressBytes = totalNow;
      this.lastProgressMs = Date.now();
      this.stallRecoveries = 0;
    }
    if (!this.connectionReady) {
      return;
    }
    const needTail: boolean = this.tailPhase === 'fetching_tail' && !this.hasTailBuffered();
    const frontier: number = this.readHead + this.bufferedFrom(this.readHead);
    const desiredEnd: number = this.limitEnd(this.readHead + this.effectiveWindowBytes());
    const needMore: boolean = needTail || frontier < desiredEnd;
    if (!needMore) {
      this.lastProgressMs = Date.now();
      return;
    }
    if (!this.tdActive && this.retryTimer === -1) {
      if (needTail) {
        this.issueDownload(this.tailOffset(), this.tailLength(), false);
      } else {
        this.syncWindow(this.readHead, false);
      }
      return;
    }
    const stalledMs: number = Date.now() - this.lastProgressMs;
    if (stalledMs < STALL_WATCHDOG_MS) {
      return;
    }
    this.lastProgressMs = Date.now();
    this.stallRecoveries++;
    const targetOffset: number = needTail ? this.tailOffset() : this.alignDown(frontier);
    const targetLen: number = needTail ? this.tailLength() : Math.max(1, desiredEnd - targetOffset);
    logW(`[VideoStream] stall recovery #${this.stallRecoveries} file=${this.fileId} offset=${targetOffset}`);
    if (this.stallRecoveries >= 2) {
      // 第二次仍卡死：先取消再重挂，强制 TDLib 重建下载器脱离异常状态。
      const cancelReq: TdRequest = { '@type': 'cancelDownloadFile' };
      cancelReq['file_id'] = this.fileId;
      cancelReq['only_if_pending'] = false;
      this.client.send(cancelReq).catch((): void => {});
    }
    this.issueDownload(targetOffset, targetLen, true);
  }

  private onFileUpdate(update: TdObject): void {
    if (this.closed) {
      return;
    }
    const f = update['file'] as TdObject | undefined;
    if (f !== undefined) {
      this.applyFile(f, true);
    }
  }

  private applyFile(file: TdObject, fromUpdate: boolean = false): void {
    if (this.closed) {
      return;
    }
    const id = file['id'] as number | undefined;
    if (id !== this.fileId) {
      return;
    }
    if (this.totalSize <= 0) {
      this.totalSize = ((file['size'] as number | undefined) ?? 0) ||
        ((file['expected_size'] as number | undefined) ?? 0);
    }
    const local = file['local'] as TdObject | undefined;
    if (local === undefined) {
      return;
    }
    const path: string = (local['path'] as string | undefined) ?? '';
    if (path !== '' && path !== this.localPath) {
      this.localPath = path;
      this.notifyProgress();
    }
    const downloadOffset: number = (local['download_offset'] as number | undefined) ?? 0;
    const prefix: number = (local['downloaded_prefix_size'] as number | undefined) ?? 0;
    if (prefix > 0) {
      this.addRange(downloadOffset, downloadOffset + prefix);
    }
    const downloaded: number = (local['downloaded_size'] as number | undefined) ?? 0;
    const totalGot: number = Math.max(downloaded, prefix);
    if (totalGot > 0 && this.tdActive) {
      transferCoordinator.downloadSpeed.recordFileBytes(this.fileId, totalGot);
    }
    const done: boolean = (local['is_downloading_completed'] as boolean | undefined) ?? false;
    if (done && this.totalSize > 0) {
      this.addRange(0, this.totalSize);
    }
    // 注意：绝不能在 downloaded_prefix_size === 0 时用 downloaded_size 伪造 [0, downloaded)！
    // TDLib 的 downloaded_size 是文件内所有离散分片的总和（可能来自尾块或并行乱序分片），
    // 并非从偏移 0 开始的连续有效前缀；伪造该段会让 MP4 探测与 FFmpeg 直接读到稀疏全零洞，
    // 立即报 AVERROR_INVALIDDATA (-1094995529) 并错误切去拉尾块。

    const totalNow: number = this.totalBufferedBytes();
    const now: number = Date.now();
    if (this.initialBufferedBytes < 0) {
      this.initialBufferedBytes = fromUpdate ? 0 : totalNow;
      this.speedSampleBytes = this.initialBufferedBytes;
      this.speedSampleMs = now;
    }
    if (totalNow > this.lastProgressBytes) {
      if (this.lastProgressBytes > 0 || totalNow > this.initialBufferedBytes) {
        const delta: number = totalNow - Math.max(this.lastProgressBytes, this.initialBufferedBytes);
        if (delta > 0) {
          this.sessionDownloadedBytes += delta;
        }
      }
      this.lastProgressBytes = totalNow;
      this.lastProgressMs = now;
      this.retryAttempt = 0;
      this.stallRecoveries = 0;
      const sampleElapsed: number = now - this.speedSampleMs;
      if (sampleElapsed >= 1000) {
        const sampleDelta: number = totalNow - this.speedSampleBytes;
        if (sampleDelta > 0) {
          const bps: number = (sampleDelta * 1000) / sampleElapsed;
          if (bps > this.peakBytesPerSec) {
            this.peakBytesPerSec = bps;
          }
        }
        this.speedSampleBytes = totalNow;
        this.speedSampleMs = now;
      }
    }

    if (this.closed) {
      return;
    }

    // 探测 MP4 moov 位置或检查尾块是否落地
    this.maybeResolveTailRequirement();
    if (this.tailPhase === 'fetching_tail' && this.hasTailBuffered()) {
      this.completeTailFetch();
      return;
    }

    if (done) {
      this.tdActive = false;
      transferCoordinator.downloadSpeed.forgetFile(this.fileId);
      return;
    }

    if (fromUpdate && typeof local['is_downloading_active'] === 'boolean') {
      const isActive: boolean = local['is_downloading_active'] as boolean;
      this.tdActive = isActive;
      if (!isActive && this.activeStart >= 0) {
        transferCoordinator.downloadSpeed.forgetFile(this.fileId);
        this.handleInactiveWindow(this.activeStart, Math.max(1, this.activeEnd - this.activeStart),
          this.requestSeq, 'updateFile inactive');
        return;
      }
    }

    // 正常推进期间如果下载前沿快追上窗口末端，原地把窗口往前滑。
    if (this.tdActive && this.tailPhase !== 'fetching_tail') {
      this.syncWindow(this.readHead, false);
    }
  }

  private addRange(start: number, end: number): void {
    if (end <= start) {
      return;
    }
    const range: ByteRange = { start, end: this.limitEnd(end) };
    const merged: ByteRange[] = [];
    let inserted: boolean = false;
    for (const r of this.ranges) {
      if (r.end < range.start) {
        merged.push(r);
      } else if (range.end < r.start) {
        if (!inserted) {
          merged.push(range);
          inserted = true;
        }
        merged.push(r);
      } else {
        range.start = Math.min(range.start, r.start);
        range.end = Math.max(range.end, r.end);
      }
    }
    if (!inserted) {
      merged.push(range);
    }
    this.ranges = merged;
    this.notifyProgress();
  }

  private totalBufferedBytes(): number {
    let total: number = 0;
    for (const r of this.ranges) {
      total += r.end - r.start;
    }
    return total;
  }

  private hasRange(offset: number, length: number): boolean {
    const end: number = this.limitEnd(offset + length);
    for (const r of this.ranges) {
      if (r.start <= offset && r.end >= end) {
        return true;
      }
    }
    return false;
  }

  private bufferedFrom(offset: number): number {
    for (const r of this.ranges) {
      if (r.start <= offset && r.end > offset) {
        return r.end - offset;
      }
    }
    return 0;
  }

  private clampLength(offset: number, length: number): number {
    if (this.totalSize > 0) {
      return Math.max(0, Math.min(length, this.totalSize - offset));
    }
    return length;
  }

  private limitEnd(end: number): number {
    return this.totalSize > 0 ? Math.min(end, this.totalSize) : end;
  }

  private maybeLogReady(): void {
    if (this.readyLogged || this.startedAt <= 0 || !this.isReadyForPlayback()) {
      return;
    }
    this.readyLogged = true;
    logW(`[VideoStream] ready file=${this.fileId} ms=${Date.now() - this.startedAt}` +
      ` tail=${this.tailPhase} headKB=${Math.round(this.bufferedFrom(0) / 1024)}`);
  }

  private notifyProgress(): void {
    this.maybeLogReady();
    const buffered: number = this.bufferedFrom(0);
    for (const l of this.progressListeners) {
      l(buffered, this.totalSize);
    }
  }

  private clearTimer(id: number): void {
    if (id !== -1 && typeof clearTimeout === 'function') {
      clearTimeout(id);
    }
  }

  private clearRetryTimer(): void {
    this.clearTimer(this.retryTimer);
    this.retryTimer = -1;
  }

  private clearWatchdogTimer(): void {
    this.clearTimer(this.watchdogTimer);
    this.watchdogTimer = -1;
  }
}
