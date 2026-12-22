import { searchHit } from './searchPresentation';

export type InboxFilterMode = 'all' | 'unread';

export type InboxViewState =
  'initial_loading' |
  'initial_error' |
  'empty_inbox' |
  'empty_can_more' |
  'empty_more_error' |
  'empty_search_can_more' |
  'empty_search_more_error' |
  'empty_search_done' |
  'empty_unread_can_more' |
  'empty_unread_more_error' |
  'empty_unread_done' |
  'list';

export type InboxTailState = 'none' | 'more_error' | 'more_loading' | 'more_button' | 'end_reached';

export interface InboxTopicItem {
  id: number;
  title: string;
  lastMessageText: string;
  unreadCount: number;
  isMarkedUnread: boolean;
}

export interface InboxLoadMeta {
  state: string;
  loadingMore: boolean;
  allLoaded: boolean;
  loadMoreError: boolean;
}

export const INBOX_CONTENT_MAX_W: number = 402;
export const INBOX_SIDE_PADDING_REGULAR: number = 22;
export const INBOX_SIDE_PADDING_COMPACT: number = 16;
export const INBOX_AVATAR_SIZE_REGULAR: number = 50;
export const INBOX_AVATAR_SIZE_COMPACT: number = 46;
export const INBOX_COMPACT_BREAKPOINT_VP: number = 360;

export function isInboxTopicUnread(row: InboxTopicItem): boolean {
  return row.unreadCount > 0 || row.isMarkedUnread;
}

// Preserves original order strictly; does not re-sort by unread count.
export function filterDirectMessagesTopics<T extends InboxTopicItem>(
  rows: T[],
  filter: InboxFilterMode,
  query: string
): T[] {
  const unreadOnly: boolean = filter === 'unread';
  const needle: string = query.trim();
  if (!unreadOnly && needle === '') {
    return rows.slice();
  }
  const result: T[] = [];
  for (let i = 0; i < rows.length; i++) {
    const row: T = rows[i];
    if (unreadOnly && !isInboxTopicUnread(row)) {
      continue;
    }
    if (needle !== '') {
      const titleMatch: boolean = searchHit(row.title, needle);
      const msgMatch: boolean = searchHit(row.lastMessageText, needle);
      if (!titleMatch && !msgMatch) {
        continue;
      }
    }
    result.push(row);
  }
  return result;
}

export function resolveInboxViewState(
  totalCount: number,
  matchedCount: number,
  meta: InboxLoadMeta,
  filter: InboxFilterMode,
  query: string
): InboxViewState {
  if (totalCount === 0) {
    if (meta.state === 'loading') {
      return 'initial_loading';
    }
    if (meta.state === 'error') {
      return 'initial_error';
    }
    if (!meta.allLoaded) {
      return meta.loadMoreError ? 'empty_more_error' : 'empty_can_more';
    }
    return 'empty_inbox';
  }
  if (matchedCount > 0) {
    return 'list';
  }
  const hasQuery: boolean = query.trim() !== '';
  if (hasQuery) {
    if (meta.allLoaded) {
      return 'empty_search_done';
    }
    return meta.loadMoreError ? 'empty_search_more_error' : 'empty_search_can_more';
  }
  if (filter === 'unread') {
    if (meta.allLoaded) {
      return 'empty_unread_done';
    }
    return meta.loadMoreError ? 'empty_unread_more_error' : 'empty_unread_can_more';
  }
  if (!meta.allLoaded) {
    return meta.loadMoreError ? 'empty_more_error' : 'empty_can_more';
  }
  return 'empty_inbox';
}

export function resolveInboxTailState(
  meta: InboxLoadMeta,
  searchOpen: boolean,
  filter: InboxFilterMode,
  totalCount: number,
  matchedCount: number
): InboxTailState {
  if (totalCount === 0 || matchedCount === 0) {
    return 'none';
  }
  if (meta.loadMoreError) {
    return 'more_error';
  }
  if (meta.loadingMore) {
    return 'more_loading';
  }
  if (meta.allLoaded) {
    return 'end_reached';
  }
  if (searchOpen || filter === 'unread') {
    return 'more_button';
  }
  return 'none';
}

// When returning from a topic that disappeared from the filtered list (e.g., marked read
// inside Unread filter), anchor to the nearest surviving neighbor topic ID.
export function resolveReturnAnchorTopicId(
  prevVisibleIds: number[],
  openedTopicId: number,
  nextVisibleRows: InboxTopicItem[]
): number {
  if (openedTopicId === 0 || nextVisibleRows.length === 0) {
    return 0;
  }
  const nextIds: Set<number> = new Set<number>();
  for (let i = 0; i < nextVisibleRows.length; i++) {
    const id = nextVisibleRows[i].id;
    if (id === openedTopicId) {
      return 0;
    }
    nextIds.add(id);
  }
  const prevIdx: number = prevVisibleIds.indexOf(openedTopicId);
  if (prevIdx < 0) {
    return 0;
  }
  for (let i = prevIdx + 1; i < prevVisibleIds.length; i++) {
    if (nextIds.has(prevVisibleIds[i])) {
      return prevVisibleIds[i];
    }
  }
  for (let i = prevIdx - 1; i >= 0; i--) {
    if (nextIds.has(prevVisibleIds[i])) {
      return prevVisibleIds[i];
    }
  }
  return nextVisibleRows[0].id;
}

export function resolveReturnAnchorIndex(
  prevVisibleIds: number[],
  openedTopicId: number,
  nextVisibleRows: InboxTopicItem[]
): number {
  const targetId: number = resolveReturnAnchorTopicId(prevVisibleIds, openedTopicId, nextVisibleRows);
  if (targetId === 0) {
    return -1;
  }
  for (let i = 0; i < nextVisibleRows.length; i++) {
    if (nextVisibleRows[i].id === targetId) {
      return i;
    }
  }
  return -1;
}

export function inboxExcerptLeadChars(
  paneWidthVp: number,
  sidePadding: number,
  avatarSize: number,
  fontSizeFp: number,
  rightReserveVp: number,
  query: string
): number {
  const effectivePane: number = paneWidthVp > 0 ? paneWidthVp : INBOX_CONTENT_MAX_W;
  const contentWidth: number = Math.min(Math.max(0, effectivePane - sidePadding * 2), INBOX_CONTENT_MAX_W);
  const textWidth: number = Math.max(0, contentWidth - avatarSize - 13 - rightReserveVp);
  const safeFont: number = fontSizeFp > 0 ? fontSizeFp : 16;
  const cjkCapacity: number = Math.floor(textWidth / safeFont);
  const queryLen: number = Math.min(6, query.trim().length);
  return Math.max(3, Math.min(12, cjkCapacity - queryLen - 3));
}

export function shouldOpenDirectMessagesInbox(
  params: Record<string, Object> | undefined,
  isAdministered: boolean
): boolean {
  if (!isAdministered) {
    return false;
  }
  if (params === undefined) {
    return true;
  }
  const directId = (params['directMessagesTopicId'] as number | undefined) ?? 0;
  const forumId = (params['forumTopicId'] as number | undefined) ?? 0;
  const threadId = (params['threadRootId'] as number | undefined) ?? 0;
  const jumpTo = (params['jumpTo'] as number | undefined) ?? 0;
  return directId === 0 && forumId === 0 && threadId === 0 && jumpTo === 0;
}

export function inboxHorizontalPadding(screenWidthVp: number): number {
  if (screenWidthVp < INBOX_COMPACT_BREAKPOINT_VP) {
    return INBOX_SIDE_PADDING_COMPACT;
  }
  if (screenWidthVp <= INBOX_CONTENT_MAX_W + INBOX_SIDE_PADDING_REGULAR * 2) {
    return INBOX_SIDE_PADDING_REGULAR;
  }
  return Math.max(INBOX_SIDE_PADDING_REGULAR, Math.floor((screenWidthVp - INBOX_CONTENT_MAX_W) / 2));
}

export function inboxAvatarSize(screenWidthVp: number): number {
  return screenWidthVp < INBOX_COMPACT_BREAKPOINT_VP
    ? INBOX_AVATAR_SIZE_COMPACT
    : INBOX_AVATAR_SIZE_REGULAR;
}

export function inboxRowAccessibilitySummary(
  title: string,
  preview: string,
  emptyPreview: string,
  timeText: string,
  unreadCount: number,
  isMarkedUnread: boolean,
  unreadCountLabel: string,
  markedUnreadLabel: string
): string {
  const parts: string[] = [];
  if (title !== '') {
    parts.push(title);
  }
  const body: string = preview !== '' ? preview : emptyPreview;
  if (body !== '') {
    parts.push(body);
  }
  if (timeText !== '') {
    parts.push(timeText);
  }
  if (unreadCount > 0 && unreadCountLabel !== '') {
    parts.push(unreadCountLabel);
  } else if (isMarkedUnread && markedUnreadLabel !== '') {
    parts.push(markedUnreadLabel);
  }
  return parts.join('，');
}
