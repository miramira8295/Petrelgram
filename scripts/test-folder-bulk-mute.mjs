// Replay the folder snapshot, confirmation and actual TDLib notification-settings writes.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const source = file => readFileSync('entry/src/main/ets/' + file, 'utf8');
const actions = ts.createSourceFile('ChatActions.ts', source('store/ChatActions.ets'), ts.ScriptTarget.Latest, true);
const writeSettings = actions.statements.find(n => ts.isFunctionDeclaration(n) && n.name?.text === 'changeChatNotificationSettings');
assert.ok(writeSettings);
const program = ts.transpileModule((writeSettings.getText(actions) + '\n' + source('pages/chatlist/FolderMuteAction.ets'))
  .replace(/^import [\s\S]*?;\s*$/gm, '').replace(/\bexport /g, '') + '\nglobalThis.open = openFolderMute;', {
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
  const scopes = new Set(), failures = new Map(), queries = [], pages = [], reads = [];
  const f = { remaining: 1, loadOk: true, visible: true, excludeMuted: false,
    flushes: 0, flushSnapshot: async () => true };
  for (const id of ids) {
    const e = { kind: 'private', isMuted: false, usesDefaultMute: false };
    const raw = { type: 'private', notification_settings: {
      '@type': 'chatNotificationSettings', use_default_mute_for: false, mute_for: 0,
      use_default_sound: false, sound_id: String(id), disable_pinned_message_notifications: true
    } };
    records.set(id, raw); entries.set(id, e);
  }
  const store = { isListExhausted: () => f.remaining <= 0, async loadMore(list) {
    pages.push(list); f.remaining--; return f.loadOk;
  }, async flushChatListSnapshot() { f.flushes++; return await f.flushSnapshot(); },
    entryOf: id => entries.get(id) };
  const td = { async send(req) {
    if (req['@type'] === 'getChats') {
      queries.push({ key: req.chat_list, limit: req.limit });
      return f.result || { total_count: ids.length, chat_ids: ids.slice(0, req.limit) };
    }
    if (req['@type'] === 'getChat') {
      reads.push(req.chat_id);
      if (f.hold) { const signal = f.hold; f.hold = undefined; await signal.promise; }
      return records.get(req.chat_id);
    }
    assert.equal(req['@type'], 'setChatNotificationSettings');
    writes.push({ id: req.chat_id, values: { ...req.notification_settings } });
    const error = failures.get(req.chat_id);
    if (error) { failures.delete(req.chat_id); throw Object.assign(new Error('TD failed'), { code: error }); }
    records.get(req.chat_id).notification_settings = { ...req.notification_settings };
  } };
  f.client = td;
  const ctx = {
    getTdClient: () => f.client, getChatStore: () => store, getFolder: async () => ({excludeMuted: f.excludeMuted}),
    chatListOf: k => k, scopeOfKind: k => k, chatKindOf: k => k,
    usesDefaultMuteFrom: s => s.use_default_mute_for, isMutedFrom: s => s.mute_for > 0,
    effectiveMuted: (entry, scope) => entry.usesDefaultMute ? scope : entry.isMuted,
    SCOPE_PRIVATE: 'private', SCOPE_GROUP: 'group', SCOPE_CHANNEL: 'channel',
    getScopeSettings: async key => ({ muted: scopes.has(key) }), MUTE_LONG: 2147483647,
    setTimeout, clearTimeout, COLOR_TEXT_SECONDARY: 'secondary', COLOR_PRIMARY: 'primary',
    $r: s => s, str: (key, ...args) => [key, ...args].join('|'), showToast: msg => toasts.push(msg),
    showDialog: opt => { dialogs.push(opt); const d = deferred(); grants.push(d); return d.promise; }
  };
  vm.runInNewContext(program, ctx);
  return Object.assign(f, { entries, records, scopes, reads, writes, dialogs, toasts, grants, failures, queries, pages,
    open: () => ctx.open(7, 'Folder', () => f.visible), choose: (index, approve) => grants[index].resolve({index: approve ? 1 : 0}) });
}
test('complete snapshot, deduplicated submit, scoped/timed mute preservation and current settings', async () => {
  const ids = Array.from({length: 105}, (_, i) => i + 1);
  const f = fixture(ids);
  f.remaining = 22;
  f.excludeMuted = true;
  f.entries.get(3).isMuted = true;
  f.entries.get(4).usesDefaultMute = true;
  f.scopes.add('private');
  f.entries.delete(5);
  f.open(); f.open(); await turn();
  assert.deepEqual(f.queries.map(q => q.limit), [100, 105]);
  assert.equal(f.pages.length, 22);
  assert.equal(f.dialogs.length, 1);
  assert.equal(f.dialogs[0].message, 'folder_mute_confirm_message|103\nfolder_mute_exclude_note');
  ids.splice(0, ids.length); // Muting may empty a folder which excludes muted chats.
  f.records.get(6).notification_settings.mute_for = 1800; // Timed mute made after confirmation was prepared.
  f.records.get(7).notification_settings.sound_id = 'changed';
  f.choose(0, true); await turn();
  assert.equal(f.writes.length, 102);
  for (const id of [3, 4, 6]) assert.ok(f.writes.every(w => w.id !== id));
  assert.equal(f.writes.find(w => w.id === 7).values.sound_id, 'changed');
  assert.ok(f.writes.every(w => w.values.mute_for === 2147483647 && w.values.disable_pinned_message_notifications));
  assert.deepEqual(f.toasts, ['folder_mute_done|102']);
});
test('incomplete loads and incomplete native snapshots never reach confirmation', async () => {
  for (const mode of ['load', 'snapshot', 'duplicate']) {
    const f = fixture();
    if (mode === 'load') f.loadOk = false;
    if (mode === 'snapshot') f.result = {total_count: 4, chat_ids: [1, 2]};
    if (mode === 'duplicate') f.result = {total_count: 2, chat_ids: [1, 1]};
    f.open(); await turn();
    assert.deepEqual(f.toasts, ['folder_mute_load_failed']);
    assert.equal(f.dialogs.length + f.writes.length, 0);
  }
});
test('confirmation waits for newly unmuted chats in the worker mirror and aborts if the snapshot fails', async () => {
  for (const success of [true, false]) {
    const f = fixture([1]);
    f.entries.get(1).isMuted = true; // The TD record has mute_for=0; its update is awaiting worker delivery.
    const update = deferred();
    f.flushSnapshot = async () => {
      await update.promise;
      if (success) f.entries.get(1).isMuted = false;
      return success;
    };
    f.open(); await turn();
    assert.equal(f.flushes, 1);
    assert.equal(f.dialogs.length + f.writes.length + f.toasts.length, 0);
    update.resolve(); await turn();
    if (success) {
      assert.equal(f.dialogs[0].message, 'folder_mute_confirm_message|1');
      f.choose(0, true); await turn();
      assert.deepEqual(f.writes.map(w => w.id), [1]);
      assert.deepEqual(f.toasts, ['folder_mute_done|1']);
    } else {
      assert.equal(f.dialogs.length + f.writes.length, 0);
      assert.deepEqual(f.toasts, ['folder_mute_load_failed']);
    }
    assert.equal(f.flushes, 1);
  }
});
test('only failed or unstarted chats are retried after rate limiting', async () => {
  const f = fixture([1, 2, 3, 4, 5]);
  f.failures.set(2, 400); f.failures.set(4, 429);
  f.open(); await turn();
  f.choose(0, true); await turn();
  assert.deepEqual(f.writes.map(w => w.id), [1, 2, 3, 4]);
  assert.equal(f.dialogs[1].message, 'folder_mute_partial|2|3');
  f.choose(1, true); await turn();
  assert.deepEqual(f.writes.map(w => w.id), [1, 2, 3, 4, 2, 4, 5]);
  assert.deepEqual(f.toasts, ['folder_mute_done|5']);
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
