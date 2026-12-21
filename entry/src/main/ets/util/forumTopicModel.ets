// 话题模型：配色表、解析、排序（纯函数，有单测）。
//
// 【为什么抽出来】原来这三件事长在 pages/chat/ForumTopicsPage 里，只有话题列表页
// 能用，也没有任何覆盖。2026-09-16 用户要把话题做成**聊天详情页顶栏里的一条横条**
// （形态同首页文件夹条，挂在标题行下面、共用同一块玻璃），横条与列表页必须吃同一份
// 数据、同一套排序——两处各写一份就是"同一个群两个顺序"的 bug 温床。
//
// 【刻意不碰 str() / formatPreview()】一个读资源、一个是另一层的格式化，进了纯函数
// 就没法单测。名字兜底与最后一条消息的预览都由调用方算好传进来。

import { TdObject } from '../tdkit/TdTypes';
import { lastMessageSendStateFrom, refreshOutboxSendState } from '../store/ChatEntry';

// forumTopicIcon.color 的取值集合（TDLib 固定的六色）。从 ForumTopicsPage 原样搬来。
const TOPIC_COLORS: Map<number, string> = new Map([
  [0x6FB9F0, '#6FB9F0'], [0xFFD67E, '#FFD67E'], [0xCB86DB, '#CB86DB'],
  [0x8EEE98, '#8EEE98'], [0xFF93B2, '#FF93B2'], [0xFB6F5F, '#FB6F5F']
]);

const TOPIC_COLOR_FALLBACK: string = '#6FB9F0';

export interface ForumTopicRow {
  threadId: number;
  name: string;
  iconColor: string;
  iconCustomEmojiId?: string;
  iconCustomEmojiPath?: string;
  iconEmoji?: string;
  isGeneral: boolean;
  isClosed: boolean;
  isPinned: boolean;
  isHidden?: boolean;
  unreadCount: number;
  lastMessageText: string;
  lastMessageDate?: number;
  lastMessageId?: number;
  lastReadInboxId?: number;
  lastReadOutboxId?: number;
  lastMessageSendState?: string;
  lastSenderName?: string;
  lastMessageThumb?: string;
  isMuted?: boolean;
}

// 话题未读数水位校正：TDLib 在读完话题后本地仍可能短暂保留旧的 unread_count
// （ForumTopicManager::read_forum_topic_messages 传入 unread_count = -1，且
// getForumTopics 可能抢在异步 messages.readDiscussion 落库前返回旧值），
// 只要已读高水位覆盖到最新一条消息，未读数就必然是 0。
export function effectiveTopicUnread(
  rawUnread: number, lastReadInboxId: number, lastMessageId: number
): number {
  if (rawUnread <= 0) {
    return 0;
  }
  if (lastMessageId > 0 && lastReadInboxId >= lastMessageId) {
    return 0;
  }
  return rawUnread;
}

// 从 TDLib message 对象中提取论坛话题 ID（messageTopicForum）。
export function topicIdOfMessage(message: TdObject | undefined): number {
  if (message === undefined) {
    return 0;
  }
  const topic = message['topic_id'] as TdObject | undefined;
  if (topic === undefined || topic['@type'] !== 'messageTopicForum') {
    return 0;
  }
  return (topic['forum_topic_id'] as number | undefined) ?? 0;
}

// 服务端给了六色之外的值也要画得出来：空串会让胶囊变透明。
export function topicIconColor(colorValue: number): string {
  return TOPIC_COLORS.get(colorValue) ?? TOPIC_COLOR_FALLBACK;
}

function normalizeCustomEmojiId(raw: Object | undefined): string {
  if (raw === undefined || raw === null) {
    return '';
  }
  const strVal: string = `${raw}`.trim();
  return strVal === '' || strVal === '0' ? '' : strVal;
}

function topicIsMuted(notificationSettings: TdObject | undefined): boolean {
  if (notificationSettings === undefined) {
    return false;
  }
  if ((notificationSettings['use_default_mute_for'] as boolean | undefined) === true) {
    return false;
  }
  return ((notificationSettings['mute_for'] as number | undefined) ?? 0) > 0;
}

// 话题名本身已经以 Emoji / 特殊符号开头时（例如 "📣 公告"、"⁉️ 常见问题"），
// 在无自定义 emoji 图标时不再重复叠加首字母彩色方框。
export function startsWithEmojiSymbol(name: string): boolean {
  const trimmed: string = name.trim();
  if (trimmed === '') {
    return false;
  }
  const cp: number = trimmed.codePointAt(0) ?? 0;
  return cp >= 0x1F000 || (cp >= 0x2000 && cp <= 0x3300);
}

// 半份 update、老版本服务端都可能缺字段：缺了就给中性值，threadId=0 由调用方过滤，
// 绝不能让一条坏数据把整条横条搞崩。
export function parseForumTopic(
  topic: TdObject, fallbackName: string, preview: string,
  lastSenderName: string = '', lastMessageThumb: string = ''
): ForumTopicRow {
  const info = topic['info'] as TdObject | undefined;
  const threadId: number = info !== undefined
    ? ((info['forum_topic_id'] as number | undefined) ?? 0) : 0;
  const name: string = info !== undefined
    ? ((info['name'] as string | undefined) ?? '') : '';
  const icon = info !== undefined ? info['icon'] as TdObject | undefined : undefined;
  const colorValue: number = icon !== undefined
    ? ((icon['color'] as number | undefined) ?? 0) : 0;
  const customEmojiId: string = icon !== undefined
    ? normalizeCustomEmojiId(icon['custom_emoji_id']) : '';
  const lastMsg = topic['last_message'] as TdObject | undefined;
  const lastDate: number = lastMsg !== undefined && lastMsg !== null
    ? ((lastMsg['date'] as number | undefined) ?? 0) : 0;
  const lastMsgId: number = lastMsg !== undefined && lastMsg !== null
    ? ((lastMsg['id'] as number | undefined) ?? 0) : 0;
  const lastReadInboxId: number = (topic['last_read_inbox_message_id'] as number | undefined) ?? 0;
  const lastReadOutboxId: number = (topic['last_read_outbox_message_id'] as number | undefined) ?? 0;
  const rawUnread: number = (topic['unread_count'] as number | undefined) ?? 0;
  const notif = topic['notification_settings'] as TdObject | undefined;
  return {
    threadId: threadId,
    name: name !== '' ? name : fallbackName,
    iconColor: topicIconColor(colorValue),
    iconCustomEmojiId: customEmojiId,
    iconCustomEmojiPath: '',
    iconEmoji: '',
    isGeneral: info !== undefined
      ? ((info['is_general'] as boolean | undefined) ?? false) : false,
    isClosed: info !== undefined
      ? ((info['is_closed'] as boolean | undefined) ?? false) : false,
    isPinned: (topic['is_pinned'] as boolean | undefined) ?? false,
    isHidden: info !== undefined
      ? ((info['is_hidden'] as boolean | undefined) ?? false) : false,
    unreadCount: effectiveTopicUnread(rawUnread, lastReadInboxId, lastMsgId),
    lastMessageText: preview,
    lastMessageDate: lastDate,
    lastMessageId: lastMsgId,
    lastReadInboxId: lastReadInboxId,
    lastReadOutboxId: lastReadOutboxId,
    lastMessageSendState: lastMessageSendStateFrom(lastMsg ?? null, lastReadOutboxId, false, 'supergroup'),
    lastSenderName: lastSenderName,
    lastMessageThumb: lastMessageThumb,
    isMuted: topicIsMuted(notif)
  };
}

// 置顶在前，其余保持服务端顺序（getForumTopics 已按活跃度排好）。
// **不就地改入参**：横条与列表页吃同一份数组，就地排序会让另一侧莫名换序。
export function sortTopicRows(rows: ForumTopicRow[]): ForumTopicRow[] {
  const pinned: ForumTopicRow[] = rows.filter((row: ForumTopicRow): boolean => row.isPinned);
  const rest: ForumTopicRow[] = rows.filter((row: ForumTopicRow): boolean => !row.isPinned);
  return [...pinned, ...rest];
}

// ── 实时更新 ────────────────────────────────────────────────────────────
// 两段都是从 pages/chat/ForumTopicsPage 的 onTopicInfoUpdate / onTopicUpdate 逐字
// 搬来的语义（只把 this.rows / this.chatId 换成入参）。横条与列表页共用这一套，
// 两处各写一份必然漂移。
//
// **不是本会话的更新原样返回同一个数组引用**：调用方据此跳过发布——否则每个论坛群
// 的每条 update 都会惊动所有打开着的话题横条。同理，命中不到话题 id 时那一行仍是
// 同一个对象，LazyForEach 不会白重建它。

// updateForumTopicInfo：名字与关闭状态。
export function applyTopicInfoUpdate(
  rows: ForumTopicRow[], chatId: number, u: TdObject
): ForumTopicRow[] {
  const info = u['info'] as TdObject | undefined;
  if (info === undefined || ((info['chat_id'] as number | undefined) ?? 0) !== chatId) {
    return rows;
  }
  const topicId: number = (info['forum_topic_id'] as number | undefined) ?? 0;
  const icon = info['icon'] as TdObject | undefined;
  return sortTopicRows(rows.map((row: ForumTopicRow): ForumTopicRow => {
    if (row.threadId !== topicId) {
      return row;
    }
    const nextCustomId: string = icon !== undefined && icon['custom_emoji_id'] !== undefined
      ? normalizeCustomEmojiId(icon['custom_emoji_id'])
      : (row.iconCustomEmojiId ?? '');
    const sameCustomId: boolean = nextCustomId === (row.iconCustomEmojiId ?? '');
    const next: ForumTopicRow = {
      threadId: row.threadId,
      name: (info['name'] as string | undefined) ?? row.name,
      iconColor: icon !== undefined && icon['color'] !== undefined
        ? topicIconColor((icon['color'] as number | undefined) ?? 0)
        : row.iconColor,
      iconCustomEmojiId: nextCustomId,
      iconCustomEmojiPath: sameCustomId ? (row.iconCustomEmojiPath ?? '') : '',
      iconEmoji: sameCustomId ? (row.iconEmoji ?? '') : '',
      isGeneral: row.isGeneral,
      isClosed: (info['is_closed'] as boolean | undefined) ?? row.isClosed,
      isPinned: row.isPinned,
      isHidden: (info['is_hidden'] as boolean | undefined) ?? (row.isHidden ?? false),
      unreadCount: row.unreadCount,
      lastMessageText: row.lastMessageText,
      lastMessageDate: row.lastMessageDate ?? 0,
      lastMessageId: row.lastMessageId ?? 0,
      lastReadInboxId: row.lastReadInboxId ?? 0,
      lastReadOutboxId: row.lastReadOutboxId ?? 0,
      lastMessageSendState: row.lastMessageSendState ?? 'none',
      lastSenderName: row.lastSenderName ?? '',
      lastMessageThumb: row.lastMessageThumb ?? '',
      isMuted: row.isMuted ?? false
    };
    return next;
  }));
}

// updateForumTopic：扁平推送，含 is_pinned / last_read_inbox_message_id /
// last_read_outbox_message_id / notification_settings（TDLib 中不含 unread_count）。
// 同步推进 lastReadInboxId；已读水位覆盖最新消息时立即归零未读数。
// 没有任何行发生变化时原样返回入参引用，避免 TDLib 拉列表回声导致无谓重绘。
export function applyTopicUpdate(
  rows: ForumTopicRow[], chatId: number, u: TdObject
): ForumTopicRow[] {
  if (((u['chat_id'] as number | undefined) ?? 0) !== chatId) {
    return rows;
  }
  const topicId: number = (u['forum_topic_id'] as number | undefined) ?? 0;
  const isPinnedRaw = u['is_pinned'] as boolean | undefined;
  const unreadRaw = u['unread_count'] as number | undefined;
  const readInboxRaw = u['last_read_inbox_message_id'] as number | undefined;
  const readOutboxRaw = u['last_read_outbox_message_id'] as number | undefined;
  const notifRaw = u['notification_settings'] as TdObject | undefined;
  let changed: boolean = false;
  const mapped: ForumTopicRow[] = rows.map((row: ForumTopicRow): ForumTopicRow => {
    if (row.threadId !== topicId) {
      return row;
    }
    const nextPinned: boolean = isPinnedRaw !== undefined ? isPinnedRaw : row.isPinned;
    const prevReadInboxId: number = row.lastReadInboxId ?? 0;
    const nextReadInboxId: number = readInboxRaw !== undefined
      ? Math.max(prevReadInboxId, readInboxRaw) : prevReadInboxId;
    const prevReadOutboxId: number = row.lastReadOutboxId ?? 0;
    const nextReadOutboxId: number = readOutboxRaw !== undefined
      ? Math.max(prevReadOutboxId, readOutboxRaw) : prevReadOutboxId;
    const lastMessageId: number = row.lastMessageId ?? 0;
    const baseUnread: number = unreadRaw !== undefined ? unreadRaw : row.unreadCount;
    const nextUnread: number = effectiveTopicUnread(baseUnread, nextReadInboxId, lastMessageId);
    const nextSendState: string = refreshOutboxSendState(
      row.lastMessageSendState, lastMessageId, nextReadOutboxId, false, 'supergroup');
    const nextMuted: boolean = notifRaw !== undefined ? topicIsMuted(notifRaw) : (row.isMuted ?? false);
    if (nextPinned === row.isPinned &&
      nextReadInboxId === prevReadInboxId &&
      nextReadOutboxId === prevReadOutboxId &&
      nextUnread === row.unreadCount &&
      nextSendState === (row.lastMessageSendState ?? 'none') &&
      nextMuted === (row.isMuted ?? false)) {
      return row;
    }
    changed = true;
    const next: ForumTopicRow = {
      threadId: row.threadId, name: row.name, iconColor: row.iconColor,
      iconCustomEmojiId: row.iconCustomEmojiId ?? '',
      iconCustomEmojiPath: row.iconCustomEmojiPath ?? '',
      iconEmoji: row.iconEmoji ?? '',
      isGeneral: row.isGeneral, isClosed: row.isClosed,
      isPinned: nextPinned,
      isHidden: row.isHidden ?? false,
      unreadCount: nextUnread,
      lastMessageText: row.lastMessageText,
      lastMessageDate: row.lastMessageDate ?? 0,
      lastMessageId: lastMessageId,
      lastReadInboxId: nextReadInboxId,
      lastReadOutboxId: nextReadOutboxId,
      lastMessageSendState: nextSendState,
      lastSenderName: row.lastSenderName ?? '',
      lastMessageThumb: row.lastMessageThumb ?? '',
      isMuted: nextMuted
    };
    return next;
  });
  return changed ? sortTopicRows(mapped) : rows;
}

// 服务端拉回的单个话题行与本地已确认的已读高水位对账：
// 若 getForumTopics 抢在异步 messages.readDiscussion 落库前返回了旧水位，保留更高水位
// 并在覆盖到最新消息时维持 unreadCount = 0。
export function reconcileTopicRowWithReadWatermark(
  row: ForumTopicRow, knownReadInboxId: number
): ForumTopicRow {
  const prevRead: number = row.lastReadInboxId ?? 0;
  if (knownReadInboxId <= prevRead) {
    return row;
  }
  const lastMsgId: number = row.lastMessageId ?? 0;
  const nextUnread: number = effectiveTopicUnread(row.unreadCount, knownReadInboxId, lastMsgId);
  return {
    threadId: row.threadId,
    name: row.name,
    iconColor: row.iconColor,
    iconCustomEmojiId: row.iconCustomEmojiId ?? '',
    iconCustomEmojiPath: row.iconCustomEmojiPath ?? '',
    iconEmoji: row.iconEmoji ?? '',
    isGeneral: row.isGeneral,
    isClosed: row.isClosed,
    isPinned: row.isPinned,
    isHidden: row.isHidden ?? false,
    unreadCount: nextUnread,
    lastMessageText: row.lastMessageText,
    lastMessageDate: row.lastMessageDate ?? 0,
    lastMessageId: lastMsgId,
    lastReadInboxId: knownReadInboxId,
    lastReadOutboxId: row.lastReadOutboxId ?? 0,
    lastMessageSendState: row.lastMessageSendState ?? 'none',
    lastSenderName: row.lastSenderName ?? '',
    lastMessageThumb: row.lastMessageThumb ?? '',
    isMuted: row.isMuted ?? false
  };
}

// 本地确认读到某条消息后，立即就地推进列表中对应话题的已读水位并消标。
export function applyLocalTopicRead(
  rows: ForumTopicRow[], topicId: number, readInboxId: number
): ForumTopicRow[] {
  if (topicId <= 0 || readInboxId <= 0) {
    return rows;
  }
  let changed: boolean = false;
  const next: ForumTopicRow[] = rows.map((row: ForumTopicRow): ForumTopicRow => {
    if (row.threadId !== topicId) {
      return row;
    }
    const reconciled: ForumTopicRow = reconcileTopicRowWithReadWatermark(row, readInboxId);
    if (reconciled === row) {
      return row;
    }
    changed = true;
    return reconciled;
  });
  return changed ? next : rows;
}

// 单话题 getForumTopic 刷新回包：就地替换对应行（沿用已解析的自定义 emoji 图标），
// 若此前列表中没有该话题则插在最前并按置顶排序。
export function replaceForumTopicRow(
  rows: ForumTopicRow[], updated: ForumTopicRow
): ForumTopicRow[] {
  if (updated.threadId <= 0) {
    return rows;
  }
  let found: boolean = false;
  const mapped: ForumTopicRow[] = rows.map((row: ForumTopicRow): ForumTopicRow => {
    if (row.threadId !== updated.threadId) {
      return row;
    }
    found = true;
    const sameCustomId: boolean = (row.iconCustomEmojiId ?? '') === (updated.iconCustomEmojiId ?? '') &&
      (updated.iconCustomEmojiId ?? '') !== '';
    const keepPath: string = (updated.iconCustomEmojiPath ?? '') !== ''
      ? (updated.iconCustomEmojiPath ?? '') : (sameCustomId ? (row.iconCustomEmojiPath ?? '') : '');
    const keepEmoji: string = (updated.iconEmoji ?? '') !== ''
      ? (updated.iconEmoji ?? '') : (sameCustomId ? (row.iconEmoji ?? '') : '');
    return {
      threadId: updated.threadId,
      name: updated.name,
      iconColor: updated.iconColor,
      iconCustomEmojiId: updated.iconCustomEmojiId ?? '',
      iconCustomEmojiPath: keepPath,
      iconEmoji: keepEmoji,
      isGeneral: updated.isGeneral,
      isClosed: updated.isClosed,
      isPinned: updated.isPinned,
      isHidden: updated.isHidden ?? (row.isHidden ?? false),
      unreadCount: updated.unreadCount,
      lastMessageText: updated.lastMessageText,
      lastMessageDate: updated.lastMessageDate ?? 0,
      lastMessageId: updated.lastMessageId ?? 0,
      lastReadInboxId: updated.lastReadInboxId ?? 0,
      lastReadOutboxId: updated.lastReadOutboxId ?? 0,
      lastMessageSendState: updated.lastMessageSendState ?? 'none',
      lastSenderName: updated.lastSenderName ?? '',
      lastMessageThumb: updated.lastMessageThumb ?? '',
      isMuted: updated.isMuted ?? false
    };
  });
  if (!found) {
    return sortTopicRows([updated, ...mapped]);
  }
  return sortTopicRows(mapped);
}

// 自定义 emoji 图标解析回调后就地更新对应行；没有任何行变化时返回原数组引用。
export function applyTopicCustomEmoji(
  rows: ForumTopicRow[], customEmojiId: string, path: string, emoji: string
): ForumTopicRow[] {
  if (customEmojiId === '') {
    return rows;
  }
  let changed: boolean = false;
  const next: ForumTopicRow[] = rows.map((row: ForumTopicRow): ForumTopicRow => {
    if ((row.iconCustomEmojiId ?? '') !== customEmojiId) {
      return row;
    }
    const nextPath: string = path !== '' ? path : (row.iconCustomEmojiPath ?? '');
    const nextEmoji: string = emoji !== '' ? emoji : (row.iconEmoji ?? '');
    if (nextPath === (row.iconCustomEmojiPath ?? '') && nextEmoji === (row.iconEmoji ?? '')) {
      return row;
    }
    changed = true;
    return {
      threadId: row.threadId,
      name: row.name,
      iconColor: row.iconColor,
      iconCustomEmojiId: row.iconCustomEmojiId ?? '',
      iconCustomEmojiPath: nextPath,
      iconEmoji: nextEmoji,
      isGeneral: row.isGeneral,
      isClosed: row.isClosed,
      isPinned: row.isPinned,
      isHidden: row.isHidden ?? false,
      unreadCount: row.unreadCount,
      lastMessageText: row.lastMessageText,
      lastMessageDate: row.lastMessageDate ?? 0,
      lastMessageId: row.lastMessageId ?? 0,
      lastReadInboxId: row.lastReadInboxId ?? 0,
      lastReadOutboxId: row.lastReadOutboxId ?? 0,
      lastMessageSendState: row.lastMessageSendState ?? 'none',
      lastSenderName: row.lastSenderName ?? '',
      lastMessageThumb: row.lastMessageThumb ?? '',
      isMuted: row.isMuted ?? false
    };
  });
  return changed ? next : rows;
}

// 顶栏话题横条显不显示：有话题，或者允许用户新建（一个话题都没有时「新建」入口也在横条上）。
export function topicBarShown(rowCount: number, canCreate: boolean): boolean {
  return rowCount > 0 || canCreate;
}

// 删掉一个话题之后该落在哪：删的不是正在看的就不动；是的话落到剩下的第一个（排序已是
// 置顶优先，与横条一致）；删光了回到整段会话（0）。
export function topicAfterDelete(rows: ForumTopicRow[], deletedId: number, currentId: number): number {
  if (deletedId !== currentId) {
    return currentId;
  }
  const next: ForumTopicRow | undefined =
    rows.find((row: ForumTopicRow): boolean => row.threadId !== deletedId);
  return next !== undefined ? next.threadId : 0;
}

export interface ForumParentUnreadSyncInput {
  query: string;
  rows: ForumTopicRow[];
  hasMoreTopics: boolean;
  hasPendingTopicRefresh: boolean;
  chatRawUnreadCount: number;
  chatUnreadCount: number;
  chatLastMessageId: number;
  chatLastReadInboxId: number;
}

export interface ForumParentUnreadDecision {
  covered: boolean;
  topicUnreadSum: number;
  chatHistoryReadThroughId: number;
  calibratedUnreadCount: number;
}

export interface ForumUnreadOverride {
  unreadCount: number;
  rawUnreadCount: number;
  lastMessageId: number;
  lastReadInboxId: number;
}

export interface ForumUnreadOverrideStep {
  unreadCount: number;
  nextOverride: ForumUnreadOverride | null;
}

/**
 * Determines whether a `getForumTopics` response has remaining un-fetched pages.
 */
export function forumTopicsHasMore(res: TdObject, returnedCount: number): boolean {
  const nextDate: number = (res['next_offset_date'] as number | undefined) ?? 0;
  const nextMsgId: number = (res['next_offset_message_id'] as number | undefined) ?? 0;
  const nextTopicId: number = (res['next_offset_forum_topic_id'] as number | undefined) ?? 0;
  if (nextDate > 0 || nextMsgId > 0 || nextTopicId > 0) {
    return true;
  }
  const totalCount: number = (res['total_count'] as number | undefined) ?? 0;
  return totalCount > 0 && returnedCount < totalCount;
}

/**
 * Decides whether a forum supergroup's parent unread count should be calibrated
 * from topic counts or synced up to the chat history read watermark via TDLib.
 */
export function decideForumParentUnread(input: ForumParentUnreadSyncInput): ForumParentUnreadDecision {
  if (input.query.trim() !== '' || input.rows.length === 0) {
    return {
      covered: false,
      topicUnreadSum: 0,
      chatHistoryReadThroughId: 0,
      calibratedUnreadCount: -1
    };
  }
  let topicUnreadSum: number = 0;
  let maxTopicLastMessageId: number = 0;
  let oldestUnpinnedLastMessageId: number = 0;
  for (const row of input.rows) {
    topicUnreadSum += Math.max(0, row.unreadCount);
    const lastId: number = row.lastMessageId ?? 0;
    if (lastId > maxTopicLastMessageId) {
      maxTopicLastMessageId = lastId;
    }
    if (!row.isPinned && lastId > 0 &&
      (oldestUnpinnedLastMessageId === 0 || lastId < oldestUnpinnedLastMessageId)) {
      oldestUnpinnedLastMessageId = lastId;
    }
  }
  const covered: boolean = !input.hasMoreTopics ||
    (oldestUnpinnedLastMessageId > 0 && input.chatLastReadInboxId > 0 &&
      oldestUnpinnedLastMessageId <= input.chatLastReadInboxId);
  if (!covered) {
    return {
      covered: false,
      topicUnreadSum,
      chatHistoryReadThroughId: 0,
      calibratedUnreadCount: -1
    };
  }
  if (input.hasPendingTopicRefresh) {
    return {
      covered: true,
      topicUnreadSum,
      chatHistoryReadThroughId: 0,
      calibratedUnreadCount: -1
    };
  }
  const baseRaw: number = Math.max(input.chatRawUnreadCount, input.chatUnreadCount);
  if (topicUnreadSum === 0) {
    if (baseRaw <= 0 || input.chatLastMessageId <= 0 || maxTopicLastMessageId <= 0) {
      return {
        covered: true,
        topicUnreadSum: 0,
        chatHistoryReadThroughId: 0,
        calibratedUnreadCount: -1
      };
    }
    const targetReadId: number = Math.min(input.chatLastMessageId, maxTopicLastMessageId);
    const chatHistoryReadThroughId: number = targetReadId > input.chatLastReadInboxId ? targetReadId : 0;
    const calibratedUnreadCount: number = maxTopicLastMessageId >= input.chatLastMessageId ? 0 : -1;
    return {
      covered: true,
      topicUnreadSum: 0,
      chatHistoryReadThroughId,
      calibratedUnreadCount
    };
  }
  const rawUnread: number = input.chatRawUnreadCount > 0 ? input.chatRawUnreadCount : input.chatUnreadCount;
  const calibratedUnreadCount: number = (rawUnread > 0 && topicUnreadSum < rawUnread) ? topicUnreadSum : -1;
  return {
    covered: true,
    topicUnreadSum,
    chatHistoryReadThroughId: 0,
    calibratedUnreadCount
  };
}

/**
 * Reconciles a locally calibrated forum unread override across incoming worker chat snapshots.
 */
export function reconcileForumUnreadOverride(
  override: ForumUnreadOverride,
  entryUnread: number,
  entryRawUnread: number,
  entryLastMessageId: number,
  entryLastReadInboxId: number
): ForumUnreadOverrideStep {
  if (entryUnread <= 0 || entryLastReadInboxId > override.lastReadInboxId) {
    return { unreadCount: entryUnread, nextOverride: null };
  }
  let nextCount: number = override.unreadCount;
  if (entryLastMessageId > override.lastMessageId && entryRawUnread > override.rawUnreadCount) {
    nextCount += (entryRawUnread - override.rawUnreadCount);
  }
  if (nextCount >= entryUnread) {
    return { unreadCount: entryUnread, nextOverride: null };
  }
  const clamped: number = Math.max(0, Math.min(nextCount, entryUnread));
  return {
    unreadCount: clamped,
    nextOverride: {
      unreadCount: clamped,
      rawUnreadCount: entryRawUnread,
      lastMessageId: Math.max(override.lastMessageId, entryLastMessageId),
      lastReadInboxId: entryLastReadInboxId
    }
  };
}
