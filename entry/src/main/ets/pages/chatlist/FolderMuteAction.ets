import { TdClient } from '../../tdkit/TdClient';
import { TdError, TdObject, TdRequest } from '../../tdkit/TdTypes';
import { getChatStore, getTdClient } from '../../tdkit/Globals';
import { changeChatNotificationSettings, MUTE_LONG } from '../../store/ChatActions';
import { chatKindOf, effectiveMuted, isMutedFrom, usesDefaultMuteFrom } from '../../store/ChatEntry';
import { getFolder } from '../../store/FolderApi';
import { chatListOf } from '../../store/ListKey';
import { getScopeSettings, SCOPE_CHANNEL, SCOPE_GROUP, SCOPE_PRIVATE } from '../../store/NotificationApi';
import { scopeOfKind } from '../../store/ScopeMuteStore';
import { str } from '../../util/strings';
import { COLOR_PRIMARY, COLOR_TEXT_SECONDARY } from '../../util/theme';
import { showToast } from '../../util/toast';
import { showDialog } from '../../util/uiContext';

const activeFolders: WeakMap<TdClient, Set<number>> = new WeakMap();

async function mutedScopes(): Promise<Set<string>> {
  const scopes: string[] = [SCOPE_PRIVATE, SCOPE_GROUP, SCOPE_CHANNEL];
  const settings = await Promise.all(scopes.map((scope: string) => getScopeSettings(scope)));
  return new Set(scopes.filter((_: string, index: number): boolean => settings[index].muted));
}

function mutedInChat(chat: TdObject, scopes: Set<string>): boolean {
  const settings = chat['notification_settings'] as TdObject | undefined;
  if (settings === undefined) { throw new Error('Missing chat notification settings'); }
  return usesDefaultMuteFrom(settings)
    ? scopes.has(scopeOfKind(chatKindOf(chat['type'] as TdObject | undefined))) : isMutedFrom(settings);
}

async function folderTargets(client: TdClient, folderId: number, current: () => boolean): Promise<number[]> {
  const store = getChatStore();
  const listKey = `folder:${folderId}`;
  while (!store.isListExhausted(listKey)) {
    if (!current()) { return []; }
    if (!await store.loadMore(listKey)) { throw new Error('Folder load failed'); }
  }
  // The worker can still be publishing the last page. Capture membership from TDLib,
  // including dynamically matched chats, before muting changes any folder positions.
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
  const scopes = await mutedScopes();
  if (!current()) { return []; }
  // A TD notification-settings update may still be waiting in the worker batch.
  if (!await store.flushChatListSnapshot()) { throw new Error('Folder chat snapshot unavailable'); }
  const targets: number[] = [];
  for (const id of members) {
    if (!current()) { return []; }
    const entry = store.entryOf(id);
    if (entry !== undefined) {
      if (!effectiveMuted(entry, scopes.has(scopeOfKind(entry.kind)))) { targets.push(id); }
      continue;
    }
    const req: TdRequest = { '@type': 'getChat' };
    req['chat_id'] = id;
    if (!mutedInChat(await client.send(req), scopes)) { targets.push(id); }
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

interface MuteBatchResult {
  changed: number;
  pending: number[];
}

async function muteTargets(client: TdClient, targets: number[], current: () => boolean): Promise<MuteBatchResult> {
  const result: MuteBatchResult = { changed: 0, pending: [] };
  let scopes: Set<string>;
  try {
    scopes = await mutedScopes();
  } catch (_) {
    return { changed: 0, pending: targets };
  }
  for (let i = 0; i < targets.length; i++) {
    if (!current()) { break; }
    try {
      const changed = await changeChatNotificationSettings(client, targets[i], (settings: TdObject, chat: TdObject): boolean => {
        if (!current() || mutedInChat(chat, scopes)) { return false; }
        settings['use_default_mute_for'] = false;
        settings['mute_for'] = MUTE_LONG;
        return true;
      });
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

async function runFolderMute(client: TdClient, folderId: number, title: string, current: () => boolean): Promise<void> {
  const timer: number = setTimeout((): void => {
    if (current()) { showToast(str('chat_header_loading')); }
  }, 600);
  let ids: number[];
  let excludeMuted: boolean;
  try {
    excludeMuted = (await getFolder(folderId)).excludeMuted;
    if (!current()) { return; }
    ids = await folderTargets(client, folderId, current);
  } finally {
    clearTimeout(timer);
  }
  if (!current()) { return; }
  if (ids.length === 0) { showToast(str('folder_mute_already')); return; }

  const heading = str('folder_mute_confirm_title', title);
  const text = str('folder_mute_confirm_message', ids.length) +
    (excludeMuted ? '\n' + str('folder_mute_exclude_note') : '');
  if (!await accepted(heading, text, str('cp_mute'))) { return; }
  let pending = ids;
  let changed = 0;
  while (current()) {
    const result = await muteTargets(client, pending, current);
    changed += result.changed;
    pending = result.pending;
    if (!current()) { return; }
    if (pending.length === 0) {
      showToast(changed > 0 ? str('folder_mute_done', changed) : str('folder_mute_already'));
      return;
    }
    const summary = str('folder_mute_partial', changed, pending.length);
    if (!await accepted(title, summary, str('folder_mute_retry_failed'))) { return; }
  }
}

export function openFolderMute(folderId: number, title: string, isCurrent: () => boolean): void {
  const client = getTdClient();
  if (folderId <= 0 || !client || !isCurrent()) { return; }
  const active = activeFolders.get(client) ?? new Set<number>();
  if (active.has(folderId)) { return; }
  active.add(folderId);
  activeFolders.set(client, active);
  const current = (): boolean => getTdClient() === client && isCurrent();
  runFolderMute(client, folderId, title, current).catch((): void => {
    if (current()) { showToast(str('folder_mute_load_failed')); }
  }).finally((): void => { active.delete(folderId); });
}
