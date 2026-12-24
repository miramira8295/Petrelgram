import { describe, expect, it } from '@ohos/hypium';
import {
  computePinnedBoundaries, isNarrowChatListWidth, resolveChatRowUnreadBadge,
  resolveContinuousPanelSizing, shouldOmitDuplicatePrivateSender,
  shouldShowChatPreviewThumb, shouldSuppressAvatarCornerBadge
} from '../main/ets/util/chatRowPresentation';

export default function chatRowPresentationTest() {
  describe('chatRowPresentation', () => {
    it('resolves_right_unread_pill_with_unmuted_orange_dot_and_manual_dot', 0, () => {
      // 未静音未读：右侧 B 方案底标 + 右侧橙色提醒点
      const normal = resolveChatRowUnreadBadge(12, 0, false, false, false);
      expect(normal.kind).assertEqual('pill');
      expect(normal.label).assertEqual('12');
      expect(normal.showRightAlertDot).assertTrue();
      expect(normal.showMention).assertFalse();
      expect(normal.muted).assertFalse();
      expect(normal.pillMinHeightVp).assertEqual(20);
      expect(normal.pillRadiusVp).assertEqual(10);
      expect(normal.mentionGapVp).assertEqual(6);

      // 静音未读 + 提及：右侧独立 @ + 灰底数字，不显示橙色提醒点
      const largeMutedMention = resolveChatRowUnreadBadge(1200, 2, false, true, true);
      expect(largeMutedMention.kind).assertEqual('pill');
      expect(largeMutedMention.label).assertEqual('1.2K');
      expect(largeMutedMention.showRightAlertDot).assertFalse();
      expect(largeMutedMention.showMention).assertTrue();
      expect(largeMutedMention.muted).assertTrue();
      expect(largeMutedMention.mentionGapVp).assertEqual(4);

      // 仅提及且无未读
      const mentionOnly = resolveChatRowUnreadBadge(0, 1, false, false, false);
      expect(mentionOnly.kind).assertEqual('none');
      expect(mentionOnly.showRightAlertDot).assertFalse();
      expect(mentionOnly.showMention).assertTrue();

      // 手动未读（未静音）：单个 7vp 橙点，不重复叠加第二个橙点
      const manualUnmuted = resolveChatRowUnreadBadge(0, 0, true, false, false);
      expect(manualUnmuted.kind).assertEqual('dot');
      expect(manualUnmuted.showRightAlertDot).assertFalse();
      expect(manualUnmuted.muted).assertFalse();

      // 手动未读（静音）：单个 7vp 灰点
      const manualMuted = resolveChatRowUnreadBadge(0, 0, true, true, false);
      expect(manualMuted.kind).assertEqual('dot');
      expect(manualMuted.showRightAlertDot).assertFalse();
      expect(manualMuted.muted).assertTrue();

      // 已读：无提醒
      const readRow = resolveChatRowUnreadBadge(0, 0, false, false, false);
      expect(readRow.kind).assertEqual('none');
      expect(readRow.showRightAlertDot).assertFalse();
      expect(readRow.showMention).assertFalse();
    });

    it('computes_continuous_panel_sizing_for_regular_and_narrow_widths', 0, () => {
      expect(isNarrowChatListWidth(320)).assertTrue();
      expect(isNarrowChatListWidth(402)).assertFalse();

      const regular = resolveContinuousPanelSizing(true, false, 48);
      expect(regular.sidePadVp).assertEqual(17);
      expect(regular.avatarGapVp).assertEqual(14);
      expect(regular.titleFontFp).assertEqual(16);
      expect(regular.previewFontFp).assertEqual(14);
      expect(regular.folderTagMaxWidthVp).assertEqual(58);
      expect(regular.dividerStartVp).assertEqual(79);

      const narrow = resolveContinuousPanelSizing(true, true, 48);
      expect(narrow.sidePadVp).assertEqual(12);
      expect(narrow.avatarGapVp).assertEqual(10);
      expect(narrow.folderTagMaxWidthVp).assertEqual(36);
      expect(narrow.dividerStartVp).assertEqual(70);
    });

    it('suppresses_preview_thumb_for_drafts_and_typing_and_dedups_private_sender', 0, () => {
      expect(shouldShowChatPreviewThumb(true, '', '', 'data:image/jpeg;base64,abc')).assertTrue();
      expect(shouldShowChatPreviewThumb(true, '草稿内容', '', 'data:image/jpeg;base64,abc')).assertFalse();
      expect(shouldShowChatPreviewThumb(true, '', '正在输入', 'data:image/jpeg;base64,abc')).assertFalse();
      expect(shouldShowChatPreviewThumb(false, '', '', 'data:image/jpeg;base64,abc')).assertFalse();

      expect(shouldOmitDuplicatePrivateSender('private', '林夏', '林夏')).assertTrue();
      expect(shouldOmitDuplicatePrivateSender('secret', '许之遥', '许之遥')).assertTrue();
      expect(shouldOmitDuplicatePrivateSender('basicGroup', '林夏', '林夏')).assertFalse();
      expect(shouldOmitDuplicatePrivateSender('private', '你', '林夏')).assertFalse();
    });

    it('marks_only_last_pinned_row_before_unpinned_and_suppresses_forum_corner_overlap', 0, () => {
      expect(computePinnedBoundaries([false, false]).join(',')).assertEqual('false,false');
      expect(computePinnedBoundaries([true, false, false]).join(',')).assertEqual('true,false,false');
      expect(computePinnedBoundaries([true, true, false]).join(',')).assertEqual('false,true,false');
      expect(computePinnedBoundaries([true, true]).join(',')).assertEqual('false,false');

      expect(shouldSuppressAvatarCornerBadge(true, 'main', 3)).assertTrue();
      expect(shouldSuppressAvatarCornerBadge(false, 'main', 3)).assertFalse();
      expect(shouldSuppressAvatarCornerBadge(true, 'archive', 3)).assertFalse();
      expect(shouldSuppressAvatarCornerBadge(true, 'main', 0)).assertFalse();
    });
  });
}
