// Exercise the compiled menu builder and the real TDLib request/response path.
// ArkUI ForEach retains the item captured by a keyed subtree while that key survives.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const debugTree = process.env.REACTORS_COMPILED_ROOT ||
  'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets';
function compile(path) {
  const source = fs.readFileSync(path, 'utf8').replace(/^import [\s\S]*?;\s*$/gm, '').replace(/\bexport /g, '');
  return ts.transpileModule(source, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;
}
const program = ['util/reactions', 'util/reactorGroups', 'pages/chat/ReactorsMenu']
  .map(name => compile(debugTree + '/' + name + '.ts')).join('\n');
const messageEntryPath = debugTree + '/store/MessageEntry.ts';
const entry = ts.createSourceFile(messageEntryPath, fs.readFileSync(messageEntryPath, 'utf8'), ts.ScriptTarget.Latest, true);
const parser = entry.statements.find(node => ts.isFunctionDeclaration(node) && node.name?.text === 'reactionsFromInteraction');
assert.ok(parser, 'the fixture uses the same message parser as the chat timeline');
const parse = vm.runInNewContext(compile(debugTree + '/util/reactionSenders.ts') + '\n' +
  ts.transpileModule(parser.getText(entry).replace('export ', ''), {
    compilerOptions: { target: ts.ScriptTarget.ES2020 }
  }).outputText + '\nreactionsFromInteraction');
const settle = () => new Promise(resolve => setImmediate(resolve));

function fixture() {
  const menus = [], requests = [], toasts = [];
  const names = new Map([[10, 'Alice'], [20, 'Bea'], [30, 'Carl']]);
  const chatNames = new Map([[-40, 'Test Channel']]);
  let slot = 1, recording = [];
  const userStore = { displayName: id => names.get(id) ?? '', photoFileId: () => 0, ensure() {} };
  const chatStore = { entryOf: id => chatNames.has(id) ? { title: chatNames.get(id) } : undefined };
  function client() {
    return { send(req) { return new Promise((resolve, reject) => requests.push({ req, resolve, reject })); } };
  }
  let activeClient = client();
  class Content {
    constructor(_ui, builder, params) {
      this.builder = builder;
      this.items = new Map();
      this.update(params);
    }
    update(params) {
      this.output = [];
      recording = this.output;
      this.path = 'root';
      this.slot = 0;
      this.builder.call(this, params);
    }
    observeComponentCreation2(callback) { callback(0, true); }
    ifElseBranchUpdateFunction(_branch, callback) { callback(); }
    forEachUpdateFunction(_id, items, render, keyOf) {
      const path = this.path, slot = this.slot++;
      const list = path + '/' + slot;
      const prior = this.items.get(list) || new Map();
      const next = new Map();
      for (const [index, item] of items.entries()) {
        const key = keyOf(item, index);
        assert.ok(!next.has(key), 'siblings need distinct ForEach keys');
        const captured = prior.get(key) || item;
        this.path = list + '/' + key;
        this.slot = 0;
        render(captured, index);
        next.set(key, captured);
      }
      this.items.set(list, next);
      this.path = path;
      this.slot = slot + 1;
    }
    dispose() { this.disposed = true; }
  }
  const prompt = {
    async openMenu(content, _anchor, opts) { menus.push({ content, dismiss: opts.onDidDisappear }); },
    async closeMenu(content) { menus.find(m => m.content === content)?.dismiss(); }
  };
  const ui = { getPromptAction: () => prompt };
  const ctx = {
    ComponentContent: Content, wrapBuilder: builder => builder,
    getTdClient: () => activeClient, getActiveTdAccountSlot: () => String(slot),
    getUserStore: () => userStore, getChatStore: () => chatStore, logE() {},
    str: (key, ...args) => [key, ...args].join(' '), showToast: value => toasts.push(value),
    containerBlur() {}, overlayMaterial() {}, COLOR_BUBBLE_TEXT: '', COLOR_TEXT_SECONDARY: '', REACTOR_ROW_HEIGHT: 48,
    ViewV2: { create() {} }, ViewPU: { create() {} }, LiveUserAvatar: class {},
    ReactorSenderRow: class {
      constructor(_parent, { row }) { recording.push({ row }); }
    }
  };
  for (const symbol of ['Placement', 'BarState', 'Alignment', 'VerticalAlign', 'FlexAlign', 'Color',
    'ImageFit', 'TextAlign', 'TextOverflow', 'FontWeight', 'HorizontalAlign']) {
    ctx[symbol] = {};
  }
  for (const symbol of ['Scroll', 'Column', 'Row', 'Text', 'ForEach', 'Image', 'Divider', 'If', 'LoadingProgress']) {
    ctx[symbol] = new Proxy({}, { get(_target, method) {
      if (method !== 'create') return () => {};
      return value => {
        if (symbol === 'Text') recording.push({ text: String(value) });
        if (symbol === 'LoadingProgress') recording.push({ spinner: true });
      };
    } });
  }
  vm.runInNewContext(program, ctx);
  function open(messageId, reactions) {
    ctx.openReactorsMenu(ui, -100, messageId, 'reaction-arrow', reactions);
    assert.ok(menus.at(-1), 'the tap opens the menu');
    return menus.at(-1);
  }
  function request() {
    const pending = requests.shift();
    assert.equal(pending?.req['@type'], 'getMessageAddedReactions');
    return pending;
  }
  return { open, request, requests, toasts, switchAccount() { slot++; activeClient = client(); } };
}

function reaction(emoji = '👍', count = 1, recent = [], permission) {
  const details = { reactions: [{
    type: { '@type': 'reactionTypeEmoji', emoji }, total_count: count, is_chosen: true,
    recent_sender_ids: recent.map(id => ({ '@type': 'messageSenderUser', user_id: id }))
  }] };
  if (permission !== undefined) details.can_get_added_reactions = permission;
  return parse({ reactions: details })[0];
}
function added(id, emoji = '👍') {
  return { sender_id: id > 0 ? { '@type': 'messageSenderUser', user_id: id } : { '@type': 'messageSenderChat', chat_id: id },
    type: { '@type': 'reactionTypeEmoji', emoji }, date: 1764000000 };
}
function resolve(pending, ...reactions) { pending.resolve({ reactions, total_count: reactions.length, next_offset: '' }); }
function people(menu) {
  return menu.content.output.map(node => node.row?.name ?? node.text).filter(value =>
    ['Alice', 'Bea', 'Carl', 'Test Channel'].includes(value));
}
function loading(menu) { return menu.content.output.some(node => node.spinner); }

test('a server-only reaction group reaches the menu for the requested chat and message', async () => {
  const f = fixture(), menu = f.open(99, []);
  const pending = f.request();
  assert.deepEqual([pending.req.chat_id, pending.req.message_id, pending.req.offset, pending.req.limit], [-100, 99, '', 100]);
  resolve(pending, added(-40));
  await settle();
  assert.deepEqual(people(menu), ['Test Channel']);
});

test('delayed TDLib rows appear on the same first menu and match a second tap', async () => {
  const f = fixture(), reactions = [reaction()];
  const first = f.open(101, reactions);
  assert.deepEqual(people(first), []);
  assert.ok(loading(first), 'the cold menu indicates loading');
  resolve(f.request(), added(10));
  await settle();
  const firstNames = people(first);
  first.dismiss();
  const second = f.open(101, reactions);
  if (f.requests.length) { resolve(f.request(), added(10)); await settle(); }
  assert.deepEqual({ first: firstNames, second: people(second) }, { first: ['Alice'], second: ['Alice'] });
});

test('a message without a local reaction snapshot still shows a loader and resolves the server groups', async () => {
  const f = fixture(), menu = f.open(102, []);
  assert.ok(loading(menu), 'loading is visible outside the group loop');
  resolve(f.request(), added(-40, '❤️'), added(20));
  await settle();
  assert.deepEqual(people(menu), ['Test Channel', 'Bea']);
  assert.ok(!loading(menu));
});

for (const phase of ['empty', 'failed']) {
  test(phase + ' detail response leaves a visible status in the open menu', async () => {
    const f = fixture(), menu = f.open(103, []);
    const pending = f.request();
    if (phase === 'empty') resolve(pending);
    else pending.reject(new Error('request failed'));
    await settle();
    assert.ok(!menu.content.disposed, 'result is shown within the current menu');
    assert.ok(!loading(menu));
    assert.ok(menu.content.output.some(node => node.text?.trim()), 'inline status is readable');
  });
}

test('equal counts with changed recent members or a different account cannot reuse previous people', async () => {
  const f = fixture();
  const a = f.open(104, [reaction('👍', 1, [10])]);
  resolve(f.request(), added(10));
  await settle();
  a.dismiss();
  const b = f.open(104, [reaction('👍', 1, [20])]);
  assert.ok(!people(b).includes('Alice'));
  resolve(f.request(), added(20));
  await settle();
  assert.deepEqual(people(b), ['Bea']);
  b.dismiss();
  f.switchAccount();
  const c = f.open(104, [reaction('👍', 1, [20])]);
  resolve(f.request(), added(30));
  await settle();
  assert.deepEqual(people(c), ['Carl']);
});

test('visible recent senders appear immediately and the full server response replaces them on this menu', async () => {
  const f = fixture(), menu = f.open(107, [reaction('👍', 2, [10], true)]);
  assert.deepEqual(people(menu), ['Alice']);
  resolve(f.request(), added(20), added(30));
  await settle();
  assert.deepEqual(people(menu), ['Bea', 'Carl']);
  assert.deepEqual(menu.content.output.filter(n => n.row).map(n => [n.row.userId, n.row.date]),
    [[20, 1764000000], [30, 1764000000]]);
});

test('a missing permission on an older message waits for the server before showing identities', async () => {
  const f = fixture(), menu = f.open(108, [reaction('👍', 1, [10])]);
  assert.deepEqual(people(menu), []);
  resolve(f.request(), added(20));
  await settle();
  assert.deepEqual(people(menu), ['Bea']);
});

test('explicitly private reactions show no names and issue no details request', () => {
  const f = fixture(), menu = f.open(109, [reaction('👍', 1, [10], false)]);
  assert.deepEqual(people(menu), []);
  assert.ok(!loading(menu));
  assert.equal(f.requests.length, 0);
  assert.ok(menu.content.output.some(node => node.text && node.text !== '👍' && node.text !== '1'));
});

test('the first results page preserves groups not returned on that page and the remaining count', async () => {
  const f = fixture(), menu = f.open(110, [reaction('👍', 100), reaction('❤️', 3)]);
  f.request().resolve({ total_count: 103, reactions: [added(20)], next_offset: 'next' });
  await settle();
  const labels = menu.content.output.map(n => n.text).filter(Boolean);
  assert.deepEqual(labels, ['👍', '100', '❤️', '3', '+102']);
  assert.deepEqual(people(menu), ['Bea']);
});

test('paid stars, emoji stars and custom emoji with the same label retain separate people', async () => {
  const types = [
    { '@type': 'reactionTypePaid' }, { '@type': 'reactionTypeEmoji', emoji: '⭐' },
    { '@type': 'reactionTypeCustomEmoji', custom_emoji_id: '9007199254741001' },
    { '@type': 'reactionTypeCustomEmoji', custom_emoji_id: '9007199254741002' }
  ];
  const reactions = parse({ reactions: { reactions: types.map(type => ({ type, total_count: 1 })) } });
  const f = fixture(), menu = f.open(111, reactions);
  const ids = [10, 20, 30, -40];
  resolve(f.request(), ...types.map((type, i) => ({ ...added(ids[i]), type })).reverse());
  await settle();
  assert.deepEqual(people(menu), ['Alice', 'Bea', 'Carl', 'Test Channel']);
});

test('a dismissed request cannot close or notify over a newer menu', async () => {
  const f = fixture();
  const old = f.open(105, [reaction()]);
  const late = f.request();
  old.dismiss();
  const visible = f.open(106, [reaction()]);
  const current = f.request();
  late.reject(new Error('old request'));
  resolve(current, added(20));
  await settle();
  assert.deepEqual(f.toasts, []);
  assert.ok(!visible.content.disposed);
  assert.deepEqual(people(visible), ['Bea']);
});

test('a response from a previous account cannot fill a menu after a runtime switch', async () => {
  const f = fixture(), old = f.open(112, [reaction()]);
  const pending = f.request();
  f.switchAccount();
  const current = f.open(112, [reaction()]);
  const next = f.request();
  resolve(next, added(20));
  resolve(pending, added(10));
  await settle();
  assert.deepEqual(people(old), []);
  assert.deepEqual(people(current), ['Bea']);
});
