import { ColorMetrics } from '@kit.ArkUI';
import { common2D } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import {
  refreshSenderStatusAnimationPower, subscribeSenderStatusAnimation
} from '../../services/SenderStatusAnimator';
import { ensureSenderStatusAsset } from '../../services/SenderStatusFetch';
import { ChatEnvMirror, chatEnv } from '../../util/chatEnvMirror';
import {
  EMPTY_SENDER_STATUS_BADGE, SenderBadgeKind, SenderStatusBadge,
  senderStatusBadgeFor, subscribeSenderStatus
} from '../../util/senderStatusChannel';
import { senderStatusAnimationKey } from '../../util/senderStatusAnimationPolicy';
import { tgsPowerSuspended } from '../../util/tgsPowerGate';
import { DrawnSenderEmojiPainter } from './DrawnSenderEmojiBadge';
import { SENDER_BADGE_SIZE_VP } from './DrawnSenderHeader';

function resolveBadgeColor(color: ResourceColor): common2D.Color {
  try {
    const c = ColorMetrics.resourceColor(color);
    return { alpha: c.alpha, red: c.red, green: c.green, blue: c.blue };
  } catch (_) {
    return { alpha: 255, red: 51, green: 144, blue: 236 };
  }
}

// 传统 / 玻璃材质回退气泡里发送者昵称旁的表情状态或 Premium 星标。
// 仿照 SenderRoleTag 自订阅旁路通道，同时复用 DrawnSenderEmojiPainter + 共享轨道动画引擎，
// 使动态表情（TGS/WebM）与静态缩略图在回退气泡里同样零布局重排、支持 needs_repainting 着色。
@ComponentV2
export struct SenderStatusBadgeView {
  @Param senderId: number = 0;
  @Param senderIsUser: boolean = true;
  @Param color: ResourceColor = '';
  @Local private badgeKind: SenderBadgeKind = '';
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

  private detachChannel(): void {
    this.detachAnim();
    if (this.unsub !== null) {
      this.unsub();
      this.unsub = null;
    }
    this.boundUserId = 0;
    this.currentBadge = EMPTY_SENDER_STATUS_BADGE;
  }

  private syncAnimation(): void {
    if (!this.attached || !this.animAllowed || this.currentBadge.kind !== 'emoji') {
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

  private applyBadge(next: SenderStatusBadge): void {
    this.currentBadge = next;
    const nextKind: SenderBadgeKind = this.env.emojiStatus ? next.kind : '';
    if (this.badgeKind !== nextKind) {
      this.badgeKind = nextKind;
    }
    if (this.env.emojiStatus && next.kind === 'emoji') {
      ensureSenderStatusAsset(next.customEmojiId);
      if (this.attached) {
        this.painter.bindDirect(
          this.getUIContext(),
          resolveBadgeColor(this.color),
          next,
          `fallback:${this.env.appearanceEpoch}`
        );
        this.syncAnimation();
      }
    } else {
      this.detachAnim();
      this.painter.recycle();
    }
  }

  private attachChannel(): void {
    if (!this.attached) {
      return;
    }
    if (!this.senderIsUser || this.senderId <= 0 || !this.env.emojiStatus) {
      this.detachChannel();
      this.painter.recycle();
      if (this.badgeKind !== '') {
        this.badgeKind = '';
      }
      return;
    }
    const uid: number = this.senderId;
    if (this.boundUserId !== uid || this.unsub === null) {
      this.detachChannel();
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
  private get statusEnabled(): boolean {
    return this.env.emojiStatus;
  }

  @Computed
  private get themeEpoch(): number {
    return this.env.appearanceEpoch;
  }

  @Computed
  private get animAllowed(): boolean {
    return this.env.appIsForeground && !tgsPowerSuspended(this.env, 'emojiStatus');
  }

  @Monitor('senderId', 'senderIsUser', 'statusEnabled', 'color', 'themeEpoch')
  onSenderChanged(): void {
    this.attachChannel();
  }

  @Monitor('animAllowed')
  onAnimAllowedChanged(): void {
    refreshSenderStatusAnimationPower();
    this.syncAnimation();
  }

  aboutToAppear(): void {
    this.attached = true;
    this.attachChannel();
  }

  aboutToRecycle(): void {
    this.attached = false;
    this.detachChannel();
    this.painter.recycle();
  }

  aboutToReuse(): void {
    this.attached = true;
    this.attachChannel();
  }

  aboutToDisappear(): void {
    this.attached = false;
    this.detachChannel();
    this.painter.dispose();
  }

  build() {
    Row() {
      if (this.badgeKind === 'star') {
        SymbolGlyph($r('sys.symbol.star_fill'))
          .fontSize(14)
          .fontColor([this.color]);
      } else if (this.badgeKind === 'emoji') {
        Row()
          .width(SENDER_BADGE_SIZE_VP)
          .height(SENDER_BADGE_SIZE_VP)
          .drawModifier(this.painter)
          .hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no');
      }
    }
    .width(SENDER_BADGE_SIZE_VP)
    .height(SENDER_BADGE_SIZE_VP)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .flexShrink(0)
    .accessibilityLevel('no')
    .visibility(this.badgeKind !== '' ? Visibility.Visible : Visibility.None);
  }
}
