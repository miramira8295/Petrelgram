import { TdObject } from '../tdkit/TdTypes';
import { ChatKind } from '../store/ChatEntry';
import { AdminRights, adminRightsFromTd, allAdminRights, anyAdminRight, isActiveCreatorStatus } from './adminRights';

export type TelegramTargetPickerMode = 'bot_to_group' | 'bot_to_channel' | 'share_draft' | 'inline_query';

export interface TelegramTargetPickerRequest {
  mode: TelegramTargetPickerMode;
  botUserId?: number;
  botUsername?: string;
  botTitle?: string;
  startParameter?: string;
  requestedRights?: AdminRights | null;
  hasRequestedRights?: boolean;
  draftText?: string;
  query?: string;
  chatTypes?: string[];
}

export function matchesInlineChatTypes(
  kind: ChatKind,
  isBotPrivate: boolean,
  chatTypes: string[]
): boolean {
  if (chatTypes.length === 0) {
    return true;
  }
  if (kind === 'channel') {
    return chatTypes.indexOf('channels') >= 0;
  }
  if (kind === 'basicGroup' || kind === 'supergroup') {
    return chatTypes.indexOf('groups') >= 0;
  }
  if (kind === 'private' || kind === 'secret') {
    if (isBotPrivate) {
      return chatTypes.indexOf('bots') >= 0;
    }
    return chatTypes.indexOf('users') >= 0;
  }
  return false;
}

function isMemberStatus(status: TdObject | undefined): boolean {
  const type: string = (status?.['@type'] as string | undefined) ?? '';
  if (type === 'chatMemberStatusCreator' || type === 'chatMemberStatusRestricted') {
    return status?.['is_member'] !== false;
  }
  return type === 'chatMemberStatusMember' || type === 'chatMemberStatusAdministrator';
}

export function canAddBotToGroupByStatus(
  status: TdObject | undefined,
  permissions: TdObject | undefined,
  isPublicSupergroup: boolean,
  requireAdmin: boolean
): boolean {
  if (!isMemberStatus(status)) {
    return false;
  }
  if (isActiveCreatorStatus(status)) {
    return true;
  }
  const type: string = (status?.['@type'] as string | undefined) ?? '';
  if (type === 'chatMemberStatusAdministrator') {
    const rights: AdminRights = adminRightsFromTd(status?.['rights'] as TdObject | undefined);
    if (requireAdmin) {
      return rights.promoteMembers;
    }
    if (isPublicSupergroup) {
      return rights.inviteUsers || rights.promoteMembers;
    }
    return rights.inviteUsers;
  }
  if (requireAdmin || isPublicSupergroup) {
    return false;
  }
  if (permissions?.['can_invite_users'] !== true) {
    return false;
  }
  if (type === 'chatMemberStatusRestricted') {
    const own: TdObject | undefined = status?.['permissions'] as TdObject | undefined;
    return own?.['can_invite_users'] === true;
  }
  return type === 'chatMemberStatusMember';
}

export function canAddBotToChannelByStatus(status: TdObject | undefined): boolean {
  if (isActiveCreatorStatus(status)) {
    return true;
  }
  const type: string = (status?.['@type'] as string | undefined) ?? '';
  if (type !== 'chatMemberStatusAdministrator') {
    return false;
  }
  const rights: AdminRights = adminRightsFromTd(status?.['rights'] as TdObject | undefined);
  return rights.promoteMembers;
}

export function mergeRequestedAdminRights(
  existing: AdminRights | null,
  requested: AdminRights | null,
  isChannel: boolean
): AdminRights {
  const base: AdminRights = existing ?? allAdminRights(false);
  const req: AdminRights = requested ?? allAdminRights(false);
  const merged: AdminRights = {
    manageChat: base.manageChat || req.manageChat || true,
    changeInfo: base.changeInfo || req.changeInfo,
    postMessages: base.postMessages || req.postMessages,
    editMessages: base.editMessages || req.editMessages,
    deleteMessages: base.deleteMessages || req.deleteMessages,
    inviteUsers: base.inviteUsers || req.inviteUsers,
    restrictMembers: base.restrictMembers || req.restrictMembers,
    pinMessages: base.pinMessages || req.pinMessages,
    manageTopics: base.manageTopics || req.manageTopics,
    promoteMembers: base.promoteMembers || req.promoteMembers,
    manageVideoChats: base.manageVideoChats || req.manageVideoChats,
    postStories: base.postStories || req.postStories,
    editStories: base.editStories || req.editStories,
    deleteStories: base.deleteStories || req.deleteStories,
    manageDirectMessages: base.manageDirectMessages || req.manageDirectMessages,
    manageTags: base.manageTags || req.manageTags,
    sendWelcomeMessages: base.sendWelcomeMessages || req.sendWelcomeMessages,
    isAnonymous: base.isAnonymous || req.isAnonymous
  };
  if (isChannel && !anyAdminRight(merged)) {
    merged.postMessages = true;
  }
  return merged;
}

export function adminRightsSummaryKeys(rights: AdminRights, isChannel: boolean): string[] {
  const keys: string[] = [];
  if (rights.changeInfo) { keys.push('ga_change_info'); }
  if (isChannel && rights.postMessages) { keys.push('mm_post_messages'); }
  if (isChannel && rights.editMessages) { keys.push('mm_edit_messages'); }
  if (rights.deleteMessages) { keys.push('mm_right_delete_messages'); }
  if (rights.restrictMembers) { keys.push(isChannel ? 'ga_channel_ban_subscribers' : 'mm_right_restrict'); }
  if (isChannel && rights.manageDirectMessages) { keys.push('ga_channel_manage_dm'); }
  if (rights.inviteUsers) { keys.push('mm_right_invite'); }
  if (!isChannel && rights.pinMessages) { keys.push('ga_pin_messages'); }
  if (!isChannel && rights.manageTopics) { keys.push('ga_manage_topics'); }
  if (!isChannel && rights.manageTags) { keys.push('ga_manage_tags'); }
  if (!isChannel && rights.sendWelcomeMessages) { keys.push('ga_send_welcome_messages'); }
  if (rights.postStories) { keys.push('mm_story_post'); }
  if (rights.editStories) { keys.push('mm_story_edit'); }
  if (rights.deleteStories) { keys.push('mm_story_delete'); }
  if (rights.manageVideoChats) { keys.push('mm_manage_calls'); }
  if (!isChannel && rights.isAnonymous) { keys.push('mm_anonymous'); }
  if (rights.promoteMembers) { keys.push('mm_add_admins'); }
  return keys;
}

export function formatInlineDraft(botUsername: string, query: string): string {
  const clean: string = botUsername.trim().replace(/^@+/, '');
  if (clean === '') {
    return query;
  }
  return query === '' ? `@${clean} ` : `@${clean} ${query}`;
}
