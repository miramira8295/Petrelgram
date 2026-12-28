import { BusinessError } from '@kit.BasicServicesKit';
import { motion } from '@kit.MultimodalAwarenessKit';
import { holdingHandEnabled, holdingHandPreference } from '../../util/holdingHandSetting';

const SIDE_STABLE_MS: number = 180;
const IDLE_UNSUBSCRIBE_MS: number = 5000;
const RETRY_COOLDOWN_MS: number = 10000;
type HandListener = (status: motion.HoldingHandStatus) => void;

// 进程级单例订阅：系统 libmotion_napi.z.so 在频繁 on/off 与事件派发交叉时存在
// 红黑树迭代器失效/UAF 崩溃，因此全进程只保留一个固定回调，并在空闲延迟后统一退订。
class HoldingHandHub {
  private readonly subscribers: Set<ChatHoldingHand> = new Set<ChatHoldingHand>();
  private subscribed: boolean = false;
  private unsupported: boolean = false;
  private retryBlockedUntil: number = 0;
  private inCallback: boolean = false;
  private registering: boolean = false;
  private syncInitial: motion.HoldingHandStatus | undefined = undefined;
  private lastStatus: motion.HoldingHandStatus | undefined = undefined;
  private idleTimer: number = -1;
  private readonly sharedListener: HandListener = (status: motion.HoldingHandStatus): void => {
    this.dispatch(status);
  };

  constructor() {
    holdingHandPreference.subscribe((enabled: boolean): void => {
      this.onPreferenceChanged(enabled);
    });
  }

  attach(target: ChatHoldingHand): boolean {
    this.subscribers.add(target);
    this.cancelIdleTimer();
    if (!holdingHandEnabled()) {
      return false;
    }
    if (this.subscribed) {
      if (this.lastStatus !== undefined) {
        this.deliverTo([target], this.lastStatus);
      }
      return true;
    }
    return this.subscribeSensor([target]);
  }

  private onPreferenceChanged(enabled: boolean): void {
    if (!enabled) {
      this.cancelIdleTimer();
      this.unsubscribeNow();
      const targets: ChatHoldingHand[] = Array.from(this.subscribers);
      for (const t of targets) {
        if (this.subscribers.has(t)) {
          t.resetToDefaultSide();
        }
      }
      return;
    }
    if (this.subscribers.size > 0 && !this.subscribed) {
      this.subscribeSensor(Array.from(this.subscribers));
    }
  }

  private subscribeSensor(initialTargets: ChatHoldingHand[]): boolean {
    if (this.unsupported || Date.now() < this.retryBlockedUntil) {
      return false;
    }
    this.registering = true;
    this.syncInitial = undefined;
    try {
      if (!canIUse('SystemCapability.MultimodalAwareness.Motion')) {
        this.unsupported = true;
      } else {
        motion.on('holdingHandChanged', this.sharedListener);
        this.subscribed = true;
      }
    } catch (error) {
      this.syncInitial = undefined;
      const code: number = (error as BusinessError)?.code ?? 0;
      if (code === 801 || code === 201) {
        this.unsupported = true;
      } else {
        this.retryBlockedUntil = Date.now() + RETRY_COOLDOWN_MS;
      }
    } finally {
      this.registering = false;
    }
    if (!this.subscribed) {
      return false;
    }
    const initial: motion.HoldingHandStatus | undefined = this.syncInitial;
    this.syncInitial = undefined;
    if (initial !== undefined) {
      this.lastStatus = initial;
      const liveTargets: ChatHoldingHand[] = initialTargets.filter(
        (t: ChatHoldingHand): boolean => this.subscribers.has(t)
      );
      if (liveTargets.length > 0) {
        this.deliverTo(liveTargets, initial);
      }
    }
    return true;
  }

  detach(target: ChatHoldingHand): void {
    this.subscribers.delete(target);
    if (this.subscribers.size === 0 && this.subscribed) {
      this.scheduleIdleUnsubscribe();
    }
  }

  suspend(): void {
    this.cancelIdleTimer();
    if (this.subscribers.size === 0 && this.subscribed) {
      this.unsubscribeNow();
    }
  }

  private scheduleIdleUnsubscribe(): void {
    if (this.idleTimer !== -1) {
      return;
    }
    const timer: number = setTimeout((): void => {
      if (this.idleTimer !== timer) {
        return;
      }
      this.idleTimer = -1;
      if (this.subscribers.size === 0) {
        this.unsubscribeNow();
      }
    }, IDLE_UNSUBSCRIBE_MS);
    this.idleTimer = timer;
  }

  private cancelIdleTimer(): void {
    if (this.idleTimer !== -1) {
      clearTimeout(this.idleTimer);
      this.idleTimer = -1;
    }
  }

  private unsubscribeNow(): void {
    if (!this.subscribed) {
      return;
    }
    if (this.inCallback) {
      const timer: number = setTimeout((): void => {
        if (this.idleTimer === timer) {
          this.idleTimer = -1;
        }
        if (this.subscribers.size === 0) {
          this.unsubscribeNow();
        }
      }, 0);
      this.idleTimer = timer;
      return;
    }
    this.subscribed = false;
    this.lastStatus = undefined;
    try {
      motion.off('holdingHandChanged', this.sharedListener);
    } catch (_) {
      // 即便退订失败，共享监听在 subscribed=false 时也会直接忽略旧事件。
    }
  }

  private dispatch(status: motion.HoldingHandStatus): void {
    if (this.registering) {
      this.syncInitial = status;
      return;
    }
    if (!this.subscribed) {
      return;
    }
    this.lastStatus = status;
    this.deliverTo(Array.from(this.subscribers), status);
  }

  private deliverTo(targets: ChatHoldingHand[], status: motion.HoldingHandStatus): void {
    this.inCallback = true;
    try {
      for (const t of targets) {
        if (this.subscribers.has(t)) {
          t.onHubStatus(status);
        }
      }
    } finally {
      this.inCallback = false;
    }
  }
}

const holdingHandHub: HoldingHandHub = new HoldingHandHub();

export function suspendHoldingHandSensor(): void {
  holdingHandHub.suspend();
}

// 一个会话浮层持有一个实例。只在可见时挂载到进程级单例 Hub，隐藏时保留上次已显示的侧别。
export class ChatHoldingHand {
  private onSide: ((left: boolean) => void) | undefined;
  private active: boolean = false;
  private left: boolean = false;
  private firstHand: boolean = true;
  private timer: number = -1;

  constructor(onSide: (left: boolean) => void) {
    this.onSide = onSide;
  }

  setActive(active: boolean): void {
    if (this.active === active || this.onSide === undefined) { return; }
    this.active = active;
    if (!active) {
      this.stop();
      return;
    }
    this.firstHand = true;
    if (!holdingHandHub.attach(this)) {
      this.publish(false);
    }
  }

  onHubStatus(status: motion.HoldingHandStatus): void {
    if (this.active) {
      this.receive(status);
    }
  }

  resetToDefaultSide(): void {
    this.cancelTimer();
    this.firstHand = true;
    if (this.active) {
      this.publish(false);
    }
  }

  dispose(): void {
    this.onSide = undefined;
    this.active = false;
    this.stop();
  }

  private stop(): void {
    this.cancelTimer();
    holdingHandHub.detach(this);
  }

  private receive(status: motion.HoldingHandStatus): void {
    const left: boolean = status === motion.HoldingHandStatus.LEFT_HAND_HELD;
    if (this.firstHand && (left || status === motion.HoldingHandStatus.RIGHT_HAND_HELD)) {
      this.firstHand = false;
      this.cancelTimer();
      this.publish(left);
      return;
    }
    // 换手途中可能短暂出现未握、双手或未知。同侧重复上报不延长等待。
    if (left === this.left) { this.cancelTimer(); return; }
    if (this.timer !== -1) { return; }
    const timer: number = setTimeout((): void => {
      if (this.timer !== timer) { return; }
      this.timer = -1;
      this.publish(left);
    }, SIDE_STABLE_MS);
    this.timer = timer;
  }

  private cancelTimer(): void {
    if (this.timer !== -1) { clearTimeout(this.timer); this.timer = -1; }
  }

  private publish(left: boolean): void {
    if (left === this.left) { return; }
    this.left = left;
    this.onSide?.(left);
  }
}
