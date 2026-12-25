import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const source = name => readFileSync(new URL('../entry/src/main/ets/' + name + '.ets', import.meta.url), 'utf8');
const transpile = code => ts.transpileModule(code.replace(/^import [\s\S]*?;\r?\n/gm, '').replace(/\bexport /g, ''), {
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
  const sMethods = methods('store/MessageStore', ['trimWindowTo', 'pruneCollectionsAfterTrim', 'trimMapToCap', 'trimSetToCap']);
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
  Object.assign(s, {
    messages: [], liveArrivals: new Set(), filterCache: new Map(), sendStartedAt: new Map(),
    fullPhotoPendingRefresh: new Map(), videoPendingRefresh: new Map(), pendingReplies: new Set(),
    voiceListenPending: new Set(), fileToMsg: new Map(), linkFileToMsg: new Map(),
    fullPhotoFileToMsg: new Map(), videoFileToMsg: new Map(), stickerFileToMsg: new Map(),
    linkThumbAttempts: new Map(), linkThumbLastKick: new Map(), stickerLastKick: new Map(),
    stickerAttempts: new Map(), fullPhotoAttempts: new Map(), thumbAttempts: new Map(),
    thumbLastKick: new Map(), thumbQueued: new Set(), refreshedFiles: new Set(),
    sentFilePriority: new Map(), managedFiles: new Set(), userRequestedFiles: new Set(),
    localVideoPosters: new Map(), senderAvatarPaths: new Map(), senderRequested: new Set(),
    avatarFileToSender: new Map(), replierAvatarPaths: new Map(), replierAvatarRequested: new Set(),
    avatarFileToReplier: new Map(), contactAvatarPaths: new Map(), contactAvatarRequested: new Set(),
    avatarFileToContact: new Map(), forwardTitleCache: new Map(), forwardTitleRequested: new Set(),
    chatSenderNames: new Map(), chatSenderRequested: new Set(), inlineCustomEmojiFileToId: new Map(),
    inlineCustomEmojiPathById: new Map(), resolvedCustomEmojiStickers: new Map(),
    customEmojiRequested: new Set(), customEmojiFailed: new Set(), viewedMentions: new Set(),
    notify: publish, clearOlderPrefetch: noop
  });
  const viewport = (start, end) => {
    t.curStartIdx = start; t.curEndIdx = end;
    t.viewportFirstRowId = t.groups[start].head.rowId;
    t.viewportLastRowId = t.groups[end].head.rowId;
  };
  const add = (from, to) => {
    for (let id = from; id <= to; id++) {
      s.messages.push({id, rowId:id, text:'item ' + id, sendState:'none', videoFileId: id});
      s.liveArrivals.add(id);
      s.filterCache.set(id, false);
      s.sendStartedAt.set(id, id);
      s.fileToMsg.set(id, id);
      s.localVideoPosters.set(id, '/poster/' + id);
      s.senderAvatarPaths.set('u' + id, '/avatar/' + id);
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
    const beforeTrim = s.messages.length;
    peak = Math.max(peak, beforeTrim);
    viewport(t.groups.length - 8, t.groups.length - 1);
    const firstVisible = t.viewportFirstRowId;
    settle();
    assert.ok(s.messages.some(m => m.id === firstVisible));
    assert.equal(s.messages.at(-1).id, from + 19);
    assert.equal(s.liveArrivals.size, s.messages.length);
    assert.equal(s.filterCache.size, s.messages.length);
    assert.equal(s.sendStartedAt.size, s.messages.length);
    assert.equal(s.fileToMsg.size, s.messages.length);
    if (s.messages.length < beforeTrim) {
      assert.ok(s.localVideoPosters.size <= 1024);
      assert.ok(s.senderAvatarPaths.size <= 1024);
    }
  }
  assert.ok(s.localVideoPosters.size <= 1024 + 300);
  assert.ok(s.senderAvatarPaths.size <= 1024 + 300);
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
    inlineCustomEmojiPathById: new Map(), inlineCustomEmojiRepaintIds: new Set(),
    notifySoon: noop, rememberMessageUsers: noop, noteCustomEmoji: noop,
    client: { send(request) { return new Promise(resolve => requests.push({request, resolve})); } }
  });
  const entry = (id, path, replyToMessageId = 0) => ({
    id, photoFileId: id, photoPath: path, photoFullFileId: 0, videoFileId: 0, stickerFileId: 0,
    inlineCustomEmojiIds: [], inlineCustomEmojiPaths: [], inlineCustomEmojiRepaint: [],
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

test('ChatPage teardown unsubscribes every registered subscription key with zero leaks', () => {
  const chatPageSrc = source('pages/chat/ChatPage');
  const setKeys = new Set();
  for (const m of chatPageSrc.matchAll(/this\.subscriptions\.set\(\s*'([^']+)'/g)) {
    setKeys.add(m[1]);
  }
  assert.ok(setKeys.size >= 25, `expected >= 25 ChatPage subscription keys, saw ${setKeys.size}`);

  const Registry = vm.runInNewContext(transpile(source('util/ChatPageSubscriptionRegistry') + '\n;ChatPageSubscriptionRegistry'));
  const chatAst = ts.createSourceFile('ChatPage.ts',
    chatPageSrc.replace(/@ComponentV2\s+export\s+struct\s+ChatPage\b/, 'class ChatPage'),
    ts.ScriptTarget.Latest, true);
  const chatClass = chatAst.statements.find(n => ts.isClassDeclaration(n) && n.name?.text === 'ChatPage');
  assert.ok(chatClass, 'ChatPage struct parsed as class');
  const chatMethod = name => {
    const member = chatClass.members.find(m => m.name?.getText(chatAst) === name);
    assert.ok(member, name);
    return member.getText(chatAst);
  };
  const disposerCode = 'class ChatPageTeardown {\n' +
    chatMethod('disposeSubscriptionsInOrder') + '\n' +
    chatMethod('disposeConversationSubscriptions') +
    '\n}\n;ChatPageTeardown';
  const Teardown = vm.runInNewContext(transpile(disposerCode));

  // 1) Page exit must tear down every single subscription key registered anywhere in ChatPage.
  const page = new Teardown();
  page.subscriptions = new Registry();
  page.bgStore = { closed: false, close() { this.closed = true; } };
  page.channelDirect = { disposed: false, dispose() { this.disposed = true; } };
  page.membership = { disposed: false, dispose() { this.disposed = true; } };
  const disposedCounts = new Map();
  for (const key of setKeys) {
    disposedCounts.set(key, 0);
    page.subscriptions.set(key, () => disposedCounts.set(key, disposedCounts.get(key) + 1));
  }
  page.disposeSubscriptionsInOrder();
  assert.equal(page.subscriptions.size(), 0, `leaked subscriptions on page exit: ${page.subscriptions.keys().join(', ')}`);
  for (const key of setKeys) {
    assert.equal(disposedCounts.get(key), 1, `subscription '${key}' should be disposed exactly once`);
  }
  assert.equal(page.bgStore, null);
  assert.equal(page.channelDirect.disposed, true);
  assert.equal(page.membership.disposed, true);

  // 2) Topic switch tears down every conversation-level key while preserving page-wide 'playSlot' and 'topics'.
  const topicPage = new Teardown();
  topicPage.subscriptions = new Registry();
  topicPage.bgStore = { close: noop };
  topicPage.channelDirect = { dispose: noop };
  topicPage.membership = { dispose: noop };
  for (const key of setKeys) {
    topicPage.subscriptions.set(key, noop);
  }
  topicPage.disposeConversationSubscriptions();
  assert.deepEqual([...topicPage.subscriptions.keys()].sort(), ['playSlot', 'topics']);
});

test('HeaderIdentitySession.dispose clears secretChat subscription and blocks zombie updates', () => {
  const context = vm.createContext({
    getChatStore: () => ({ entryOf: () => undefined }),
    isDeletedUser: () => false,
    str: k => k,
    clearTimeout: noop
  });
  const HeaderCls = vm.runInNewContext(transpile(
    'class Header {\n' +
    'disposed = false; resolveSeq = 0; navigationTimer = -1; profileOpening = false; muteUpdating = false;\n' +
    'peerUserId = 42; userRevision = 0; autoDeleteTime = 0; deletedPeer = false;\n' +
    methods('pages/chat/HeaderIdentitySession', ['dispose', 'onUserUpdate', 'onAutoDeleteUpdate', 'applyDeletedPeer']) +
    '\n}\n;Header'
  ), context);
  const header = new HeaderCls();
  let secretCleared = 0;
  header.host = { chatId: () => 42, clearSecretChatSubscription: () => { secretCleared++; } };
  header.onUserUpdate({ user: { id: 42 } });
  header.onAutoDeleteUpdate({ chat_id: 42, message_auto_delete_time: 60 });
  assert.equal(header.userRevision, 1);
  assert.equal(header.autoDeleteTime, 60);
  header.dispose();
  assert.equal(secretCleared, 1);
  header.onUserUpdate({ user: { id: 42 } });
  header.onAutoDeleteUpdate({ chat_id: 42, message_auto_delete_time: 120 });
  assert.equal(header.userRevision, 1, 'disposed HeaderIdentitySession must ignore zombie updateUser');
  assert.equal(header.autoDeleteTime, 60, 'disposed HeaderIdentitySession must ignore zombie autoDelete');
});

test('ScopedUnreadState.close unsubscribes all listeners and breaks host reference', () => {
  const Scoped = vm.runInNewContext(transpile(
    source('store/ScopedUnreadState') + '\n;ScopedUnreadState'
  ), vm.createContext({ messageOutsideTopicScope: () => false, setTimeout: () => 1, clearTimeout: noop }));
  let active = 0;
  const host = {
    send: () => new Promise(() => {}),
    onUpdate: () => { active++; return () => { active--; }; }
  };
  const state = new Scoped(host, 100, 0, 5, 0);
  state.subscribe(noop);
  state.open();
  assert.equal(active, 5);
  state.close();
  assert.equal(active, 0);
  assert.equal(state.host, null);
  assert.equal(state.listeners.size, 0);
});

test('DrawnBubblePainter, DrawnBubbleAvatar, and DrawnBubbleForeground reset drops plan references', () => {
  class DrawModifier { invalidate() { this.invalidations = (this.invalidations || 0) + 1; } }
  const context = vm.createContext({
    DrawModifier,
    drawing: { Brush: class { setAntiAlias() {} }, Pen: class { setAntiAlias() {} setCapStyle() {} setStrokeWidth() {} }, RoundRect: class {}, CapStyle: { ROUND_CAP: 1 } },
    DrawnChromePainter: class { bind() {} },
    DrawnStage: { Background: 1, Avatar: 2, Foreground: 3 },
    DrawnInvalidation: { BackgroundPlan: 1, Shadow: 2, AvatarPlan: 3, ForegroundPlan: 4, Status: 5, Footer: 6, Press: 7 },
    drawnStageMetrics: { begin: () => 0, end: noop, skip: noop, invalidated: noop }
  });
  const mod = vm.runInContext(transpile(
    source('pages/chat/DrawnBubblePainter') +
    '\n;({DrawnBubblePainter, DrawnBubbleAvatar, DrawnBubbleForeground})'
  ), context);
  const bg = new mod.DrawnBubblePainter();
  const av = new mod.DrawnBubbleAvatar();
  const fg = new mod.DrawnBubbleForeground();
  const plan = { density: 2, statusSize: 12, avatar: { width: 38 } };
  const media = { avatarHasPath: false };
  bg.bind(plan, false);
  av.bind(plan, media);
  fg.bind(plan, 'sent', 'k1');
  bg.reset();
  av.reset();
  fg.reset();
  assert.equal(bg.plan, null);
  assert.equal(av.plan, null);
  assert.equal(av.media, null);
  assert.equal(fg.plan, null);
  const bgBefore = bg.invalidations;
  bg.bind(plan, false);
  assert.equal(bg.invalidations, bgBefore + 1, 're-binding same plan after reset must re-invalidate');

  // Reusing a DrawnMessageRow with the exact same cached DrawnBubblePlan reference
  // (where ArkUI V2 skips build() attribute lambdas) must still re-bind all three painters.
  const rowAst = ts.createSourceFile('DrawnMessageRow.ts',
    source('pages/chat/DrawnMessageRow').replace(/\bexport struct DrawnMessageRow\b/, 'export class DrawnMessageRow'),
    ts.ScriptTarget.Latest, true);
  const rowBody = rowAst.statements.find(ts.isClassDeclaration);
  const rowMethods = ['syncPainters', 'syncMedia', 'aboutToRecycle', 'aboutToReuse'].map(name => {
    const method = rowBody.members.find(m => m.name?.getText(rowAst) === name);
    assert.ok(method, name);
    return method.getText(rowAst);
  }).join('\n');
  const Row = vm.runInContext(transpile('class Row {\n' + rowMethods + '\n}\n;Row'), vm.createContext({
    DrawnStage: { RowReuse: 1 },
    drawnStageMetrics: { begin: () => 0, end: noop }
  }));
  const row = Object.assign(new Row(), {
    kind: 'text',
    active: true,
    presentationActive: true,
    publication: undefined,
    plan,
    sendState: 'sent',
    footerPaintKey: 'k1',
    rowGroup: { head: { rowId: 7, contentType: 'text' } },
    rowData: { chatId: 1 },
    media: { prepare: noop, recycle: noop },
    albumCanvas: { state: { ready: false }, bind: noop, reset: noop },
    albumCanvasEnabled: false,
    channels: { detach: noop },
    layoutRetention: { release: noop },
    leaveCapture: { reset: noop },
    interaction: { reset: noop },
    dragGesture: { reset: noop },
    painter: bg,
    avatarPainter: av,
    foreground: fg,
    transparentSticker: () => false,
    glassLive: () => true,
    presentationReady: () => true,
    rowContext: () => ({}),
    attach: noop,
    syncDeleteCapture: noop
  });
  row.aboutToRecycle();
  assert.equal(bg.plan, null);
  assert.equal(av.plan, null);
  assert.equal(fg.plan, null);
  const bgInv = bg.invalidations || 0;
  const avInv = av.invalidations || 0;
  const fgInv = fg.invalidations || 0;
  row.aboutToReuse();
  assert.equal(bg.plan, plan, 'aboutToReuse must re-bind background painter');
  assert.equal(av.plan, plan, 'aboutToReuse must re-bind avatar painter');
  assert.equal(av.media, row.media, 'aboutToReuse must re-bind avatar media controller');
  assert.equal(fg.plan, plan, 'aboutToReuse must re-bind foreground painter');
  assert.equal(bg.invalidations, bgInv + 1);
  assert.equal(av.invalidations, avInv + 1);
  assert.equal(fg.invalidations, fgInv + 1);
});

test('keyGuard releases tables on listener unmount and bounds orphaned tables', () => {
  const keyGuard = vm.runInContext(transpile(
    source('util/keyGuard') + '\n;({newKeyTableId, guardKey, keyTableReload, keyTableAdd, keyTableDelete, releaseKeyTable, keyTableCount})'
  ), vm.createContext({ logE: noop }));
  const t1 = keyGuard.newKeyTableId('chatlist');
  keyGuard.guardKey(t1, 0, 'k0');
  assert.equal(keyGuard.keyTableCount(), 1);
  keyGuard.releaseKeyTable(t1);
  assert.equal(keyGuard.keyTableCount(), 0);
  // Reload/add/delete on a released table must not recreate an orphan entry.
  keyGuard.keyTableReload(t1);
  keyGuard.keyTableAdd(t1, 0, 1);
  keyGuard.keyTableDelete(t1, 0, 1);
  assert.equal(keyGuard.keyTableCount(), 0);
  // Creating many tables without release stays bounded by MAX_KEY_TABLES.
  for (let i = 0; i < 120; i++) {
    keyGuard.guardKey(keyGuard.newKeyTableId('leak'), 0, 'k' + i);
  }
  assert.ok(keyGuard.keyTableCount() <= 64);

  // KeyedListDataSource releases its key table when its last LazyForEach listener unregisters.
  const Keyed = vm.runInContext(transpile(
    source('pages/common/KeyedListDataSource') + '\n;KeyedListDataSource'
  ), vm.createContext({
    newKeyTableId: keyGuard.newKeyTableId,
    keyTableReload: keyGuard.keyTableReload,
    releaseKeyTable: keyGuard.releaseKeyTable,
    DataOperationType: { ADD: 1, DELETE: 2, CHANGE: 3, RELOAD: 4 }
  }));
  const ds = new Keyed('test-ds');
  const listener = { onDatasetChange: noop };
  ds.registerDataChangeListener(listener);
  keyGuard.guardKey(ds.keyTableId, 0, 'item-0');
  const before = keyGuard.keyTableCount();
  ds.unregisterDataChangeListener(listener);
  assert.equal(keyGuard.keyTableCount(), before - 1);
});

test('global side channels stay bounded under churn while preserving subscribed entries', () => {
  const avatarCh = vm.runInNewContext(transpile(
    source('util/senderAvatarChannel') + '\n;({publishSenderAvatar, senderAvatarFor, subscribeSenderAvatar})'
  ));
  const offAvatar = avatarCh.subscribeSenderAvatar('u1', noop);
  avatarCh.publishSenderAvatar('u1', '/p/1');
  for (let i = 2; i <= 3000; i++) avatarCh.publishSenderAvatar('u' + i, '/p/' + i);
  assert.equal(avatarCh.senderAvatarFor('u1'), '/p/1', 'subscribed avatar must survive eviction');
  assert.equal(avatarCh.senderAvatarFor('u2'), '', 'oldest unsubscribed avatar must be evicted');
  assert.equal(avatarCh.senderAvatarFor('u3000'), '/p/3000');
  offAvatar();

  const statusCh = vm.runInNewContext(transpile(
    source('util/senderStatusChannel') + '\n;({publishSenderStatusMeta, publishCustomEmojiStatusAsset, senderStatusBadgeFor, customEmojiStatusAssetFor, subscribeSenderStatus, resetSenderStatusChannel})'
  ));
  const offStatus = statusCh.subscribeSenderStatus(1, noop);
  statusCh.publishSenderStatusMeta(1, false, true, 'ce_1', 0, 100);
  statusCh.publishCustomEmojiStatusAsset('ce_1', '/e/1', false);
  for (let i = 2; i <= 5000; i++) {
    statusCh.publishSenderStatusMeta(i, false, true, 'ce_' + i, 0, 100);
  }
  assert.equal(statusCh.senderStatusBadgeFor(1).customEmojiId, 'ce_1');
  assert.equal(statusCh.senderStatusBadgeFor(2).kind, '');
  assert.equal(statusCh.senderStatusBadgeFor(5000).customEmojiId, 'ce_5000');
  offStatus();
  statusCh.resetSenderStatusChannel();

  const roleCh = vm.runInNewContext(transpile(
    source('util/senderRoleChannel') + '\n;({publishSenderRole, senderRoleFor, subscribeSenderRole})'
  ));
  const offRole = roleCh.subscribeSenderRole('1:1', noop);
  roleCh.publishSenderRole('1:1', 'owner');
  for (let i = 2; i <= 3000; i++) roleCh.publishSenderRole('1:' + i, 'admin');
  assert.equal(roleCh.senderRoleFor('1:1'), 'owner');
  assert.equal(roleCh.senderRoleFor('1:2'), '');
  offRole();

  const rasterSrc = source('util/chatBackgroundRaster');
  assert.equal((rasterSrc.match(/node\.dispose\(\)/g) || []).length, 2,
    'both offscreen ComponentContent rasterizers must dispose node in finally');
});

test('ChatTimelineSession.dispose clears rows/caches and post-dispose callbacks never throw', () => {
  const scrollStates = [];
  const decodeStates = [];
  const ctx = vm.createContext({
    emptyChatTimelineSnapshot: () => ({ groups: [] }),
    clearTimeout: noop,
    repeatRowKey: (_g, lang, rebuild) => `k_${lang}_${rebuild}`,
    setScrollActive: v => scrollStates.push(v),
    setStickerDecodePaused: v => decodeStates.push(v),
    albumReuseShape: (_g, key) => `shape_${key}`,
    rowPlaySlotKey: (_g, key) => `slot_${key}`,
    DrawnStage: { ScrollIndex: 1, ScrollDid: 2, ScrollStop: 3, LoadOlder: 4 },
    drawnStageMetrics: { begin: noop, end: noop },
    TouchType: { Down: 0, Up: 1, Cancel: 2 },
    ScrollSource: { DRAG: 1, SCROLLER: 2, SCROLLER_ANIMATION: 3 },
    ScrollState: { Idle: 0, Scroll: 1 },
    AT_BOTTOM_TOLERANCE_VP: 8
  });
  const TimelineCls = vm.runInContext(transpile(
    'class T {\n' +
    'bindings = { langEpoch: () => 3, jumpLandingHolding: () => true, playSlotKey: () => "p1" };\n' +
    'pageVisible = true; scrollActionSeq = 0; initialMessageStageSeq = 0; initialTimelinePresentationSeq = 0;\n' +
    'initialMessageStageActive = true; timelineScrollActive = true; listTouchActive = true; listUserScrollActive = true;\n' +
    'chatTgsResumeTimer = -1; chatStickerEarlyTimer = -1; initialChatTgsDeadlineAt = 0; listRebuildEpoch = 2; preImeStackFromEnd = true; stayAtUnread = false;\n' +
    'groups = []; listViewportHeight = 600;\n' +
    'floatDateState = { cleared: 0, hiddenCb: null, clear() { this.cleared++; }, setOnHidden(cb) { this.hiddenCb = cb; } };\n' +
    'initialMessagePendingGroups = [{}];\n' +
    'preparedMessageCache = new Map([["a", {}]]);\n' +
    'preparedKeyCache = { cleared: 0, clear() { this.cleared++; } };\n' +
    'stickyRunHeads = new Set([1, 2]);\n' +
    'messages = [{}]; groupSnapshot = [{}]; timelineRows = [{}]; timelineSnapshot = { groups: [{}] };\n' +
    'lazyRows = { cleared: 0, clear() { this.cleared++; } };\n' +
    'groupsData = { disposed: 0, dispose() { this.disposed++; } };\n' +
    'viewportGeometry = { disposed: 0, dispose() { this.disposed++; } };\n' +
    'invalidateScrollWork() { this.scrollInvalidated = true; }\n' +
    'cancelInitialMessageTransitionSettle() { this.settleCanceled = true; }\n' +
    'endProgrammaticTailScroll() {}\n' +
    'rowKeyOf = (g) => repeatRowKey(g, this.bindings !== null ? this.bindings.langEpoch() : 0, this.listRebuildEpoch);\n' +
    methods('pages/chat/ChatTimelineSession', [
      'jumpLandingHolding', 'dispose', 'albumReuseShape', 'rowPlaySlotKey', 'commitTimelineSnapshot',
      'handleTimelineTouch', 'handleTimelineScrollIndex', 'handleTimelineWillScroll',
      'handleTimelineDidScroll', 'handleTimelineScrollStart', 'handleTimelineScrollStop',
      'handleTimelineAreaChange', 'refreshAtBottom', 'driveVisibleWork', 'stackFromEndWanted',
      'maybeLoadOlder', 'canFollowTail', 'shouldFollowNewTail'
    ]) +
    '\n}\n;T'
  ), ctx);
  const timeline = new TimelineCls();
  assert.equal(timeline.jumpLandingHolding(), true);
  timeline.dispose();
  assert.equal(timeline.bindings, null);
  assert.equal(timeline.messages.length, 0);
  assert.equal(timeline.groupSnapshot.length, 0);
  assert.equal(timeline.timelineRows.length, 0);
  assert.equal(timeline.preparedMessageCache.size, 0);
  assert.equal(timeline.preparedKeyCache.cleared, 1);
  assert.equal(timeline.stickyRunHeads.size, 0);
  assert.equal(timeline.lazyRows.cleared, 1);
  assert.equal(timeline.groupsData.disposed, 1);
  assert.equal(timeline.viewportGeometry.disposed, 1);
  assert.equal(timeline.jumpLandingHolding(), false);
  assert.equal(timeline.rowKeyOf({}), 'k_0_2');
  assert.equal(scrollStates.at(-1), false);
  assert.equal(decodeStates.at(-1), false);

  // Late ArkUI List layout/scroll callbacks during page teardown must be no-ops, never TypeError on null bindings.
  assert.doesNotThrow(() => {
    timeline.handleTimelineScrollIndex(0, 5);
    timeline.handleTimelineDidScroll(12, 1);
    timeline.handleTimelineWillScroll(12, 1, 1);
    timeline.handleTimelineTouch({ type: 0 });
    timeline.handleTimelineTouch({ type: 1 });
    timeline.handleTimelineScrollStart();
    timeline.handleTimelineScrollStop();
    timeline.handleTimelineAreaChange({ globalPosition: { y: 0 }, height: 500 });
    timeline.refreshAtBottom();
    timeline.driveVisibleWork(true);
    timeline.commitTimelineSnapshot();
    timeline.maybeLoadOlder();
    assert.equal(timeline.stackFromEndWanted(), true);
    assert.equal(timeline.albumReuseShape({}), 'shape_');
    assert.equal(timeline.rowPlaySlotKey({}), 'slot_');
    assert.equal(timeline.shouldFollowNewTail(), false);
  });

  const recycledChildren = [
    ['pages/chat/DrawnInlineEmojiLayer', /aboutToRecycle\(\)[\s\S]*?painter\.dispose\(\)/, /aboutToReuse\(\)/],
    ['pages/chat/DrawnMathLayer', /aboutToRecycle\(\)[\s\S]*?painter\.dispose\(\)/, /aboutToReuse\(\)/],
    ['pages/chat/DrawnDocumentPlayback', /aboutToRecycle\(\)[\s\S]*?this\.detach\(/, /aboutToReuse\(\)[\s\S]*?this\.attach\(/],
    ['pages/common/SmartLoopVideo', /aboutToRecycle\(\)[\s\S]*?this\.detachGates\(\)/, /aboutToReuse\(\)[\s\S]*?this\.attachGates\(\)/],
    ['pages/common/AlphaWebmStickerView', /aboutToRecycle\(\)[\s\S]*?this\.detachGate\(\)/, /aboutToReuse\(\)[\s\S]*?this\.attachGate\(\)/],
    ['pages/chat/TgsNativeStickerView', /aboutToRecycle\(\)[\s\S]*?this\.detachGates\(\)/, /aboutToReuse\(\)[\s\S]*?this\.attachGates\(\)/],
    ['pages/chat/TgsStickerView', /aboutToRecycle\(\)[\s\S]*?this\.detachGate\(\)/, /aboutToReuse\(\)[\s\S]*?this\.attachGate\(\)/]
  ];
  for (const [file, recycleRe, reuseRe] of recycledChildren) {
    const code = source(file);
    assert.match(code, recycleRe, `${file} must release resources in aboutToRecycle()`);
    assert.match(code, reuseRe, `${file} must reattach in aboutToReuse()`);
  }
});

test('SenderAnimatedLayer shares one animation slot across same-sender bubbles and releases when last leaves', () => {
  const ctx = vm.createContext({
    senderChannelKey: (id, user) => `${id}:${user}`,
    senderAnimationFor: () => '/avatar.mp4',
    subscribeSenderAnimation: () => noop,
    requestSenderAnimation: noop,
    subscribeChatAnimationGate: cb => { cb(false); return noop; },
    subscribeSenderAnimationPark: cb => { cb(false); return noop; },
    markSenderAnimationBroken: noop,
    chatEnv: { animatedAvatar: true, powerSaving: false, screenHeightVp: 1000, keyboardHeightVp: 0 },
    logW: noop,
    setTimeout,
    clearTimeout
  });
  const src = source('util/animationSlotPool') + '\n' +
    source('pages/chat/SenderAnimatedLayer')
      .replace(/\bexport struct SenderAnimatedLayer\b/, 'class SenderAnimatedLayer')
      .replace(/@(?:ComponentV2|Param|Local|Computed|Monitor\([^)]*\))\s*/g, '')
      .replace(/\bbuild\s*\(\)\s*\{[\s\S]*\}\s*\}\s*$/, '}');
  const Layer = vm.runInContext(transpile(src + '\n;SenderAnimatedLayer'), ctx);
  const make = (senderId) => {
    const inst = new Layer();
    inst.senderId = senderId;
    inst.senderIsUser = true;
    inst.visible = true;
    inst.getUIContext = () => ({ px2vp: n => n, getComponentUtils: () => ({ getRectangleById: () => ({ size: { height: 38 }, windowOffset: { y: 300 } }) }) });
    return inst;
  };
  const a1 = make(1), a2 = make(1), b1 = make(2), c1 = make(3);
  a1.aboutToAppear();
  a2.aboutToAppear();
  b1.aboutToAppear();
  c1.aboutToAppear();
  assert.equal(a1.holding, true, 'first instance of sender 1 animates');
  assert.equal(a1.isPrimary, true, 'first instance of sender 1 becomes primary');
  assert.equal(a2.holding, true, 'second instance of sender 1 shares the same slot and animates');
  assert.equal(a2.isPrimary, false, 'second instance of sender 1 is non-primary initially');
  assert.equal(b1.holding, true, 'second distinct sender still gets the 2nd slot');
  assert.equal(c1.holding, false, 'third distinct sender waits for a distinct slot');
  a1.aboutToDisappear();
  assert.equal(a2.holding, true, 'second instance of sender 1 keeps animating');
  assert.equal(a2.isPrimary, true, 'second instance of sender 1 is immediately promoted to primary when a1 leaves');
  assert.equal(c1.holding, false, 'slot stays held while sender 1 still has a visible avatar');
  a2.aboutToDisappear();
  assert.equal(c1.holding, true, 'third distinct sender acquires slot once last instance of sender 1 leaves');
  assert.equal(c1.isPrimary, true, 'newly slotted sender becomes primary');
  b1.aboutToDisappear();
  c1.aboutToDisappear();
});

test('SenderAnimatedLayer visibleCallback rejects stale false while accepting visible=true after sender change, and AvatarFrameView honors primary promotion', async () => {
  let gateCb = null;
  const ctx = vm.createContext({
    senderChannelKey: (id, user) => `${id}:${user}`,
    senderAnimationFor: () => '/avatar.mp4',
    subscribeSenderAnimation: () => noop,
    requestSenderAnimation: noop,
    subscribeChatAnimationGate: cb => { gateCb = cb; cb(false); return noop; },
    subscribeSenderAnimationPark: cb => { cb(false); return noop; },
    markSenderAnimationBroken: noop,
    chatEnv: { animatedAvatar: true, powerSaving: false, screenHeightVp: 1000, keyboardHeightVp: 0, appIsForeground: true },
    logW: noop,
    setTimeout,
    clearTimeout,
    DrawnImageReceiver: class { setPixels() {} bind() {} },
    trimAvatarFrames: noop,
    stickerFrameClock: { subscribe: () => noop },
    alphaClipFps: () => 24,
    alphaPlayableIndex: () => 0,
    acquireAvatarFrames: async () => ({ ready: Promise.resolve(null), release: noop }),
    subscribeSharedAvatarVideo: () => null
  });
  const layerSrc = source('util/animationSlotPool') + '\n' +
    source('pages/chat/SenderAnimatedLayer')
      .replace(/\bexport struct SenderAnimatedLayer\b/, 'class SenderAnimatedLayer')
      .replace(/@(?:ComponentV2|Param|Local|Computed|Monitor\([^)]*\))\s*/g, '')
      .replace(/\bbuild\s*\(\)\s*\{[\s\S]*\}\s*\}\s*$/, '}');
  const Layer = vm.runInContext(transpile(layerSrc + '\n;SenderAnimatedLayer'), ctx);
  const inst = new Layer();
  inst.senderId = 1;
  inst.senderIsUser = true;
  inst.visible = true;
  inst.getUIContext = () => ({ px2vp: n => n, getComponentUtils: () => ({ getRectangleById: () => ({ size: { height: 38 }, windowOffset: { y: 300 } }) }) });
  inst.aboutToAppear();
  const oldVisCb = inst.visibleCallback();
  inst.visible = false;
  inst.evaluate();
  assert.equal(inst.holding, false);
  inst.senderId = 2;
  inst.onSenderChanged();
  // A visible=true delivery from an older callback must still restore visibility when attached.
  oldVisCb(true, 1.0);
  assert.equal(inst.visible, true);
  assert.equal(inst.holding, true);
  // Stale visible=false from an older epoch/sender must still be rejected.
  inst.senderId = 3;
  inst.onSenderChanged();
  oldVisCb(false, 0);
  assert.equal(inst.visible, true);
  inst.aboutToDisappear();
  assert.ok(gateCb !== null);

  const frameSrc = source('pages/common/AvatarFrameView')
    .replace(/\bexport struct AvatarFrameView\b/, 'class AvatarFrameView')
    .replace(/@(?:ComponentV2|Param|Local|Computed|Monitor\([^)]*\))\s*/g, '')
    .replace(/\bbuild\s*\(\)\s*\{[\s\S]*\}\s*\}\s*$/, '}');
  const FrameView = vm.runInContext(transpile(frameSrc + '\n;AvatarFrameView'), ctx);
  const fv = new FrameView();
  fv.videoPath = '/avatar.mp4';
  fv.avatarSize = 38;
  fv.allowVideoFallback = false;
  fv.getUIContext = () => ({ vp2px: n => n * 3 });
  fv.aboutToAppear();
  for (let i = 0; i < 6; i++) { await Promise.resolve(); }
  assert.equal(fv.fallback, false, 'non-primary frame view stays static when framesUnavailable');
  assert.equal(fv.framesUnavailable, true);
  fv.allowVideoFallback = true;
  fv.onFallbackPolicyChanged();
  assert.equal(fv.fallback, true, 'promoted primary frame view immediately enables video fallback');
  fv.aboutToDisappear();
});

test('two AvatarFrameView instances for the same videoPath both animate via shared stream without AvLoopVideo fallback', async () => {
  const subs = [];
  const sentFrames = [];
  let driverStarts = 0;
  let unsubCount = 0;
  const ctx = vm.createContext({
    ImageFit: { Cover: 2 },
    chatEnv: { animatedAvatar: true, powerSaving: false, screenHeightVp: 1000, keyboardHeightVp: 0, appIsForeground: true },
    DrawnImageReceiver: class {
      bind() {}
      setPixels(pm, w, h) { this.last = { pm, w, h }; sentFrames.push({ pm, w, h }); }
    },
    trimAvatarFrames: noop,
    stickerFrameClock: { subscribe: () => noop },
    alphaClipFps: () => 24,
    alphaPlayableIndex: () => 0,
    acquireAvatarFrames: async () => ({ ready: Promise.resolve(null), release: noop }),
    subscribeSharedAvatarVideo: (path, _maxSide, subscriber) => {
      if (subs.length === 0) { driverStarts++; }
      const rec = { path, subscriber, paused: subscriber.paused, unsubbed: false };
      subs.push(rec);
      return {
        setPaused: p => { rec.paused = p; },
        unsubscribe: () => { rec.unsubbed = true; unsubCount++; }
      };
    }
  });
  const frameSrc = source('pages/common/AvatarFrameView')
    .replace(/\bexport struct AvatarFrameView\b/, 'class AvatarFrameView')
    .replace(/@(?:ComponentV2|Param|Local|Computed|Monitor\([^)]*\))\s*/g, '')
    .replace(/\bbuild\s*\(\)\s*\{[\s\S]*\}\s*\}\s*$/, '}');
  const FrameView = vm.runInContext(transpile(frameSrc + '\n;AvatarFrameView'), ctx);
  let w1 = 0, w2 = 0;
  const makeView = (allowVideoFallback, onWorking) => {
    const v = new FrameView();
    v.videoPath = '/shared.mp4';
    v.avatarSize = 38;
    v.allowVideoFallback = allowVideoFallback;
    v.onWorking = onWorking;
    v.getUIContext = () => ({ vp2px: n => n * 3 });
    return v;
  };
  const v1 = makeView(true, () => { w1++; });
  const v2 = makeView(false, () => { w2++; });
  v1.aboutToAppear();
  v2.aboutToAppear();
  for (let i = 0; i < 6; i++) { await Promise.resolve(); }
  assert.equal(driverStarts, 1);
  assert.equal(subs.length, 2);
  const frameObj = { tag: 'pm1' };
  for (const s of subs) {
    s.subscriber.onFrame(frameObj, 114, 114);
    s.subscriber.onWorking();
  }
  assert.equal(w1, 1, 'primary view reports working via shared stream');
  assert.equal(w2, 1, 'secondary view also reports working via shared stream');
  assert.equal(v1.fallback, false, 'primary stays on shared stream, no AvLoopVideo');
  assert.equal(v2.fallback, false, 'secondary stays on shared stream, no AvLoopVideo');
  const delivered = sentFrames.filter(x => x.pm !== undefined);
  assert.equal(delivered.length, 2);
  assert.equal(delivered[0].pm, frameObj);
  assert.equal(delivered[1].pm, frameObj);
  v1.paused = true;
  v1.onPlaybackChanged();
  assert.equal(subs[0].paused, true);
  assert.equal(subs[1].paused, false);
  v1.paused = false;
  v1.onPlaybackChanged();
  assert.equal(subs[0].paused, false);
  v1.aboutToDisappear();
  v2.aboutToDisappear();
  assert.equal(unsubCount, 2);
});

test('SenderAnimatedLayer animates top-most and bottom-most visible avatars while releasing occluded ones behind bars', () => {
  const ctx = vm.createContext({
    senderChannelKey: (id, user) => `${id}:${user}`,
    senderAnimationFor: () => '/avatar.mp4',
    subscribeSenderAnimation: () => noop,
    requestSenderAnimation: noop,
    subscribeChatAnimationGate: cb => { cb(false); return noop; },
    subscribeSenderAnimationPark: cb => { cb(false); return noop; },
    markSenderAnimationBroken: noop,
    AppStorage: {
      get: k => (k === 'topSafeHeight' ? 39 : (k === 'bottomSafeHeight' ? 28 : undefined))
    },
    chatEnv: { animatedAvatar: true, powerSaving: false, screenHeightVp: 809, keyboardHeightVp: 0 },
    logW: noop,
    setTimeout,
    clearTimeout
  });
  const src = source('util/animationSlotPool') + '\n' +
    source('pages/chat/SenderAnimatedLayer')
      .replace(/\bexport struct SenderAnimatedLayer\b/, 'class SenderAnimatedLayer')
      .replace(/@(?:ComponentV2|Param|Local|Computed|Monitor\([^)]*\))\s*/g, '')
      .replace(/\bbuild\s*\(\)\s*\{[\s\S]*\}\s*\}\s*$/, '}');
  const Layer = vm.runInContext(transpile(src + '\n;SenderAnimatedLayer'), ctx);
  const make = (senderId, y) => {
    const inst = new Layer();
    inst.senderId = senderId;
    inst.senderIsUser = true;
    inst.visible = true;
    inst.getUIContext = () => ({
      px2vp: n => n,
      getComponentUtils: () => ({
        getRectangleById: () => ({ size: { height: 38 }, windowOffset: { y } })
      })
    });
    return inst;
  };
  const topVisible = make(1, 97);       // center = 116 >= 39 + 50 (89)
  const midSame = make(2, 260);         // center = 279 in safe range
  const bottomVisible = make(2, 706);   // center = 725 <= 809 - (round(28 * 0.95) + 46) (736)
  const topOccluded = make(3, 47);      // center = 66 < 89
  const bottomOccluded = make(4, 740);  // center = 759 > 736
  topVisible.aboutToAppear();
  midSame.aboutToAppear();
  bottomVisible.aboutToAppear();
  topOccluded.aboutToAppear();
  bottomOccluded.aboutToAppear();
  assert.equal(topVisible.holding, true, 'top-most visible avatar right below ChatHeader animates');
  assert.equal(midSame.holding, true, 'middle avatar holds second distinct slot');
  assert.equal(bottomVisible.holding, true, 'bottom-most visible avatar shares slot with middle same-sender avatar');
  assert.equal(topOccluded.holding, false, 'avatar occluded behind ChatHeader releases slot');
  assert.equal(bottomOccluded.holding, false, 'avatar occluded behind ChatComposerInput releases slot');
  topVisible.aboutToDisappear();
  midSame.aboutToDisappear();
  bottomVisible.aboutToDisappear();
  topOccluded.aboutToDisappear();
  bottomOccluded.aboutToDisappear();
});
