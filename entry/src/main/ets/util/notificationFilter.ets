import { TdObject } from '../tdkit/TdTypes';

// TDLib "永久静音" 的哨兵秒数（见 store/ChatActions.MUTE_FOREVER）。
export const MUTE_FOREVER_SECONDS: number = 2147483647;

// 群/频道中默认不产生打扰提示的服务消息类型（例如他人退群、改群头像、自动删除时间、
// 话题管理、群升级、语音聊天结束等）。
const SILENT_SERVICE_TYPES: Set<string> = new Set<string>([
  'messageChatDeleteMember',
  'messageChatChangeTitle',
  'messageChatChangePhoto',
  'messageChatDeletePhoto',
  'messageChatJoinByLink',
  'messageChatJoinByRequest',
  'messageChatSetMessageAutoDeleteTime',
  'messageChatSetTheme',
  'messageChatSetBackground',
  'messageChatHasProtectedContentDisableRequested',
  'messageChatHasProtectedContentToggled',
  'messageChatUpgradeTo',
  'messageChatUpgradeFrom',
  'messageChatBoost',
  'messageForumTopicCreated',
  'messageForumTopicEdited',
  'messageForumTopicIsClosedToggled',
  'messageForumTopicIsHiddenToggled',
  'messageVideoChatScheduled',
  'messageVideoChatEnded',
  'messageChatOwnerChanged',
  'messageChatOwnerLeft',
  'messageDirectMessagePriceChanged',
  'messagePaidMessagePriceChanged',
  'messageChatAddedToCommunity',
  'messageChatJoinFromCommunity',
  'messageChatRemovedFromCommunity'
]);

export function muteUntilMsFrom(muteForSeconds: number, nowMs: number): number {
  if (muteForSeconds <= 0) {
    return 0;
  }
  if (muteForSeconds >= MUTE_FOREVER_SECONDS) {
    return Number.POSITIVE_INFINITY;
  }
  return nowMs + muteForSeconds * 1000;
}

export function isPinnedNoticeMessage(message: TdObject): boolean {
  const content = message['content'] as TdObject | undefined;
  return content !== undefined && (content['@type'] as string | undefined) === 'messagePinMessage';
}

export function isMentionNoticeMessage(message: TdObject): boolean {
  return message['contains_unread_mention'] === true;
}

// 提取论坛话题 ID（非论坛话题消息返回 0）。
export function forumTopicIdOfMessage(message: TdObject): number {
  const topic = message['topic_id'] as TdObject | undefined;
  if (topic === undefined || (topic['@type'] as string | undefined) !== 'messageTopicForum') {
    return 0;
  }
  const id: number = (topic['forum_topic_id'] as number | undefined) ?? 0;
  return id > 0 ? id : 0;
}

// 仅从消息本身判断是否根本不该触发通知（定时未发、发送中、非提醒类群服务消息）。
export function isNotifiableIncomingMessage(message: TdObject, selfUserId: number): boolean {
  if (message['scheduling_state'] !== undefined || message['sending_state'] !== undefined) {
    return false;
  }
  // 被 @ 提及的消息无论内容形态如何都不应被服务消息规则误吞。
  if (isMentionNoticeMessage(message)) {
    return true;
  }
  const content = message['content'] as TdObject | undefined;
  if (content === undefined) {
    return true;
  }
  const contentType: string = (content['@type'] as string | undefined) ?? '';
  if (contentType === 'messageChatAddMembers') {
    // 他人入群不打扰；只有把自己拉进群时才提醒。
    const members = content['member_user_ids'] as number[] | undefined;
    return selfUserId > 0 && members !== undefined && Array.isArray(members) && members.indexOf(selfUserId) >= 0;
  }
  return !SILENT_SERVICE_TYPES.has(contentType);
}

// 依据 TDLib 语义判定一条消息是否被静音规则挡掉：
//   - 会话/话题本身未静音 → 放行（普通未读消息规则）
//   - 已静音时，仅当消息含未读 @ 提及且未关闭提及通知，或是置顶消息且未关闭置顶通知，才穿透静音。
export function shouldNotifyUnderMute(
  message: TdObject,
  muted: boolean,
  disableMentions: boolean,
  disablePinned: boolean
): boolean {
  if (!muted) {
    return true;
  }
  if (isMentionNoticeMessage(message) && !disableMentions) {
    return true;
  }
  if (isPinnedNoticeMessage(message) && !disablePinned) {
    return true;
  }
  return false;
}
