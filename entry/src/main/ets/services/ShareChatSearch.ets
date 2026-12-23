import { str } from '../util/strings';
import { getActiveTdUserId, getChatStore, getTdClient } from '../tdkit/Globals';
import { TdObject, TdRequest } from '../tdkit/TdTypes';
import { ChatEntry, computeInitials } from '../store/ChatEntry';
import { listKeyOf } from '../store/ListKey';
import { ShareRow, PagedLocalShareRows, localRows, localRowsPaged, mergeRows, unknownIds, rowFromEntry, withSavedTarget, matchesQuery } from '../util/shareSearch';
import { logE } from '../util/log';

// 「分享到…」搜会话的取数。合并规则在 util/shareSearch（纯函数、有单测），
// 这里只负责发请求。
//
// 【为什么不能只搜界面上那份列表】原来选择器过滤的是 getChats('main')，
// 而 ChatStore 把会话按列表分桶存：**归档会话在 'archive' 桶里，压根不在
// 'main' 里**——归档的人永远搜不到（用户实测）。另外 'main' 本身是翻页
// 加载的，排在后面的群还没进内存，同样搜不到。
//
// 所以候选集改成两层，界面先出快的：
//   1. ChatStore.allEntries()——本机已知的**全部**会话，不分桶、不受翻页影响；
//   2. searchChats——TDLib 的本地索引，覆盖本机知道但还没建成 entry 的。
//
// 转发与分享在「全部」下均允许搜索归档会话（显式传 includeArchived = true）；
// 具体文件夹只搜该文件夹，且不会把无列表归属的陌生会话当成目的地。

function inTargetList(chatId: number, folderId: number, includeArchived: boolean): boolean {
  const store = getChatStore();
  if (folderId !== 0) { return store.isInFolder(folderId, chatId); }
  return includeArchived ? store.inAnyChatList(chatId) : store.inNonArchiveList(chatId);
}

// 每层各取多少。列表再长用户也不会翻，取多了只是白解析。
const PER_SOURCE_LIMIT: number = 50;
const RESULT_LIMIT: number = 60;
// 远端查详情的并发上限。一次几十个 getChat 会把请求队列堵住，而用户只看得见
// 前十几行。
const DETAIL_BATCH_SIZE: number = 8;

export interface DetailedShareSearchResult {
  rows: ShareRow[];
  hasMoreLocal: boolean;
  totalLocalMatches: number;
  remoteFailed: boolean;
  partialDetailFailure: boolean;
}

export function localShareRowsPaged(
  query: string, folderId: number = 0, includeArchived: boolean = false,
  offset: number = 0, limit: number = PER_SOURCE_LIMIT
): PagedLocalShareRows {
  const store = getChatStore();
  const paged: PagedLocalShareRows = localRowsPaged(store.allEntries(), query, offset, limit,
    (chatId: number): boolean => inTargetList(chatId, folderId, includeArchived));
  if (offset === 0 && folderId === 0) {
    const withSaved: ShareRow[] = pickerRows(paged.rows).filter((row: ShareRow): boolean =>
      matchesQuery(row.title, query) ||
      (row.isSavedMessages && matchesQuery(store.entryOf(row.chatId)?.title ?? '', query)));
    return {
      rows: withSaved,
      totalMatches: paged.totalMatches,
      hasMore: paged.hasMore
    };
  }
  return paged;
}

// 完整状态版搜索：区分「本地仍有未检查分段（可继续查找）」、「远端/详情局部失败（保留已有结果与重试）」。
export async function searchShareRowsDetailed(
  query: string, folderId: number = 0, includeArchived: boolean = false,
  localLimit: number = PER_SOURCE_LIMIT
): Promise<DetailedShareSearchResult> {
  const trimmed: string = query.trim();
  const paged: PagedLocalShareRows = localShareRowsPaged(trimmed, folderId, includeArchived, 0, localLimit);
  if (trimmed === '') {
    return {
      rows: paged.rows,
      hasMoreLocal: paged.hasMore,
      totalLocalMatches: paged.totalMatches,
      remoteFailed: false,
      partialDetailFailure: false
    };
  }
  let flat: number[] = [];
  let remoteFailed: boolean = false;
  try {
    const request: TdRequest = { '@type': 'searchChats' };
    request['query'] = trimmed;
    request['limit'] = PER_SOURCE_LIMIT;
    const res: TdObject = await getTdClient().send(request, 12000);
    flat = ((res['chat_ids'] as number[] | undefined) ?? []).slice();
  } catch (e) {
    logE(`searchShareRowsDetailed.searchChats failed: ${e}`);
    remoteFailed = true;
  }

  const known = new Set<number>(paged.rows.map((row: ShareRow): number => row.chatId));
  const missing: number[] = unknownIds(flat, (id: number): boolean => known.has(id));
  const remote: ShareRow[] = [];
  let partialDetailFailure: boolean = false;
  for (let i: number = 0; i < missing.length; i += DETAIL_BATCH_SIZE) {
    const batch: number[] = missing.slice(i, i + DETAIL_BATCH_SIZE);
    const settled = await Promise.all(batch.map(async (id: number): Promise<ShareRow | null | 'error'> => {
      const cached: ChatEntry | undefined = getChatStore().entryOf(id);
      if (cached !== undefined && ((folderId === 0 && id === selfTargetId()) || inTargetList(id, folderId, includeArchived))) {
        return rowFromEntry(cached);
      }
      try {
        const req: TdRequest = { '@type': 'getChat' };
        req['chat_id'] = id;
        const chat: TdObject = await getTdClient().send(req, 10000);
        return rowFromChat(chat, folderId, includeArchived);
      } catch (_err) {
        return 'error';
      }
    }));
    for (let j: number = 0; j < settled.length; j++) {
      const item = settled[j];
      if (item === 'error') {
        partialDetailFailure = true;
      } else if (item !== null && item.title !== '') {
        remote.push(item.isSavedMessages ? withSavedTarget([], item.chatId, str('cl_saved_messages'))[0] : item);
      }
    }
  }

  const mergedLimit: number = Math.max(RESULT_LIMIT, localLimit + remote.length);
  const freshLocal: PagedLocalShareRows = localShareRowsPaged(trimmed, folderId, includeArchived, 0, localLimit);
  return {
    rows: mergeRows(freshLocal.rows, remote, mergedLimit),
    hasMoreLocal: freshLocal.hasMore,
    totalLocalMatches: freshLocal.totalMatches,
    remoteFailed,
    partialDetailFailure
  };
}

// 第 1 层。同步，输入的每一下都能立刻出结果。
export function localShareRows(query: string, folderId: number = 0, includeArchived: boolean = false): ShareRow[] {
  const store = getChatStore();
  const rows: ShareRow[] = localRows(store.allEntries(), query, PER_SOURCE_LIMIT,
    (chatId: number): boolean => inTargetList(chatId, folderId, includeArchived));
  if (folderId !== 0) {
    return rows;
  }
  return pickerRows(rows).filter((row: ShareRow): boolean => matchesQuery(row.title, query) ||
    (row.isSavedMessages && matchesQuery(store.entryOf(row.chatId)?.title ?? '', query)));
}

function searchChatIds(query: string, type: string): Promise<number[]> {
  const request: TdRequest = { '@type': type };
  request['query'] = query;
  request['limit'] = PER_SOURCE_LIMIT;
  return getTdClient().send(request, 12000).then((result: TdObject): number[] =>
    ((result['chat_ids'] as number[] | undefined) ?? []).slice()
  ).catch((): number[] => []);
}

// Cold search results carry their own list positions before the store receives updates.
function chatInTargetList(chat: TdObject, folderId: number, includeArchived: boolean): boolean {
  const positions = (chat['positions'] as TdObject[] | undefined) ?? [];
  for (let i = 0; i < positions.length; i++) {
    const list = positions[i]['list'] as TdObject | undefined;
    const key: string = list === undefined ? '' : listKeyOf(list);
    const order = positions[i]['order'];
    if (key !== '' && String(order ?? '') !== '0' &&
      (folderId === 0 ? includeArchived || key !== 'archive' : key === `folder:${folderId}`)) {
      return true;
    }
  }
  return false;
}

// 裸 chat 对象 → 展示行。本机没有 entry 时只能从 chat 上取，副标题就空着。
function rowFromChat(chat: TdObject, folderId: number, includeArchived: boolean): ShareRow | null {
  const id: number = (chat['id'] as number | undefined) ?? 0;
  if (id === 0 || (!(folderId === 0 && id === selfTargetId()) && !chatInTargetList(chat, folderId, includeArchived))) {
    return null;
  }
  const title: string = (chat['title'] as string | undefined) ?? '';
  const photo = chat['photo'] as TdObject | undefined;
  const small = photo?.['small'] as TdObject | undefined;
  const local = small?.['local'] as TdObject | undefined;
  return {
    chatId: id,
    title: title,
    subtitle: '',
    avatarPath: (local?.['path'] as string | undefined) ?? '',
    initials: computeInitials(title),
    isSavedMessages: id === selfTargetId()
  };
}

function detailOf(chatId: number, folderId: number, includeArchived: boolean): Promise<ShareRow | null> {
  const cached: ChatEntry | undefined = getChatStore().entryOf(chatId);
  if (cached !== undefined && ((folderId === 0 && chatId === selfTargetId()) || inTargetList(chatId, folderId, includeArchived))) {
    const row: ShareRow = {
      chatId: cached.id, title: cached.title, subtitle: cached.lastMessageText,
      avatarPath: cached.avatarPath, initials: cached.initials,
      isSavedMessages: cached.isSavedMessages
    };
    return Promise.resolve(row);
  }
  const request: TdRequest = { '@type': 'getChat' };
  request['chat_id'] = chatId;
  return getTdClient().send(request)
    .then((chat: TdObject): ShareRow | null => rowFromChat(chat, folderId, includeArchived))
    .catch((): ShareRow | null => null);
}

// 第 2 层，合并进第 1 层的结果。整条链任何一段失败都退回本机结果，
// 不让一次网络抖动把搜索变成空白。
export function searchShareRows(query: string, folderId: number = 0, includeArchived: boolean = false): Promise<ShareRow[]> {
  const trimmed: string = query.trim();
  const local: ShareRow[] = localShareRows(trimmed, folderId, includeArchived);
  if (trimmed === '') {
    return Promise.resolve(local);
  }
  return searchChatIds(trimmed, 'searchChats')
    .then(async (flat: number[]): Promise<(ShareRow | null)[]> => {
    const known = new Set<number>(local.map((row: ShareRow): number => row.chatId));
    const missing = unknownIds(flat, (id: number): boolean => known.has(id));
    const rows: (ShareRow | null)[] = [];
    for (let i = 0; i < missing.length; i += DETAIL_BATCH_SIZE) {
      const batch = missing.slice(i, i + DETAIL_BATCH_SIZE);
      rows.push(...await Promise.all(batch.map((id: number): Promise<ShareRow | null> =>
        detailOf(id, folderId, includeArchived))));
    }
    return rows;
  }).then((rows: (ShareRow | null)[]): ShareRow[] => {
    const remote: ShareRow[] = [];
    for (let i = 0; i < rows.length; i++) {
      const row: ShareRow | null = rows[i];
      if (row !== null && row.title !== '') {
        remote.push(row);
      }
    }
    return mergeRows(localShareRows(trimmed, folderId, includeArchived), remote.map((row: ShareRow): ShareRow =>
      row.isSavedMessages ? withSavedTarget([], row.chatId, str('cl_saved_messages'))[0] : row), RESULT_LIMIT);
  }).catch((e: Object): ShareRow[] => {
    logE(`searchShareRows failed: ${e}`);
    return local;
  });
}

export function selfTargetId(): number {
  return getChatStore().selfUserId() || getActiveTdUserId();
}

export function pickerRows(rows: ShareRow[]): ShareRow[] {
  return withSavedTarget(rows, selfTargetId(), str('cl_saved_messages'));
}

export function pickerChatRows(chats: ChatEntry[]): ShareRow[] {
  return pickerRows(chats.filter((chat: ChatEntry): boolean => chat.id !== 0).map(rowFromEntry));
}

// 确保合成的收藏目的地也在 TDLib 中有 chat 对象，失败由调用方显示重试。
export async function ensureSavedTarget(): Promise<void> {
  const id: number = selfTargetId();
  if (id <= 0) { return; }
  const req: TdRequest = { '@type': 'createPrivateChat' };
  req['user_id'] = id;
  req['force'] = false;
  await getTdClient().send(req);
}
