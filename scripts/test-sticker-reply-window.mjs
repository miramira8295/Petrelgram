// Exercise the callbacks ArkUI actually binds and MessageStore's send, update and paging paths.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { test } from 'node:test';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const compiled = 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets';
const codeRoot = process.env.PETREL_TEST_COMPILED_ROOT || compiled;
const read = (file, root = codeRoot) => fs.readFileSync(path.join(root, file + '.ts'), 'utf8');
function members(file, className) {
  const tree = ts.createSourceFile(file, read(file), ts.ScriptTarget.Latest, true);
  return new Map(tree.statements.find(node => ts.isClassDeclaration(node) && node.name.text === className)
    .members.filter(ts.isMethodDeclaration).map(node => [node.name.getText(tree), node]));
}
const page = members('pages/chat/ChatPage', 'ChatPage');
const store = members('store/MessageStore', 'MessageStore');
function callback(method, key) {
  let found;
  function visit(node) {
    if (!found && ts.isPropertyAssignment(node) && node.name.getText() === key && ts.isArrowFunction(node.initializer)) {
      found = node.initializer;
    } else {
      ts.forEachChild(node, visit);
    }
  }
  visit(page.get(method));
  assert.ok(found, method + '.' + key);
  return key + ' = ' + found.getText() + ';';
}
const realStore = ['sendSticker', 'sendCustomEmoji', 'sendAnimation', 'sendSavedAnimation', 'sendContent',
  'publishOutgoing', 'onNewMessage', 'onSendSucceeded', 'syncTailFromChatLast', 'historyRequest',
  'loadNewer', 'markUserDrivenAppend', 'upsertBatch', 'indexOf', 'wrapInputFile', 'onHistory', 'applyTopicScope'];
const realPage = ['sendSuggestedSticker', 'sendPickedSticker', 'sendPickerMessage', 'captureSendFollow', 'pickInlineResult'];
function productionFunction(file, name, root) {
  const tree = ts.createSourceFile(file, read(file, root), ts.ScriptTarget.Latest, true);
  return tree.statements.find(node => ts.isFunctionDeclaration(node) && node.name.text === name).getText().replace(/^export /, '');
}
const program = ts.transpileModule([
  productionFunction('store/BotApi', 'sendInlineResult', codeRoot),
  productionFunction('util/messageTopicScope', 'messageTopicObject', compiled),
  productionFunction('util/messageTopicScope', 'applyMessageTopicScope', compiled),
  read('util/liveTail', compiled).replace(/^export /gm, ''),
  read('util/historyWindowJoin', compiled).replace(/^export /gm, ''),
  'globalThis.MessageStore = class MessageStore {' + realStore.map(k => store.get(k).getText()).join('\n') + '}',
  'globalThis.Page = class {' + realPage.filter(k => page.has(k)).map(k => page.get(k).getText()).join('\n')
  + callback('stickerSetSheet', 'onPick') + ['onStickerPick', 'onCustomEmojiPick', 'onGifPick']
    .map(k => callback('bottomDrawerDock', k)).join('\n') + '}'
].join('\n'), { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;

const step = 1048576;
const message = (n, outgoing = false) => ({ id: n * step, rowId: n * step, isOutgoing: outgoing, chat_id: 7 });
const item = { fileId: 8, width: 132, height: 144, thumbPath: '', duration: 4, queryId: '123', resultId: '' };
const tick = () => new Promise(resolve => setImmediate(resolve));
const noop = () => {};
function make(gap = true) {
  const requests = [], pages = [], toasts = [];
  const context = vm.createContext({
    logE: noop, logW: noop, logI: noop, buildMessageEntry: m => ({ ...m }), recordMessageContentFileDcs: noop, noteOutgoingChat: noop,
    publishSendState: noop, rememberRecentSticker: noop, showToast: text => toasts.push(text), $r: x => x,
    ID_STEP: step, NEWER_GAP_TOLERANCE: 3, NEWER_GAP_RETRIES: 2, MIN_VISIBLE_INITIAL_MESSAGES: 10,
    getMessageFilterStore: () => ({ isEnabled: () => false }), animationShapeRejected: () => true,
    sendWithChatPermissions: (client, request) => new Promise((resolve, reject) => requests.push({ request, resolve, reject })),
    getTdClient: () => ({}), SendPermissionError: class extends Error {}, sendPermissionForType: () => 'sendOtherMessages'
  });
  vm.runInContext(program, context);
  const st = Object.assign(new context.MessageStore(), {
    chatId: 7, chatResolved: true, forumTopicId: 0, threadRootId: 0, directMessagesTopicId: 0,
    messages: [message(10), message(11)], chatLastMessageId: (gap ? 20 : 11) * step, hasMoreNewer: gap,
    initialHistoryState: 'ready', oldestId: 10 * step, historyPageSize: 3, newerLoadState: gap ? 'idle' : 'end',
    client: { send: (request) => new Promise(resolve => pages.push({ request, resolve })) },
    pendingTopicForSend: () => null, outsideTopicScope: () => false, scanKeyboardMarkup: noop,
    deferredOutgoing: [], deferOutgoingUntilLatest: false, retiredOutgoingIds: new Map(), sendStartedAt: new Map(), filterCache: new Map(),
    liveArrivals: new Set(), liveIncomingMediaIds: [], liveReadInboxId: 0, liveUnreadCount: 0, resolvePinned: noop,
    logWindowGap: noop, injectLastMessageAtTail: noop,
    upsert(m) { this.upsertBatch([m]); }, hydrateFromFileCache: m => m, rememberMessageUsers: noop, noteCustomEmoji: noop,
    carryLocalVideoAssets: noop, ensureKeyboardHistoryProbe: noop, acknowledgeInitialJoinService: noop,
    resolveReplies: noop, resolveForwardTitles: noop, requestPhotos: noop, resolveSenderAvatars: noop,
    resolveCommentAvatars: noop, notifySoon: noop, notify: noop
  });
  const view = Object.assign(new context.Page(), {
    setComposePayload(text, entities, source) {
      assert.equal(entities.length, 0); assert.equal(source, true); this.draft = text;
    },
    store: st, chatId: 7, threadRootId: 0, forumTopicId: 0, directMessagesTopicId: 0,
    inline: { queryId: () => '123', clear: noop }, stickerSetSheetOpen: true, composer: { replyToId: 10 * step, clearReply() { this.replyToId = 0; } },
    sendAccess: { check: () => true }, draft: '', sticker: { clearAfterSend: noop }, overlayState: { flyStickerGhost: noop },
    scheduleDraftSync: noop, scheduleBottomAfterLayout: noop, timeline: { atBottom: !gap, stayAtUnread: gap,
      followIntentEpoch: 0, scrollActionSeq: 0, armSelfSendFollow: noop,
      shouldFollowNewTail: () => !gap, canFollowTail: () => !gap }
  });
  return { st, view, requests, pages, toasts };
}
const picks = [
  ['贴纸包', view => view.onPick(item), 'inputMessageSticker'],
  ['面板贴纸', view => view.onStickerPick(item, 0, 0), 'inputMessageSticker'],
  ['联想贴纸', view => view.sendSuggestedSticker(item.fileId), 'inputMessageSticker'],
  ['自定义表情', view => view.onCustomEmojiPick('🌻', '1234'), 'inputMessageText'],
  ['保存的动图', view => view.onGifPick(item), 'inputMessageAnimation'],
  ['搜索的动图', view => view.onGifPick({ ...item, resultId: 'found' }), 'sendInlineQueryResultMessage'],
  ['内联机器人贴纸', view => view.pickInlineResult({ resultId: 's', kind: 'sticker' }), 'sendInlineQueryResultMessage']
];
for (const [name, pick, type] of picks) {
  test(name + '引用在请求中，服务端接受后释放回复栏', async () => {
    const f = make();
    f.st.forumTopicId = f.view.forumTopicId = 81;
    pick(f.view);
    assert.equal(f.requests[0].request.input_message_content?.['@type'] || f.requests[0].request['@type'], type);
    assert.equal(f.requests[0].request.topic_id?.forum_topic_id, 81);
    assert.equal(f.requests[0].request.reply_to?.message_id, 10 * step);
    assert.equal(f.view.composer.replyToId, 10 * step);
    f.requests[0].resolve(message(21, true));
    await tick();
    assert.equal(f.view.composer.replyToId, 0);
    assert.equal(f.view.timeline.atBottom, false);
    assert.equal(f.view.timeline.stayAtUnread, true);
  });
}
test('贴纸发送失败、切换目标和离开会话', async () => {
  for (const outcome of ['rejected', 'new-reply', 'closed', 'denied', 'plain']) {
    const f = make();
    if (outcome === 'denied') f.view.sendAccess.check = () => false;
    if (outcome === 'plain') f.view.composer.replyToId = 0;
    f.view.onPick(item);
    if (outcome === 'denied') {
      assert.equal(f.requests.length, 0);
      assert.equal(f.view.stickerSetSheetOpen, true);
      continue;
    }
    if (outcome === 'plain') assert.equal(f.requests[0].request.reply_to, undefined);
    if (outcome === 'new-reply') f.view.composer.replyToId = 11 * step;
    if (outcome === 'closed') f.view.store = null;
    if (outcome === 'rejected') f.requests[0].reject(new Error('denied'));
    else f.requests[0].resolve(message(21, true));
    await tick();
    assert.equal(f.view.composer.replyToId, { rejected: 10, 'new-reply': 11, closed: 10, plain: 0 }[outcome] * step);
    assert.equal(f.toasts.length, outcome === 'rejected' ? 1 : 0);
  }
});
test('动图兼容重发保留点击时的引用', async () => {
  const f = make();
  f.view.onGifPick(item);
  f.requests[0].reject(new Error('InputFile is not specified'));
  f.view.composer.replyToId = 11 * step;
  await tick();
  assert.equal(f.requests[1].request.reply_to?.message_id, 10 * step);
  f.requests[1].resolve(message(21, true));
  await tick();
  assert.equal(f.view.composer.replyToId, 11 * step);
});
for (const order of ['reply-push-ack', 'reply-ack-push', 'push-reply-ack', 'push-ack-reply', 'ack-push-reply', 'ack-reply-push']) {
  test('未读窗口发别人贴纸后从原位置逐页读到自己的消息 ' + order, async () => {
    const f = make();
    f.view.onPick(item);
    const pending = message(22, true), sent = message(21, true);
    pending.id = 20 * step + 1;
    for (const event of order.split('-')) {
      if (event === 'reply') { f.requests[0].resolve(pending); await tick(); }
      if (event === 'push') f.st.onNewMessage({ message: pending });
      if (event === 'ack') f.st.onSendSucceeded({ old_message_id: pending.id, message: sent });
      f.st.chatLastMessageId = sent.id;
      f.st.syncTailFromChatLast();
      assert.deepEqual(Array.from(f.st.messages, m => m.id / step), [10, 11]);
      assert.equal(f.st.hasMoreNewer, true);
      assert.equal(f.view.timeline.atBottom, false);
    }
    for (let anchor = 11; anchor < 21; anchor += 2) {
      assert.equal(f.st.loadNewer(true), true);
      const page = f.pages.at(-1);
      assert.equal(page.request.from_message_id, anchor * step);
      page.resolve({ messages: [anchor + 2, anchor + 1, anchor].map(n => message(n, n === 21)) });
      await tick();
    }
    assert.deepEqual(Array.from(f.st.messages, m => m.id / step), Array.from({ length: 12 }, (_, i) => 10 + i));
    assert.equal(f.st.hasMoreNewer, false);
  });
}
for (const atBottom of [true, false]) {
  test(atBottom ? '已在底部时显示贴纸并用回执替换临时行' : '窗口已加载到末尾，留在未读位置时不会强制滚到底', async () => {
    const f = make(false), pending = message(12, true), sent = message(13, true);
    f.view.timeline.atBottom = atBottom;
    f.view.timeline.stayAtUnread = !atBottom;
    f.view.onPick(item);
    f.st.onNewMessage({ message: pending });
    f.requests[0].resolve(pending);
    await tick();
    assert.deepEqual(Array.from(f.st.messages, m => m.id / step), [10, 11, 12]);
    f.st.onSendSucceeded({ old_message_id: pending.id, message: sent });
    assert.deepEqual(Array.from(f.st.messages, m => m.id / step), [10, 11, 13]);
    assert.equal(f.view.timeline.atBottom, atBottom);
    assert.equal(f.view.timeline.stayAtUnread, !atBottom);
  });
}

test('向下翻页追上尾部后，延迟返回的临时 ID 不会重复出现在列表中', async () => {
  const f = make();
  f.st.chatLastMessageId = 13 * step;
  f.view.onPick(item);
  const pending = message(12, true), sent = message(13, true);
  pending.id = 12 * step + 1;
  f.st.onSendSucceeded({ old_message_id: pending.id, message: sent });
  assert.equal(f.st.loadNewer(true), true);
  f.pages[0].resolve({ messages: [sent, message(12), message(11)] });
  await tick();
  assert.equal(f.st.hasMoreNewer, false);
  f.st.onNewMessage({ message: pending });
  f.requests[0].resolve(pending);
  await tick();
  assert.deepEqual(Array.from(f.st.messages, m => m.id / step), [10, 11, 12, 13]);
});
