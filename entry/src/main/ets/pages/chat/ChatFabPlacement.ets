import { UIContext } from '@kit.ArkUI';
import { KEY_POWER_SMOOTH_TRANSITIONS, powerAnimationDuration } from '../../store/AppSettings';
import { SCROLL_FAB_DIAMETER } from '../../util/unreadBadge';
import { ChatHoldingHand } from './ChatHoldingHand';

// 两侧都从会话列边缘量到圆钮外沿，不跟随消息行的头像或多选缩进。
const EDGE: number = 14;

// 只改变当前聊天列里的浮钮。常驻同一个 ScrollFab，换边不重建角标、玻璃或消息行。
@ObservedV2
export class ChatFabPlacement {
  @Trace left: boolean = false;
  @Trace moving: boolean = false;
  @Trace private outside: boolean = false;
  private readonly ui: () => UIContext;
  private readonly hand: ChatHoldingHand = new ChatHoldingHand((left: boolean): void => {
    this.targetLeft = left;
    this.moveIfReady();
  });
  private active: boolean = false;
  private targetLeft: boolean = false;
  private generation: number = 0;
  private readonly arrowTouches: Set<number> = new Set<number>();
  private readonly mentionTouches: Set<number> = new Set<number>();

  constructor(ui: () => UIContext) {
    this.ui = ui;
  }

  margin(bottom: number): Margin {
    return { left: this.left ? EDGE : 0, right: this.left ? 0 : EDGE, bottom };
  }

  shiftX(): number {
    if (!this.outside) { return 0; }
    const distance = SCROLL_FAB_DIAMETER + EDGE;
    return this.left ? -distance : distance;
  }

  sync(interactive: boolean, arrow: boolean, mention: boolean): void {
    if (!interactive || !arrow) { this.arrowTouches.clear(); }
    if (!interactive || !mention) { this.mentionTouches.clear(); }
    const active = interactive && (arrow || mention);
    if (active !== this.active) {
      // 若订阅同步给出当前握姿，第一帧直接放在正确一侧。
      this.hand.setActive(active);
      this.active = active;
      ++this.generation;
      this.left = this.targetLeft;
      this.outside = false;
      this.moving = false;
    }
    this.moveIfReady();
  }

  dispose(): void {
    this.active = false;
    ++this.generation;
    this.hand.dispose();
  }

  contact(mention: boolean, event: TouchEvent): void {
    if (!this.active || this.moving) { return; }
    const touches = mention ? this.mentionTouches : this.arrowTouches;
    if (event.type === TouchType.Cancel) {
      touches.clear();
    } else {
      for (const touch of event.changedTouches) {
        if (event.type === TouchType.Down) { touches.add(touch.id); }
        if (event.type === TouchType.Up) { touches.delete(touch.id); }
      }
    }
    if (this.targetLeft !== this.left) {
      // 先让本次抬手的点击完成，再移动按钮。
      Promise.resolve().then((): void => { this.moveIfReady(); });
    }
  }

  private moveIfReady(): void {
    if (!this.active || this.moving || this.left === this.targetLeft ||
      this.arrowTouches.size > 0 || this.mentionTouches.size > 0) { return; }
    const duration = powerAnimationDuration(KEY_POWER_SMOOTH_TRANSITIONS, 280);
    if (duration <= 0) { this.left = this.targetLeft; return; }
    const generation = ++this.generation;
    const ui = this.ui();
    this.moving = true;
    ui.animateTo({
      duration: duration * 0.4, curve: Curve.EaseIn,
      onFinish: (): void => {
        if (generation !== this.generation) { return; }
        // 在列外切换锚点，沿新边滑入，避免横穿消息正文。
        this.left = this.targetLeft;
        ui.animateTo({
          duration: duration * 0.6, curve: Curve.EaseOut,
          onFinish: (): void => {
            if (generation !== this.generation) { return; }
            this.moving = false;
            this.moveIfReady();
          }
        }, (): void => { this.outside = false; });
      }
    }, (): void => { this.outside = true; });
  }
}
