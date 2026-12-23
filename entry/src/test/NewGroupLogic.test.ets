import { describe, it, expect } from '@ohos/hypium';
import { TdObject } from '../main/ets/tdkit/TdTypes';
import {
  CHANNEL_INITIAL_INVITE_MAX, activeSelectionLimit, canProceedFromPicker, canSubmitCreate,
  channelInviteOverflowCount, createBioError, createErrorText, createTitleError,
  formatPartialFailureNames, initialCreateStepForKind, isRateLimitErrorMessage,
  matchContactByQuery, maxSelectableBasicGroupMembers, newGroupCreationErrorText,
  newGroupCreationOutcomeUncertain, newGroupTitleError, normalizeInitialCreateKind,
  parseChannelInviteResult, parseFailedToAddMemberIds, parseNewBasicGroupResult
} from '../main/ets/util/newGroupLogic';
import {
  CHAT_CREATE_NOTICE_DEFAULT_HEIGHT, chatChromeHeight
} from '../main/ets/util/ChatChromeGeometry';
import {
  clearAllCreateResultNotices, dismissCreateResultNotice, getCreateResultNotice,
  publishCreateResultNotice, subscribeCreateResultNotice
} from '../main/ets/util/createResultNoticeChannel';

export default function newGroupLogicTest() {
  describe('NewGroupLogic', (): void => {
    it('parses_current_tdlib_result_and_failed_members', 0, (): void => {
      const firstFailure: TdObject = { 'user_id': 11, 'error': { '@type': 'error' } as TdObject };
      const duplicateFailure: TdObject = { 'user_id': 11 };
      const secondFailure: TdObject = { 'user_id': 22 };
      const failed: TdObject = {
        'failed_to_add_members': [firstFailure, duplicateFailure, secondFailure]
      };
      const result: TdObject = {
        '@type': 'createdBasicGroupChat',
        'chat_id': 987,
        'failed_to_add_members': failed
      };

      const parsed = parseNewBasicGroupResult(result);
      expect(parsed.chatId).assertEqual(987);
      expect(parsed.failedUserIds.length).assertEqual(2);
      expect(parsed.failedUserIds[0]).assertEqual(11);
      expect(parsed.failedUserIds[1]).assertEqual(22);
    });

    it('keeps_legacy_flattened_chat_id_compatible', 0, (): void => {
      const result: TdObject = { 'id': 123 };
      expect(parseNewBasicGroupResult(result).chatId).assertEqual(123);
    });

    it('validates_title_and_member_limit', 0, (): void => {
      expect(newGroupTitleError('   ')).assertEqual('new_group_name_required');
      expect(newGroupTitleError('测试群组')).assertEqual('');
      expect(newGroupTitleError('a'.repeat(129))).assertEqual('new_group_name_too_long');
      expect(maxSelectableBasicGroupMembers(200)).assertEqual(199);
      expect(maxSelectableBasicGroupMembers(0)).assertEqual(1);
    });

    it('maps_creation_errors_to_actionable_copy', 0, (): void => {
      expect(newGroupCreationErrorText('FLOOD_WAIT_20')).assertEqual('new_group_error_flood');
      expect(newGroupCreationErrorText('USERS_TOO_MUCH'))
        .assertEqual('new_group_error_too_many');
      expect(newGroupCreationErrorText('NETWORK_ERROR'))
        .assertEqual('new_group_error_network');
      expect(newGroupCreationOutcomeUncertain('request timeout')).assertTrue();
      expect(newGroupCreationOutcomeUncertain('NETWORK_ERROR')).assertFalse();
    });

    it('recommended_flow_initial_kind_and_step', 0, (): void => {
      expect(normalizeInitialCreateKind(undefined)).assertEqual('group');
      expect(normalizeInitialCreateKind('group')).assertEqual('group');
      expect(normalizeInitialCreateKind('channel')).assertEqual('channel');
      expect(initialCreateStepForKind('group')).assertEqual('picker');
      expect(initialCreateStepForKind('channel')).assertEqual('profile');
    });

    it('separates_channel_and_group_validation_and_error_copy', 0, (): void => {
      expect(createTitleError('', 'channel')).assertEqual('ng_channel_name_required');
      expect(createTitleError('a'.repeat(129), 'channel')).assertEqual('ng_channel_name_too_long');
      expect(createBioError('a'.repeat(255))).assertEqual('');
      expect(createBioError('a'.repeat(256))).assertEqual('ng_channel_bio_too_long');
      expect(createErrorText('CHANNELS_TOO_MUCH', 'channel')).assertEqual('ng_channel_error_limit');
      expect(createErrorText('CHAT_ABOUT_TOO_LONG', 'channel')).assertEqual('ng_channel_bio_too_long');
      expect(createErrorText('USER_NOT_MUTUAL_CONTACT', 'channel')).assertEqual('ng_channel_error_privacy');
      expect(createErrorText('PEER_FLOOD', 'channel')).assertEqual('new_group_error_flood');
      expect(createErrorText('Too Many Requests: retry after 120', 'channel')).assertEqual('new_group_error_flood');
      expect(isRateLimitErrorMessage('Too Many Requests: retry after 120')).assertTrue();
      expect(isRateLimitErrorMessage('429')).assertTrue();
      expect(isRateLimitErrorMessage('NETWORK_ERROR')).assertFalse();
      expect(createErrorText('CHAT_TITLE_EMPTY', 'channel')).assertEqual('ng_channel_error_bad_name');
      expect(createErrorText('UNKNOWN_ERR', 'channel')).assertEqual('ng_channel_error_generic');
    });

    it('enforces_100_channel_limit_without_truncation_and_group_min_one', 0, (): void => {
      expect(CHANNEL_INITIAL_INVITE_MAX).assertEqual(100);
      expect(channelInviteOverflowCount(100)).assertEqual(0);
      expect(channelInviteOverflowCount(101)).assertEqual(1);
      expect(activeSelectionLimit('channel', 199, false, 50)).assertEqual(100);
      expect(activeSelectionLimit('group', 199, false, 50)).assertEqual(199);
      expect(activeSelectionLimit('group', 199, true, 24)).assertEqual(24);

      expect(canProceedFromPicker('group', 'create', 0, 199)).assertFalse();
      expect(canProceedFromPicker('group', 'create', 1, 199)).assertTrue();
      expect(canProceedFromPicker('group', 'adjust', 0, 199)).assertFalse();
      expect(canProceedFromPicker('group', 'adjust', 1, 199)).assertTrue();
      expect(canProceedFromPicker('channel', 'adjust', 0, 100)).assertTrue();
      expect(canProceedFromPicker('channel', 'adjust', 101, 100)).assertFalse();

      // 频道 0 人可创建，101 人禁用创建（不静默截断）
      expect(canSubmitCreate({
        kind: 'channel', title: '海燕快讯', bio: '', selectedCount: 0,
        basicGroupMaxSelectable: 199, creating: false, openingCreatedChat: false,
        creationOutcomeUnknown: false, createdChatId: 0
      })).assertTrue();
      expect(canSubmitCreate({
        kind: 'channel', title: '海燕快讯', bio: '', selectedCount: 101,
        basicGroupMaxSelectable: 199, creating: false, openingCreatedChat: false,
        creationOutcomeUnknown: false, createdChatId: 0
      })).assertFalse();
      // 群组 0 人禁用创建
      expect(canSubmitCreate({
        kind: 'group', title: '看海小队', bio: '', selectedCount: 0,
        basicGroupMaxSelectable: 199, creating: false, openingCreatedChat: false,
        creationOutcomeUnknown: false, createdChatId: 0
      })).assertFalse();
      // 已创建但打开失败时仍允许点击「打开」重试
      expect(canSubmitCreate({
        kind: 'channel', title: '', bio: '', selectedCount: 0,
        basicGroupMaxSelectable: 199, creating: false, openingCreatedChat: false,
        creationOutcomeUnknown: false, createdChatId: -100123
      })).assertTrue();
    });

    it('matches_local_contacts_by_name_username_and_status', 0, (): void => {
      expect(matchContactByQuery('林舟', '最近上线', 'linzhou_dev', '林舟')).assertTrue();
      expect(matchContactByQuery('林舟', '最近上线', 'linzhou_dev', '@linzhou')).assertTrue();
      expect(matchContactByQuery('林舟', '最近上线', 'linzhou_dev', 'linzhou_dev')).assertTrue();
      expect(matchContactByQuery('林舟', '最近上线', undefined, '@missing')).assertFalse();
      expect(matchContactByQuery('林舟', '@public_tag', undefined, '@public')).assertTrue();
      // @ 开头检索严格按用户名匹配，不得误中显示名 Brian 但用户名是 @other_user 的联系人
      expect(matchContactByQuery('Brian', '最近上线', 'other_user', '@brian')).assertFalse();
      expect(matchContactByQuery('Brian', '最近上线', 'brian_real', '@brian')).assertTrue();
    });

    it('parses_channel_add_failures_and_formats_names', 0, (): void => {
      const f1: TdObject = { 'user_id': 7 };
      const f2: TdObject = { 'user_id': 8 };
      const f3: TdObject = { 'user_id': 99 };
      const res: TdObject = { '@type': 'failedToAddMembers', 'failed_to_add_members': [f1, f2, f3] };
      const failed = parseFailedToAddMemberIds(res, [6, 7, 8]);
      expect(failed.join(',')).assertEqual('7,8');
      expect(parseFailedToAddMemberIds({ '@type': 'ok' } as TdObject, [6, 7]).length).assertEqual(0);
      expect(parseChannelInviteResult({ '@type': 'ok' } as TdObject, [6, 7]).valid).assertTrue();
      expect(parseChannelInviteResult({ '@type': 'unexpected' } as TdObject, [6, 7]).valid).assertFalse();
      expect(formatPartialFailureNames(['张三', '李四'])).assertEqual('张三、李四');
      expect(formatPartialFailureNames(['张三', '李四', '王五'])).assertEqual('ng_and_others(张三、李四,1)');
    });

    it('accounts_for_create_notice_height_in_chat_chrome_geometry', 0, (): void => {
      const baseHeight = chatChromeHeight({
        topSafe: 44, searchMode: false, pinnedVisible: false, liveVisible: false
      });
      const withNotice = chatChromeHeight({
        topSafe: 44, searchMode: false, pinnedVisible: false, liveVisible: false,
        createNoticeHeight: CHAT_CREATE_NOTICE_DEFAULT_HEIGHT
      });
      expect(withNotice - baseHeight).assertEqual(CHAT_CREATE_NOTICE_DEFAULT_HEIGHT);
    });

    it('scopes_create_result_notices_by_chat_and_session_epoch', 0, (): void => {
      clearAllCreateResultNotices();
      let events = 0;
      const off = subscribeCreateResultNotice((): void => { events++; });
      publishCreateResultNotice({
        chatId: -100555,
        kind: 'channel_invite_pending',
        isChannel: true,
        failedCount: 0,
        failedNames: [],
        invitedCount: 5,
        sessionEpoch: 2,
        createdAtMs: Date.now()
      });
      expect(events).assertEqual(1);
      expect(getCreateResultNotice(-100555, 2)?.kind).assertEqual('channel_invite_pending');
      expect(getCreateResultNotice(-100555, 3) === null).assertTrue();
      expect(getCreateResultNotice(-100999, 2) === null).assertTrue();

      dismissCreateResultNotice(-100555);
      expect(events).assertEqual(2);
      expect(getCreateResultNotice(-100555, 2) === null).assertTrue();
      off();
    });
  });
}
