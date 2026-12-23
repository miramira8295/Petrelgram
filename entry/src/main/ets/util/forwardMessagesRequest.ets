import { TdObject, TdRequest } from '../tdkit/TdTypes';
import { applyMessageTopicScope } from './messageTopicScope';
import { ForwardTopicKind } from './forwardTargetModel';

// TDLib only applies remove_caption to copied media. Keep that dependency at
// the request boundary as well as in the UI so a stale/invalid view state can
// never emit a combination TDLib silently ignores.
const CAPTION_CONTENT_TYPES: string[] = [
  'photo', 'video', 'file', 'audio', 'voice', 'paidMedia'
];

export interface ForwardMessagesRequestInput {
  toChatId: number;
  fromChatId: number;
  messageIds: number[];
  threadRootId: number;
  sendCopy: boolean;
  removeCaption: boolean;
  canRemoveCaption: boolean;
  // TDLib 1.8.72 统一使用 topic_id（messageTopicForum / messageTopicDirectMessages / messageTopicThread）。
  // 显式指定目标话题时优先采用目标话题；未指定且转回同会话时沿用源会话话题。
  targetTopicKind?: ForwardTopicKind;
  targetTopicId?: number;
  sourceForumTopicId?: number;
  sourceDirectMessagesTopicId?: number;
  // 相册边界保护：每个 messageId 对应的 media_album_id（非 '0' / 非空）。
  albumIdByMessageId?: Record<number, string>;
  // 发送选项（静音 / 定时 / 付费星币）。
  silent?: boolean;
  scheduleDate?: number;
  paidMessageStarCount?: number;
}

export interface ForwardCaptionCandidate {
  id: number;
  contentType: string;
  text: string;
}

export function forwardCaptionRemovable(contentType: string, text: string): boolean {
  return text.trim() !== '' && CAPTION_CONTENT_TYPES.indexOf(contentType) >= 0;
}

export function selectionHasRemovableForwardCaption(
  messages: ForwardCaptionCandidate[], messageIds: number[]
): boolean {
  for (const message of messages) {
    if (messageIds.indexOf(message.id) >= 0 &&
      forwardCaptionRemovable(message.contentType, message.text)) {
      return true;
    }
  }
  return false;
}

export function normalizedForwardMessageIds(messageIds: number[]): number[] {
  return [...messageIds]
    .sort((a: number, b: number): number => a - b)
    .filter((id: number, index: number, ids: number[]): boolean =>
      index === 0 || id !== ids[index - 1]);
}

function buildSendOptions(input: ForwardMessagesRequestInput): TdObject | undefined {
  const silent: boolean = input.silent === true;
  const scheduleDate: number = Math.floor(input.scheduleDate ?? 0);
  const paidStars: number = Math.max(0, Math.floor(input.paidMessageStarCount ?? 0));
  if (!silent && scheduleDate <= 0 && paidStars <= 0) {
    return undefined;
  }
  const options: TdObject = { '@type': 'messageSendOptions' };
  options['disable_notification'] = silent;
  if (scheduleDate > 0) {
    const scheduling: TdObject = { '@type': 'messageSchedulingStateSendAtDate' };
    scheduling['send_date'] = scheduleDate;
    options['scheduling_state'] = scheduling;
  }
  if (paidStars > 0) {
    options['paid_message_star_count'] = paidStars;
  }
  return options;
}

// TDLib 1.8.72 forwardMessages 仅支持 messageTopicForum 与 messageTopicDirectMessages，
// 不支持普通频道评论串（messageTopicThread）。检测是否落入不支持的普通评论串转发路径。
export function isUnsupportedForwardCommentThread(
  toChatId: number,
  fromChatId: number,
  threadRootId: number,
  sourceForumTopicId: number = 0,
  sourceDirectMessagesTopicId: number = 0,
  targetTopicKind: ForwardTopicKind = 'none',
  targetTopicId: number = 0
): boolean {
  if (targetTopicKind === 'thread' && targetTopicId > 0) {
    return true;
  }
  if (targetTopicKind === 'forum' && targetTopicId > 0) {
    return false;
  }
  if (targetTopicKind === 'directMessages' && targetTopicId !== 0) {
    return false;
  }
  return toChatId === fromChatId &&
    threadRootId > 0 &&
    sourceForumTopicId === 0 &&
    sourceDirectMessagesTopicId === 0;
}

function applyForwardTopicScope(req: TdRequest, input: ForwardMessagesRequestInput): void {
  const explicitKind: ForwardTopicKind = input.targetTopicKind ?? 'none';
  const explicitId: number = input.targetTopicId ?? 0;
  if (explicitKind === 'forum' && explicitId > 0) {
    applyMessageTopicScope(req, 0, explicitId, 0);
    return;
  }
  if (explicitKind === 'directMessages' && explicitId !== 0) {
    applyMessageTopicScope(req, 0, 0, explicitId);
    return;
  }
  // 只有转回同一会话且源会话是论坛或受管频道私信时，才沿用源会话的 topic_id；
  // 普通频道评论串（threadRootId）不被 TDLib 1.8.72 forwardMessages 支持，不发 messageTopicThread。
  if (input.toChatId === input.fromChatId) {
    applyMessageTopicScope(
      req,
      0,
      input.sourceForumTopicId ?? 0,
      input.sourceDirectMessagesTopicId ?? 0
    );
  }
}

export function buildForwardMessagesRequest(input: ForwardMessagesRequestInput): TdRequest | null {
  const ids: number[] = normalizedForwardMessageIds(input.messageIds);
  if (input.toChatId === 0 || input.fromChatId === 0 || ids.length === 0) {
    return null;
  }
  if (isUnsupportedForwardCommentThread(
    input.toChatId, input.fromChatId, input.threadRootId,
    input.sourceForumTopicId ?? 0, input.sourceDirectMessagesTopicId ?? 0,
    input.targetTopicKind ?? 'none', input.targetTopicId ?? 0
  )) {
    return null;
  }
  const req: TdRequest = { '@type': 'forwardMessages' };
  req['chat_id'] = input.toChatId;
  applyForwardTopicScope(req, input);
  req['from_chat_id'] = input.fromChatId;
  req['message_ids'] = ids;
  req['send_copy'] = input.sendCopy;
  req['remove_caption'] = input.sendCopy && input.canRemoveCaption && input.removeCaption;
  const options: TdObject | undefined = buildSendOptions(input);
  if (options !== undefined) {
    req['options'] = options;
  }
  return req;
}

// 构造独立附言发送请求（按目标话题与发送选项构造，独立于转发原消息）。
export function buildForwardCommentRequest(
  toChatId: number,
  text: string,
  targetTopicKind: ForwardTopicKind = 'none',
  targetTopicId: number = 0,
  silent: boolean = false,
  scheduleDate: number = 0,
  paidMessageStarCount: number = 0
): TdRequest | null {
  const trimmed: string = text.trim();
  if (toChatId === 0 || trimmed === '') {
    return null;
  }
  const req: TdRequest = { '@type': 'sendMessage' };
  req['chat_id'] = toChatId;
  if (targetTopicKind === 'forum' && targetTopicId > 0) {
    applyMessageTopicScope(req, 0, targetTopicId, 0);
  } else if (targetTopicKind === 'directMessages' && targetTopicId !== 0) {
    applyMessageTopicScope(req, 0, 0, targetTopicId);
  } else if (targetTopicKind === 'thread' && targetTopicId > 0) {
    applyMessageTopicScope(req, targetTopicId, 0, 0);
  }
  const formatted: TdObject = { '@type': 'formattedText', 'text': trimmed, 'entities': [] };
  const content: TdObject = { '@type': 'inputMessageText', 'text': formatted };
  req['input_message_content'] = content;
  const options: TdObject | undefined = buildSendOptions({
    toChatId, fromChatId: toChatId, messageIds: [1], threadRootId: 0,
    sendCopy: false, removeCaption: false, canRemoveCaption: false,
    silent, scheduleDate, paidMessageStarCount
  });
  if (options !== undefined) {
    req['options'] = options;
  }
  return req;
}

// TDLib 单次 forwardMessages 最多 100 条（超了在发送时才报错，issue #189 追加 3）。
// 按 100 一批切开，且当提供 albumIdByMessageId 时尽量在相册边界切分，避免跨 100 条把同一相册拆散。
export const FORWARD_BATCH_MAX: number = 100;

export function sliceForwardMessageBatches(
  ids: number[], albumIdByMessageId?: Record<number, string>
): number[][] {
  const out: number[][] = [];
  let start: number = 0;
  while (start < ids.length) {
    let end: number = Math.min(start + FORWARD_BATCH_MAX, ids.length);
    if (end < ids.length && albumIdByMessageId !== undefined) {
      const boundaryAlbum: string = albumIdByMessageId[ids[end - 1]] ?? '';
      const nextAlbum: string = albumIdByMessageId[ids[end]] ?? '';
      if (boundaryAlbum !== '' && boundaryAlbum !== '0' && boundaryAlbum === nextAlbum) {
        let backtrack: number = end - 1;
        while (backtrack > start && (albumIdByMessageId[ids[backtrack - 1]] ?? '') === boundaryAlbum) {
          backtrack--;
        }
        // 仅当整个相册长度小于批次上限时才回退到相册起点，避免死循环。
        if (backtrack > start) {
          end = backtrack;
        }
      }
    }
    out.push(ids.slice(start, end));
    start = end;
  }
  return out;
}

export function buildForwardMessagesRequests(input: ForwardMessagesRequestInput): TdRequest[] {
  const whole: TdRequest | null = buildForwardMessagesRequest(input);
  if (whole === null) {
    return [];
  }
  const ids: number[] = whole['message_ids'] as number[];
  const chunks: number[][] = sliceForwardMessageBatches(ids, input.albumIdByMessageId);
  const out: TdRequest[] = [];
  for (let i: number = 0; i < chunks.length; i++) {
    const batch: TdRequest = { '@type': 'forwardMessages' };
    batch['chat_id'] = whole['chat_id'];
    if (whole['topic_id'] !== undefined) {
      batch['topic_id'] = whole['topic_id'];
    }
    batch['from_chat_id'] = whole['from_chat_id'];
    batch['message_ids'] = chunks[i];
    batch['send_copy'] = whole['send_copy'];
    batch['remove_caption'] = whole['remove_caption'];
    if (whole['options'] !== undefined) {
      batch['options'] = whole['options'];
    }
    out.push(batch);
  }
  return out;
}
