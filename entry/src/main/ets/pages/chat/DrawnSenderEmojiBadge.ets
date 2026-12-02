import { DrawContext, UIContext } from '@kit.ArkUI';
import { common2D, drawing } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { ensureSenderStatusAsset } from '../../services/SenderStatusFetch';
import { CachedImageSession } from '../../util/CachedImageSession';
import { CachedImageSpec } from '../../util/cachedImageSpec';
import {
  EMPTY_SENDER_STATUS_BADGE, SenderStatusBadge, senderStatusBadgeFor, subscribeSenderStatus
} from '../../util/senderStatusChannel';
import { DrawnImageReceiver } from '../common/DrawnImageReceiver';
import { DrawnSenderHeader, SENDER_BADGE_SIZE_VP } from './DrawnSenderHeader';
import { DrawnTextLine, DrawnTextLineCache } from './DrawnTextLine';

// 自绘气泡昵称旁的自定义表情静态位图画笔：
// 仅对真正有 emoji_status 的发送者挂载；位图到达后只 invalidate 自己这 16×16
// 的 DrawModifier，绝不写 @Local 状态，不触发布局重算或列表重建。
class DrawnSenderEmojiPainter extends DrawModifier {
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

  constructor() {
    super();
    this.tintBrush.setAntiAlias(true);
    this.session = new CachedImageSession((pixels: image.PixelMap | undefined, _ready: boolean,
      width?: number, height?: number): void => {
      if (this.disposed) { return; }
      this.receiver.setPixels(pixels, width, height);
      this.ready = pixels !== undefined && this.receiver.canDraw(pixels, ImageFit.Contain);
      this.invalidate();
    });
  }

  bind(ui: UIContext, header: DrawnSenderHeader | null, badge: SenderStatusBadge): void {
    if (header === null || header.badgeKind !== 'emoji' || badge.kind !== 'emoji') {
      this.clearVisual();
      return;
    }
    this.boxPx = header.badgeSizePx;
    this.repaint = badge.repaint;
    this.updateTint(header.nameColor);
    this.receiver.bind(ui, SENDER_BADGE_SIZE_VP, SENDER_BADGE_SIZE_VP, ImageFit.Contain, true, header.density);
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
      const fKey: string = `${badge.fallbackEmoji}:${header.badgeSizePx}:${header.textEnvironment}`;
      if (this.fallbackKey !== fKey || this.fallbackLine === null) {
        this.fallbackKey = fKey;
        const size: number = Math.max(1, header.badgeSizePx * 0.85);
        this.fallbackLine = this.fallbackLines.prepare(badge.fallbackEmoji, header.badgeSizePx,
          size, header.nameColor, header.textEnvironment, false, header.badgeSizePx);
      }
    } else {
      this.fallbackLine = null;
      this.fallbackKey = '';
    }
    this.invalidate();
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
  private painter: DrawnSenderEmojiPainter = new DrawnSenderEmojiPainter();
  private attached: boolean = false;
  private boundUserId: number = 0;
  private unsub: (() => void) | null = null;
  private currentBadge: SenderStatusBadge = EMPTY_SENDER_STATUS_BADGE;

  private detach(): void {
    if (this.unsub !== null) {
      this.unsub();
      this.unsub = null;
    }
    this.boundUserId = 0;
    this.currentBadge = EMPTY_SENDER_STATUS_BADGE;
  }

  private applyBadge(badge: SenderStatusBadge): void {
    this.currentBadge = badge;
    if (badge.kind === 'emoji' && badge.path === '' && badge.fallbackEmoji === '') {
      ensureSenderStatusAsset(badge.customEmojiId);
    }
    if (this.attached) {
      this.painter.bind(this.getUIContext(), this.header, badge);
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

  @Monitor('senderId', 'header')
  onInputChanged(): void {
    this.sync();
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
