import { TdClient } from '../tdkit/TdClient';
import { TdError, TdObject, TdRequest } from '../tdkit/TdTypes';
import { clockTime, fullDateTime, monthDayTime } from './intlFormat';
import { logE } from './log';
import { str } from './strings';

export interface MessageViewerEntry {
  userId: number;
  viewDate: number;
}

export type MessageReadInfoKind =
  'none' | 'read' | 'unread' | 'tooOld' | 'myPrivacy' | 'userPrivacy' | 'viewers';

export interface MessageReadInfo {
  kind: MessageReadInfoKind;
  readDate: number;
  viewers: MessageViewerEntry[];
}

const EMPTY_READ_INFO: MessageReadInfo = { kind: 'none', readDate: 0, viewers: [] };

export function parseMessageReadDate(obj: TdObject | undefined): MessageReadInfo {
  if (obj === undefined) {
    return { kind: 'none', readDate: 0, viewers: [] };
  }
  const typeName: string = (obj['@type'] as string | undefined) ?? '';
  if (typeName === 'messageReadDateRead') {
    const readDate: number = (obj['read_date'] as number | undefined) ?? 0;
    if (Number.isFinite(readDate) && readDate > 0) {
      return { kind: 'read', readDate: Math.floor(readDate), viewers: [] };
    }
    return { kind: 'none', readDate: 0, viewers: [] };
  }
  if (typeName === 'messageReadDateUnread') {
    return { kind: 'unread', readDate: 0, viewers: [] };
  }
  if (typeName === 'messageReadDateTooOld') {
    return { kind: 'tooOld', readDate: 0, viewers: [] };
  }
  if (typeName === 'messageReadDateMyPrivacyRestricted') {
    return { kind: 'myPrivacy', readDate: 0, viewers: [] };
  }
  if (typeName === 'messageReadDateUserPrivacyRestricted') {
    return { kind: 'userPrivacy', readDate: 0, viewers: [] };
  }
  return { kind: 'none', readDate: 0, viewers: [] };
}

export function parseMessageViewers(obj: TdObject | undefined): MessageViewerEntry[] {
  if (obj === undefined) {
    return [];
  }
  const raw = obj['viewers'] as TdObject[] | undefined;
  if (!Array.isArray(raw)) {
    return [];
  }
  const latestByUser: Map<number, number> = new Map();
  for (const item of raw) {
    if (item === undefined || item === null) {
      continue;
    }
    const userId: number = (item['user_id'] as number | undefined) ?? 0;
    if (!Number.isSafeInteger(userId) || userId <= 0) {
      continue;
    }
    const rawDate: number = (item['view_date'] as number | undefined) ?? 0;
    const viewDate: number = Number.isFinite(rawDate) && rawDate > 0 ? Math.floor(rawDate) : 0;
    const existing: number | undefined = latestByUser.get(userId);
    if (existing === undefined || viewDate > existing) {
      latestByUser.set(userId, viewDate);
    }
  }
  const entries: MessageViewerEntry[] = [];
  latestByUser.forEach((viewDate: number, userId: number): void => {
    entries.push({ userId, viewDate });
  });
  entries.sort((a: MessageViewerEntry, b: MessageViewerEntry): number => {
    if (b.viewDate !== a.viewDate) {
      return b.viewDate - a.viewDate;
    }
    return a.userId - b.userId;
  });
  return entries;
}

export function formatReadDateTime(unixSec: number, nowSec: number): string {
  if (!Number.isFinite(unixSec) || unixSec <= 0) {
    return '';
  }
  const d = new Date(unixSec * 1000);
  const effectiveNow: number = Number.isFinite(nowSec) && nowSec > 0
    ? nowSec : Math.floor(Date.now() / 1000);
  const now = new Date(effectiveNow * 1000);
  const sameDay: boolean = d.getFullYear() === now.getFullYear() &&
    d.getMonth() === now.getMonth() &&
    d.getDate() === now.getDate();
  if (sameDay) {
    return str('mb_read_today', clockTime(d));
  }
  const yesterdayDate = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1);
  const isYesterday: boolean = d.getFullYear() === yesterdayDate.getFullYear() &&
    d.getMonth() === yesterdayDate.getMonth() &&
    d.getDate() === yesterdayDate.getDate();
  if (isYesterday) {
    return str('mb_read_yesterday', clockTime(d));
  }
  if (d.getFullYear() === now.getFullYear()) {
    return monthDayTime(d);
  }
  return fullDateTime(d);
}

export function readInfoDisplayVisible(info: MessageReadInfo | undefined): boolean {
  if (info === undefined) {
    return false;
  }
  if (info.kind === 'read') {
    return info.readDate > 0;
  }
  if (info.kind === 'viewers') {
    return info.viewers.length > 0;
  }
  return info.kind === 'myPrivacy';
}

export function readInfoMenuLabel(info: MessageReadInfo, nowSec: number): string {
  if (info.kind === 'read') {
    return formatReadDateTime(info.readDate, nowSec);
  }
  if (info.kind === 'viewers') {
    return str('mb_read_by_count', info.viewers.length);
  }
  if (info.kind === 'myPrivacy') {
    return str('mb_read_date_hidden');
  }
  return '';
}

export function readInfoInteractive(info: MessageReadInfo | undefined): boolean {
  if (info === undefined) {
    return false;
  }
  return info.kind === 'viewers' || info.kind === 'myPrivacy';
}

// Session-scoped cache keyed by `${chatId}:${messageId}`.
const cache: Map<string, MessageReadInfo> = new Map();
const inFlight: Set<string> = new Set();
let cacheGeneration: number = 0;

function cacheKey(chatId: number, messageId: number): string {
  return `${chatId}:${messageId}`;
}

function readInfoSignature(info: MessageReadInfo | undefined): string {
  if (info === undefined) {
    return 'undef';
  }
  if (info.kind === 'viewers') {
    return `viewers:${info.viewers.map((v: MessageViewerEntry): string => `${v.userId}@${v.viewDate}`).join(',')}`;
  }
  return `${info.kind}:${info.readDate}`;
}

export function readInfoCached(chatId: number, messageId: number): MessageReadInfo | undefined {
  if (chatId === 0 || messageId <= 0) {
    return undefined;
  }
  return cache.get(cacheKey(chatId, messageId));
}

export function clearReadInfoCache(): void {
  cacheGeneration++;
  cache.clear();
  inFlight.clear();
}

export function seedReadInfoForTest(chatId: number, messageId: number, info: MessageReadInfo): void {
  cache.set(cacheKey(chatId, messageId), info);
}

export function fetchMessageViewers(
  client: TdClient,
  chatId: number,
  messageId: number
): Promise<MessageViewerEntry[]> {
  const req: TdRequest = { '@type': 'getMessageViewers' };
  req['chat_id'] = chatId;
  req['message_id'] = messageId;
  return client.send(req, 10000).then((res: TdObject): MessageViewerEntry[] => {
    return parseMessageViewers(res);
  });
}

export function ensureReadInfo(
  client: TdClient,
  chatId: number,
  messageId: number,
  isOutgoing: boolean,
  onResolved: (info: MessageReadInfo) => void
): void {
  if (!isOutgoing || chatId === 0 || messageId <= 0) {
    return;
  }
  const key: string = cacheKey(chatId, messageId);
  const existing: MessageReadInfo | undefined = cache.get(key);
  if (existing !== undefined && (existing.kind === 'read' || existing.kind === 'tooOld')) {
    return;
  }
  if (inFlight.has(key)) {
    return;
  }
  const gen: number = cacheGeneration;
  inFlight.add(key);
  const propsReq: TdRequest = { '@type': 'getMessageProperties' };
  propsReq['chat_id'] = chatId;
  propsReq['message_id'] = messageId;
  client.send(propsReq, 10000).then(async (props: TdObject): Promise<MessageReadInfo> => {
    if (gen !== cacheGeneration) {
      return EMPTY_READ_INFO;
    }
    if ((props['can_get_viewers'] as boolean | undefined) === true) {
      const viewers: MessageViewerEntry[] = await fetchMessageViewers(client, chatId, messageId);
      return viewers.length > 0
        ? { kind: 'viewers', readDate: 0, viewers }
        : { kind: 'none', readDate: 0, viewers: [] };
    }
    if ((props['can_get_read_date'] as boolean | undefined) === true) {
      const dateReq: TdRequest = { '@type': 'getMessageReadDate' };
      dateReq['chat_id'] = chatId;
      dateReq['message_id'] = messageId;
      const dateObj: TdObject = await client.send(dateReq, 10000);
      return parseMessageReadDate(dateObj);
    }
    return { kind: 'none', readDate: 0, viewers: [] };
  }).then((result: MessageReadInfo): void => {
    if (gen !== cacheGeneration) {
      return;
    }
    inFlight.delete(key);
    const prev: MessageReadInfo | undefined = cache.get(key);
    const changed: boolean = prev === undefined || readInfoSignature(prev) !== readInfoSignature(result);
    if (result.kind === 'unread' || result.kind === 'userPrivacy') {
      cache.delete(key);
    } else {
      cache.set(key, result);
    }
    if (changed) {
      onResolved(result);
    }
  }).catch((e: TdError): void => {
    if (gen === cacheGeneration) {
      inFlight.delete(key);
    }
    logE(`messageReadInfo(${chatId}, ${messageId}) failed: ${e.message}`);
  });
}
