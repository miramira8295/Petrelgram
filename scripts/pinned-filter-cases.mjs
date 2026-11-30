import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const compiled = 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/';

function source(file) {
  return ts.createSourceFile(file, fs.readFileSync(compiled + file + '.ts', 'utf8'), ts.ScriptTarget.Latest, true);
}

function methods(file, name, wanted) {
  const ast = source(file);
  const cls = ast.statements.find(s => ts.isClassDeclaration(s) && s.name.text === name);
  return wanted.map(key => cls.members.find(m => ts.isMethodDeclaration(m) && m.name.getText(ast) === key)
    .getText(ast)).join('\n');
}

export function testFilteredPinTargets() {
  const page = source('pages/chat/ChatPage');
  function pinnedListAction(node) {
    if (ts.isPropertyAssignment(node) && node.name.getText(page) === 'onPinnedJump') {
      return node.initializer.getText(page);
    }
    return ts.forEachChild(node, pinnedListAction);
  }
  const code = [
    'globalThis.Page = class { selectInList(id) { (' + pinnedListAction(page) + ')(id); }' +
      methods('pages/chat/ChatPage', 'ChatPage', ['onReplyTap', 'jumpToPinned', 'landPendingJump']) + '}',
    'globalThis.Store = class {' + methods('store/MessageStore', 'MessageStore',
      ['revealFilteredMessage', 'isEntryBlocked', 'visibleMessages']) + '}'
  ].join('\n');
  const context = vm.createContext({
    getMessageFilterStore: () => ({ compiledForChat: () => ({}), getVersion: () => 1 }),
    messageMatchesFilter: row => row.text === 'hidden', logW() {}, JUMP_LANDING_GRACE_MS: 900,
    isResumeLanding: () => false, pushJump: value => value,
    groupIndexOf: (groups, id) => groups.findIndex(group => group.head.id === id)
  });
  vm.runInContext(ts.transpileModule(code, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText, context);
  for (const fromList of [false, true]) {
    for (const alreadyLoaded of [false, true]) {
      const target = { id: 503, text: 'hidden' };
      const other = { id: 502, text: 'hidden' };
      const plain = { id: 501, text: 'ordinary' };
      const requests = [], positions = [];
      const store = Object.assign(new context.Store(), {
        chatId: 1, isChannel: true, messages: alreadyLoaded ? [plain, other, target] : [plain, other],
        initialHistoryState: 'ready', temporarilyRevealedIds: new Set(), filterCache: new Map(),
        finishHistoryJumpAt() {}
      });
      const page = Object.assign(new context.Page(), {
        store, timeline: { groups: [], curBottomId: 501, resumeDividerId: 0 },
        pendingJumpId: 0, prepareUserJump() {}, beginJumpLanding() {},
        topCard: { finishPinnedJump() {} },
        scrollAndSettleJumpTarget(index) { positions.push(this.timeline.groups[index].head.id); }
      });
      store.notify = () => {
        page.timeline.groups = store.visibleMessages().map(head => ({ head }));
        page.landPendingJump(page.timeline.groups);
      };
      store.loadAround = (id, callback) => {
        requests.push(id);
        store.messages = [plain, other, target];
        store.notify();
        callback(true);
      };
      store.notify();
      if (fromList) { page.selectInList(target.id); } else { page.jumpToPinned(target.id); }
      assert.deepEqual(positions, [target.id]);
      assert.deepEqual(requests, alreadyLoaded ? [] : [target.id]);
      assert.equal(page.pendingJumpId, 0);
      assert.deepEqual(Array.from(store.visibleMessages(), m => m.id), [plain.id, target.id]);
    }
  }
}
