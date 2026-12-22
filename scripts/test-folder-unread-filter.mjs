import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const root = 'entry/src/main/ets/';
const read = (path) => readFileSync(root + path + '.ets', 'utf8');
const settings = read('store/FolderUnreadSettings').replace(/^import .*;$/gm, '').replace(/^export /gm, '');
const page = read('pages/chatlist/ChatListPage');
const list = read('pages/chatlist/ChatListView');

function methods(source, names) {
  return names.map(name => {
    const at = source.search(new RegExp('^  (?:private )?(?:async )?' + name + '\\(', 'm'));
    assert.notEqual(at, -1, name);
    return source.slice(at, source.indexOf('\n  }', at) + 4);
  }).join('\n');
}

function evaluate(ctx, code) {
  vm.runInContext(ts.transpileModule(code, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText, ctx);
}

test('stable folder ids, per-user preference restoration, target selection and unknown identities', () => {
  let currentUser = 70;
  let slot = 'first', client = {};
  const saved = new Map();
  const store = {
    getSync: (key, fallback) => saved.has(key) ? structuredClone(saved.get(key)) : fallback,
    putSync: (key, value) => saved.set(key, structuredClone(value)),
    flushSync() {}
  };
  const ctx = vm.createContext({
    getActiveTdUserId: () => currentUser,
    getActiveTdAccountSlot: () => slot, getTdClient: () => client,
    preferences: { getPreferencesSync: () => store },
    logE: assert.fail
  });
  evaluate(ctx, settings + '\nglobalThis.Page = class {' +
    methods(page, ['ownsUnreadFolderSettings', 'restoreUnreadFolders', 'folderUnreadActive', 'toggleFolderUnread', 'applyFolders']) + '}');
  const folders = ['folder:12', 'main', 'folder:3'];
  function mount() {
    const p = new ctx.Page();
    Object.assign(p, { folderPageOwner: client, folderPageSlot: slot, unreadFolderUserId: -1 });
    p.getUIContext = () => ({ getHostContext: () => ({}) });
    p.tabs = () => folders.map(key => ({ key }));
    p.selectFolder = index => { p.selected = index; };
    p.restoreUnreadFolders();
    return p;
  }
  let p = mount();
  p.toggleFolderUnread('folder:3');
  assert.equal(p.selected, 2);
  folders.reverse();
  p.toggleFolderUnread('folder:12');
  assert.equal(p.selected, 2);
  p = mount();
  assert.equal(p.folderUnreadActive('folder:3'), true);
  assert.equal(p.folderUnreadActive('main'), false);
  currentUser = 83; slot = 'second';
  p.toggleFolderUnread('folder:3');
  p.restoreUnreadFolders();
  assert.equal(p.unreadFolderUserId, 70, 'old page must ignore the new registry while its runtime is still mounted');
  for (const method of ['reconcileSelectedFolder', 'reloadFolderLists', 'scheduleTabPreload', 'refreshUnread', 'publishActiveFolderUnread', 'checkNewChatsForTab']) p[method] = () => {};
  ctx.getFolderStore = () => ({ getMainChatListPosition: () => 0 });
  ctx.getFolderNewChatsStore = () => ({ pruneToFolders() {} });
  ctx.TAB_PRELOAD_IDLE_MS = 1;
  p.folders = ['folder:3', 'folder:12']; p.selectedIndex = 0;
  p.folderSignature = items => items.join();
  p.tabs = () => p.folders.map(key => ({ key }));
  saved.set('83', JSON.stringify(['folder:3']));
  p.applyFolders(['folder:12']);
  assert.deepEqual(JSON.parse(saved.get('83')), ['folder:3'], 'a delayed deletion cannot prune the new account');
  assert.deepEqual(JSON.parse(saved.get('70')), ['folder:3', 'folder:12']);
  client = {}; p = mount();
  assert.equal(p.folderUnreadActive('folder:12'), false);
  p.toggleFolderUnread('folder:3');
  p.toggleFolderUnread('main');
  currentUser = 0; client = {}; p = mount();
  p.toggleFolderUnread('folder:3');
  assert.equal(saved.has('0'), false);
  currentUser = 70; slot = 'first'; client = {}; p = mount();
  p.toggleFolderUnread('folder:12');
  p.toggleFolderUnread('folder:gone');
  assert.deepEqual(JSON.parse(saved.get('70')), ['folder:3']);
  assert.deepEqual(JSON.parse(saved.get('83')), ['main']);
});

const nextTurn = () => new Promise(resolve => setImmediate(resolve));
const row = (id, unreadCount = 0, isMarkedUnread = false, muted = false) => ({ id, unreadCount, isMarkedUnread, muted });

function mountList(input, pages, active = true, unreadOnly = true, workerStore) {
  let rows = input.slice(), listener, calls = 0, exhausted = false;
  const store = workerStore ?? {
    subscribeList(callback) {
      listener = callback;
      callback(rows);
      return { refresh: () => callback(rows) };
    },
    ensureLoaded: async () => true,
    flushChatListSnapshot: async () => true,
    hasChats: () => rows.length > 0,
    isListExhausted: () => exhausted,
    async loadMore() {
      calls++;
      const page = await pages.shift();
      if (page === false) { return false; }
      if (page === undefined) { exhausted = true; } else { rows = rows.concat(page); }
      return true;
    }
  };
  const ctx = vm.createContext({ getChatStore: () => store, chatListInForeground: () => true });
  const constants = list.match(/^const UNREAD_PAGE_ROWS: number = \d+;/m)[0];
  evaluate(ctx, constants + '\nglobalThis.View = class {' + methods(list, [
    'aboutToAppear', 'rowUnread', 'loadInitial', 'loadMore', 'requestMoreChats',
    'fillUnreadList', 'flushBufferedChats', 'onUpdatesActiveChanged'
  ]) + '}');
  const view = new ctx.View();
  Object.assign(view, {
    listKey: 'folder:7', chats: [], loading: true, paging: false, loadFailed: false, pagingFailed: false,
    updatesActive: active, unreadOnly, unreadRowsWanted: 12, unreadListExhausted: false,
    unreadSnapshotNeeded: true,
    gateOpen: () => true, onOpenChatChanged() {},
    publishingActive: () => view.updatesActive, updateGate: { accept: list => list, flush: () => null },
    applyChats: list => { view.chats = list; }
  });
  view.aboutToAppear();
  return { view, calls: () => calls, replace: list => { rows = list; listener(rows); } };
}

test('scans read-only pages for unread chats and handles a page error, retry, and mark-as-read', async () => {
  const data = mountList([row(1)], [[row(2)], false, [row(3, 0, true), row(4, 1, false, true), row(5, 2)]]);
  await nextTurn();
  assert.equal(data.calls(), 2);
  assert.equal(data.view.pagingFailed, true);
  assert.equal(data.view.unreadListExhausted, false);
  data.view.loadMore();
  await nextTurn();
  assert.deepEqual(data.view.chats.map(chat => chat.id), [3, 4, 5]);
  assert.equal(data.view.unreadListExhausted, true);
  data.replace([row(1), row(2), row(3), row(4, 1, false, true), row(5)]);
  assert.deepEqual(data.view.chats.map(chat => chat.id), [4]);
  data.replace([row(1), row(2), row(3), row(4), row(5)]);
  assert.equal(data.view.chats.length, 0);
  assert.equal(data.view.unreadListExhausted, true);
});

test('hidden tabs do not scan, active lists stop at the requested row count and resume on reach-end', async () => {
  const first = Array.from({ length: 12 }, (_, i) => row(10 + i, 1));
  const data = mountList([row(1)], [first, [row(32)], [row(33, 1)]], false);
  await nextTurn();
  assert.equal(data.calls(), 0);
  data.view.updatesActive = true;
  data.view.onUpdatesActiveChanged();
  await nextTurn();
  assert.equal(data.calls(), 1);
  assert.equal(data.view.chats.length, 12);
  data.view.loadMore();
  await nextTurn();
  assert.equal(data.calls(), 4);
  assert.equal(data.view.chats.at(-1).id, 33);
  const plain = mountList([row(1), row(2, 1)], [], true, false);
  await nextTurn();
  assert.deepEqual(plain.view.chats.map(chat => chat.id), [1, 2]);
  assert.equal(plain.calls(), 0);
});

test('an all-read first page stays pending until exhaustion and a released tab stops requesting pages', async () => {
  let deliver;
  const pending = new Promise(resolve => { deliver = resolve; });
  const data = mountList([row(1)], [pending, [row(3)]]);
  await nextTurn();
  assert.equal(data.view.paging, true);
  assert.equal(data.view.unreadListExhausted, false);
  assert.equal(data.view.chats.length, 0);
  deliver([row(2)]);
  await nextTurn();
  assert.equal(data.view.paging, false);
  assert.equal(data.view.unreadListExhausted, true);
  assert.equal(data.view.chats.length, 0);

  let resume;
  const old = mountList([row(1)], [new Promise(resolve => { resume = resolve; }), [row(2, 1)]]);
  await nextTurn();
  old.view.active = false;
  resume([row(2)]);
  await nextTurn();
  assert.equal(old.calls(), 1);
  assert.equal(old.view.chats.length, 0);
});

function productionModule(path) {
  return read(path).replace(/^import .*;$/gm, '').replace(/^export /gm, '');
}

// Execute both ends of the production worker port through a FIFO. Virtual time
// stays at zero, so a list can reach the UI only through an explicit flush.
function workerReplay(pages, cached = false) {
  const events = [], requests = [], entries = new Map(), lists = new Map();
  let receive, timer = 0;
  const timers = { setTimeout: () => ++timer, clearTimeout() {} };
  const workerPort = { postMessage(event) {
    events.push(event.kind);
    queueMicrotask(() => uiPort.onmessage({ data: event }));
  } };
  const uiPort = { postMessage(command) {
    queueMicrotask(() => workerPort.onmessage({ data: command }));
  } };
  function deliver(row) {
    receive(JSON.stringify({ '@type': 'updateNewChat', chat: {
      id: row.id, unread_count: row.unreadCount, is_marked_as_unread: row.isMarkedUnread,
      positions: [{ list: { '@type': 'chatListFolder', chat_folder_id: 7 }, order: String(row.id) }]
    } }));
  }
  const native = {
    tdInit: callback => { receive = callback; },
    tdSend: payload => {
      const request = JSON.parse(payload);
      assert.equal(request['@type'], 'loadChats', 'a snapshot must not send a native request');
      requests.push(request);
      const page = pages.shift();
      if (page) { page.forEach(deliver); }
      const reply = page ? { '@type': 'ok' } : { '@type': 'error', code: 404, message: 'No more chats' };
      receive(JSON.stringify({ ...reply, '@extra': request['@extra'] }));
    }
  };
  const workerCtx = vm.createContext({
    ...timers, worker: { workerPort }, testNapi: native,
    compareOrderDesc: (a, b) => Number(b) - Number(a),
    buildChatEntry: ({ chat }) => row(chat.id, chat.unread_count, chat.is_marked_as_unread)
  });
  for (const module of ['tdkit/tdIngestBatch', 'tdkit/tdUpdateFilter', 'store/ListKey', 'store/chatListOrder', 'workers/TdWorker']) {
    evaluate(workerCtx, productionModule(module));
  }
  const ui = vm.createContext({
    ...timers, worker: { ThreadWorker: class { constructor() { return uiPort; } } },
    PREVIEW_LABEL_KEYS: [], serviceLabelKeys: () => [], logE: assert.fail, PAGE_LIMIT: 30
  });
  for (const module of ['tdkit/TdTypes', 'tdkit/TdClient', 'tdkit/TdWorkerBridge', 'store/ListKey']) {
    evaluate(ui, productionModule(module));
  }
  evaluate(ui, 'globalThis.bridge = new TdWorkerBridge(); globalThis.client = new TdClient(bridge);');
  const storeSource = read('store/ChatStore');
  evaluate(ui, 'globalThis.Store = class {' + methods(storeSource, [
    'ensureLoaded', 'loadMore', 'load', 'flushChatListSnapshot', 'isListExhausted', 'getChats', 'listIds'
  ]) + '}');
  const store = new ui.Store();
  Object.assign(store, {
    client: ui.client, mirror: entries, workerLists: lists, activeLoads: new Map(),
    initializedLists: new Set(cached ? ['folder:7'] : []), exhaustedLists: new Set(cached ? ['folder:7'] : []),
    subscribeList(callback, key) {
      const refresh = () => callback(this.getChats(key));
      refresh();
      return { refresh };
    }
  });
  ui.bridge.onParsed(payload => ui.client.deliverParsed(payload));
  ui.bridge.onOrder(snapshots => snapshots.forEach(snapshot => lists.set(snapshot.key, snapshot.ids)));
  ui.bridge.onChatEntries(batch => batch.forEach(entry => entries.set(entry.id, entry)));
  ui.client.start();
  return { store, client: ui.client, deliver, raw: payload => receive(JSON.stringify(payload)), events, requests };
}

test('worker snapshots precede empty decisions for first 404 and already exhausted caches', async () => {
  for (const cached of [false, true]) {
    const replay = workerReplay([], cached);
    await nextTurn();
    replay.deliver(row(7));
    replay.deliver(row(8, 1));
    assert.equal(replay.store.getChats('folder:7').length, 0, 'both worker timers are still pending');
    const { view } = mountList([], [], true, true, replay.store);
    await nextTurn();
    assert.deepEqual(Array.from(view.chats, chat => chat.id), [8]);
    assert.equal(view.unreadListExhausted, true);
    assert.equal(replay.requests.length, cached ? 0 : 1);
    assert.deepEqual(replay.events.slice(-3), ['chatEntry', 'order', 'recv']);
  }
});

test('a fast page with enough unread rows stops the scan; ordinary preloading retains worker batching', async () => {
  const unreadPage = Array.from({ length: 12 }, (_, i) => row(10 + i, 1));
  const replay = workerReplay([[row(7)], unreadPage]);
  await nextTurn();
  const { view } = mountList([], [], true, true, replay.store);
  await nextTurn();
  assert.equal(view.chats.length, 12);
  assert.equal(view.unreadListExhausted, false);
  assert.equal(replay.requests.length, 2, 'no third page requested while the mirror was catching up');

  const preheat = workerReplay([unreadPage]);
  await nextTurn();
  await preheat.store.ensureLoaded('folder:7');
  assert.equal(preheat.events.includes('order'), false);
  assert.equal(preheat.events.includes('chatEntry'), false);
  assert.equal(preheat.requests.length, 1);
});

test('worker flushes dirty chat entries and order before delivering updateNewMessage', async () => {
  const replay = workerReplay([]);
  await nextTurn();
  let entryAtMessage = null;
  let inListAtMessage = false;
  replay.client.onUpdate('updateNewMessage', () => {
    entryAtMessage = replay.store.getChats('folder:7').find(chat => chat.id === 99) ?? null;
    inListAtMessage = replay.store.listIds('folder:7').includes(99);
  });
  replay.deliver(row(99, 1));
  assert.equal(replay.store.getChats('folder:7').length, 0, '200ms snapshot timer has not fired');
  replay.raw({ '@type': 'updateNewMessage', message: { id: 1, chat_id: 99 } });
  // Flush the queued updateNewMessage batch via an unrelated response barrier.
  replay.raw({ '@type': 'ok', '@extra': 'barrier' });
  await nextTurn();
  assert.ok(entryAtMessage !== null && entryAtMessage.id === 99, 'chat entry must arrive before updateNewMessage');
  assert.equal(inListAtMessage, true, 'list membership must arrive before updateNewMessage');
  assert.deepEqual(replay.events.slice(0, 4), ['batch', 'chatEntry', 'order', 'batch']);
});
