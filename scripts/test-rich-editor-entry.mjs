// Exercise the ArkUI compiler output with separate ordinary and post draft stores.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import { test } from 'node:test';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const compiled = 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/pages/chat';
function component(name, methods) {
  const file = compiled + '/' + name + '.ts';
  const ast = ts.createSourceFile(file, fs.readFileSync(file, 'utf8'), ts.ScriptTarget.Latest, true);
  const cls = ast.statements.find(node => ts.isClassDeclaration(node) && node.name.text === name);
  return 'globalThis.' + name + ' = class {\n' + methods.map(key => {
    const member = cls.members.find(node => ts.isMethodDeclaration(node) && node.name.getText(ast) === key);
    assert.ok(member, name + '.' + key);
    return member.getText(ast);
  }).join('\n') + '\n};';
}
const program = ts.transpileModule([
  component('ChatComposerInput', ['editorMenu', 'openRichEditor', 'commitPreview', 'visibleText']),
  component('AttachActions', ['runAttachAction']),
  component('ChatPage', ['openRichEditor','disposeRichEditor','ownsRichEditor','onRichDraft',
    'flushPostDraft','onCloudDraftUpdate','sendRichEditor','sendMarkdownPost','withSendLock'])
].join('\n'), { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;

function fixture() {
  const posts = new Map(), notifications = [], sends = [], ordinary = [];
  const state = { slot: 'a', parse: async () => ({ media: [] }), replyId: 0, loadFails: false };
  const client = { send: async request => ({ value: request.name === 'message_caption_length_max' ? '2048' : '4096' }) };
  const key = (...parts) => parts.join('/');
  const ctx = vm.createContext({
    unsavedPosts: new WeakMap(), $r: name => name, str: name => name, showToast: value => notifications.push(value),
    hasPendingDraftClear: () => false, sameComposeEntities: () => true,
    parseTdDraftMessage: value => value, hasPendingMedia: media => media.length > 0, getActiveTdAccountSlot: () => state.slot,
    conversationScopeKey: (_thread, topic) => topic ? 'forum:' + topic : 'chat',
    getTdClient: () => client, appFilesDir: () => '/app',
    accountRegistry: { directories: (base, slot) => ({databaseDirectory: base + '/' + slot}) },
    loadMarkdownPostDraft: (...scope) => {
      if (state.loadFails) throw new Error('unreadable post');
      return posts.get(key(...scope)) || '';
    },
    saveMarkdownPostDraft: (directory, chatId, scope, value) => {
      if (state.writeFails) throw new Error('storage full');
      posts.set(key(directory, chatId, scope), value);
    },
    pushSheetDismiss: () => () => {}, setTimeout: () => 1, clearTimeout: () => {},
    TextMenuItemId: { of: name => ({ name, equals(other) { return other.name === name; } }) },
    taskpool: { execute: (...args) => state.parse(...args) }, parseMarkdownRichWorker() {},
    resolveMarkdownRichMedia: async () => ({ '@type': 'inputMessageRichMessage', clear_draft: true }),
    requestOutcomeUncertain: () => false,
    MarkdownMediaResolver: class {
      beginSend() { return {adopt() {}, release:async () => {}, abandon() {}}; }
      async dispose() {}
    }
  });
  vm.runInContext(program, ctx);
  const page = Object.assign(new ctx.ChatPage(), {
    draft: 'ordinary', draftSync: { revision: 0, acceptCloudChange: () => true }, chatId: 24, forumTopicId: 7, draftAccountSlot: 'a', pendingMedia: [], richEditorSession: null,
    store: { sendRichMarkdownContentAsync: async (content, reply) => { sends.push([content, reply]); return 83; },
      retainMarkdownMediaForRetry: () => true },
    composer: {editingId: 0, editingKind: 'text', replyToId: 3, clearReply() { this.replyToId = 0; }},
    sendAccess: { check: () => true }, getUIContext: () => ({ getHostContext: () => ({}) }),
    captureSendFollow: () => () => {}, scheduleDraftSync() {},
    currentComposePayload: () => ({ text: 'ordinary', entities: [], parseMarkdown: true }),
    setComposePayload: (...values) => ordinary.push(values), doSend: async () => true
  });
  return { ctx, page, state, sends, posts, ordinary, notifications };
}

test('native menu retains copy and paste, opens only the custom command with the selected UTF-16 range', () => {
  const { ctx } = fixture();
  const opened = [], drafts = [];
  const input = Object.assign(new ctx.ChatComposerInput(), {
    editorText: 'A😀B', previewValue: '候', previewOffset: 3,
    onDraftChange: text => drafts.push(text), onOpenRichEditor: (...args) => opened.push(args),
    scheduleLinesRefresh() {}
  });
  const menu = input.editorMenu(), original = ['copy','paste'].map(name => ({ id: ctx.TextMenuItemId.of(name) }));
  const items = menu.onCreateMenu(original);
  assert.deepEqual(Array.from(items.slice(0, 2)), original);
  assert.equal(menu.onMenuItemClick(items[0], { start: 1, end: 3 }), false);
  assert.equal(menu.onMenuItemClick(items[2], { start: 1, end: 3 }), true);
  assert.deepEqual(opened, [[1, 3]]);
  assert.deepEqual(drafts, ['A😀候B']);
  // Verify primary-bar placement and deduplication across onCreateMenu/onPrepareMenu
  // when HarmonyOS supplies many system items (Cut/Copy/Paste/SelectAll/AI/Translate/Search).
  ctx.TextMenuItemId.CUT = ctx.TextMenuItemId.of('CUT');
  ctx.TextMenuItemId.COPY = ctx.TextMenuItemId.of('COPY');
  ctx.TextMenuItemId.PASTE = ctx.TextMenuItemId.of('PASTE');
  const fullMenu = input.editorMenu();
  const systemItems = [
    { id: ctx.TextMenuItemId.CUT }, { id: ctx.TextMenuItemId.COPY }, { id: ctx.TextMenuItemId.PASTE },
    { id: ctx.TextMenuItemId.of('SELECT_ALL') }, { id: ctx.TextMenuItemId.of('AI_WRITER') },
    { id: ctx.TextMenuItemId.of('TRANSLATE') }
  ];
  const created = fullMenu.onCreateMenu(systemItems);
  assert.equal(created[2].id.name, 'petrelgram.richEditor', 'MD/Rich item stays on the primary bar');
  const prepared = fullMenu.onPrepareMenu(created);
  assert.equal(prepared.filter(item => item.id.name === 'petrelgram.richEditor').length, 1, 'onPrepareMenu never duplicates');
  assert.equal(prepared[2].id.name, 'petrelgram.richEditor');
});

test('attachment entry opens a saved post without sending, inline entry restores ordinary text and selection', () => {
  const { ctx, page, sends, posts } = fixture();
  posts.set('/app/a/24/forum:7', 'saved');
  const actions = Object.assign(new ctx.AttachActions(), {
    host: { closeAttachPanel() {}, openRichEditor: () => page.openRichEditor(-1,-1,true) }
  });
  actions.runAttachAction('markdown');
  const post = page.richEditorSession;
  assert.equal(post.openPost, true);
  assert.equal(post.draft.text, 'ordinary');
  assert.equal(post.initialPostDraft, 'saved');
  page.disposeRichEditor(post);
  page.openRichEditor(1,3);
  assert.equal(page.richEditorSession.openPost, false);
  assert.equal(page.richEditorSession.start, 1);
  assert.equal(page.richEditorSession.end, 3);
  assert.equal(sends.length, 0);
});

test('dismiss flushes a post for its original account and topic, late events cannot touch a new editor', () => {
  const { page, state, posts, ordinary } = fixture();
  page.openRichEditor(-1,-1);
  const old = page.richEditorSession;
  page.onRichDraft(old, 'locally saved', [], true, true);
  state.slot = 'b';
  page.disposeRichEditor(old);
  assert.equal(posts.get('/app/a/24/forum:7'), 'locally saved');
  page.draftAccountSlot = 'b';
  page.forumTopicId = 9;
  page.openRichEditor(-1,-1);
  const current = page.richEditorSession;
  page.onRichDraft(old,'stale',[],false,false);
  page.disposeRichEditor(old);
  assert.equal(page.richEditorSession, current);
  assert.deepEqual(ordinary, []);
});

test('article success preserves the ordinary draft and passes the reply target and clear_draft=false', async () => {
  const { page, sends, ordinary, posts } = fixture();
  page.openRichEditor(-1,-1);
  assert.equal(await page.sendRichEditor(page.richEditorSession, '# title', [], true, false), true);
  assert.equal(sends.length, 1);
  assert.equal(sends[0][0].clear_draft, false);
  assert.equal(sends[0][1], 3);
  assert.equal(page.richEditorOpen, false);
  assert.equal(posts.get('/app/a/24/forum:7'), '');
  assert.deepEqual(ordinary, []);
});

test('an unpublished post survives rejection; an old in-flight parse cannot send after changing conversation', async () => {
  const { page, state, sends, posts } = fixture();
  page.openRichEditor(-1,-1);
  state.parse = async () => { throw new Error('parse rejected'); };
  const session = page.richEditorSession;
  assert.equal(await page.sendRichEditor(session, '# keep', [], true, false), false);
  assert.equal(page.richEditorOpen, true);
  assert.equal(posts.get('/app/a/24/forum:7'), '# keep');
  let complete;
  state.parse = () => new Promise(resolve => { complete = resolve; });
  const pending = page.sendRichEditor(session, '# updated', [], true, false);
  page.forumTopicId = 9;
  complete({media: []});
  assert.equal(await pending, false);
  assert.deepEqual(sends, []);
});

test('ordinary send preserves the authoring mode and an unsuccessful submission keeps the editor open', async () => {
  const { page, ordinary, state } = fixture();
  state.loadFails = true;
  page.openRichEditor(0, 0);
  const session = page.richEditorSession;
  assert.equal(session.allowPost, false);
  page.doSend = async () => false;
  const entities = [{offset: 0, length: 1, type: {'@type':'textEntityTypeBold'}}];
  assert.equal(await page.sendRichEditor(session, '**keep**', entities, false, true), false);
  assert.equal(page.richEditorOpen, true);
  assert.deepEqual(ordinary, [['**keep**', entities, true]]);
});

test('caption reads the account limit and a delayed option reply is ignored after switching documents', async () => {
  const { page } = fixture();
  page.pendingMedia = [{}];
  page.openRichEditor(-1,-1);
  assert.equal(page.richEditorSession.allowPost, false);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(page.richEditorLimit, 2048);
  page.disposeRichEditor(page.richEditorSession);
  page.openRichEditor(-1,-1);
  page.disposeRichEditor(page.richEditorSession);
  page.pendingMedia = [];
  page.openRichEditor(-1,-1);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(page.richEditorLimit, 4096);
});

test('failed local write retains the current post across closing and reopening the editor', () => {
  const { page, state, posts } = fixture();
  state.writeFails = true;
  page.openRichEditor(-1,-1);
  page.onRichDraft(page.richEditorSession, 'recover me', [], true, true);
  page.disposeRichEditor(page.richEditorSession);
  state.writeFails = false;
  page.openRichEditor(-1,-1,true);
  assert.equal(page.richEditorSession.initialPostDraft, 'recover me');
  page.disposeRichEditor(page.richEditorSession);
  assert.equal(posts.get('/app/a/24/forum:7'), 'recover me');
});

test('remote text and reply arrive together after closing an untouched editor; local edits take precedence', () => {
  for (const userEdited of [false,true]) {
    const { page } = fixture();
    page.forumTopicId = 0;
    page.replaceComposePayload = text => { page.draft = text; };
    page.restoreReplyDraft = id => { page.composer.replyToId = id; };
    page.openRichEditor(1,3);
    page.onCloudDraftUpdate({chat_id: 24, draft_message: {text:'remote', entities:[], replyToId:7}});
    assert.equal(page.draft, 'ordinary');
    assert.equal(page.composer.replyToId, 3);
    if (userEdited) page.draftSync.revision++;
    page.disposeRichEditor(page.richEditorSession, true);
    assert.equal(page.draft, userEdited ? 'ordinary' : 'remote');
    assert.equal(page.composer.replyToId, userEdited ? 3 : 7);
  }
});

test('the resizing system sheet owns the material, with reactive tabs, top formatting toolbar and two-way plain text', () => {
  const ui = fs.readFileSync(compiled + '/ComposerRichEditorSheet.ts','utf8');
  const render = ui.slice(ui.indexOf('    initialRender()'));
  const order = ['headerBar','modeTabs','formattingBar','visualEditor'].map(name => render.indexOf('this.' + name + '.bind(this)'));
  assert.ok(order[0] >= 0 && order.every((pos,i) => i === 0 || pos > order[i-1]), 'formattingBar renders above editor');
  const tabBody = ui.slice(ui.indexOf('    private tab('), ui.indexOf('    private modeTabs('));
  assert.match(tabBody, /this\.isTabSelected\(mode\)/, 'tab selection must be read reactively inside tab builder');
  assert.doesNotMatch(tabBody, /selected: boolean/, 'tab builder must not freeze selected boolean by value');
  const plainBody = ui.slice(ui.indexOf('    private plainEditor('), ui.indexOf('    private visualEditor('));
  assert.match(plainBody, /plainText/, 'plainEditor must use decoupled two-way plainText binding');
  const page = fs.readFileSync(compiled + '/ChatPage.ts','utf8');
  const start = page.indexOf('bindSheet({ value: this.richEditorOpen');
  const options = page.slice(start,page.indexOf('\n            });',start));
  assert.ok(start >= 0);
  assert.match(options,/keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE/);
  for (const name of ['overlayGlassFill','containerBlur','overlayMaterial']) {
    assert.ok(options.includes(name + "('dialog'"), name);
  }
  assert.match(options,/showClose: false/);
});
