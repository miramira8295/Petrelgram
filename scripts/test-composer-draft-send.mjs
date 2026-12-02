// Replay the compiled composer and store against a TDLib-shaped draft service.
// Sending text deletes the stored server draft only when inputMessageText requests it.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import { testSendOptions } from './composer-send-options-cases.mjs';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const source = 'entry/src/main/ets/';
const built = 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/' + source;
function sourceFile(file) {
  return ts.createSourceFile(file, fs.readFileSync(file, 'utf8'), ts.ScriptTarget.Latest, true);
}
function methods(ast, name, wanted) {
  const cls = ast.statements.find(item => ts.isClassDeclaration(item) && item.name.text === name);
  return wanted.map(key => cls.members.find(item => ts.isMethodDeclaration(item) &&
    item.name.getText(ast) === key).getText(ast)).join('\n');
}
function draftChangeProperty(node) {
  if (ts.isPropertyAssignment(node) && node.name.getText() === 'onDraftChange') { return node; }
  return ts.forEachChild(node, draftChangeProperty);
}
const utility = file => fs.readFileSync(source + file + '.ets', 'utf8')
  .replace(/^import\s[\s\S]*?;\r?\n/gm, '').replace(/\bexport /g, '');
const permissions = sourceFile(built + 'store/SendPermissionApi.ts');
const pageSource = sourceFile(built + 'pages/chat/ChatPage.ts');
const dispatch = permissions.statements.find(item => ts.isFunctionDeclaration(item) &&
  item.name?.text === 'sendWithChatPermissions').getText(permissions).replace(/^export /, '');
const replay = ts.transpileModule([
  utility('util/draftCache'), utility('store/DraftStore'), utility('util/composeMarkdown'),
  utility('util/messageTopicScope'), utility('util/pendingDraftClear'), utility('util/mentionEntities'), dispatch,
  utility('util/composerMode'), 'const clearReplyMode = clearReply, cancelEditMode = cancelEdit;',
  utility('pages/chat/ComposerSession').replace(/@(?:ObservedV2|Trace)\s*/g, '') + '\nglobalThis.Composer = ComposerSession;',
  utility('pages/chat/ComposerDraftSync') + '\nglobalThis.DraftSync = ComposerDraftSync;',
  'globalThis.Page = class { type(value) { ({' + draftChangeProperty(pageSource).getText() +
    '}).onDraftChange(value); }' + methods(pageSource, 'ChatPage',
    ['currentComposePayload', 'setComposePayload', 'replaceComposePayload', 'draftStorageScope', 'doSend', 'scheduleDraftSync', 'persistDraftAndViewport', 'restoreServerDraft',
      'onCloudDraftUpdate', 'shareHost', 'sendBotCommand', 'showSendOptions']) + '}',
  'globalThis.Store = class {' + methods(sourceFile(built + 'store/MessageStore.ts'), 'MessageStore',
    ['saveDraft', 'sendAsync', 'sendMedia', 'sendMediaChecked', 'sendAnimations', 'sendOneAnimation',
      'mediaInputContent', 'animationInputContent', 'localFile', 'wrapInputFile', 'sendDocumentAsync', 'sendAudioAsync']) +
      '} ; globalThis.MessageStore = globalThis.Store;',
  'globalThis.ChatList = class {' + methods(sourceFile(built + 'store/ChatStore.ts'), 'ChatStore',
    ['onChatDraftMessage', 'onNewChat']) + '}'
].join('\n'), { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;

const noop = () => {};
const flush = () => new Promise(resolve => setImmediate(resolve));
function fixture() {
  let now = 1000000;
  let nextTimer = 0;
  let cloud;
  let permission = Promise.resolve();
  const timers = new Map(), saved = [], sent = [], requests = [], toasts = [], pending = [];
  const client = {
    async send(request) {
      switch (request['@type']) {
        case 'setChatDraftMessage':
          cloud = request.draft_message;
          saved.push(cloud?.content?.text?.text ?? '');
          return {};
        case 'parseMarkdown': {
          const ft = request.text;
          assert.equal(ft.text, '**literal**');
          return { '@type': 'formattedText', text: 'literal',
            entities: [{ offset: 0, length: 7, type: { '@type': 'textEntityTypeBold' } }] };
        }
        case 'getChat': return { draft_message: cloud };
        case 'sendMessage': {
          const content = request.input_message_content;
          requests.push(request);
          sent.push(content);
          if (content.clear_draft === true) { cloud = undefined; }
          await new Promise((resolve, reject) => { pending.push({ resolve, reject }); });
          return { id: 42 };
        }
        default: throw new Error('Unexpected request ' + request['@type']);
      }
    }
  };
  const ctx = vm.createContext({
    Date: class extends Date { constructor() { super(now); } static now() { return now; } },
    setTimeout(fn, ms) {
      timers.set(++nextTimer, { when: now + ms, fn }); return nextTimer;
    }, clearTimeout(id) { timers.delete(id); },
    KEY_DRAFT_CACHE: 'drafts', AppStorage: { get: noop, setOrCreate: noop }, setString: noop,
    hasPendingMedia: () => false, accountRegistry: { activeSlotId: () => 'primary', all: () => [{ slotId: 'primary' }] }, noteOutgoingChat: noop, isAnimationPath: name => name.endsWith('.gif'),
    getTdClient: () => client, requireSendPermissions: () => permission,
    sendPermissionForType: () => 'sendMessages', showSendPermissionError: noop,
    buildMessageEntry: message => ({ id: message.id }), logW: noop, logE: noop, $r: key => key, str: key => key,
    showToast: msg => toasts.push(msg)
  });
  vm.runInContext(replay, ctx);
  const makeStore = () => Object.assign(new ctx.Store(), {
    chatId: -1001, forumTopicId: 0, threadRootId: 0, directMessagesTopicId: 0,
    applyTopicScope: noop, client, pendingTopicForSend: () => null,
    sendStartedAt: new Map(), retiredOutgoingIds: new Map(), publishOutgoing: noop, resolveReplies: noop, notifySoon: noop,
    getHasMoreNewer: () => false, resetTypingThrottle: noop, notifyTyping: noop, cancelTyping: noop
  });
  const store = makeStore();
  const chatList = Object.assign(new ctx.ChatList(), { client });
  const makePage = (store) => Object.assign(new ctx.Page(), {
    composer: new ctx.Composer(), draftAccountSlot: 'primary',
    timeline: { armSelfSendFollow: () => 1, clearSelfSendFollow: noop },
    command: { clearItems: noop, closeMenu: noop },
    mention: { clear: noop, readPendingNameMentions: () => [], clearPendingNameMentions: noop,
      restorePendingNameMentions: noop },
    chatId: store.chatId, forumTopicId: 0, threadRootId: 0, directMessagesTopicId: 0,
    draft: ctx.localDraft(store.chatId), store, restoreReplyDraft: noop,
    exitViewerLandscape: noop, captureScrollResume: noop, draftSync: new ctx.DraftSync(),
    composerFocused: true, updateSuggestions: noop,
    captureSendFollow: () => noop, withSendLock: task => task()
  });
  const page = makePage(store);
  function restorePage() {
    const reopened = makePage(makeStore());
    const local = ctx.localDraftRecord(store.chatId);
    reopened.replaceComposePayload(local.text, local.entities, local.parseMarkdown);
    reopened.restoreServerDraft();
    return reopened;
  }
  return {
    page, store, saved, sent, requests, toasts, nowMs: () => now, ctx, restorePage,
    cloudFormatted: () => cloud?.content?.text,
    type: value => page.type(value),
    advance(ms) {
      now += ms;
      for (const [id, timer] of timers) {
        if (timer.when <= now) { timers.delete(id); timer.fn(); }
      }
    },
    cloudText() { return cloud?.content?.text?.text ?? ''; },
    preview() { return ctx.localDraftPreview(store.chatId); },
    deliverChatSnapshot() {
      chatList.onNewChat({ '@type': 'updateNewChat', chat: { id: store.chatId, draft_message: cloud } });
    },
    deliverClear(remoteChange = false) {
      if (remoteChange) { cloud = undefined; }
      const update = { '@type': 'updateChatDraftMessage', chat_id: store.chatId };
      chatList.onChatDraftMessage(update);
      page.onCloudDraftUpdate(update);
    },
    delayPermission() {
      let release;
      permission = new Promise(resolve => { release = resolve; });
      return release;
    },
    async finish(succeed = true) {
      await flush();
      const next = pending.shift();
      assert.ok(next, 'expected a pending sendMessage');
      if (succeed) { next.resolve(); } else { next.reject(new Error('send failed')); }
      await flush();
    },
    async leaveAndReopen() {
      page.persistDraftAndViewport();
      const preview = ctx.localDraftPreview(store.chatId);
      const reopened = restorePage();
      await flush();
      return [preview, reopened.draft];
    }
  };
}
for (const pauseAfter of ['', 'a', 'ab', 'abc']) {
  const f = fixture();
  for (const text of ['a', 'ab', 'abc']) {
    f.type(text);
    f.advance(text === pauseAfter ? 1300 : 100);
  }
  assert.deepEqual(f.saved, pauseAfter ? [pauseAfter] : []);
  f.page.doSend();
  await f.finish();
  assert.equal(f.sent[0].text.text, 'abc');
  assert.equal(f.sent[0].clear_draft, true);
  assert.equal(f.cloudText(), '');
  assert.deepEqual(await f.leaveAndReopen(), ['', ''], 'saved prefix: ' + pauseAfter);
}

for (const sideSend of ['share', 'command']) {
  const f = fixture();
  f.type('unfinished');
  f.advance(1300);
  if (sideSend === 'share') { void f.page.shareHost(f.store).sendText('shared'); }
  else { f.page.sendBotCommand('/help'); }
  await f.finish();
  assert.notEqual(f.sent[0].clear_draft, true);
  assert.equal(f.cloudText(), 'unfinished');
  assert.deepEqual(await f.leaveAndReopen(), ['unfinished', 'unfinished']);
}

for (const nextDraft of ['', 'new message']) {
  const f = fixture();
  f.type('abc'); f.advance(1300);
  f.page.doSend();
  if (nextDraft) { f.type(nextDraft); }
  await f.finish(false);
  assert.equal(f.toasts.length, 1, 'send failure reports the preserved draft');
  assert.equal(f.page.draft, nextDraft || 'abc');
  f.advance(1300);
  assert.equal(f.cloudText(), nextDraft || 'abc', 'the preserved draft syncs while the page stays open');
  assert.deepEqual(await f.leaveAndReopen(), [nextDraft || 'abc', nextDraft || 'abc']);
}
{
  const f = fixture();
  const release = f.delayPermission();
  f.type('abc'); f.advance(1300);
  f.page.doSend();
  await flush();
  assert.equal(f.sent.length, 0);
  f.type('next draft'); f.advance(1300);
  assert.equal(f.cloudText(), 'next draft');
  release();
  await f.finish();
  assert.equal(f.sent[0].text.text, 'abc');
  assert.equal(f.cloudText(), 'next draft', 'an older send cannot erase a newer, already-synced draft');
}
{
  const f = fixture();
  f.type('abc'); f.advance(1300);
  f.page.doSend();
  await flush();
  assert.equal(f.cloudText(), '');
  f.type('next draft');
  f.page.composerFocused = false;
  f.deliverClear();
  assert.equal(f.page.draft, 'next draft', 'a delayed clear echo must not replace pending local input after blur');
  await f.finish();
  f.advance(1300);
  assert.equal(f.cloudText(), 'next draft');
}
{
  const f = fixture();
  f.type('first'); f.page.doSend();
  await flush();
  assert.equal(f.sent.length, 1);
  f.type('next draft'); f.advance(1300);
  f.page.composerFocused = false;
  f.deliverClear();
  assert.deepEqual([f.preview(), f.page.draft, f.cloudText()], ['next draft', 'next draft', 'next draft'],
    'the earlier send clear echo cannot erase newer synchronized input on either surface before acknowledgement');
  await f.finish();
  f.deliverClear(true);
  assert.deepEqual([f.preview(), f.page.draft, f.cloudText()], ['', '', ''],
    'a subsequent clear on another device updates the chat list and the open composer');
}
{
  const f = fixture();
  const release = f.delayPermission();
  f.type('ab'); f.advance(1300); f.type('abc');
  f.page.doSend();
  await flush();
  assert.equal(f.sent.length, 0);
  assert.equal(f.cloudText(), 'ab');
  f.deliverChatSnapshot();
  assert.equal(f.preview(), '', 'a chat snapshot cannot seed an outgoing draft back into the conversation list');
  assert.deepEqual(await f.leaveAndReopen(), ['', ''], 'reopening during a permission check ignores the old prefix');
  release();
  await f.finish();
  assert.equal(f.cloudText(), '');
}
{
  const f = fixture();
  f.type('abc'); f.advance(1300);
  f.page.restoreServerDraft();
  f.page.doSend();
  await f.finish();
  assert.equal(f.page.draft, '', 'a getChat reply captured before send cannot restore the sent text');
}
{
  const f = fixture();
  f.type('first'); f.page.doSend();
  f.type('second'); f.page.doSend();
  await f.finish(false);
  assert.equal(f.page.draft, '', 'a late failure cannot restore an older message after a second send');
  await f.finish();
}
{
  const f = fixture();
  const kind = { '@type': 'textEntityTypeBold' };
  const bold = { offset: 3, length: 2, type: kind };
  f.page.setComposePayload(' 😀好呀 ', [bold], false);
  f.advance(1300);
  assert.deepEqual(JSON.parse(JSON.stringify(f.cloudFormatted().entities)), [bold]);
  const reopened = f.restorePage();
  await flush();
  assert.equal(reopened.currentComposePayload().parseMarkdown, false);
  assert.deepEqual(JSON.parse(JSON.stringify(reopened.currentComposePayload().entities)), [bold]);
  const failed = f.page.doSend();
  await f.finish(false);
  assert.equal(await failed, false);
  assert.equal(f.sent[0].text.text, ' 😀好呀 ', 'a finalized rich document preserves both edge spaces');
  assert.equal(f.sent[0].text.entities[0].offset, 3);
  assert.equal(f.page.currentComposePayload().entities[0].offset, 3, 'the editable draft retains its original offsets');
  f.page.setComposePayload(' 😀好呀 ', [], false);
  f.advance(1300);
  assert.equal(f.cloudFormatted().entities.length, 0, 'a format-only change syncs');
  assert.equal(f.restorePage().currentComposePayload().parseMarkdown, false, 'a rich draft can contain entirely literal text');
  f.page.setComposePayload(' 😀好呀 ', [bold], true);
  const rawSend = f.page.doSend();
  await f.finish();
  assert.equal(await rawSend, true);
  assert.equal(f.sent.at(-1).text.entities[0].offset, 2, 'source trimming shifts UTF-16 entities around an astral character');
}
{
  const { ctx } = fixture();
  const bold = [{ offset: 0, length: 1, type: { '@type': 'textEntityTypeBold' } }];
  ctx.rememberLocalDraft(7, 'A', 10, bold, false, 'primary/chat');
  ctx.rememberLocalDraft(7, 'B', 11, [], true, 'other/chat');
  ctx.rememberLocalDraft(7, 'C', 12, [], true, 'primary/forum:9');
  assert.equal(ctx.localDraftRecord(7, 'primary/chat').entities.length, 1);
  assert.equal(ctx.localDraftRecord(7, 'other/chat').text, 'B');
  assert.equal(ctx.localDraftRecord(7, 'primary/forum:9').text, 'C');
  ctx.syncCloudDraft(7, 'A', 13, bold, 'primary/chat');
  assert.equal(ctx.localDraftRecord(7, 'primary/chat').parseMarkdown, false);
}
{
  const f = fixture();
  const requests = [];
  const bold = { offset: 0, length: 4, type: { '@type': 'textEntityTypeBold' } };
  Object.assign(f.store, {
    messages: [], deferredOutgoing: [], rememberLocalMedia: entry => entry, requestPhotos: noop,
    async sendContent(content) { requests.push({ input_message_content: content }); return 1; },
    client: { async send(request) {
      if (request['@type'] === 'parseMarkdown') {
        return { '@type': 'formattedText', text: 'bold', entities: [bold] };
      }
      requests.push(request);
      return request['@type'] === 'sendMessageAlbum' ? { messages: [] } : { id: 1 };
    } }
  });
  const photo = { path: 'a.jpg', isVideo: false }, video = { path: 'v.mp4', isVideo: true };
  const gif = { path: 'a.gif', isVideo: false };
  for (const selection of [[gif], [photo], [video], [gif, photo, video]]) {
    requests.length = 0;
    await f.store.sendMedia(selection, '**bold**', 20, [], true);
    const contents = requests.flatMap(request => request.input_message_contents ?? [request.input_message_content]);
    const captions = contents.filter(content => content.caption).map(content => content.caption);
    assert.equal(captions.length, 1);
    assert.equal(captions[0].text, 'bold');
    assert.equal(captions[0].entities[0].type['@type'], 'textEntityTypeBold');
  }
  for (const method of ['sendAudioAsync', 'sendDocumentAsync']) {
    requests.length = 0;
    await f.store[method]('local', 'bold', [bold], false);
    assert.equal(requests[0].input_message_content.caption.entities[0].length, 4);
  }
}
{
  const f = fixture();
  const mention = { offset: 0, length: 4, type: { '@type': 'textEntityTypeMentionName', user_id: 3 } };
  f.page.setComposePayload('John', [mention], false);
  f.page.mention.readPendingNameMentions = () => [{ name: 'John', userId: 3 }];
  assert.equal(f.page.currentComposePayload().entities.length, 1, 'restored and picked mentions do not duplicate');
  f.page.setComposePayload('John!', [], true);
  const send = f.page.doSend(0, true);
  await f.finish();
  assert.equal(await send, true);
  assert.equal(f.sent[0].text.entities[0].type.user_id, 3);
}
await testSendOptions(fixture);
console.log('PASS: ordinary, silent and scheduled text sends handle draft sync, side sends, late replies and subsequent input.');
