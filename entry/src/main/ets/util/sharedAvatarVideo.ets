// 与平台解耦的「单解码器 → 多气泡共享帧广播」控制器。
// 同一个 videoPath 在屏上无论出现多少个同发送者气泡，始终只启动 1 个驱动会话，
// 所有订阅者拿到同一个不可变帧引用并同步推进。

export const SHARED_AVATAR_RETIRE_KEEP_COUNT: number = 2;
export const SHARED_AVATAR_UNSUPPORTED_TTL_MS: number = 10 * 60 * 1000;
export const SHARED_AVATAR_UNSUPPORTED_MAX_ENTRIES: number = 64;

export interface SharedAvatarDriverCallbacks<F> {
  onFrame: (frame: F, width: number, height: number) => void;
  onFailed: () => void;
}

export interface SharedAvatarDriverSession {
  setPaused: (paused: boolean) => void;
  dispose: () => void;
}

export interface SharedAvatarDriver<F> {
  start: (
    path: string,
    maxSide: number,
    paused: boolean,
    callbacks: SharedAvatarDriverCallbacks<F>
  ) => SharedAvatarDriverSession | null;
}

export interface SharedAvatarSubscriber<F> {
  paused: boolean;
  onFrame: (frame: F | undefined, width: number, height: number) => void;
  onWorking: () => void;
  onFailed: () => void;
}

export interface SharedAvatarSubscription {
  setPaused: (paused: boolean) => void;
  unsubscribe: () => void;
}

export interface SharedAvatarControllerOptions<F> {
  driver: SharedAvatarDriver<F>;
  disposeFrame: (frame: F) => void;
  scheduleCleanup?: (task: () => void) => void;
  now?: () => number;
  retireKeepCount?: number;
  unsupportedTtlMs?: number;
}

interface SubscriberEntry<F> {
  subscriber: SharedAvatarSubscriber<F>;
  paused: boolean;
  reportedWorking: boolean;
  active: boolean;
}

interface SharedSession<F> {
  path: string;
  driver: SharedAvatarDriverSession | null;
  subscribers: Set<SubscriberEntry<F>>;
  paused: boolean;
  closed: boolean;
  currentFrame: F | undefined;
  width: number;
  height: number;
  retireQueue: F[];
}

export class SharedAvatarVideoController<F> {
  private readonly driver: SharedAvatarDriver<F>;
  private readonly disposeFrame: (frame: F) => void;
  private readonly scheduleCleanup: (task: () => void) => void;
  private readonly now: () => number;
  private readonly retireKeepCount: number;
  private readonly unsupportedTtlMs: number;
  private readonly sessions: Map<string, SharedSession<F>> = new Map();
  private readonly unsupportedUntil: Map<string, number> = new Map();

  constructor(options: SharedAvatarControllerOptions<F>) {
    this.driver = options.driver;
    this.disposeFrame = options.disposeFrame;
    this.scheduleCleanup = options.scheduleCleanup ?? ((task: () => void): void => {
      setTimeout(task, 60);
    });
    this.now = options.now ?? ((): number => Date.now());
    this.retireKeepCount = options.retireKeepCount ?? SHARED_AVATAR_RETIRE_KEEP_COUNT;
    this.unsupportedTtlMs = options.unsupportedTtlMs ?? SHARED_AVATAR_UNSUPPORTED_TTL_MS;
  }

  private isUnsupported(path: string): boolean {
    const until: number | undefined = this.unsupportedUntil.get(path);
    if (until === undefined) {
      return false;
    }
    if (until > this.now()) {
      return true;
    }
    this.unsupportedUntil.delete(path);
    return false;
  }

  private markUnsupported(path: string): void {
    if (this.unsupportedUntil.size >= SHARED_AVATAR_UNSUPPORTED_MAX_ENTRIES &&
      !this.unsupportedUntil.has(path)) {
      const oldest = this.unsupportedUntil.keys().next();
      if (!oldest.done) {
        this.unsupportedUntil.delete(oldest.value);
      }
    }
    this.unsupportedUntil.set(path, this.now() + this.unsupportedTtlMs);
  }

  private computeAllPaused(session: SharedSession<F>): boolean {
    if (session.subscribers.size === 0) {
      return true;
    }
    let allPaused: boolean = true;
    session.subscribers.forEach((entry: SubscriberEntry<F>): void => {
      if (!entry.paused) {
        allPaused = false;
      }
    });
    return allPaused;
  }

  private syncPaused(session: SharedSession<F>): void {
    if (session.closed || session.driver === null) {
      return;
    }
    const nextPaused: boolean = this.computeAllPaused(session);
    if (nextPaused !== session.paused) {
      session.paused = nextPaused;
      session.driver.setPaused(nextPaused);
    }
  }

  private flushFramesDeferred(session: SharedSession<F>): void {
    const toDispose: F[] = [];
    if (session.currentFrame !== undefined) {
      toDispose.push(session.currentFrame);
      session.currentFrame = undefined;
    }
    while (session.retireQueue.length > 0) {
      const old: F | undefined = session.retireQueue.shift();
      if (old !== undefined) {
        toDispose.push(old);
      }
    }
    if (toDispose.length === 0) {
      return;
    }
    this.scheduleCleanup((): void => {
      for (let i = 0; i < toDispose.length; i++) {
        this.disposeFrame(toDispose[i]);
      }
    });
  }

  private handleFrame(session: SharedSession<F>, frame: F, width: number, height: number): void {
    if (session.closed || this.sessions.get(session.path) !== session) {
      this.disposeFrame(frame);
      return;
    }
    if (session.currentFrame !== undefined) {
      session.retireQueue.push(session.currentFrame);
    }
    session.currentFrame = frame;
    session.width = width;
    session.height = height;

    const snapshot: SubscriberEntry<F>[] = Array.from(session.subscribers);
    for (let i = 0; i < snapshot.length; i++) {
      const entry = snapshot[i];
      if (!entry.active) {
        continue;
      }
      entry.subscriber.onFrame(frame, width, height);
      if (entry.active && !entry.reportedWorking) {
        entry.reportedWorking = true;
        entry.subscriber.onWorking();
      }
    }

    while (session.retireQueue.length > this.retireKeepCount) {
      const expired: F | undefined = session.retireQueue.shift();
      if (expired !== undefined) {
        this.disposeFrame(expired);
      }
    }
  }

  private handleFailed(session: SharedSession<F>): void {
    if (session.closed || this.sessions.get(session.path) !== session) {
      return;
    }
    session.closed = true;
    this.markUnsupported(session.path);
    this.sessions.delete(session.path);
    const driver = session.driver;
    session.driver = null;
    if (driver !== null) {
      driver.dispose();
    }
    const snapshot: SubscriberEntry<F>[] = Array.from(session.subscribers);
    session.subscribers.clear();
    for (let i = 0; i < snapshot.length; i++) {
      snapshot[i].active = false;
    }
    this.flushFramesDeferred(session);
    for (let i = 0; i < snapshot.length; i++) {
      snapshot[i].subscriber.onFailed();
    }
  }

  subscribe(
    path: string,
    maxSide: number,
    subscriber: SharedAvatarSubscriber<F>
  ): SharedAvatarSubscription | null {
    if (path === '' || this.isUnsupported(path)) {
      return null;
    }

    let session: SharedSession<F> | undefined = this.sessions.get(path);
    if (session === undefined) {
      const created: SharedSession<F> = {
        path: path,
        driver: null,
        subscribers: new Set(),
        paused: subscriber.paused,
        closed: false,
        currentFrame: undefined,
        width: 0,
        height: 0,
        retireQueue: []
      };
      this.sessions.set(path, created);
      const started: SharedAvatarDriverSession | null = this.driver.start(
        path,
        maxSide,
        subscriber.paused,
        {
          onFrame: (frame: F, width: number, height: number): void => {
            this.handleFrame(created, frame, width, height);
          },
          onFailed: (): void => {
            this.handleFailed(created);
          }
        }
      );
      if (started === null) {
        created.closed = true;
        this.sessions.delete(path);
        this.markUnsupported(path);
        return null;
      }
      if (created.closed || this.sessions.get(path) !== created) {
        // 驱动在 start() 里同步回调了 onFailed()。
        started.dispose();
        return null;
      }
      created.driver = started;
      session = created;
    }

    const activeSession: SharedSession<F> = session;
    const entry: SubscriberEntry<F> = {
      subscriber: subscriber,
      paused: subscriber.paused,
      reportedWorking: false,
      active: true
    };
    activeSession.subscribers.add(entry);
    this.syncPaused(activeSession);

    if (activeSession.currentFrame !== undefined && entry.active) {
      entry.subscriber.onFrame(activeSession.currentFrame, activeSession.width, activeSession.height);
      if (entry.active && !entry.reportedWorking) {
        entry.reportedWorking = true;
        entry.subscriber.onWorking();
      }
    }

    return {
      setPaused: (paused: boolean): void => {
        if (!entry.active || activeSession.closed || entry.paused === paused) {
          return;
        }
        entry.paused = paused;
        this.syncPaused(activeSession);
      },
      unsubscribe: (): void => {
        if (!entry.active) {
          return;
        }
        entry.active = false;
        activeSession.subscribers.delete(entry);
        if (activeSession.closed || this.sessions.get(activeSession.path) !== activeSession) {
          return;
        }
        if (activeSession.subscribers.size === 0) {
          activeSession.closed = true;
          this.sessions.delete(activeSession.path);
          const driver = activeSession.driver;
          activeSession.driver = null;
          if (driver !== null) {
            driver.dispose();
          }
          this.flushFramesDeferred(activeSession);
          return;
        }
        this.syncPaused(activeSession);
      }
    };
  }

  activeSessionCount(): number {
    return this.sessions.size;
  }
}
