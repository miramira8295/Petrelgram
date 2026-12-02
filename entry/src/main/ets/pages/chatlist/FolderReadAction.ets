import { TdClient } from '../../tdkit/TdClient';
import { TdError, TdRequest } from '../../tdkit/TdTypes';
import { getChatStore, getTdClient } from '../../tdkit/Globals';
import { chatNeedsMarkRead, chatReadStateOf, markChatRead } from '../../store/ChatActions';
import { ChatEntry } from '../../store/ChatEntry';
import { getFolder } from '../../store/FolderApi';
import { chatListOf } from '../../store/ListKey';
import { str } from '../../util/strings';
import { COLOR_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';
import { showToast } from '../../util/toast';
import { showDialog } from '../../util/uiContext';

const activeFolders: WeakMap<TdClient, Set<number>> = new WeakMap();

function entryNeedsMarkRead(entry: ChatEntry): boolean {
  return (entry.unreadCount > 0 && entry.lastMessageId > 0) ||
    entry.isMarkedUnread || entry.unreadMentionCount > 0;
}

function entryNeedsChatLookup(entry: ChatEntry): boolean {
  return entry.unreadCount > 0 && entry.lastMessageId === 0;
}

async function folderReadTargets(client: TdClient, listKey: string, current: () => boolean): Promise<number[]> {
  const store = getChatStore();
  while (!store.isListExhausted(listKey)) {
    if (!current()) { return []; }
    if (!await store.loadMore(listKey)) { throw new Error('Folder load failed'); }
  }
  // Capture membership from TDLib before marking chats read can remove them from
  // folders configured to exclude read conversations.
  const query: TdRequest = { '@type': 'getChats' };
  query['chat_list'] = chatListOf(listKey);
  let limit = 100;
  let members: number[];
  while (true) {
    if (!current()) { return []; }
    query['limit'] = limit;
    const result = await client.send(query);
    const ids = result['chat_ids'] as number[] | undefined;
    if (!Array.isArray(ids)) { throw new Error('Missing folder membership'); }
    members = ids;
    const total = result['total_count'] as number | undefined;
    if (total === members.length && new Set<number>(members).size === total) { break; }
    if (total === undefined || total <= limit) { throw new Error('Incomplete folder membership'); }
    limit = total;
  }
  if (!current()) { return []; }
  // A TD read/unread update may still be waiting in the worker batch.
  if (!await store.flushChatListSnapshot()) { throw new Error('Folder chat snapshot unavailable'); }
  const targets: number[] = [];
  for (const id of members) {
    if (!current()) { return []; }
    const entry = store.entryOf(id);
    if (entry !== undefined && !entryNeedsChatLookup(entry)) {
      if (entryNeedsMarkRead(entry)) { targets.push(id); }
      continue;
    }
    const req: TdRequest = { '@type': 'getChat' };
    req['chat_id'] = id;
    if (chatNeedsMarkRead(chatReadStateOf(await client.send(req)))) { targets.push(id); }
  }
  return targets;
}

async function accepted(title: string, message: string, action: string): Promise<boolean> {
  try {
    const result = await showDialog({ title, message, buttons: [
      { text: $r('app.string.cancel'), color: COLOR_TEXT_SECONDARY as string },
      { text: action, color: COLOR_PRIMARY as string }
    ] });
    return result.index === 1;
  } catch (_) {
    return false;
  }
}

interface ReadBatchResult {
  changed: number;
  pending: number[];
}

async function markReadTargets(client: TdClient, targets: number[], current: () => boolean): Promise<ReadBatchResult> {
  const result: ReadBatchResult = { changed: 0, pending: [] };
  for (let i = 0; i < targets.length; i++) {
    if (!current()) { break; }
    try {
      const changed = await markChatRead(client, targets[i], current);
      if (changed) { result.changed++; }
    } catch (caught) {
      if ((caught as TdError).code === 429) {
        result.pending = result.pending.concat(targets.slice(i));
        break;
      }
      result.pending.push(targets[i]);
    }
  }
  return result;
}

async function runFolderMarkRead(client: TdClient, folderId: number, title: string,
  current: () => boolean): Promise<void> {
  const listKey = folderId > 0 ? `folder:${folderId}` : 'main';
  const timer: number = setTimeout((): void => {
    if (current()) { showToast(str('chat_header_loading')); }
  }, 600);
  let ids: number[];
  let excludeRead: boolean = false;
  try {
    if (folderId > 0) {
      excludeRead = (await getFolder(folderId)).excludeRead;
      if (!current()) { return; }
    }
    ids = await folderReadTargets(client, listKey, current);
  } finally {
    clearTimeout(timer);
  }
  if (!current()) { return; }
  if (ids.length === 0) { showToast(str('folder_read_already')); return; }

  const heading = str('folder_read_confirm_title', title);
  const text = str('folder_read_confirm_message', ids.length) +
    (excludeRead ? '\n' + str('folder_read_exclude_note') : '');
  if (!await accepted(heading, text, str('cl_mark_read'))) { return; }
  let pending = ids;
  let changed = 0;
  while (current()) {
    const result = await markReadTargets(client, pending, current);
    changed += result.changed;
    pending = result.pending;
    if (!current()) { return; }
    if (pending.length === 0) {
      showToast(changed > 0 ? str('folder_read_done', changed) : str('folder_read_already'));
      return;
    }
    const summary = str('folder_read_partial', changed, pending.length);
    if (!await accepted(title, summary, str('folder_read_retry_failed'))) { return; }
  }
}

export function openFolderMarkRead(folderId: number, title: string, isCurrent: () => boolean): void {
  const client = getTdClient();
  if (folderId < 0 || !client || !isCurrent()) { return; }
  const active = activeFolders.get(client) ?? new Set<number>();
  if (active.has(folderId)) { return; }
  active.add(folderId);
  activeFolders.set(client, active);
  const current = (): boolean => getTdClient() === client && isCurrent();
  runFolderMarkRead(client, folderId, title, current).catch((): void => {
    if (current()) { showToast(str('folder_read_load_failed')); }
  }).finally((): void => { active.delete(folderId); });
}
