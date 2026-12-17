import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';
import { test } from 'node:test';

const imported = await import(process.env.TYPESCRIPT_MODULE || 'typescript');
const ts = imported.default || imported;

const pageSource = fs.readFileSync(new URL('../entry/src/main/ets/pages/chat/ChatPage.ets', import.meta.url), 'utf8');
const sessionSource = fs.readFileSync(new URL('../entry/src/main/ets/pages/chat/ChatTimelineSession.ets', import.meta.url), 'utf8');
const dismissSource = fs.readFileSync(new URL('../entry/src/main/ets/util/chatBottomDismiss.ets', import.meta.url), 'utf8');
const slotSource = fs.readFileSync(new URL('../entry/src/main/ets/util/bottomSlot.ets', import.meta.url), 'utf8');

function extractMethod(src, name) {
  const idx = src.indexOf(`  ${name}(`);
  const privIdx = src.indexOf(`  private ${name}(`);
  const start = idx >= 0 ? idx : privIdx;
  assert.ok(start >= 0, `Method ${name} not found`);
  const parsed = ts.createSourceFile(`${name}.ts`, `class Probe {\n${src.slice(start)}`, ts.ScriptTarget.Latest, true);
  return parsed.statements[0].members[0].getText(parsed);
}

const TouchType = { Down: 0, Up: 1, Move: 2, Cancel: 3 };
const HitTestMode = { Default: 0, Block: 1 };
const context = vm.createContext({ TouchType, HitTestMode });
vm.runInContext(
  ts.transpileModule(
    slotSource.replace(/^import[^\n]*\n/gm, '').replace(/\bexport /g, '') + '\n' +
    dismissSource.replace(/^import[^\n]*\n/gm, '').replace(/\bexport /g, '') + '\n' +
    `class PageProbe {\n${extractMethod(pageSource, 'bottomPanelOpen')}\n${extractMethod(pageSource, 'closeBottomPanels')}\n}\n` +
    `class SessionProbe {\n${extractMethod(sessionSource, 'interceptTimelineTouch')}\n}\n` +
    'globalThis.PageProbe = PageProbe;\nglobalThis.SessionProbe = SessionProbe;',
    { compilerOptions: { target: ts.ScriptTarget.ES2020 } }
  ).outputText,
  context
);

function setup(overrides = {}) {
  const operations = [];
  const page = new context.PageProbe();
  Object.assign(page, {
    keyboardH: 280,
    composerFocused: true,
    bottomSlot: 'none',
    attachPanelOpen: false,
    showEmojiPanel: false,
    emojiPanelClosing: false,
    emojiDrawer: { shellHeight: 0, activeSlot: '' },
    membershipState: 'writable',
    command: {
      menuOpen: false,
      commandPanelActive() { return this.menuOpen; },
      dismissPanel() { this.menuOpen = false; operations.push('dismissCommand'); }
    },
    mention: {
      mentionItems: [],
      dismiss() { if (this.mentionItems.length > 0) { this.mentionItems = []; operations.push('dismissMention'); } }
    },
    inline: {
      inlineResults: [],
      dismiss() { if (this.inlineResults.length > 0) { this.inlineResults = []; operations.push('dismissInline'); } }
    },
    sticker: {
      stickerSuggestions: [],
      dismiss() { if (this.stickerSuggestions.length > 0) { this.stickerSuggestions = []; operations.push('dismissSticker'); } }
    },
    search: {
      mode: false,
      senders: {
        open: false,
        clear() { this.open = false; operations.push('clearSearchSenders'); }
      }
    },
    replyKbVisible: () => false,
    dismissReplyKeyboard() { operations.push('dismissReplyKb'); },
    closeCommandDrawer() { this.bottomSlot = 'none'; this.command.dismissPanel(); operations.push('closeCommandDrawer'); },
    closeAttachPanel() { this.attachPanelOpen = false; operations.push('closeAttach'); },
    setEmojiPanel(v) { this.showEmojiPanel = v; operations.push(`setEmoji:${v}`); },
    clearImeBridge() {},
    composerController: { stopEditing() { operations.push('stopEditing'); } },
    getUIContext: () => ({
      getFocusController: () => ({ clearFocus() { operations.push('clearFocus'); } })
    }),
    ...overrides
  });
  const session = new context.SessionProbe();
  session.bindings = { bottomPanelOpen: () => page.bottomPanelOpen() };
  return { page, session, operations };
}

test('ChatPage removes root interceptKeyboardDismiss so composer strips and header are not swallowed', () => {
  assert.equal(pageSource.includes('interceptKeyboardDismiss'), false);
  assert.equal(pageSource.includes('COMPOSER_TAP_BAND_TOLERANCE'), false);
});

test('soft keyboard open (composer, search header, or emoji search) blocks bubble tap and dismisses focus', () => {
  for (const composerFocused of [true, false]) {
    const { page, session, operations } = setup({ composerFocused, keyboardH: 280 });
    assert.equal(page.bottomPanelOpen(), true);
    assert.equal(session.interceptTimelineTouch({ type: TouchType.Down }), HitTestMode.Block);
    page.closeBottomPanels();
    assert.equal(page.composerFocused, false);
    assert.ok(operations.includes('stopEditing'));
    assert.ok(operations.includes('clearFocus'));
    page.keyboardH = 0;
    assert.equal(page.bottomPanelOpen(), false);
    assert.equal(session.interceptTimelineTouch({ type: TouchType.Down }), HitTestMode.Default);
  }
});

test('keyboard plus multiple composer suggestions close together in a single timeline tap', () => {
  const { page, session, operations } = setup({ keyboardH: 280, composerFocused: true });
  page.command.menuOpen = true;
  page.mention.mentionItems = [{ userId: 1 }];
  page.inline.inlineResults = [{ resultId: 'r1' }];
  page.sticker.stickerSuggestions = [{ fileId: 1 }];
  assert.equal(page.bottomPanelOpen(), true);
  assert.equal(session.interceptTimelineTouch({ type: TouchType.Down }), HitTestMode.Block);
  page.closeBottomPanels();
  for (const op of ['dismissCommand', 'dismissMention', 'dismissInline', 'dismissSticker', 'stopEditing', 'clearFocus']) {
    assert.ok(operations.includes(op), `Expected ${op} to run during unified closeBottomPanels()`);
  }
  assert.equal(page.mention.mentionItems.length, 0);
  assert.equal(page.inline.inlineResults.length, 0);
  assert.equal(page.sticker.stickerSuggestions.length, 0);
});

test('hardware keyboard focus (keyboardH === 0) without popups does not block bubble taps', () => {
  const { page, session } = setup({ keyboardH: 0, composerFocused: true });
  assert.equal(page.bottomPanelOpen(), false);
  assert.equal(session.interceptTimelineTouch({ type: TouchType.Down }), HitTestMode.Default);
});

test('non-Down events always return HitTestMode.Default', () => {
  const { session } = setup({ keyboardH: 280 });
  for (const type of [TouchType.Move, TouchType.Up, TouchType.Cancel]) {
    assert.equal(session.interceptTimelineTouch({ type }), HitTestMode.Default);
  }
});
