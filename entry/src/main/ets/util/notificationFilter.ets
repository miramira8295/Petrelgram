import { TdObject } from '../tdkit/TdTypes';
import { conversationScopeKey } from './messageTopicScope';

export interface MessageTopicScopeInfo {
  threadRootId: number;
  rawThreadRootId: number;
  forumTopicId: number;
  directMessagesTopicId: number;
  scopeKey: string;
}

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

// 提取消息的完整类型化范围（论坛话题 / 频道私信 / 普通会话）。
// 注意：TDLib 对关联频道的普通讨论群内回复也会带 messageTopicThread / message_thread_id，
// 但点击通知/横幅应进入正常会话详情而非「评论」子页，因此 threadRootId 保持 0，
// 原始评论串 ID 仅记录在 rawThreadRootId 供“当前正在看该评论串”时的阅读抑制使用。
export function extractMessageTopicScope(message: TdObject): MessageTopicScopeInfo {
  const threadRootId: number = 0;
  let rawThreadRootId: number = 0;
  let forumTopicId: number = 0;
  let directMessagesTopicId: number = 0;
  const topic = message['topic_id'] as TdObject | undefined;
  const topicType: string = topic !== undefined ? ((topic['@type'] as string | undefined) ?? '') : '';
  if (topicType === 'messageTopicDirectMessages') {
    const id: number = (topic!['direct_messages_chat_topic_id'] as number | undefined) ?? 0;
    if (Number.isSafeInteger(id) && id !== 0) { directMessagesTopicId = id; }
  } else if (topicType === 'messageTopicForum') {
    const id: number = (topic!['forum_topic_id'] as number | undefined) ?? 0;
    if (Number.isSafeInteger(id) && id > 0) { forumTopicId = id; }
  } else if (topicType === 'messageTopicThread') {
    const id: number = (topic!['message_thread_id'] as number | undefined) ?? 0;
    if (Number.isSafeInteger(id) && id > 0) { rawThreadRootId = id; }
  } else {
    const fallbackThread: number = (message['message_thread_id'] as number | undefined) ?? 0;
    if (Number.isSafeInteger(fallbackThread) && fallbackThread > 0) {
      rawThreadRootId = fallbackThread;
    }
  }
  return {
    threadRootId,
    rawThreadRootId,
    forumTopicId,
    directMessagesTopicId,
    scopeKey: conversationScopeKey(threadRootId, forumTopicId, directMessagesTopicId)
  };
}

export function isPinnedNoticeMessage(message: TdObject): boolean {
  const content = message['content'] as TdObject | undefined;
  return content !== undefined && (content['@type'] as string | undefined) === 'messagePinMessage';
}

function formattedTextHasSpoiler(ft: TdObject | undefined): boolean {
  if (ft === undefined) { return false; }
  const entities = ft['entities'] as TdObject[] | undefined;
  if (entities === undefined || !Array.isArray(entities)) { return false; }
  for (let i: number = 0; i < entities.length; i++) {
    const ent = entities[i];
    const type = ent !== undefined ? (ent['type'] as TdObject | undefined) : undefined;
    if (type !== undefined && (type['@type'] as string | undefined) === 'textEntityTypeSpoiler') {
      return true;
    }
  }
  return false;
}

export function hasSpoilerOrExpiredInContent(content: TdObject | undefined): boolean {
  if (content === undefined) { return false; }
  if (content['has_spoiler'] === true) { return true; }
  const contentType: string = (content['@type'] as string | undefined) ?? '';
  if (contentType === 'messageExpiredPhoto' || contentType === 'messageExpiredVideo' ||
    contentType === 'messageExpiredVideoNote' || contentType === 'messageExpiredVoiceNote') {
    return true;
  }
  if (formattedTextHasSpoiler(content['text'] as TdObject | undefined)) {
    return true;
  }
  if (formattedTextHasSpoiler(content['caption'] as TdObject | undefined)) {
    return true;
  }
  return false;
}

export function isSpoilerOrProtectedMessage(
  message: TdObject,
  chatHasProtectedContent: boolean = false
): boolean {
  if (chatHasProtectedContent) {
    return true;
  }
  if (message['has_sensitive_content'] === true ||
    message['self_destruct_type'] !== undefined ||
    message['can_be_saved'] === false) {
    return true;
  }
  return hasSpoilerOrExpiredInContent(message['content'] as TdObject | undefined);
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
//   - 已静音时只有「@ 提及」能穿透（与 Telegram 一致：静音会话仍会提醒被提及）。
//   置顶/公告这类服务消息不再例外：用户 2026-12-05 报「已经静音的频道、群组还是会
//   通知」，通知中心里那条正是静音频道的「置顶了一条消息」，所以置顶一律服从静音。
export function shouldNotifyUnderMute(
  message: TdObject,
  muted: boolean,
  disableMentions: boolean
): boolean {
  if (!muted) {
    return true;
  }
  if (isMentionNoticeMessage(message) && !disableMentions) {
    return true;
  }
  return false;
}

// 完整有效设置判定（静音 + 提及例外 + 置顶服务消息独立开关）。
// 置顶开关关闭时无论是否静音均过滤；置顶开关开启时仍受静音约束（绝不穿透静音）。
export function shouldNotifyUnderSettings(
  message: TdObject,
  muted: boolean,
  disableMentions: boolean,
  disablePinned: boolean
): boolean {
  if (isPinnedNoticeMessage(message) && disablePinned) {
    return false;
  }
  return shouldNotifyUnderMute(message, muted, disableMentions);
}
