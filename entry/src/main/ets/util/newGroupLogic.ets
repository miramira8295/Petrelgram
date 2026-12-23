import { requestOutcomeUncertain } from './tdRequestTimeout';
import { TdObject } from '../tdkit/TdTypes';
import { str } from './strings';

export type CreateChatKind = 'group' | 'channel';
export type CreateStep = 'picker' | 'profile';
export type CreatePickerMode = 'create' | 'adjust';

export const CHANNEL_INITIAL_INVITE_MAX: number = 100;
export const CREATE_TITLE_MAX_LENGTH: number = 128;
export const CHANNEL_BIO_MAX_LENGTH: number = 255;

export interface NewBasicGroupResult {
  chatId: number;
  failedUserIds: number[];
}

export interface ParsedChannelInviteResult {
  valid: boolean;
  failedUserIds: number[];
}

export interface CreateSubmitCheck {
  kind: CreateChatKind;
  title: string;
  bio: string;
  selectedCount: number;
  basicGroupMaxSelectable: number;
  creating: boolean;
  openingCreatedChat: boolean;
  creationOutcomeUnknown: boolean;
  createdChatId: number;
}

export function parseNewBasicGroupResult(result: TdObject): NewBasicGroupResult {
  // Current TDLib returns createdBasicGroupChat rather than chat. Keep the
  // legacy `id` fallback for older native bridges that flattened the result.
  const chatId = (result['chat_id'] as number | undefined) ??
    ((result['id'] as number | undefined) ?? 0);
  const failed = result['failed_to_add_members'] as TdObject | undefined;
  const entries = failed !== undefined
    ? ((failed['failed_to_add_members'] as TdObject[] | undefined) ?? []) : [];
  const failedUserIds: number[] = [];
  for (const entry of entries) {
    const userId = (entry['user_id'] as number | undefined) ?? 0;
    if (userId > 0 && failedUserIds.indexOf(userId) < 0) {
      failedUserIds.push(userId);
    }
  }
  return { chatId, failedUserIds };
}

export function parseChannelInviteResult(
  result: TdObject, requestedIds: number[]
): ParsedChannelInviteResult {
  const type = (result['@type'] as string | undefined) ?? '';
  if (type === 'ok') {
    return { valid: true, failedUserIds: [] };
  }
  const direct = result['failed_to_add_members'];
  let entries: TdObject[] | null = null;
  if (Array.isArray(direct)) {
    entries = direct as TdObject[];
  } else if (direct !== undefined && direct !== null) {
    const nested = (direct as TdObject)['failed_to_add_members'];
    if (Array.isArray(nested)) {
      entries = nested as TdObject[];
    }
  }
  if (type !== 'failedToAddMembers' && entries === null) {
    // 未知/畸形回包不能静默当成全部成功。
    return { valid: false, failedUserIds: [] };
  }
  const failedIds: number[] = [];
  if (entries !== null) {
    for (const entry of entries) {
      const userId = (entry['user_id'] as number | undefined) ?? 0;
      if (userId > 0 && requestedIds.indexOf(userId) >= 0 && failedIds.indexOf(userId) < 0) {
        failedIds.push(userId);
      }
    }
  }
  return { valid: true, failedUserIds: failedIds };
}

export function parseFailedToAddMemberIds(result: TdObject, requestedIds: number[]): number[] {
  return parseChannelInviteResult(result, requestedIds).failedUserIds;
}

export function normalizeInitialCreateKind(rawKind: string | undefined): CreateChatKind {
  return rawKind === 'channel' ? 'channel' : 'group';
}

export function initialCreateStepForKind(kind: CreateChatKind): CreateStep {
  // UED 推荐流程：群组先选人，频道先起名。
  return kind === 'channel' ? 'profile' : 'picker';
}

export function newGroupTitleError(rawTitle: string): string {
  const title = rawTitle.trim();
  if (title === '') { return str('new_group_name_required'); }
  if (title.length > CREATE_TITLE_MAX_LENGTH) { return str('new_group_name_too_long'); }
  return '';
}

export function createTitleError(rawTitle: string, kind: CreateChatKind): string {
  const title = rawTitle.trim();
  if (title === '') {
    return kind === 'channel' ? str('ng_channel_name_required') : str('new_group_name_required');
  }
  if (title.length > CREATE_TITLE_MAX_LENGTH) {
    return kind === 'channel' ? str('ng_channel_name_too_long') : str('new_group_name_too_long');
  }
  return '';
}

export function createBioError(rawBio: string): string {
  return rawBio.trim().length > CHANNEL_BIO_MAX_LENGTH ? str('ng_channel_bio_too_long') : '';
}

export function maxSelectableBasicGroupMembers(groupSizeMax: number): number {
  // The current account is also a group member, while user_ids only contains
  // the other people selected on this page.
  return Math.max(1, groupSizeMax - 1);
}

export function channelInviteOverflowCount(selectedCount: number): number {
  return Math.max(0, selectedCount - CHANNEL_INITIAL_INVITE_MAX);
}

export function activeSelectionLimit(
  kind: CreateChatKind, basicGroupMaxSelectable: number,
  isAddMode: boolean, inviteMaxSelectable: number
): number {
  if (isAddMode) {
    return Math.max(0, inviteMaxSelectable);
  }
  return kind === 'channel' ? CHANNEL_INITIAL_INVITE_MAX : Math.max(1, basicGroupMaxSelectable);
}

export function canProceedFromPicker(
  kind: CreateChatKind, pickerMode: CreatePickerMode,
  selectedCount: number, maxSelectable: number
): boolean {
  if (kind === 'channel') {
    return selectedCount <= CHANNEL_INITIAL_INVITE_MAX;
  }
  // 群组无论初次选人还是调整模式，至少需要保留 1 名成员才能完成/下一步。
  if (pickerMode === 'adjust') {
    return selectedCount >= 1 && selectedCount <= maxSelectable;
  }
  return selectedCount >= 1 && selectedCount <= maxSelectable;
}

export function canSubmitCreate(check: CreateSubmitCheck): boolean {
  if (check.creating || check.openingCreatedChat || check.creationOutcomeUnknown) {
    return false;
  }
  if (check.createdChatId !== 0) {
    return true;
  }
  if (createTitleError(check.title, check.kind) !== '') {
    return false;
  }
  if (check.kind === 'channel') {
    return createBioError(check.bio) === '' &&
      check.selectedCount <= CHANNEL_INITIAL_INVITE_MAX;
  }
  return check.selectedCount >= 1 && check.selectedCount <= check.basicGroupMaxSelectable;
}

export function matchContactByQuery(
  name: string, statusText: string, username: string | undefined, rawQuery: string
): boolean {
  const value = rawQuery.trim().toLowerCase();
  if (value === '') {
    return true;
  }
  const atPrefixed = value.startsWith('@');
  const bare = value.replace(/^@/, '');
  if (bare === '') {
    return true;
  }
  const cleanUser = (username ?? '').trim().toLowerCase().replace(/^@/, '');
  if (atPrefixed) {
    // @ 开头检索严格按用户名匹配，避免 @brian 误命中显示名为 Brian 但用户名是 @other 的联系人。
    if (cleanUser !== '' && cleanUser.indexOf(bare) >= 0) {
      return true;
    }
    return statusText.toLowerCase().indexOf(value) >= 0;
  }
  if (cleanUser !== '' && cleanUser.indexOf(bare) >= 0) {
    return true;
  }
  if (name.toLowerCase().indexOf(bare) >= 0) {
    return true;
  }
  return statusText.toLowerCase().indexOf(value) >= 0;
}

export function formatPartialFailureNames(names: string[]): string {
  const cleaned = names.map((n: string): string => n.trim()).filter((n: string): boolean => n !== '');
  if (cleaned.length === 0) {
    return '';
  }
  if (cleaned.length <= 2) {
    return cleaned.join('、');
  }
  // 20 套语言均使用「前两人 + 另有 N 人」的剩余人数语义（remaining = total - 2）。
  const remaining: number = cleaned.length - 2;
  return str('ng_and_others', cleaned.slice(0, 2).join('、'), remaining);
}

export function isRateLimitErrorMessage(rawMessage: string): boolean {
  const message = rawMessage.toUpperCase();
  return message.indexOf('FLOOD_WAIT') >= 0 ||
    message.indexOf('TOO_MANY_REQUESTS') >= 0 ||
    message.indexOf('TOO MANY REQUESTS') >= 0 ||
    message.indexOf('PEER_FLOOD') >= 0 ||
    message.indexOf('429') >= 0;
}

export function newGroupCreationOutcomeUncertain(rawMessage: string): boolean {
  // TdClient stops waiting after its local timeout, but TDLib may still have
  // accepted the mutating request. Retrying Create in that state can produce
  // a duplicate group.
  return requestOutcomeUncertain(rawMessage);
}

export function newGroupCreationErrorText(rawMessage: string): string {
  return createErrorText(rawMessage, 'group');
}

export function createErrorText(rawMessage: string, kind: CreateChatKind): string {
  const message = rawMessage.toUpperCase();
  if (isRateLimitErrorMessage(message)) {
    return str('new_group_error_flood');
  }
  if (message.indexOf('CHANNELS_TOO_MUCH') >= 0 || message.indexOf('CHANNELS_ADMIN_PUBLIC_TOO_MUCH') >= 0) {
    return str('ng_channel_error_limit');
  }
  if (message.indexOf('CHAT_ABOUT_TOO_LONG') >= 0) {
    return str('ng_channel_bio_too_long');
  }
  if (message.indexOf('USERS_TOO_MUCH') >= 0 || message.indexOf('GROUP_TOO_LARGE') >= 0) {
    return kind === 'channel' ? str('ng_channel_error_too_many') : str('new_group_error_too_many');
  }
  if (message.indexOf('USER_PRIVACY_RESTRICTED') >= 0 ||
    message.indexOf('USER_NOT_MUTUAL_CONTACT') >= 0 ||
    message.indexOf('USER_CHANNELS_TOO_MUCH') >= 0) {
    return kind === 'channel' ? str('ng_channel_error_privacy') : str('new_group_error_privacy');
  }
  if (message.indexOf('CHAT_TITLE_EMPTY') >= 0 || message.indexOf('TITLE_INVALID') >= 0) {
    return kind === 'channel' ? str('ng_channel_error_bad_name') : str('new_group_error_bad_name');
  }
  if (message.indexOf('NETWORK') >= 0 || message.indexOf('TIMEOUT') >= 0 ||
    message.indexOf('CONNECTION') >= 0) {
    return str('new_group_error_network');
  }
  return kind === 'channel' ? str('ng_channel_error_generic') : str('new_group_error_generic');
}
