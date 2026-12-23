import { TdClient } from '../tdkit/TdClient';
import { TdError, TdObject, TdRequest } from '../tdkit/TdTypes';
import { formatLastSeen } from '../util/formatLastSeen';
import { ContactItem } from './ContactsStore';
import { str } from '../util/strings';
import { logW } from '../util/log';

const SEARCH_REQUEST_TIMEOUT_MS: number = 4500;
const RESOLVE_REQUEST_TIMEOUT_MS: number = 3500;
const PUBLIC_SEARCH_BUDGET_MS: number = 8000;
const MAX_RESOLVED_USERS: number = 24;
const MAX_INSPECTED_CHATS: number = 72;
const RESOLVE_BATCH_SIZE: number = 12;

interface ChatSearchAttempt {
  ids: number[];
  success: boolean;
}

interface ResolvePrivateUserOutcome {
  kind: 'user' | 'non_private' | 'error';
  user: ContactItem | null;
}

export interface PublicUserSearchResult {
  users: ContactItem[];
  state: string; // ready | empty | error | timeout
}

function chatIds(result: TdObject): number[] {
  return (result['chat_ids'] as number[] | undefined) ?? [];
}

async function runChatSearch(
  client: TdClient, type: string, query: string
): Promise<ChatSearchAttempt> {
  const request: TdRequest = { '@type': type };
  request['query'] = query;
  if (type === 'searchChatsOnServer') {
    request['limit'] = 50;
  }
  try {
    return { ids: chatIds(await client.send(request, SEARCH_REQUEST_TIMEOUT_MS)), success: true };
  } catch (error) {
    const caught = error as TdError;
    logW(`PublicUserSearch.${type} failed: ${caught.message}`);
    return { ids: [], success: false };
  }
}

function activeUsername(user: TdObject): string {
  const usernames = user['usernames'] as TdObject | undefined;
  const active = usernames !== undefined
    ? ((usernames['active_usernames'] as string[] | undefined) ?? [])
    : [];
  if (active.length > 0) {
    return active[0];
  }
  return (user['username'] as string | undefined) ?? '';
}

function avatarPath(user: TdObject, chat: TdObject): string {
  const profilePhoto = user['profile_photo'] as TdObject | undefined;
  const userSmall = profilePhoto !== undefined ? profilePhoto['small'] as TdObject | undefined : undefined;
  const userLocal = userSmall !== undefined ? userSmall['local'] as TdObject | undefined : undefined;
  const userPath = userLocal !== undefined ? ((userLocal['path'] as string | undefined) ?? '') : '';
  if (userPath !== '') {
    return userPath;
  }
  const chatPhoto = chat['photo'] as TdObject | undefined;
  const chatSmall = chatPhoto !== undefined ? chatPhoto['small'] as TdObject | undefined : undefined;
  const chatLocal = chatSmall !== undefined ? chatSmall['local'] as TdObject | undefined : undefined;
  return chatLocal !== undefined ? ((chatLocal['path'] as string | undefined) ?? '') : '';
}

async function resolvePrivateUser(client: TdClient, chatId: number): Promise<ResolvePrivateUserOutcome> {
  try {
    const chatRequest: TdRequest = { '@type': 'getChat' };
    chatRequest['chat_id'] = chatId;
    const chat = await client.send(chatRequest, RESOLVE_REQUEST_TIMEOUT_MS);
    const type = chat['type'] as TdObject | undefined;
    if (type === undefined || type['@type'] !== 'chatTypePrivate') {
      return { kind: 'non_private', user: null };
    }
    const userId = (type['user_id'] as number | undefined) ?? 0;
    if (userId <= 0) {
      return { kind: 'non_private', user: null };
    }
    const userRequest: TdRequest = { '@type': 'getUser' };
    userRequest['user_id'] = userId;
    const user = await client.send(userRequest, RESOLVE_REQUEST_TIMEOUT_MS);
    const first = (user['first_name'] as string | undefined) ?? '';
    const last = (user['last_name'] as string | undefined) ?? '';
    const name = `${first}${last !== '' ? ` ${last}` : ''}`.trim();
    const username = activeUsername(user);
    const status = user['status'] as TdObject | undefined;
    const online = status !== undefined && status['@type'] === 'userStatusOnline';
    const statusText = username !== ''
      ? `@${username}`
      : formatLastSeen(status, Math.floor(Date.now() / 1000));
    return {
      kind: 'user',
      user: {
        id: userId,
        name: name !== '' ? name : (username !== '' ? username : str('bu_untitled_user')),
        username: username,
        initials: name !== '' ? name.substring(0, 1).toUpperCase() : '?',
        avatarPath: avatarPath(user, chat),
        statusText: statusText,
        online: online,
        sortKey: online ? Number.MAX_SAFE_INTEGER : 0
      }
    };
  } catch (error) {
    const caught = error as TdError;
    logW(`PublicUserSearch.resolvePrivateUser(${chatId}) failed: ${caught.message}`);
    return { kind: 'error', user: null };
  }
}

function withinBudget<T>(work: Promise<T>, timeoutMs: number, fallback: T): Promise<T> {
  return new Promise<T>((resolve): void => {
    let settled = false;
    const timerId = setTimeout((): void => {
      if (settled) {
        return;
      }
      settled = true;
      logW(`PublicUserSearch exceeded ${timeoutMs}ms budget`);
      resolve(fallback);
    }, timeoutMs);
    work.then((value: T): void => {
      if (settled) {
        return;
      }
      settled = true;
      clearTimeout(timerId);
      resolve(value);
    }).catch((error: Object): void => {
      if (settled) {
        return;
      }
      settled = true;
      clearTimeout(timerId);
      logW(`PublicUserSearch failed: ${JSON.stringify(error)}`);
      resolve(fallback);
    });
  });
}

async function runPublicUserSearch(
  client: TdClient, query: string
): Promise<PublicUserSearchResult> {
  const searchResults = await Promise.all([
    runChatSearch(client, 'searchPublicChats', query),
    runChatSearch(client, 'searchChatsOnServer', query)
  ]);
  const publicIds = searchResults[0].ids;
  const serverIds = searchResults[1].ids;
  const anySourceFailed = !searchResults[0].success || !searchResults[1].success;
  if (!searchResults[0].success && !searchResults[1].success) {
    return { users: [], state: 'error' };
  }
  const ids: number[] = [];
  for (const id of [...publicIds, ...serverIds]) {
    if (ids.indexOf(id) < 0) {
      ids.push(id);
    }
  }

  // 分批解析私聊用户，避免前 24 项全是公开群/频道时把第 25 项及之后的真实用户截掉。
  const toInspect = ids.slice(0, MAX_INSPECTED_CHATS);
  const users: ContactItem[] = [];
  let inspectedCount: number = 0;
  let errorCount: number = 0;
  for (let offset = 0; offset < toInspect.length && users.length < MAX_RESOLVED_USERS; offset += RESOLVE_BATCH_SIZE) {
    const batch = toInspect.slice(offset, offset + RESOLVE_BATCH_SIZE);
    const outcomes = await Promise.all(
      batch.map((id: number): Promise<ResolvePrivateUserOutcome> => resolvePrivateUser(client, id))
    );
    for (const outcome of outcomes) {
      inspectedCount++;
      if (outcome.kind === 'error') {
        errorCount++;
      } else if (outcome.user !== null &&
        !users.some((item: ContactItem): boolean => item.id === outcome.user!.id)) {
        users.push(outcome.user);
        if (users.length >= MAX_RESOLVED_USERS) {
          break;
        }
      }
    }
  }
  if (users.length > 0) {
    return { users, state: 'ready' };
  }
  // 任一来源失败且无命中，或所有候选详情解析全部失败时，不能误报为「确实无匹配用户」。
  if (anySourceFailed || (inspectedCount > 0 && errorCount === inspectedCount)) {
    return { users: [], state: 'error' };
  }
  return { users: [], state: 'empty' };
}

export function searchPublicUsers(client: TdClient, rawQuery: string): Promise<ContactItem[]> {
  return searchPublicUsersDetailed(client, rawQuery).then(
    (result: PublicUserSearchResult): ContactItem[] => result.users
  );
}

export function searchPublicUsersDetailed(
  client: TdClient, rawQuery: string
): Promise<PublicUserSearchResult> {
  const query = rawQuery.trim().replace(/^@/, '');
  if (query.length < 2) {
    return Promise.resolve({ users: [], state: 'empty' } as PublicUserSearchResult);
  }
  return withinBudget(
    runPublicUserSearch(client, query), PUBLIC_SEARCH_BUDGET_MS,
    { users: [], state: 'timeout' } as PublicUserSearchResult
  );
}
