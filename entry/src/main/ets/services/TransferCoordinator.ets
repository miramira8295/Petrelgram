// 全局传输协调器（TransferCoordinator）：
// 1. 统一协调高优播放流（L0）对低优大任务（VideoHeadPrefetcher L4、BackgroundCache L6）的抢占与恢复；
// 2. 提供全局 3 秒滑动窗口 EWMA 实时吞吐率估计器（TransferSpeedEstimator），带迟滞带与切网重置。
import { resumeDocumentThumbs, setDocumentThumbConcurrencyProvider } from '../util/documentFileChannel';

export interface PlaybackPreemptable {
  suspendForPlayback: (activeFileId: number) => void;
  resumeAfterPlayback: () => void;
}

const SPEED_SAMPLE_MIN_MS: number = 300;
const SPEED_DECAY_MS: number = 3500;
const SPEED_EWMA_ALPHA: number = 0.35;
const SLOW_ENTER_BPS: number = 512 * 1024; // < 512 KB/s 进入慢网
const SLOW_EXIT_BPS: number = 768 * 1024;  // >= 768 KB/s 恢复正常（防抖迟滞带）

interface FileProgressCursor {
  bytes: number;
  atMs: number;
}

export class TransferSpeedEstimator {
  private cursors: Map<number, FileProgressCursor> = new Map();
  private windowBytes: number = 0;
  private windowStartMs: number = 0;
  private ewmaBps: number = 0;
  private lastSampleMs: number = 0;
  private slowState: boolean = false;
  private onSlowChange: ((slow: boolean) => void) | null = null;

  setSlowChangeListener(listener: ((slow: boolean) => void) | null): void {
    this.onSlowChange = listener;
  }

  recordFileBytes(fileId: number, downloadedBytes: number, nowMs: number = Date.now()): void {
    if (fileId <= 0 || downloadedBytes < 0) {
      return;
    }
    const prev: FileProgressCursor | undefined = this.cursors.get(fileId);
    this.cursors.set(fileId, { bytes: downloadedBytes, atMs: nowMs });
    if (prev === undefined || downloadedBytes <= prev.bytes) {
      return;
    }
    const delta: number = downloadedBytes - prev.bytes;
    if (this.windowStartMs === 0 || nowMs - this.windowStartMs > SPEED_DECAY_MS) {
      this.windowStartMs = prev.atMs > 0 && nowMs - prev.atMs <= SPEED_DECAY_MS ? prev.atMs : nowMs;
      this.windowBytes = delta;
    } else {
      this.windowBytes += delta;
    }
    const elapsedMs: number = nowMs - this.windowStartMs;
    if (elapsedMs >= SPEED_SAMPLE_MIN_MS) {
      const instantBps: number = (this.windowBytes * 1000) / elapsedMs;
      this.ewmaBps = this.ewmaBps <= 0
        ? instantBps
        : (this.ewmaBps * (1 - SPEED_EWMA_ALPHA) + instantBps * SPEED_EWMA_ALPHA);
      this.lastSampleMs = nowMs;
      this.windowStartMs = nowMs;
      this.windowBytes = 0;
      const nextSlow: boolean = this.slowState
        ? this.ewmaBps < SLOW_EXIT_BPS
        : (this.ewmaBps > 0 && this.ewmaBps < SLOW_ENTER_BPS);
      if (nextSlow !== this.slowState) {
        this.slowState = nextSlow;
        this.onSlowChange?.(nextSlow);
      }
    }
  }

  forgetFile(fileId: number): void {
    this.cursors.delete(fileId);
  }

  bytesPerSecond(nowMs: number = Date.now()): number {
    if (this.lastSampleMs === 0 || nowMs - this.lastSampleMs > SPEED_DECAY_MS * 2) {
      return 0;
    }
    return this.ewmaBps;
  }

  isSlowNetwork(nowMs: number = Date.now()): boolean {
    const bps: number = this.bytesPerSecond(nowMs);
    if (bps <= 0) {
      return false;
    }
    return this.slowState;
  }

  reset(): void {
    const wasSlow: boolean = this.slowState;
    this.cursors.clear();
    this.windowBytes = 0;
    this.windowStartMs = 0;
    this.ewmaBps = 0;
    this.lastSampleMs = 0;
    this.slowState = false;
    if (wasSlow) {
      this.onSlowChange?.(false);
    }
  }
}

class TransferCoordinator {
  private activePlaybacks: Map<number, number> = new Map();
  private fullscreenFocusOwners: Map<string, number> = new Map();
  private preemptables: Set<PlaybackPreemptable> = new Set();
  private viewportBusyOwners: Set<string> = new Set();
  private viewportListeners: Set<(busy: boolean) => void> = new Set();
  private slowListeners: Set<(slow: boolean) => void> = new Set();
  private fullscreenFocusListeners: Set<(active: boolean) => void> = new Set();
  private currentNetwork: string = 'other';
  readonly downloadSpeed: TransferSpeedEstimator = new TransferSpeedEstimator();

  constructor() {
    this.downloadSpeed.setSlowChangeListener((slow: boolean): void => {
      this.notifySlowListeners(slow);
    });
    setDocumentThumbConcurrencyProvider(
      (): number => this.isFullscreenFocus() ? 0 : (this.downloadSpeed.isSlowNetwork() ? 2 : 4));
  }

  registerPreemptable(target: PlaybackPreemptable): () => void {
    this.preemptables.add(target);
    if (this.isPlaybackActive() || this.isFullscreenFocus()) {
      target.suspendForPlayback(this.primaryFocusFileId());
    }
    return (): void => {
      this.preemptables.delete(target);
    };
  }

  beginPlayback(fileId: number): void {
    if (fileId <= 0) {
      return;
    }
    const prevCount: number = this.activePlaybacks.get(fileId) ?? 0;
    this.activePlaybacks.set(fileId, prevCount + 1);
    this.preemptables.forEach((target: PlaybackPreemptable): void => {
      target.suspendForPlayback(fileId);
    });
  }

  endPlayback(fileId: number): void {
    if (fileId <= 0) {
      return;
    }
    const next: number = (this.activePlaybacks.get(fileId) ?? 0) - 1;
    if (next > 0) {
      this.activePlaybacks.set(fileId, next);
      return;
    }
    this.activePlaybacks.delete(fileId);
    if (this.activePlaybacks.size === 0 && this.fullscreenFocusOwners.size === 0) {
      this.preemptables.forEach((target: PlaybackPreemptable): void => {
        target.resumeAfterPlayback();
      });
    }
  }

  isPlaybackActive(): boolean {
    return this.activePlaybacks.size > 0;
  }

  primaryPlaybackFileId(): number {
    const first = this.activePlaybacks.keys().next();
    return first.done ? 0 : first.value;
  }

  isFullscreenFocus(): boolean {
    return this.fullscreenFocusOwners.size > 0;
  }

  primaryFocusFileId(): number {
    const playing: number = this.primaryPlaybackFileId();
    if (playing > 0) {
      return playing;
    }
    let focused: number = 0;
    this.fullscreenFocusOwners.forEach((fid: number): void => {
      if (focused === 0 && fid > 0) {
        focused = fid;
      }
    });
    return focused;
  }

  beginFullscreenFocus(owner: string, activeFileId: number = 0): void {
    if (owner === '') {
      return;
    }
    const wasFocused: boolean = this.fullscreenFocusOwners.size > 0;
    this.fullscreenFocusOwners.set(owner, activeFileId > 0 ? activeFileId : 0);
    const focusId: number = activeFileId > 0 ? activeFileId : this.primaryFocusFileId();
    this.preemptables.forEach((target: PlaybackPreemptable): void => {
      target.suspendForPlayback(focusId);
    });
    if (!wasFocused) {
      this.notifyFullscreenFocusListeners(true);
    }
  }

  updateFullscreenFocusFile(owner: string, activeFileId: number): void {
    if (owner === '' || !this.fullscreenFocusOwners.has(owner)) {
      return;
    }
    this.fullscreenFocusOwners.set(owner, activeFileId > 0 ? activeFileId : 0);
    if (activeFileId > 0) {
      this.preemptables.forEach((target: PlaybackPreemptable): void => {
        target.suspendForPlayback(activeFileId);
      });
    }
  }

  endFullscreenFocus(owner: string): void {
    if (owner === '' || !this.fullscreenFocusOwners.has(owner)) {
      return;
    }
    this.fullscreenFocusOwners.delete(owner);
    if (this.fullscreenFocusOwners.size === 0) {
      this.notifyFullscreenFocusListeners(false);
      resumeDocumentThumbs();
      if (this.activePlaybacks.size === 0) {
        this.preemptables.forEach((target: PlaybackPreemptable): void => {
          target.resumeAfterPlayback();
        });
      }
    }
  }

  subscribeFullscreenFocus(listener: (active: boolean) => void): () => void {
    this.fullscreenFocusListeners.add(listener);
    return (): void => {
      this.fullscreenFocusListeners.delete(listener);
    };
  }

  setViewportBusy(owner: string, busy: boolean): void {
    if (owner === '') {
      return;
    }
    const wasBusy: boolean = this.viewportBusyOwners.size > 0;
    if (busy) {
      this.viewportBusyOwners.add(owner);
    } else {
      this.viewportBusyOwners.delete(owner);
    }
    const nowBusy: boolean = this.viewportBusyOwners.size > 0;
    if (wasBusy !== nowBusy) {
      this.notifyViewportListeners(nowBusy);
    }
  }

  isViewportBusy(): boolean {
    return this.viewportBusyOwners.size > 0;
  }

  subscribeViewportBusy(listener: (busy: boolean) => void): () => void {
    this.viewportListeners.add(listener);
    return (): void => {
      this.viewportListeners.delete(listener);
    };
  }

  subscribeSlowNetwork(listener: (slow: boolean) => void): () => void {
    this.slowListeners.add(listener);
    return (): void => {
      this.slowListeners.delete(listener);
    };
  }

  networkType(): string {
    return this.currentNetwork;
  }

  onNetworkChanged(network: string): void {
    this.currentNetwork = network;
    this.downloadSpeed.reset();
  }

  private notifySlowListeners(slow: boolean): void {
    this.slowListeners.forEach((listener: (slow: boolean) => void): void => {
      listener(slow);
    });
  }

  private notifyFullscreenFocusListeners(active: boolean): void {
    this.fullscreenFocusListeners.forEach((listener: (active: boolean) => void): void => {
      listener(active);
    });
  }

  private notifyViewportListeners(busy: boolean): void {
    this.viewportListeners.forEach((listener: (busy: boolean) => void): void => {
      listener(busy);
    });
  }

  reset(): void {
    const wasBusy: boolean = this.viewportBusyOwners.size > 0;
    const wasFocused: boolean = this.fullscreenFocusOwners.size > 0;
    this.activePlaybacks.clear();
    this.fullscreenFocusOwners.clear();
    this.viewportBusyOwners.clear();
    this.currentNetwork = 'other';
    this.downloadSpeed.reset();
    if (wasFocused) {
      this.notifyFullscreenFocusListeners(false);
    }
    if (wasBusy) {
      this.notifyViewportListeners(false);
    }
  }
}

export const transferCoordinator: TransferCoordinator = new TransferCoordinator();
