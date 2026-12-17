// Pure helpers for chat-list / forum-topic / notification message filtering state.
import { TdObject } from '../tdkit/TdTypes';
import { SERVICE_LABEL_KEYS } from './formatPreview';
import { FilterableMessage } from './messageFilter';

export interface FilteredHistoryItem {
  id: number;
  isOutgoing: boolean;
  blocked: boolean;
  containsUnreadMention: boolean;
}

export interface FilteredHistoryAnalysis {
  firstNormalIndex: number;
  blockedUnreadIds: number[];
  blockedUnreadMentionIds: number[];
  normalUnreadCount: number;
  maxBlockedUnreadId: number;
  reachedReadWatermark: boolean;
  canSilentRead: boolean;
}

function extractPollQuestionText(content: TdObject): string {
  const poll = content['poll'] as TdObject | undefined;
  if (poll === undefined) {
    return '';
  }
  const q = poll['question'];
  if (typeof q === 'string') {
    return q;
  }
  if (q !== undefined && q !== null && typeof q === 'object') {
    const qObj = q as TdObject;
    return (qObj['text'] as string | undefined) ?? '';
  }
  return '';
}

function extractFallbackCaption(content: TdObject | undefined, rawType: string): string {
  if (content === undefined) {
    return '';
  }
  const capObj = content['caption'] as TdObject | undefined;
  const capText: string = capObj !== undefined ? ((capObj['text'] as string | undefined) ?? '') : '';
  if (capText !== '') {
    return capText;
  }
  if (rawType === 'messageDocument') {
    const doc = content['document'] as TdObject | undefined;
    return doc !== undefined ? ((doc['file_name'] as string | undefined) ?? '') : '';
  }
  if (rawType === 'messageAudio') {
    const audio = content['audio'] as TdObject | undefined;
    return audio !== undefined ? ((audio['title'] as string | undefined) ?? '') : '';
  }
  if (rawType === 'messagePoll') {
    return extractPollQuestionText(content);
  }
  return '';
}

function extractForwardOriginLabel(message: TdObject): string {
  const fwd = message['forward_info'] as TdObject | undefined;
  const origin = fwd !== undefined ? (fwd['origin'] as TdObject | undefined) : undefined;
  if (origin === undefined) {
    return '';
  }
  const senderName = origin['sender_name'] as string | undefined;
  if (senderName !== undefined && senderName !== '') {
    return senderName;
  }
  const authorSig = origin['author_signature'] as string | undefined;
  if (authorSig !== undefined && authorSig !== '') {
    return authorSig;
  }
  const title = origin['title'] as string | undefined;
  return title ?? '';
}

/**
 * Extracts a `FilterableMessage` from a raw TDLib message object.
 */
export function extractFilterableFromTdMessage(
  message: TdObject | undefined | null,
  senderName: string,
  senderUsernames: string[]
): FilterableMessage | null {
  if (message === undefined || message === null) {
    return null;
  }
  const isOutgoing: boolean = message['is_outgoing'] === true;
  const content = message['content'] as TdObject | undefined;
  const rawType: string = content !== undefined ? ((content['@type'] as string | undefined) ?? '') : '';
  const isService: boolean = rawType !== '' && SERVICE_LABEL_KEYS[rawType] !== undefined;
  const sender = message['sender_id'] as TdObject | undefined;
  const senderUserId: number = sender !== undefined && sender['@type'] === 'messageSenderUser'
    ? ((sender['user_id'] as number | undefined) ?? 0) : 0;

  let text: string = '';
  if (rawType === 'messageText' && content !== undefined) {
    const textObj = content['text'] as TdObject | undefined;
    text = textObj !== undefined ? ((textObj['text'] as string | undefined) ?? '') : '';
  }
  const caption: string = extractFallbackCaption(content, rawType);
  const forwardFrom: string = extractForwardOriginLabel(message);
  const lp = content !== undefined ? (content['link_preview'] as TdObject | undefined) : undefined;
  const linkPreviewTitle: string = lp !== undefined ? ((lp['title'] as string | undefined) ?? '') : '';

  return {
    isOutgoing,
    isService,
    senderUserId,
    senderName,
    senderUsernames,
    text,
    caption,
    forwardFrom,
    linkPreviewTitle
  };
}

/**
 * Fallback `FilterableMessage` built from a `ChatEntry` summary when the raw TDLib message is unavailable.
 */
export function extractFilterableFromSummary(
  isOutgoing: boolean,
  senderUserId: number,
  senderName: string,
  senderUsernames: string[],
  previewText: string
): FilterableMessage {
  return {
    isOutgoing,
    isService: false,
    senderUserId,
    senderName,
    senderUsernames,
    text: previewText,
    caption: '',
    forwardFrom: '',
    linkPreviewTitle: ''
  };
}

/**
 * Analyzes a newest-first TDLib history page (`getChatHistory` / `getForumTopicHistory`)
 * to locate a normal fallback preview and determine whether all unread messages are blocked.
 */
export function analyzeFilteredChatHistory(
  items: FilteredHistoryItem[],
  lastReadInboxId: number,
  rawUnreadCount: number,
  pageLimit: number
): FilteredHistoryAnalysis {
  let firstNormalIndex: number = -1;
  const blockedUnreadIds: number[] = [];
  const blockedUnreadMentionIds: number[] = [];
  let normalUnreadCount: number = 0;
  let maxBlockedUnreadId: number = 0;
  let sawWatermarkItem: boolean = false;

  for (let i = 0; i < items.length; i++) {
    const item: FilteredHistoryItem = items[i];
    if (firstNormalIndex < 0 && !item.blocked) {
      firstNormalIndex = i;
    }
    if (lastReadInboxId > 0 && item.id <= lastReadInboxId) {
      sawWatermarkItem = true;
      continue;
    }
    if (item.id <= lastReadInboxId) {
      continue;
    }
    if (item.isOutgoing) {
      continue;
    }
    if (item.blocked) {
      blockedUnreadIds.push(item.id);
      if (item.id > maxBlockedUnreadId) {
        maxBlockedUnreadId = item.id;
      }
      if (item.containsUnreadMention) {
        blockedUnreadMentionIds.push(item.id);
      }
    } else {
      normalUnreadCount++;
    }
  }

  const reachedReadWatermark: boolean = sawWatermarkItem || items.length < pageLimit;
  const canSilentRead: boolean = reachedReadWatermark &&
    normalUnreadCount === 0 &&
    blockedUnreadIds.length > 0 &&
    rawUnreadCount > 0 &&
    rawUnreadCount <= blockedUnreadIds.length;

  return {
    firstNormalIndex,
    blockedUnreadIds,
    blockedUnreadMentionIds,
    normalUnreadCount,
    maxBlockedUnreadId,
    reachedReadWatermark,
    canSilentRead
  };
}

/**
 * Computes displayed unread count after deducting confirmed blocked unread messages,
 * never dropping below any known unblocked unread count.
 */
export function computeFilteredUnreadCount(
  baselineUnread: number,
  blockedUnreadCount: number,
  knownNormalUnreadCount: number
): number {
  if (baselineUnread <= 0) {
    return 0;
  }
  const deducted: number = Math.max(0, baselineUnread - Math.max(0, blockedUnreadCount));
  if (knownNormalUnreadCount > 0) {
    return Math.max(knownNormalUnreadCount, deducted);
  }
  return deducted;
}

/**
 * Returns true when a newly arrived blocked message is the sole unread message after
 * an already-read watermark, allowing silent read without risking normal unread messages.
 */
export function shouldSilentReadLiveBlocked(
  prevRawUnread: number,
  prevLastReadInboxId: number,
  prevLastMessageId: number,
  latestNormalMessageId: number,
  blockedMessageId: number
): boolean {
  if (blockedMessageId <= 0 || blockedMessageId <= prevLastReadInboxId) {
    return false;
  }
  const hadZeroUnread: boolean = prevRawUnread <= 0 ||
    (prevLastMessageId > 0 && prevLastReadInboxId >= prevLastMessageId);
  if (!hadZeroUnread) {
    return false;
  }
  return latestNormalMessageId <= prevLastReadInboxId;
}
