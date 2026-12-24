import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { test } from 'node:test';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const source = name => readFileSync(new URL('../entry/src/main/ets/' + name + '.ets', import.meta.url), 'utf8');
const withoutImports = code => code.replace(/^import [\s\S]*?;\n/gm, '').replace(/\bexport /g, '');
const gridModelSrc = withoutImports(source('pages/common/TargetGrid').split('@Reusable')[0])
  .replace(/@Observed\b/g, '');
const page = withoutImports(source('pages/chat/ForwardSheet').split('  @Styles')[0] + '\n}')
  .replace(/@Component\b/g, '').replace(/\bstruct ForwardSheet/, 'class ForwardSheet')
  .replace(/@StorageProp\([^)]*\)|@State\b|@Prop\b/g, '');
const code = [
  'tdkit/TdTypes', 'util/deletedUser', 'util/chatPermissions', 'util/sendPermissions',
  'store/SendPermissionApi', 'services/TargetSendFilter',
  'store/ListKey', 'util/shareSearch', 'util/forwardFolders', 'util/targetSelection', 'services/ShareChatSearch'
]
  .map(path => withoutImports(source(path)))
  .concat(gridModelSrc, page, '({ForwardSheet, TargetGridModel, TargetSendFilter, searchShareRows, localShareRows})').join('\n');
const compiled = ts.transpileModule(code, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;
const row = (id, title = 'Bird') => ({id, title, lastMessageDate: 1, avatarPath: '', initials: title.slice(0, 1), lastMessageText: '', isSavedMessages: false});
const main = row(1), archived = row(-10001), overlap = row(-10002), archOnly = row(-10003);
const cold = -10005;
function environment(seedMain = [main, overlap], seedArchive = [overlap, archived], options = {}) {
  const lists = new Map([['main', seedMain.slice()], ['archive', seedArchive.slice()], ['folder:5', [archOnly]]]);
  const entries = new Map([...seedMain, ...seedArchive, archOnly].map(chat => [chat.id, chat]));
  const listeners = new Map(), loads = [], flushes = [], gets = [], gridUpdates = [], exhausted = new Set();
  let onLoadMore = null, onEnsureLoaded = null, onFlushSnapshot = null;
  class FakeDataSource {
    items = [];
    update(items, ids) { this.items = items; gridUpdates.push(ids.slice()); }
    totalCount() { return this.items.length; }
  }
  const store = {
    selfUserId: () => options.selfId || 0, allEntries: () => [...entries.values()], entryOf: id => entries.get(id),
    inAnyChatList: id => [...lists.values()].some(chats => chats.some(chat => chat.id === id)),
    inNonArchiveList: id => [...lists].some(([key,chats]) => key !== 'archive' && chats.some(chat => chat.id === id)),
    isInFolder: (folder,id) => (lists.get('folder:' + folder) || []).some(chat => chat.id === id),
    isListExhausted: key => exhausted.has(key),
    getChats: key => lists.get(key) || [],
    subscribe: (callback,key) => { listeners.set(key,callback); callback(); return () => listeners.delete(key); },
    ensureLoaded: async key => { loads.push(['ensure',key]); if (onEnsureLoaded) await onEnsureLoaded(key); return true; },
    loadMore: async key => { loads.push(['more',key]); if (onLoadMore) await onLoadMore(key); return true; },
    flushChatListSnapshot: async () => { flushes.push('flush'); if (onFlushSnapshot) await onFlushSnapshot(); return true; }
  };
  const outsiders = Array.from({length: 27}, (_, i) => 100 + i);
  const defaultSend = async request => {
    if (request['@type'] === 'searchChats') return {chat_ids: [...outsiders, cold, archived.id, archOnly.id, 44]};
    gets.push(request.chat_id);
    let positions = [];
    if ([archived.id, cold].includes(request.chat_id)) positions = [{order:'12',list:{'@type':'chatListArchive'}}];
    if (request.chat_id === archOnly.id) positions = [{order:'10',list:{'@type':'chatListFolder',chat_folder_id:5}}];
    if (request.chat_id === 44) positions = [{order:'0',list:{'@type':'chatListArchive'}}];
    return {id:request.chat_id, title:'Bird', positions};
  };
  const client = { send: async (request, _timeoutMs) => (options.send ? options.send(request, defaultSend) : defaultSend(request)) };
  const api = vm.runInNewContext(compiled, {getChatStore:()=>store, getFolderStore:()=>({subscribe:()=>()=>{}}),
    getTdClient:()=>client, getActiveTdUserId:()=>options.selfId || 0,
    KeyedListDataSource: FakeDataSource, computeInitials:()=>'', str:s=>s, logE:()=>{}, showToast:()=>{},
    acquireBannerQuietReason:()=>()=>{},
    isAnimationPath:()=>false, setTimeout, clearTimeout, console });
  return {api,lists,entries,exhausted,listeners,loads,flushes,gets,gridUpdates,
    setOnEnsureLoaded: fn => { onEnsureLoaded = fn; },
    setOnLoadMore: fn => { onLoadMore = fn; },
    setOnFlushSnapshot: fn => { onFlushSnapshot = fn; }};
}

test('forward lists use static snapshots without live ChatStore subscriptions, deduplicate main+archive, and re-snapshot on folder changes', async () => {
  const {api,lists,listeners,loads,gridUpdates} = environment();
  const sheet = new api.ForwardSheet();
  sheet.captureSnapshot();
  assert.equal(listeners.size, 0, 'static snapshot does not subscribe to live ChatStore updates');
  assert.deepEqual(Array.from(sheet.chats, chat => chat.id), [main.id, overlap.id, archived.id]);
  sheet.setAllowedTargetIds([main.id, archived.id]);
  sheet.rebuildDisplayRows();
  assert.deepEqual(Array.from(sheet.filteredChats(), r => r.chatId), [main.id, archived.id]);
  assert.equal(sheet.gridModel.count(), 2);

  // Tapping an avatar toggles TargetRowState in O(1) without rebuilding LazyForEach.
  const updatesBeforeTap = gridUpdates.length;
  sheet.toggleTarget(archived.id);
  assert.equal(sheet.gridModel.stateOf(archived.id).selected, true);
  assert.equal(sheet.gridModel.stateOf(main.id).selected, false);
  assert.equal(gridUpdates.length, updatesBeforeTap, 'tap selection must not rebuild LazyForEach dataset');

  // Background ChatStore reordering does not jump the open static list.
  lists.set('main', [row(999, 'New Top'), main, overlap, archived]);
  assert.deepEqual(Array.from(sheet.chats, chat => chat.id), [main.id, overlap.id, archived.id]);

  await sheet.loadListPages(false); await sheet.loadListPages(true);
  assert.deepEqual(loads, [['ensure','main'],['ensure','archive'],['more','main'],['more','archive']]);

  sheet.selectFolder(5);
  assert.equal(listeners.size, 0);
  assert.deepEqual(Array.from(sheet.chats, c => c.id), [archOnly.id]);
  sheet.selectFolder(0);
  assert.equal(listeners.size, 0);
  assert.equal(sheet.chats.filter(c => c.id === archived.id).length, 1);
  sheet.aboutToDisappear();
  assert.equal(listeners.size, 0);
});

test('forward picker windows initial snapshot to 48 chats and pages locally before calling store.loadMore', async () => {
  const manyMain = Array.from({ length: 70 }, (_, i) => row(i + 1, `Chat ${i + 1}`));
  const manyArchive = Array.from({ length: 5 }, (_, i) => row(-20000 - i, `Arch ${i + 1}`));
  const { api, lists, loads, setOnLoadMore } = environment(manyMain, manyArchive);
  const sheet = new api.ForwardSheet();
  const includedBatches = [];
  sheet.targetFilter = {
    include: ids => includedBatches.push(ids.slice()),
    checkingIds: () => false,
    dispose() {}
  };
  sheet.captureSnapshot();
  assert.equal(sheet.chats.length, 48, 'initial visible slice is bounded to 48 chats');
  assert.equal(includedBatches[0].length, 48, 'permission filter only receives the first window');

  // First loadMoreTargets expands local window without calling TDLib loadMore.
  sheet.loadMoreTargets();
  assert.equal(loads.length, 0, 'local snapshot paging avoids unnecessary store.loadMore');
  assert.equal(sheet.chats.length, 75);

  // Next loadMoreTargets exhausts local pool and appends newly fetched chats at the end.
  const lateChat = row(5000, 'Late Chat');
  setOnLoadMore(key => {
    if (key === 'main') { lists.set('main', [lateChat, ...lists.get('main')]); }
  });
  sheet.loadMoreTargets();
  await new Promise(done => setTimeout(done, 10));
  assert.deepEqual(loads, [['more', 'main'], ['more', 'archive']]);
  assert.equal(sheet.chats.length, 76);
  assert.equal(sheet.chats[0].id, 1, 'earlier visible items stay in their static positions');
  assert.equal(sheet.chats[75].id, lateChat.id, 'newly fetched chats append at the tail');
});

test('search covers local and late TDLib archive matches, keeps external sharing and custom folders scoped, handles cleared positions', async () => {
  const {api,gets} = environment();
  const ids = rows => Array.from(rows, item => item.chatId);
  assert.ok(ids(api.localShareRows('Bir',0,true)).includes(archived.id));
  assert.ok(!ids(api.localShareRows('Bir',0)).includes(archived.id));
  const all = ids(await api.searchShareRows('Bir',0,true));
  assert.ok(all.includes(cold) && all.includes(archived.id));
  assert.ok(!all.includes(44) && !all.includes(100));
  assert.ok(gets.length > 20);
  const external = ids(await api.searchShareRows('Bir'));
  assert.ok(!external.includes(cold) && !external.includes(archived.id));
  assert.deepEqual(ids(await api.searchShareRows('Bir',5,true)), [archOnly.id]);
});

test('the forward search box propagates archive scope through immediate and debounced results and rejects stale folder replies', async () => {
  const {api} = environment();
  const sheet = new api.ForwardSheet();
  sheet.onQueryChanged('Bird');
  assert.ok(sheet.results.some(r => r.chatId === archived.id));
  await new Promise(done => setTimeout(done, 250));
  assert.ok(sheet.results.some(r => r.chatId === cold));
  sheet.selectFolder(5);
  sheet.onQueryChanged('no match');
  sheet.onQueryChanged('');
  await new Promise(done => setTimeout(done, 250));
  assert.equal(sheet.results.length,0);
  sheet.aboutToDisappear();
});

function writableChannelClient(writableSet) {
  return async (request) => {
    const type = request['@type'];
    if (type === 'createPrivateChat') { return { '@type': 'chat', id: request.user_id }; }
    if (type === 'getMessages') {
      return { '@type': 'messages', messages: request.message_ids.map(id => ({ id, content: { '@type': 'messageText' } })) };
    }
    if (type === 'getChat') {
      const chatId = request.chat_id;
      if (chatId > 0) {
        return { '@type': 'chat', id: chatId, type: { '@type': 'chatTypePrivate', user_id: chatId } };
      }
      return {
        '@type': 'chat', id: chatId,
        type: { '@type': 'chatTypeSupergroup', supergroup_id: -chatId, is_channel: true }
      };
    }
    if (type === 'getUser') {
      return { '@type': 'user', id: request.user_id, type: { '@type': 'userTypeRegular' } };
    }
    if (type === 'getSupergroup') {
      const chatId = -request.supergroup_id;
      return {
        '@type': 'supergroup',
        id: request.supergroup_id,
        is_channel: true,
        status: writableSet.has(chatId)
          ? { '@type': 'chatMemberStatusCreator', is_member: true }
          : { '@type': 'chatMemberStatusMember' }
      };
    }
    return { '@type': 'ok' };
  };
}

async function waitUntil(pred, timeoutMs = 1500) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (pred()) { return; }
    await new Promise(done => setTimeout(done, 15));
  }
}

test('forward folder auto-pages past 48 when read-only channels dominate the first window', async () => {
  const folderChats = Array.from({ length: 120 }, (_, i) => row(-1000 - i, `Chan ${i}`));
  const writable = new Set([
    -1000, // in first 48 (index 0) alongside 47 read-only channels
    -1050, -1060, -1075, -1090, -1105, -1118 // past index 48
  ]);
  const env = environment([], [], { selfId: 99, send: writableChannelClient(writable) });
  env.lists.set('folder:5', folderChats);
  env.exhausted.add('folder:5');
  const sheet = new env.api.ForwardSheet();
  sheet.sourceChatId = 1;
  sheet.messageIds = [10];
  sheet.aboutToAppear();
  sheet.selectFolder(5);
  await waitUntil(() => sheet.filteredChats().length >= 8 && !sheet.checkingVisible);
  const shownIds = sheet.filteredChats().map(r => r.chatId);
  assert.equal(shownIds[0], 99, 'Saved Messages stays pinned first');
  for (const id of writable) {
    assert.ok(shownIds.includes(id), `writable folder channel ${id} should be revealed automatically`);
  }
  assert.equal(shownIds.length, 8, 'only Saved Messages + 7 writable channels appear');
  sheet.aboutToDisappear();
});

test('forward cold folder flushes deferred ChatStore snapshot after ensureLoaded and loadMore', async () => {
  const page1 = Array.from({ length: 30 }, (_, i) => row(-2000 - i, `Cold1 ${i}`));
  const page2 = Array.from({ length: 10 }, (_, i) => row(-2100 - i, `Cold2 ${i}`));
  const writable = new Set([-2005, -2103, -2109]);
  const env = environment([], [], { selfId: 99, send: writableChannelClient(writable) });
  env.lists.set('folder:7', []);
  let pendingBatch = [];
  let pageCount = 0;
  env.setOnEnsureLoaded(key => {
    if (key === 'folder:7' && pageCount === 0) {
      pendingBatch = page1.slice();
      pageCount = 1;
    }
  });
  env.setOnLoadMore(key => {
    if (key === 'folder:7' && pageCount === 1) {
      pendingBatch = pendingBatch.concat(page2);
      pageCount = 2;
      env.exhausted.add('folder:7');
    }
  });
  // Chats only become visible in store.getChats() after flushChatListSnapshot resolves.
  env.setOnFlushSnapshot(() => {
    if (pendingBatch.length > 0) {
      env.lists.set('folder:7', env.lists.get('folder:7').concat(pendingBatch));
      pendingBatch = [];
    }
  });
  const sheet = new env.api.ForwardSheet();
  sheet.sourceChatId = 1;
  sheet.messageIds = [10];
  sheet.aboutToAppear();
  sheet.selectFolder(7);
  await waitUntil(() => sheet.filteredChats().length >= 4 && !sheet.checkingVisible && !sheet.loadingMore);
  const shownIds = sheet.filteredChats().map(r => r.chatId);
  for (const id of writable) {
    assert.ok(shownIds.includes(id), `deferred flush should surface writable channel ${id}`);
  }
  assert.ok(env.flushes.length > 0, 'flushChatListSnapshot must be awaited');
  sheet.aboutToDisappear();
});

test('re-selecting a folder whose first 48 chats are cached in TargetSendFilter still auto-pages to index 48+', async () => {
  const folderChats = Array.from({ length: 80 }, (_, i) => row(-3000 - i, `Cached ${i}`));
  // Put first 48 chats in main too so TargetSendFilter already caches them before switching to folder 8.
  const writable = new Set([-3001, -3060, -3075]);
  const env = environment(folderChats.slice(0, 48), [], { selfId: 99, send: writableChannelClient(writable) });
  env.lists.set('folder:8', folderChats);
  env.exhausted.add('main');
  env.exhausted.add('archive');
  env.exhausted.add('folder:8');
  const sheet = new env.api.ForwardSheet();
  sheet.sourceChatId = 1;
  sheet.messageIds = [10];
  sheet.aboutToAppear();
  await waitUntil(() => !sheet.checkingTargets);
  sheet.selectFolder(8);
  await waitUntil(() => sheet.filteredChats().length >= 4 && !sheet.checkingVisible);
  const shownIds = sheet.filteredChats().map(r => r.chatId);
  assert.ok(shownIds.includes(-3060) && shownIds.includes(-3075), 'cached folder still auto-pages beyond 48');
  sheet.aboutToDisappear();
});

test('slow loadMore from folder A resolving after switching to folder B does not reset folder B loadingMore', async () => {
  const env = environment([], [], { selfId: 99, send: writableChannelClient(new Set([-4000, -5000])) });
  env.lists.set('folder:1', [row(-4000, 'A')]);
  env.lists.set('folder:2', [row(-5000, 'B')]);
  const resolvers = [];
  env.setOnLoadMore(key => new Promise(resolve => resolvers.push({ key, resolve })));
  const sheet = new env.api.ForwardSheet();
  sheet.selectFolder(1);
  sheet.loadMoreTargets();
  assert.equal(sheet.loadingMore, true);
  // Switch to folder 2 and start its own loadMore before folder 1 resolves.
  sheet.selectFolder(2);
  assert.equal(sheet.loadingMore, false);
  sheet.loadMoreTargets();
  assert.equal(sheet.loadingMore, true);
  // Resolve stale folder 1 request; folder 2 must stay loadingMore === true.
  resolvers.find(r => r.key === 'folder:1').resolve();
  await new Promise(done => setTimeout(done, 10));
  assert.equal(sheet.loadingMore, true, 'stale folder A completion must not clear folder B loadingMore');
  resolvers.find(r => r.key === 'folder:2').resolve();
  await new Promise(done => setTimeout(done, 10));
  assert.equal(sheet.loadingMore, false);
  sheet.aboutToDisappear();
});
