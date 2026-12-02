import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const source = name => readFileSync(new URL('../entry/src/main/ets/' + name + '.ets', import.meta.url), 'utf8');
const transpile = code => ts.transpileModule(code.replace(/^import [\s\S]*?;\n/gm, '').replace(/\bexport /g, ''), {
  compilerOptions: { target: ts.ScriptTarget.ES2020 }
}).outputText;

function methods(file, names) {
  const ast = ts.createSourceFile(file + '.ts', source(file), ts.ScriptTarget.Latest, true);
  const body = ast.statements.find(ts.isClassDeclaration);
  return names.map(name => {
    const method = body.members.find(m => m.name?.getText(ast) === name);
    assert.ok(method, name);
    return method.getText(ast);
  }).join('\n');
}

function fileChannel(file, names) {
  return vm.runInNewContext(transpile(source('util/recentValues') + '\n' + source('util/' + file) +
    '\n;({' + names.join(',') + '})'));
}

test('completed files and progress retain recent hints and preserve active consumers through eviction', () => {
  const paths = fileChannel('mediaThumbChannel', ['publishThumbPath', 'subscribeThumbPath', 'thumbPathFor']);
  const progress = fileChannel('mediaProgressChannel', ['publishProgress', 'subscribeProgress', 'progressForOr']);
  const seen = [], seenProgress = [];
  const first = paths.subscribeThumbPath(1, path => seen.push(path));
  const second = paths.subscribeThumbPath(1, () => {});
  const detach = progress.subscribeProgress(1, pct => seenProgress.push(pct));
  const total = 12000;
  for (let id = 1; id <= total; id++) {
    paths.publishThumbPath(id, '/files/' + id);
    progress.publishProgress(id, 50);
  }
  first();
  assert.equal(paths.thumbPathFor(1), '/files/1');
  assert.equal(progress.progressForOr(1, 0), 50);
  assert.equal(paths.thumbPathFor(2), '');
  assert.equal(progress.progressForOr(2, 21), 21);
  progress.publishProgress(1, 0);
  progress.publishProgress(1, 0);
  assert.deepEqual(seenProgress, [50, 0]);
  assert.deepEqual(seen, ['/files/1']);
  assert.equal(progress.progressForOr(1, 55), 0);
  const available = Array.from({ length: total }, (_, i) => i + 1);
  assert.equal(available.filter(id => paths.thumbPathFor(id)).length, 2049);
  assert.equal(available.filter(id => progress.progressForOr(id, -1) >= 0).length, 2049);
  detach();
  second();
  assert.equal(paths.thumbPathFor(1), '/files/1');
  for (let id = total + 1; id <= total + 2049; id++) paths.publishThumbPath(id, '/new/' + id);
  assert.equal(paths.thumbPathFor(1), '');
  // After TDLib supplies the evicted file again it can be shown immediately.
  paths.publishThumbPath(1, '/restored');
  assert.equal(paths.thumbPathFor(1), '/restored');
});

const noop = () => {};

test('send-state delivery remains live for mounted rows while detached rows use recent state or their message', () => {
  const states = fileChannel('sendStateChannel', ['publishSendState', 'subscribeSendState', 'sendStateFor']);
  const seen = [];
  const release = states.subscribeSendState(1, value => seen.push(value));
  states.publishSendState(1, 'sending');
  for (let id = 2; id <= 12000; id++) states.publishSendState(id, 'none');
  assert.equal(states.sendStateFor(1), 'sending');
  assert.equal(states.sendStateFor(2), '');
  assert.equal(states.sendStateFor(12000), 'none');
  states.publishSendState(1, 'sent');
  release();
  assert.equal(states.sendStateFor(1), 'sent');
  assert.deepEqual(seen, ['sending', 'sent']);
  assert.equal(Array.from({length:12000}, (_, i) => states.sendStateFor(i + 1)).filter(Boolean).length, 2048);
});

function timeline() {
  const context = vm.createContext({
    TRIM_TRIGGER_ROWS: 500, TRIM_MIN_MARGIN_ROWS: 60, MESSAGE_WINDOW_CAP: 200,
    OLDER_EMPTY_RETRIES: 3, SPLICE_PUBLISH_ENABLED: false, PUBLISH_DUPLICATE_SCAN: false,
    DrawnStage: { GroupsPublish: 1 }, drawnStageMetrics: { begin: noop, end: noop },
    sameRowArray: (a, b) => a === b, reuseUnchangedRows: (_, next) => next,
    isInteriorRowRemoval: () => false, logW: noop
  });
  const tMethods = methods('pages/chat/ChatTimelineSession', ['publishGroupsNow', 'queueIdleWindowTrim', 'maybeTrimWindow']);
  const sMethods = methods('store/MessageStore', ['trimWindowTo']);
  const [t,s] = vm.runInContext(transpile('class Timeline {' + tMethods + '}\nclass Store {' + sMethods +
    '}\n;[new Timeline(),new Store()]'), context);
  const tasks = [];
  Object.assign(t, { groups: [], pageVisible: true, atBottom: true, didInitialScroll: true, curStartIdx: -1, curEndIdx: -1,
    bindings: { store: () => s, pendingJumpId: () => 0, jumpLandingHolding: () => false },
    prependChunker: {shape: (_, target) => target}, groupsData: {setRows: noop},
    scheduleScrollWork: cb => tasks.push(cb), replaceTimelineGroups: groups => { t.groups = groups; },
    commitTimelineSnapshot: noop
  });
  const publish = () => t.publishGroupsNow(s.messages.map(m => ({head:m, memberIds:[m.id]})));
  Object.assign(s, { messages: [], liveArrivals: new Set(), filterCache: new Map(), notify: publish, clearOlderPrefetch: noop });
  const viewport = (start, end) => {
    t.curStartIdx = start; t.curEndIdx = end;
    t.viewportFirstRowId = t.groups[start].head.rowId;
    t.viewportLastRowId = t.groups[end].head.rowId;
  };
  const add = (from, to) => {
    for (let id = from; id <= to; id++) {
      s.messages.push({id, rowId:id, text:'item ' + id, sendState:'none'});
      s.liveArrivals.add(id);
      s.filterCache.set(id, false);
    }
    publish();
  };
  return { t, s, viewport, add, settle() { while (tasks.length) tasks.shift()(); } };
}

test('12000 live arrivals at a stationary tail remain pageable with their current viewport intact', () => {
  const {t,s,add,viewport,settle} = timeline();
  let peak = 0;
  for (let from = 1; from <= 12000; from += 20) {
    add(from, from + 19);
    peak = Math.max(peak, s.messages.length);
    viewport(t.groups.length - 8, t.groups.length - 1);
    const firstVisible = t.viewportFirstRowId;
    settle();
    assert.ok(s.messages.some(m => m.id === firstVisible));
    assert.equal(s.messages.at(-1).id, from + 19);
    assert.equal(s.liveArrivals.size, s.messages.length);
    assert.equal(s.filterCache.size, s.messages.length);
  }
  assert.equal(peak, 500);
  assert.ok(s.messages.length < 500);
  assert.equal(s.oldestId, s.messages[0].id);
  assert.equal(s.hasMoreOlder, true);
  assert.ok(!s.hasMoreNewer);
});

test('idle trimming yields to pending jumps, a touch, a changed viewport, and local outgoing rows', () => {
  const {t,s,add,viewport,settle} = timeline();
  add(1,600);
  viewport(180,190);
  t.bindings.pendingJumpId = () => 500;
  settle();
  assert.equal(s.messages.length,600);
  t.bindings.pendingJumpId = () => 0;
  add(601,601); t.listTouchActive = true; settle();
  assert.equal(s.messages.length,601);
  t.listTouchActive = false;
  add(602,602); t.viewportFirstRowId = 1; settle();
  assert.equal(s.messages.length,602);
  viewport(180,190); t.atBottom = false;
  s.messages[60].sendState='sending';
  s.messages[490].sendState='failed';
  add(603,603); settle();
  assert.ok(s.messages.some(m=>m.id===61));
  assert.ok(s.messages.some(m=>m.id===491));
  assert.ok(s.messages.some(m=>m.id===185));
  assert.equal(s.hasMoreNewer,true);
  assert.equal(s.hasMoreOlder,true);
  assert.equal(s.trimWindowTo(0,-1),false);
});

test('replacing a history window releases obsolete group snapshots without breaking a still-mounted row', () => {
  const Channel = vm.runInNewContext(transpile(source('util/messageRowPresentationChannel') + '\n;MessageRowPresentations'));
  const channel = new Channel();
  const group = id => ({key:'row/' + id, head:{rowId:id, id}, memberIds:[id]});
  const page = anchor => Array.from({length:200}, (_, i) => group(anchor+i));
  channel.publish(page(1));
  const unsubscribe = channel.subscribe(1, noop);
  for (let anchor=201; anchor<=5801; anchor+=200) channel.publish(page(anchor));
  assert.equal(channel.snapshot(2), null);
  assert.equal(channel.snapshot(1).head.id, 1);
  assert.equal(channel.snapshot(6000).head.id, 6000);
  unsubscribe();
  channel.publish(page(6001));
  assert.equal(channel.snapshot(1), null);
  channel.close();
  assert.equal(channel.snapshot(6200), null);
});

test('an evicted reply can be fetched again, in-flight requests and recent failures stay deduplicated', async () => {
  const context = vm.createContext({ buildMessageEntry:r=>r, replySnippetOf:r=>r.text,
    replyThumbOf:()=>'', replyThumbIsSticker:()=>false, replyDiceLayers:()=>[], str:()=> 'unavailable', logE:noop });
  const code = source('util/recentValues') + '\nclass Store {' +
    methods('store/MessageStore',['fetchRepliedMessage','markReplyUnavailable']) +
    '}\n;[new Store(),new RecentValues()]';
  const [store,preview] = vm.runInContext(transpile(code), context);
  const requests = [];
  Object.assign(store,{repliedPreview:preview,pendingReplies:new Set(),messages:[],notifySoon:noop,
    client:{ send(req) {return new Promise((resolve,reject) => requests.push({req,resolve,reject}));} }});
  store.fetchRepliedMessage(1);
  store.fetchRepliedMessage(1);
  assert.equal(requests.length,1);
  requests[0].reject({message:'missing'});
  await new Promise(resolve=>setImmediate(resolve));
  store.fetchRepliedMessage(1);
  assert.equal(requests.length,1);
  for (let id=2; id<=2500; id++) store.markReplyUnavailable(id);
  store.fetchRepliedMessage(1);
  assert.equal(requests.length,2);
  requests[1].resolve({text:'restored',senderName:'person',contentType:'text'});
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(preview.get(1).text,'restored');
  assert.equal(store.pendingReplies.size,0);
});

test('returning to an old history batch restores evicted file hints and reply text for rebuilt rows', async () => {
  const channel = fileChannel('mediaThumbChannel', ['publishThumbPath', 'thumbPathFor']);
  const context = vm.createContext({
    publishThumbPath: channel.publishThumbPath, cloneMessage: value => ({ ...value }),
    drawnStageMetrics: { begin: noop, end: noop }, DrawnStage: { ReplyResolve: 1 },
    buildMessageEntry: value => value, replySnippetOf: value => value.text, replyThumbOf: () => '',
    replyThumbIsSticker: () => false, replyDiceLayers: () => [], str: () => 'unavailable', logE: noop
  });
  const code = source('util/recentValues') + '\nclass Store {' + methods('store/MessageStore', [
    'clearMessageWindow', 'upsertBatch', 'hydrateFromFileCache', 'resolveReplies',
    'indexOf', 'fetchRepliedMessage', 'markReplyUnavailable'
  ]) + '}\n;[new Store(), new RecentValues(), new RecentValues()]';
  const [store, files, previews] = vm.runInContext(transpile(code), context);
  const requests = [];
  Object.assign(store, {
    completedFilePaths: files, repliedPreview: previews, localVideoPosters: new Map(),
    pendingReplies: new Set(), liveArrivals: new Set(), filterCache: new Map(), messages: [],
    notifySoon: noop, rememberMessageUsers: noop,
    client: { send(request) { return new Promise(resolve => requests.push({request, resolve})); } }
  });
  const entry = (id, path, replyToMessageId = 0) => ({
    id, photoFileId: id, photoPath: path, photoFullFileId: 0, videoFileId: 0, stickerFileId: 0,
    replyToMessageId, replyText: ''
  });
  const original = () => [entry(12, '/files/12', 1), entry(11, '/files/11', 1)];
  const flush = () => new Promise(resolve => setImmediate(resolve));
  store.upsertBatch(original());
  store.resolveReplies();
  assert.equal(requests.length, 1);
  requests[0].resolve({senderName: 'Author', text: 'Original', contentType: 'text'});
  await flush();
  assert.deepEqual(Array.from(store.messages, row => row.replyText), ['Original', 'Original']);
  store.clearMessageWindow();
  for (let start = 20; start < 2500; start += 30) {
    const batch = Array.from({length: 30}, (_, i) => entry(start + i, '/files/' + (start + i)));
    store.clearMessageWindow();
    store.upsertBatch(batch);
    for (const row of batch) store.markReplyUnavailable(row.id);
  }
  assert.equal(channel.thumbPathFor(11), '');
  assert.equal(files.get(11), undefined);
  assert.equal(previews.get(1), undefined);
  store.clearMessageWindow();
  store.upsertBatch(original());
  store.resolveReplies();
  store.resolveReplies();
  assert.equal(requests.length, 2);
  assert.equal(channel.thumbPathFor(11), '/files/11');
  requests[1].resolve({senderName: 'Author', text: 'Edited on another device', contentType: 'text'});
  await flush();
  store.upsertBatch([entry(11, '', 1), entry(12, '', 1)]);
  store.resolveReplies();
  assert.equal(requests.length, 2);
  assert.deepEqual(Array.from(store.messages, row => [row.id, row.photoPath, row.replySenderName, row.replyText]),
    [[11, '/files/11', 'Author', 'Edited on another device'], [12, '/files/12', 'Author', 'Edited on another device']]);
});
