import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';
import { test } from 'node:test';

const imported = await import(process.env.TYPESCRIPT_MODULE || 'typescript');
const ts = imported.default || imported;

const sessionSource = fs.readFileSync(
  new URL('../entry/src/main/ets/pages/chat/ChatTimelineSession.ets', import.meta.url),
  'utf8'
);
const hostSource = fs.readFileSync(
  new URL('../entry/src/main/ets/pages/chat/ChatTimelineHost.ets', import.meta.url),
  'utf8'
);
const pageSource = fs.readFileSync(
  new URL('../entry/src/main/ets/pages/chat/ChatPage.ets', import.meta.url),
  'utf8'
);

const start = sessionSource.indexOf('  interceptTimelineTouch(');
assert.ok(start >= 0, 'interceptTimelineTouch method missing from ChatTimelineSession.ets');
const parsed = ts.createSourceFile('probe.ts', `class Probe {\n${sessionSource.slice(start)}`, ts.ScriptTarget.Latest, true);
const methods = [0, 1, 2].map(i => parsed.statements[0].members[i].getText(parsed)).join('\n');

const TouchType = { Down: 0, Up: 1, Move: 2, Cancel: 3 };
const HitTestMode = { Default: 0, Block: 1, BLOCK_DESCENDANTS: 5 };
const context = vm.createContext({ TouchType, HitTestMode });
vm.runInContext(
  ts.transpileModule(`class Probe { ${methods} } globalThis.Probe = Probe;`, {
    compilerOptions: { target: ts.ScriptTarget.ES2020 }
  }).outputText,
  context
);

function makeSession(panelOpenGetter, closeFn = () => {}) {
  const s = new context.Probe();
  s.bindings = panelOpenGetter === undefined ? null : {
    bottomPanelOpen: panelOpenGetter,
    closeBottomPanels: closeFn
  };
  return s;
}

test('interceptTimelineTouch blocks child bubbles on TouchType.Down when bottom panel is open', () => {
  const session = makeSession(() => true);
  assert.equal(session.interceptTimelineTouch({ type: TouchType.Down }), HitTestMode.Block);
});

test('interceptTimelineTouch allows child bubbles on TouchType.Down when bottom panel is closed', () => {
  const session = makeSession(() => false);
  assert.equal(session.interceptTimelineTouch({ type: TouchType.Down }), HitTestMode.Default);
});

test('interceptTimelineTouch returns HitTestMode.Default for non-Down events even while panel is open', () => {
  const session = makeSession(() => true);
  for (const type of [TouchType.Move, TouchType.Up, TouchType.Cancel]) {
    assert.equal(session.interceptTimelineTouch({ type }), HitTestMode.Default);
  }
});

test('interceptTimelineTouch safely falls back to HitTestMode.Default when bindings or getter are absent', () => {
  assert.equal(makeSession(undefined).interceptTimelineTouch({ type: TouchType.Down }), HitTestMode.Default);
  const partial = new context.Probe();
  partial.bindings = {};
  assert.equal(partial.interceptTimelineTouch({ type: TouchType.Down }), HitTestMode.Default);
});

test('dismissing the panel clears the intercept so the following bubble tap reaches child rows', () => {
  let emojiOpen = true;
  const session = makeSession(() => emojiOpen);
  assert.equal(session.interceptTimelineTouch({ type: TouchType.Down }), HitTestMode.Block);
  // Simulates handleTimelineTouch(Down) -> closeBottomPanels() -> setEmojiPanel(false).
  emojiOpen = false;
  assert.equal(session.interceptTimelineTouch({ type: TouchType.Down }), HitTestMode.Default);
});

test('dismissBottomPopupIfOpen and interceptTimelineOverlayTouch block and close open popups on Down', () => {
  let open = true;
  let closed = 0;
  const session = makeSession(() => open, () => { closed++; open = false; });
  assert.equal(session.interceptTimelineOverlayTouch({ type: TouchType.Up }), HitTestMode.Default);
  assert.equal(closed, 0);
  assert.equal(session.interceptTimelineOverlayTouch({ type: TouchType.Down }), HitTestMode.Block);
  assert.equal(closed, 1);
  assert.equal(open, false);
  assert.equal(session.dismissBottomPopupIfOpen(), false);
  assert.equal(session.interceptTimelineOverlayTouch({ type: TouchType.Down }), HitTestMode.Default);
});

test('ChatTimelineHost and ChatPage wire interceptTimelineTouch and unified bottomPanelOpen', () => {
  assert.ok(
    hostSource.includes('.onTouchIntercept((event: TouchEvent): HitTestMode => this.session.interceptTimelineTouch(event))') &&
      hostSource.includes('.onTouch((event: TouchEvent): void => { this.session.handleTimelineTouch(event); })') &&
      hostSource.includes('this.session.dismissBottomPopupIfOpen()') &&
      hostSource.includes('this.session.interceptTimelineOverlayTouch(event)'),
    'ChatTimelineHost must attach onTouchIntercept on List and guard timeline overlay pills'
  );
  assert.ok(
    pageSource.includes('bottomPanelOpen: (): boolean => this.bottomPanelOpen(),'),
    'ChatPage must pass bottomPanelOpen into timelineBindings'
  );
  assert.ok(
    !pageSource.includes('interceptKeyboardDismiss('),
    'ChatPage must not attach interceptKeyboardDismiss to the root HdsNavDestination'
  );
  assert.match(
    pageSource,
    /private bottomPanelOpen\(\): boolean \{[\s\S]*hasDismissibleBottomPopup\([\s\S]*emojiPanelVisible: this\.showEmojiPanel[\s\S]*\}/,
    'ChatPage.bottomPanelOpen() must delegate to hasDismissibleBottomPopup including showEmojiPanel'
  );
});
