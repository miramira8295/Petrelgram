// Replay account switching through Index and the real tab-stack and pending-nav modules.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const read = name => fs.readFileSync('entry/src/main/ets/' + name + '.ets', 'utf8');
const compile = source => ts.transpileModule(source, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;
const settle = () => new Promise(resolve => setImmediate(resolve));

function createRouter() {
  let active = 'A', releaseSwitch;
  const noop = () => {};
  const ctx = vm.createContext({
    AuthStage: { Ready: 1 }, accountRegistry: { all: () => ['A', 'B'].map(slotId => ({ slotId })), activeSlotId: () => active },
    switchAccountWithLiveWindow: slot => new Promise(resolve => { releaseSwitch = () => { active = slot; resolve(); }; }),
    AppStorage: { get: noop, setOrCreate: noop }, logW: noop, logE: noop, refreshNetworkState: noop,
    triggerBannerHardClear: noop, setBannerActiveAccountSlot: noop, getActiveTdAccountSlot: () => active,
    canPrefetchChat: () => false, isSplitByBreakpoint: () => false, routeScopeKey: () => '', setChatListRenderActive: noop,
    KEY_FORCE_SINGLE_COLUMN: '', KEY_WIDTH_BREAKPOINT: '', KEY_HEIGHT_BREAKPOINT: '', KEY_WINDOW_PORTRAIT: '', WIDTH_BP_SM: 0, HEIGHT_BP_LG: 0
  });
  for (const file of ['navStacks', 'pendingNav', 'notifySlot', 'splitRouting', 'chatNav', 'pendingNavFlush']) {
    const source = read('util/' + file).replace(/^import[\s\S]*?;\n/gm, '').replace(/^export /gm, '');
    vm.runInContext(compile(source), ctx, { filename: file });
  }
  const ast = ts.createSourceFile('Index.ts', read('pages/Index').replace('struct Index', 'class Index'), ts.ScriptTarget.Latest, true);
  const cls = ast.statements.find(node => ts.isClassDeclaration(node) && node.name?.text === 'Index');
  const methods = cls.members.filter(m => ['onTdSessionEpoch', 'onNotifyChat', 'consumeNotifyChat', 'clearNotifyTarget'].includes(m.name?.text));
  vm.runInContext(compile('globalThis.Index=class {' + methods.map(m => m.getText(ast)).join('\n') + '}'), ctx);
  const page = Object.assign(new ctx.Index(), { stage: 1, tdAccountSwitching: false,
    switchingForNotice: false, bindAuthService() { this.stage = 0; } });
  return { ctx, page, finish() { releaseSwitch(); }, active: () => active };
}
function stack() {
  const paths = [];
  return { paths, getAllPathName: () => paths.map(p => p.name), getParamByIndex: i => paths[i].param,
    pushPath: path => paths.push(path), size: () => paths.length, clear: () => { paths.length = 0; } };
}
function tap(page, slot, chat, message) {
  Object.assign(page, { pendingNotifySlotId: slot, pendingNotifyChatId: chat, pendingNotifyMessageId: message });
  page.onNotifyChat();
}
for (const registerFirst of [true, false]) {
  const env = createRouter(), { ctx, page } = env, old = stack(), next = stack();
  ctx.registerStack('chat', old);
  tap(page, 'B', 7, 10);
  page.tdAccountSwitching = true;
  page.onTdSessionEpoch();
  // The user taps a newer card while TDLib is replacing A. A's stale flush and
  // delayed teardown can arrive on either side of the new tree being built.
  tap(page, 'B', 9, 30);
  if (registerFirst) ctx.registerStack('chat', next);
  env.finish(); await settle();
  page.tdAccountSwitching = false; page.onNotifyChat();
  assert.equal(page.pendingNotifyChatId, 9);
  page.stage = 1; page.consumeNotifyChat();
  ctx.flushPendingNavs('chat', old);
  ctx.unregisterStack('chat', old);
  assert.equal(ctx.pendingNavCount(), registerFirst ? 0 : 1);
  if (!registerFirst) ctx.registerStack('chat', next);
  ctx.flushPendingNavs('chat', old);
  assert.equal(ctx.pendingNavCount(), registerFirst ? 0 : 1);
  ctx.flushPendingNavs('chat', next);
  assert.equal(ctx.stackOf('chat'), next);
  assert.equal(env.active(), 'B');
  assert.deepEqual(old.paths, []);
  assert.deepEqual(next.paths.map(p => [p.param.chatId, p.param.jumpTo]), [[9, 30]]);
  assert.equal(ctx.pendingNavCount(), 0);
  assert.equal(page.pendingNotifyChatId, 0);
}
console.log('PASS: notification across account switches with Ready before/after mount, stale flush/unmount and a newer card during switch');
