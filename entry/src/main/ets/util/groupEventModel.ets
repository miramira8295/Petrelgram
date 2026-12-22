import { TdObject } from '../tdkit/TdTypes';

// 群管理 Batch 2 纯数据模型（事件日志、可用回应、群主转让资格检查）。
// 刻意不依赖 str() / UI 上下文，方便 Hypium 宿主单测直接校验。

export const STANDARD_REACTION_EMOJIS: string[] = [
  '👍', '❤️', '🔥', '👏', '😁', '🤔', '🎉', '🥰', '😮', '😢',
  '👌', '💯', '👎', '🤯', '😱', '🤬', '🤩', '🤮', '💩', '🙏',
  '🤡', '😍', '❤️‍🔥', '🤣', '⚡', '🏆', '💔', '👀', '🤝', '🫡'
];

export type AvailableReactionsMode = 'all' | 'some' | 'none';

export interface AvailableReactionsState {
  mode: AvailableReactionsMode;
  emojis: string[];
  maxReactionCount: number;
  extraReactions?: TdObject[];
}

export function parseAvailableReactionsState(raw: TdObject | undefined): AvailableReactionsState {
  if (raw === undefined) {
    return { mode: 'all', emojis: [], maxReactionCount: 0, extraReactions: [] };
  }
  const type: string = (raw['@type'] as string | undefined) ?? '';
  const maxReactionCount: number = (raw['max_reaction_count'] as number | undefined) ?? 0;
  if (type === 'chatAvailableReactionsSome') {
    const list: TdObject[] = (raw['reactions'] as TdObject[] | undefined) ?? [];
    const emojis: string[] = [];
    const extraReactions: TdObject[] = [];
    for (const item of list) {
      const itemType: string = (item['@type'] as string | undefined) ?? '';
      if (itemType === 'reactionTypeEmoji') {
        const emoji: string = ((item['emoji'] as string | undefined) ?? '').trim();
        if (emoji !== '' && emojis.indexOf(emoji) < 0) {
          emojis.push(emoji);
        }
      } else if (itemType !== '') {
        extraReactions.push(item);
      }
    }
    return {
      mode: (emojis.length > 0 || extraReactions.length > 0) ? 'some' : 'none',
      emojis,
      maxReactionCount,
      extraReactions
    };
  }
  return { mode: 'all', emojis: [], maxReactionCount, extraReactions: [] };
}

export function buildAvailableReactionsTd(
  mode: AvailableReactionsMode, emojis: string[], maxReactionCount: number,
  extraReactions: TdObject[] = []
): TdObject {
  const safeMax: number = maxReactionCount > 0 ? maxReactionCount : 0;
  if (mode === 'all') {
    const out: TdObject = { '@type': 'chatAvailableReactionsAll' };
    out['max_reaction_count'] = safeMax;
    return out;
  }
  const out: TdObject = { '@type': 'chatAvailableReactionsSome' };
  if (mode === 'none' || (emojis.length === 0 && extraReactions.length === 0)) {
    out['reactions'] = [];
  } else {
    const merged: TdObject[] = emojis.map((emoji: string): TdObject => {
      const reaction: TdObject = { '@type': 'reactionTypeEmoji' };
      reaction['emoji'] = emoji;
      return reaction;
    });
    for (const extra of extraReactions) {
      merged.push(extra);
    }
    out['reactions'] = merged;
  }
  out['max_reaction_count'] = safeMax;
  return out;
}

export type TransferEligibilityStatus =
  'ok' | 'password_needed' | 'password_too_fresh' | 'session_too_fresh' | 'unknown';

export interface TransferEligibility {
  status: TransferEligibilityStatus;
  retryAfter: number;
}

export function parseTransferEligibility(raw: TdObject | undefined): TransferEligibility {
  const type: string = (raw?.['@type'] as string | undefined) ?? '';
  const retryAfter: number = (raw?.['retry_after'] as number | undefined) ?? 0;
  if (type === 'canTransferOwnershipResultOk') {
    return { status: 'ok', retryAfter: 0 };
  }
  if (type === 'canTransferOwnershipResultPasswordNeeded') {
    return { status: 'password_needed', retryAfter: 0 };
  }
  if (type === 'canTransferOwnershipResultPasswordTooFresh') {
    return { status: 'password_too_fresh', retryAfter };
  }
  if (type === 'canTransferOwnershipResultSessionTooFresh') {
    return { status: 'session_too_fresh', retryAfter };
  }
  return { status: 'unknown', retryAfter: 0 };
}

export const EVENT_FILTER_ALL: string = 'all';
export const EVENT_FILTER_PERMISSIONS: string = 'permissions';
export const EVENT_FILTER_MEMBERS: string = 'members';
export const EVENT_FILTER_SETTINGS: string = 'settings';
export const EVENT_FILTER_MESSAGES: string = 'messages';
export const EVENT_FILTER_LINKS: string = 'links';
export const EVENT_FILTER_TOPICS: string = 'topics';

export function buildChatEventLogFilters(preset: string): TdObject {
  const all: boolean = preset === EVENT_FILTER_ALL || preset === '';
  const perms: boolean = all || preset === EVENT_FILTER_PERMISSIONS;
  const members: boolean = all || preset === EVENT_FILTER_MEMBERS;
  const settings: boolean = all || preset === EVENT_FILTER_SETTINGS;
  const messages: boolean = all || preset === EVENT_FILTER_MESSAGES;
  const links: boolean = all || preset === EVENT_FILTER_LINKS;
  const topics: boolean = all || preset === EVENT_FILTER_TOPICS;

  const out: TdObject = { '@type': 'chatEventLogFilters' };
  out['message_edits'] = messages;
  out['message_deletions'] = messages;
  out['message_pins'] = messages;
  out['member_joins'] = members;
  out['member_leaves'] = members;
  out['member_invites'] = members;
  out['member_promotions'] = perms || members;
  out['member_restrictions'] = perms || members;
  out['member_tag_changes'] = members || perms;
  out['info_changes'] = settings;
  out['setting_changes'] = settings || perms;
  out['invite_link_changes'] = links || settings;
  out['video_chat_changes'] = settings;
  out['forum_changes'] = topics || settings;
  out['subscription_extensions'] = members;
  return out;
}

export interface ChatEventItem {
  id: string;
  date: number;
  actorUserId: number;
  actionType: string;
  category: string;
  titleKey: string;
  summary: string;
  beforeText: string;
  afterText: string;
  targetUserId: number;
  antiSpamMessageId: number;
  canReportAntiSpamFalsePositive: boolean;
}

function userIdOfSender(sender: TdObject | undefined): number {
  if (sender === undefined) {
    return 0;
  }
  if (((sender['@type'] as string | undefined) ?? '') === 'messageSenderUser') {
    return (sender['user_id'] as number | undefined) ?? 0;
  }
  return 0;
}

function permDiffPair(oldObj: TdObject | undefined, newObj: TdObject | undefined): string[] {
  const keys: string[] = [
    'can_send_basic_messages', 'can_send_photos', 'can_send_videos', 'can_send_documents',
    'can_send_audios', 'can_send_voice_notes', 'can_send_video_notes', 'can_send_other_messages',
    'can_send_polls', 'can_add_link_previews', 'can_change_info', 'can_invite_users',
    'can_pin_messages', 'can_create_topics', 'can_react_to_messages', 'can_edit_tag'
  ];
  const enabled: string[] = [];
  const disabled: string[] = [];
  if (oldObj !== undefined && newObj !== undefined) {
    for (const k of keys) {
      const ov: boolean = oldObj[k] === true;
      const nv: boolean = newObj[k] === true;
      if (ov !== nv) {
        const shortName: string = k.replace('can_', '').replace(/_/g, ' ');
        if (nv) { enabled.push(shortName); } else { disabled.push(shortName); }
      }
    }
  }
  const beforeStr: string = disabled.length > 0 ? `-${disabled.slice(0, 3).join(', ')}` : '';
  const afterStr: string = enabled.length > 0 ? `+${enabled.slice(0, 3).join(', ')}` : '';
  return [beforeStr, afterStr];
}

function extractMessageText(message: TdObject | undefined): string {
  if (message === undefined) {
    return '';
  }
  const content = message['content'] as TdObject | undefined;
  if (content === undefined) {
    return '';
  }
  const textObj = content['text'] as TdObject | undefined;
  if (textObj !== undefined) {
    return ((textObj['text'] as string | undefined) ?? '').trim();
  }
  const captionObj = content['caption'] as TdObject | undefined;
  if (captionObj !== undefined) {
    return ((captionObj['text'] as string | undefined) ?? '').trim();
  }
  return ((content['@type'] as string | undefined) ?? '').replace('message', '');
}

function statusLabelOf(status: TdObject | undefined): string {
  const type: string = (status?.['@type'] as string | undefined) ?? '';
  if (type === 'chatMemberStatusCreator') { return 'creator'; }
  if (type === 'chatMemberStatusAdministrator') { return 'admin'; }
  if (type === 'chatMemberStatusRestricted') { return 'restricted'; }
  if (type === 'chatMemberStatusBanned') { return 'banned'; }
  if (type === 'chatMemberStatusLeft') { return 'left'; }
  if (type === 'chatMemberStatusMember') { return 'member'; }
  return '';
}

function reactionsSummary(obj: TdObject | undefined): string {
  const parsed = parseAvailableReactionsState(obj);
  if (parsed.mode === 'all') { return 'all'; }
  if (parsed.mode === 'none') { return 'none'; }
  return parsed.emojis.slice(0, 6).join(' ');
}

export function parseChatEvent(raw: TdObject): ChatEventItem {
  const idRaw: Object | undefined = raw['id'];
  const id: string = idRaw !== undefined && idRaw !== null ? `${idRaw}` : '0';
  const date: number = (raw['date'] as number | undefined) ?? 0;
  const actorUserId: number = userIdOfSender(raw['member_id'] as TdObject | undefined);
  const action = raw['action'] as TdObject | undefined;
  const actionType: string = (action?.['@type'] as string | undefined) ?? '';

  let category: string = EVENT_FILTER_SETTINGS;
  let titleKey: string = 'ga_event_unknown';
  let summary: string = '';
  let beforeText: string = '';
  let afterText: string = '';
  let targetUserId: number = 0;
  let antiSpamMessageId: number = 0;
  let canReportAntiSpamFalsePositive: boolean = false;

  if (action !== undefined) {
    if (actionType === 'chatEventPermissionsChanged') {
      category = EVENT_FILTER_PERMISSIONS;
      titleKey = 'ga_event_permissions_changed';
      const pair = permDiffPair(
        action['old_permissions'] as TdObject | undefined,
        action['new_permissions'] as TdObject | undefined
      );
      beforeText = pair[0];
      afterText = pair[1];
    } else if (actionType === 'chatEventMemberRestricted') {
      category = EVENT_FILTER_PERMISSIONS;
      titleKey = 'ga_event_member_restricted';
      targetUserId = userIdOfSender(action['member_id'] as TdObject | undefined);
      beforeText = statusLabelOf(action['old_status'] as TdObject | undefined);
      afterText = statusLabelOf(action['new_status'] as TdObject | undefined);
    } else if (actionType === 'chatEventMemberPromoted') {
      category = EVENT_FILTER_PERMISSIONS;
      titleKey = 'ga_event_member_promoted';
      targetUserId = (action['user_id'] as number | undefined) ?? 0;
      beforeText = statusLabelOf(action['old_status'] as TdObject | undefined);
      afterText = statusLabelOf(action['new_status'] as TdObject | undefined);
    } else if (actionType === 'chatEventMemberTagChanged') {
      category = EVENT_FILTER_MEMBERS;
      titleKey = 'ga_event_member_tag_changed';
      targetUserId = (action['user_id'] as number | undefined) ?? 0;
      beforeText = ((action['old_tag'] as string | undefined) ?? '').trim();
      afterText = ((action['new_tag'] as string | undefined) ?? '').trim();
    } else if (actionType === 'chatEventMemberInvited') {
      category = EVENT_FILTER_MEMBERS;
      titleKey = 'ga_event_member_invited';
      targetUserId = (action['user_id'] as number | undefined) ?? 0;
    } else if (actionType === 'chatEventMemberJoined') {
      category = EVENT_FILTER_MEMBERS;
      titleKey = 'ga_event_member_joined';
    } else if (actionType === 'chatEventMemberJoinedByInviteLink') {
      category = EVENT_FILTER_MEMBERS;
      titleKey = 'ga_event_member_joined_link';
      const linkObj = action['invite_link'] as TdObject | undefined;
      summary = ((linkObj?.['name'] as string | undefined) ?? '') ||
        ((linkObj?.['invite_link'] as string | undefined) ?? '');
    } else if (actionType === 'chatEventMemberJoinedByRequest') {
      category = EVENT_FILTER_MEMBERS;
      titleKey = 'ga_event_member_joined_request';
      const linkObj = action['invite_link'] as TdObject | undefined;
      summary = ((linkObj?.['name'] as string | undefined) ?? '') ||
        ((linkObj?.['invite_link'] as string | undefined) ?? '');
    } else if (actionType === 'chatEventMemberLeft') {
      category = EVENT_FILTER_MEMBERS;
      titleKey = 'ga_event_member_left';
    } else if (actionType === 'chatEventSlowModeDelayChanged') {
      category = EVENT_FILTER_SETTINGS;
      titleKey = 'ga_event_slow_mode_changed';
      beforeText = `${(action['old_slow_mode_delay'] as number | undefined) ?? 0}s`;
      afterText = `${(action['new_slow_mode_delay'] as number | undefined) ?? 0}s`;
    } else if (actionType === 'chatEventTitleChanged') {
      category = EVENT_FILTER_SETTINGS;
      titleKey = 'ga_event_title_changed';
      beforeText = (action['old_title'] as string | undefined) ?? '';
      afterText = (action['new_title'] as string | undefined) ?? '';
    } else if (actionType === 'chatEventDescriptionChanged') {
      category = EVENT_FILTER_SETTINGS;
      titleKey = 'ga_event_desc_changed';
      beforeText = (action['old_description'] as string | undefined) ?? '';
      afterText = (action['new_description'] as string | undefined) ?? '';
    } else if (actionType === 'chatEventPhotoChanged') {
      category = EVENT_FILTER_SETTINGS;
      titleKey = 'ga_event_photo_changed';
    } else if (actionType === 'chatEventUsernameChanged') {
      category = EVENT_FILTER_SETTINGS;
      titleKey = 'ga_event_username_changed';
      beforeText = (action['old_username'] as string | undefined) ?? '';
      afterText = (action['new_username'] as string | undefined) ?? '';
    } else if (actionType === 'chatEventActiveUsernamesChanged') {
      category = EVENT_FILTER_SETTINGS;
      titleKey = 'ga_event_username_changed';
      const oldList = (action['old_usernames'] as string[] | undefined) ?? [];
      const newList = (action['new_usernames'] as string[] | undefined) ?? [];
      beforeText = oldList.length > 0 ? `@${oldList[0]}` : '';
      afterText = newList.length > 0 ? `@${newList[0]}` : '';
    } else if (actionType === 'chatEventMessageAutoDeleteTimeChanged') {
      category = EVENT_FILTER_SETTINGS;
      titleKey = 'ga_event_auto_delete_changed';
      beforeText = `${(action['old_message_auto_delete_time'] as number | undefined) ?? 0}s`;
      afterText = `${(action['new_message_auto_delete_time'] as number | undefined) ?? 0}s`;
    } else if (actionType === 'chatEventHasProtectedContentToggled') {
      category = EVENT_FILTER_SETTINGS;
      titleKey = 'ga_event_protected_toggled';
      const val: boolean = action['has_protected_content'] === true;
      beforeText = val ? 'off' : 'on';
      afterText = val ? 'on' : 'off';
    } else if (actionType === 'chatEventHasAggressiveAntiSpamEnabledToggled') {
      category = EVENT_FILTER_SETTINGS;
      titleKey = 'ga_event_antispam_toggled';
      const val: boolean = action['has_aggressive_anti_spam_enabled'] === true;
      beforeText = val ? 'off' : 'on';
      afterText = val ? 'on' : 'off';
    } else if (actionType === 'chatEventIsAllHistoryAvailableToggled') {
      category = EVENT_FILTER_SETTINGS;
      titleKey = 'ga_event_history_toggled';
      const val: boolean = action['is_all_history_available'] === true;
      beforeText = val ? 'hidden' : 'visible';
      afterText = val ? 'visible' : 'hidden';
    } else if (actionType === 'chatEventIsForumToggled') {
      category = EVENT_FILTER_TOPICS;
      titleKey = 'ga_event_forum_toggled';
      const val: boolean = action['is_forum'] === true;
      beforeText = val ? 'off' : 'on';
      afterText = val ? 'on' : 'off';
    } else if (actionType === 'chatEventLinkedChatChanged') {
      category = EVENT_FILTER_SETTINGS;
      titleKey = 'ga_event_linked_chat_changed';
      const oldId: number = (action['old_linked_chat_id'] as number | undefined) ?? 0;
      const newId: number = (action['new_linked_chat_id'] as number | undefined) ?? 0;
      beforeText = oldId !== 0 ? `${oldId}` : '';
      afterText = newId !== 0 ? `${newId}` : '';
    } else if (actionType === 'chatEventAvailableReactionsChanged') {
      category = EVENT_FILTER_SETTINGS;
      titleKey = 'ga_event_reactions_changed';
      beforeText = reactionsSummary(action['old_available_reactions'] as TdObject | undefined);
      afterText = reactionsSummary(action['new_available_reactions'] as TdObject | undefined);
    } else if (actionType === 'chatEventInviteLinkEdited' ||
      actionType === 'chatEventInviteLinkRevoked' ||
      actionType === 'chatEventInviteLinkDeleted') {
      category = EVENT_FILTER_LINKS;
      if (actionType === 'chatEventInviteLinkEdited') {
        titleKey = 'ga_event_link_edited';
      } else if (actionType === 'chatEventInviteLinkRevoked') {
        titleKey = 'ga_event_link_revoked';
      } else {
        titleKey = 'ga_event_link_deleted';
      }
      const linkObj = (action['invite_link'] ?? action['new_invite_link']) as TdObject | undefined;
      summary = ((linkObj?.['name'] as string | undefined) ?? '') ||
        ((linkObj?.['invite_link'] as string | undefined) ?? '');
    } else if (actionType === 'chatEventForumTopicCreated' ||
      actionType === 'chatEventForumTopicEdited' ||
      actionType === 'chatEventForumTopicDeleted' ||
      actionType === 'chatEventForumTopicPinned' ||
      actionType === 'chatEventForumTopicToggleIsClosed' ||
      actionType === 'chatEventForumTopicToggleIsHidden') {
      category = EVENT_FILTER_TOPICS;
      if (actionType === 'chatEventForumTopicCreated') { titleKey = 'ga_event_topic_created'; }
      else if (actionType === 'chatEventForumTopicEdited') { titleKey = 'ga_event_topic_edited'; }
      else if (actionType === 'chatEventForumTopicDeleted') { titleKey = 'ga_event_topic_deleted'; }
      else if (actionType === 'chatEventForumTopicPinned') { titleKey = 'ga_event_topic_pinned'; }
      else if (actionType === 'chatEventForumTopicToggleIsClosed') { titleKey = 'ga_event_topic_closed_toggled'; }
      else { titleKey = 'ga_event_topic_hidden_toggled'; }
      const topicInfo = (action['topic_info'] ?? action['new_topic_info'] ?? action['old_topic_info']) as TdObject | undefined;
      summary = (topicInfo?.['name'] as string | undefined) ?? '';
    } else if (actionType === 'chatEventMessageDeleted') {
      category = EVENT_FILTER_MESSAGES;
      titleKey = 'ga_event_message_deleted';
      const msg = action['message'] as TdObject | undefined;
      summary = extractMessageText(msg);
      canReportAntiSpamFalsePositive = action['can_report_anti_spam_false_positive'] === true;
      antiSpamMessageId = (msg?.['id'] as number | undefined) ?? 0;
    } else if (actionType === 'chatEventMessageEdited') {
      category = EVENT_FILTER_MESSAGES;
      titleKey = 'ga_event_message_edited';
      beforeText = extractMessageText(action['old_message'] as TdObject | undefined);
      afterText = extractMessageText(action['new_message'] as TdObject | undefined);
    } else if (actionType === 'chatEventMessagePinned') {
      category = EVENT_FILTER_MESSAGES;
      titleKey = 'ga_event_message_pinned';
      summary = extractMessageText(action['message'] as TdObject | undefined);
    } else if (actionType === 'chatEventMessageUnpinned') {
      category = EVENT_FILTER_MESSAGES;
      titleKey = 'ga_event_message_unpinned';
      summary = extractMessageText(action['message'] as TdObject | undefined);
    } else {
      summary = actionType.replace('chatEvent', '');
    }
  }

  return {
    id,
    date,
    actorUserId,
    actionType,
    category,
    titleKey,
    summary,
    beforeText,
    afterText,
    targetUserId,
    antiSpamMessageId,
    canReportAntiSpamFalsePositive
  };
}
