// Replay the compiled download center against controlled TDLib replies and a manual clock.
import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const compiled = 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/';
const source = path => fs.readFileSync(compiled + path + '.ts', 'utf8');
const moduleBody = path => source(path).replace(/^import\b.*;\r?$/gm, '').replace(/^export /gm, '');
const cardAst = ts.createSourceFile('card.ts', source('pages/main/DownloadCenterStorageCard'), ts.ScriptTarget.Latest, true);
const card = cardAst.statements.find(n => n.name?.getText(cardAst) === 'DownloadCenterStorageCard');
const cardMethods = ['cacheText', 'overOrdinaryLimit'].map(name =>
  card.members.find(m => m.name?.getText(cardAst) === name).getText(cardAst));
const usageAst = ts.createSourceFile('usage.ts', source('pages/main/StorageUsagePage'), ts.ScriptTarget.Latest, true);
const usage = usageAst.statements.find(n => n.name?.getText(usageAst) === 'StorageUsagePage');
const usageMember = name => usage.members.find(n => n.name?.getText(usageAst) === name);
function uiArgument(method, call) {
  function find(node) {
    if (ts.isCallExpression(node) && node.expression.getText(usageAst) === call) {
      return node.arguments[0].getText(usageAst);
    }
    return ts.forEachChild(node, find);
  }
  const arg = find(usageMember(method));
  assert.ok(arg, call);
  return arg;
}
const js = ts.transpileModule([
  moduleBody('util/protectedChatsModel'), moduleBody('util/downloadCenterModel'),
  moduleBody('store/StorageApi'), moduleBody('store/DownloadCenterStore'),
  'globalThis.Store = DownloadCenterStore; globalThis.Card = class {' + cardMethods.join('\n') + '};',
  'globalThis.storage = {getDetailedStorageUsage, clearCacheSelection, clearCacheSelectionAndGetFreed, clearCache};',
  'globalThis.Page = class {' +
    usageMember('openClearConfirm').getText(usageAst) + '\n' +
    usageMember('executePendingClear').getText(usageAst) +
    ' categoryEnabled(item){return ' + uiArgument('categoryRow','Column.enabled') + ';}' +
    ' selectCategory(item){(' + uiArgument('categoryRow','Column.onClick') + ')(); this.executePendingClear();}' +
    ' selectChat(item){(' + uiArgument('chatsCard','ListItem.onClick') + ')(); if (this.clearConfirmOpen) this.executePendingClear();} };'
].join('\n'), { compilerOptions: { target: ts.ScriptTarget.ES2022 } }).outputText;
const nextTurn = () => new Promise(resolve => setImmediate(resolve));
const noOp = () => {};
const entry = (fileId, state = 'complete') => ({ fileId, state, source: 'cache', size: 2048, downloaded: 2048, path: '/cache/' + fileId });

function fixture() {
  const calls = [], timers = new Map(), handlers = new Map();
  let timer = 0;
  const client = {
    send(request) {
      return new Promise((resolve, reject) => calls.push({ request, resolve, reject }));
    },
    onUpdate(type, cb) { handlers.set(type, cb); return () => handlers.delete(type); }
  };
  let emojiCacheClears = 0;
  const host = vm.createContext({
    getTdClient: () => client, forgetCachedMedia: noOp, stopBackgroundCache: async () => {}, isBackgroundCaching: () => false,
    clearTopicCustomEmojiCache: () => { emojiCacheClears++; },
    clearPremiumEffectPathCache: noOp,
    cacheRecordFor: () => undefined, pruneUnprotectedCacheRecords: noOp,
    canDestructiveCacheActionProceed: () => true, ensureProtectedChats: async () => true,
    isCacheFileProtected: () => false, otherProtectedSourceForFile: () => 0,
    protectedChatIdSet: () => new Set(), protectedChatIds: () => [], protectedChatsState: () => 'ready',
    protectedChatsVersion: () => 1, subscribeProtectedChats: () => noOp,
    acquireTransferKeepAlive: () => 1, releaseTransferKeepAlive: noOp,
    manualDownloadNotifications: { afterFileRemoval: () => noOp, paused: () => undefined },
    downloadSaveService: { afterFileRemoval: () => noOp }, afterBackgroundCacheRemoval: () => noOp,
    str: key => key, showToast: noOp, COLOR_TEXT_SECONDARY: '', DANGER: '',
    storageStatistics: { getFreeSize: async () => 100000 }, logE: noOp, logW: noOp, clearTimeout: id => timers.delete(id),
    setTimeout(fn) { timers.set(++timer, fn); return timer; }
  });
  vm.runInContext(js, host);
  const publications = [];
  const store = new host.Store(() => publications.push(store.totalCacheBytes));
  return { store, publications, Card: host.Card, Page: host.Page, storage: host.storage, calls,
    emojiCacheClears: () => emojiCacheClears,
    stats: () => calls.filter(c => c.request['@type'] === 'getStorageStatistics'),
    runTimers() { for (const [id, fn] of [...timers]) { timers.delete(id); fn(); } },
    file(id, done) {
      handlers.get('updateFile')({file: { id, size: 2048, local: {is_downloading_completed: done,
        is_downloading_active: !done, downloaded_size: done ? 2048 : 512, path: done ? '/cache/' + id : ''} }});
    }
  };
}

{
  const f = fixture();
  const card = Object.assign(new f.Card(), { cacheBytes: f.store.totalCacheBytes, localBytes: 1024, ordinaryLimit: 512 });
  assert.equal(card.cacheText(), '--');
  assert.equal(card.overOrdinaryLimit(), false);
  f.store.loadStats(); f.runTimers();
  f.stats()[0].resolve({ size: 0 }); await nextTurn();
  card.cacheBytes = f.store.totalCacheBytes;
  assert.equal(card.cacheText(), '0 B');
  card.cacheBytes = 1024;
  assert.equal(card.overOrdinaryLimit(), true);
}

{
  const f = fixture(), last = entry(41);
  f.store.cached = [last];
  f.store.loadStats(); f.runTimers();
  const deletion = f.store.deleteCache(last);
  const deleting = f.calls.find(c => c.request['@type'] === 'deleteFile');
  assert.equal(deleting.request.file_id, 41);
  deleting.resolve({}); await deletion;
  assert.equal(f.store.cached.length, 0);
  f.stats()[0].resolve({ size: 2048 }); await nextTurn();
  assert.equal(f.publications.includes(2048), false, 'pre-deletion scan must not publish');
  f.runTimers();
  assert.equal(f.stats().length, 2);
  f.stats()[1].resolve({ size: 0 }); await nextTurn();
  assert.equal(f.store.totalCacheBytes, 0);
}

{
  const f = fixture();
  const files = [entry(51), entry(52, 'partial'), entry(53)];
  f.store.cached = files.slice();
  const batch = f.store.deleteBatch(files);
  for (const file of files) {
    await nextTurn();
    const deletion = f.calls.find(call => call.request.file_id === file.fileId);
    assert.equal(deletion.request['@type'], 'deleteFile');
    deletion.resolve({});
    await nextTurn();
    if (file !== files.at(-1)) { f.runTimers(); assert.equal(f.stats().length, 0); }
  }
  assert.equal(await batch, 3);
  f.runTimers();
  assert.equal(f.stats().length, 1, 'slow individual deletes and cancels share one batch scan');
  f.stats()[0].resolve({ size: 256 }); await nextTurn();
  assert.equal(f.store.totalCacheBytes, 256);
}

{
  const f = fixture();
  f.store.cached = [entry(60, 'partial')]; f.store.watchFiles();
  f.file(60, false); f.runTimers(); assert.equal(f.stats().length, 0);
  f.file(60, true); f.file(60, true); f.runTimers();
  assert.equal(f.stats().length, 1, 'completion refreshes once; progress and duplicate completion are cheap');
  f.stats()[0].resolve({ size: 2048 }); await nextTurn();
  assert.equal(f.store.totalCacheBytes, 2048);
}

{
  const f = fixture();
  f.store.totalCacheBytes = 42;
  f.store.loadStats(); f.runTimers();
  f.store.reload = async () => f.store.loadStats(); // The history reload is independent of storage reporting.
  const cleared = f.store.clearAllCache({});
  await nextTurn();
  const optimize = f.calls.find(c => c.request['@type'] === 'optimizeStorage');
  assert.equal(optimize.request.return_deleted_file_statistics, true);
  optimize.resolve({size: 8000}); assert.equal(await cleared, 8000, 'report the actual TDLib deletion, even with a stale card');
  f.stats()[0].resolve({size: 8040}); await nextTurn();
  assert.equal(f.publications.includes(8040), false, 'a pre-clear scan cannot restore its reading');
  f.runTimers(); f.stats()[1].resolve({size: 40}); await nextTurn();
  assert.equal(f.store.totalCacheBytes, 40, 'retained cache is still included');
}

for (const alreadyReading of [false, true]) {
  const f = fixture();
  f.store.loadStats(); if (alreadyReading) { f.runTimers(); }
  f.store.dispose(); f.runTimers();
  if (alreadyReading) { f.stats()[0].resolve({size: 2048}); }
  await nextTurn(); f.runTimers();
  assert.equal(f.stats().length, Number(alreadyReading));
  assert.equal(f.publications.length, 0);
  assert.equal(f.store.totalCacheBytes, -1);
}
{
  const f = fixture();
  // FileStats groups by the public TDLib types. Temp is fileTypeUnknown, both wallpaper
  // and background are fileTypeWallpaper, video and video notes are separate public types.
  const group = (chat_id, types) => ({chat_id, by_file_type: types.map(([name, size]) => ({
    file_type: {'@type': name}, size, count: 1
  }))});
  const read = f.storage.getDetailedStorageUsage(30);
  f.stats()[0].resolve({size: 7296, count: 8, by_chat: [
    group(11, [['fileTypeNotificationSound', 64], ['fileTypeDocument', 4096], ['fileTypeVideo', 2048], ['fileTypeWallpaper', 128]]),
    group(22, [['fileTypeUnknown', 256], ['fileTypeNotificationSound', 64], ['fileTypeVideoNote', 512], ['fileTypeSecure', 128]])
  ]});
  const stats = await read;
  const category = key => stats.categories.find(it => it.key === key);
  const other = category('other');
  assert.equal(other.size, 512);
  assert.deepEqual(Array.from(stats.chats.find(x => x.chatId === 11).categories.find(x => x.key === 'other').fileTypes),
    ['fileTypeNotificationSound'], 'global aggregation must not mutate the first chat');
  const page = Object.assign(new f.Page(), {
    active: true, actionKey: '', load: noOp, loadFreeSpace: noOp, openGroupDetail: noOp
  });
  async function confirm(action, expected, owners = [], expectFreedReport = true) {
    const before = f.calls.length;
    const result = action();
    await nextTurn();
    assert.equal(f.calls.length, before + 1);
    const {request, resolve} = f.calls.at(-1);
    assert.equal(request['@type'], 'optimizeStorage');
    assert.equal(request.return_deleted_file_statistics, expectFreedReport);
    assert.deepEqual(Array.from(request.file_types, x => x['@type']).sort(), expected.slice().sort());
    assert.deepEqual(Array.from(request.chat_ids), owners);
    resolve({size: 0, count: 0});
    await result; await nextTurn();
  }
  assert.equal(page.categoryEnabled(other), true);
  await confirm(() => page.selectCategory(other), ['fileTypeNotificationSound', 'fileTypeUnknown', 'fileTypeSecure']);
  await confirm(() => page.selectCategory(category('file')), ['fileTypeDocument']);
  await confirm(() => page.selectCategory(category('video')), ['fileTypeVideo', 'fileTypeVideoNote']);
  await confirm(() => page.selectCategory(category('wallpaper')), ['fileTypeWallpaper']);
  await confirm(() => page.selectChat({chatId:22, size:960, title:'chat', isProtected:false}), [], [22]);
  await confirm(() => f.storage.clearCache(), [], [], false);
  const before = f.calls.length;
  page.selectChat({chatId:0, size:256, title:'combined'});
  for (const types of [[], [''], ['fileTypeNone'], ['fileTypeFuture'], ['fileTypeSecretThumbnail'],
    ['fileTypeNotificationSound', ''], ['fileTypeDocument']]) {
    const unknown = {...other, fileTypes:types};
    assert.equal(page.categoryEnabled(unknown), false, 'only representable category scopes can be cleared');
    await assert.rejects(f.storage.clearCacheSelection(unknown, 0), /Unsupported storage category/);
  }
  assert.equal(f.calls.length, before, 'invalid or protected selections must never fall back to global cleanup');

  // Verify topic custom emoji cache invalidation scope: only full clear,
  // thumbnail, and sticker clears invalidate the cache.
  const clearBeforeScope = f.emojiCacheClears();
  await confirm(() => f.storage.clearCacheSelection({ key: 'profile', label: 'profile', fileTypes: ['fileTypeProfilePhoto'], size: 1, count: 1 }, 0),
    ['fileTypeProfilePhoto'], [], false);
  await confirm(() => f.storage.clearCacheSelection({ key: 'video', label: 'video', fileTypes: ['fileTypeVideo'], size: 1, count: 1 }, 0),
    ['fileTypeVideo'], [], false);
  assert.equal(f.emojiCacheClears(), clearBeforeScope, 'clearing profile or video must not invalidate topic emoji cache');
  await confirm(() => f.storage.clearCacheSelection({ key: 'thumbnail', label: 'thumbnail', fileTypes: ['fileTypeThumbnail'], size: 1, count: 1 }, 0),
    ['fileTypeThumbnail'], [], false);
  assert.equal(f.emojiCacheClears(), clearBeforeScope + 1, 'clearing thumbnails must invalidate topic emoji cache');
  await confirm(() => f.storage.clearCacheSelection({ key: 'sticker', label: 'sticker', fileTypes: ['fileTypeSticker'], size: 1, count: 1 }, 0),
    ['fileTypeSticker'], [], false);
  assert.equal(f.emojiCacheClears(), clearBeforeScope + 2, 'clearing stickers must invalidate topic emoji cache');
  await confirm(() => f.storage.clearCacheSelectionAndGetFreed(null, 0, false), [], [], true);
  assert.equal(f.emojiCacheClears(), clearBeforeScope + 3, 'full cache clear must invalidate topic emoji cache');
}
console.log('Download center cache statistics, stale reads, deletion, disposal and scoped storage cleanup passed.');
