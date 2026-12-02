// Replay the folder snapshot, confirmation and actual TDLib mark-as-read writes.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const source = file => readFileSync('entry/src/main/ets/' + file, 'utf8');
const factory = ts.createSourceFile('chatEntryFactory.ts', source('store/chatEntryFactory.ets'), ts.ScriptTarget.Latest, true);
const actions = ts.createSourceFile('ChatActions.ts', source('store/ChatActions.ets'), ts.ScriptTarget.Latest, true);
const pick = (ast, names) => names.map(name => {
  const node = ast.statements.find(n => (ts.isFunctionDeclaration(n) || ts.isInterfaceDeclaration(n)) && n.name?.text === name);
  assert.ok(node, name);
  return node.getText(ast);
}).join('\n');
const program = ts.transpileModule((
  pick(factory, ['messageIdOf', 'effectiveUnread']) + '\n' +
  pick(actions, ['ChatReadState', 'chatReadStateOf', 'chatNeedsMarkRead', 'markChatRead']) + '\n' +
  source('pages/chatlist/FolderReadAction.ets')
).replace(/^import [\s\S]*?;\s*$/gm, '').replace(/\bexport /g, '') + '\nglobalThis.open = openFolderMarkRead;', {
  compilerOptions: { target: ts.ScriptTarget.ES2020 }
}).outputText;
const turn = () => new Promise(resolve => setImmediate(resolve));

function deferred() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { promise, resolve };
}

function fixture(ids = [1, 2, 3]) {
  const dialogs = [], toasts = [], writes = [], grants = [], entries = new Map(), records = new Map();
  const failures = new Map(), queries = [], pages = [], reads = [], folderGets = [];
  const f = { remaining: 1, loadOk: true, visible: true, excludeRead: false,
    flushes: 0, flushSnapshot: async () => true };
  for (const id of ids) {
    const lastId = id * 100;
    const e = { id, unreadCount: 2, lastMessageId: lastId, isMarkedUnread: false, unreadMentionCount: 0 };
    const raw = {
      id,
      last_message: { id: lastId },
      unread_count: 2,
      last_read_inbox_message_id: lastId - 10,
      is_marked_as_unread: false,
      unread_mention_count: 0,
      unread_reaction_count: 0,
      unread_poll_vote_count: 0
    };
    records.set(id, raw);
    entries.set(id, e);
  }
  const store = {
    isListExhausted: () => f.remaining <= 0,
    async loadMore(list) { pages.push(list); f.remaining--; return f.loadOk; },
    async flushChatListSnapshot() { f.flushes++; return await f.flushSnapshot(); },
    entryOf: id => entries.get(id)
  };
  const td = {
    async send(req) {
      const kind = req['@type'];
      if (kind === 'getChats') {
        queries.push({ key: req.chat_list, limit: req.limit });
        return f.result || { total_count: ids.length, chat_ids: ids.slice(0, req.limit) };
      }
      if (kind === 'getChat') {
        reads.push(req.chat_id);
        if (f.hold) { const signal = f.hold; f.hold = undefined; await signal.promise; }
        return records.get(req.chat_id);
      }
      writes.push({ id: req.chat_id, type: kind, req: { ...req } });
      const error = failures.get(req.chat_id);
      if (error) { failures.delete(req.chat_id); throw Object.assign(new Error('TD failed'), { code: error }); }
      const rec = records.get(req.chat_id);
      if (kind === 'viewMessages') {
        rec.unread_count = 0;
        rec.last_read_inbox_message_id = req.message_ids[0];
      } else if (kind === 'toggleChatIsMarkedAsUnread') {
        rec.is_marked_as_unread = req.is_marked_as_unread;
      } else if (kind === 'readAllChatMentions') {
        rec.unread_mention_count = 0;
      } else if (kind === 'readAllChatReactions') {
        rec.unread_reaction_count = 0;
      } else if (kind === 'readAllChatPollVotes') {
        rec.unread_poll_vote_count = 0;
      }
      return { '@type': 'ok' };
    }
  };
  f.client = td;
  const ctx = {
    getTdClient: () => f.client,
    getChatStore: () => store,
    getFolder: async id => { folderGets.push(id); return { excludeRead: f.excludeRead }; },
    chatListOf: k => k,
    logW() {},
    setTimeout, clearTimeout, COLOR_TEXT_SECONDARY: 'secondary', COLOR_PRIMARY: 'primary',
    $r: s => s, str: (key, ...args) => [key, ...args].join('|'), showToast: msg => toasts.push(msg),
    showDialog: opt => { dialogs.push(opt); const d = deferred(); grants.push(d); return d.promise; }
  };
  vm.runInNewContext(program, ctx);
  return Object.assign(f, {
    entries, records, reads, writes, dialogs, toasts, grants, failures, queries, pages, folderGets,
    open: (folderId = 7, title = 'Folder') => ctx.open(folderId, title, () => f.visible),
    choose: (index, approve) => grants[index].resolve({ index: approve ? 1 : 0 })
  });
}

test('complete snapshot, deduplication, mixed unread flags, phantom suppression and excludeRead warning', async () => {
  const ids = Array.from({ length: 105 }, (_, i) => i + 1);
  const f = fixture(ids);
  f.remaining = 22;
  f.excludeRead = true;
  // Chat 2: manually marked unread only.
  Object.assign(f.entries.get(2), { unreadCount: 0, isMarkedUnread: true });
  Object.assign(f.records.get(2), { unread_count: 0, is_marked_as_unread: true });
  // Chat 3: unread mention only.
  Object.assign(f.entries.get(3), { unreadCount: 0, unreadMentionCount: 2 });
  Object.assign(f.records.get(3), { unread_count: 0, unread_mention_count: 2 });
  // Chat 4: unread messages + marked unread + mentions + reactions + poll votes.
  Object.assign(f.records.get(4), {
    is_marked_as_unread: true, unread_mention_count: 1, unread_reaction_count: 1, unread_poll_vote_count: 1
  });
  // Chat 5: completely read (must be skipped without getChat).
  Object.assign(f.entries.get(5), { unreadCount: 0, isMarkedUnread: false, unreadMentionCount: 0 });
  Object.assign(f.records.get(5), { unread_count: 0, last_read_inbox_message_id: 500 });
  // Chat 6: absent from mirror, unread in TDLib.
  f.entries.delete(6);
  // Chat 7: absent from mirror, phantom unread in TDLib (last_read >= last_message).
  f.entries.delete(7);
  Object.assign(f.records.get(7), { unread_count: 1, last_read_inbox_message_id: 700, last_message: { id: 700 } });
  // Chat 8: mirror lacks lastMessageId -> falls back to getChat.
  f.entries.get(8).lastMessageId = 0;

  f.open(); f.open(); await turn();
  assert.deepEqual(f.queries.map(q => q.limit), [100, 105]);
  assert.equal(f.pages.length, 22);
  assert.deepEqual(f.folderGets, [7]);
  assert.equal(f.dialogs.length, 1);
  assert.equal(f.dialogs[0].message, 'folder_read_confirm_message|103\nfolder_read_exclude_note');
  // Chat 5 was read in mirror; only missing/incomplete chats (6, 7, 8) queried during scan.
  assert.deepEqual(f.reads, [6, 7, 8]);

  // Reading removes chats from an excludeRead folder; chat 9 was already read elsewhere before confirm.
  ids.splice(0, ids.length);
  Object.assign(f.records.get(9), { unread_count: 0, last_read_inbox_message_id: 900 });
  f.choose(0, true); await turn();

  const typesOf = id => f.writes.filter(w => w.id === id).map(w => w.type);
  assert.deepEqual(typesOf(1), ['viewMessages']);
  assert.deepEqual(typesOf(2), ['toggleChatIsMarkedAsUnread']);
  assert.deepEqual(typesOf(3), ['readAllChatMentions']);
  assert.deepEqual(typesOf(4), [
    'viewMessages', 'toggleChatIsMarkedAsUnread', 'readAllChatMentions', 'readAllChatReactions', 'readAllChatPollVotes'
  ]);
  for (const id of [5, 7, 9]) { assert.deepEqual(typesOf(id), [], `chat ${id} must not be written`); }
  assert.deepEqual(typesOf(6), ['viewMessages']);
  assert.deepEqual(typesOf(8), ['viewMessages']);
  assert.deepEqual(f.toasts, ['folder_read_done|102']);
});

test('main All-Chats tab works without getFolder and reports already-read folders without a dialog', async () => {
  const f = fixture([1, 2]);
  f.open(0, 'All'); await turn();
  assert.deepEqual(f.folderGets, []);
  assert.deepEqual(f.pages, ['main']);
  assert.deepEqual(f.queries, [{ key: 'main', limit: 100 }]);
  assert.equal(f.dialogs[0].title, 'folder_read_confirm_title|All');
  assert.equal(f.dialogs[0].message, 'folder_read_confirm_message|2');
  f.choose(0, true); await turn();
  assert.deepEqual(f.writes.map(w => w.id), [1, 2]);
  assert.deepEqual(f.toasts, ['folder_read_done|2']);

  // Now mark mirror entries read too and verify empty-target toast.
  f.entries.get(1).unreadCount = 0;
  f.entries.get(2).unreadCount = 0;
  f.open(0, 'All'); await turn();
  assert.equal(f.dialogs.length, 1);
  assert.deepEqual(f.toasts, ['folder_read_done|2', 'folder_read_already']);
});

test('incomplete loads and incomplete native snapshots never reach confirmation', async () => {
  for (const mode of ['load', 'snapshot', 'duplicate']) {
    const f = fixture();
    if (mode === 'load') f.loadOk = false;
    if (mode === 'snapshot') f.result = { total_count: 4, chat_ids: [1, 2] };
    if (mode === 'duplicate') f.result = { total_count: 2, chat_ids: [1, 1] };
    f.open(); await turn();
    assert.deepEqual(f.toasts, ['folder_read_load_failed']);
    assert.equal(f.dialogs.length + f.writes.length, 0);
  }
});

test('confirmation waits for worker mirror flush and aborts if snapshot fails', async () => {
  for (const success of [true, false]) {
    const f = fixture([1]);
    f.entries.get(1).unreadCount = 0; // A new unread update is still waiting in worker delivery.
    const update = deferred();
    f.flushSnapshot = async () => {
      await update.promise;
      if (success) f.entries.get(1).unreadCount = 3;
      return success;
    };
    f.open(); await turn();
    assert.equal(f.flushes, 1);
    assert.equal(f.dialogs.length + f.writes.length + f.toasts.length, 0);
    update.resolve(); await turn();
    if (success) {
      assert.equal(f.dialogs[0].message, 'folder_read_confirm_message|1');
      f.choose(0, true); await turn();
      assert.deepEqual(f.writes.map(w => w.id), [1]);
      assert.deepEqual(f.toasts, ['folder_read_done|1']);
    } else {
      assert.equal(f.dialogs.length + f.writes.length, 0);
      assert.deepEqual(f.toasts, ['folder_read_load_failed']);
    }
    assert.equal(f.flushes, 1);
  }
});

test('only failed or unstarted chats are retried after rate limiting', async () => {
  const f = fixture([1, 2, 3, 4, 5]);
  f.failures.set(2, 400);
  f.failures.set(4, 429);
  f.open(); await turn();
  f.choose(0, true); await turn();
  assert.deepEqual(f.writes.map(w => w.id), [1, 2, 3, 4]);
  assert.equal(f.dialogs[1].message, 'folder_read_partial|2|3');
  assert.equal(f.dialogs[1].buttons[1].text, 'folder_read_retry_failed');
  f.choose(1, true); await turn();
  assert.deepEqual(f.writes.map(w => w.id), [1, 2, 3, 4, 2, 4, 5]);
  assert.deepEqual(f.toasts, ['folder_read_done|5']);
});

test('cancelling, dismissing a stale page or switching accounts during getChat causes no write', async () => {
  for (const mode of ['cancel', 'hidden', 'switch']) {
    const f = fixture();
    f.open(); await turn();
    if (mode === 'cancel') f.choose(0, false);
    if (mode === 'hidden') { f.visible = false; f.choose(0, true); }
    if (mode === 'switch') {
      const d = deferred(); f.hold = d;
      f.choose(0, true); await turn();
      f.client = { send() { assert.fail('request sent to other account'); } };
      d.resolve();
    }
    await turn();
    assert.equal(f.writes.length, 0);
    assert.deepEqual(f.toasts, []);
  }
});
