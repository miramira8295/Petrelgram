import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';
const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const base = 'entry/src/main/ets/';
const timers = new Map(); let timerId = 0;
const ctx = vm.createContext({
  setTimeout: fn => { timers.set(++timerId, fn); return timerId; },
  clearTimeout: id => timers.delete(id)
});
function run(code) { vm.runInContext(ts.transpileModule(code, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText, ctx); }
function load(path, names) {
  const code = fs.readFileSync(base + path, 'utf8').replace(/^import\s[\s\S]*?;\r?\n/gm, '').replace(/\bexport /g, '');
  run(code + names.map(n => `\nglobalThis.${n}=${n};`).join(''));
}
function method(path, cls, name) {
  const ast = ts.createSourceFile(path, fs.readFileSync(base + path, 'utf8'), ts.ScriptTarget.Latest, true);
  return ast.statements.find(n => ts.isClassDeclaration(n) && n.name.text === cls).members
    .find(n => ts.isMethodDeclaration(n) && n.name.getText(ast) === name).getText(ast);
}
const flush = async () => { for (let i = 0; i < 8; i++) await Promise.resolve(); };
const tick = async () => { const pending = [...timers.values()]; timers.clear(); pending.forEach(fn => fn()); await flush(); };
load('util/messageTopicScope.ets', ['messageOutsideTopicScope']);
load('store/ScopedUnreadState.ets', ['ScopedUnreadState']);
load('util/viewReceiptQueue.ets', ['ViewReceiptQueue']);

function scope(thread=40, forum=0, direct=0) {
  const pending=[], events=new Map(), values=[];
  const host={send:req=>new Promise((resolve,reject)=>pending.push({req,resolve,reject})),
    onUpdate:(type,fn)=>{events.set(type,fn);return()=>events.delete(type);}};
  const state=new ctx.ScopedUnreadState(host, -100, thread, forum, direct);
  state.subscribe(n=>values.push(n)); state.open();
  return {state,pending,events,values};
}
const threadResult=(n,last=90)=>({chat_id:-100,message_thread_id:40,unread_message_count:n,reply_info:{last_message_id:last}});
const s=scope(); assert.equal(s.pending[0].req['@type'],'getMessageThread');
s.pending.shift().resolve(threadResult(6)); await flush(); assert.deepEqual(s.values,[0,6]);
// Other-thread updates do not query; a burst in the same thread coalesces.
s.events.get('updateNewMessage')({message:{chat_id:-100,message_thread_id:41}});
assert.equal(timers.size,0);
for(let i=0;i<100;i++) s.events.get('updateMessageInteractionInfo')({chat_id:-100,message_id:40});
assert.equal(timers.size,1); await tick(); assert.equal(s.pending.length,1);
const stale=s.pending.shift(); s.state.readConfirmed(90); assert.equal(s.values.at(-1),0);
stale.resolve(threadResult(6)); await flush(); assert.equal(s.values.at(-1),0);
await tick(); s.pending.shift().resolve(threadResult(6)); await flush();
assert.equal(s.values.at(-1),0,'stale server count cannot undo acknowledged full read');
s.events.get('updateNewMessage')({message:{chat_id:-100,message_thread_id:40}});
await tick(); s.pending.shift().resolve(threadResult(1,91)); await flush(); assert.equal(s.values.at(-1),1);
s.state.readConfirmed(91); await tick(); s.pending.shift().reject(new Error('network')); await flush();
assert.equal(timers.size,0,'query failures do not spin'); assert.equal(s.values.at(-1),0);
s.state.close(); assert.equal(s.events.size,0);
const partial=scope(); partial.pending.shift().resolve(threadResult(8)); await flush();
partial.state.readConfirmed(60); await tick(); partial.pending.shift().resolve(threadResult(4)); await flush();
assert.equal(partial.values.at(-1),4,'partial read uses scoped server count'); partial.state.close();
for(const [forum,direct,type,result] of [
 [12,0,'getForumTopic',{info:{chat_id:-100,forum_topic_id:12},unread_count:3,last_message:{id:99}}],
 [0,12,'getDirectMessagesChatTopic',{chat_id:-100,id:12,unread_count:3,last_message:{id:99}}]
]) {
 const t=scope(0,forum,direct); assert.equal(t.pending[0].req['@type'],type);
 t.pending.shift().resolve(result); await flush(); assert.equal(t.values.at(-1),3);
 t.state.readConfirmed(99); assert.equal(t.values.at(-1),0); t.state.close();
}
const closed=scope(); closed.state.close(); closed.pending.shift().resolve(threadResult(20)); await flush();
assert.deepEqual(closed.values,[0]); assert.equal(timers.size,0);

const pending=[], confirmed=[]; let failures=0;
const q=new ctx.ViewReceiptQueue({send:id=>new Promise((resolve,reject)=>pending.push({id,resolve,reject})),
 confirmed:id=>confirmed.push(id),failed:()=>failures++});
q.mark(50); for(let i=51;i<=100;i++)q.mark(i);
assert.equal(pending.length,1,'only one in-flight receipt');
pending.shift().reject(new Error('network')); await flush(); assert.deepEqual(confirmed,[]);
await tick(); assert.equal(pending[0].id,100,'retry coalesces latest visible ID');
pending.shift().reject(new Error('network')); await flush(); assert.equal(timers.size,0);
q.mark(100); assert.equal(pending.length,1,'same visible ID retries after exhaustion');
pending.shift().resolve(); await flush(); assert.deepEqual(confirmed,[100]); q.mark(80); assert.equal(pending.length,0);
q.mark(110); q.mark(120); pending.shift().resolve(); await flush(); assert.equal(pending[0].id,120);
q.close(); pending.shift().resolve(); await flush(); assert.deepEqual(confirmed,[100,110]); assert.equal(failures,2);
// Exercise real MessageStore wiring: failed -> same target -> successful,
// with typed source preserved and only success advancing viewedUpTo.
Object.assign(ctx,{drawnStageMetrics:{begin(){},end(){}},DrawnStage:{ReadViewed:0},logE(){}});
run(`class StoreProbe { ${method('store/MessageStore.ets','MessageStore','markViewed')} } globalThis.StoreProbe=StoreProbe;`);
const store=new ctx.StoreProbe(), requests=[], read=[];
Object.assign(store,{viewedUpTo:0,liveReadInboxId:0,viewReceiptQueue:null,chatId:-100,
 clearManualUnreadFlag(){},syncPinnedUnread(){},viewSource:()=>({'@type':'messageSourceMessageThreadHistory'}),
 scopedUnread:{readConfirmed:id=>read.push(id)},client:{send:req=>new Promise((resolve,reject)=>requests.push({req,resolve,reject}))}});
store.markViewed(80); assert.equal(requests[0].req.source['@type'],'messageSourceMessageThreadHistory');
requests.shift().reject(new Error('timeout')); await flush(); assert.equal(store.viewedUpTo,0);
await tick(); requests.shift().resolve({}); await flush(); assert.equal(store.viewedUpTo,80); assert.deepEqual(read,[80]);
store.viewReceiptQueue.close();
store.closed=true; store.viewReceiptQueue=null; store.markViewed(100);
assert.equal(requests.length,0,'late visible callbacks cannot restart a closed store');
// Exercise real header refresh: the parent group's 999 must never overwrite
// a thread/forum/direct badge; the ordinary chat must still receive it.
const badge=[];
ctx.getChatStore=()=>({entryOf:()=>({title:'group',avatarPath:'',kind:'supergroup',background:null,unreadCount:999})});
run(`class HeaderProbe { ${method('pages/chat/HeaderIdentitySession.ets','HeaderIdentitySession','refresh')} } globalThis.HeaderProbe=HeaderProbe;`);
for(const ids of [[40,0,0],[0,12,0],[0,0,12],[0,0,0]]) {
 const h=new ctx.HeaderProbe(); Object.assign(h,{identityResolved:true,chatHeaderTitleNow:t=>t,
  host:{chatId:()=>-100,threadRootId:()=>ids[0],forumTopicId:()=>ids[1],directMessagesTopicId:()=>ids[2],
   onUnreadCount:n=>badge.push(n),onLiveEntry(){}}}); h.refresh();
}
assert.deepEqual(badge,[999]); assert.equal(timers.size,0);

// ── Issue #255 TDLib forum-topic unread sync & anti-loop regressions ──
// 1. ScopedUnreadState: TDLib emits updateForumTopic synchronously BEFORE
//    resolving getForumTopic. That self-echo must NOT discard the response
//    or loop forever.
{
  const f = scope(0, 12, 0);
  assert.equal(f.pending.length, 1);
  // TDLib's on_get_forum_topic_impl fires updateForumTopic before promise resolution
  f.events.get('updateForumTopic')({
    chat_id: -100, forum_topic_id: 12, is_pinned: false,
    last_read_inbox_message_id: 50
  });
  f.pending.shift().resolve({
    info: { chat_id: -100, forum_topic_id: 12 },
    unread_count: 4, last_message: { id: 99 }, last_read_inbox_message_id: 50
  });
  await flush();
  assert.equal(f.values.at(-1), 4, 'echo updateForumTopic during in-flight getForumTopic must not drop result');
  assert.equal(timers.size, 0, 'no self-triggered re-query loop after getForumTopic echo');
  // Another updateForumTopic advancing read watermark past last_message immediately clears to 0 without extra RPC
  f.events.get('updateForumTopic')({
    chat_id: -100, forum_topic_id: 12, is_pinned: false,
    last_read_inbox_message_id: 99
  });
  await flush();
  assert.equal(f.values.at(-1), 0, 'updateForumTopic covering last_message clears badge immediately');
  assert.equal(timers.size, 0, 'full read via updateForumTopic needs no extra getForumTopic');
  f.state.close();
}

// 2. ViewReceiptQueue.close(): flushes a pending newer wanted id while an earlier
//    receipt is still in-flight (quick scroll to bottom + immediate Back).
{
  const sent = [];
  const q2 = new ctx.ViewReceiptQueue({
    send: id => new Promise(resolve => sent.push({ id, resolve })),
    confirmed: () => {},
    failed: () => {}
  });
  q2.mark(200);
  q2.mark(250);
  assert.equal(sent.length, 1);
  assert.equal(sent[0].id, 200);
  q2.close();
  assert.equal(sent.length, 2, 'close() must flush newer un-dispatched read watermark');
  assert.equal(sent[1].id, 250);
}

// 3. ForumTopicsStore: real TDLib updateForumTopic (no unread_count), instant
//    local watermark sync (split-pane / topic bar), stale getForumTopics server
//    race protection, partial-read single follow-up without looping, and
//    updateNewMessage live topic refresh.
{
  load('util/viewMessageSource.ets', ['SOURCE_CHAT_HISTORY']);
  load('util/forumReadWatermark.ets', [
    'knownForumTopicRead', 'noteForumTopicRead', 'subscribeForumTopicRead',
    'claimForumChatHistorySync', 'rollbackForumChatHistorySync', 'clearForumReadWatermarks'
  ]);
  ctx.lastMessageSendStateFrom = () => 'none';
  ctx.refreshOutboxSendState = s => s || 'none';
  ctx.logE = () => {};
  load('util/forumTopicModel.ets', [
    'effectiveTopicUnread', 'topicIdOfMessage', 'parseForumTopic', 'sortTopicRows',
    'applyTopicInfoUpdate', 'applyTopicUpdate', 'reconcileTopicRowWithReadWatermark',
    'applyLocalTopicRead', 'replaceForumTopicRow', 'applyTopicCustomEmoji',
    'decideForumParentUnread', 'forumTopicsHasMore'
  ]);
  ctx.getChatStore = () => ({ senderNameOf: () => 'Alice', entryOf: () => undefined, calibrateForumUnread: () => {} });
  ctx.formatPreview = m => (m && m.text) || '';
  ctx.previewThumbOf = () => '';
  ctx.str = k => k;
  load('store/ForumTopicsStore.ets', ['ForumTopicsStore', 'clearTopicCustomEmojiCache']);
  ctx.clearForumReadWatermarks();
  ctx.clearTopicCustomEmojiCache();

  const reqs = [];
  const ev = new Map();
  const fakeClient = {
    send: req => new Promise((resolve, reject) => reqs.push({ req, resolve, reject })),
    onUpdate: (type, fn) => {
      const list = ev.get(type) || [];
      list.push(fn);
      ev.set(type, list);
      return () => {
        const cur = ev.get(type) || [];
        ev.set(type, cur.filter(x => x !== fn));
      };
    }
  };
  const emit = (type, payload) => { for (const fn of (ev.get(type) || [])) fn(payload); };
  const makeTopic = (id, unread, lastId, readInbox, text = 'msg') => ({
    info: { chat_id: -500, forum_topic_id: id, name: `Topic ${id}`, icon: { color: 0x6FB9F0 }, is_general: false, is_closed: false },
    is_pinned: false,
    unread_count: unread,
    last_read_inbox_message_id: readInbox,
    last_read_outbox_message_id: 0,
    last_message: { id: lastId, date: 1700000000, text }
  });

  const tsStore = new ctx.ForumTopicsStore(fakeClient);
  tsStore.open(-500);
  assert.equal(reqs.length, 1);
  assert.equal(reqs[0].req['@type'], 'getForumTopics');
  // TDLib echoes updateForumTopic for each returned topic before resolving getForumTopics
  emit('updateForumTopic', { chat_id: -500, forum_topic_id: 10, is_pinned: false, last_read_inbox_message_id: 50 });
  emit('updateForumTopic', { chat_id: -500, forum_topic_id: 20, is_pinned: false, last_read_inbox_message_id: 10 });
  reqs.shift().resolve({
    topics: [makeTopic(10, 5, 100, 50), makeTopic(20, 8, 200, 10)]
  });
  await flush();
  assert.equal(tsStore.getRows().find(r => r.threadId === 10).unreadCount, 5);
  assert.equal(tsStore.getRows().find(r => r.threadId === 20).unreadCount, 8);
  assert.equal(timers.size, 0, 'initial getForumTopics echo must not schedule refresh timers');

  // Split-pane / live read: MessageStore confirms viewMessages up to 100 for topic 10
  ctx.noteForumTopicRead(-500, 10, 100);
  assert.equal(tsStore.getRows().find(r => r.threadId === 10).unreadCount, 0,
    'reading topic 10 to its last message immediately clears unread badge in list');
  assert.equal(timers.size, 0, 'full read needs no extra getForumTopic RPC');

  // Race: user returns to list and reload() sends getForumTopics BEFORE server finishes readDiscussion
  tsStore.reload();
  assert.equal(reqs.length, 1);
  reqs.shift().resolve({
    topics: [makeTopic(10, 5, 100, 50), makeTopic(20, 8, 200, 10)]
  });
  await flush();
  assert.equal(tsStore.getRows().find(r => r.threadId === 10).unreadCount, 0,
    'stale getForumTopics response cannot resurrect cleared unread count');

  // TDLib updateForumTopic with NO unread_count field (real td_api.tl shape) for partial read on topic 20
  emit('updateForumTopic', { chat_id: -500, forum_topic_id: 20, is_pinned: false, last_read_inbox_message_id: 150 });
  assert.equal(timers.size, 1, 'partial read schedules one debounced getForumTopic');
  await tick();
  assert.equal(reqs.length, 1);
  assert.equal(reqs[0].req['@type'], 'getForumTopic');
  assert.equal(reqs[0].req['forum_topic_id'], 20);
  // TDLib echoes updateForumTopic while getForumTopic is in-flight
  emit('updateForumTopic', { chat_id: -500, forum_topic_id: 20, is_pinned: false, last_read_inbox_message_id: 150 });
  reqs.shift().resolve(makeTopic(20, 3, 200, 150));
  await flush();
  assert.equal(tsStore.getRows().find(r => r.threadId === 20).unreadCount, 3,
    'partial read updates to exact remaining unread count');
  assert.equal(timers.size, 0, 'getForumTopic self-echo must not loop');

  // Real-time incoming message in topic 10 refreshes topic 10 count & preview
  emit('updateNewMessage', {
    message: { chat_id: -500, id: 101, topic_id: { '@type': 'messageTopicForum', forum_topic_id: 10 } }
  });
  assert.equal(timers.size, 1, 'updateNewMessage schedules debounced topic refresh');
  await tick();
  assert.equal(reqs.length, 1);
  assert.equal(reqs[0].req['@type'], 'getForumTopic');
  reqs.shift().resolve(makeTopic(10, 1, 101, 100, 'new msg'));
  await flush();
  assert.equal(tsStore.getRows().find(r => r.threadId === 10).unreadCount, 1);
  assert.equal(tsStore.getRows().find(r => r.threadId === 10).lastMessageText, 'new msg');

  // MessageStore.onForumTopic anti-loop check
  run(`class ForumMsgProbe {
    ${method('store/MessageStore.ets','MessageStore','resolveForumTopic')}
    ${method('store/MessageStore.ets','MessageStore','onForumTopic')}
    ${method('store/MessageStore.ets','MessageStore','applyForumTopic')}
  } globalThis.ForumMsgProbe = ForumMsgProbe;`);
  const fReqs = [];
  const fm = new ctx.ForumMsgProbe();
  Object.assign(fm, {
    chatId: -500, forumTopicId: 20, forumTopicResolving: false, closed: false,
    lastReadInboxId: 150, lastReadOutboxId: 0, liveReadInboxId: 150, liveUnreadCount: 3, readStateKnown: false,
    chatLastMessageId: 200, unreadCount: 3,
    pendingLastMessage: null,
    syncTailFromChatLast() {}, notifySoon() {}, startInitialLoad() {}, flushInitial() {}, syncPinnedUnread() {},
    client: { send: req => new Promise(resolve => fReqs.push({ req, resolve })) }
  });
  fm.resolveForumTopic(false);
  assert.equal(fReqs.length, 1);
  // TDLib echoes updateForumTopic during in-flight getForumTopic
  fm.onForumTopic({ chat_id: -500, forum_topic_id: 20, last_read_inbox_message_id: 150, last_read_outbox_message_id: 0 });
  assert.equal(fReqs.length, 1, 'MessageStore.onForumTopic must not start recursive getForumTopic');
  fReqs.shift().resolve(makeTopic(20, 3, 200, 150));
  await flush();
  // Full read via updateForumTopic clears unreadCount locally without extra RPC
  fm.onForumTopic({ chat_id: -500, forum_topic_id: 20, last_read_inbox_message_id: 200, last_read_outbox_message_id: 0 });
  assert.equal(fm.unreadCount, 0);
  assert.equal(fReqs.length, 0, 'full read in MessageStore.onForumTopic needs no extra getForumTopic');

  tsStore.close();
  ctx.clearForumReadWatermarks();

  // Part A + Part B end-to-end: partial unread calibration + all-topics-read single viewMessages sync + retry on failure
  {
    const syncReqs = [];
    const syncEv = new Map();
    const calibratedCalls = [];
    let parentEntry = {
      rawUnreadCount: 175, unreadCount: 175, lastMessageId: 200, lastReadInboxId: 10
    };
    ctx.getChatStore = () => ({
      senderNameOf: () => 'Alice',
      entryOf: cid => (cid === -600 ? parentEntry : undefined),
      calibrateForumUnread: (cid, count) => calibratedCalls.push({ cid, count })
    });
    const syncClient = {
      send: req => new Promise((resolve, reject) => syncReqs.push({ req, resolve, reject })),
      onUpdate: (type, fn) => {
        const list = syncEv.get(type) || [];
        list.push(fn);
        syncEv.set(type, list);
        return () => {
          const cur = syncEv.get(type) || [];
          syncEv.set(type, cur.filter(x => x !== fn));
        };
      }
    };
    const makeForumTopic = (id, unread, lastId, readInbox) => ({
      info: { chat_id: -600, forum_topic_id: id, name: `T${id}`, icon: { color: 0x6FB9F0 }, is_general: false, is_closed: false },
      is_pinned: false,
      unread_count: unread,
      last_read_inbox_message_id: readInbox,
      last_read_outbox_message_id: 0,
      last_message: { id: lastId, date: 1700000000, text: 'hi' }
    });

    const s1 = new ctx.ForumTopicsStore(syncClient);
    const s2 = new ctx.ForumTopicsStore(syncClient);
    s1.open(-600);
    s2.open(-600);
    assert.equal(syncReqs.length, 2);
    syncReqs.shift().resolve({
      total_count: 2, next_offset_date: 0,
      topics: [makeForumTopic(10, 5, 100, 50), makeForumTopic(20, 8, 200, 10)]
    });
    syncReqs.shift().resolve({
      total_count: 2, next_offset_date: 0,
      topics: [makeForumTopic(10, 5, 100, 50), makeForumTopic(20, 8, 200, 10)]
    });
    await flush();
    assert.deepEqual(calibratedCalls.at(-1), { cid: -600, count: 13 },
      'partial topics load calibrates parent chat unread to sum of topic unread counts');
    assert.equal(syncReqs.length, 0, 'partial unread must not emit chatHistory viewMessages');

    // Reading first topic reduces parent calibrated count to remaining topic sum (8)
    ctx.noteForumTopicRead(-600, 10, 100);
    assert.deepEqual(calibratedCalls.at(-1), { cid: -600, count: 8 });
    assert.equal(syncReqs.length, 0, 'still unread topic must not emit chatHistory viewMessages');

    // Reading last topic clears parent display count to 0 and sends ONE deduped messageSourceChatHistory viewMessages
    ctx.noteForumTopicRead(-600, 20, 200);
    assert.deepEqual(calibratedCalls.at(-1), { cid: -600, count: 0 });
    assert.equal(syncReqs.length, 1, 'concurrent ForumTopicsStore instances send only one deduped viewMessages');
    const syncVm = syncReqs.shift();
    assert.equal(syncVm.req['@type'], 'viewMessages');
    assert.equal(syncVm.req.chat_id, -600);
    assert.equal(syncVm.req.message_ids.length, 1);
    assert.equal(syncVm.req.message_ids[0], 200);
    assert.equal(syncVm.req.source['@type'], 'messageSourceChatHistory');
    assert.equal(syncVm.req.force_read, true);

    // Rejecting viewMessages rolls back dedup claim so next reload retries
    syncVm.reject(new Error('network'));
    await flush();
    s1.reload();
    assert.equal(syncReqs.length, 1);
    syncReqs.shift().resolve({
      total_count: 2, next_offset_date: 0,
      topics: [makeForumTopic(10, 0, 100, 100), makeForumTopic(20, 0, 200, 200)]
    });
    await flush();
    assert.equal(syncReqs.length, 1, 'failed viewMessages rollback retries on next reload');
    assert.equal(syncReqs[0].req['@type'], 'viewMessages');
    syncReqs.shift().resolve({ '@type': 'ok' });
    await flush();

    // Uncovered mega-forum (hasMoreTopics=true & oldestUnpinnedLastMessageId > chatLastReadInboxId) must not clear parent
    s2.close();
    ctx.clearForumReadWatermarks();
    const beforeUncoveredCalls = calibratedCalls.length;
    s1.reload();
    assert.equal(syncReqs.length, 1);
    syncReqs.shift().resolve({
      total_count: 200, next_offset_date: 1700000000,
      topics: [makeForumTopic(10, 0, 100, 100), makeForumTopic(20, 0, 200, 200)]
    });
    await flush();
    assert.equal(calibratedCalls.length, beforeUncoveredCalls,
      'uncovered paginated forum must not overwrite parent chat unread');
    assert.equal(syncReqs.length, 0, 'uncovered paginated forum must not send chatHistory viewMessages');

    s1.close();
    ctx.clearForumReadWatermarks();
  }

  // 3c. Custom emoji icon cache: batched resolve, no flash-to-empty on reload,
  //     and cross-chat cache hydration when switching away and back.
  {
    ctx.clearTopicCustomEmojiCache();
    const emojiReqs = [];
    const emojiClient = {
      send: req => new Promise((resolve, reject) => emojiReqs.push({ req, resolve, reject })),
      onUpdate: () => () => {}
    };
    const makeEmojiTopic = (chatId, topicId, customEmojiId) => ({
      info: {
        chat_id: chatId, forum_topic_id: topicId, name: `Topic ${topicId}`,
        icon: { color: 0x6FB9F0, custom_emoji_id: customEmojiId },
        is_general: false, is_closed: false
      },
      is_pinned: false, unread_count: 0,
      last_read_inbox_message_id: 0, last_read_outbox_message_id: 0,
      last_message: { id: topicId * 10, date: 1700000000, text: 'hi' }
    });
    const makeSticker = (customEmojiId, path, emoji) => ({
      full_type: { custom_emoji_id: customEmojiId },
      emoji,
      thumbnail: {
        format: { '@type': 'thumbnailFormatWebp' },
        file: { id: 1, local: { is_downloading_completed: true, path } }
      }
    });

    const emojiStore = new ctx.ForumTopicsStore(emojiClient);
    let notifyCount = 0;
    emojiStore.subscribe(() => { notifyCount++; });

    emojiStore.open(-501);
    assert.equal(emojiReqs.length, 1);
    assert.equal(emojiReqs[0].req['@type'], 'getForumTopics');
    emojiReqs.shift().resolve({
      topics: [makeEmojiTopic(-501, 1, '1001'), makeEmojiTopic(-501, 2, '1002')]
    });
    await flush();
    assert.equal(emojiReqs.length, 1);
    assert.equal(emojiReqs[0].req['@type'], 'getCustomEmojiStickers');
    const notifiesBeforeStickers = notifyCount;
    emojiReqs.shift().resolve({
      stickers: [
        makeSticker('1001', '/cache/ce_1001.webp', '📣'),
        makeSticker('1002', '/cache/ce_1002.webp', '🤖')
      ]
    });
    await flush();
    assert.equal(notifyCount - notifiesBeforeStickers, 1,
      'batched getCustomEmojiStickers resolution notifies listeners only once');
    assert.equal(emojiStore.getRows().find(r => r.threadId === 1).iconCustomEmojiPath, '/cache/ce_1001.webp');
    assert.equal(emojiStore.getRows().find(r => r.threadId === 1).iconEmoji, '📣');
    assert.equal(emojiStore.getRows().find(r => r.threadId === 2).iconCustomEmojiPath, '/cache/ce_1002.webp');
    assert.equal(emojiStore.getRows().find(r => r.threadId === 2).iconEmoji, '🤖');

    // Reload same chat (drawer close -> reopen): icons must never clear and must not refetch
    let sawEmptyOnReload = false;
    const unsubCheck = emojiStore.subscribe(() => {
      if (emojiStore.getState() === 'ready') {
        for (const r of emojiStore.getRows()) {
          if (r.iconCustomEmojiPath === '') { sawEmptyOnReload = true; }
        }
      }
    });
    emojiStore.reload();
    assert.equal(emojiReqs.length, 1);
    assert.equal(emojiReqs[0].req['@type'], 'getForumTopics');
    emojiReqs.shift().resolve({
      topics: [makeEmojiTopic(-501, 1, '1001'), makeEmojiTopic(-501, 2, '1002')]
    });
    await flush();
    unsubCheck();
    assert.equal(sawEmptyOnReload, false, 'reload must keep cached custom emoji paths synchronously');
    assert.equal(emojiReqs.length, 0, 'reload with all cached paths must not refetch getCustomEmojiStickers');

    // Switch to another chat and back: module-level cache hydrates synchronously without refetch
    emojiStore.open(-502);
    emojiReqs.shift().resolve({ topics: [] });
    await flush();
    emojiStore.open(-501);
    let sawEmptyOnSwitchBack = false;
    const unsubSwitch = emojiStore.subscribe(() => {
      if (emojiStore.getState() === 'ready') {
        for (const r of emojiStore.getRows()) {
          if (r.iconCustomEmojiPath === '') { sawEmptyOnSwitchBack = true; }
        }
      }
    });
    emojiReqs.shift().resolve({
      topics: [makeEmojiTopic(-501, 1, '1001'), makeEmojiTopic(-501, 2, '1002')]
    });
    await flush();
    unsubSwitch();
    assert.equal(sawEmptyOnSwitchBack, false, 'switch back must hydrate custom emoji paths from module cache');
    assert.equal(emojiReqs.length, 0, 'switch back with cached paths must not refetch getCustomEmojiStickers');
    assert.equal(emojiStore.getRows().find(r => r.threadId === 1).iconCustomEmojiPath, '/cache/ce_1001.webp');
    assert.equal(emojiStore.getRows().find(r => r.threadId === 2).iconCustomEmojiPath, '/cache/ce_1002.webp');

    // Runtime cache clear while drawer stays open: immediately strips stale
    // paths and refetches getCustomEmojiStickers even without calling reload().
    ctx.clearTopicCustomEmojiCache();
    assert.equal(emojiStore.getRows().find(r => r.threadId === 1).iconCustomEmojiPath, '',
      'live store must immediately strip stale icon path on cache clear');
    assert.equal(emojiReqs.length, 1, 'live store must immediately refetch getCustomEmojiStickers on cache clear');
    assert.equal(emojiReqs[0].req['@type'], 'getCustomEmojiStickers');
    emojiReqs.shift().resolve({
      stickers: [
        makeSticker('1001', '/cache/ce_1001_v2.webp', '📣'),
        makeSticker('1002', '/cache/ce_1002_v2.webp', '🤖')
      ]
    });
    await flush();
    assert.equal(emojiStore.getRows().find(r => r.threadId === 1).iconCustomEmojiPath, '/cache/ce_1001_v2.webp');
    assert.equal(emojiStore.getRows().find(r => r.threadId === 2).iconCustomEmojiPath, '/cache/ce_1002_v2.webp');

    // After close(), clearing cache again must not trigger any requests on closed store.
    emojiStore.close();
    ctx.clearTopicCustomEmojiCache();
    assert.equal(emojiReqs.length, 0, 'closed store must unregister emoji cache clear listener');
  }
}

// 4. DirectMessagesTopicStore: monotonic read watermark & phantom unread clamping
{
  ctx.compareOrderDesc = (a, b) => Number(b) - Number(a);
  ctx.computeInitials = s => (s || '?').slice(0, 1);
  load('store/DirectMessagesTopicStore.ets', ['DirectMessagesTopicStore']);
  const dmReqs = [];
  const dmEv = new Map();
  const dmClient = {
    send: req => new Promise((resolve, reject) => dmReqs.push({ req, resolve, reject })),
    onUpdate: (type, fn) => {
      dmEv.set(type, fn);
      return () => dmEv.delete(type);
    }
  };
  let latestRows = [];
  const dm = new ctx.DirectMessagesTopicStore(dmClient);
  dm.subscribe(rows => { latestRows = rows; });
  dm.open(-700);
  dmEv.get('updateDirectMessagesChatTopic')({
    topic: {
      chat_id: -700, id: 9, order: '100',
      sender_id: { '@type': 'messageSenderUser', user_id: 42 },
      unread_count: 1, last_read_inbox_message_id: 500,
      last_message: { id: 500, date: 1700000000, text: 'hi' }
    }
  });
  assert.equal(latestRows.length, 1);
  assert.equal(latestRows[0].unreadCount, 0, 'DM topic with last_read_inbox >= last_message clamps unread to 0');
  // Stale follow-up response with lower last_read_inbox cannot regress watermark
  dmEv.get('updateDirectMessagesChatTopic')({
    topic: {
      chat_id: -700, id: 9, order: '100',
      sender_id: { '@type': 'messageSenderUser', user_id: 42 },
      unread_count: 2, last_read_inbox_message_id: 400,
      last_message: { id: 500, date: 1700000000, text: 'hi' }
    }
  });
  assert.equal(latestRows[0].unreadCount, 0, 'DM topic monotonic watermark resists stale server response');

  // Verify structured media preview extraction (no emoji reverse-inference)
  dmEv.get('updateDirectMessagesChatTopic')({
    topic: {
      chat_id: -700, id: 10, order: '90',
      sender_id: { '@type': 'messageSenderUser', user_id: 43 },
      unread_count: 1, last_read_inbox_message_id: 0,
      last_message: { id: 600, date: 1700000010, content: { '@type': 'messagePhoto', caption: { text: 'Sea' } } }
    }
  });
  dmEv.get('updateDirectMessagesChatTopic')({
    topic: {
      chat_id: -700, id: 11, order: '80',
      sender_id: { '@type': 'messageSenderUser', user_id: 44 },
      unread_count: 0, last_read_inbox_message_id: 0,
      last_message: { id: 601, date: 1700000020, content: { '@type': 'messageDocument', document: { file_name: 'brief.pdf' } } }
    }
  });
  const photoRow = latestRows.find(r => r.id === 10);
  const fileRow = latestRows.find(r => r.id === 11);
  assert.equal(photoRow.lastMessageMediaKind, 'photo');
  assert.equal(photoRow.lastMessageText, 'Sea');
  assert.equal(fileRow.lastMessageMediaKind, 'file');
  assert.equal(fileRow.lastMessageText, 'brief.pdf');

  // Verify pagination meta: loadingMore, loadMoreError (retains rows), retry clears error, 404 => allLoaded
  let latestMeta = null;
  let latestState = '';
  const unsubMeta = dm.subscribe((rows, st, meta) => {
    latestRows = rows;
    latestState = st;
    latestMeta = meta;
  });
  const flushDm = async () => { for (let i = 0; i < 4; i++) await Promise.resolve(); };
  const takeLoadReq = () => {
    const idx = dmReqs.findIndex(item => item.req['@type'] === 'loadDirectMessagesChatTopics');
    assert.ok(idx >= 0, 'expected loadDirectMessagesChatTopics request');
    return dmReqs.splice(idx, 1)[0];
  };
  // Resolve initial open loadMore
  takeLoadReq().resolve({});
  await flushDm();
  assert.equal(latestState, 'ready');
  assert.equal(latestMeta.loadingMore, false);
  assert.equal(latestMeta.allLoaded, false);
  assert.equal(latestMeta.loadMoreError, false);

  // Trigger second page and fail with 500 -> keeps rows and sets loadMoreError=true
  dm.loadMore();
  assert.equal(latestMeta.loadingMore, true);
  takeLoadReq().reject({ code: 500, message: 'network' });
  await flushDm();
  assert.equal(latestState, 'ready');
  assert.equal(latestMeta.loadingMore, false);
  assert.equal(latestMeta.loadMoreError, true);
  assert.equal(latestRows.length, 3, 'loadMore failure must retain existing rows');

  // Retry second page and hit 404 -> clears loadMoreError and marks allLoaded=true
  dm.loadMore();
  assert.equal(latestMeta.loadMoreError, false);
  takeLoadReq().reject({ code: 404, message: 'not found' });
  await flushDm();
  assert.equal(latestMeta.allLoaded, true);
  assert.equal(latestMeta.loadMoreError, false);

  // Verify refreshVisible deduplicates and caps at 12 topics
  dmReqs.length = 0;
  dm.refreshVisible(9, [9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22]);
  assert.equal(dmReqs.length, 12, 'refreshVisible must cap at 12 unique topics');
  assert.equal(dmReqs[0].req['@type'], 'getDirectMessagesChatTopic');
  assert.equal(dmReqs[0].req['topic_id'], 9);
  unsubMeta();
  dm.close();
}

console.log('scoped unread: PASS (scope isolation, live/partial/full reads, stale replies, burst coalescing, bounded retry, closure flush, TDLib forum echo anti-loop, ForumTopicsStore watermark sync, DM topic clamping, real store/header wiring)');
