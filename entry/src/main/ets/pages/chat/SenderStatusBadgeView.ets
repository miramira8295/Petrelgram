import { ensureSenderStatusAsset } from '../../services/SenderStatusFetch';
import { chatEnv } from '../../util/chatEnvMirror';
import {
  EMPTY_SENDER_STATUS_BADGE, SenderStatusBadge, senderStatusBadgeFor, subscribeSenderStatus
} from '../../util/senderStatusChannel';
import { SENDER_BADGE_SIZE_VP } from './DrawnSenderHeader';
import { InlineEmojiColorFilters } from './InlineEmojiColorFilter';

// 传统 / 玻璃材质回退气泡里发送者昵称旁的表情状态或 Premium 星标。
// 仿照 SenderRoleTag 自订阅旁路通道：仅本节点按需更新，复用时在 aboutToReuse
// 同步重挂，关闭时保持单节点 Visibility.None 避免结构重建。
@ComponentV2
export struct SenderStatusBadgeView {
  @Param senderId: number = 0;
  @Param senderIsUser: boolean = true;
  @Param color: ResourceColor = '';
  @Local private badge: SenderStatusBadge = EMPTY_SENDER_STATUS_BADGE;
  private env = chatEnv;
  private colorFilters: InlineEmojiColorFilters = new InlineEmojiColorFilters();
  private boundUserId: number = 0;
  private unsub: (() => void) | null = null;

  private detachChannel(): void {
    if (this.unsub !== null) {
      this.unsub();
      this.unsub = null;
    }
    this.boundUserId = 0;
  }

  private applyBadge(next: SenderStatusBadge): void {
    this.badge = next;
    if (this.env.emojiStatus && next.kind === 'emoji' && next.path === '' && next.fallbackEmoji === '') {
      ensureSenderStatusAsset(next.customEmojiId);
    }
  }

  private attachChannel(): void {
    if (!this.senderIsUser || this.senderId <= 0 || !this.env.emojiStatus) {
      this.detachChannel();
      this.badge = EMPTY_SENDER_STATUS_BADGE;
      return;
    }
    const uid: number = this.senderId;
    if (this.boundUserId !== uid || this.unsub === null) {
      this.detachChannel();
      this.boundUserId = uid;
      this.unsub = subscribeSenderStatus(uid, (next: SenderStatusBadge): void => {
        if (this.boundUserId === uid) {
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

  @Monitor('senderId', 'senderIsUser', 'statusEnabled')
  onSenderChanged(): void {
    this.attachChannel();
  }

  aboutToAppear(): void {
    this.attachChannel();
  }

  aboutToRecycle(): void {
    this.detachChannel();
  }

  aboutToReuse(): void {
    this.attachChannel();
  }

  aboutToDisappear(): void {
    this.detachChannel();
  }

  private imageSource(): string {
    const p: string = this.badge.path;
    return p.startsWith('/') ? `file://${p}` : p;
  }

  build() {
    Row() {
      if (this.env.emojiStatus && this.badge.kind === 'star') {
        SymbolGlyph($r('sys.symbol.star_fill'))
          .fontSize(14)
          .fontColor([this.color]);
      } else if (this.env.emojiStatus && this.badge.kind === 'emoji') {
        if (this.badge.path !== '') {
          Image(this.imageSource())
            .width(SENDER_BADGE_SIZE_VP)
            .height(SENDER_BADGE_SIZE_VP)
            .objectFit(ImageFit.Contain)
            .draggable(false)
            .colorFilter(this.colorFilters.get(this.badge.repaint, this.color, this.env.appearanceEpoch));
        } else if (this.badge.fallbackEmoji !== '') {
          Text(this.badge.fallbackEmoji)
            .fontSize(13)
            .maxLines(1);
        }
      }
    }
    .width(SENDER_BADGE_SIZE_VP)
    .height(SENDER_BADGE_SIZE_VP)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .flexShrink(0)
    .accessibilityLevel('no')
    .visibility(this.env.emojiStatus && this.badge.kind !== ''
      ? Visibility.Visible : Visibility.None);
  }
}
