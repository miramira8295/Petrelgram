import { DraftCache, DraftRecord, draftPreviewOf, UNOWNED_DRAFT_SCOPE } from '../util/draftCache';
import { accountRegistry } from '../tdkit/AccountRegistry';
import { sameComposeEntities } from '../util/composeMarkdown';
import { TdObject } from '../tdkit/TdTypes';
import { KEY_DRAFT_CACHE, setString } from './AppSettings';

// 本地草稿的单一入口（见 util/draftCache 的说明）。
//
// 一份进程内缓存 + 一次落盘。落盘走 AppSettings.setString（preferences），
// 所以它在 initSettings 里被一并读回来；这里在首次使用时 load 一次。
const cache: DraftCache = new DraftCache();
let loaded: boolean = false;

// 会话列表里最多显示多少个字。
const DRAFT_PREVIEW_MAX: number = 40;

function ensureLoaded(): void {
  if (loaded) {
    return;
  }
  loaded = true;
  const accounts = accountRegistry.all();
  // The previous string cache had no account identifier. With multiple
  // accounts its owner can only be established by a matching TDLib draft.
  const legacyScope = accounts.length === 1 ? `${accounts[0].slotId}/chat` : UNOWNED_DRAFT_SCOPE;
  cache.load(AppStorage.get<string>(KEY_DRAFT_CACHE) ?? '', legacyScope);
}

export function activeDraftScope(): string {
  return `${accountRegistry.activeSlotId()}/chat`;
}

export function localDraftRecord(chatId: number, scope: string = activeDraftScope()): DraftRecord {
  ensureLoaded();
  return cache.record(chatId, scope);
}

export function localDraft(chatId: number): string {
  return localDraftRecord(chatId).text;
}

export function rememberLocalDraft(chatId: number, text: string, dateSec: number = 0,
  entities: TdObject[] = [], parseMarkdown: boolean = true, scope: string = activeDraftScope()): boolean {
  const old = localDraftRecord(chatId, scope);
  if (text === '' && old.text === '') { return false; }
  const same = old.text === text && old.parseMarkdown === parseMarkdown && sameComposeEntities(old.entities, entities);
  if (same && (dateSec <= 0 || dateSec === old.date)) { return false; }
  cache.put(chatId, text, entities, parseMarkdown, dateSec > 0 ? dateSec : Math.floor(Date.now() / 1000), scope);
  setString(KEY_DRAFT_CACHE, cache.serialize());
  return !same;
}

export function syncCloudDraft(chatId: number, text: string, dateSec: number, entities: TdObject[] = [],
  scope: string = activeDraftScope()): boolean {
  const old = localDraftRecord(chatId, scope);
  // The wire draft has no editor-mode flag. Keep our choice when TDLib echoes
  // the payload, including literal Markdown in an explicitly rich-text draft.
  const same = old.text === text && sameComposeEntities(old.entities, entities);
  const matchedLegacy = text !== '' && cache.get(chatId, UNOWNED_DRAFT_SCOPE) === text;
  if (matchedLegacy) { cache.put(chatId, '', [], true, 0, UNOWNED_DRAFT_SCOPE); }
  const changed = rememberLocalDraft(chatId, text, dateSec, entities, same ? old.parseMarkdown : entities.length === 0, scope);
  if (matchedLegacy && !changed) { setString(KEY_DRAFT_CACHE, cache.serialize()); }
  if (changed) { bumpDraftEpoch(); }
  return changed;
}

export function seedCloudDraft(chatId: number, text: string, dateSec: number, entities: TdObject[] = [],
  scope: string = activeDraftScope()): boolean {
  if (text === '') { return false; }
  const existingDate = localDraftRecord(chatId, scope).date;
  if (existingDate > 0 && dateSec > 0 && dateSec < existingDate) { return false; }
  return syncCloudDraft(chatId, text, dateSec, entities, scope);
}

export function localDraftPreview(chatId: number): string {
  return draftPreviewOf(localDraft(chatId), DRAFT_PREVIEW_MAX);
}

// 会话列表整体重绘的依据：草稿变了要让行重新算预览。
export const DRAFT_EPOCH: string = 'draftEpoch';

export function bumpDraftEpoch(): void {
  AppStorage.setOrCreate(DRAFT_EPOCH, (AppStorage.get<number>(DRAFT_EPOCH) ?? 0) + 1);
}
