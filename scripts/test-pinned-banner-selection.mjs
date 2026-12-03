// Replay the compiled banner subscription and controller. The host supplies viewport
// callbacks separately from taps so both TDLib response orders can be exercised.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const built = 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/';

function source(path) {
  return fs.readFileSync(built + path + '.ts', 'utf8');
}
function moduleBody(path) {
  return source(path).replace(/^import\b.*;\r?$/gm, '').replace(/^export /gm, '');
}
function namedDeclaration(path, name, method) {
  const ast = ts.createSourceFile(path, source(path), ts.ScriptTarget.Latest, true);
  const decl = ast.statements.find(n => n.name?.getText(ast) === name);
  return (method ? decl.members.find(n => n.name?.getText(ast) === method) : decl)
    .getText(ast).replace(/^export /, '');
}
function bannerExpression(renderCall) {
  const path = 'pages/chat/TopBanners';
  const ast = ts.createSourceFile(path, source(path), ts.ScriptTarget.Latest, true);
  function find(node) {
    if (ts.isCallExpression(node) && node.expression.getText(ast) === renderCall &&
      node.arguments[0]?.getText(ast).includes('this.topCard.pinnedReturnsToLatest')) {
      return node.arguments[0].getText(ast);
    }
    return ts.forEachChild(node, find);
  }
  const expression = find(ast);
  assert.ok(expression, renderCall + ' must expose the actual pinned action');
  return expression;
}
const script = ts.transpileModule([
  moduleBody('util/pinnedJump'), moduleBody('util/chatPageTuning'), moduleBody('util/pinnedScrollCollapse'),
  namedDeclaration('util/collapseAlbums', 'groupIndexOf'), moduleBody('pages/chat/LiveTopCardController'),
  'globalThis.Controller = LiveTopCardController;',
  'globalThis.Page = class {' + namedDeclaration('pages/chat/ChatPage', 'ChatPage', 'registerHeaderDerivedSubscriptions') + '}',
  'globalThis.Banner = class {text(){return '+bannerExpression('Text.create')+'} a11y(){return '+
    bannerExpression('Row.accessibilityText')+'}}'
].join('\n'), { compilerOptions: { target: ts.ScriptTarget.ES2020, experimentalDecorators: true } }).outputText;

const noop = () => {};
function fixture() {
  const timers = new Map();
  let timerId = 0, pins = [], listener;
  const globalPin = { hidden: false, manualEpoch: 0 };
  const state = { top: 249, groups: Array.from({ length: 401 }, (_, index) => ({
    head: { id: index + 1 }, memberIds: [index + 1]
  })) };
  class MockPinnedVisibility {
    get hidden() { return globalPin.hidden; }
    get manualEpoch() { return globalPin.manualEpoch; }
  }
  const ctx = vm.createContext({
    ObservedV2: ctor => ctor, Trace: noop, PinnedVisibility: MockPinnedVisibility,
    pinnedVisibilityFor: () => new MockPinnedVisibility(), KEY_HIDE_PINNED_DEFAULT: 'hidePinnedByDefault',
    setBoolean: (_key, value) => { globalPin.hidden = value; globalPin.manualEpoch++; }, logE: noop,
    str: (key, arg) => arg === undefined ? key : key + ': ' + arg,
    setTimeout(fn) { timers.set(++timerId, fn); return timerId; }, clearTimeout(id) { timers.delete(id); }
  });
  vm.runInContext(script, ctx);
  const controller = new ctx.Controller();
  const events = [];
  const store = { getPinnedEntries: () => pins, getPinnedLoadState: () => 'ready',
    subscribeSubtitle: noop, subscribeHeaderTitle: noop, subscribeHeaderAvatar: noop, subscribeReplyKeyboard: noop,
    subscribePinned(callback) { listener = callback; callback(''); return noop; } };
  controller.bind({ store: () => store, groups: () => state.groups, curStartIdx: () => state.top, chatId: () => 5,
    threadRootId: () => 0, prepareUserJump: () => controller.finishPinnedJump(),
    scrollToIndex: (index, id) => events.push(['jump', id, index]), flashAtIndex: noop,
    jumpToPinned: id => events.push(['load', id]), scrollToLatest: () => events.push(['latest']) });
  Object.assign(new ctx.Page(), { subscriptions: { set: noop }, topCard: controller }).registerHeaderDerivedSubscriptions(store);
  const banner = Object.assign(new ctx.Banner(), { topCard: controller });
  return { state, controller, events, banner,
    refresh(ids, suffix = '') {
      pins = ids.map(id => ({ id, preview: 'pin ' + id + suffix, senderId: 0, date: 0 }));
      listener(pins[0]?.preview ?? '');
    },
    viewport(topId) {
      state.top = state.groups.findIndex(g => g.head.id === topId);
      controller.updatePinnedFromScroll(state.top);
    },
    tap() {
      const before = events.length;
      controller.onPinnedTap();
      return events.length > before ? events.at(-1) : undefined;
    },
    settle() { for (const [id, fn] of timers) { timers.delete(id); fn(); } },
    shown() { return controller.pinnedPreview; }
  };
}

for (const pinsFirst of [true, false]) {
  const f = fixture();
  f.state.top = -1;
  if (pinsFirst) { f.refresh([300, 200, 100]); f.viewport(250); }
  else { f.viewport(250); f.refresh([300, 200, 100]); }
  assert.equal(f.shown(), 'pin 200');
  f.refresh([300, 200]); f.viewport(250);
  assert.equal(f.shown(), 'pin 200');
  assert.deepEqual(f.tap(), ['jump', 200, 199]);
}
{
  const f = fixture();
  f.viewport(400); f.refresh([300, 299, 298]);
  for (const id of [300, 299, 298]) {
    assert.equal(f.banner.text(), 'pin ' + id);
    assert.equal(f.banner.a11y(), 'cp_pinned_a11y: pin ' + id);
    assert.deepEqual(f.tap(), ['jump', id, id - 1]);
    assert.equal(f.tap(), undefined, 'busy drops duplicate clicks');
    f.viewport(id - 3);
    f.settle();
  }
  assert.equal(f.banner.text(), 'cp_return_latest');
  assert.equal(f.banner.a11y(), 'cp_return_latest');
  assert.deepEqual(f.tap(), ['latest']);
  f.settle();
  assert.equal(f.banner.text(), 'pin 300');
  f.viewport(295);
  f.controller.onPinnedUserScroll();
  assert.equal(f.shown(), 'pin 298');
  assert.deepEqual(f.tap(), ['jump', 298, 297]);
}
{
  const f = fixture();
  f.viewport(100); f.refresh([300]);
  assert.equal(f.banner.text(), 'pin 300');
  assert.deepEqual(f.tap(), ['jump', 300, 299], 'a single offscreen pin must jump on first tap');
  f.settle();
  assert.equal(f.banner.text(), 'cp_return_latest');
  assert.equal(f.banner.a11y(), 'cp_return_latest');
  f.refresh([300, 250]);
  assert.equal(f.banner.text(), 'pin 250', 'a newly added older pin becomes the next action');
  f.controller.onPinnedUserScroll();
  f.refresh([300]);
  assert.equal(f.banner.text(), 'pin 300');
  assert.deepEqual(f.tap(), ['jump', 300, 299]);
  f.settle();
  assert.deepEqual(f.tap(), ['latest']);
}
{
  const f = fixture();
  f.viewport(400); f.refresh([300, 200, 100]);
  f.tap(); f.settle();
  f.refresh([350, 300, 250, 200, 100], ' edited');
  assert.equal(f.shown(), 'pin 200 edited');
  f.refresh([350, 300, 250, 100]);
  assert.equal(f.shown(), 'pin 100');
  assert.deepEqual(f.tap(), ['jump', 100, 99]);
}
{
  const f = fixture();
  f.state.groups = [{ head: { id: 400 }, memberIds: [400] }];
  f.viewport(400); f.refresh([300, 200]);
  assert.deepEqual(f.tap(), ['load', 300]);
  f.controller.finishPinnedJump(123);
  assert.equal(f.shown(), 'pin 300');
  assert.equal(f.tap(), undefined, 'unrelated landing does not unlock the pending request');
  f.controller.finishPinnedJump();
  assert.deepEqual(f.tap(), ['load', 300], 'failure retries the same pin');
  f.controller.finishPinnedJump(300);
  assert.equal(f.shown(), 'pin 200');
  f.tap(); f.controller.resetTopCardState(); f.controller.finishPinnedJump(200);
  f.refresh([300, 200]); assert.equal(f.shown(), 'pin 300');
}
{
  const f = fixture();
  f.state.groups = [{ head: { id: 100 }, memberIds: [100, 101] }, { head: { id: 200 }, memberIds: [200] }];
  f.viewport(200); f.refresh([101]);
  assert.deepEqual(f.tap(), ['jump', 101, 0], 'preserve the selected member of an album');
}
{
  const f = fixture();
  f.viewport(400); f.refresh([300, 200]);
  assert.equal(f.controller.pinnedVisible(), true);
  assert.equal(f.controller.consumePinnedScrollDelta(40, 10000), true);
  f.controller.applyPinnedScrollCollapsed(true);
  assert.equal(f.controller.pinnedVisible(), false, 'downward scroll collapses pinned banner');
  // Clicking top button while scroll-collapsed re-shows without persisting manual hidden.
  f.controller.togglePinnedVisibility();
  assert.equal(f.controller.pinnedVisible(), true, 'top button re-shows scroll-collapsed pinned banner');
  // Clicking top button while visible manually hides; scrolling must never re-show it.
  f.controller.togglePinnedVisibility();
  assert.equal(f.controller.pinnedVisible(), false);
  assert.equal(f.controller.consumePinnedScrollDelta(-120, 20000), null);
  assert.equal(f.controller.consumePinnedScrollDelta(120, 21000), null);
  assert.equal(f.controller.pinnedVisible(), false, 'manual close suppresses scroll reveal');
}
console.log('Pinned banner selection passed (arrival order, refresh, traversal, manual scroll, load ownership and album IDs).');
