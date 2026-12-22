import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const root = 'entry/src/main/ets/';
const noop = () => {};

function createHarness() {
  const callbacks = new Map();
  const requests = [];
  const pendingCalls = new Map();
  const invalidated = [];
  const recordedDcFiles = [];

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
      requests.push(req);
      if (req['@type'] === 'getGroupCall') {
        return new Promise((resolve, reject) => {
          pendingCalls.set(req['group_call_id'], { resolve, reject });
        });
      }
      if (req['@type'] === 'getContacts') {
        return Promise.resolve({ '@type': 'users', user_ids: [301] });
      }
      if (req['@type'] === 'getUser') {
        return Promise.resolve({
          '@type': 'user',
          id: req['user_id'],
          first_name: `User ${req['user_id']}`,
          last_name: '',
          status: { '@type': 'userStatusOnline', expires: Math.floor(Date.now() / 1000) + 120 }
        });
      }
      return Promise.resolve({ '@type': 'ok' });
    }
  };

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
    setTimeout,
    clearTimeout,
    str: (k) => k,
    logI: noop,
    logW: noop,
    logE: noop,
    recordFileDc: (f) => { if (f) recordedDcFiles.push(f.id ?? 0); },
    senderChannelKey: (id, isUser) => `${id}:${isUser !== false}`,
    invalidateSenderAnimation: (key) => invalidated.push(key),
    parseTdDraftMessage: () => ({ text: '', date: 0, entities: [] }),
    hasPendingDraftClear: () => false,
    activeDraftScope: () => 'default',
    seedCloudDraft: noop,
    syncCloudDraft: noop,
    noteForumTopicRead: noop,
    topicIdOfMessage: () => 0,
    reconcileForumUnreadOverride: (ov, unread) => ({ unreadCount: unread, nextOverride: ov }),
    formatPreview: () => '',
    previewThumbOf: () => '',
    actionBarKindOf: () => '',
    actionBarCanUnarchiveOf: () => false,
    SERVICE_LABEL_KEYS: {},
    SOURCE_CHAT_HISTORY: 'messageSourceChatHistory',
    SOURCE_FORUM_TOPIC: 'messageSourceForumTopicHistory',
    SOURCE_MESSAGE_THREAD: 'messageSourceMessageThreadHistory',
    SOURCE_DM_TOPIC: 'messageSourceDirectMessagesChatTopicHistory',
    scopeMutedForKind: () => false,
    effectiveMuted: (entry) => entry.isMuted === true,
    isDeletedUser: () => false,
    botTopicFlagsOf: () => ({ hasTopics: false, allowsUserTopics: false }),
    publishSenderStatusMeta: noop,
    customEmojiIdOfStatus: () => '',
    emojiStatusExpirationOf: () => 0,
    getMessageFilterStore: () => ({ subscribe: () => noop, isBlocked: () => false, matches: () => false }),
    isFilterableChatKind: () => false,
    TdError: class extends Error { constructor(code, message) { super(message); this.code = code; } }
  };

  const modules = new Map();
  function loadEts(relPath, exportedNames = []) {
    const code = fs.readFileSync(root + relPath, 'utf8');
    const js = ts.transpileModule(code, {
      compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
    }).outputText;
    const modSandbox = {
      ...sandbox,
      exports: {},
      require: (id) => {
        const key = id.split('/').pop();
        if (modules.has(key)) {
          return modules.get(key);
        }
        return sandbox;
      }
    };
    vm.runInNewContext(js, modSandbox, { filename: relPath });
    const stem = relPath.split('/').pop().replace(/\.ets$/, '');
    modules.set(stem, modSandbox.exports);
    for (const name of exportedNames) {
      sandbox[name] = modSandbox.exports[name];
    }
    return modSandbox.exports;
  }

  loadEts('util/photoAnimation.ets', ['photoHasAnimation']);
  loadEts('util/liveCallState.ets', ['groupCallGone', 'groupCallIsLive']);
  loadEts('util/unreadBadgeRule.ets', []);
  loadEts('store/ListKey.ets', ['listKeyOf', 'chatListOf']);
  loadEts('store/ChatListSubscription.ets', ['ChatListSubscription']);
  loadEts('store/ChatEntry.ets', [
    'cloneEntry', 'computeInitials', 'compareOrderDesc', 'effectiveMuted',
    'isMutedFrom', 'usesDefaultMuteFrom', 'chatKindOf', 'lastMessageSendStateFrom', 'refreshOutboxSendState'
  ]);
  loadEts('store/chatEntryFactory.ets', [
    'buildChatEntry', 'effectiveUnread', 'messageIdOf', 'smallPhotoIdOf', 'videoChatIdOf',
    'videoChatHasParticipantsOf', 'backgroundOf', 'compareChatEntries'
  ]);
  loadEts('store/chatMirror.ets', ['ChatMirror']);
  loadEts('store/ChatPreviewSenders.ets', ['ChatPreviewSenders']);
  loadEts('store/UserStore.ets', ['UserStore']);
  loadEts('store/ChatFilterCoordinator.ets', ['ChatFilterCoordinator']);
  const { ChatStore } = loadEts('store/ChatStore.ets', ['ChatStore']);
  const users = new sandbox.UserStore(client);
  const store = new ChatStore(client, users, { setTimeout, clearTimeout });

  function emit(type, payload) {
    for (const cb of (callbacks.get(type) || [])) {
      cb(payload);
    }
  }

  function makeEntry(id, liveGroupCallId = 0) {
    return sandbox.buildChatEntry({
      chat: {
        id,
        title: `Chat ${id}`,
        type: { '@type': 'chatTypeSupergroup', supergroup_id: Math.abs(id) },
        video_chat: { group_call_id: liveGroupCallId }
      },
      selfId: 99,
      previous: undefined,
      senderName: () => ''
    });
  }

  return { store, users, requests, pendingCalls, invalidated, recordedDcFiles, emit, makeEntry };
}

async function flushMicrotasks() {
  for (let i = 0; i < 6; i++) {
    await Promise.resolve();
  }
}

// 1. Live call tracking: compareWorkerEntries fetches group call state and sets isLive.
{
  const h = createHarness();
  let notified = 0;
  h.store.subscribeChat(-1001, () => { notified++; });
  h.store.compareWorkerEntries([h.makeEntry(-1001, 77)]);
  const reqs = h.requests.filter((r) => r['@type'] === 'getGroupCall');
  assert.equal(reqs.length, 1);
  assert.equal(reqs[0].group_call_id, 77);
  assert.equal(h.store.entryOf(-1001).isLive, false);

  h.pendingCalls.get(77).resolve({
    '@type': 'groupCall',
    id: 77,
    is_active: true,
    participant_count: 3,
    is_rtmp_stream: false
  });
  await flushMicrotasks();
  assert.equal(h.store.entryOf(-1001).isLive, true, 'active group call sets isLive=true');

  // 2. Worker entry clearing liveGroupCallId -> 0 clears isLive and untracks groupCallChats.
  h.store.compareWorkerEntries([h.makeEntry(-1001, 0)]);
  assert.equal(h.store.entryOf(-1001).isLive, false);
  // Old group call update no longer mutates chat once unlinked.
  h.emit('updateGroupCall', {
    group_call: { '@type': 'groupCall', id: 77, is_active: true, participant_count: 5 }
  });
  assert.equal(h.store.entryOf(-1001).isLive, false);
  h.store.close();
}

// 3. Early updateGroupCall arriving BEFORE compareWorkerEntries is cached and applied upon entry arrival.
{
  const h = createHarness();
  h.emit('updateGroupCall', {
    group_call: { '@type': 'groupCall', id: 88, is_active: true, participant_count: 1, is_rtmp_stream: true }
  });
  h.store.compareWorkerEntries([h.makeEntry(-2002, 88)]);
  assert.equal(h.store.entryOf(-2002).isLive, true, 'cached early updateGroupCall applies immediately');
  assert.equal(h.store.entryOf(-2002).isRtmpLive, true);

  // 4. 404 from getGroupCall clears live flag and cached state.
  h.pendingCalls.get(88).reject({ code: 404, message: 'Not Found' });
  await flushMicrotasks();
  assert.equal(h.store.entryOf(-2002).isLive, false);
  h.store.close();
}

// 5. updateNewChat and updateChatPhoto track channel animated photo state and invalidate on change.
{
  const h = createHarness();
  assert.equal(h.store.hasAnimatedPhoto(-3003), false);
  h.emit('updateNewChat', {
    chat: {
      id: -3003,
      title: 'Animated Channel',
      type: { '@type': 'chatTypeSupergroup', supergroup_id: 3003, is_channel: true },
      photo: { small: { id: 501 }, has_animation: true }
    }
  });
  assert.equal(h.store.hasAnimatedPhoto(-3003), true, 'updateNewChat records animated photo for non-user sender');
  assert.equal(h.invalidated.length, 0);

  h.emit('updateChatPhoto', {
    chat_id: -3003,
    photo: { small: { id: 502 }, has_animation: false }
  });
  assert.equal(h.store.hasAnimatedPhoto(-3003), false, 'updateChatPhoto clears animated flag when replaced by static');
  assert.deepEqual(Array.from(h.invalidated), ['-3003:false']);
  assert.deepEqual(Array.from(h.recordedDcFiles), [501, 502]);

  h.emit('updateChatPhoto', {
    chat_id: -3003,
    photo: { small: { id: 503 }, has_animation: true }
  });
  assert.equal(h.store.hasAnimatedPhoto(-3003), true, 'updateChatPhoto sets animated flag when animation added');
  assert.deepEqual(Array.from(h.invalidated), ['-3003:false', '-3003:false']);

  h.store.close();
  assert.equal(h.store.hasAnimatedPhoto(-3003), false, 'close() clears animatedPhotoChats');
}

// 6. Same group_call_id flipping has_participants false -> true via updateChatVideoChat re-probes getGroupCall.
{
  const h = createHarness();
  h.store.compareWorkerEntries([h.makeEntry(-4004, 99)]);
  h.pendingCalls.get(99).resolve({ '@type': 'groupCall', id: 99, is_active: true, participant_count: 0 });
  await flushMicrotasks();
  assert.equal(h.store.entryOf(-4004).isLive, false);

  h.emit('updateChatVideoChat', {
    chat_id: -4004,
    video_chat: { '@type': 'videoChat', group_call_id: 99, has_participants: true }
  });
  const callReqs = h.requests.filter((r) => r['@type'] === 'getGroupCall' && r.group_call_id === 99);
  assert.equal(callReqs.length, 2, 'has_participants flip on same group_call_id must re-probe getGroupCall');
  h.pendingCalls.get(99).resolve({ '@type': 'groupCall', id: 99, is_active: true, participant_count: 2 });
  await flushMicrotasks();
  assert.equal(h.store.entryOf(-4004).isLive, true);
  h.store.close();
}

// 7. updateUserStatus before updateUser stays online across compareWorkerEntries, and private peer calls ensure().
{
  const h = createHarness();
  h.emit('updateOption', { name: 'my_id', value: { '@type': 'optionValueInteger', value: 99 } });
  h.emit('updateUserStatus', {
    user_id: 301,
    status: { '@type': 'userStatusOnline', expires: Math.floor(Date.now() / 1000) + 120 }
  });
  const priv = h.users && h.makeEntry(301, 0);
  priv.kind = 'private';
  priv.lastSenderId = 99;
  priv.lastMessageOutgoing = true;
  h.store.compareWorkerEntries([priv]);
  assert.equal(h.store.entryOf(301).isOnline, true, 'online status must survive !users.knows() in normalizePeer');
  const ensureReq = h.requests.find((r) => r['@type'] === 'getUser' && r.user_id === 301);
  assert.ok(ensureReq, 'private peer must trigger users.ensure even when lastSenderId is self');
  await flushMicrotasks();
  assert.equal(h.users.knows(301), true, 'UserStore.ensure consumes getUser RPC reply');
  assert.equal(h.store.entryOf(301).isOnline, true);

  // 8. refreshActiveStates(true) fetches contacts, refreshes top private users, re-probes live calls, and probes supergroups.
  h.requests.length = 0;
  h.emit('updateNewChat', {
    chat: { id: -5005, title: 'SG', type: { '@type': 'chatTypeSupergroup', supergroup_id: 5005, is_channel: true } }
  });
  const sg = h.makeEntry(-5005, 55);
  h.store.compareWorkerEntries([sg]);
  h.pendingCalls.get(55).resolve({ '@type': 'groupCall', id: 55, is_active: true, participant_count: 0 });
  await flushMicrotasks();
  h.store.applyWorkerOrder([{ key: 'main', ids: [301, -5005], pinned: [] }]);
  h.requests.length = 0;
  h.store.refreshActiveStates(true);
  await flushMicrotasks();
  assert.ok(h.requests.some((r) => r['@type'] === 'getContacts'), 'refreshActiveStates sends getContacts');
  assert.ok(h.requests.some((r) => r['@type'] === 'getUser' && r.user_id === 301), 'refreshActiveStates refreshes top private user');
  assert.ok(h.requests.some((r) => r['@type'] === 'getGroupCall' && r.group_call_id === 55), 'refreshActiveStates re-probes liveGroupCallId');
  assert.ok(h.requests.some((r) => r['@type'] === 'getSupergroupFullInfo' && r.supergroup_id === 5005), 'refreshActiveStates probes top supergroup');
  h.users.close();
  h.store.close();
}

console.log('PASS: ChatStore live group calls (early/active/404/cleared) and channel animated photo updates.');
