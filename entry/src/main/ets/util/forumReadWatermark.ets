// 话题已读高水位本地镜像（issue #255）。
//
// 【为什么需要】TDLib 的 ForumTopicManager::read_forum_topic_messages 在收到
// viewMessages(messageSourceForumTopicHistory) 后，仅在本地推进
// last_read_inbox_message_id（不改 unread_count_），并异步发送
// messages.readDiscussion；而返回分区列表时立刻发出的 getForumTopics 会向服务端
// 拉取，可能抢在 readDiscussion 落库前返回旧的 unread_count 与旧的
// last_read_inbox_message_id。同时 updateForumTopic 本身不含 unread_count 字段。
//
// 这里按 (chatId, topicId) 单调记录本地已确认或已观察到的最高
// last_read_inbox_message_id，供 ForumTopicsStore / ForumTopicsPage 实时消标、
// 抵御过期服务端回包，并在切换账号时统一清空。

const MAX_WATERMARKS: number = 512;

export type ForumTopicReadListener = (chatId: number, topicId: number, readInboxId: number) => void;

const watermarks: Map<string, number> = new Map<string, number>();
const listeners: Set<ForumTopicReadListener> = new Set<ForumTopicReadListener>();
const syncedChatHistoryRead: Map<number, number> = new Map<number, number>();

function keyOf(chatId: number, topicId: number): string {
  return `${chatId}:${topicId}`;
}

export function knownForumTopicRead(chatId: number, topicId: number): number {
  if (chatId === 0 || topicId <= 0) {
    return 0;
  }
  return watermarks.get(keyOf(chatId, topicId)) ?? 0;
}

export function noteForumTopicRead(chatId: number, topicId: number, readInboxId: number): boolean {
  if (chatId === 0 || topicId <= 0 || readInboxId <= 0) {
    return false;
  }
  const key: string = keyOf(chatId, topicId);
  const prev: number = watermarks.get(key) ?? 0;
  if (readInboxId <= prev) {
    return false;
  }
  if (watermarks.has(key)) {
    watermarks.delete(key);
  }
  watermarks.set(key, readInboxId);
  if (watermarks.size > MAX_WATERMARKS) {
    const oldest = watermarks.keys().next();
    if (!oldest.done) {
      watermarks.delete(oldest.value);
    }
  }
  listeners.forEach((listener: ForumTopicReadListener): void => {
    try {
      listener(chatId, topicId, readInboxId);
    } catch (_e) {
      // 单个监听异常不得影响其他订阅者
    }
  });
  return true;
}

export function subscribeForumTopicRead(listener: ForumTopicReadListener): () => void {
  listeners.add(listener);
  return (): void => {
    listeners.delete(listener);
  };
}

/**
 * Claims an in-flight/completed chat-history read sync watermark for a forum chat
 * so concurrent topic stores do not send duplicate `viewMessages` requests.
 */
export function claimForumChatHistorySync(chatId: number, readThroughId: number): boolean {
  if (chatId === 0 || readThroughId <= 0) {
    return false;
  }
  const prev: number = syncedChatHistoryRead.get(chatId) ?? 0;
  if (readThroughId <= prev) {
    return false;
  }
  if (syncedChatHistoryRead.has(chatId)) {
    syncedChatHistoryRead.delete(chatId);
  }
  syncedChatHistoryRead.set(chatId, readThroughId);
  if (syncedChatHistoryRead.size > MAX_WATERMARKS) {
    const oldest = syncedChatHistoryRead.keys().next();
    if (!oldest.done) {
      syncedChatHistoryRead.delete(oldest.value);
    }
  }
  return true;
}

/**
 * Rolls back a claimed chat-history sync watermark if the RPC fails so the next reload can retry.
 */
export function rollbackForumChatHistorySync(chatId: number, readThroughId: number): void {
  if (syncedChatHistoryRead.get(chatId) === readThroughId) {
    syncedChatHistoryRead.delete(chatId);
  }
}

export function clearForumReadWatermarks(): void {
  watermarks.clear();
  syncedChatHistoryRead.clear();
}
