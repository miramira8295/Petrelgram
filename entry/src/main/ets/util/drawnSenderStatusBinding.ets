import {
  SenderBadgeKind, SenderStatusBadge, senderStatusKindFor, subscribeSenderStatus
} from './senderStatusChannel';

// 仅追踪「占位形态」（'' | 'star' | 'emoji'），用于驱动自绘昵称头部的槽位预留。
// 自定义表情位图下载完成不会改变 kind，因此绝不会在滑动中触发文本重排。
export class DrawnSenderStatusBinding {
  private userId: number = 0;
  private kind: SenderBadgeKind = '';
  private unsub: (() => void) | null = null;

  attach(userId: number, changed: (kind: SenderBadgeKind) => void): SenderBadgeKind {
    if (userId <= 0) {
      this.detach();
      return '';
    }
    if (this.userId !== userId || this.unsub === null) {
      this.detach();
      this.userId = userId;
      this.kind = senderStatusKindFor(userId);
      this.unsub = subscribeSenderStatus(userId, (badge: SenderStatusBadge): void => {
        if (this.userId === userId && this.kind !== badge.kind) {
          this.kind = badge.kind;
          changed(badge.kind);
        }
      });
    } else {
      this.kind = senderStatusKindFor(userId);
    }
    return this.kind;
  }

  detach(): void {
    if (this.unsub !== null) {
      this.unsub();
      this.unsub = null;
    }
    this.userId = 0;
    this.kind = '';
  }
}
