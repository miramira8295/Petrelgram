import { image } from '@kit.ImageKit';
import { media } from '@kit.MediaKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { videoFrameToPixelMap } from 'libentry.so';
import {
  SharedAvatarDriver,
  SharedAvatarDriverCallbacks,
  SharedAvatarDriverSession,
  SharedAvatarSubscriber,
  SharedAvatarSubscription,
  SharedAvatarVideoController
} from '../util/sharedAvatarVideo';
import { logI, logW } from '../util/log';

const RECEIVER_DEFAULT_SIZE: number = 160;
const RECEIVER_CAPACITY: number = 8;
const FRAME_MIN_INTERVAL_MS: number = 24;
const FIRST_FRAME_TIMEOUT_MS: number = 2500;
const MAX_CONSECUTIVE_ERRORS: number = 3;

function disposePixelMap(pm: image.PixelMap): void {
  pm.release().catch((): void => {});
}

class HarmonyAvatarDriverSession implements SharedAvatarDriverSession {
  private readonly path: string;
  private readonly maxSide: number;
  private readonly callbacks: SharedAvatarDriverCallbacks<image.PixelMap>;
  private player: media.AVPlayer | null = null;
  private receiver: image.ImageReceiver | null = null;
  private fd: number = -1;
  private disposed: boolean = false;
  private failed: boolean = false;
  private paused: boolean;
  private draining: boolean = false;
  private pendingArrivals: number = 0;
  private bootBusy: boolean = false;
  private playerSettled: boolean = true;
  private pendingOp: string = '';
  private receiverReleased: boolean = false;
  private arrivalListener: (() => void) | null = null;
  private lastConvertMs: number = 0;
  private firstFrameLogged: boolean = false;
  private receivedAnyFrame: boolean = false;
  private consecutiveErrors: number = 0;
  private watchdogTimer: number = -1;

  constructor(
    path: string,
    maxSide: number,
    paused: boolean,
    callbacks: SharedAvatarDriverCallbacks<image.PixelMap>
  ) {
    this.path = path;
    this.maxSide = maxSide;
    this.paused = paused;
    this.callbacks = callbacks;
    this.boot();
  }

  private clearWatchdog(): void {
    if (this.watchdogTimer !== -1) {
      clearTimeout(this.watchdogTimer);
      this.watchdogTimer = -1;
    }
  }

  private armWatchdog(): void {
    if (this.disposed || this.failed || this.receivedAnyFrame || this.paused) {
      this.clearWatchdog();
      return;
    }
    if (this.watchdogTimer !== -1) {
      return;
    }
    this.watchdogTimer = setTimeout((): void => {
      this.watchdogTimer = -1;
      if (this.disposed || this.failed || this.receivedAnyFrame || this.paused) {
        return;
      }
      logW(`[SharedAvatarVideo] first-frame watchdog timeout: ${this.path}`);
      this.fail();
    }, FIRST_FRAME_TIMEOUT_MS);
  }

  private fail(): void {
    if (this.disposed || this.failed) {
      return;
    }
    this.failed = true;
    this.clearWatchdog();
    this.callbacks.onFailed();
  }

  private releaseReceiverIfIdle(): void {
    if (this.receiverReleased || this.draining || this.bootBusy || !this.playerSettled) {
      return;
    }
    const r: image.ImageReceiver | null = this.receiver;
    this.receiver = null;
    this.receiverReleased = true;
    if (r !== null) {
      if (this.arrivalListener !== null) {
        try { r.off('imageArrival', this.arrivalListener); } catch (_) {}
        this.arrivalListener = null;
      }
      r.release().catch((): void => {});
    }
  }

  private async boot(): Promise<void> {
    let receiver: image.ImageReceiver | null = null;
    try {
      receiver = image.createImageReceiver(
        { width: RECEIVER_DEFAULT_SIZE, height: RECEIVER_DEFAULT_SIZE },
        image.ImageFormat.JPEG,
        RECEIVER_CAPACITY
      );
    } catch (e) {
      logW(`[SharedAvatarVideo] createImageReceiver failed: ${e}`);
      this.fail();
      return;
    }
    if (this.disposed || this.failed) {
      receiver.release().catch((): void => {});
      return;
    }
    this.receiver = receiver;
    this.arrivalListener = (): void => {
      this.onImageArrival();
    };
    try {
      receiver.on('imageArrival', this.arrivalListener);
    } catch (e) {
      logW(`[SharedAvatarVideo] receiver.on failed: ${e}`);
      this.fail();
      return;
    }

    let surfaceId: string = '';
    this.bootBusy = true;
    try {
      surfaceId = await receiver.getReceivingSurfaceId();
    } catch (e) {
      logW(`[SharedAvatarVideo] getReceivingSurfaceId failed: ${e}`);
      this.fail();
      return;
    } finally {
      this.bootBusy = false;
    }
    if (this.disposed || this.failed) {
      this.releaseReceiverIfIdle();
      return;
    }
    if (surfaceId === '') {
      logW('[SharedAvatarVideo] empty receiving surfaceId');
      this.fail();
      return;
    }

    let player: media.AVPlayer | null = null;
    try {
      player = await media.createAVPlayer();
    } catch (e) {
      logW(`[SharedAvatarVideo] createAVPlayer failed: ${e}`);
      this.fail();
      return;
    }
    if (this.disposed || this.failed) {
      player.release().catch((): void => {});
      return;
    }
    const p: media.AVPlayer = player;
    this.player = p;
    this.playerSettled = false;
    p.on('stateChange', (state: string): void => {
      if (this.disposed || this.failed || this.player !== p) {
        return;
      }
      this.pendingOp = '';
      if (state === 'initialized') {
        p.surfaceId = surfaceId;
        p.prepare().catch((err: Object): void => {
          logW(`[SharedAvatarVideo] prepare failed: ${JSON.stringify(err)}`);
          this.fail();
        });
      } else if (state === 'prepared') {
        p.loop = true;
        p.setVolume(0);
        this.syncPlayerState(p);
      } else if (state === 'playing' || state === 'paused' || state === 'completed') {
        this.syncPlayerState(p);
      } else if (state === 'error') {
        this.fail();
      }
    });
    p.on('error', (err: Object): void => {
      if (this.disposed || this.failed || this.player !== p) {
        return;
      }
      logW(`[SharedAvatarVideo] player error: ${JSON.stringify(err)}`);
      this.fail();
    });

    try {
      const f = fs.openSync(this.path, fs.OpenMode.READ_ONLY);
      this.fd = f.fd;
      p.url = `fd://${f.fd}`;
    } catch (e) {
      logW(`[SharedAvatarVideo] open(${this.path}) failed: ${e}`);
      this.fail();
    }
  }

  private syncPlayerState(p: media.AVPlayer): void {
    if (this.disposed || this.failed || this.player !== p) {
      return;
    }
    const st: string = p.state;
    if (this.paused) {
      this.clearWatchdog();
      if (st === 'playing' && this.pendingOp !== 'pause') {
        this.pendingOp = 'pause';
        p.pause().catch((): void => {
          if (this.pendingOp === 'pause') {
            this.pendingOp = '';
          }
        });
      }
      return;
    }
    this.armWatchdog();
    if ((st === 'prepared' || st === 'paused' || st === 'completed') && this.pendingOp !== 'play') {
      this.pendingOp = 'play';
      p.play().catch((err: Object): void => {
        if (this.pendingOp === 'play') {
          this.pendingOp = '';
        }
        logW(`[SharedAvatarVideo] play failed (state=${st}): ${JSON.stringify(err)}`);
        this.fail();
      });
    }
  }

  private onImageArrival(): void {
    if (this.disposed || this.failed) {
      return;
    }
    this.pendingArrivals++;
    if (!this.draining) {
      this.drain();
    }
  }

  private async drain(): Promise<void> {
    this.draining = true;
    try {
      while (this.pendingArrivals > 0 && !this.disposed && !this.failed) {
        this.pendingArrivals--;
        const receiver = this.receiver;
        if (receiver === null) {
          break;
        }
        let img: image.Image | null = null;
        try {
          img = await receiver.readNextImage();
        } catch (_) {
          this.pendingArrivals = 0;
          break;
        }
        try {
          if (this.disposed || this.failed) {
            break;
          }
          const nowMs: number = Date.now();
          const hasNewerQueued: boolean = this.pendingArrivals > 0;
          const pausedAfterFirst: boolean = this.paused && this.receivedAnyFrame;
          const tooSoon: boolean = this.lastConvertMs > 0 && nowMs - this.lastConvertMs < FRAME_MIN_INTERVAL_MS;
          if (hasNewerQueued || pausedAfterFirst || tooSoon) {
            continue;
          }
          const comp: image.Component = await img.getComponent(image.ComponentType.JPEG);
          if (this.disposed || this.failed) {
            break;
          }
          const srcW: number = img.size.width;
          const srcH: number = img.size.height;
          const fmt: number = img.format;
          const rowStride: number = comp.rowStride;
          const pixelStride: number = comp.pixelStride;
          const byteLen: number = comp.byteBuffer.byteLength;
          const pm: image.PixelMap | null = videoFrameToPixelMap(
            comp.byteBuffer,
            srcW,
            srcH,
            rowStride,
            pixelStride,
            fmt,
            this.maxSide
          );
          if (pm === null) {
            this.consecutiveErrors++;
            if (!this.firstFrameLogged) {
              this.firstFrameLogged = true;
              logW(`[SharedAvatarVideo] convert failed w=${srcW} h=${srcH} fmt=${fmt} rowStride=${rowStride} pixelStride=${pixelStride} bytes=${byteLen}`);
            }
            if (this.consecutiveErrors >= MAX_CONSECUTIVE_ERRORS) {
              logW(`[SharedAvatarVideo] aborting after ${this.consecutiveErrors} convert errors: ${this.path}`);
              this.fail();
              break;
            }
            continue;
          }
          this.consecutiveErrors = 0;
          this.lastConvertMs = nowMs;
          this.receivedAnyFrame = true;
          this.clearWatchdog();
          const info: image.ImageInfo = pm.getImageInfoSync();
          const dstW: number = info.size.width;
          const dstH: number = info.size.height;
          if (!this.firstFrameLogged) {
            this.firstFrameLogged = true;
            logI(`[SharedAvatarVideo] first frame w=${srcW} h=${srcH} fmt=${fmt} rowStride=${rowStride} pixelStride=${pixelStride} bytes=${byteLen} dstW=${dstW} dstH=${dstH}`);
          }
          if (this.disposed || this.failed) {
            disposePixelMap(pm);
            break;
          }
          this.callbacks.onFrame(pm, dstW, dstH);
        } catch (err) {
          this.consecutiveErrors++;
          logW(`[SharedAvatarVideo] frame error (${this.consecutiveErrors}): ${err}`);
          if (this.consecutiveErrors >= MAX_CONSECUTIVE_ERRORS) {
            this.fail();
            break;
          }
        } finally {
          if (img !== null) {
            try { await img.release(); } catch (_) {}
          }
        }
      }
    } finally {
      this.draining = false;
      if (this.disposed || this.failed) {
        this.releaseReceiverIfIdle();
      }
    }
  }

  setPaused(paused: boolean): void {
    this.paused = paused;
    if (this.disposed || this.failed) {
      return;
    }
    if (this.player !== null) {
      this.syncPlayerState(this.player);
    } else if (paused) {
      this.clearWatchdog();
    }
  }

  dispose(): void {
    if (this.disposed) {
      return;
    }
    this.disposed = true;
    this.pendingArrivals = 0;
    this.clearWatchdog();
    if (this.receiver !== null && this.arrivalListener !== null) {
      try { this.receiver.off('imageArrival', this.arrivalListener); } catch (_) {}
      this.arrivalListener = null;
    }
    const p = this.player;
    this.player = null;
    const fd = this.fd;
    this.fd = -1;
    if (p !== null) {
      this.playerSettled = false;
      p.release().catch((): void => {}).finally((): void => {
        if (fd >= 0) {
          fs.close(fd).catch((): void => {});
        }
        this.playerSettled = true;
        this.releaseReceiverIfIdle();
      });
    } else {
      if (fd >= 0) {
        fs.close(fd).catch((): void => {});
      }
      this.playerSettled = true;
      this.releaseReceiverIfIdle();
    }
  }
}

const harmonyDriver: SharedAvatarDriver<image.PixelMap> = {
  start: (
    path: string,
    maxSide: number,
    paused: boolean,
    callbacks: SharedAvatarDriverCallbacks<image.PixelMap>
  ): SharedAvatarDriverSession | null => {
    return new HarmonyAvatarDriverSession(path, maxSide, paused, callbacks);
  }
};

const sharedAvatarController: SharedAvatarVideoController<image.PixelMap> =
  new SharedAvatarVideoController<image.PixelMap>({
    driver: harmonyDriver,
    disposeFrame: disposePixelMap
  });

export function subscribeSharedAvatarVideo(
  videoPath: string,
  maxSide: number,
  subscriber: SharedAvatarSubscriber<image.PixelMap>
): SharedAvatarSubscription | null {
  return sharedAvatarController.subscribe(videoPath, maxSide, subscriber);
}
