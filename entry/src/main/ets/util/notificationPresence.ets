// 当前正在阅读的会话与类型化范围登记（Navigation 切页时新页 onShown 可能早于旧页 hide/dispose，
// 因此用单调 owner 令牌避免旧页晚到误清当前页状态）。
// 同时支持论坛话题列表 / 频道私信收件箱等列表态登记：只抑制列表自身可直接更新的条目。

export type NoticeListScopeKind = 'forumList' | 'directInbox' | 'archive';

let visibleOwner: number = 0;
let visibleSlotId: string = '';
let visibleChatId: number = 0;
let visibleScopeKey: string = 'chat';

let listOwner: number = 0;
let listSlotId: string = '';
let listChatId: number = 0;
let listKind: NoticeListScopeKind | '' = '';

const presenceListeners: Set<() => void> = new Set<() => void>();

function notifyPresenceChanged(): void {
  presenceListeners.forEach((cb: () => void): void => { cb(); });
}

export function subscribeNoticePresenceChange(cb: () => void): () => void {
  presenceListeners.add(cb);
  return (): void => { presenceListeners.delete(cb); };
}

export function showNoticeChat(
  owner: number, slotId: string, chatId: number, scopeKey: string = 'chat'
): void {
  visibleOwner = owner;
  visibleSlotId = slotId;
  visibleChatId = chatId;
  visibleScopeKey = scopeKey !== '' ? scopeKey : 'chat';
  notifyPresenceChanged();
}

export function hideNoticeChat(owner: number): void {
  if (visibleOwner !== owner) { return; }
  visibleOwner = 0;
  visibleSlotId = '';
  visibleChatId = 0;
  visibleScopeKey = 'chat';
  notifyPresenceChanged();
}

export function isVisibleNoticeChat(slotId: string, chatId: number): boolean {
  return chatId !== 0 && slotId === visibleSlotId && chatId === visibleChatId;
}

// 按类型化范围判断是否已被当前打开的阅读流覆盖：
//   - 当前打开整聊天流（'chat'）→ 覆盖该会话的所有普通消息与同一时间线消息；
//   - 当前仅打开某个具体话题 / 讨论串 / 频道私信 → 只覆盖同一 scopeKey，同群其他话题仍可提醒。
export function isVisibleNoticeScope(
  slotId: string, chatId: number, scopeKey: string = 'chat'
): boolean {
  if (chatId === 0 || slotId !== visibleSlotId || chatId !== visibleChatId) {
    return false;
  }
  if (visibleScopeKey === 'chat') {
    return true;
  }
  return visibleScopeKey === (scopeKey !== '' ? scopeKey : 'chat');
}

export function showNoticeListScope(
  owner: number, slotId: string, chatId: number, kind: NoticeListScopeKind
): void {
  listOwner = owner;
  listSlotId = slotId;
  listChatId = chatId;
  listKind = kind;
  notifyPresenceChanged();
}

export function hideNoticeListScope(owner: number): void {
  if (listOwner !== owner) { return; }
  listOwner = 0;
  listSlotId = '';
  listChatId = 0;
  listKind = '';
  notifyPresenceChanged();
}

export function isVisibleNoticeArchiveList(slotId: string): boolean {
  return listKind === 'archive' && listSlotId === slotId;
}

export function isVisibleNoticeListScope(
  slotId: string, chatId: number, messageScopeKey: string
): boolean {
  if (listKind === '' || slotId !== listSlotId) {
    return false;
  }
  if (listKind === 'archive') {
    return true;
  }
  if (chatId === 0 || chatId !== listChatId) {
    return false;
  }
  if (listKind === 'forumList') {
    return messageScopeKey.startsWith('forum:');
  }
  if (listKind === 'directInbox') {
    return messageScopeKey.startsWith('direct:');
  }
  return false;
}

export function currentVisibleNoticeScope(): string {
  return visibleChatId !== 0 ? `${visibleSlotId}|${visibleChatId}|${visibleScopeKey}` : '';
}
