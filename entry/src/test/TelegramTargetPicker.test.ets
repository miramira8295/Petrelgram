import { describe, expect, it } from '@ohos/hypium';
import { TdObject } from '../main/ets/tdkit/TdTypes';
import { allAdminRights } from '../main/ets/util/adminRights';
import {
  adminRightsSummaryKeys,
  canAddBotToChannelByStatus,
  canAddBotToGroupByStatus,
  formatInlineDraft,
  matchesInlineChatTypes,
  mergeRequestedAdminRights
} from '../main/ets/util/telegramTargetPicker';
import {
  requestChatDraft,
  resetChatDraftChannel,
  subscribeChatDraft
} from '../main/ets/util/chatJumpChannel';

export default function telegramTargetPickerTest() {
  describe('TelegramTargetPicker', () => {
    it('matchesInlineChatTypes filters users bots groups and channels', 0, () => {
      expect(matchesInlineChatTypes('private', false, [])).assertTrue();
      expect(matchesInlineChatTypes('private', false, ['users'])).assertTrue();
      expect(matchesInlineChatTypes('private', true, ['users'])).assertFalse();
      expect(matchesInlineChatTypes('private', true, ['bots'])).assertTrue();
      expect(matchesInlineChatTypes('basicGroup', false, ['groups'])).assertTrue();
      expect(matchesInlineChatTypes('supergroup', false, ['groups'])).assertTrue();
      expect(matchesInlineChatTypes('channel', false, ['groups'])).assertFalse();
      expect(matchesInlineChatTypes('channel', false, ['channels'])).assertTrue();
    });

    it('group and channel eligibility respects creator admin and invite rules', 0, () => {
      const creator: TdObject = { '@type': 'chatMemberStatusCreator', 'is_member': true };
      const member: TdObject = { '@type': 'chatMemberStatusMember' };
      const left: TdObject = { '@type': 'chatMemberStatusLeft' };
      const adminPromote: TdObject = {
        '@type': 'chatMemberStatusAdministrator',
        'rights': { 'can_promote_members': true, 'can_invite_users': false } as TdObject
      };
      const adminInviteOnly: TdObject = {
        '@type': 'chatMemberStatusAdministrator',
        'rights': { 'can_promote_members': false, 'can_invite_users': true } as TdObject
      };
      const invitePerm: TdObject = { 'can_invite_users': true };

      expect(canAddBotToGroupByStatus(creator, undefined, true, true)).assertTrue();
      expect(canAddBotToGroupByStatus(member, invitePerm, false, false)).assertTrue();
      expect(canAddBotToGroupByStatus(member, invitePerm, true, false)).assertFalse();
      expect(canAddBotToGroupByStatus(member, invitePerm, false, true)).assertFalse();
      expect(canAddBotToGroupByStatus(adminInviteOnly, undefined, false, false)).assertTrue();
      expect(canAddBotToGroupByStatus(adminInviteOnly, undefined, false, true)).assertFalse();
      expect(canAddBotToGroupByStatus(adminPromote, undefined, true, true)).assertTrue();
      expect(canAddBotToGroupByStatus(left, invitePerm, false, false)).assertFalse();

      expect(canAddBotToChannelByStatus(creator)).assertTrue();
      expect(canAddBotToChannelByStatus(adminPromote)).assertTrue();
      expect(canAddBotToChannelByStatus(adminInviteOnly)).assertFalse();
      expect(canAddBotToChannelByStatus(member)).assertFalse();
    });

    it('mergeRequestedAdminRights preserves existing rights and defaults channel postMessages', 0, () => {
      const existing = allAdminRights(false);
      existing.deleteMessages = true;
      const requested = allAdminRights(false);
      requested.postMessages = true;
      const merged = mergeRequestedAdminRights(existing, requested, true);
      expect(merged.deleteMessages).assertTrue();
      expect(merged.postMessages).assertTrue();
      expect(merged.manageChat).assertTrue();

      const emptyChannel = mergeRequestedAdminRights(null, null, true);
      expect(emptyChannel.postMessages).assertTrue();
      expect(emptyChannel.manageChat).assertTrue();

      const keys = adminRightsSummaryKeys(merged, true);
      expect(keys.indexOf('mm_post_messages') >= 0).assertTrue();
      expect(keys.indexOf('mm_right_delete_messages') >= 0).assertTrue();
      expect(keys.indexOf('ga_pin_messages') < 0).assertTrue();
    });

    it('formatInlineDraft normalizes leading @ prefix', 0, () => {
      expect(formatInlineDraft('@mybot', 'hello')).assertEqual('@mybot hello');
      expect(formatInlineDraft('mybot', '')).assertEqual('@mybot ');
    });

    it('chatJumpChannel draft handoff isolates chat and scope', 0, () => {
      resetChatDraftChannel();
      const got: string[] = [];
      const offMain = subscribeChatDraft(77, (t: string): void => { got.push(`main:${t}`); }, 'chat');
      const offForum = subscribeChatDraft(77, (t: string): void => { got.push(`forum:${t}`); }, 'forum:9');
      requestChatDraft(77, '/login 123', 'chat');
      requestChatDraft(77, '', 'chat');
      offMain();
      requestChatDraft(77, 'ignored', 'chat');
      requestChatDraft(77, 'topic_ok', 'forum:9');
      offForum();
      expect(got.join('|')).assertEqual('main:/login 123|forum:topic_ok');
      resetChatDraftChannel();
    });
  });
}
