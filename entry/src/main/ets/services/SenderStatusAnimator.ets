import { UIContext } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { chatEnv } from '../util/chatEnvMirror';
import { subscribeChatAnimationGate } from '../util/chatAnimationGate';
import { subscribeSenderAnimationPark } from '../util/senderAnimationPark';
import {
  MAX_ANIMATED_STATUS_TRACKS, STATUS_TRACK_IDLE_RELEASE_MS, STATUS_WEBM_BUSY_RETRY_MS,
  TGS_STATUS_FRAME_CACHE_MAX, TGS_STATUS_RENDER_PX, canAnimateSenderStatus,
  selectActiveStatusTrackKeys, senderStatusAnimationKey
} from '../util/senderStatusAnimationPolicy';
import { stickerFrameClock } from '../util/stickerFrameClock';
import { tgsFrameDue, tgsFrameIndexAt, tgsFrameStep, tgsPlaybackFps } from '../util/tgsPlayback';
import { tgsPowerSuspended } from '../util/tgsPowerGate';
import {
  TgsOpenOutcome, TgsRenderResult, TgsRenderTicket,
  queueTgsOpenTicketed, queueTgsRenderTicketed, tgsClose
} from '../util/tgsRenderQueue';
import { alphaClipFps, alphaPlayableIndex } from '../util/webm/alphaPlayback';
import {
  AlphaAcquireResult, AlphaClip, acquireAlphaSticker, releaseAlphaSticker
} from './AlphaStickerStore';

// 群聊昵称旁动态表情状态的共享驱动引擎：
// - 按 customEmojiId 共享唯一一条解码/渲染轨道：同屏同一用户 15 条消息只开 1 份
//   64×64 rlottie（或 1 份 AlphaClip），全部气泡直接画同一张 PixelMap；
// - 全部轨道共用 1 个 stickerFrameClock（displaySync）订阅，零独立定时器；
// - 接入 chatAnimationGate（滚动即冻结）、senderAnimationPark（退场即停）、
//   tgsPowerSuspended（省电/减弱动效/关闭动态表情即回落静态缩略图）；
// - 同时最多 MAX_ANIMATED_STATUS_TRACKS(8) 个不同 customEmojiId 动，超出保持静态缩略图；
// - 释放 PixelMap 与 tgsClose 全部走异步分批释放，避免退场掉帧。
export type EmojiStatusFrameListener = (
  frame: image.PixelMap | undefined,
  width: number,
  height: number
) => void;

interface StatusTrack {
  readonly key: string;
  readonly customEmojiId: string;
  readonly format: string;
  readonly path: string;
  readonly uid: string;
  listeners: Map<EmojiStatusFrameListener, UIContext>;
  activeSlot: boolean;
  opening: boolean;
  failed: boolean;
  busyUntil: number;
  idleTimer: number;
  epoch: number;

  // TGS 原生渲染状态
  tgsHandle: number;
  tgsTotalFrames: number;
  tgsSourceFps: number;
  tgsPlaybackFps: number;
  tgsStep: number;
  tgsOpenTicket: TgsRenderTicket | null;
  tgsRenderTicket: TgsRenderTicket | null;
  tgsRendering: boolean;
  tgsCache: Map<number, image.PixelMap>;
  tgsTransientFrame: image.PixelMap | null;

  // WebM 帧序列状态
  webmClip: AlphaClip | null;

  // 播放时间轴与当前帧
  startedAt: number;
  pausedAt: number;
  lastRequestMs: number;
  lastIndex: number;
  currentFrame: image.PixelMap | undefined;
  frameW: number;
  frameH: number;
}

const tracks: Map<string, StatusTrack> = new Map();
let activeTrackKeys: Set<string> = new Set();

let gateAttached: boolean = false;
let unsubGate: (() => void) | null = null;
let unsubPark: (() => void) | null = null;
let gateSuspended: boolean = false;
let parked: boolean = false;
let unsubClock: (() => void) | null = null;
let clockFps: number = 0;
let lastClockMs: number = 0;

const deferredPixelMaps: image.PixelMap[] = [];
const deferredHandles: number[] = [];
let deferredCleanupTimer: number = -1;

function scheduleDeferredCleanup(): void {
  if (deferredCleanupTimer !== -1) {
    return;
  }
  if (deferredPixelMaps.length === 0 && deferredHandles.length === 0) {
    return;
  }
  const hiding: boolean = AppStorage.get<boolean>('chatDetailHiding') === true;
  const delayMs: number = hiding ? 64 : 16;
  deferredCleanupTimer = setTimeout((): void => {
    deferredCleanupTimer = -1;
    const isStillHiding: boolean = AppStorage.get<boolean>('chatDetailHiding') === true;
    const batchCount: number = Math.min(isStillHiding ? 6 : 16, deferredPixelMaps.length);
    for (let i: number = 0; i < batchCount; i++) {
      const bmp: image.PixelMap | undefined = deferredPixelMaps.pop();
      if (bmp !== undefined) {
        try {
          bmp.release();
        } catch (_) {}
      }
    }
    if (!isStillHiding && deferredHandles.length > 0) {
      const h: number | undefined = deferredHandles.pop();
      if (h !== undefined && h !== 0) {
        try {
          tgsClose(h);
        } catch (_) {}
      }
    }
    if (deferredPixelMaps.length > 0 || deferredHandles.length > 0) {
      scheduleDeferredCleanup();
    }
  }, delayMs);
}

function deferReleasePixelMap(frame: image.PixelMap | null | undefined): void {
  if (frame === null || frame === undefined) {
    return;
  }
  deferredPixelMaps.push(frame);
  scheduleDeferredCleanup();
}

function deferCloseTgsHandle(handle: number): void {
  if (handle === 0) {
    return;
  }
  deferredHandles.push(handle);
  scheduleDeferredCleanup();
}

function powerSuspendedNow(): boolean {
  return tgsPowerSuspended(chatEnv, 'emojiStatus') || !chatEnv.appIsForeground;
}

function canAnimateNow(): boolean {
  return canAnimateSenderStatus(
    tgsPowerSuspended(chatEnv, 'emojiStatus'),
    gateSuspended,
    parked,
    chatEnv.appIsForeground
  );
}

function ensureGlobalGates(): void {
  if (gateAttached) {
    return;
  }
  gateAttached = true;
  unsubGate = subscribeChatAnimationGate((suspended: boolean): void => {
    gateSuspended = suspended;
    onAnimationGateStateChanged();
  }, (): boolean => activeTrackKeys.size > 0);
  unsubPark = subscribeSenderAnimationPark((nextParked: boolean): void => {
    parked = nextParked;
    onAnimationGateStateChanged();
  });
}

function notifyTrackListeners(
  track: StatusTrack,
  frame: image.PixelMap | undefined,
  width: number,
  height: number
): void {
  track.currentFrame = frame;
  track.frameW = width;
  track.frameH = height;
  if (track.listeners.size === 0) {
    return;
  }
  const snapshot = Array.from(track.listeners.keys());
  for (let i: number = 0; i < snapshot.length; i++) {
    const cb = snapshot[i];
    if (track.listeners.has(cb)) {
      cb(frame, width, height);
    }
  }
}

function cancelInFlightTgs(track: StatusTrack): void {
  if (track.tgsOpenTicket !== null) {
    track.tgsOpenTicket.cancelled = true;
    track.tgsOpenTicket = null;
  }
  if (track.tgsRenderTicket !== null) {
    track.tgsRenderTicket.cancelled = true;
    track.tgsRenderTicket = null;
  }
  track.tgsRendering = false;
  track.opening = false;
}

function teardownTrackResources(track: StatusTrack): void {
  track.epoch++;
  if (track.idleTimer !== -1) {
    clearTimeout(track.idleTimer);
    track.idleTimer = -1;
  }
  cancelInFlightTgs(track);
  // 必须先通知所有观察者撤掉 DrawModifier 对旧 PixelMap 的引用，再释放位图！
  notifyTrackListeners(track, undefined, 0, 0);
  if (track.tgsHandle !== 0) {
    deferCloseTgsHandle(track.tgsHandle);
    track.tgsHandle = 0;
  }
  if (track.tgsCache.size > 0) {
    track.tgsCache.forEach((bmp: image.PixelMap): void => {
      deferReleasePixelMap(bmp);
    });
    track.tgsCache.clear();
  }
  if (track.tgsTransientFrame !== null) {
    deferReleasePixelMap(track.tgsTransientFrame);
    track.tgsTransientFrame = null;
  }
  if (track.webmClip !== null) {
    const clip: AlphaClip = track.webmClip;
    track.webmClip = null;
    releaseAlphaSticker(clip);
  }
  track.tgsTotalFrames = 0;
  track.startedAt = 0;
  track.pausedAt = 0;
  track.lastRequestMs = -1;
  track.lastIndex = -1;
}

function destroyTrack(track: StatusTrack): void {
  teardownTrackResources(track);
  track.activeSlot = false;
  activeTrackKeys.delete(track.key);
  if (tracks.get(track.key) === track) {
    tracks.delete(track.key);
  }
}

function stopClock(): void {
  if (unsubClock !== null) {
    unsubClock();
    unsubClock = null;
  }
  clockFps = 0;
}

function pickLiveUiContext(): UIContext | null {
  let found: UIContext | null = null;
  activeTrackKeys.forEach((key: string): void => {
    if (found !== null) {
      return;
    }
    const track = tracks.get(key);
    if (track !== undefined && track.listeners.size > 0) {
      const first = track.listeners.values().next();
      if (!first.done) {
        found = first.value;
      }
    }
  });
  return found;
}

function desiredClockFps(): number {
  let best: number = 0;
  activeTrackKeys.forEach((key: string): void => {
    const track = tracks.get(key);
    if (track === undefined || track.listeners.size === 0 || track.failed) {
      return;
    }
    if (track.format === 'tgs' && track.tgsHandle !== 0 && track.tgsTotalFrames > 1) {
      if (track.tgsPlaybackFps > best) {
        best = track.tgsPlaybackFps;
      }
    } else if (track.format === 'webm' && track.webmClip !== null && !track.webmClip.failed) {
      const fps: number = alphaClipFps(track.webmClip.timesMs.length, track.webmClip.durationMs);
      const capped: number = Math.min(30, fps);
      if (capped > best) {
        best = capped;
      }
    }
  });
  return best;
}

function syncClock(): void {
  if (!canAnimateNow()) {
    stopClock();
    return;
  }
  const fps: number = desiredClockFps();
  if (fps <= 0) {
    stopClock();
    return;
  }
  if (unsubClock !== null && clockFps === fps) {
    return;
  }
  const ui: UIContext | null = pickLiveUiContext();
  if (ui === null) {
    stopClock();
    return;
  }
  stopClock();
  clockFps = fps;
  unsubClock = stickerFrameClock.subscribe(ui, fps, (timestampMs: number, targetMs: number): void => {
    onClockTick(timestampMs, targetMs);
  });
}

function openTrackIfNeeded(track: StatusTrack): void {
  if (!track.activeSlot || track.opening || track.failed || track.listeners.size === 0) {
    return;
  }
  if (!canAnimateNow()) {
    return;
  }
  if (track.format === 'tgs') {
    if (track.tgsHandle !== 0) {
      syncClock();
      return;
    }
    track.opening = true;
    const ticket: TgsRenderTicket = new TgsRenderTicket();
    track.tgsOpenTicket = ticket;
    const openEpoch: number = track.epoch;
    queueTgsOpenTicketed(track.path, TGS_STATUS_RENDER_PX, TGS_STATUS_RENDER_PX, ticket)
      .then((outcome: TgsOpenOutcome): void => {
        if (track.tgsOpenTicket === ticket) {
          track.tgsOpenTicket = null;
        }
        track.opening = false;
        if (outcome.skipped) {
          return;
        }
        const info = outcome.info;
        if (info === null || info.handle === 0 || info.totalFrames <= 0) {
          if (info !== null && info.handle !== 0) {
            deferCloseTgsHandle(info.handle);
          }
          if (openEpoch === track.epoch && tracks.get(track.key) === track) {
            track.failed = true;
            rebalanceSlots();
          }
          return;
        }
        if (openEpoch !== track.epoch || tracks.get(track.key) !== track || !track.activeSlot) {
          deferCloseTgsHandle(info.handle);
          return;
        }
        track.tgsHandle = info.handle;
        track.tgsTotalFrames = info.totalFrames;
        track.tgsSourceFps = info.frameRate > 0 ? info.frameRate : 60;
        track.tgsPlaybackFps = tgsPlaybackFps(track.tgsSourceFps, false, false);
        track.tgsStep = tgsFrameStep(track.tgsSourceFps, track.tgsPlaybackFps);
        track.startedAt = 0;
        track.pausedAt = 0;
        track.lastRequestMs = -1;
        track.lastIndex = -1;
        if (track.tgsTotalFrames === 1) {
          requestTgsFrame(track, 0, 0);
        } else {
          syncClock();
        }
      }).catch((): void => {
        if (track.tgsOpenTicket === ticket) {
          track.tgsOpenTicket = null;
        }
        track.opening = false;
        if (openEpoch === track.epoch && tracks.get(track.key) === track) {
          track.failed = true;
          rebalanceSlots();
        }
      });
    return;
  }
  if (track.format === 'webm') {
    if (track.webmClip !== null) {
      syncClock();
      return;
    }
    if (track.busyUntil > Date.now()) {
      return;
    }
    track.opening = true;
    const openEpoch: number = track.epoch;
    acquireAlphaSticker(track.path, TGS_STATUS_RENDER_PX, false, track.uid)
      .then((result: AlphaAcquireResult): void => {
        track.opening = false;
        if (openEpoch !== track.epoch || tracks.get(track.key) !== track || !track.activeSlot) {
          releaseAlphaSticker(result.clip);
          return;
        }
        if (result.clip === null) {
          if (result.status === 'busy') {
            track.busyUntil = Date.now() + STATUS_WEBM_BUSY_RETRY_MS;
          } else {
            track.failed = true;
          }
          rebalanceSlots();
          return;
        }
        track.webmClip = result.clip;
        track.startedAt = 0;
        track.pausedAt = 0;
        track.lastRequestMs = -1;
        track.lastIndex = -1;
        if (result.clip.frames.length > 0) {
          track.lastIndex = 0;
          notifyTrackListeners(track, result.clip.frames[0], result.clip.width, result.clip.height);
        }
        syncClock();
      }).catch((): void => {
        track.opening = false;
        if (openEpoch === track.epoch && tracks.get(track.key) === track) {
          track.failed = true;
          rebalanceSlots();
        }
      });
  }
}

function requestTgsFrame(track: StatusTrack, frameIndex: number, targetMs: number): void {
  if (track.tgsRendering || track.tgsHandle === 0 || !track.activeSlot) {
    return;
  }
  const cached: image.PixelMap | undefined = track.tgsCache.get(frameIndex);
  if (cached !== undefined) {
    track.lastRequestMs = targetMs;
    track.lastIndex = frameIndex;
    notifyTrackListeners(track, cached, TGS_STATUS_RENDER_PX, TGS_STATUS_RENDER_PX);
    return;
  }
  track.tgsRendering = true;
  track.lastRequestMs = targetMs;
  const ticket: TgsRenderTicket = new TgsRenderTicket();
  track.tgsRenderTicket = ticket;
  const renderEpoch: number = track.epoch;
  queueTgsRenderTicketed(track.tgsHandle, frameIndex, ticket)
    .then((result: TgsRenderResult): void => {
      if (track.tgsRenderTicket === ticket) {
        track.tgsRenderTicket = null;
      }
      track.tgsRendering = false;
      if (result.skipped || result.frame === null) {
        return;
      }
      if (renderEpoch !== track.epoch || tracks.get(track.key) !== track ||
        !track.activeSlot || powerSuspendedNow()) {
        deferReleasePixelMap(result.frame);
        return;
      }
      const nextFrame: image.PixelMap = result.frame;
      let retiredTransient: image.PixelMap | null = null;
      if (track.tgsCache.size < TGS_STATUS_FRAME_CACHE_MAX) {
        const existing: image.PixelMap | undefined = track.tgsCache.get(frameIndex);
        if (existing !== undefined && existing !== nextFrame) {
          deferReleasePixelMap(existing);
        }
        track.tgsCache.set(frameIndex, nextFrame);
      } else {
        retiredTransient = track.tgsTransientFrame;
        track.tgsTransientFrame = nextFrame;
      }
      track.lastIndex = frameIndex;
      notifyTrackListeners(track, nextFrame, TGS_STATUS_RENDER_PX, TGS_STATUS_RENDER_PX);
      if (retiredTransient !== null && retiredTransient !== nextFrame) {
        deferReleasePixelMap(retiredTransient);
      }
    }).catch((): void => {
      if (track.tgsRenderTicket === ticket) {
        track.tgsRenderTicket = null;
      }
      track.tgsRendering = false;
    });
}

function onClockTick(_timestampMs: number, targetMs: number): void {
  lastClockMs = targetMs;
  if (!canAnimateNow()) {
    stopClock();
    return;
  }
  let anyFailed: boolean = false;
  activeTrackKeys.forEach((key: string): void => {
    const track = tracks.get(key);
    if (track === undefined || track.listeners.size === 0 || track.failed) {
      return;
    }
    if (track.format === 'tgs') {
      if (track.tgsHandle === 0 || track.tgsTotalFrames <= 1) {
        return;
      }
      if (!tgsFrameDue(track.lastRequestMs, targetMs, track.tgsPlaybackFps)) {
        return;
      }
      if (track.startedAt === 0) {
        track.startedAt = targetMs;
      } else if (track.pausedAt > 0) {
        track.startedAt += Math.max(0, targetMs - track.pausedAt);
        track.pausedAt = 0;
      }
      const elapsed: number = Math.max(0, targetMs - track.startedAt);
      const idx: number = tgsFrameIndexAt(
        elapsed, track.tgsSourceFps, track.tgsTotalFrames, true, track.tgsStep);
      if (idx === track.lastIndex && track.currentFrame !== undefined) {
        track.lastRequestMs = targetMs;
        return;
      }
      requestTgsFrame(track, idx, targetMs);
      return;
    }
    if (track.format === 'webm') {
      const clip: AlphaClip | null = track.webmClip;
      if (clip === null) {
        return;
      }
      if (clip.failed) {
        notifyTrackListeners(track, undefined, 0, 0);
        track.webmClip = null;
        releaseAlphaSticker(clip);
        track.failed = true;
        anyFailed = true;
        return;
      }
      if (clip.frames.length === 0) {
        return;
      }
      if (track.startedAt === 0) {
        track.startedAt = targetMs;
      } else if (track.pausedAt > 0) {
        track.startedAt += Math.max(0, targetMs - track.pausedAt);
        track.pausedAt = 0;
      }
      const duration: number = clip.durationMs > 0 ? clip.durationMs : Math.max(1, clip.frames.length * 33);
      const elapsed: number = Math.max(0, targetMs - track.startedAt) % duration;
      const idx: number = alphaPlayableIndex(clip.timesMs, elapsed, clip.frames.length);
      if (idx >= 0 && (idx !== track.lastIndex || track.currentFrame !== clip.frames[idx])) {
        track.lastIndex = idx;
        notifyTrackListeners(track, clip.frames[idx], clip.width, clip.height);
      }
    }
  });
  if (anyFailed) {
    rebalanceSlots();
  }
}

function rebalanceSlots(): void {
  const ordered: string[] = [];
  const now: number = Date.now();
  tracks.forEach((track: StatusTrack, key: string): void => {
    if (track.listeners.size > 0 && !track.failed && track.busyUntil <= now) {
      ordered.push(key);
    }
  });
  const nextActive: Set<string> = powerSuspendedNow()
    ? new Set<string>()
    : selectActiveStatusTrackKeys(ordered, activeTrackKeys, MAX_ANIMATED_STATUS_TRACKS);

  activeTrackKeys.forEach((key: string): void => {
    if (!nextActive.has(key)) {
      const track = tracks.get(key);
      if (track !== undefined) {
        track.activeSlot = false;
        teardownTrackResources(track);
      }
    }
  });
  activeTrackKeys = nextActive;
  activeTrackKeys.forEach((key: string): void => {
    const track = tracks.get(key);
    if (track !== undefined) {
      track.activeSlot = true;
      openTrackIfNeeded(track);
    }
  });
  syncClock();
}

function onAnimationGateStateChanged(): void {
  if (powerSuspendedNow()) {
    stopClock();
    tracks.forEach((track: StatusTrack): void => {
      track.activeSlot = false;
      teardownTrackResources(track);
    });
    activeTrackKeys.clear();
    return;
  }
  if (!canAnimateNow()) {
    stopClock();
    activeTrackKeys.forEach((key: string): void => {
      const track = tracks.get(key);
      if (track !== undefined) {
        if (track.tgsRenderTicket !== null) {
          track.tgsRenderTicket.cancelled = true;
          track.tgsRenderTicket = null;
          track.tgsRendering = false;
        }
        if (track.startedAt > 0 && track.pausedAt === 0 && lastClockMs > 0) {
          track.pausedAt = lastClockMs;
        }
      }
    });
    return;
  }
  rebalanceSlots();
}

export function refreshSenderStatusAnimationPower(): void {
  onAnimationGateStateChanged();
}

export function subscribeSenderStatusAnimation(
  ui: UIContext,
  customEmojiId: string,
  format: string,
  path: string,
  uid: string,
  listener: EmojiStatusFrameListener
): () => void {
  const key: string = senderStatusAnimationKey(customEmojiId, format, path, uid);
  if (key === '') {
    return (): void => {};
  }
  ensureGlobalGates();
  let track: StatusTrack | undefined = tracks.get(key);
  if (track === undefined) {
    track = {
      key,
      customEmojiId,
      format,
      path,
      uid,
      listeners: new Map<EmojiStatusFrameListener, UIContext>(),
      activeSlot: false,
      opening: false,
      failed: false,
      busyUntil: 0,
      idleTimer: -1,
      epoch: 0,
      tgsHandle: 0,
      tgsTotalFrames: 0,
      tgsSourceFps: 60,
      tgsPlaybackFps: 30,
      tgsStep: 2,
      tgsOpenTicket: null,
      tgsRenderTicket: null,
      tgsRendering: false,
      tgsCache: new Map<number, image.PixelMap>(),
      tgsTransientFrame: null,
      webmClip: null,
      startedAt: 0,
      pausedAt: 0,
      lastRequestMs: -1,
      lastIndex: -1,
      currentFrame: undefined,
      frameW: 0,
      frameH: 0
    };
    tracks.set(key, track);
  } else if (track.idleTimer !== -1) {
    clearTimeout(track.idleTimer);
    track.idleTimer = -1;
  }

  track.listeners.set(listener, ui);
  if (track.currentFrame !== undefined && !powerSuspendedNow()) {
    listener(track.currentFrame, track.frameW, track.frameH);
  }
  rebalanceSlots();

  let active: boolean = true;
  const boundTrack: StatusTrack = track;
  return (): void => {
    if (!active) {
      return;
    }
    active = false;
    boundTrack.listeners.delete(listener);
    if (boundTrack.listeners.size === 0) {
      if (boundTrack.idleTimer !== -1) {
        clearTimeout(boundTrack.idleTimer);
      }
      // 活跃名额立即释放给屏幕内其它等待表情；资源保留短暂宽限期以便回滑瞬间复用。
      if (boundTrack.activeSlot) {
        boundTrack.activeSlot = false;
        activeTrackKeys.delete(boundTrack.key);
      }
      boundTrack.idleTimer = setTimeout((): void => {
        boundTrack.idleTimer = -1;
        if (boundTrack.listeners.size === 0 && tracks.get(boundTrack.key) === boundTrack) {
          destroyTrack(boundTrack);
        }
      }, STATUS_TRACK_IDLE_RELEASE_MS);
      rebalanceSlots();
    }
  };
}

export function resetSenderStatusAnimator(): void {
  stopClock();
  const all = Array.from(tracks.values());
  for (let i: number = 0; i < all.length; i++) {
    destroyTrack(all[i]);
  }
  tracks.clear();
  activeTrackKeys.clear();
  if (unsubGate !== null) {
    unsubGate();
    unsubGate = null;
  }
  if (unsubPark !== null) {
    unsubPark();
    unsubPark = null;
  }
  gateAttached = false;
  gateSuspended = false;
  parked = false;
}
