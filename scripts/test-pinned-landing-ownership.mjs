// Exercise the compiled tap binding and scroll callbacks with controlled layout and time.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const base = 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/';
function parse(path) {
  const filename = base + path + '.ts';
  return ts.createSourceFile(filename, fs.readFileSync(filename, 'utf8'), ts.ScriptTarget.Latest, true);
}
function methods(path, className, names) {
  const ast = parse('pages/chat/' + path);
  const cls = ast.statements.find(n => ts.isClassDeclaration(n) && n.name.text === className);
  return names.map(name => cls.members.find(m => ts.isMethodDeclaration(m) && m.name.getText(ast) === name)
    .getText(ast)).join('\n');
}
function functions(path, names) {
  const ast = parse('util/' + path);
  return names.map(name => ast.statements.find(n =>
    (ts.isFunctionDeclaration(n) && n.name?.text === name) ||
    (ts.isVariableStatement(n) && n.declarationList.declarations[0].name.getText(ast) === name)
  ).getText(ast).replace(/^export /, '')).join('\n');
}
function cardBinding() {
  const ast = parse('pages/chat/ChatPage');
  let binding;
  function visit(node) {
    if (ts.isCallExpression(node) && node.expression.getText(ast) === 'this.topCard.bind') binding = node.getText(ast);
    ts.forEachChild(node, visit);
  }
  visit(ast);
  assert.ok(binding);
  return binding;
}
const code = [
  functions('collapseAlbums', ['groupIndexOf']),
  functions('jumpLandingOwner', ['NO_JUMP_LANDING', 'JUMP_LANDING_SETTLE_MS', 'jumpLandingDeadline', 'jumpLandingHolds']),
  functions('chatPageTuning', ['JUMP_LANDING_GRACE_MS', 'JUMP_RELOAD_THRESHOLD', 'TOP_CARD_ACTION_GUARD_MS']),
  functions('pinnedJump', ['PINNED_IGNORE', 'PINNED_RETRY', 'PINNED_EMPTY', 'PINNED_LATEST',
    'PINNED_JUMP', 'PINNED_LOAD', 'tap', 'pinnedTapAction']),
  functions('bottomFollow', ['bottomFollowShouldApply']),
  'globalThis.Page = class {' + methods('ChatPage', 'ChatPage', [
    'prepareUserJump', 'cancelPendingHistoryPosition', 'onUserTimelineInput', 'clearPendingScrollBottom', 'scrollToLatest',
    'applyInitialOrFollowLanding', 'scheduleBottomAfterLayout', 'beginJumpLanding', 'jumpLandingHolding',
    'scrollAndSettleJumpTarget', 'jumpToPinned', 'jumpToMessageId', 'landPendingJump'
  ]) + '; bindCard(){' + cardBinding() + ';} }',
  'globalThis.Card = class {' + methods('LiveTopCardController', 'LiveTopCardController', [
    'bind', 'onPinnedTap', 'advanceAfterPinnedJump', 'finishPinnedJump', 'startPinnedJumpGuard', 'onPinnedUserScroll',
    'viewportPinIndex', 'updatePinnedFromScroll', 'showPin'
  ]) + '}',
  'globalThis.Timeline = class {' + methods('ChatTimelineSession', 'ChatTimelineSession', [
    'invalidateScrollWork', 'glueBottom', 'clearSelfSendFollow', 'endProgrammaticTailScroll',
    'scrollToJumpTarget', 'correctJumpLanding', 'handleTimelineTouch', 'handleTimelineWillScroll'
  ]) + '}'
].join('\n');
const replay = ts.transpileModule(code, {compilerOptions: {target: ts.ScriptTarget.ES2020}}).outputText;
const noop = () => {};
const row = id => ({head: {id}, memberIds: [id]});
function fixture() {
  let now = 10000, nextTimer = 0;
  const timers = new Map(), scrolls = [], flashes = [];
  const ctx = vm.createContext({
    Date: {now: () => now}, ScrollAlign: {CENTER: 'CENTER', END: 'END'}, Edge: {Bottom: 'BOTTOM'},
    ScrollSource: {DRAG: 'drag', OTHER_USER_INPUT: 'wheel', SCROLL_BAR: 'bar', SCROLLER: 'programmatic'},
    TouchType: {Down: 'down', Up: 'up', Cancel: 'cancel'}, logW: noop,
    setTimeout(fn, delay) {
      timers.set(++nextTimer, {at: now + delay, fn});
      return nextTimer;
    },
    clearTimeout(id) { timers.delete(id); }
  });
  vm.runInContext(replay, ctx);
  const page = new ctx.Page(), timeline = new ctx.Timeline();
  let visible = 119, invalidations = 0, latestCompletion;
  const card = Object.assign(new ctx.Card(), {
    pinnedEntries: [115, 112, 104].map(id => ({id, preview: 'pin ' + id})),
    pinnedLoadState: 'ready', pinnedCycle: 0, lastPinnedJumpId: null, pendingPinnedJumpId: 0,
    pinnedJumpBusy: false, topCardActionTimer: -1
  });
  const store = {
    getHasMoreNewer: () => false, invalidatePendingHistoryJump: () => { invalidations++; },
    revealFilteredMessage: noop, finishHistoryJumpAt: noop, loadAround: noop, jumpToLatest(cb) { latestCompletion = cb; }
  };
  Object.assign(timeline, {
    groups: Array.from({length: 20}, (_, i) => row(100 + i)), curStartIdx: 16, curEndIdx: 19,
    didInitialScroll: true, atBottom: true, bottomLayoutFollowSeq: 0, scrollActionSeq: 0, userTouchSeq: 0,
    followIntentEpoch: 0, listTouchActive: false, pageVisible: true, scrollWorkEpoch: 0,
    programmaticTailScrollActive: false, programmaticTailScrollUntil: 0, programmaticTailScrollTimer: -1,
    pendingAppendAnimateMs: 0, liveIncomingModifiers: new Map(),
    scrollWorkTimers: new Set(), anchor: {invalidate: noop}, clearFloatingDate: noop, refreshAtBottom: noop,
    finishInitialMessageStageForInteraction: noop, scheduleScrollWork: noop,
    scrollToTimelineIndexAtY(index, y) { scrolls.push([now - 10000, 'resume', timeline.groups[index].head.id, y]); },
    bindings: {
      headerChromeHeight: () => 100, screenH: () => 800, bottomChromeH: () => 100, topCard: card,
      onUserTimelineInput: () => page.onUserTimelineInput(), cancelImeFollow: noop, keyboardVisible: () => false,
      flash: {cancelFlash: noop}, captureDrawerDismissTap: noop, closeBottomPanels: noop, translation: {onListSettled: noop}
    },
    scroller: {
      scrollToIndex(index, _animate, align) {
        visible = timeline.groups[index].head.id;
        scrolls.push([now - 10000, align, visible]);
      },
      scrollEdge(align) {
        visible = timeline.groups.at(-1).head.id;
        scrolls.push([now - 10000, align, visible]);
      },
      getItemRect(index) {
        return timeline.groups[index]?.head.id === visible
          ? {width: 200, height: 40, y: 380} : {width: 0, height: 0, y: 0};
      }
    }
  });
  Object.assign(page, {
    timeline, topCard: card, store, chatId: 1, threadRootId: 0, header: {title: ''},
    flash: {cancelFlash: noop, flashAtIndex: (index, id) => flashes.push([index, id])},
    jumpLandingSettleUntil: 0, jumpLayoutSeq: 0, pendingScrollBottom: false, pendingJumpId: 0,
    lastMaxId: 119, viewerOpen: () => false, scrollStateProbe: () => ''
  });
  page.bindCard();
  function tick(elapsed) {
    const until = now + elapsed;
    while (true) {
      const event = [...timers].filter(([, timer]) => timer.at <= until).sort((a, b) => a[1].at - b[1].at)[0];
      if (!event) break;
      timers.delete(event[0]);
      now = event[1].at;
      event[1].fn();
    }
    now = until;
  }
  return {
    page, timeline, store, tick, scrolls, flashes, card,
    queueBottom() {
      page.applyInitialOrFollowLanding(timeline.groups.map(g => g.head), timeline.groups, 119, 'update', false, false);
    },
    pin(id) {
      const index = timeline.groups.findIndex(g => g.memberIds.includes(id));
      card.host.prepareUserJump();
      if (index >= 0) {
        card.host.scrollToIndex(index, id);
        card.host.flashAtIndex(index, id);
      } else {
        card.host.jumpToPinned(id);
      }
    },
    publishPin(id, resume = false) {
      timeline.groups.unshift(row(id));
      page.landPendingJump(timeline.groups, resume);
    },
    move(source) {
      if (source === 'drag') timeline.handleTimelineTouch({type: 'down'});
      timeline.handleTimelineWillScroll(48, 1, source);
      visible = 110;
    },
    latestCompleted() { latestCompletion(true); },
    invalidations: () => invalidations
  };
}
{
  const f = fixture();
  f.queueBottom();
  f.tick(10);
  f.pin(104);
  f.tick(500);
  assert.deepEqual(f.scrolls, [[10, 'CENTER', 104]]);
}
{
  const f = fixture();
  f.queueBottom();
  f.tick(60);
  assert.deepEqual(f.scrolls, [[32, 'BOTTOM', 119]], 'ordinary tail following still runs');
}
for (const source of ['drag', 'wheel', 'bar']) {
  const f = fixture();
  f.pin(90);
  assert.equal(f.page.pendingJumpId, 90);
  const before = f.invalidations();
  f.move(source);
  assert.ok(f.invalidations() > before);
  f.publishPin(90);
  f.tick(500);
  assert.deepEqual(f.scrolls, [], 'the delayed target must yield to ' + source);
  const loaded = fixture();
  loaded.pin(104);
  loaded.tick(30);
  loaded.move(source);
  loaded.tick(500);
  assert.deepEqual(loaded.scrolls, [[0, 'CENTER', 104]], 'the measured correction must yield to ' + source);
}
{
  const f = fixture();
  f.pin(90);
  f.timeline.handleTimelineWillScroll(48, 1, 'programmatic');
  f.tick(40);
  f.publishPin(90);
  f.tick(500);
  assert.deepEqual(f.scrolls, [[40, 'CENTER', 90], [120, 'CENTER', 90]]);
}
{
  const f = fixture();
  f.store.getHasMoreNewer = () => true;
  f.page.scrollToLatest();
  assert.equal(f.page.pendingScrollBottom, true);
  f.pin(104);
  f.latestCompleted();
  assert.equal(f.page.scrollToBottomBusy, false);
  assert.equal(f.page.pendingScrollBottom, false);
  f.tick(500);
  assert.deepEqual(f.scrolls, [[0, 'CENTER', 104]]);
}
{
  const f = fixture();
  f.page.scrollToLatest();
  f.tick(10);
  f.pin(104);
  f.tick(500);
  assert.deepEqual(f.scrolls, [[0, 'END', 119], [10, 'CENTER', 104]]);
}
{
  const f = fixture();
  f.timeline.resumeDividerId = 90;
  f.timeline.resumeDividerItemY = -48;
  f.pin(90);
  f.publishPin(90);
  assert.deepEqual(f.scrolls, [[0, 'CENTER', 90]], 'explicitly selecting the remembered message still centers it');
  const reopened = fixture();
  reopened.page.pendingJumpId = 90;
  reopened.timeline.resumeDividerId = 90;
  reopened.timeline.resumeDividerItemY = -48;
  reopened.publishPin(90, true);
  assert.deepEqual(reopened.scrolls, [[0, 'resume', 90, -48]], 'a real reading-position restore keeps its offset');
}
{
  const f = fixture();
  f.timeline.groups[4].memberIds.push(105);
  f.timeline.groups.splice(5, 1);
  f.pin(105);
  assert.deepEqual(f.flashes, [[4, 105]]);
  f.timeline.groups.splice(4, 1, row(104), row(105));
  f.tick(180);
  assert.deepEqual(f.scrolls, [[0, 'CENTER', 104], [60, 'CENTER', 105]], 'layout settling follows the selected album member');
}
for (const externalJump of ['message', 'latest']) {
  const f = fixture();
  f.card.onPinnedTap();
  f.tick(500);
  f.timeline.curStartIdx = 9;
  f.card.updatePinnedFromScroll(9);
  assert.equal(f.card.pinnedPreview, 'pin 112', 'banner owns its next target after a banner tap');
  if (externalJump === 'message') { f.page.jumpToMessageId(107); }
  else { f.page.scrollToLatest(); }
  const start = externalJump === 'message' ? 7 : 16;
  f.timeline.curStartIdx = start;
  f.card.updatePinnedFromScroll(start);
  assert.equal(f.card.pinnedPreview, externalJump === 'message' ? 'pin 104' : 'pin 115',
    'navigating outside the banner returns selection to the viewport');
}
{
  const f = fixture();
  for (let i = 0; i < 4; i++) {
    f.card.onPinnedTap();
    f.tick(700);
  }
  f.timeline.curStartIdx = 7;
  f.card.updatePinnedFromScroll(7);
  assert.equal(f.card.pinnedPreview, 'pin 115', 'the banner’s own return to latest restarts its cycle');
}
{
  const f = fixture();
  const finished = [];
  f.store.finishHistoryJumpAt = id => finished.push(id);
  f.pin(90);
  f.publishPin(90);
  assert.equal(f.page.pendingJumpId, 0);
  assert.deepEqual(finished, [90], 'a page arriving before loadAround releases that exact request');
  const before = f.invalidations();
  f.move('drag');
  assert.equal(f.invalidations(), before, 'ordinary scrolling leaves unrelated pagination alone');
}
console.log('PASS: explicit pinned jumps own the viewport, and yield to newer navigation or user input.');
