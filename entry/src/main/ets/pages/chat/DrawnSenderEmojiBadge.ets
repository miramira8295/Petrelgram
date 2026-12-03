import { DrawContext, UIContext } from '@kit.ArkUI';
import { common2D, drawing } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import {
  refreshSenderStatusAnimationPower, subscribeSenderStatusAnimation
} from '../../services/SenderStatusAnimator';
import { ensureSenderStatusAsset } from '../../services/SenderStatusFetch';
import { CachedImageSession } from '../../util/CachedImageSession';
import { CachedImageSpec } from '../../util/cachedImageSpec';
import { ChatEnvMirror, chatEnv } from '../../util/chatEnvMirror';
import {
  EMPTY_SENDER_STATUS_BADGE, SenderStatusBadge, senderStatusBadgeFor, subscribeSenderStatus
} from '../../util/senderStatusChannel';
import { senderStatusAnimationKey } from '../../util/senderStatusAnimationPolicy';
import { tgsPowerSuspended } from '../../util/tgsPowerGate';
import { DrawnImageReceiver } from '../common/DrawnImageReceiver';
import { DrawnSenderHeader, SENDER_BADGE_SIZE_VP } from './DrawnSenderHeader';
import { DrawnTextLine, DrawnTextLineCache } from './DrawnTextLine';

// 自绘 / 回退气泡共用的昵称旁自定义表情 DrawModifier 画笔：
// - 双像素槽位：静态缩略图（CachedImageSession）立即可见；动态帧（SenderStatusAnimator）
//   到位后无缝覆盖，省电或退出动画预算时自动回落静态图；
// - 每拍只替换 PixelMap 引用并 invalidate 自身 16×16 节点，零 @Local 写入、零布局重算；
// - 静态图与动态帧统一支持 needs_repainting 随昵称色着色（SRC_IN）。
export class DrawnSenderEmojiPainter extends DrawModifier {
  private receiver: DrawnImageReceiver = new DrawnImageReceiver();
  private session: CachedImageSession;
  private tintBrush: drawing.Brush = new drawing.Brush();
  private tintKey: string = '';
  private fallbackLines: DrawnTextLineCache = new DrawnTextLineCache();
  private fallbackLine: DrawnTextLine | null = null;
  private fallbackKey: string = '';
  private boxPx: number = 0;
  private ready: boolean = false;
  private repaint: boolean = false;
  private active: boolean = false;
  private disposed: boolean = false;
  private boundPath: string = '';
  private boundEmojiId: string = '';
  private staticPixels: image.PixelMap | undefined = undefined;
  private staticW: number = 0;
  private staticH: number = 0;
  private animPixels: image.PixelMap | undefined = undefined;
  private animW: number = 0;
  private animH: number = 0;

  constructor() {
    super();
    this.tintBrush.setAntiAlias(true);
    this.session = new CachedImageSession((pixels: image.PixelMap | undefined, _ready: boolean,
      width?: number, height?: number): void => {
      if (this.disposed) { return; }
      this.staticPixels = pixels;
      this.staticW = width ?? 0;
      this.staticH = height ?? 0;
      this.syncReceiverPixels();
    });
  }

  private syncReceiverPixels(): void {
    const activePixels: image.PixelMap | undefined = this.animPixels ?? this.staticPixels;
    const w: number = this.animPixels !== undefined ? this.animW : this.staticW;
    const h: number = this.animPixels !== undefined ? this.animH : this.staticH;
    this.receiver.setPixels(activePixels, w, h);
    this.ready = activePixels !== undefined && this.receiver.canDraw(activePixels, ImageFit.Contain);
    this.invalidate();
  }

  setAnimatedFrame(pixels: image.PixelMap | undefined, width: number, height: number): void {
    if (this.disposed) { return; }
    if (this.animPixels === pixels && this.animW === width && this.animH === height) {
      return;
    }
    this.animPixels = pixels;
    this.animW = width;
    this.animH = height;
    this.syncReceiverPixels();
  }

  bind(ui: UIContext, header: DrawnSenderHeader | null, badge: SenderStatusBadge): void {
    if (header === null || header.badgeKind !== 'emoji' || badge.kind !== 'emoji') {
      this.clearVisual();
      return;
    }
    this.bindCore(ui, header.badgeSizePx, header.density, header.nameColor, header.textEnvironment, badge);
  }

  bindDirect(ui: UIContext, color: common2D.Color, badge: SenderStatusBadge, envKey: string = 'direct'): void {
    if (badge.kind !== 'emoji') {
      this.clearVisual();
      return;
    }
    const density: number = ui.vp2px(1);
    const boxPx: number = Math.max(1, Math.round(SENDER_BADGE_SIZE_VP * density));
    this.bindCore(ui, boxPx, density, color, envKey, badge);
  }

  private bindCore(
    ui: UIContext,
    boxPx: number,
    density: number,
    color: common2D.Color,
    textEnvironment: string,
    badge: SenderStatusBadge
  ): void {
    if (badge.customEmojiId !== this.boundEmojiId) {
      this.animPixels = undefined;
      this.animW = 0;
      this.animH = 0;
    }
    this.boxPx = boxPx;
    this.repaint = badge.repaint;
    this.updateTint(color);
    this.receiver.bind(ui, SENDER_BADGE_SIZE_VP, SENDER_BADGE_SIZE_VP, ImageFit.Contain, true, density);
    const local: string = badge.path.startsWith('file://') ? badge.path.substring(7) : badge.path;
    if (local !== this.boundPath || badge.customEmojiId !== this.boundEmojiId || !this.active) {
      this.boundPath = local;
      this.boundEmojiId = badge.customEmojiId;
      const spec: CachedImageSpec = {
        path: local,
        boxWidth: SENDER_BADGE_SIZE_VP,
        boxHeight: SENDER_BADGE_SIZE_VP,
        sourceKey: `sender-status:${badge.customEmojiId}`,
        opaque: false,
        drawOnCanvas: true,
        fit: ImageFit.Contain,
        pinBounded: true
      };
      if (this.active) {
        this.session.update(spec);
      } else {
        this.active = true;
        this.session.activate(spec);
      }
    }
    if (local === '' && badge.fallbackEmoji !== '') {
      const fKey: string = `${badge.fallbackEmoji}:${boxPx}:${textEnvironment}`;
      if (this.fallbackKey !== fKey || this.fallbackLine === null) {
        this.fallbackKey = fKey;
        const size: number = Math.max(1, boxPx * 0.85);
        this.fallbackLine = this.fallbackLines.prepare(badge.fallbackEmoji, boxPx,
          size, color, textEnvironment, false, boxPx);
      }
    } else {
      this.fallbackLine = null;
      this.fallbackKey = '';
    }
    this.syncReceiverPixels();
  }

  private updateTint(color: common2D.Color): void {
    const key: string = `${color.alpha}:${color.red}:${color.green}:${color.blue}`;
    if (this.tintKey === key) { return; }
    this.tintKey = key;
    this.tintBrush.setColorFilter(
      drawing.ColorFilter.createBlendModeColorFilter(color, drawing.BlendMode.SRC_IN));
  }

  private clearVisual(): void {
    this.ready = false;
    this.repaint = false;
    this.boundPath = '';
    this.boundEmojiId = '';
    this.fallbackLine = null;
    this.fallbackKey = '';
    this.staticPixels = undefined;
    this.staticW = 0;
    this.staticH = 0;
    this.animPixels = undefined;
    this.animW = 0;
    this.animH = 0;
    this.receiver.setPixels(undefined);
    if (this.active) {
      this.active = false;
      this.session.recycle();
    }
    this.invalidate();
  }

  recycle(): void {
    this.clearVisual();
  }

  dispose(): void {
    this.disposed = true;
    this.active = false;
    this.ready = false;
    this.fallbackLine = null;
    this.fallbackKey = '';
    this.staticPixels = undefined;
    this.animPixels = undefined;
    this.receiver.setPixels(undefined);
    this.session.dispose();
  }

  drawFront(context: DrawContext): void {
    if (this.ready) {
      if (this.repaint) {
        context.canvas.attachBrush(this.tintBrush);
        this.receiver.drawFront(context);
        context.canvas.detachBrush();
      } else {
        this.receiver.drawFront(context);
      }
      return;
    }
    if (this.fallbackLine !== null && this.boxPx > 0) {
      const x: number = (this.boxPx - this.fallbackLine.widthPx) / 2;
      const y: number = (this.boxPx - this.fallbackLine.heightPx) / 2;
      this.fallbackLine.paragraph.paint(context.canvas, x, y);
    }
  }
}

@ComponentV2
export struct DrawnSenderEmojiBadge {
  @Param senderId: number = 0;
  @Param header: DrawnSenderHeader | null = null;
  private env: ChatEnvMirror = chatEnv;
  private painter: DrawnSenderEmojiPainter = new DrawnSenderEmojiPainter();
  private attached: boolean = false;
  private boundUserId: number = 0;
  private unsub: (() => void) | null = null;
  private unsubAnim: (() => void) | null = null;
  private boundAnimKey: string = '';
  private currentBadge: SenderStatusBadge = EMPTY_SENDER_STATUS_BADGE;

  private detachAnim(): void {
    if (this.unsubAnim !== null) {
      this.unsubAnim();
      this.unsubAnim = null;
    }
    this.boundAnimKey = '';
    this.painter.setAnimatedFrame(undefined, 0, 0);
  }

  private detach(): void {
    this.detachAnim();
    if (this.unsub !== null) {
      this.unsub();
      this.unsub = null;
    }
    this.boundUserId = 0;
    this.currentBadge = EMPTY_SENDER_STATUS_BADGE;
  }

  private syncAnimation(): void {
    if (!this.attached || !this.animAllowed || this.header === null || this.header.badgeKind !== 'emoji' ||
      this.currentBadge.kind !== 'emoji') {
      this.detachAnim();
      return;
    }
    const key: string = senderStatusAnimationKey(
      this.currentBadge.customEmojiId,
      this.currentBadge.animFormat,
      this.currentBadge.animPath,
      this.currentBadge.animUid
    );
    if (key === '') {
      this.detachAnim();
      return;
    }
    if (key === this.boundAnimKey && this.unsubAnim !== null) {
      return;
    }
    this.detachAnim();
    this.boundAnimKey = key;
    this.unsubAnim = subscribeSenderStatusAnimation(
      this.getUIContext(),
      this.currentBadge.customEmojiId,
      this.currentBadge.animFormat,
      this.currentBadge.animPath,
      this.currentBadge.animUid,
      (frame: image.PixelMap | undefined, width: number, height: number): void => {
        if (this.attached && this.boundAnimKey === key) {
          this.painter.setAnimatedFrame(frame, width, height);
        }
      }
    );
  }

  private applyBadge(badge: SenderStatusBadge): void {
    this.currentBadge = badge;
    if (badge.kind === 'emoji') {
      ensureSenderStatusAsset(badge.customEmojiId);
    }
    if (this.attached) {
      this.painter.bind(this.getUIContext(), this.header, badge);
      this.syncAnimation();
    }
  }

  private sync(): void {
    if (!this.attached) { return; }
    const uid: number = this.senderId;
    if (uid <= 0 || this.header === null || this.header.badgeKind !== 'emoji') {
      this.detach();
      this.painter.recycle();
      return;
    }
    if (this.boundUserId !== uid || this.unsub === null) {
      this.detach();
      this.boundUserId = uid;
      this.unsub = subscribeSenderStatus(uid, (next: SenderStatusBadge): void => {
        if (this.attached && this.boundUserId === uid) {
          this.applyBadge(next);
        }
      });
    }
    this.applyBadge(senderStatusBadgeFor(uid));
  }

  @Computed
  private get animAllowed(): boolean {
    return this.env.appIsForeground && !tgsPowerSuspended(this.env, 'emojiStatus');
  }

  @Monitor('senderId', 'header')
  onInputChanged(): void {
    this.sync();
  }

  @Monitor('animAllowed')
  onAnimAllowedChanged(): void {
    refreshSenderStatusAnimationPower();
    this.syncAnimation();
  }

  aboutToAppear(): void {
    this.attached = true;
    this.sync();
  }

  aboutToRecycle(): void {
    this.attached = false;
    this.detach();
    this.painter.recycle();
  }

  aboutToReuse(): void {
    this.attached = true;
    this.sync();
  }

  aboutToDisappear(): void {
    this.attached = false;
    this.detach();
    this.painter.dispose();
  }

  build() {
    Row()
      .width(SENDER_BADGE_SIZE_VP)
      .height(SENDER_BADGE_SIZE_VP)
      .drawModifier(this.painter)
      .hitTestBehavior(HitTestMode.None)
      .accessibilityLevel('no');
  }
}
