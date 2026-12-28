import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const root = 'entry/src/main/ets/';
const step = 1048576;
const noop = () => {};
const mid = (n) => n * step;

function makeRawMsg(n, extra = {}) {
  return {
    '@type': 'message',
    id: mid(n),
    chat_id: -10077,
    is_outgoing: false,
    date: 1700000000 + n,
    sender_id: { '@type': 'messageSenderUser', user_id: 501 },
    content: { '@type': 'messageText', text: { text: `msg ${n}` } },
    ...extra
  };
}

function makeEntry(n, extra = {}) {
  return {
    id: mid(n),
    rowId: mid(n),
    chatId: -10077,
    senderId: 501,
    senderIsUser: true,
    senderName: 'Alice',
    isOutgoing: false,
    contentType: 'text',
    text: `msg ${n}`,
    placeholderLabel: '',
    sendState: 'sent',
    replyToMessageId: 0,
    replySenderName: '',
    replyText: '',
    replyThumbPath: '',
    replyThumbSticker: false,
    replyDiceLayers: [],
    photoFileId: 0,
    photoPath: '',
    photoFullFileId: 0,
    photoFullPath: '',
    photoWidth: 0,
    photoHeight: 0,
    videoFileId: 0,
    videoPath: '',
    videoDuration: 0,
    videoFileName: '',
    stickerFileId: 0,
    stickerPath: '',
    audioTitle: '',
    audioPerformer: '',
    isAnimation: false,
    pollQuestion: '',
    contactFirstName: '',
    contactLastName: '',
    venueTitle: '',
    gameTitle: '',
    paidMediaLocked: false,
    diceLayerPaths: [],
    systemUserIds: [],
    contactUserId: 0,
    commentReplierIds: [],
    inlineCustomEmojiIds: [],
    reactions: [],
    customEmojiId: '',
    forwardChatId: 0,
    thumbFileId: 0,
    audioFileId: 0,
    audioCoverFileId: 0,
    voiceFileId: 0,
    diceLayerFileIds: [],
    diceSuccessFrame: 0,
    textEntities: [],
    translatedText: '',
    translatedEntities: [],
    translatedLang: '',
    translationHidden: false,
    pollOptions: [],
    commentCount: 0,
    inlineButtons: [],
    containsUnreadMention: false,
    ...extra
  };
}

function createHarness(initialConnState = 'connectionStateReady') {
  const callbacks = new Map();
  const requests = [];
  let connState = initialConnState;
  const timers = new Map();
  let nextTimerId = 1;
  let prefetchedPromise = null;
  let userDisplayName = () => 'Alice';

  const client = {
    onUpdate(type, cb) {
      let set = callbacks.get(type);
      if (!set) {
        set = new Set();
        callbacks.set(type, set);
      }
      set.add(cb);
      return () => set.delete(cb);
    },
    send(req) {
      return new Promise((resolve, reject) => {
        requests.push({ req, resolve, reject });
      });
    }
  };

  const recentValuesSrc = fs.readFileSync(root + 'util/recentValues.ets', 'utf8')
    .replace(/^import\s[\s\S]*?;\r?\n/gm, '').replace(/\bexport /g, '');
  const hwJoinSrc = fs.readFileSync(root + 'util/historyWindowJoin.ets', 'utf8')
    .replace(/^import\s[\s\S]*?;\r?\n/gm, '').replace(/\bexport /g, '');
  const liveTailSrc = fs.readFileSync(root + 'util/liveTail.ets', 'utf8')
    .replace(/^import\s[\s\S]*?;\r?\n/gm, '').replace(/\bexport /g, '');

  const sandbox = {
    console,
    Math,
    Date,
    Number,
    String,
    Boolean,
    Array,
    Map,
    Set,
    JSON,
    Object,
    Promise,
    Error,
    setTimeout: (fn, ms) => {
      const id = nextTimerId++;
      timers.set(id, { fn, ms });
      return id;
    },
    clearTimeout: (id) => timers.delete(id),
    str: (k) => k,
    logI: noop,
    logW: noop,
    logE: (m) => { throw new Error('STORE_ERR: ' + m); },
    getConnectionState: () => connState,
    getTdClient: () => client,
    getUiAbilityContext: () => null,
    transferCoordinator: {
      subscribeSlowNetwork: () => noop,
      subscribeFullscreenFocus: () => noop,
      isFullscreenFocus: () => false,
      downloadSpeed: { isSlowNetwork: () => false },
      primaryFocusFileId: () => 0,
      setViewportBusy: noop
    },
    manualDownloadNotifications: { onState: () => noop },
    getMessageFilterStore: () => ({ subscribe: () => noop, compiledForChat: () => null, getVersion: () => 1 }),
    rememberOpenedChat: noop,
    recordFileDc: noop,
    recordMessageContentFileDcs: noop,
    publishThumbPath: noop,
    publishSenderAvatar: noop,
    publishProgress: noop,
    publishSendState: noop,
    publishViewCount: noop,
    progressForOr: () => 0,
    uploadPercentOf: () => 0,
    senderChannelKey: (id, u) => `${id}:${u}`,
    scrollActiveNow: () => false,
    interactionChanged: () => false,
    isBackgroundCaching: () => false,
    stickerSetIdOf: () => '',
    viewMessageSourceType: () => 'messageSourceChatHistory',
    noteForumTopicRead: noop,
    beginPendingDraftClear: () => null,
    commitPendingDraftClear: noop,
    endPendingDraftClear: noop,
    supersedePendingDraftClears: noop,
    powerFeatureEnabled: () => false,
    reduceAnimations: () => false,
    decideMedia: () => ({ download: false }),
    subjectOfEntry: () => '',
    reactionTypeOf: () => ({}),
    formatPreview: () => '',
    pinnedEntryOf: () => null,
    hasUnreadPinnedMessages: () => false,
    PINNED_FETCH_LIMIT: 50,
    unpinAllRequest: () => ({ '@type': 'unpinAllChatMessages' }),
    resumeBeatsUnread: () => false,
    formatMemberCount: () => '',
    formatUserStatus: () => '',
    noteOutgoingChat: noop,
    replySnippetOf: (x) => x.text || 'media',
    replyThumbOf: () => '',
    replyThumbIsSticker: () => false,
    replyDiceLayers: () => [],
    INITIAL_AROUND_LIMIT: 30,
    INITIAL_LATEST_LIMIT: 20,
    INITIAL_RESUME_LIMIT: 14,
    ROUTE_AROUND: 'around',
    canPrefetchChat: () => true,
    initialPageRoute: (unread, readId) => unread > 0 && readId > 0
      ? { kind: 'around', fromMessageId: readId, offset: -15, limit: 30 }
      : { kind: 'latest', fromMessageId: 0, offset: 0, limit: 20 },
    takePrefetchedPage: () => {
      const hit = prefetchedPromise;
      prefetchedPromise = null;
      return hit;
    },
    dcIdOfFile: () => 0,
    pickNextFileForDc: () => null,
    animationShapeRejected: () => false,
    isAnimationPath: () => false,
    isVideoPath: () => false,
    applyMessageTopicScope: noop,
    conversationScopeKey: () => 'main',
    messageOutsideTopicScope: () => false,
    messageTopicObject: () => undefined,
    stickerFramesCached: () => false,
    warmStickerFrameIndex: noop,
    ALPHA_MAX_BUCKET: 1,
    MAX_FILTER_AUTO_BACKFILL: 3,
    MIN_VISIBLE_INITIAL_MESSAGES: 10,
    messageMatchesFilter: () => false,
    resolveEffectiveReadTarget: () => 0,
    shouldAutoBackfillFilteredPage: () => false,
    patchNeedsNotify: () => true,
    inlineThumbEntryChanged: () => false,
    customEmojiNeedsRepainting: () => false,
    inlineEmojiUpdate: () => null,
    drawnStageMetrics: { begin: () => 0, end: noop },
    DrawnStage: { ReplyResolve: 0 },
    parseComposeMarkdown: async (_c, text) => ({ text, entities: [] }),
    composeFormattedText: (text) => ({ text, entities: [] }),
    markdownForEditing: (t) => t,
    sharedSendPermissions: () => [],
    sendWithChatPermissions: async () => {},
    requireSendPermissions: async () => {},
    showSendPermissionError: noop,
    TIMEOUT_ERROR_CODE: -98,
    acquireOpenChatLease: (c, id) => {
      c.send({ '@type': 'openChat', chat_id: id }).catch(noop);
      return () => { c.send({ '@type': 'closeChat', chat_id: id }).catch(noop); };
    },
    KEY_POWER_ACTIVE: 'power',
    KEY_POWER_AUTOPLAY_GIF: 'gif',
    KEY_POWER_AUTOPLAY_VIDEO: 'video',
    CHAT_AVATAR_PRIORITY: 1,
    MEDIA_PREFETCH_PRIORITY: 1,
    MEDIA_USER_PRIORITY: 2,
    MEDIA_VIEWING_PRIORITY: 3,
    THUMBNAIL_PRIORITY: 4,
    VISIBLE_THUMBNAIL_PRIORITY: 5,
    mediaDownloadPriority: () => 1,
    ViewReceiptQueue: class { close() {} mark() {} },
    ScopedUnreadState: class { open() {} close() {} subscribe() { return noop; } },
    RichMessageFullLoader: class { close() {} },
    ChecklistOperations: class { close() {} },
    inputChecklist: () => ({}),
    parseReplyKeyboard: () => null,
    refreshSystemUserLabel: (m) => m,
    cloneMessage: (m) => ({ ...m }),
    buildMessageEntry: (m) => {
      const senderObj = m.sender_id || {};
      const isChat = senderObj['@type'] === 'messageSenderChat';
      const senderId = isChat ? (senderObj.chat_id ?? 0) : (senderObj.user_id ?? 501);
      return makeEntry(Math.floor(m.id / step), {
        id: m.id,
        rowId: m.id,
        senderIsUser: !isChat,
        senderId,
        senderName: isChat ? '' : userDisplayName(senderId),
        replyToMessageId: m.reply_to?.message_id ?? 0,
        replyText: m.reply_to?.quote?.text?.text ?? '',
        text: m.content?.text?.text ?? ''
      });
    },
    commentInfoFromInteraction: () => ({}),
    reactionsFromInteraction: () => [],
    parseInlineKeyboard: () => [],
    TdError: class extends Error { constructor(code, message) { super(message); this.code = code; } }
  };

  vm.runInNewContext(
    ts.transpileModule(recentValuesSrc + '\n' + hwJoinSrc + '\n' + liveTailSrc +
      '\nglobalThis.RecentValues=RecentValues;globalThis.historyPageDetached=historyPageDetached;' +
      'globalThis.windowHasUnsent=windowHasUnsent;globalThis.reconcileMessagesInRange=reconcileMessagesInRange;' +
      'globalThis.decideNewerTail=decideNewerTail;globalThis.liveArrivalContiguous=liveArrivalContiguous;' +
      'globalThis.liveArrivalStep=liveArrivalStep;globalThis.reachedLiveTail=reachedLiveTail;',
      { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText,
    sandbox
  );

  const storeCode = fs.readFileSync(root + 'store/MessageStore.ets', 'utf8')
    .replace(/^import\s[\s\S]*?;\r?\n/gm, '').replace(/\bexport /g, '');
  vm.runInNewContext(
    ts.transpileModule(storeCode + '\nglobalThis.MessageStore=MessageStore;',
      { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText,
    sandbox,
    { filename: 'store/MessageStore.ets' }
  );

  const users = { knows: () => true, ensure: noop, displayName: (id) => userDisplayName(id), photoFileId: () => 0 };
  const store = new sandbox.MessageStore(client, users, -10077);
  const snapshots = [];
  store.subscribe((msgs) => snapshots.push(msgs.map((m) => m.id / step)));

  async function flushMicrotasks() {
    for (let i = 0; i < 8; i++) {
      await Promise.resolve();
    }
  }

  function flushTimers() {
    const entries = Array.from(timers.entries());
    timers.clear();
    for (const [, t] of entries) {
      t.fn();
    }
  }

  function emit(type, payload) {
    for (const cb of (callbacks.get(type) || [])) {
      cb(payload);
    }
  }

  function popRequest(type, pred = null) {
    const idx = requests.findIndex((r) => r.req['@type'] === type && (pred === null || pred(r.req)));
    assert.ok(idx >= 0, `expected TDLib request ${type}, saw: ${JSON.stringify(requests.map((r) => r.req))}`);
    return requests.splice(idx, 1)[0];
  }

  return {
    store, snapshots, requests, emit, popRequest, flushMicrotasks, flushTimers,
    setPrefetch(promise) { prefetchedPromise = promise; },
    setConnState(next) { connState = next; },
    setUserDisplayName(fn) { userDisplayName = fn; },
    ids: () => store.getMessages().map((m) => m.id / step)
  };
}

// 1. Overlapping loadHistory(0) / resumeOpenChat() prunes interior and tail deleted messages,
//    while preserving older history, local sending/unsent messages, and live arrivals > tailCutoffId.
{
  const h = createHarness();
  h.store.open();
  h.popRequest('openChat').resolve({ '@type': 'ok' });
  h.popRequest('getChat').resolve({
    '@type': 'chat', id: -10077, type: { '@type': 'chatTypeSupergroup', supergroup_id: 77 },
    unread_count: 0, last_read_inbox_message_id: mid(15), last_read_outbox_message_id: mid(15),
    last_message: makeRawMsg(15)
  });
  await h.flushMicrotasks();
  h.popRequest('getChatHistory').resolve({
    messages: [15, 14, 13, 12, 11, 10].map((n) => makeRawMsg(n))
  });
  await h.flushMicrotasks();
  assert.deepEqual(Array.from(h.ids()), [10, 11, 12, 13, 14, 15]);

  // Add a local unsent/sending message between 13 and 14, then suspend & resume.
  const localPending = makeEntry(13, { id: mid(13) + 7, rowId: mid(13) + 7, sendState: 'sending', text: 'pending' });
  h.store.messages = [...h.store.messages.slice(0, 4), localPending, ...h.store.messages.slice(4)];
  h.store.suspendOpenChat();
  h.popRequest('closeChat').resolve({ '@type': 'ok' });
  h.store.resumeOpenChat();
  h.popRequest('openChat').resolve({ '@type': 'ok' });

  // While tail refresh is in flight, a brand-new message 16 arrives live.
  h.emit('updateNewMessage', { message: makeRawMsg(16) });
  // Server returns [14, 12, 11] — meaning 13 and 15 were deleted remotely.
  h.popRequest('getChatHistory', (r) => r.from_message_id === 0 && r.limit === 30).resolve({
    messages: [14, 12, 11].map((n) => makeRawMsg(n))
  });
  await h.flushMicrotasks();
  assert.deepEqual(
    Array.from(h.store.getMessages(), (m) => m.id),
    [mid(10), mid(11), mid(12), mid(13) + 7, mid(14), mid(16)],
    'overlapping refresh prunes deleted 13 & 15, keeps older 10, local pending, and newer live 16'
  );
  h.store.close();
}

// 2. only_local prefetch renders immediately without pruning, then follow-up server sync
//    reconciles deleted messages; also test connection recovery sync when opened offline.
{
  const h = createHarness('connectionStateConnecting');
  h.setPrefetch(Promise.resolve({ messages: [22, 21, 20].map((n) => makeRawMsg(n)) }));
  h.store.open();
  h.popRequest('openChat').resolve({ '@type': 'ok' });
  h.popRequest('getChat').resolve({
    '@type': 'chat', id: -10077, type: { '@type': 'chatTypeSupergroup', supergroup_id: 77 },
    unread_count: 0, last_read_inbox_message_id: mid(22), last_read_outbox_message_id: mid(22),
    last_message: makeRawMsg(22)
  });
  await h.flushMicrotasks();
  assert.deepEqual(Array.from(h.ids()), [20, 21, 22], 'local prefetch lands fast');

  // Prefetch reconcile timer sees connection is not ready yet -> defers until connectionStateReady.
  h.flushTimers();
  assert.equal(h.requests.filter((r) => r.req['@type'] === 'getChatHistory' && r.req.from_message_id === 0 && r.req.limit === 30).length, 0);

  // Connection becomes ready -> triggers loadHistory(0) which sees message 21 was deleted on server.
  h.setConnState('connectionStateReady');
  h.emit('updateConnectionState', { state: { '@type': 'connectionStateReady' } });
  h.popRequest('getChatHistory', (r) => r.from_message_id === 0 && r.limit === 30).resolve({
    messages: [22, 20].map((n) => makeRawMsg(n))
  });
  await h.flushMicrotasks();
  assert.deepEqual(Array.from(h.ids()), [20, 22], 'reconnection sync removes message 21 deleted while offline');
  h.store.close();
}

// 2b. only_local prefetch when online triggers follow-up server sync and prunes stale messages.
{
  const h = createHarness('connectionStateReady');
  h.setPrefetch(Promise.resolve({ messages: [26, 25, 24].map((n) => makeRawMsg(n)) }));
  h.store.open();
  h.popRequest('openChat').resolve({ '@type': 'ok' });
  h.popRequest('getChat').resolve({
    '@type': 'chat', id: -10077, type: { '@type': 'chatTypeSupergroup', supergroup_id: 77 },
    unread_count: 0, last_read_inbox_message_id: mid(26), last_read_outbox_message_id: mid(26),
    last_message: makeRawMsg(26)
  });
  await h.flushMicrotasks();
  assert.deepEqual(Array.from(h.ids()), [24, 25, 26]);
  h.flushTimers();
  h.popRequest('getChatHistory', (r) => r.from_message_id === 0 && r.limit === 30).resolve({
    messages: [26, 24].map((n) => makeRawMsg(n))
  });
  await h.flushMicrotasks();
  assert.deepEqual(Array.from(h.ids()), [24, 26], 'online prefetch follow-up sync removes deleted 25');
  h.store.close();
}

// 3. updateDeleteMessages(from_cache=true, is_permanent=false) keeps window intact immediately,
//    drops tainted olderPrefetchResult, and schedules debounced reconciliation (including mid-history).
{
  const h = createHarness();
  h.store.open();
  h.popRequest('openChat').resolve({ '@type': 'ok' });
  h.popRequest('getChat').resolve({
    '@type': 'chat', id: -10077, type: { '@type': 'chatTypeSupergroup', supergroup_id: 77 },
    unread_count: 0, last_read_inbox_message_id: mid(34), last_read_outbox_message_id: mid(34),
    last_message: makeRawMsg(34)
  });
  await h.flushMicrotasks();
  h.popRequest('getChatHistory').resolve({
    messages: [34, 33, 32, 31, 30].map((n) => makeRawMsg(n))
  });
  await h.flushMicrotasks();
  // Simulate scrolled-up window (hasMoreNewer = true) and cached olderPrefetchResult.
  h.store.hasMoreNewer = true;
  h.store.olderPrefetchAnchorId = mid(30);
  h.store.olderPrefetchResult = { messages: [makeRawMsg(29), makeRawMsg(28)] };

  h.emit('updateDeleteMessages', {
    chat_id: -10077,
    message_ids: [mid(32), mid(29)],
    from_cache: true,
    is_permanent: false
  });
  // Synchronous check: window is NOT hollowed out yet, but stale older prefetch is cleared.
  assert.deepEqual(Array.from(h.ids()), [30, 31, 32, 33, 34]);
  assert.equal(h.store.olderPrefetchResult, null);

  // Debounce timer fires reconcileWindowAround(32) and server confirms 32 is gone.
  h.flushTimers();
  h.popRequest('getChatHistory', (r) => r.from_message_id === mid(32) && r.offset < 0).resolve({
    messages: [34, 33, 31, 30].map((n) => makeRawMsg(n))
  });
  await h.flushMicrotasks();
  assert.deepEqual(Array.from(h.ids()), [30, 31, 33, 34], 'from_cache reconcile removes confirmed deleted 32');
  h.store.close();
}

// 4. Real onDelete(is_permanent=true) prunes olderPrefetchResult, olderPrefetchRemainder,
//    pendingLastMessage, and repliedPreview + surviving reply bubbles.
{
  const h = createHarness();
  h.store.open();
  h.popRequest('openChat').resolve({ '@type': 'ok' });
  h.popRequest('getChat').resolve({
    '@type': 'chat', id: -10077, type: { '@type': 'chatTypeSupergroup', supergroup_id: 77 },
    unread_count: 0, last_read_inbox_message_id: mid(42), last_read_outbox_message_id: mid(42),
    last_message: makeRawMsg(42)
  });
  await h.flushMicrotasks();
  h.popRequest('getChatHistory').resolve({
    messages: [
      makeRawMsg(42, { reply_to: { '@type': 'messageReplyToMessage', chat_id: -10077, message_id: mid(40) } }),
      makeRawMsg(41),
      makeRawMsg(40)
    ]
  });
  await h.flushMicrotasks();
  assert.equal(h.store.getMessages()[2].replyText, 'msg 40');

  h.store.olderPrefetchAnchorId = mid(40);
  h.store.olderPrefetchResult = { messages: [makeRawMsg(39), makeRawMsg(38)] };
  h.store.olderPrefetchRemainderAnchorId = mid(38);
  h.store.olderPrefetchRemainder = { messages: [makeRawMsg(37), makeRawMsg(36)] };
  h.store.pendingLastMessage = makeRawMsg(43);

  h.emit('updateDeleteMessages', {
    chat_id: -10077,
    message_ids: [mid(40), mid(37), mid(43)],
    from_cache: false,
    is_permanent: true
  });
  await h.flushMicrotasks();
  assert.deepEqual(Array.from(h.ids()), [41, 42]);
  assert.equal(h.store.pendingLastMessage, null, 'deleted pendingLastMessage is cleared');
  assert.equal(h.store.olderPrefetchResult, null, 'prefetch keyed on deleted anchor is cleared');
  assert.equal(h.store.olderPrefetchRemainder, null, 'prefetch remainder is cleared');
  assert.equal(h.store.getMessages()[1].replyText, 'mb_reply_unavailable', 'reply preview updates on deletion');
  h.store.close();
}

// 5. only_local ROUTE_AROUND prefetch with in-window and out-of-window reply quotes:
//    when reconcileWindowAround returns the exact same messages (pruned=0, added=false),
//    resolved replySenderName and replyText must NOT be wiped blank.
{
  const h = createHarness('connectionStateReady');
  h.setPrefetch(Promise.resolve({
    messages: [
      makeRawMsg(53, { reply_to: { '@type': 'messageReplyToMessage', chat_id: -10077, message_id: mid(10) } }),
      makeRawMsg(52, { reply_to: { '@type': 'messageReplyToMessage', chat_id: -10077, message_id: mid(50) } }),
      makeRawMsg(51),
      makeRawMsg(50)
    ]
  }));
  h.store.open();
  h.popRequest('openChat').resolve({ '@type': 'ok' });
  h.popRequest('getChat').resolve({
    '@type': 'chat', id: -10077, type: { '@type': 'chatTypeSupergroup', supergroup_id: 77 },
    unread_count: 2, last_read_inbox_message_id: mid(51), last_read_outbox_message_id: mid(51),
    last_message: makeRawMsg(53)
  });
  await h.flushMicrotasks();
  h.popRequest('getMessage', (r) => r.message_id === mid(10)).resolve(makeRawMsg(10));
  await h.flushMicrotasks();

  const before52 = h.store.getMessages().find((m) => m.id === mid(52));
  const before53 = h.store.getMessages().find((m) => m.id === mid(53));
  assert.equal(before52.replySenderName, 'Alice');
  assert.equal(before52.replyText, 'msg 50');
  assert.equal(before53.replySenderName, 'Alice');
  assert.equal(before53.replyText, 'msg 10');

  // Reconcile returns the exact same page (no additions, no deletions).
  h.flushTimers();
  h.popRequest('getChatHistory', (r) => r.from_message_id === mid(51) && r.offset < 0).resolve({
    messages: [
      makeRawMsg(53, { reply_to: { '@type': 'messageReplyToMessage', chat_id: -10077, message_id: mid(10) } }),
      makeRawMsg(52, { reply_to: { '@type': 'messageReplyToMessage', chat_id: -10077, message_id: mid(50) } }),
      makeRawMsg(51),
      makeRawMsg(50)
    ]
  });
  await h.flushMicrotasks();
  const after52 = h.store.getMessages().find((m) => m.id === mid(52));
  const after53 = h.store.getMessages().find((m) => m.id === mid(53));
  assert.equal(after52.replySenderName, 'Alice', 'unchanged reconcile keeps in-window replySenderName');
  assert.equal(after52.replyText, 'msg 50', 'unchanged reconcile keeps in-window replyText');
  assert.equal(after53.replySenderName, 'Alice', 'unchanged reconcile keeps out-of-window replySenderName');
  assert.equal(after53.replyText, 'msg 10', 'unchanged reconcile keeps out-of-window replyText');
  h.store.close();
}

// 6. from_cache unchanged reconcile preserves reply previews; partial quotes keep quote text
//    while backfilling replySenderName; async chat/user sender name updates backfill replies.
{
  const h = createHarness('connectionStateReady');
  h.setUserDisplayName((id) => id === 700 ? '' : 'Alice');
  h.store.open();
  h.popRequest('openChat').resolve({ '@type': 'ok' });
  h.popRequest('getChat').resolve({
    '@type': 'chat', id: -10077, type: { '@type': 'chatTypeSupergroup', supergroup_id: 77 },
    unread_count: 0, last_read_inbox_message_id: mid(63), last_read_outbox_message_id: mid(63),
    last_message: makeRawMsg(63)
  });
  await h.flushMicrotasks();
  h.popRequest('getChatHistory').resolve({
    messages: [
      makeRawMsg(63, {
        reply_to: {
          '@type': 'messageReplyToMessage', chat_id: -10077, message_id: mid(60),
          quote: { text: { text: 'selected excerpt' } }
        }
      }),
      makeRawMsg(62, {
        reply_to: { '@type': 'messageReplyToMessage', chat_id: -10077, message_id: mid(61) }
      }),
      makeRawMsg(61, { sender_id: { '@type': 'messageSenderChat', chat_id: -10099 } }),
      makeRawMsg(60, { sender_id: { '@type': 'messageSenderUser', user_id: 700 } })
    ]
  });
  await h.flushMicrotasks();
  assert.equal(h.store.getMessages().find((m) => m.id === mid(63)).replyText, 'selected excerpt');
  assert.equal(h.store.getMessages().find((m) => m.id === mid(63)).replySenderName, '');
  assert.equal(h.store.getMessages().find((m) => m.id === mid(62)).replySenderName, '');

  // Async chat sender title resolves -> backfills replySenderName on msg 62.
  h.popRequest('getChat', (r) => r.chat_id === -10099).resolve({ '@type': 'chat', id: -10099, title: 'Channel Bob' });
  await h.flushMicrotasks();
  assert.equal(h.store.getMessages().find((m) => m.id === mid(62)).replySenderName, 'Channel Bob');

  // Async updateUser resolves user 700 -> backfills replySenderName on msg 63 while keeping partial quote.
  h.setUserDisplayName((id) => id === 700 ? 'LateUser' : 'Alice');
  h.emit('updateUser', { user: { id: 700, first_name: 'LateUser' } });
  await h.flushMicrotasks();
  assert.equal(h.store.getMessages().find((m) => m.id === mid(63)).replySenderName, 'LateUser');
  assert.equal(h.store.getMessages().find((m) => m.id === mid(63)).replyText, 'selected excerpt');

  // from_cache debounced reconcile returns the same rows (no deletions) -> keeps all resolved reply fields.
  h.store.hasMoreNewer = true;
  h.emit('updateDeleteMessages', { chat_id: -10077, message_ids: [mid(61)], from_cache: true, is_permanent: false });
  h.flushTimers();
  h.popRequest('getChatHistory', (r) => r.from_message_id === mid(61) && r.offset < 0).resolve({
    messages: [
      makeRawMsg(63, {
        reply_to: {
          '@type': 'messageReplyToMessage', chat_id: -10077, message_id: mid(60),
          quote: { text: { text: 'selected excerpt' } }
        }
      }),
      makeRawMsg(62, {
        reply_to: { '@type': 'messageReplyToMessage', chat_id: -10077, message_id: mid(61) }
      }),
      makeRawMsg(61, { sender_id: { '@type': 'messageSenderChat', chat_id: -10099 } }),
      makeRawMsg(60, { sender_id: { '@type': 'messageSenderUser', user_id: 700 } })
    ]
  });
  await h.flushMicrotasks();
  assert.equal(h.store.getMessages().find((m) => m.id === mid(62)).replySenderName, 'Channel Bob');
  assert.equal(h.store.getMessages().find((m) => m.id === mid(62)).replyText, 'msg 61');
  assert.equal(h.store.getMessages().find((m) => m.id === mid(63)).replySenderName, 'LateUser');
  assert.equal(h.store.getMessages().find((m) => m.id === mid(63)).replyText, 'selected excerpt');
  h.store.close();
}

console.log('PASS: history merge pruning, only_local prefetch reconcile, connection recovery sync, from_cache debounced reconcile, and onDelete secondary cache cleanup.');
