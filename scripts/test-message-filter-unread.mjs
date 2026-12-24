// End-to-end host regression for issue #258: blocked member filtering across ChatStore list preview/unread,
// 1-page getChatHistory fallback & Option A silent viewMessages, NotificationService suppression, and MessageStore.markViewed.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const root = 'entry/src/main/ets/';

const flush = async () => {
  for (let i = 0; i < 8; i++) {
    await Promise.resolve();
  }
};

function createHarness() {
  const storage = new Map();
  const callbacks = new Map();
  const sentRequests = [];
  const publishedNotices = [];
  const notifRequests = [];
  const timers = new Map();
  let nextTimer = 1;

  const client = {
    onUpdate(event, fn) {
      const arr = callbacks.get(event) || [];
      arr.push(fn);
      callbacks.set(event, arr);
      return () => {
        const cur = callbacks.get(event) || [];
        callbacks.set(event, cur.filter((x) => x !== fn));
      };
    },
    send(req) {
      return new Promise((resolve, reject) => {
        sentRequests.push({ req, resolve, reject });
      });
    }
  };

  const sandbox = {
    exports: {},
    module: { exports: {} },
    Date,
    Math,
    JSON,
    Map,
    Set,
    Array,
    Number,
    String,
    Boolean,
    RegExp,
    Promise,
    Error,
    AppStorage: {
      get: (k) => storage.get(k),
      setOrCreate: (k, v) => { storage.set(k, v); }
    },
    setTimeout(fn, ms) {
      const id = nextTimer++;
      timers.set(id, { fn, ms });
      return id;
    },
    clearTimeout(id) {
      timers.delete(id);
    },
    str: (k) => k,
    logI: () => {},
    logW: () => {},
    logE: () => {},
    recordFileDc: () => {},
    photoHasAnimation: () => false,
    senderChannelKey: (id) => String(id),
    invalidateSenderAnimation: () => {},
    parseTdDraftMessage: () => ({ text: '', date: 0, entities: [] }),
    hasPendingDraftClear: () => false,
    activeDraftScope: () => 'default',
    seedCloudDraft: () => {},
    syncCloudDraft: () => {},
    noteForumTopicRead: () => {},
    topicIdOfMessage: () => 0,
    reconcileForumUnreadOverride: (ov, unread) => ({ unreadCount: unread, nextOverride: ov }),
    formatPreview: (msg) => {
      if (!msg || !msg.content) return '';
      if (msg.content['@type'] === 'messageText') {
        return msg.content.text?.text ?? '';
      }
      if (msg.content['@type'] === 'messagePhoto') {
        return msg.content.caption?.text ?? 'Photo';
      }
      return msg.content['@type'] ?? '';
    },
    previewThumbOf: () => '',
    actionBarKindOf: () => '',
    actionBarCanUnarchiveOf: () => false,
    SERVICE_LABEL_KEYS: {
      messagePinMessage: 'service_pin_message',
      messageChatAddMembers: 'service_chat_add_members'
    },
    SOURCE_CHAT_HISTORY: 'messageSourceChatHistory',
    SOURCE_FORUM_TOPIC: 'messageSourceForumTopicHistory',
    SOURCE_MESSAGE_THREAD: 'messageSourceMessageThreadHistory',
    SOURCE_DM_TOPIC: 'messageSourceDirectMessagesChatTopicHistory',
    scopeMutedForKind: () => false,
    scopeMuted: () => false,
    scopeOfTdType: () => '',
    setScopeMuted: () => {},
    scopePreviewForKind: () => true,
    setScopePreview: () => {},
    systemCallUi: { clearIncoming: () => {} },
    deviceInfo: { sdkApiVersion: 26 },
    notificationManager: {
      SlotType: { SOCIAL_COMMUNICATION: 1 },
      ContentType: { NOTIFICATION_CONTENT_BASIC_TEXT: 1 },
      publish: async (req) => { notifRequests.push(req); },
      cancel: async () => {},
      cancelGroup: async () => {},
      getActiveNotifications: async () => [],
      getNotificationParameters: async () => ({ wantParameters: {} })
    },
    wantAgent: {
      OperationType: { START_ABILITY: 1 },
      WantAgentFlags: { UPDATE_PRESENT_FLAG: 1 },
      getWantAgent: async (info) => info
    },
    power: { isActive: async () => false },
    effectiveMuted: (entry) => entry.isMuted === true,
    // Minimal stubs required by UserStore / AppSettings
    KEY_MESSAGE_FILTERS: 'messageFilters',
    KEY_NOTIFY_PRIVATE: 'notifyPrivate',
    KEY_NOTIFY_GROUP: 'notifyGroup',
    KEY_NOTIFY_CHANNEL: 'notifyChannel',
    setString: (k, v) => { storage.set(k, v); },
    isDeletedUser: () => false,
    botTopicFlagsOf: () => ({ hasTopics: false, allowsUserTopics: false }),
    publishSenderStatusMeta: () => {},
    customEmojiIdOfStatus: () => '',
    emojiStatusExpirationOf: () => 0,
    isVisibleNoticeChat: () => false,
    isVisibleNoticeScope: () => false,
    forumTopicIdOfMessage: () => 0,
    extractMessageTopicScope: () => ({ threadRootId: 0, rawThreadRootId: 0, forumTopicId: 0, directMessagesTopicId: 0, scopeKey: 'chat' }),
    hasSpoilerOrExpiredInContent: () => false,
    isMentionNoticeMessage: () => false,
    isSpoilerOrProtectedMessage: () => false,
    isNotifiableIncomingMessage: (msg) => Boolean(msg && !msg.is_outgoing),
    muteUntilMsFrom: () => 0,
    shouldNotifyUnderMute: () => true,
    shouldNotifyUnderSettings: () => true,
    currentInAppBannerSink: () => null,
    registerBannerEligibilityChecker: () => {},
    registerBannerPreviewChecker: () => {},
    notificationBody: (title, prefix, body) => ({ title, text: prefix ? `${prefix}: ${body}` : body }),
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

  loadEts('util/messageFilter.ets', [
    'compileFilterForChat', 'messageMatchesFilter', 'resolveEffectiveReadTarget', 'isFilterableChatKind'
  ]);
  loadEts('util/chatFilterState.ets', [
    'extractFilterableFromTdMessage', 'extractFilterableFromSummary',
    'analyzeFilteredChatHistory', 'computeFilteredUnreadCount', 'shouldSilentReadLiveBlocked'
  ]);
  loadEts('store/MessageFilterStore.ets', ['getMessageFilterStore']);
  loadEts('store/UserStore.ets', ['UserStore']);
  loadEts('store/ListKey.ets', ['listKeyOf', 'chatListOf']);
  loadEts('store/ChatListSubscription.ets', ['ChatListSubscription']);
  loadEts('store/ChatEntry.ets', [
    'cloneEntry', 'computeInitials', 'compareOrderDesc', 'effectiveMuted',
    'isMutedFrom', 'usesDefaultMuteFrom', 'chatKindOf', 'lastMessageSendStateFrom', 'refreshOutboxSendState'
  ]);
  loadEts('store/chatEntryFactory.ets', [
    'buildChatEntry', 'effectiveUnread', 'messageIdOf', 'smallPhotoIdOf', 'videoChatIdOf', 'backgroundOf', 'compareChatEntries'
  ]);
  loadEts('store/chatMirror.ets', ['ChatMirror']);
  loadEts('store/ChatPreviewSenders.ets', ['ChatPreviewSenders']);
  loadEts('util/typingIndicator.ets', ['TYPING_ACTION_TTL_MS', 'chatActionLabelOf', 'headerKindForChatKind', 'typingActionKind']);
  loadEts('util/unreadBadgeRule.ets', []);
  loadEts('store/ChatFilterCoordinator.ets', ['ChatFilterCoordinator']);
  const { ChatStore } = loadEts('store/ChatStore.ets', ['ChatStore']);
  const { NotificationService, AccountMessageNotices } = loadEts('services/NotificationService.ets', [
    'NotificationService', 'AccountMessageNotices'
  ]);

  // Compile real markViewed + resolve helper methods from MessageStore.ets for in-chat read tests.
  const msgAst = ts.createSourceFile(
    'MessageStore.ts',
    fs.readFileSync(root + 'store/MessageStore.ets', 'utf8'),
    ts.ScriptTarget.Latest,
    true
  );
  const msgCls = msgAst.statements.find((s) => ts.isClassDeclaration(s) && s.name.text === 'MessageStore');
  const wantedMethods = ['markViewed', 'markVisibleMentions', 'isEntryBlocked', 'viewSource', 'indexOf', 'clearManualUnreadFlag'];
  const msgCode = 'class TestMessageStore {\n' +
    wantedMethods.map((name) => msgCls.members.find((m) => ts.isMethodDeclaration(m) && m.name.getText(msgAst) === name).getText(msgAst)).join('\n') +
    '\n}\nglobalThis.TestMessageStore = TestMessageStore;';
  const msgCtx = vm.createContext({
    ...sandbox,
    ViewReceiptQueue: class {
      constructor(opts) { this.opts = opts; }
      mark(id) { this.opts.send(id); }
    },
    drawnStageMetrics: { begin: () => 0, end: () => {} },
    DrawnStage: { ReadViewed: 0, ReadMentions: 1 },
    noteForumTopicRead: () => {},
    viewMessageSourceType: () => 'messageSourceChatHistory',
    logE: () => {}
  });
  vm.runInNewContext(ts.transpileModule(msgCode, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText, msgCtx);

  const users = new sandbox.UserStore(client);
  const chats = new ChatStore(client, users);
  const publisher = {
    publish(n) { publishedNotices.push(n); },
    cancel() {},
    cancelMessages() {}
  };
  const notifications = new NotificationService(
    client, chats, publisher, () => false, 'slot0', new AccountMessageNotices()
  );

  function emit(event, payload) {
    for (const fn of (callbacks.get(event) || [])) {
      fn(payload);
    }
  }

  function makeMsg(id, userId, text, mention = false) {
    return {
      '@type': 'message',
      id,
      chat_id: -1001,
      is_outgoing: false,
      contains_unread_mention: mention,
      date: 1700000000 + id,
      sender_id: { '@type': 'messageSenderUser', user_id: userId },
      content: { '@type': 'messageText', text: { text } }
    };
  }

  function makeWorkerChatEntry(chatId, lastMsg, unreadCount, lastReadInboxId, kind = 'supergroup') {
    return sandbox.buildChatEntry({
      chat: {
        id: chatId,
        title: 'Test Group',
        type: { '@type': kind === 'channel' ? 'chatTypeSupergroup' : 'chatTypeSupergroup', is_channel: kind === 'channel' },
        unread_count: unreadCount,
        unread_mention_count: lastMsg?.contains_unread_mention ? 1 : 0,
        last_read_inbox_message_id: lastReadInboxId,
        last_read_outbox_message_id: 0,
        last_message: lastMsg
      },
      previous: chats.entryOf(chatId),
      selfId: 999,
      senderName: (m) => {
        const uid = m?.sender_id?.user_id ?? 0;
        return uid ? users.displayName(uid) : '';
      }
    });
  }

  return {
    filterStore: sandbox.getMessageFilterStore(),
    users,
    chats,
    notifications,
    sentRequests,
    publishedNotices,
    emit,
    makeMsg,
    makeWorkerChatEntry,
    buildEntry: sandbox.buildChatEntry,
    ViewReceiptQueue: class {
      constructor(opts) { this.opts = opts; }
      mark(id) { this.opts.send(id); }
    },
    TestMessageStore: msgCtx.TestMessageStore,
    client
  };
}

// 1. Live blocked arrival into zero-unread group: Option A silent viewMessages, preview kept, notification suppressed.
{
  const h = createHarness();
  h.emit('updateUser', { user: { '@type': 'user', id: 101, first_name: 'Alice', last_name: '', usernames: { active_usernames: ['alice'] } } });
  h.emit('updateUser', { user: { '@type': 'user', id: 202, first_name: 'Spammer', last_name: '', usernames: { active_usernames: ['spam_bot'] } } });
  h.filterStore.quickBlockUserInChat(-1001, 202, 'spam_bot', 'Spammer');

  const normalMsg = h.makeMsg(100, 101, 'Normal hello');
  h.emit('updateNewChat', { chat: { id: -1001, title: 'Test Group', type: { '@type': 'chatTypeSupergroup', is_channel: false }, positions: [{ list: { '@type': 'chatListMain' }, order: '100' }], last_message: normalMsg } });
  h.chats.compareWorkerEntries([h.makeWorkerChatEntry(-1001, normalMsg, 0, 100)]);
  assert.equal(h.chats.entryOf(-1001).lastMessageText, 'Normal hello');
  assert.equal(h.chats.entryOf(-1001).lastSenderName, 'Alice');

  const blockedMsg = h.makeMsg(200, 202, 'Buy spam now', true);
  h.emit('updateNewMessage', { message: blockedMsg });
  // Simulate worker delivering the updated chatEntry right after updateNewMessage.
  h.chats.compareWorkerEntries([h.makeWorkerChatEntry(-1001, blockedMsg, 1, 100)]);

  const row = h.chats.entryOf(-1001);
  assert.equal(row.lastMessageText, 'Normal hello', 'preview must keep previous normal message');
  assert.equal(row.lastSenderName, 'Alice', 'sender label must keep previous normal sender');
  assert.equal(row.lastMessageId, 200, 'real TDLib lastMessageId preserved for read progression');
  assert.equal(row.unreadCount, 0, 'pure-blocked unread suppressed immediately');

  const viewReqs = h.sentRequests.filter((r) => r.req['@type'] === 'viewMessages');
  assert.equal(viewReqs.length, 1, 'Option A must issue silent viewMessages when zero normal unread precedes');
  assert.equal(viewReqs[0].req['chat_id'], -1001);
  assert.equal(viewReqs[0].req['message_ids'][0], 200);
  viewReqs[0].resolve({ '@type': 'ok' });
  await flush();

  assert.equal(h.publishedNotices.length, 0, 'notification for blocked member must be suppressed');
  h.chats.close();
}

// 2. Live blocked arrival into group WITH existing normal unread: NEVER sends viewMessages, deducts only blocked count.
{
  const h = createHarness();
  h.emit('updateUser', { user: { '@type': 'user', id: 101, first_name: 'Alice', last_name: '' } });
  h.emit('updateUser', { user: { '@type': 'user', id: 202, first_name: 'Spammer', last_name: '' } });
  h.filterStore.quickBlockUserInChat(-1001, 202, '', 'Spammer');

  const normalUnread = h.makeMsg(150, 101, 'Real unread msg');
  h.emit('updateNewChat', { chat: { id: -1001, title: 'Test Group', type: { '@type': 'chatTypeSupergroup', is_channel: false }, last_message: normalUnread } });
  h.chats.compareWorkerEntries([h.makeWorkerChatEntry(-1001, normalUnread, 1, 100)]);
  assert.equal(h.chats.entryOf(-1001).unreadCount, 1);

  const blockedAfter = h.makeMsg(200, 202, 'Spam after unread');
  h.emit('updateNewMessage', { message: blockedAfter });
  h.chats.compareWorkerEntries([h.makeWorkerChatEntry(-1001, blockedAfter, 2, 100)]);

  const row = h.chats.entryOf(-1001);
  assert.equal(row.unreadCount, 1, 'mixed unread must still show the 1 normal unread');
  assert.equal(row.lastMessageText, 'Real unread msg', 'preview must keep the normal unread message');
  const viewReqs = h.sentRequests.filter((r) => r.req['@type'] === 'viewMessages');
  assert.equal(viewReqs.length, 0, 'MUST NOT call viewMessages when normal unread precedes blocked message');
  h.chats.close();
}

// 3. Cold start where chat.last_message is already blocked & unread: 1-page getChatHistory probe backfills preview & clears pure-blocked unread, then rule removal restores raw message.
{
  const h = createHarness();
  h.emit('updateUser', { user: { '@type': 'user', id: 101, first_name: 'Alice', last_name: '' } });
  h.emit('updateUser', { user: { '@type': 'user', id: 202, first_name: 'Spammer', last_name: '' } });
  h.filterStore.quickBlockUserInChat(-1001, 202, '', 'Spammer');

  const coldBlocked = h.makeMsg(300, 202, 'Cold blocked msg');
  h.emit('updateNewChat', { chat: { id: -1001, title: 'Test Group', type: { '@type': 'chatTypeSupergroup', is_channel: false }, last_message: coldBlocked } });
  h.chats.compareWorkerEntries([h.makeWorkerChatEntry(-1001, coldBlocked, 2, 100)]);

  const historyReqs = h.sentRequests.filter((r) => r.req['@type'] === 'getChatHistory');
  assert.equal(historyReqs.length, 1, 'cold-start blocked tail must trigger 1-page history probe');
  historyReqs[0].resolve({
    '@type': 'messages',
    messages: [
      coldBlocked,
      h.makeMsg(200, 202, 'Earlier blocked msg'),
      h.makeMsg(100, 101, 'Recovered normal msg')
    ]
  });
  await flush();

  const row = h.chats.entryOf(-1001);
  assert.equal(row.lastMessageText, 'Recovered normal msg', '1-page probe must restore previous normal preview');
  assert.equal(row.lastSenderName, 'Alice');
  assert.equal(row.unreadCount, 0, 'all unread confirmed blocked after probe -> cleared');
  const viewReqs = h.sentRequests.filter((r) => r.req['@type'] === 'viewMessages');
  assert.equal(viewReqs.length, 1);
  assert.equal(viewReqs[0].req['message_ids'][0], 300);

  // Disabling the filter cleanly restores original raw message.
  h.filterStore.setEnabled(false);
  const restored = h.chats.entryOf(-1001);
  assert.equal(restored.lastMessageText, 'Cold blocked msg', 'turning filter off restores raw preview');
  assert.equal(restored.lastSenderName, 'Spammer');
  h.chats.close();
}

// 4. In-chat MessageStore.markViewed advances across trailing blocked messages and blocked mentions, including all-blocked live tail.
{
  const h = createHarness();
  h.emit('updateUser', { user: { '@type': 'user', id: 101, first_name: 'Alice', last_name: '' } });
  h.emit('updateUser', { user: { '@type': 'user', id: 202, first_name: 'Spammer', last_name: '' } });
  h.filterStore.quickBlockUserInChat(-1001, 202, '', 'Spammer');

  const rawEntries = [
    { id: 100, isOutgoing: false, contentType: 'text', senderIsUser: true, senderId: 101, senderName: 'Alice', text: 'Visible', placeholderLabel: '', forwardFrom: '', linkTitle: '', containsUnreadMention: false },
    { id: 200, isOutgoing: false, contentType: 'text', senderIsUser: true, senderId: 202, senderName: 'Spammer', text: 'Blocked 1', placeholderLabel: '', forwardFrom: '', linkTitle: '', containsUnreadMention: true },
    { id: 300, isOutgoing: false, contentType: 'text', senderIsUser: true, senderId: 202, senderName: 'Spammer', text: 'Blocked 2', placeholderLabel: '', forwardFrom: '', linkTitle: '', containsUnreadMention: false }
  ];

  const msgStore = Object.assign(new h.TestMessageStore(), {
    closed: false,
    isGroupFlag: true,
    isChannel: false,
    chatId: -1001,
    threadRootId: 0,
    forumTopicId: 0,
    directMessagesTopicId: 0,
    messages: rawEntries,
    viewedUpTo: 0,
    viewReceiptQueue: null,
    temporarilyRevealedIds: new Set(),
    filterCache: new Map(),
    users: h.users,
    client: h.client,
    viewedMentions: new Set(),
    manualUnreadClearSent: true
  });

  const effective = msgStore.markViewed(100, true);
  assert.equal(effective, 300, 'markViewed at tail must advance past trailing blocked messages 200 and 300');
  const viewReqs = h.sentRequests.filter((r) => r.req['@type'] === 'viewMessages');
  const sentIds = viewReqs.flatMap((r) => r.req['message_ids']);
  assert.ok(sentIds.includes(300), 'viewMessages must advance watermark to 300');
  assert.ok(sentIds.includes(200), 'viewMessages must mark blocked unread mention 200 as viewed');

  // All-blocked live tail (maxVisibleId=0, atLiveTail=true)
  h.sentRequests.length = 0;
  msgStore.messages = rawEntries.slice(1);
  msgStore.viewedUpTo = 0;
  msgStore.viewedMentions.clear();
  msgStore.filterCache.clear();
  assert.equal(msgStore.markViewed(0, false), 0, 'all-blocked non-tail must not advance');
  assert.equal(msgStore.markViewed(0, true), 300, 'all-blocked live tail must advance to 300');
  h.chats.close();
}

console.log('PASS: #258 message filter list preview fallback, Option A unread sync, notification suppression, and in-chat read watermark progression.');
