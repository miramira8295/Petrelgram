import { getTdClient } from '../tdkit/Globals';
import { TdObject, TdRequest, TdError } from '../tdkit/TdTypes';
import { str } from '../util/strings';
import { buildCacheTrimRequest, shouldTrimCache } from './CacheLimit';
import {
  canDestructiveCacheActionProceed, ensureProtectedChats, protectedChatIds
} from './ProtectedChatsStore';
import { clearTopicCustomEmojiCache } from './ForumTopicsStore';
import { clearPremiumEffectPathCache } from '../util/premiumStickerEffect';
import { common } from '@kit.AbilityKit';
import { logE } from '../util/log';

export interface StorageUsage {
  filesSize: number;
  fileCount: number;
  databaseSize: number;
  languagePackDatabaseSize: number;
  logSize: number;
  totalSize: number;
}

interface StorageLabel {
  key: string;
  label: string;
}

export interface StorageCategory extends StorageLabel {
  fileTypes: string[];
  size: number;
  count: number;
}

export interface ChatStorageUsage {
  chatId: number;
  size: number;
  count: number;
  categories: StorageCategory[];
}

export interface DetailedStorageUsage {
  size: number;
  count: number;
  categories: StorageCategory[];
  chats: ChatStorageUsage[];
}

export interface NetworkBreakdown {
  key: string;
  label: string;
  sent: number;
  received: number;
  duration: number;
}

export interface NetworkUsage {
  sent: number;
  received: number;
  sinceDate: number;
  callDuration: number;
  byNetwork: NetworkBreakdown[];
  byCategory: NetworkBreakdown[];
}

export interface CacheClearResult {
  remainingSize: number;
  remainingCount: number;
}

function safeNumber(value: Object | undefined): number {
  const parsed = value as number | undefined;
  return parsed !== undefined && Number.isFinite(parsed) && parsed > 0 ? parsed : 0;
}

export function formatBytes(bytes: number): string {
  const safe = Number.isFinite(bytes) && bytes > 0 ? bytes : 0;
  if (safe < 1024) { return `${Math.round(safe)} B`; }
  const kb = safe / 1024;
  if (kb < 1024) { return `${kb.toFixed(1)} KB`; }
  const mb = kb / 1024;
  if (mb < 1024) { return `${mb.toFixed(1)} MB`; }
  const gb = mb / 1024;
  if (gb < 1024) { return `${gb.toFixed(2)} GB`; }
  return `${(gb / 1024).toFixed(2)} TB`;
}

export function formatDuration(seconds: number): string {
  const safe = Number.isFinite(seconds) && seconds > 0 ? Math.floor(seconds) : 0;
  const hours = Math.floor(safe / 3600);
  const minutes = Math.floor((safe % 3600) / 60);
  if (hours > 0) { return str('duration_hours_minutes', hours, minutes); }
  if (minutes > 0) { return str('duration_minutes', minutes); }
  return str('duration_seconds', safe);
}

export async function getStorageUsage(): Promise<StorageUsage> {
  const res = await getTdClient().send({ '@type': 'getStorageStatisticsFast' } as TdRequest, 12000);
  const filesSize = safeNumber(res['files_size']);
  const databaseSize = safeNumber(res['database_size']);
  const languagePackDatabaseSize = safeNumber(res['language_pack_database_size']);
  const logSize = safeNumber(res['log_size']);
  return {
    filesSize,
    fileCount: safeNumber(res['file_count']),
    databaseSize,
    languagePackDatabaseSize,
    logSize,
    totalSize: filesSize + databaseSize + languagePackDatabaseSize + logSize
  };
}

function fileTypeName(type: TdObject | undefined): string {
  return (type?.['@type'] as string | undefined) ?? '';
}

// TDLib reports its public FileType here. fileTypeWallpaper covers backgrounds and
// fileTypeUnknown covers temporary files; retain these exact values for optimizeStorage.
const STORAGE_FILE_CATEGORIES: Map<string, string> = new Map<string, string>([
  ['fileTypePhoto', 'photo'], ['fileTypeVideo', 'video'], ['fileTypeVideoNote', 'video'],
  ['fileTypeAnimation', 'animation'], ['fileTypeAudio', 'audio'], ['fileTypeVoiceNote', 'voice'],
  ['fileTypeSticker', 'sticker'], ['fileTypeDocument', 'file'], ['fileTypeThumbnail', 'thumbnail'],
  ['fileTypeProfilePhoto', 'profile'], ['fileTypeWallpaper', 'wallpaper'], ['fileTypeSecret', 'secret'],
  ['fileTypeUnknown', 'other'], ['fileTypeNotificationSound', 'other'], ['fileTypeSecure', 'other'],
  ['fileTypeSecretThumbnail', 'other'], ['fileTypePhotoStory', 'other'], ['fileTypeVideoStory', 'other'],
  ['fileTypeLivePhotoVideo', 'other'], ['fileTypeSelfDestructingLivePhotoVideo', 'other'],
  ['fileTypeSelfDestructingPhoto', 'other'], ['fileTypeSelfDestructingVideo', 'other'],
  ['fileTypeSelfDestructingVideoNote', 'other'], ['fileTypeSelfDestructingVoiceNote', 'other']
]);

function fileTypeInfo(name: string): StorageLabel {
  const key: string = STORAGE_FILE_CATEGORIES.get(name) ?? 'other';
  return { key: key, label: key === 'animation' ? 'GIF' : str(`storage_${key}`) };
}

function addCategory(target: Map<string, StorageCategory>, item: StorageCategory): void {
  const existing = target.get(item.key);
  if (existing === undefined) {
    target.set(item.key, item);
  } else {
    existing.size += item.size;
    existing.count += item.count;
    for (const name of item.fileTypes) {
      if (!existing.fileTypes.includes(name)) { existing.fileTypes.push(name); }
    }
  }
}

function sortedCategories(map: Map<string, StorageCategory>): StorageCategory[] {
  return Array.from(map.values()).filter((item: StorageCategory): boolean => item.size > 0 || item.count > 0)
    .sort((left: StorageCategory, right: StorageCategory): number => right.size - left.size);
}

function categoriesOf(raw: TdObject[]): StorageCategory[] {
  const map = new Map<string, StorageCategory>();
  for (const entry of raw) {
    const name = fileTypeName(entry['file_type'] as TdObject | undefined);
    const label = fileTypeInfo(name);
    addCategory(map, {
      key: label.key, label: label.label, fileTypes: [name],
      size: safeNumber(entry['size']), count: safeNumber(entry['count'])
    });
  }
  return sortedCategories(map);
}

export async function getDetailedStorageUsage(chatLimit: number = 30): Promise<DetailedStorageUsage> {
  const request: TdRequest = { '@type': 'getStorageStatistics' };
  request['chat_limit'] = Math.max(0, Math.min(100, Math.round(chatLimit)));
  const res = await getTdClient().send(request, 30000);
  const chatsRaw = (res['by_chat'] as TdObject[] | undefined) ?? [];
  const chats: ChatStorageUsage[] = [];
  const totalCategories = new Map<string, StorageCategory>();
  for (const raw of chatsRaw) {
    const categories = categoriesOf((raw['by_file_type'] as TdObject[] | undefined) ?? []);
    for (const item of categories) {
      addCategory(totalCategories, {
        key: item.key, label: item.label, fileTypes: item.fileTypes.slice(), size: item.size, count: item.count
      });
    }
    chats.push({
      chatId: (raw['chat_id'] as number | undefined) ?? 0,
      size: safeNumber(raw['size']),
      count: safeNumber(raw['count']),
      categories
    });
  }
  chats.sort((left: ChatStorageUsage, right: ChatStorageUsage): number => right.size - left.size);
  return {
    size: safeNumber(res['size']), count: safeNumber(res['count']),
    categories: sortedCategories(totalCategories), chats
  };
}

export const CACHE_CLEAR_BLOCKED_ERR: string = 'protected_groups_unavailable';
export const CACHE_CLEAR_PROTECTED_CHAT_ERR: string = 'chat_protected_by_rule';
export const CACHE_CLEAR_INVALID_CHAT_ERR: string = 'invalid_chat_id';

export interface CacheClearWithFreedResult {
  freedBytes: number;
  freedKnown: boolean;
}

// size/ttl/count are explicit zero targets. Unlike -1 (TDLib defaults), this
// reliably removes every eligible cached media file while ALWAYS excluding
// protected groups via exclude_chat_ids.
export async function clearCache(): Promise<CacheClearResult> {
  return clearCacheSelection(null, 0);
}

export function canClearStorageCategory(category: StorageCategory): boolean {
  return category.fileTypes.some((name: string): boolean => name !== 'fileTypeSecretThumbnail') &&
    category.fileTypes.every((name: string): boolean => STORAGE_FILE_CATEGORIES.get(name) === category.key);
}

function sanitizeExcludeIds(ids: number[]): number[] {
  const out: number[] = [];
  const seen = new Set<number>();
  for (let i: number = 0; i < ids.length; i++) {
    const id: number = ids[i];
    if (Number.isFinite(id) && id !== 0 && !seen.has(id)) {
      seen.add(id);
      out.push(Math.trunc(id));
    }
  }
  return out;
}

function resolveExcludeIds(explicitExclude?: number[]): number[] {
  if (explicitExclude !== undefined) {
    return sanitizeExcludeIds(explicitExclude);
  }
  if (!canDestructiveCacheActionProceed()) {
    throw new Error(CACHE_CLEAR_BLOCKED_ERR);
  }
  return sanitizeExcludeIds(protectedChatIds());
}

export function buildCacheCleanupRequest(
  fileTypes: string[], chatId: number, reportDeleted: boolean, excludeChatIds: number[] = []
): TdRequest {
  const safeExclude: number[] = sanitizeExcludeIds(excludeChatIds);
  if (chatId !== 0 && safeExclude.indexOf(chatId) >= 0) {
    throw new Error(CACHE_CLEAR_PROTECTED_CHAT_ERR);
  }
  const request: TdRequest = { '@type': 'optimizeStorage' };
  request['size'] = 0;
  request['ttl'] = 0;
  request['count'] = 0;
  request['immunity_delay'] = 0;
  request['file_types'] = fileTypes.map((name: string): TdObject => ({ '@type': name }));
  request['chat_ids'] = chatId !== 0 ? [chatId] : [];
  request['exclude_chat_ids'] = safeExclude;
  request['return_deleted_file_statistics'] = reportDeleted;
  request['chat_limit'] = 0;
  return request;
}

function affectsTopicCustomEmojiCache(category: StorageCategory | null): boolean {
  if (category === null || category.fileTypes.length === 0) {
    return true;
  }
  return category.fileTypes.includes('fileTypeThumbnail') || category.fileTypes.includes('fileTypeSticker');
}

export async function clearCacheAndGetFreedBytes(explicitExclude?: number[]): Promise<number> {
  const exclude: number[] = resolveExcludeIds(explicitExclude);
  const result = await getTdClient().send(buildCacheCleanupRequest([], 0, true, exclude), 60000);
  clearTopicCustomEmojiCache();
  clearPremiumEffectPathCache();
  return safeNumber(result['size']);
}

export async function clearCacheSelection(
  category: StorageCategory | null, chatId: number, explicitExclude?: number[]
): Promise<CacheClearResult> {
  if (category !== null && !canClearStorageCategory(category)) {
    throw new Error('Unsupported storage category');
  }
  const exclude: number[] = resolveExcludeIds(explicitExclude);
  const result = await getTdClient().send(
    buildCacheCleanupRequest(category?.fileTypes ?? [], chatId, false, exclude), 60000
  );
  if (affectsTopicCustomEmojiCache(category)) {
    clearTopicCustomEmojiCache();
    clearPremiumEffectPathCache();
  }
  return { remainingSize: safeNumber(result['size']), remainingCount: safeNumber(result['count']) };
}

export async function clearCacheSelectionAndGetFreed(
  category: StorageCategory | null, chatId: number, requireValidChatId: boolean = false,
  explicitExclude?: number[]
): Promise<CacheClearWithFreedResult> {
  if (requireValidChatId && (!Number.isFinite(chatId) || chatId === 0)) {
    throw new Error(CACHE_CLEAR_INVALID_CHAT_ERR);
  }
  if (category !== null && !canClearStorageCategory(category)) {
    throw new Error('Unsupported storage category');
  }
  const exclude: number[] = resolveExcludeIds(explicitExclude);
  const result = await getTdClient().send(
    buildCacheCleanupRequest(category?.fileTypes ?? [], chatId, true, exclude), 60000
  );
  if (affectsTopicCustomEmojiCache(category)) {
    clearTopicCustomEmojiCache();
    clearPremiumEffectPathCache();
  }
  const rawSize = result['size'] as number | undefined;
  const freedKnown: boolean = rawSize !== undefined && Number.isFinite(rawSize) && rawSize >= 0;
  return { freedBytes: freedKnown ? rawSize! : 0, freedKnown };
}

function networkInfo(type: TdObject | undefined): NetworkBreakdown {
  const raw = type !== undefined ? ((type['@type'] as string | undefined) ?? '') : '';
  if (raw === 'networkTypeWiFi') { return { key: 'wifi', label: 'Wi‑Fi', sent: 0, received: 0, duration: 0 }; }
  if (raw === 'networkTypeMobile') { return { key: 'mobile', label: str('network_mobile'), sent: 0, received: 0, duration: 0 }; }
  if (raw === 'networkTypeMobileRoaming') { return { key: 'roaming', label: str('network_roaming'), sent: 0, received: 0, duration: 0 }; }
  return { key: 'other', label: str('network_other'), sent: 0, received: 0, duration: 0 };
}

function fileNetworkCategory(type: TdObject | undefined): NetworkBreakdown {
  const storage = fileTypeInfo(fileTypeName(type));
  return { key: storage.key, label: storage.label, sent: 0, received: 0, duration: 0 };
}

function addNetwork(target: Map<string, NetworkBreakdown>, item: NetworkBreakdown): void {
  const existing = target.get(item.key);
  if (existing === undefined) { target.set(item.key, item); return; }
  existing.sent += item.sent;
  existing.received += item.received;
  existing.duration += item.duration;
}

function sortedNetwork(map: Map<string, NetworkBreakdown>): NetworkBreakdown[] {
  return Array.from(map.values()).filter((item: NetworkBreakdown): boolean =>
    item.sent > 0 || item.received > 0 || item.duration > 0)
    .sort((left: NetworkBreakdown, right: NetworkBreakdown): number =>
      (right.sent + right.received) - (left.sent + left.received));
}

export async function getNetworkUsage(onlyCurrent: boolean = false): Promise<NetworkUsage> {
  const request: TdRequest = { '@type': 'getNetworkStatistics' };
  request['only_current'] = onlyCurrent;
  const res = await getTdClient().send(request, 15000);
  const entries = (res['entries'] as TdObject[] | undefined) ?? [];
  const byNetwork = new Map<string, NetworkBreakdown>();
  const byCategory = new Map<string, NetworkBreakdown>();
  let sent = 0;
  let received = 0;
  let callDuration = 0;
  for (const entry of entries) {
    const entrySent = safeNumber(entry['sent_bytes']);
    const entryReceived = safeNumber(entry['received_bytes']);
    const duration = safeNumber(entry['duration']);
    sent += entrySent;
    received += entryReceived;
    callDuration += duration;
    const network = networkInfo(entry['network_type'] as TdObject | undefined);
    network.sent = entrySent;
    network.received = entryReceived;
    network.duration = duration;
    addNetwork(byNetwork, network);
    const type = (entry['@type'] as string | undefined) ?? '';
    let category: NetworkBreakdown;
    if (type === 'networkStatisticsEntryCall') {
      category = { key: 'call', label: str('network_calls'), sent: 0, received: 0, duration: 0 };
    } else {
      category = fileNetworkCategory(entry['file_type'] as TdObject | undefined);
    }
    category.sent = entrySent;
    category.received = entryReceived;
    category.duration = duration;
    addNetwork(byCategory, category);
  }
  return {
    sent, received, callDuration,
    sinceDate: safeNumber(res['since_date']),
    byNetwork: sortedNetwork(byNetwork), byCategory: sortedNetwork(byCategory)
  };
}

export async function resetNetworkUsage(): Promise<void> {
  await getTdClient().send({ '@type': 'resetNetworkStatistics' } as TdRequest, 15000);
}

export async function clearAllDrafts(): Promise<void> {
  const request: TdRequest = { '@type': 'clearAllDraftMessages' };
  request['exclude_secret_chats'] = true;
  await getTdClient().send(request, 20000);
}

export async function prepareAutosaveSettings(): Promise<void> {
  await getTdClient().send({ '@type': 'getAutosaveSettings' } as TdRequest, 15000);
}

export async function syncAutosaveSettings(scope: string, enabled: boolean,
  maxVideoSize: number = 64 * 1024 * 1024): Promise<void> {
  const scopeType = scope === 'channel' ? 'autosaveSettingsScopeChannelChats'
    : (scope === 'group' ? 'autosaveSettingsScopeGroupChats' : 'autosaveSettingsScopePrivateChats');
  const settings: TdObject = { '@type': 'scopeAutosaveSettings' };
  settings['autosave_photos'] = enabled;
  settings['autosave_videos'] = enabled;
  settings['max_video_file_size'] = maxVideoSize;
  const request: TdRequest = { '@type': 'setAutosaveSettings' };
  request['scope'] = { '@type': scopeType } as TdObject;
  request['settings'] = settings;
  await getTdClient().send(request, 15000);
}

export async function applyCacheLimit(limitBytes: number, context?: common.Context): Promise<void> {
  if (!shouldTrimCache(limitBytes)) {
    return;
  }
  try {
    if (context !== undefined) {
      const ok: boolean = await ensureProtectedChats(context);
      if (!ok) {
        logE('StorageApi.applyCacheLimit skipped: protected groups failed to load');
        return;
      }
    } else if (!canDestructiveCacheActionProceed()) {
      logE('StorageApi.applyCacheLimit skipped: protected groups not ready');
      return;
    }
    await getTdClient().send(buildCacheTrimRequest(limitBytes, protectedChatIds()) as TdRequest, 60000);
    clearTopicCustomEmojiCache();
    clearPremiumEffectPathCache();
  } catch (e) {
    const error = e as TdError;
    logE(`StorageApi.applyCacheLimit failed: ${error.message}`);
  }
}
