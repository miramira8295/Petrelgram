// Drive compiled MessageStore history methods with independently completed TDLib requests.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import { testFilteredPinTargets } from './pinned-filter-cases.mjs';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const built = 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/';
const source = ts.createSourceFile('store.ts', fs.readFileSync(built + 'store/MessageStore.ts', 'utf8'),
  ts.ScriptTarget.Latest, true);
const cls = source.statements.find(node => ts.isClassDeclaration(node) && node.name?.text === 'MessageStore');
const methods = [
  'invalidatePendingHistoryJump', 'finishHistoryJumpAt', 'clearMessageWindow', 'trimWindowTo', 'invalidateWindowPages', 'loadAround', 'jumpToLatest', 'loadHistory',
  'resumeOpenChat', 'onHistory', 'clearOlderPrefetch', 'syncTailFromChatLast', 'indexOf', 'upsertBatch',
  'historyRequest', 'deferOutgoingForLatest', 'flushDeferredOutgoing', 'publishOutgoing',
  'send', 'reconcileAfterUnknownSend', 'loadNewer', 'loadOlder', 'olderRequestLimit', 'olderPageHasEntry', 'applyOlderPage'
].map(name => cls.members.find(node => ts.isMethodDeclaration(node) && node.name.getText(source) === name).getText(source));
function compiledMethod(file, className, methodName) {
  const path = built + file + '.ts';
  const ast = ts.createSourceFile(path, fs.readFileSync(path, 'utf8'), ts.ScriptTarget.Latest, true);
  const cls = ast.statements.find(node => ts.isClassDeclaration(node) && node.name?.text === className);
  return cls.members.find(node => ts.isMethodDeclaration(node) && node.name.getText(ast) === methodName).getText(ast);
}
const util = name => fs.readFileSync(built + 'util/' + name + '.ts', 'utf8').replace(/^export /gm, '');
const program = ts.transpileModule([util('liveTail'), util('historyWindowJoin'),
  'globalThis.Page = class {' + compiledMethod('pages/chat/ChatPage', 'ChatPage', 'landPendingJump') + '}',
  'globalThis.Timeline = class {' + compiledMethod('pages/chat/ChatTimelineSession', 'ChatTimelineSession', 'maybeTrimWindow') + '}',
  'globalThis.Store = class {' + methods.join('\n') + '}'].join('\n'),
  { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;

const step = 1048576;
const noop = () => {};
const turn = () => new Promise(resolve => setImmediate(resolve));
const rows = (first, count = 30) => Array.from({ length: count }, (_, i) => ({ id: (first + i) * step }));

function fixture() {
  const ctx = vm.createContext({
    JUMP_LANDING_GRACE_MS: 900, TRIM_TRIGGER_ROWS: 500, TRIM_MIN_MARGIN_ROWS: 60, MESSAGE_WINDOW_CAP: 200,
    groupIndexOf: (groups, id) => groups.findIndex(g => g.memberIds.includes(id)),
    ID_STEP: step, NEWER_GAP_RETRIES: 2, OLDER_EMPTY_RETRIES: 3, OLDER_PAGE: 15, INITIAL_AROUND_LIMIT: 15,
    INITIAL_LATEST_LIMIT: 12, TIMEOUT_ERROR_CODE: -98, acquireOpenChatLease: () => noop,
    buildMessageEntry: value => value, recordMessageContentFileDcs: noop, logI: noop, logW: noop, logE: noop
  });
  vm.runInContext(program, ctx);
  const requests = [], completed = [], publications = [];
  const store = Object.assign(new ctx.Store(), {
    client: { send: request => new Promise((resolve, reject) => requests.push({ request, resolve, reject })) },
    chatId: 100, chatResolved: true, chatSuspended: true, chatOpened: false, chatLastMessageId: 1029 * step,
    historyJumpSeq: 0, historyWindowSeq: 0, pendingAround: null, historyPageSize: 30, initialHistoryState: 'ready',
    messages: rows(1000), hasMoreOlder: true, hasMoreNewer: false, oldestId: 1000 * step, initialFillTries: 0,
    olderPrefetchResult: null, olderPrefetchAnchorId: 0, olderLoadState: 'idle', newerLoadState: 'end',
    sendSimple: noop, readAllReactions: noop, deferredOutgoing: [], deferOutgoingUntilLatest: false, retiredOutgoingIds: new Map(),
    upsert(entry) { this.upsertBatch([entry]); }, notifySoon: noop, ensureKeyboardHistoryProbe: noop,
    logWindowGap: noop, hydrateFromFileCache: entry => entry, rememberMessageUsers: noop, noteCustomEmoji: noop,
    injectLastMessageAtTail: noop, resolveReplies: noop, resolveForwardTitles: noop, requestPhotos: noop,
    resolveSenderAvatars: noop, resolveCommentAvatars: noop, acknowledgeInitialJoinService: noop,
    liveArrivals: new Set(), filterCache: new Map(), pruneCollectionsAfterTrim: noop,
    prefetchOlder: noop, notify: kind => publications.push(kind)
  });
  return {
    ctx, store, requests, completed, publications,
    pin(id) { store.loadAround(id * step, found => completed.push([id, found])); },
    latest() { store.jumpToLatest(ok => completed.push(['latest', ok])); },
    async reply(index, messages) {
      assert.ok(requests[index], 'missing TDLib request ' + index);
      requests[index].resolve({ messages });
      await turn();
    },
    async fail(index) {
      requests[index].reject(new Error('history unavailable'));
      await turn();
    },
    window() { return [store.messages[0].id / step, store.messages.at(-1).id / step]; }
  };
}

// A foreground tail refresh started before a pin. Whichever reply arrives first, the pin wins.
for (const order of [[0, 1], [1, 0]]) {
  const f = fixture();
  f.store.resumeOpenChat();
  f.pin(500);
  for (const i of order) { await f.reply(i, i === 0 ? rows(1000) : rows(485)); }
  assert.deepEqual(f.window(), [485, 514]);
  assert.deepEqual(f.completed, [[500, true]]);
  assert.deepEqual(f.publications, ['around']);
}
{
  const f = fixture();
  f.store.resumeOpenChat();
  await f.reply(0, rows(1050));
  assert.deepEqual(f.window(), [1050, 1079], 'ordinary foreground refresh may still replace the live tail');
}

// Explicit destinations can be superseded both by another history load and by an in-window jump.
for (const lateError of [false, true]) {
  const f = fixture();
  f.pin(500); f.pin(200);
  await f.reply(1, rows(185));
  if (lateError) { await f.fail(0); } else { await f.reply(0, rows(485)); }
  assert.deepEqual(f.window(), [185, 214]);
  assert.deepEqual(f.completed, [[200, true]]);
  assert.equal(f.store.hasMoreNewer, true);
}
{
  const f = fixture();
  f.pin(500);
  f.store.invalidatePendingHistoryJump();
  await f.reply(0, rows(485));
  assert.deepEqual(f.window(), [1000, 1029]);
  assert.deepEqual(f.completed, []);
}
{
  const f = fixture();
  f.pin(500);
  await f.reply(0, rows(485).filter(row => row.id !== 500 * step));
  assert.deepEqual(f.window(), [1000, 1029], 'neighbors alone cannot replace the window');
  assert.deepEqual(f.completed, [[500, false]]);
  assert.deepEqual(f.publications, []);
  assert.equal(f.store.hasMoreNewer, false);
}
{
  const f = fixture();
  f.latest(); f.pin(500);
  await f.reply(1, rows(485));
  await f.reply(0, rows(1000));
  assert.deepEqual(f.window(), [485, 514]);
  assert.deepEqual(f.completed, [[500, true]]);
}
{
  const f = fixture();
  f.pin(500); f.latest();
  await f.reply(1, rows(1050));
  await f.reply(0, rows(485));
  assert.deepEqual(f.window(), [1050, 1079]);
  assert.deepEqual(f.completed, [['latest', true]]);
}

// A reply from the old window must not release the new window's in-flight page or append its rows.
for (const direction of ['older', 'newer']) {
  for (const lateError of [false, true]) {
    const f = fixture();
    const loadPage = () => direction === 'older' ? f.store.loadOlder() : f.store.loadNewer();
    const pending = direction + 'Pending', state = direction + 'LoadState';
    f.store.hasMoreNewer = true;
    assert.equal(loadPage(), true);
    f.pin(500);
    await f.reply(1, rows(485));
    assert.equal(loadPage(), true);
    if (lateError) { await f.fail(0); } else { await f.reply(0, rows(direction === 'older' ? 970 : 1030)); }
    assert.deepEqual(f.window(), [485, 514]);
    assert.equal(f.store[pending], true);
    assert.equal(f.store[state], 'loading');
  }
}
// Replacing a canceled tail jump with another tail jump transfers its staged outgoing row.
// When a touch cancels the jump, future history pages own the outgoing row and the gap stays navigable.
for (const replaceWithTail of [false, true]) {
  const f = fixture();
  f.store.hasMoreNewer = true;
  f.store.deferOutgoingForLatest();
  const sent = { id: 1060 * step, isOutgoing: true };
  f.store.publishOutgoing(sent);
  f.latest();
  f.store.invalidatePendingHistoryJump();
  if (replaceWithTail) { f.latest(); }
  await turn();
  assert.equal(f.store.deferOutgoingUntilLatest, replaceWithTail);
  assert.equal(f.store.deferredOutgoing.length, replaceWithTail ? 1 : 0);
  if (replaceWithTail) { await f.reply(1, rows(1030)); }
  assert.equal(f.store.indexOf(sent.id) >= 0, replaceWithTail);
  assert.equal(f.store.deferOutgoingUntilLatest, false);
  await f.reply(0, rows(1000));
  assert.equal(f.store.indexOf(sent.id) >= 0, replaceWithTail);
}

// A canceled first pin has no readable window. Only a page that still needs a first
// snapshot should supply one after the user takes over.
for (const next of ['touch', 'pin', 'close']) {
  const f = fixture();
  f.store.initialHistoryState = 'loading';
  f.store.initialLoadStarted = true;
  f.store.messages = [];
  f.pin(500);
  f.store.invalidatePendingHistoryJump();
  if (next === 'pin') { f.pin(200); }
  if (next === 'close') { f.store.closed = true; f.store.invalidatePendingHistoryJump(); }
  await turn();
  if (next === 'close') {
    assert.equal(f.requests.length, 1);
    await f.reply(0, rows(485));
    assert.equal(f.store.messages.length, 0);
    continue;
  }
  const expectedAnchor = next === 'pin' ? 200 : 0;
  const expectedWindow = next === 'pin' ? [185, 214] : [1000, 1029];
  assert.equal(f.requests.length, 2);
  assert.equal(f.requests[1].request.from_message_id, expectedAnchor * step);
  await f.reply(1, rows(expectedWindow[0]));
  await f.reply(0, rows(485));
  assert.deepEqual(f.window(), expectedWindow);
  assert.equal(f.store.initialHistoryState, 'ready');
}

// A send started before an explicit navigation may time out after it. Its tail
// reconciliation remains active for the original view only.
for (const newerIntent of [false, true]) {
  const f = fixture();
  let rejectSend;
  f.store.sendAsync = () => new Promise((resolve, reject) => { rejectSend = reject; });
  f.store.send('outgoing');
  if (newerIntent) { f.store.invalidatePendingHistoryJump(); }
  rejectSend({ code: -98, message: 'request timeout' });
  await turn();
  assert.equal(f.requests.length, newerIntent ? 0 : 1);
  if (!newerIntent) { assert.equal(f.requests[0].request.from_message_id, 0); }
}
// Automatic opening history and a different pending target cannot be canceled by a page landing.
for (const explicit of [false, true]) {
  const f = fixture();
  if (explicit) { f.pin(500); } else { f.store.loadAround(500 * step); }
  f.store.finishHistoryJumpAt((explicit ? 501 : 500) * step);
  await f.reply(0, rows(485));
  assert.deepEqual(f.window(), [485, 514]);
  assert.deepEqual(f.completed, explicit ? [[500, true]] : []);
}
// An older page can publish the pin before its own around request returns. The
// user can then scroll away and trigger the normal 500-row trim. The obsolete
// around response must not resurrect the trimmed target or overwrite current rows.
{
  const f = fixture();
  f.store.messages = rows(1000, 495);
  f.store.chatLastMessageId = 1494 * step;
  const timeline = Object.assign(new f.ctx.Timeline(), {
    groups: [], curStartIdx: 430, curEndIdx: 440,
    bindings: { store: () => f.store, jumpLandingHolding: () => false }
  });
  const landings = [];
  const page = Object.assign(new f.ctx.Page(), {
    store: f.store, timeline, pendingJumpId: 995 * step,
    topCard: { finishPinnedJump() {} },
    beginJumpLanding() {}, scrollAndSettleJumpTarget: (_index, id) => landings.push(id / step)
  });
  f.store.notify = kind => {
    f.publications.push(kind);
    timeline.groups = f.store.messages.map(m => ({ head: m, memberIds: [m.id] }));
    page.landPendingJump(timeline.groups);
  };
  f.pin(995);
  assert.equal(f.store.loadOlder(), true);
  await f.reply(1, rows(986, 15));
  assert.deepEqual(landings, [995]);
  assert.equal(page.pendingJumpId, 0);
  timeline.maybeTrimWindow();
  const afterScroll = f.window();
  assert.equal(f.store.indexOf(995 * step), -1);
  const publications = f.publications.length;
  await f.reply(0, rows(980));
  assert.deepEqual(f.window(), afterScroll);
  assert.equal(f.publications.length, publications);
  assert.deepEqual(landings, [995]);
  assert.deepEqual(f.completed, []);
}
await testFilteredPinTargets();
console.log('PASS: pinned history ownership, unavailable destinations, paging and filtered targets.');
