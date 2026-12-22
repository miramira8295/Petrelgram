import { describe, it, expect } from '@ohos/hypium';
import {
  canAnimateUnreadNumericFlip,
  foldUnreadBadge,
  hasOtherUnmutedUnread,
  resolveDockChatUnreadCount,
  resolveUnreadFlipUp,
  shouldShowFolderReminderDot,
  UnreadBadgeCounts,
  UnreadBadgeSource
} from '../main/ets/util/unreadBadgeRule';

// issue #155：文件夹角标 = 有未读的会话数（含静音）；有未静音的才蓝。
function src(unread: number, muted: boolean): UnreadBadgeSource { return { unreadCount: unread, muted }; }

export default function unreadBadgeRuleTest(): void {
  describe('unreadBadgeRule', (): void => {
    it('静音的也计入总数，未静音单独数', 0, (): void => {
      const c: UnreadBadgeCounts = foldUnreadBadge([src(3, true), src(0, false), src(1, false), src(5, true)]);
      expect(c.total).assertEqual(3);
      expect(c.unmuted).assertEqual(1);
    });
    it('全静音 → unmuted 0；没有未读 → 全 0', 0, (): void => {
      expect(foldUnreadBadge([src(2, true)]).unmuted).assertEqual(0);
      expect(foldUnreadBadge([src(2, true)]).total).assertEqual(1);
      expect(foldUnreadBadge([]).total).assertEqual(0);
      expect(foldUnreadBadge([src(0, false)]).total).assertEqual(0);
    });
    it('resolveDockChatUnreadCount follows active folder only while viewing chat list', 0, (): void => {
      expect(resolveDockChatUnreadCount(true, 'main', 9, 2)).assertEqual(9);
      expect(resolveDockChatUnreadCount(true, '', 9, 2)).assertEqual(9);
      expect(resolveDockChatUnreadCount(true, 'folder:1', 9, 2)).assertEqual(2);
      expect(resolveDockChatUnreadCount(true, 'folder:1', 9, 0)).assertEqual(0);
      expect(resolveDockChatUnreadCount(false, 'folder:1', 9, 0)).assertEqual(9);
      expect(resolveDockChatUnreadCount(false, 'folder:1', 9, 2)).assertEqual(9);
      expect(resolveDockChatUnreadCount(true, 'folder:1', -3, -1)).assertEqual(0);
    });
    it('hasOtherUnmutedUnread compares session ids with unloaded-tail fallback', 0, (): void => {
      expect(hasOtherUnmutedUnread(0, [], [])).assertFalse();
      expect(hasOtherUnmutedUnread(2, [1, 2], [1, 2])).assertFalse();
      expect(hasOtherUnmutedUnread(2, [1, 2], [1])).assertTrue();
      expect(hasOtherUnmutedUnread(3, [1, 2], [1, 2])).assertTrue();
      expect(hasOtherUnmutedUnread(2, [1, 2], [1, 2, 2])).assertFalse();
    });
    it('shouldShowFolderReminderDot lights only unselected folders with unmuted unread', 0, (): void => {
      expect(shouldShowFolderReminderDot('folder:1', true, 5, true)).assertFalse();
      expect(shouldShowFolderReminderDot('folder:1', false, 5, true)).assertTrue();
      expect(shouldShowFolderReminderDot('folder:1', false, 5, false)).assertFalse();
      expect(shouldShowFolderReminderDot('folder:1', false, 0, true)).assertFalse();
      expect(shouldShowFolderReminderDot('main', true, 5, true)).assertFalse();
      expect(shouldShowFolderReminderDot('main', false, 5, true)).assertTrue();
      expect(shouldShowFolderReminderDot('main', false, 5, false)).assertFalse();
    });
    it('resolveUnreadFlipUp flips up on increase, down on decrease, keeps fallback otherwise', 0, (): void => {
      expect(resolveUnreadFlipUp(3, 16, false)).assertTrue();
      expect(resolveUnreadFlipUp(16, 3, true)).assertFalse();
      expect(resolveUnreadFlipUp(16, 16, false)).assertFalse();
      expect(resolveUnreadFlipUp(0, 5, false)).assertFalse();
      expect(resolveUnreadFlipUp(5, 0, true)).assertTrue();
    });
    it('canAnimateUnreadNumericFlip gates plain positive integers and smooth transitions', 0, (): void => {
      expect(canAnimateUnreadNumericFlip(1, 999, true)).assertTrue();
      expect(canAnimateUnreadNumericFlip(999, 999, true)).assertTrue();
      expect(canAnimateUnreadNumericFlip(0, 999, true)).assertFalse();
      expect(canAnimateUnreadNumericFlip(1000, 999, true)).assertFalse();
      expect(canAnimateUnreadNumericFlip(12, 999, false)).assertFalse();
    });
  });
}
