// Exercise the actual ArkTS gesture, confirmation and write callbacks without a device.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const read = path => readFileSync('entry/src/main/ets/' + path + '.ets', 'utf8');
const source = read('pages/chatlist/FolderTabButton');
const chats = read('pages/chatlist/ChatListPage');
const settings = read('pages/main/ChatFoldersPage');
const del = read('pages/common/FolderDeletePrompt');
const store = read('store/FolderApi');
const turn = () => new Promise(resolve => setImmediate(resolve));

function compile(code, env) {
  const out = ts.transpileModule(code, {compilerOptions: {target: ts.ScriptTarget.ES2020}}).outputText;
  return vm.runInNewContext(out, env);
}

function controller(src, name, env) {
  const start = src.indexOf('export struct ' + name);
  const end = src.indexOf('  @Builder\n', start);
  const body = src.slice(start, end).replace('export struct ', 'class ')
    .replace(/@\w+(?:\([^)]*\))? /g, '');
  return compile(body + '}\nnew ' + name + '()', { WIDTH_BP_SM: 1, ...env });
}

const TouchType = {Down: 0, Up: 1, Move: 2, Cancel: 3};
function button() {
  const fixture = {owner: {}, slot: 'A', selected: 0, dispatched: [], haptics: 0};
  const ctx = {TouchType, getActiveTdAccountSlot: () => fixture.slot, getTdClient: () => fixture.owner,
    navigationHaptics: {play: () => { fixture.haptics++; }}};
  const b = controller(source, 'FolderTabButton', ctx);
  b.onSelect = () => { fixture.selected++; };
  b.onAction = (name, owner) => fixture.dispatched.push([name, owner]);
  const touch = (type, x = 20, y = 30) => b.touch({type: TouchType[type],
    touches: type === 'Up' || type === 'Cancel' ? [] : [{windowX: x, windowY: y}]});
  return Object.assign(fixture, {b, touch});
}

test('tap selects, a sustained hold consumes release and dispatches only after dismissal', () => {
  const f = button();
  f.touch('Down'); f.touch('Up'); f.b.tap(); f.b.hold();
  assert.equal(f.selected, 1);
  assert.equal(f.b.shown, false);
  f.touch('Down'); f.touch('Move', 23, 33); f.b.hold(); f.b.hold();
  assert.equal(f.b.shown, true);
  assert.equal(f.haptics, 1);
  f.touch('Up'); f.b.tap(); f.b.choose('edit'); f.b.choose('delete');
  assert.equal(f.dispatched.length, 0);
  f.b.dismissed(); f.b.dismissed(); f.b.tap();
  assert.deepEqual(f.dispatched, [['edit', f.owner]]);
  assert.equal(f.selected, 1);
  f.touch('Down'); f.touch('Up'); f.b.tap();
  assert.equal(f.selected, 2);
});

test('scroll on either axis, cancelled touch, background and stale account neutralize a press', () => {
  for (const mode of ['horizontal', 'vertical', 'cancel', 'hidden', 'switched', 'slot']) {
    const f = button();
    f.touch('Down');
    if (mode === 'horizontal') f.touch('Move', 29, 30);
    if (mode === 'vertical') f.touch('Move', 20, 39);
    if (mode === 'cancel') f.touch('Cancel');
    if (mode === 'hidden') { f.b.foreground = false; f.b.visibilityChanged(); }
    if (mode === 'switched') f.owner = {};
    if (mode === 'slot') f.slot = 'B';
    f.b.hold(); f.touch('Up'); f.b.tap();
    assert.equal(f.b.shown, false, mode);
    assert.equal(f.selected, 0, mode);
    assert.equal(f.haptics, 0, mode);
  }
  for (const mode of ['outside', 'hide', 'destroy', 'switch', 'slot']) {
    const f = button();
    f.touch('Down'); f.b.hold();
    if (mode !== 'outside') f.b.choose('delete');
    if (mode === 'hide') { f.b.foreground = false; f.b.visibilityChanged(); }
    if (mode === 'destroy') f.b.aboutToDisappear();
    if (mode === 'switch') f.owner = {};
    if (mode === 'slot') f.slot = 'B';
    f.b.dismissed();
    assert.deepEqual(f.dispatched, [], mode);
  }
});

test('both surfaces share the 420ms menu, with privileged actions limited to custom folders', () => {
  assert.equal([...chats.matchAll(/FolderTabButton\(\{/g)].length, 2);
  assert.match(source, /LongPressGesture\(\{ fingers: 1, duration: 420, repeat: false/);
  assert.match(source, /if \(this\.canReorder\) \{[^}]*folder_menu_reorder/s);
  const menuItems = (id, canReorder) => {
    const start = source.indexOf('    Menu() {') + '    Menu() {'.length;
    const end = source.indexOf('\n    }\n  }', start);
    const body = source.slice(start, end).replace(/MenuItem\(\{[\s\S]*?\.onClick\(\(\): void => this\.choose\('(\w+)'\)\);/g, "out.push('$1');");
    return Array.from(compile('function list() { const out = []; ' + body + '; return out; } list.call(host)',
      {host: {folderId: id, canReorder}}));
  };
  assert.deepEqual(menuItems(3, true), ['reorder','edit','mute','markRead','unread','delete']);
  assert.deepEqual(menuItems(0, true), ['reorder','markRead','unread']);
  assert.deepEqual(menuItems(0, false), ['markRead','unread']);
  assert.match(chats, /action === 'markRead'[\s\S]*?openFolderMarkRead\(0/);
  assert.match(chats, /action === 'markRead'[\s\S]*?openFolderMarkRead\(id/);
  assert.match(chats, /replacePath\(\{ name: 'ChatFoldersPage', param: params \}, false\)/);
  assert.match(chats, /navigateToSetting\('ChatFoldersPage', params, 'content'\)/);
  assert.match(settings, /onRouteParams:[^\n]*this\.acceptFocus/);
});

function deletion(choices) {
  const f = {owner: {}, ids: [7], writes: [], dialogs: [], done: 0};
  let resolveAnswer;
  const ctx = {
    getTdClient: () => f.owner, getActiveTdAccountSlot: () => 'first',
    getFolderStore: () => ({getFolders: () => f.ids.map(id => ({id}))}),
    getFolderChatsToLeave: async () => choices,
    getFolderChatSummaries: async ids => ids.map(id => ({id})),
    deleteFolder: async (id, ids) => { f.writes.push([id, Array.from(ids)]); f.ids = []; },
    showToast() {}, logW() {}, logE() {}, $r: key => key, str: key => key,
    COLOR_TEXT_SECONDARY: '', DANGER: ''
  };
  const view = controller(del, 'FolderDeletePrompt', ctx);
  view.folderId = 7; view.folderSlot = 'first'; view.title = 'Folder'; view.onDone = () => { f.done++; };
  view.getUIContext = () => ({getPromptAction: () => ({showDialog: opts => {
    f.dialogs.push(opts);
    return new Promise(resolve => { resolveAnswer = resolve; });
  }})});
  return Object.assign(f, {view, approve: yes => resolveAnswer({index: yes ? 1 : 0})});
}

test('both entries confirm deletion, shared folders leave only explicitly chosen chats', async () => {
  for (const page of [chats, settings]) assert.match(page, /FolderDeletePrompt\(\{/);
  for (const mode of ['cancel', 'approve', 'removed', 'switch']) {
    const f = deletion([]);
    f.view.aboutToAppear(); await turn();
    assert.equal(f.dialogs.length, 1);
    if (mode === 'removed') f.ids = [];
    if (mode === 'switch') f.owner = {};
    f.approve(mode !== 'cancel'); await turn();
    assert.deepEqual(f.writes, mode === 'approve' ? [[7, []]] : []);
    assert.equal(f.done, 1);
  }
  const f = deletion([23, 24]);
  f.view.aboutToAppear(); await turn();
  assert.equal(f.view.sheetOpen, true);
  assert.deepEqual(Array.from(f.view.leaveSelected), []);
  f.view.setLeaving(23, true); f.view.setLeaving(23, true); f.view.setLeaving(24, true); f.view.setLeaving(23, false);
  f.view.remove(f.view.leaveSelected); f.view.remove(f.view.leaveSelected); await turn();
  assert.deepEqual(f.writes, [[7, [24]]]);
});

test('queued delete and in-flight reorder remain scoped to the initiating account', async () => {
  const start = store.indexOf('function mutateCurrentFolder');
  const end = store.indexOf('export async function folderChatCount', start);
  const funcs = store.slice(start, end).replace(/export /g, '');
  let client, queued, respond, slot = 'A';
  const calls = [], applied = [];
  const state = {removeFolder: id => applied.push(id), applyLocalOrder: ids => applied.push(ids)};
  const ctx = {getActiveTdAccountSlot: () => slot, getTdClient: () => client, getFolderStore: () => state,
    serializeFolderMutation: f => { queued = f; return Promise.resolve(); }};
  const api = compile(funcs + '\n({deleteFolder, reorderFolders})', ctx);
  client = {send: req => { calls.push(req); return new Promise(resolve => { respond = resolve; }); }};
  const first = client;
  api.deleteFolder(9, []);
  client = {send: () => assert.fail('wrote to switched account')};
  await assert.rejects(() => queued(), /account changed/);
  client = first;
  api.deleteFolder(9, []);
  slot = 'B';
  await assert.rejects(() => queued(), /account changed/);
  slot = 'A';
  api.reorderFolders([9], 0);
  const pending = queued();
  slot = 'B'; // registry flips before the client is disposed
  respond({}); await pending;
  assert.equal(calls.length, 1);
  assert.deepEqual(applied, []);
});

test('a late folder snapshot locates the pressed folder after layout and consumes the request once', () => {
  const methods = ['sameAccount', 'acceptFocus', 'revealFocus'].map(name => {
    const i = settings.indexOf('  private ' + name + '(');
    return settings.slice(i, settings.indexOf('\n  }', i) + 4);
  }).join('\n');
  const frames = [], targets = [];
  const owner = {};
  const scope = {MAIN_LIST_ROW: -1, ROW_STEP: 66.5, getTdClient: () => owner, getActiveTdAccountSlot: () => 'A',
    ComposerLayoutFrame: class { constructor(callback) { this.run = callback; } }};
  const p = compile('class Page {' + methods + '} new Page()', scope);
  Object.assign(p, {active: true, loading: true, blurViewH: 400, owner, ownerSlot: 'A',
    rows: () => [-1, 5], hdsScroller: {scrollTo: ({yOffset}) => targets.push(yOffset)},
    getUIContext: () => ({postFrameCallback: frame => frames.push(frame)})});
  p.acceptFocus({focusFolderId: 9, folderSlot: 'A'});
  assert.equal(frames.length, 0);
  assert.match(settings, /if \(store.isReady\(\)\)[\s\S]*?this.loading = false;[\s\S]*?this.revealFocus\(\);[\s\S]*?this.refreshCounts\(folders\);/);
  p.loading = false; p.revealFocus(); frames.shift().run(); // still waiting for this particular folder
  assert.deepEqual(targets, []);
  p.rows = () => [-1, 5, 9]; p.revealFocus(); p.revealFocus();
  assert.equal(frames.length, 1);
  frames.shift().run(); p.revealFocus();
  assert.deepEqual(targets, [133]);
  assert.equal(frames.length, 0);
});
