import { describe, it, expect } from '@ohos/hypium';
import { TdObject, TdRequest, TdError } from '../main/ets/tdkit/TdTypes';
import { canInviteChatMembers, loadMemberInviteContext, parseMemberInviteResult,
  submitMemberInvites, submitMemberInvitesDetailed } from '../main/ets/util/chatMemberInvite';

class InviteFixture {
  requests: TdRequest[] = [];
  active: boolean = true;
  stopAfter: string = '';
  failMember: boolean = false;
  failMemberTimeout: boolean = false;
  failAdd: boolean = false;
  failAddOnCall: number = 0;
  failAddErrorMessage: string = 'request timeout';
  addCallCount: number = 0;
  allowed: boolean = true;
  basic: boolean = false;
  isChannel: boolean = false;
  memberCount: number = 198;
  existing: number[] = [2];
  async send(req: TdRequest): Promise<TdObject> {
    this.requests.push(req);
    const type = req['@type'];
    if (type === this.stopAfter) { this.active = false; }
    if (type === 'getChat') {
      const groupType: TdObject = { '@type': this.basic ? 'chatTypeBasicGroup' : 'chatTypeSupergroup',
        'basic_group_id': 7, 'supergroup_id': 8 };
      const permissions: TdObject = { 'can_invite_users': this.allowed };
      return { 'title': 'Test', 'type': groupType, 'permissions': permissions };
    }
    if (type === 'getSupergroup' || type === 'getBasicGroup') {
      const status: TdObject = { '@type': this.isChannel ? 'chatMemberStatusCreator' : 'chatMemberStatusMember', 'is_member': true };
      return { 'status': status, 'is_channel': this.isChannel, 'member_count': this.memberCount };
    }
    if (type === 'getMe') { return { 'id': 1 }; }
    if (type === 'getOption') { return { 'value': '200' }; }
    if (type === 'getChatMember') {
      if (this.failMemberTimeout) { throw new TdError(-1, 'request timeout'); }
      if (this.failMember) { throw new TdError(500, 'NETWORK_ERROR'); }
      const sender = req['member_id'] as TdObject;
      const status: TdObject = { '@type': this.existing.indexOf(sender['user_id'] as number) >= 0
        ? 'chatMemberStatusMember' : 'chatMemberStatusLeft' };
      return { 'status': status };
    }
    this.addCallCount++;
    if (this.failAdd || (this.failAddOnCall > 0 && this.addCallCount === this.failAddOnCall)) {
      throw new TdError(-1, this.failAddErrorMessage);
    }
    const failure: TdObject = { 'user_id': 4 };
    return { '@type': 'failedToAddMembers', 'failed_to_add_members': [failure] };
  }
}

async function submit(f: InviteFixture, ids: number[]): Promise<string> {
  try {
    await submitMemberInvites((r: TdRequest, _ms: number): Promise<TdObject> => f.send(r), 99, ids,
      (): boolean => f.active);
    return '';
  } catch (error) { return (error as Error).message; }
}

export default function chatMemberInviteTest(): void {
  describe('ChatMemberInvite', (): void => {
    it('ordinary_members_respect_group_permission_and_channel', 0, (): void => {
      const member: TdObject = { '@type': 'chatMemberStatusMember' };
      const allow: TdObject = { 'can_invite_users': true };
      expect(canInviteChatMembers(member, allow, false)).assertTrue();
      expect(canInviteChatMembers(member, allow, true)).assertFalse();
      expect(canInviteChatMembers(member, undefined, false)).assertFalse();
    });
    it('admin_requires_invite_right_while_creator_can_invite', 0, (): void => {
      const rights: TdObject = { 'can_invite_users': true };
      const admin: TdObject = { '@type': 'chatMemberStatusAdministrator', 'rights': rights };
      expect(canInviteChatMembers(admin, undefined, true)).assertTrue();
      rights['can_invite_users'] = false;
      expect(canInviteChatMembers(admin, undefined, false)).assertFalse();
      const creator: TdObject = { '@type': 'chatMemberStatusCreator', 'is_member': true };
      expect(canInviteChatMembers(creator, undefined, true)).assertTrue();
    });
    it('restricted_and_departed_members_cannot_bypass_permissions', 0, (): void => {
      const own: TdObject = { 'can_invite_users': false };
      const status: TdObject = { '@type': 'chatMemberStatusRestricted', 'is_member': true, 'permissions': own };
      const allow: TdObject = { 'can_invite_users': true };
      expect(canInviteChatMembers(status, allow, false)).assertFalse();
      own['can_invite_users'] = true;
      expect(canInviteChatMembers(status, allow, false)).assertTrue();
      status['is_member'] = false;
      expect(canInviteChatMembers(status, allow, false)).assertFalse();
    });
    it('partial_result_preserves_only_actual_failures', 0, (): void => {
      const failure: TdObject = { 'user_id': 4 };
      const unrelated: TdObject = { 'user_id': 100 };
      const result: TdObject = { '@type': 'failedToAddMembers', 'failed_to_add_members': [failure, failure, unrelated] };
      const parsed = parseMemberInviteResult(result, [3, 4], [2]);
      expect(parsed.addedUserIds.join(',')).assertEqual('3');
      expect(parsed.failedUserIds.join(',')).assertEqual('4');
      expect(parsed.existingUserIds.join(',')).assertEqual('2');
    });
    it('unknown_response_does_not_report_success', 0, (): void => {
      let message = '';
      const result: TdObject = { '@type': 'unexpected' };
      try { parseMemberInviteResult(result, [3], []); } catch (error) { message = (error as Error).message; }
      expect(message).assertEqual('INVITE_RESULT_UNKNOWN');
    });
    it('submit_removes_self_duplicates_and_existing_members', 0, async (): Promise<void> => {
      const f = new InviteFixture();
      expect(await submit(f, [1, 2, 3, 3, 4])).assertEqual('');
      const adds = f.requests.filter((r: TdRequest): boolean => r['@type'] === 'addChatMembers');
      expect(adds.length).assertEqual(1);
      expect((adds[0]['user_ids'] as number[]).join(',')).assertEqual('3,4');
      expect(adds[0]['chat_id']).assertEqual(99);
    });
    it('permission_revocation_stops_submission', 0, async (): Promise<void> => {
      const f = new InviteFixture(); f.allowed = false;
      expect(await submit(f, [3])).assertEqual('CHAT_ADMIN_REQUIRED');
      expect(f.requests.length).assertEqual(2);
    });
    it('session_change_after_lookup_prevents_add', 0, async (): Promise<void> => {
      const f = new InviteFixture(); f.stopAfter = 'getChatMember';
      expect(await submit(f, [3])).assertEqual('INVITE_SESSION_CHANGED');
      expect(f.requests.some((r: TdRequest): boolean => r['@type'] === 'addChatMembers')).assertFalse();
    });
    it('network_error_in_member_lookup_does_not_add', 0, async (): Promise<void> => {
      const f = new InviteFixture(); f.failMember = true;
      expect(await submit(f, [3])).assertEqual('NETWORK_ERROR');
      expect(f.requests.some((r: TdRequest): boolean => r['@type'] === 'addChatMembers')).assertFalse();
    });
    it('basic_group_capacity_accounts_for_existing_members', 0, async (): Promise<void> => {
      const f = new InviteFixture(); f.basic = true;
      const context = await loadMemberInviteContext((r: TdRequest, _ms: number): Promise<TdObject> => f.send(r),
        99, (): boolean => f.active);
      expect(context.maxSelectable).assertEqual(2);
      expect(await submit(f, [3, 4, 5])).assertEqual('USERS_TOO_MUCH');
    });
    it('timeout_is_propagated_without_retry', 0, async (): Promise<void> => {
      const f = new InviteFixture(); f.failAdd = true;
      expect(await submit(f, [3])).assertEqual('request timeout');
      expect(f.requests.filter((r: TdRequest): boolean => r['@type'] === 'addChatMembers').length).assertEqual(1);
    });
    it('already_present_selection_skips_mutation', 0, async (): Promise<void> => {
      const f = new InviteFixture();
      expect(await submit(f, [1, 2])).assertEqual('');
      expect(f.requests.some((r: TdRequest): boolean => r['@type'] === 'addChatMembers')).assertFalse();
    });
    it('basic_group_multi_invite_loops_addChatMember', 0, async (): Promise<void> => {
      const f = new InviteFixture();
      f.basic = true;
      const result = await submitMemberInvites(
        (r: TdRequest, _ms: number): Promise<TdObject> => f.send(r),
        -123, [3, 4], (): boolean => f.active
      );
      const singles = f.requests.filter((r: TdRequest): boolean => r['@type'] === 'addChatMember');
      expect(singles.length).assertEqual(2);
      expect(singles[0]['forward_limit']).assertEqual(0);
      expect(singles[1]['forward_limit']).assertEqual(0);
      expect(f.requests.some((r: TdRequest): boolean => r['@type'] === 'addChatMembers')).assertFalse();
      expect(result.addedUserIds.join(',')).assertEqual('3');
      expect(result.failedUserIds.join(',')).assertEqual('4');
    });
    it('basic_group_single_user_uses_addChatMember_no_history', 0, async (): Promise<void> => {
      const f = new InviteFixture();
      f.basic = true;
      const result = await submitMemberInvites(
        (r: TdRequest, _ms: number): Promise<TdObject> => f.send(r),
        -123, [3], (): boolean => f.active
      );
      const singles = f.requests.filter((r: TdRequest): boolean => r['@type'] === 'addChatMember');
      expect(singles.length).assertEqual(1);
      expect(singles[0]['forward_limit']).assertEqual(0);
      expect(result.addedUserIds.join(',')).assertEqual('3');
    });
    it('supergroup_chunks_at_20_members', 0, async (): Promise<void> => {
      const f = new InviteFixture();
      const ids: number[] = [];
      for (let i = 10; i < 31; i++) { ids.push(i); }
      await submitMemberInvites(
        (r: TdRequest, _ms: number): Promise<TdObject> => f.send(r),
        -100123, ids, (): boolean => f.active
      );
      const adds = f.requests.filter((r: TdRequest): boolean => r['@type'] === 'addChatMembers');
      expect(adds.length).assertEqual(2);
      expect((adds[0]['user_ids'] as number[]).length).assertEqual(20);
      expect((adds[1]['user_ids'] as number[]).length).assertEqual(1);
    });
    it('channel_over_200_blocks_direct_add', 0, async (): Promise<void> => {
      const f = new InviteFixture();
      f.isChannel = true;
      f.memberCount = 250;
      const ctx = await loadMemberInviteContext(
        (r: TdRequest, _ms: number): Promise<TdObject> => f.send(r),
        -100999, (): boolean => f.active
      );
      expect(ctx.channelDirectAddBlocked).assertTrue();
      expect(ctx.canManageInviteLinks).assertTrue();
      expect(ctx.maxSelectable).assertEqual(0);
      expect(await submit(f, [3])).assertEqual('CHANNEL_DIRECT_ADD_LIMIT');
    });
    it('detailed_preflight_timeout_does_not_mutate_and_reports_preflight_stage', 0, async (): Promise<void> => {
      const f = new InviteFixture();
      f.failMemberTimeout = true;
      const res = await submitMemberInvitesDetailed(
        (r: TdRequest, _ms: number): Promise<TdObject> => f.send(r),
        -100123, [10, 11], (): boolean => f.active
      );
      expect(res.stage).assertEqual('preflight');
      expect(res.isTimeout).assertTrue();
      expect(res.addedUserIds.length).assertEqual(0);
      expect(res.uncertainUserIds.length).assertEqual(0);
      expect(res.notAttemptedUserIds.join(',')).assertEqual('10,11');
      expect(f.requests.some((r: TdRequest): boolean => r['@type'] === 'addChatMembers')).assertFalse();
    });
    it('detailed_batch2_error_preserves_batch1_successes_and_remaining', 0, async (): Promise<void> => {
      const f = new InviteFixture();
      f.failAddOnCall = 2;
      f.failAddErrorMessage = 'CHAT_ADMIN_REQUIRED';
      const ids: number[] = [];
      for (let i = 10; i < 31; i++) { ids.push(i); }
      const res = await submitMemberInvitesDetailed(
        (r: TdRequest, _ms: number): Promise<TdObject> => f.send(r),
        -100123, ids, (): boolean => f.active
      );
      expect(res.stage).assertEqual('invite');
      expect(res.isTimeout).assertFalse();
      expect(res.errorMessage).assertEqual('CHAT_ADMIN_REQUIRED');
      expect(res.addedUserIds.length).assertEqual(20);
      expect(res.uncertainUserIds.length).assertEqual(0);
      expect(res.notAttemptedUserIds.length).assertEqual(1);
      expect(res.notAttemptedUserIds[0]).assertEqual(30);
    });
    it('detailed_batch2_timeout_separates_added_uncertain_and_not_attempted', 0, async (): Promise<void> => {
      const f = new InviteFixture();
      f.failAddOnCall = 2;
      f.failAddErrorMessage = 'request timeout';
      const ids: number[] = [];
      for (let i = 10; i < 52; i++) { ids.push(i); }
      const res = await submitMemberInvitesDetailed(
        (r: TdRequest, _ms: number): Promise<TdObject> => f.send(r),
        -100123, ids, (): boolean => f.active
      );
      expect(res.stage).assertEqual('invite');
      expect(res.isTimeout).assertTrue();
      expect(res.addedUserIds.length).assertEqual(20);
      expect(res.uncertainUserIds.length).assertEqual(20);
      expect(res.notAttemptedUserIds.length).assertEqual(2);
      expect(res.notAttemptedUserIds.join(',')).assertEqual('50,51');
    });
  });
}
