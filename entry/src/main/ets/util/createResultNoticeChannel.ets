// 新建群组/频道完成进入会话后的结果提示通道。
//
// 仅在内存保存最近一次创建且存在「部分成员未加入 / 频道异步邀请进行中、限流、失败或待确认」
// 的提示卡，严格按 chatId + sessionEpoch 归属展示，避免错绑到其他会话或跨账号串味。

export type CreateResultNoticeKind =
  'group_partial' |
  'channel_partial' |
  'channel_invite_pending' |
  'channel_invite_rate_limited' |
  'channel_invite_failed' |
  'channel_invite_uncertain';

export interface CreateResultNotice {
  chatId: number;
  kind: CreateResultNoticeKind;
  isChannel: boolean;
  failedCount: number;
  failedNames: string[];
  invitedCount: number;
  sessionEpoch: number;
  createdAtMs: number;
}

const NOTICE_TTL_MS: number = 5 * 60 * 1000;
const noticesByChat: Map<number, CreateResultNotice> = new Map<number, CreateResultNotice>();
let noticeListeners: Array<() => void> = [];

function pruneExpiredNotices(nowMs: number): void {
  const expired: number[] = [];
  noticesByChat.forEach((notice: CreateResultNotice, chatId: number): void => {
    if (nowMs - notice.createdAtMs > NOTICE_TTL_MS) {
      expired.push(chatId);
    }
  });
  for (const chatId of expired) {
    noticesByChat.delete(chatId);
  }
}

function notifyNoticeListeners(): void {
  const snapshot = noticeListeners.slice();
  for (const listener of snapshot) {
    listener();
  }
}

export function publishCreateResultNotice(notice: CreateResultNotice): void {
  if (notice.chatId === 0) {
    return;
  }
  pruneExpiredNotices(Date.now());
  noticesByChat.set(notice.chatId, notice);
  notifyNoticeListeners();
}

export function getCreateResultNotice(chatId: number, sessionEpoch: number): CreateResultNotice | null {
  if (chatId === 0) {
    return null;
  }
  pruneExpiredNotices(Date.now());
  const notice = noticesByChat.get(chatId);
  if (notice === undefined) {
    return null;
  }
  if (notice.sessionEpoch !== sessionEpoch) {
    return null;
  }
  return notice;
}

export function dismissCreateResultNotice(chatId: number): void {
  if (noticesByChat.delete(chatId)) {
    notifyNoticeListeners();
  }
}

export function clearAllCreateResultNotices(): void {
  if (noticesByChat.size > 0) {
    noticesByChat.clear();
    notifyNoticeListeners();
  }
}

export function subscribeCreateResultNotice(listener: () => void): () => void {
  noticeListeners = [...noticeListeners, listener];
  return (): void => {
    noticeListeners = noticeListeners.filter((item: () => void): boolean => item !== listener);
  };
}
