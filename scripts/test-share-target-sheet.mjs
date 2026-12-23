// Verify ShareTargetSheet archive loading/search, search pending state, TargetGrid reactive
// selection/busy sync, Index cancel cleanup, and SharePanel visual invariants.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { test } from 'node:test';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const source = name => readFileSync(new URL('../entry/src/main/ets/' + name + '.ets', import.meta.url), 'utf8');
const withoutImports = code => code.replace(/^import [\s\S]*?;\n/gm, '').replace(/\bexport /g, '');

const gridModelSrc = withoutImports(source('pages/common/TargetGrid').split('@Reusable')[0])
  .replace(/@Observed\b/g, '');
const sheetBody = withoutImports(source('pages/share/ShareTargetSheet').split('  @Styles')[0] + '\n}')
  .replace(/@Component\b/g, '').replace(/\bstruct ShareTargetSheet/, 'class ShareTargetSheet')
  .replace(/@StorageProp\([^)]*\)|@State\b|@Prop\b/g, '');
const shareCode = [
  'tdkit/TdTypes', 'util/deletedUser', 'util/chatPermissions', 'util/sendPermissions',
  'store/SendPermissionApi', 'services/TargetSendFilter',
  'store/ListKey', 'util/shareSearch', 'util/shareTargets', 'util/forwardFolders', 'util/targetSelection', 'services/ShareChatSearch'
]
  .map(path => withoutImports(source(path))).concat(gridModelSrc, sheetBody, '({ShareTargetSheet, TargetGridModel, TargetRowState})').join('\n');
const compiledShare = ts.transpileModule(shareCode, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;

const row = (id, title = 'Bird', date = 1) => ({
  id, title, lastMessageDate: date, avatarPath: '', initials: title.slice(0, 1),
  lastMessageText: '', isSavedMessages: false
});
const mainChat = row(1, 'Main Bird', 10);
const archivedChat = row(-10001, 'Archived Bird', 8);
const overlapChat = row(-10002, 'Overlap Bird', 9);
const folderChat = row(-10003, 'Folder Bird', 7);
const coldArchivedId = -10005;

function shareEnv(seedMain = [mainChat, overlapChat], seedArchive = [overlapChat, archivedChat], options = {}) {
  const lists = new Map([
    ['main', seedMain.slice()],
    ['archive', seedArchive.slice()],
    ['folder:5', [folderChat]]
  ]);
  const entries = new Map([...seedMain, ...seedArchive, folderChat].map(c => [c.id, c]));
  const listeners = new Map(), loads = [], flushes = [], gridUpdates = [], exhausted = new Set();
  let recentOutgoing = [archivedChat.id];
  let onEnsureLoaded = null, onLoadMore = null, onFlushSnapshot = null;
  class FakeDataSource {
    items = [];
    update(items, ids) { this.items = items; gridUpdates.push(ids.slice()); }
    totalCount() { return this.items.length; }
  }
  const store = {
    selfUserId: () => options.selfId || 0,
    allEntries: () => [...entries.values()],
    entryOf: id => entries.get(id),
    inAnyChatList: id => [...lists.values()].some(chats => chats.some(chat => chat.id === id)),
    inNonArchiveList: id => [...lists].some(([key, chats]) => key !== 'archive' && chats.some(chat => chat.id === id)),
    isInFolder: (folder, id) => (lists.get('folder:' + folder) || []).some(chat => chat.id === id),
    isListExhausted: key => exhausted.has(key),
    getChats: key => lists.get(key) || [],
    subscribe: (callback, key) => { listeners.set(key, callback); callback(); return () => listeners.delete(key); },
    ensureLoaded: async key => { loads.push(['ensure', key]); if (onEnsureLoaded) await onEnsureLoaded(key); return true; },
    loadMore: async key => { loads.push(['more', key]); if (onLoadMore) await onLoadMore(key); return true; },
    flushChatListSnapshot: async () => { flushes.push('flush'); if (onFlushSnapshot) await onFlushSnapshot(); return true; }
  };
  const defaultSend = async request => {
    if (request['@type'] === 'searchChats') {
      return { chat_ids: [coldArchivedId, archivedChat.id, folderChat.id] };
    }
    let positions = [];
    if ([archivedChat.id, coldArchivedId].includes(request.chat_id)) {
      positions = [{ order: '12', list: { '@type': 'chatListArchive' } }];
    }
    if (request.chat_id === folderChat.id) {
      positions = [{ order: '10', list: { '@type': 'chatListFolder', chat_folder_id: 5 } }];
    }
    return { id: request.chat_id, title: 'Archived Bird', positions };
  };
  const client = {
    send: async (request, _timeoutMs) => (options.send ? options.send(request, defaultSend) : defaultSend(request))
  };
  const api = vm.runInNewContext(compiledShare, {
    getChatStore: () => store,
    getFolderStore: () => ({ subscribe: () => () => {} }),
    getTdClient: () => client,
    getUserStore: () => ({}),
    getActiveTdUserId: () => options.selfId || 0,
    recentOutgoingChats: () => recentOutgoing,
    peekPendingShare: () => options.pendingShare || { caption: 'hello', media: [] },
    onPendingShareChanged: () => () => {},
    clearPendingShareIf: () => {},
    MessageStore: class {},
    SendProgress: class {},
    sendShareDirectly: async () => {},
    KeyedListDataSource: FakeDataSource,
    computeInitials: s => (s || '?').slice(0, 1),
    str: s => s,
    logE: () => {},
    showToast: () => {},
    isAnimationPath: () => false,
    setTimeout, clearTimeout, console
  });
  return { api, lists, exhausted, listeners, loads, flushes, gridUpdates,
    setRecent: list => { recentOutgoing = list; },
    setOnEnsureLoaded: fn => { onEnsureLoaded = fn; },
    setOnLoadMore: fn => { onLoadMore = fn; },
    setOnFlushSnapshot: fn => { onFlushSnapshot = fn; } };
}

test('ShareTargetSheet uses static windowed snapshots, deduplicates archives and searches without flashing empty', async () => {
  const { api, lists, listeners, loads, gridUpdates, setRecent } = shareEnv();
  const sheet = new api.ShareTargetSheet();
  const checked = new Set([mainChat.id, overlapChat.id]);
  sheet.targetFilter = {
    include() {},
    checkingIds: ids => ids.some(id => id !== 0 && !checked.has(id)),
    dispose() {}
  };
  sheet.captureSnapshot();
  assert.equal(listeners.size, 0, 'static snapshot attaches no live ChatStore subscriptions');
  assert.deepEqual(Array.from(sheet.chats, c => c.id), [mainChat.id, overlapChat.id, archivedChat.id]);
  await sheet.loadListPages(false);
  await sheet.loadListPages(true);
  assert.deepEqual(loads, [['ensure', 'main'], ['ensure', 'archive'], ['more', 'main'], ['more', 'archive']]);

  // Recently messaged archived chat enters recent strip; unmessaged archived chats do not.
  assert.ok(sheet.rawRecent().some(t => t.chatId === archivedChat.id));
  sheet.allowedTargetSet = new Set([mainChat.id, archivedChat.id]);
  sheet.rebuildDisplayRows();
  const updatesBeforeTap = gridUpdates.length;
  sheet.selectedIds = [archivedChat.id];
  sheet.syncGridSelection();
  assert.equal(sheet.gridModel.stateOf(archivedChat.id).selected, true);
  assert.equal(sheet.recentModel.stateOf(archivedChat.id).selected, true);
  assert.equal(gridUpdates.length, updatesBeforeTap, 'syncGridSelection updates both models in place');
  setRecent([]);
  assert.ok(!sheet.rawRecent().some(t => t.chatId === archivedChat.id));

  // Search immediately surfaces local archived match and tracks searching + checkingVisible.
  sheet.onQueryChanged('Archived');
  assert.equal(sheet.searching, true);
  assert.ok(sheet.results.some(r => r.chatId === archivedChat.id));
  assert.equal(sheet.checkingVisible, true, 'unchecked archive hit keeps loading instead of flashing empty');
  await new Promise(done => setTimeout(done, 250));
  assert.equal(sheet.searching, false);
  assert.ok(sheet.results.some(r => r.chatId === coldArchivedId), 'debounced TDLib search finds cold archive chat');
  checked.add(archivedChat.id);
  checked.add(coldArchivedId);
  sheet.syncCheckingVisible();
  assert.equal(sheet.checkingVisible, true, 'stays checking while any visible search hit is unresolved');
  checked.add(folderChat.id);
  sheet.syncCheckingVisible();
  assert.equal(sheet.checkingVisible, false);

  // Switching to cached folder seeds immediately without blanking chats or attaching subscriptions.
  lists.set('folder:5', [folderChat]);
  sheet.selectFolder(5);
  assert.equal(listeners.size, 0);
  assert.deepEqual(Array.from(sheet.chats, c => c.id), [folderChat.id]);
  sheet.onQueryChanged('');
  assert.equal(sheet.searching, false);
  sheet.aboutToDisappear();
  assert.equal(listeners.size, 0);
});

test('ShareTargetSheet windows large ChatStore lists to 48 chats and expands locally on loadMoreTargets', () => {
  const manyMain = Array.from({ length: 65 }, (_, i) => row(i + 1, `Chat ${i + 1}`, 100 - i));
  const { api, loads } = shareEnv(manyMain, []);
  const sheet = new api.ShareTargetSheet();
  sheet.captureSnapshot();
  assert.equal(sheet.chats.length, 48);
  sheet.loadMoreTargets();
  assert.equal(loads.length, 0, 'expands local snapshot before calling store.loadMore');
  assert.equal(sheet.chats.length, 65);
});

test('TargetGridModel updates only changed TargetRowState instances in O(delta) and TargetRowCell is @Reusable', () => {
  const rawGridSrc = source('pages/common/TargetGrid');
  assert.match(rawGridSrc, /@Reusable\s+@Component\s+struct TargetRowCell/);
  assert.match(rawGridSrc, /\.reuseId\('target_cell'\)/);
  assert.doesNotMatch(rawGridSrc, /JSON\.stringify|targetDisplayKey/);
  const avatarCellSrc = source('pages/common/TargetAvatarCell');
  assert.doesNotMatch(avatarCellSrc, /\.animation\(/, 'reusable avatar cells avoid standing implicit animations');

  const updates = [];
  class FakeDataSource {
    items = [];
    update(items, ids) { this.items = items; updates.push(ids.slice()); }
    totalCount() { return this.items.length; }
  }
  const compiled = ts.transpileModule(
    withoutImports(source('util/shareSearch')) + '\n' + gridModelSrc + '\n({TargetRowState, TargetGridModel})',
    { compilerOptions: { target: ts.ScriptTarget.ES2020 } }
  ).outputText;
  const { TargetGridModel } = vm.runInNewContext(compiled, { KeyedListDataSource: FakeDataSource });
  const model = new TargetGridModel();
  model.setRows([
    { chatId: 1, title: 'A', subtitle: '', avatarPath: '', initials: 'A', isSavedMessages: false },
    { chatId: 2, title: 'B', subtitle: '', avatarPath: '', initials: 'B', isSavedMessages: false },
    { chatId: 3, title: 'C', subtitle: '', avatarPath: '', initials: 'C', isSavedMessages: false }
  ]);
  const stateA = model.stateOf(1);
  const stateB = model.stateOf(2);
  const stateC = model.stateOf(3);
  let touchedC = 0;
  const origUpdateC = stateC.updateStatus.bind(stateC);
  stateC.updateStatus = (...args) => { touchedC++; origUpdateC(...args); };

  assert.equal(stateA.selected, false);
  assert.equal(stateB.busy, false);

  model.setSelection([1], 2);
  assert.equal(stateA.selected, true, 'existing TargetRowState instance updates selected in place');
  assert.equal(stateB.selected, false);
  assert.equal(stateB.busy, true, 'existing TargetRowState instance updates busy in place');
  assert.equal(touchedC, 0, 'untouched rows are never visited on selection toggle (O(delta))');
  assert.equal(updates.length, 1, 'selection toggle does not rebuild LazyForEach dataset');

  model.setSelection([], 0);
  assert.equal(stateA.selected, false);
  assert.equal(stateB.busy, false);
  assert.equal(touchedC, 0);
});

test('Index share dismissal clears only the dismissed payload and preserves newer incoming shares', () => {
  const indexSrc = source('pages/Index');
  assert.match(indexSrc, /private dismissShareSheet\(\): void[\s\S]*?clearPendingShareIf\(payload(?:,\s*batchId)?\)/);
  assert.match(indexSrc, /private openShareTarget\([\s\S]*?this\.shareSheetPayload = null;/);
  assert.match(indexSrc, /if \(this\.showShareSheet(?:\s*&&\s*!this\.shareSheetSuspended)?\) \{\s*this\.dismissShareSheet\(\);/);
  assert.match(indexSrc, /onCancel:\s*\(\): void => \{ this\.dismissShareSheet\(\); \}/);
});

test('SharePanel centers Saved Messages icon, handles preparing/failed states, shows busy tap state and uses adaptive colors', () => {
  const panel = source('pages/share/SharePanel');
  assert.match(panel, /SymbolGlyph\(\$r\('sys\.symbol\.bookmark_fill'\)\)[\s\S]*?\.justifyContent\(FlexAlign\.Center\)/);
  assert.match(panel, /if \(!this\.ready\)[\s\S]*?LoadingProgress\(\)[\s\S]*?else if \(this\.failed\)[\s\S]*?else if \(this\.availableTargets\(\)\.length === 0\)/);
  assert.match(panel, /this\.sending && this\.pendingChatId === target\.chatId/);
  assert.doesNotMatch(panel, /#E3E3E8|#5A5A5F|#8A8A8E|#3478F6/);
});

test('ShareTargetSheet auto-pages sparse folder and flushes deferred worker snapshot', async () => {
  const page1 = Array.from({ length: 60 }, (_, i) => row(-6000 - i, `Share1 ${i}`, 200 - i));
  const page2 = Array.from({ length: 20 }, (_, i) => row(-6100 - i, `Share2 ${i}`, 100 - i));
  const writable = new Set([-6002, -6055, -6110]);
  const env = shareEnv([], [], {
    selfId: 99,
    send: async (request) => {
      const type = request['@type'];
      if (type === 'createPrivateChat') { return { '@type': 'chat', id: request.user_id }; }
      if (type === 'getChat') {
        const chatId = request.chat_id;
        if (chatId > 0) { return { '@type': 'chat', id: chatId, type: { '@type': 'chatTypePrivate', user_id: chatId } }; }
        return { '@type': 'chat', id: chatId, type: { '@type': 'chatTypeSupergroup', supergroup_id: -chatId, is_channel: true } };
      }
      if (type === 'getUser') { return { '@type': 'user', id: request.user_id, type: { '@type': 'userTypeRegular' } }; }
      if (type === 'getSupergroup') {
        const chatId = -request.supergroup_id;
        return {
          '@type': 'supergroup', id: request.supergroup_id, is_channel: true,
          status: writable.has(chatId) ? { '@type': 'chatMemberStatusCreator', is_member: true } : { '@type': 'chatMemberStatusMember' }
        };
      }
      return { '@type': 'ok' };
    }
  });
  env.lists.set('folder:9', []);
  let pendingBatch = [], phase = 0;
  env.setOnEnsureLoaded(key => {
    if (key === 'folder:9' && phase === 0) { pendingBatch = page1.slice(); phase = 1; }
  });
  env.setOnLoadMore(key => {
    if (key === 'folder:9' && phase === 1) {
      pendingBatch = pendingBatch.concat(page2);
      phase = 2;
      env.exhausted.add('folder:9');
    }
  });
  env.setOnFlushSnapshot(() => {
    if (pendingBatch.length > 0) {
      env.lists.set('folder:9', env.lists.get('folder:9').concat(pendingBatch));
      pendingBatch = [];
    }
  });
  const sheet = new env.api.ShareTargetSheet();
  sheet.aboutToAppear();
  sheet.selectFolder(9);
  const deadline = Date.now() + 1500;
  while (Date.now() < deadline && (sheet.gridModel.count() < 4 || sheet.checkingVisible || sheet.loadingMore)) {
    await new Promise(done => setTimeout(done, 15));
  }
  for (const id of writable) {
    assert.ok(sheet.gridModel.stateOf(id), `writable folder channel ${id} should be in ShareTargetSheet grid`);
  }
  assert.ok(env.flushes.length > 0);
  sheet.aboutToDisappear();
});
