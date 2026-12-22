import { componentUtils } from '@kit.ArkUI';
import { AvatarFrameView } from '../common/AvatarFrameView';
import { requestSenderAnimation } from '../../services/PhotoAnimationFetch';
import { AnimationSlotPool } from '../../util/animationSlotPool';
import { subscribeChatAnimationGate } from '../../util/chatAnimationGate';
import { subscribeSenderAnimationPark } from '../../util/senderAnimationPark';
import { chatEnv, ChatEnvMirror } from '../../util/chatEnvMirror';
import { logW } from '../../util/log';
import { senderChannelKey } from '../../util/senderAvatarChannel';
import {
  markSenderAnimationBroken, senderAnimationFor, subscribeSenderAnimation
} from '../../util/senderAnimationChannel';

// 群聊气泡左侧的动态头像（issue #140，2026-09-17）。叠在静态头像上面的一层，
// 只有头像带动画的发送者才会挂（LiveSenderAvatar / LightweightSenderAvatar 按
// UserStore/ChatStore 的 has_animation 标志决定）。
//
// 【什么时候动】
// - 在屏幕上：滑出屏幕立刻还名额、拆播放器；但**滑动中**滑出去的先留着（它已经暂停了），
//   停稳后再拆——拆播放器也是活，不该挤在滑动帧里；
// - 停稳了：滚动闸（chatAnimationGate）关着时一律暂停在当前帧，也不新建播放器；
// - 有名额：同时在放的不超过 SENDER_AVATAR_ANIMATION_SLOTS 个，拿不到就排队，名额让出时
//   转给最后排进来的（最新进屏幕的那个）；
// - 省电设置「播放动图头像」开着、且不在省电模式（同 AvatarView.shouldAnimate）。
//
// 【取什么】160×160 的 small_animation（大份最大 1280×1280），见 util/photoAnimation。
// 在屏幕上且停稳时才去取；同一个人只取一次，结果走 senderAnimationChannel 广播。
//
// 【不闪】播放器真正开始出帧（onWorking）之前透明，底下的静态头像照常显示。

// 同时播放名额：同屏最多 2 个不同发送者的动态头像同时播放。
// 同一发送者的多条气泡共享同 1 个名额与帧池（预解码帧序列或单路 AVPlayer → ImageReceiver 共享流），
// 零重复解码、零额外 AVPlayer；仅在共享流也失败需要回退到 AvLoopVideo 时限制主实例播放。
export const SENDER_AVATAR_ANIMATION_SLOTS: number = 2;
const senderAvatarSlots: AnimationSlotPool = new AnimationSlotPool(SENDER_AVATAR_ANIMATION_SLOTS);
const activeSenderNodes: Map<string, Map<string, () => void>> = new Map<string, Map<string, () => void>>();
const primarySenderNodes: Map<string, string> = new Map<string, string>();
const sameSenderWaiters: Map<string, Set<() => void>> = new Map<string, Set<() => void>>();

function notifySameSenderWaiter(key: string): void {
  const set: Set<() => void> | undefined = sameSenderWaiters.get(key);
  if (!set || set.size === 0) {
    return;
  }
  const callbacks: Array<() => void> = Array.from(set);
  for (let i: number = 0; i < callbacks.length; i++) {
    callbacks[i]();
  }
}
// 顶栏（ChatHeader 胶囊底沿 = topSafe + 8 + 42）与底栏（ChatComposerInput 胶囊高 46vp）
// 实际遮挡区：仅释放真正滚入顶栏/底栏背后的头像槽位，避免在栏下/栏上留出 60vp 死区
// 导致当前屏幕顶上那一条和最底下那一条动态头像静止不动。
const TOP_BAR_OCCLUSION_VP: number = 50;
const BOTTOM_BAR_OCCLUSION_VP: number = 46;
const BOTTOM_BAR_IME_VP: number = 52;
const BOTTOM_BAR_GAP_MIN_VP: number = 8;
const BOTTOM_BAR_GAP_RATIO: number = 0.95;
let nextSenderAnimNodeSeq: number = 0;

@ComponentV2
export struct SenderAnimatedLayer {
  @Param senderId: number = 0;
  @Param senderIsUser: boolean = true;
  @Param avatarSize: number = 38;
  @Local private videoPath: string = '';
  @Local private holding: boolean = false;
  @Local private gateSuspended: boolean = false;
  // 「停车」：页面正在退场，播放器现在就卸掉，别等整棵树同步销毁时一起结账
  // （见 util/senderAnimationPark）。和 gateSuspended 不是一回事：那个只暂停。
  @Local private parked: boolean = false;
  @Local private shown: boolean = false;
  @Local private isPrimary: boolean = false;
  private readonly nodeId: string = `sender_anim_${++nextSenderAnimNodeSeq}`;
  private env: ChatEnvMirror = chatEnv;
  private visible: boolean = false;
  private disposed: boolean = true;
  @Local private attachmentEpoch: number = 0;
  private playbackEpoch: number = 0;
  private playbackKey: string = '';
  private attachedKey: string = '';
  private holdingKey: string = '';
  private unsubPath: (() => void) | null = null;
  private unsubGate: (() => void) | null = null;
  private unsubPark: (() => void) | null = null;
  private cancelWait: (() => void) | null = null;
  private sameSenderWake: (() => void) | null = null;
  private parkTimer: number = -1;

  aboutToAppear(): void {
    this.disposed = false;
    this.attach();
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.detach();
  }

  // visible 不动：回收与复用常在同一帧，中间没有可见性结算（同 TgsNativeStickerView）。
  aboutToRecycle(): void {
    this.disposed = true;
    this.detach();
  }

  aboutToReuse(): void {
    this.disposed = false;
    this.attach();
  }

  @Monitor('senderId', 'senderIsUser')
  onSenderChanged(): void {
    this.detach();
    this.attach();
  }

  // @Monitor needs a decorated root; the singleton itself remains private.
  // Read every input so changing one policy flag cannot hide another dependency.
  @Computed
  private get playbackEnvironmentKey(): number {
    return (this.env.animatedAvatar ? 1 : 0) +
      (this.env.powerSaving ? 2 : 0);
  }

  @Monitor('playbackEnvironmentKey')
  onPowerChanged(): void {
    this.evaluate();
  }

  @Computed
  private get viewportGuardKey(): number {
    return Math.round(this.env.screenHeightVp) * 10000 + Math.round(this.env.keyboardHeightVp);
  }

  @Monitor('viewportGuardKey')
  onViewportGuardChanged(): void {
    this.evaluate();
  }

  private attach(): void {
    if (this.disposed) { return; }
    if (this.attachedKey !== '' || this.holding || this.unsubPath !== null) {
      this.detach();
    }
    const key: string = senderChannelKey(this.senderId, this.senderIsUser);
    this.attachedKey = key;
    const epoch = ++this.attachmentEpoch;
    this.videoPath = senderAnimationFor(key);
    this.unsubPath = subscribeSenderAnimation(key, (path: string): void => {
      if (!this.acceptsAttachment(epoch, key)) { return; }
      if (path !== this.videoPath) { this.playbackEpoch++; this.shown = false; }
      this.videoPath = path;
      this.evaluate();
    });
    // 订阅时立刻回调一次当前值；第二个参数让开闸时屏幕上的先放。
    this.unsubGate = subscribeChatAnimationGate((suspended: boolean): void => {
      if (!this.acceptsAttachment(epoch, key)) { return; }
      this.gateSuspended = suspended;
      this.evaluate();
    }, (): boolean => this.acceptsAttachment(epoch, key) && this.visible);
    this.unsubPark = subscribeSenderAnimationPark((next: boolean): void => {
      if (!this.acceptsAttachment(epoch, key)) { return; }
      if (this.parkTimer !== -1) {
        clearTimeout(this.parkTimer);
        this.parkTimer = -1;
      }
      if (next && this.holding) {
        // 避开退场起跳第 0 帧（第 0 帧已由 gateSuspended 暂停播放），在转场第 24ms 卸载 AVPlayer。
        this.parkTimer = setTimeout((): void => {
          if (!this.acceptsAttachment(epoch, key)) { return; }
          this.parkTimer = -1;
          this.parked = true;
          this.evaluate();
        }, 24);
        return;
      }
      this.parked = next;
      this.evaluate();
    });
    this.evaluate();
  }

  private detach(): void {
    this.attachmentEpoch++; this.playbackEpoch++; this.playbackKey = '';
    if (this.unsubPath !== null) {
      this.unsubPath();
      this.unsubPath = null;
    }
    if (this.unsubGate !== null) {
      this.unsubGate();
      this.unsubGate = null;
    }
    if (this.unsubPark !== null) {
      this.unsubPark();
      this.unsubPark = null;
    }
    if (this.parkTimer !== -1) {
      clearTimeout(this.parkTimer);
      this.parkTimer = -1;
    }
    this.releaseSlot();
    this.videoPath = '';
    this.attachedKey = '';
  }

  private allowed(): boolean {
    return this.env.animatedAvatar && !this.env.powerSaving && !this.parked;
  }

  private inSafeViewport(): boolean {
    try {
      const rect: componentUtils.ComponentInfo =
        this.getUIContext().getComponentUtils().getRectangleById(this.nodeId);
      const h: number = this.getUIContext().px2vp(rect.size.height);
      if (!(h > 0)) {
        return true;
      }
      const topVp: number = this.getUIContext().px2vp(rect.windowOffset.y);
      const centerVp: number = topVp + h * 0.5;
      let topSafe: number = 0;
      let bottomSafe: number = 0;
      try {
        topSafe = AppStorage.get<number>('topSafeHeight') ?? 0;
        bottomSafe = AppStorage.get<number>('bottomSafeHeight') ?? 0;
      } catch (_) {}
      const topLimit: number = topSafe + TOP_BAR_OCCLUSION_VP;
      const bottomBarH: number = this.env.keyboardHeightVp > 0
        ? BOTTOM_BAR_IME_VP
        : (Math.max(BOTTOM_BAR_GAP_MIN_VP, Math.round(bottomSafe * BOTTOM_BAR_GAP_RATIO)) +
          BOTTOM_BAR_OCCLUSION_VP);
      const bottomLimit: number =
        this.env.screenHeightVp - this.env.keyboardHeightVp - bottomBarH;
      return centerVp >= topLimit && centerVp <= bottomLimit;
    } catch (_) {
      return true;
    }
  }

  // 所有状态变化（可见性、闸门、路径、省电开关、名额）都回到这里重新判一次。
  private evaluate(): void {
    if (this.disposed || this.attachedKey === '') {
      return;
    }
    if (!this.allowed() || !this.visible) {
      if (this.holding && this.gateSuspended && this.allowed()) {
        return; // 滑动中滑出屏幕：已暂停，停稳后再拆
      }
      this.releaseSlot();
      return;
    }
    if (this.gateSuspended) {
      return; // 滑动中不取、不新建播放器；已有的由 paused 暂停
    }
    // 停稳后若落入顶栏/底栏毛玻璃采样核区域，释放槽位保持静态头像，避免每帧炸穿 6 个毛玻璃 FilterCache。
    if (!this.inSafeViewport()) {
      this.releaseSlot();
      return;
    }
    if (this.videoPath === '') {
      this.releaseSlot();
      requestSenderAnimation(this.senderId, this.senderIsUser);
      return;
    }
    if (this.holding || this.cancelWait !== null) {
      return;
    }
    // 同屏同一发送者的多条气泡共享同 1 个动画名额与共享帧源（AvatarFrameStore 或单路 AVPlayer 共享流），
    // 让同一人的多个头像同步播放而不额外占名额；仅在共享流失败时由主持有者回退到 AvLoopVideo。
    const existingNodes: Map<string, () => void> | undefined = activeSenderNodes.get(this.attachedKey);
    if (existingNodes !== undefined && existingNodes.size > 0) {
      this.unregisterSameSenderWaiter();
      this.joinActiveSender(this.attachedKey);
      return;
    }
    this.unregisterSameSenderWaiter();
    if (senderAvatarSlots.tryAcquire()) {
      this.joinActiveSender(this.attachedKey);
      notifySameSenderWaiter(this.holdingKey);
      return;
    }
    const epoch = this.attachmentEpoch, key = this.attachedKey;
    this.registerSameSenderWaiter();
    this.cancelWait = senderAvatarSlots.wait((): void => {
      if (!this.acceptsAttachment(epoch, key)) { senderAvatarSlots.release(); return; }
      this.cancelWait = null;
      this.unregisterSameSenderWaiter();
      if (this.disposed || !this.visible || this.videoPath === '' || !this.allowed() ||
        this.gateSuspended || !this.inSafeViewport()) {
        senderAvatarSlots.release();
        return;
      }
      const sharedNodes: Map<string, () => void> | undefined = activeSenderNodes.get(this.attachedKey);
      if (sharedNodes !== undefined && sharedNodes.size > 0) {
        // 已有同发送者实例拿到名额，归还多余名额并直接共享其名额。
        senderAvatarSlots.release();
        this.joinActiveSender(this.attachedKey);
        return;
      }
      this.joinActiveSender(this.attachedKey);
      notifySameSenderWaiter(this.holdingKey);
    });
  }

  private joinActiveSender(key: string): void {
    let nodes: Map<string, () => void> | undefined = activeSenderNodes.get(key);
    if (nodes === undefined) {
      nodes = new Map<string, () => void>();
      activeSenderNodes.set(key, nodes);
    }
    const epoch: number = this.attachmentEpoch;
    const nodeId: string = this.nodeId;
    nodes.set(nodeId, (): void => {
      if (this.acceptsAttachment(epoch, key) && this.holding && this.holdingKey === key) {
        this.isPrimary = true;
      }
    });
    this.holding = true;
    this.holdingKey = key;
    if (!primarySenderNodes.has(key) || primarySenderNodes.get(key) === nodeId) {
      primarySenderNodes.set(key, nodeId);
      this.isPrimary = true;
    } else {
      this.isPrimary = false;
    }
  }

  private registerSameSenderWaiter(): void {
    if (this.sameSenderWake !== null || this.attachedKey === '') {
      return;
    }
    const key: string = this.attachedKey;
    const epoch = this.attachmentEpoch;
    const cb = (): void => {
      if (!this.acceptsAttachment(epoch, key)) { return; }
      this.unregisterSameSenderWaiter();
      if (this.cancelWait !== null) {
        this.cancelWait();
        this.cancelWait = null;
      }
      this.evaluate();
    };
    let set: Set<() => void> | undefined = sameSenderWaiters.get(key);
    if (!set) {
      set = new Set<() => void>();
      sameSenderWaiters.set(key, set);
    }
    set.add(cb);
    this.sameSenderWake = (): void => {
      const s: Set<() => void> | undefined = sameSenderWaiters.get(key);
      if (s) {
        s.delete(cb);
        if (s.size === 0) {
          sameSenderWaiters.delete(key);
        }
      }
    };
  }

  private unregisterSameSenderWaiter(): void {
    if (this.sameSenderWake !== null) {
      this.sameSenderWake();
      this.sameSenderWake = null;
    }
  }

  private releaseSlot(): void {
    this.playbackEpoch++; this.playbackKey = '';
    this.unregisterSameSenderWaiter();
    if (this.cancelWait !== null) {
      this.cancelWait();
      this.cancelWait = null;
    }
    this.isPrimary = false;
    const releasedKey: string = this.holdingKey;
    let releasePoolSlot: boolean = false;
    if (this.holdingKey !== '') {
      const nodes: Map<string, () => void> | undefined = activeSenderNodes.get(this.holdingKey);
      if (nodes !== undefined) {
        nodes.delete(this.nodeId);
      }
      const wasPrimary: boolean = primarySenderNodes.get(this.holdingKey) === this.nodeId;
      if (wasPrimary) {
        primarySenderNodes.delete(this.holdingKey);
      }
      if (nodes !== undefined && nodes.size > 0) {
        if (wasPrimary || !primarySenderNodes.has(this.holdingKey)) {
          let nextId: string = '';
          let nextPromote: (() => void) | null = null;
          nodes.forEach((promote: () => void, id: string): void => {
            nextId = id;
            nextPromote = promote;
          });
          if (nextPromote !== null) {
            primarySenderNodes.set(this.holdingKey, nextId);
            (nextPromote as () => void)();
          }
        }
      } else {
        activeSenderNodes.delete(this.holdingKey);
        primarySenderNodes.delete(this.holdingKey);
        releasePoolSlot = true;
      }
      this.holdingKey = '';
    }
    if (this.holding) {
      this.holding = false;
      this.shown = false;
      if (releasePoolSlot || releasedKey === '') {
        senderAvatarSlots.release();
      }
    }
  }

  // 文件放不了：同一个人别的行也别再试（通道广播空路径，大家各自拆掉）。
  private onPlaybackFailed(): void {
    logW(`[SenderAnim] ${this.attachedKey} playback failed`);
    if (this.attachedKey !== '') {
      markSenderAnimationBroken(this.attachedKey);
    }
    this.releaseSlot();
  }

  private acceptsAttachment(epoch: number, key: string): boolean {
    return !this.disposed && this.attachmentEpoch === epoch && this.attachedKey === key &&
      senderChannelKey(this.senderId, this.senderIsUser) === key;
  }
  private playbackGeneration(): number {
    const key = `${this.attachmentEpoch}:${this.holding}:${this.videoPath}`;
    if (key !== this.playbackKey) { this.playbackKey = key; this.playbackEpoch++; }
    return this.playbackEpoch;
  }
  private workingCallback(): () => void {
    const epoch = this.attachmentEpoch, key = this.attachedKey, playback = this.playbackGeneration();
    return (): void => {
      if (this.acceptsAttachment(epoch, key) && this.holding && playback === this.playbackGeneration()) { this.shown = true; }
    };
  }
  private failedCallback(): () => void {
    const epoch = this.attachmentEpoch, key = this.attachedKey, playback = this.playbackGeneration();
    return (): void => {
      if (this.acceptsAttachment(epoch, key) && this.holding && playback === this.playbackGeneration()) { this.onPlaybackFailed(); }
    };
  }
  private visibleCallback(): (visible: boolean, ratio: number) => void {
    const epoch = this.attachmentEpoch, key = this.attachedKey;
    return (visible: boolean, ratio: number): void => {
      const next = visible && ratio > 0;
      if (!next) {
        if (!this.acceptsAttachment(epoch, key)) { return; }
      } else if (this.disposed || this.attachedKey === '') {
        return;
      }
      if (this.visible !== next) { this.visible = next; this.evaluate(); }
    };
  }

  build() {
    Stack() {
      if (this.holding && this.videoPath !== '') {
        AvatarFrameView({
          videoPath: this.videoPath,
          avatarSize: this.avatarSize,
          paused: this.gateSuspended,
          allowVideoFallback: this.isPrimary,
          onWorking: this.workingCallback(),
          onFailed: this.failedCallback()
        })
          // 透明度只加在播放器上，不加在根节点：根节点要参与可见区判定。
          .opacity(this.shown ? 1 : 0);
      }
    }
    .id(this.nodeId)
    .width(this.avatarSize).height(this.avatarSize)
    .borderRadius(this.avatarSize / 3)
    .clip(true)
    // 点头像看资料、长按提及都挂在外层头像上，这一层不接触摸。
    .hitTestBehavior(HitTestMode.None)
    .onVisibleAreaChange([0.01], this.visibleCallback());
  }
}
