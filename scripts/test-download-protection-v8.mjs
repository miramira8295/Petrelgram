import assert from 'node:assert/strict';
import fs from 'node:fs';

function read(path) {
  return fs.readFileSync(path, 'utf8');
}

let checks = 0;
function check(cond, msg) {
  assert.ok(cond, msg);
  checks++;
}

// 1. CacheLimit disables hidden 7-day TTL & forwards exclude_chat_ids
const cacheLimit = read('entry/src/main/ets/store/CacheLimit.ets');
check(cacheLimit.includes('CACHE_TRIM_NO_TTL: number = 2147483647'), 'CacheLimit must define CACHE_TRIM_NO_TTL');
check(cacheLimit.includes('CACHE_TRIM_NO_COUNT: number = 2147483647'), 'CacheLimit must define CACHE_TRIM_NO_COUNT');
check(cacheLimit.includes("request['exclude_chat_ids']"), 'CacheLimit must pass exclude_chat_ids');

// 2. ProtectedChatsStore fail-safe & flush-before-memory-update & slot isolation
const protectedStore = read('entry/src/main/ets/store/ProtectedChatsStore.ets');
check(protectedStore.includes('groups@${slot}'), 'ProtectedChatsStore must isolate by account slot');
check(protectedStore.includes('await prefs.flush()'), 'ProtectedChatsStore must flush before memory update');
check(protectedStore.includes("loadState === 'ready'"), 'ProtectedChatsStore must gate destructive actions on ready');

// 3. Peripheral fixes: SavedLocalRegistry slot isolation, mediaSaver src-before-dest, DataStorage watchdog cleanup, KeepAlive
const savedLocal = read('entry/src/main/ets/store/SavedLocalRegistry.ets');
check(savedLocal.includes('records@${slot}'), 'SavedLocalRegistry must isolate by account slot');
const mediaSaver = read('entry/src/main/ets/util/mediaSaver.ets');
check(mediaSaver.indexOf('fs.openSync(srcPath, fs.OpenMode.READ_ONLY)') <
  mediaSaver.indexOf('fs.openSync(destUri'), 'mediaSaver.copyToUri must open src before creating dest');
const dataStorage = read('entry/src/main/ets/pages/main/DataStoragePage.ets');
check(dataStorage.includes('this.clearDownloadPathWatchdog()'), 'DataStoragePage must clear watchdog on disappear');
check(dataStorage.includes('pages/main/ProtectedGroupsPage'), 'DataStoragePage must expose ProtectedGroupsPage entry');
const dcStore = read('entry/src/main/ets/store/DownloadCenterStore.ets');
check(dcStore.includes('acquireTransferKeepAlive') && dcStore.includes('releaseTransferKeepAlive'),
  'DownloadCenterStore.saveToLocal must wrap with background keep-alive');
check(dcStore.includes('pruneUnprotectedCacheRecords'), 'DownloadCenterStore.clearAllCache must prune stale unprotected records');

// 4. 3 new pages registered in main_pages.json
const mainPages = read('entry/src/main/resources/base/profile/main_pages.json');
check(mainPages.includes('pages/main/ProtectedGroupsPage'), 'ProtectedGroupsPage registered');
check(mainPages.includes('pages/main/AddProtectedGroupsPage'), 'AddProtectedGroupsPage registered');
check(mainPages.includes('pages/main/GroupCacheDetailPage'), 'GroupCacheDetailPage registered');

// 5. AddProtectedGroupsPage loads both main and archive, filters eligible chat kinds (private/group/channel, excluding secret), seeds Saved Messages once
const model = read('entry/src/main/ets/util/protectedChatsModel.ets');
check(model.includes("kind === 'channel'") && model.includes("kind === 'private'"),
  'protectedChatsModel must allow channel and private kinds');
check(model.includes('buildDefaultSavedMessagesRecord'), 'protectedChatsModel must provide Saved Messages default helper');
check(protectedStore.includes('saved_seeded@${slot}'), 'ProtectedChatsStore must track one-time Saved Messages seeding per slot');
const addPage = read('entry/src/main/ets/pages/main/AddProtectedGroupsPage.ets');
check(addPage.includes("ensureFullyLoaded('main')") && addPage.includes("ensureFullyLoaded('archive')"),
  'AddProtectedGroupsPage must load main and archive lists');
check(addPage.includes('isEligibleProtectedGroupKind'), 'AddProtectedGroupsPage must filter eligible chat kinds');
check(addPage.includes('FILTER_PRIVATE') && addPage.includes('FILTER_CHANNEL'),
  'AddProtectedGroupsPage must support private and channel filter chips');
check(addPage.includes('saveFailed'), 'AddProtectedGroupsPage must preserve selection on save failure');

// 6. DownloadCenterPage & StorageUsagePage sheets, version check, motion & performance
const dcPage = read('entry/src/main/ets/pages/main/DownloadCenterPage.ets');
check(dcPage.includes('ClearCacheConfirmSheet') && dcPage.includes('ClearCacheResultSheet'),
  'DownloadCenterPage must use ClearCacheConfirmSheet & ClearCacheResultSheet');
check(dcPage.includes('protectedChatsVersion()'), 'DownloadCenterPage must snapshot protectedChatsVersion before clearing');
check(dcPage.includes('MultiSourceConflictSheet') && dcPage.includes('CellularOnceSheet'),
  'DownloadCenterPage must wire multi-source conflict and cellular once sheets');
check(dcPage.includes('NumericTextTransition'), 'DownloadCenterPage must use NumericTextTransition');

const dcRow = read('entry/src/main/ets/pages/main/DownloadCenterRow.ets');
check(dcRow.includes('@ReusableV2'), 'DownloadCenterRow must stay @ReusableV2');
check(dcRow.includes('enableSmoothEffect: true'), 'DownloadCenterRow progress bar must enable smooth effect');
check(dcRow.includes('ReplaceSymbolEffect'), 'DownloadCenterRow must use ReplaceSymbolEffect on pause/resume');
check(!dcRow.includes('checkmark_shield_fill'), 'DownloadCenterRow must not use unverified checkmark_shield_fill');

const usagePage = read('entry/src/main/ets/pages/main/StorageUsagePage.ets');
check(usagePage.includes('DownloadCenterStorageCard') && usagePage.includes('CacheLimitPickerSheet'),
  'StorageUsagePage must reuse DownloadCenterStorageCard and CacheLimitPickerSheet');
check(usagePage.includes('pages/main/GroupCacheDetailPage'), 'StorageUsagePage must open GroupCacheDetailPage for protected groups');

console.log(`DOWNLOAD PROTECTION V8 CONTRACT: PASS (${checks} checks)`);
