// Replay real ChatPage + ChatTimelineSession + TimelineRowTransitionModifier
// to verify zero-scroll-overhead live message entrance + B1 smooth list push-up.
import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const root = 'entry/src/main/ets/';
const read = (p) => fs.readFileSync(root + p + '.ets', 'utf8');

function method(source, name) {
  const match = new RegExp(`^  (?:private )?${name}\\(`, 'm').exec(source);
  assert.ok(match, `missing method ${name}`);
  const ast = ts.createSourceFile('test.ts', 'class T {\n' + source.slice(match.index), ts.ScriptTarget.Latest, true);
  return ast.statements[0].members[0].getText(ast);
}

const sessionSrc = read('pages/chat/ChatTimelineSession');
const pageSrc = read('pages/chat/ChatPage');
const hostSrc = read('pages/chat/ChatTimelineHost');

let now = 10000;
let nextTimer = 0;
const timers = new Map();
const animateCalls = [];
const scrollActiveCalls = [];
const placeholderCalls = [];
const stickerPauseCalls = [];

function makeTransitionNode(kind, payload = {}) {
  return {
    kind,
    ...payload,
    animation(opts) { return makeTransitionNode(this.kind, { ...this, anim: opts }); },
    combine(other) { return makeTransitionNode('combine', { left: this, right: other }); }
  };
}

const TransitionEffect = {
  IDENTITY: makeTransitionNode('IDENTITY'),
  OPACITY: makeTransitionNode('OPACITY'),
  translate(v) { return makeTransitionNode('translate', { translate: v }); },
  scale(v) { return makeTransitionNode('scale', { scale: v }); },
  asymmetric(appear, disappear) { return makeTransitionNode('asymmetric', { appear, disappear }); }
};

const ctx = vm.createContext({
  Date: { now: () => now },
  Number,
  Math,
  Map,
  Set,
  Curve: { FastOutSlowIn: 'FastOutSlowIn', EaseOut: 'EaseOut' },
  Edge: { Bottom: 'BOTTOM' },
  ScrollAlign: { START: 0, CENTER: 1, END: 2 },
  TouchType: { Down: 0, Up: 1, Cancel: 2 },
  ScrollState: { Idle: 0, Scroll: 1, Fling: 2 },
  ScrollSource: { DRAG: 0, FLING: 1, EDGE_EFFECT: 2, OTHER_USER_INPUT: 3, SCROLL_BAR: 4, SCROLL_BAR_FLING: 5, SCROLLER: 6, SCROLLER_ANIMATION: 7 },
  TransitionEffect,
  KEY_POWER_EFFECT_MESSAGE: 'powerEffectMessage',
  KEY_POWER_SMOOTH_TRANSITIONS: 'powerSmoothTransitions',
  INITIAL_TIMELINE_ROW_FADE_MS: 90,
  powerAnimationDuration: (_k, ms) => ms,
  animateToUI: (opts, fn) => { animateCalls.push(opts); fn(); },
  logW: () => {},
  setTimeout(fn, delay) { const id = ++nextTimer; timers.set(id, { at: now + delay, delay, fn }); return id; },
  clearTimeout(id) { timers.delete(id); },
  drawnStageMetrics: { begin: () => 0, end: () => {} },
  DrawnStage: new Proxy({}, { get: () => 0 }),
  setScrollActive: (v) => scrollActiveCalls.push(v),
  setStickerDecodePaused: (v) => stickerPauseCalls.push(v),
  noteScrollPlaceholderMotion: () => placeholderCalls.push(now),
  isResumeFragment: () => false,
  isInteriorRowRemoval: () => false,
  reuseUnchangedRows: (_prev, next) => next,
  sameRowArray: (a, b) => a === b,
  planEdgeSpliceRows: (prev, next) => next.length > prev.length ? { kind: 'append', count: next.length - prev.length } : null,
  SPLICE_PUBLISH_ENABLED: true,
  SPLICE_PATCH_PUBLISH_ENABLED: true,
  PUBLISH_DUPLICATE_SCAN: false,
  TRIM_TRIGGER_ROWS: 500
});

function run(src) {
  const cleaned = src
    .replace(/^import[\s\S]*?;\r?\n/gm, '')
    .replace(/\bexport /g, '');
  vm.runInContext(ts.transpileModule(cleaned, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText, ctx);
}

run(read('util/bottomFollow'));
run(read('util/stackFromEnd'));
run(read('util/rowFadeGate'));
run(read('util/liveMessageEntrance') + '\nglobalThis.LIVE_MESSAGE_ENTER_DURATION_MS = LIVE_MESSAGE_ENTER_DURATION_MS;\nglobalThis.LIVE_MESSAGE_ENTER_DELAY_MS = LIVE_MESSAGE_ENTER_DELAY_MS;\nglobalThis.LIVE_MESSAGE_ENTER_TRANSLATE_Y = LIVE_MESSAGE_ENTER_TRANSLATE_Y;\nglobalThis.LIVE_TAIL_FOLLOW_DELAY_MS = LIVE_TAIL_FOLLOW_DELAY_MS;\nglobalThis.LIVE_TAIL_SMOOTH_SETTLE_MS = LIVE_TAIL_SMOOTH_SETTLE_MS;');
run(read('util/timelineRowTransitionModifier') + '\nglobalThis.NOOP_TIMELINE_ROW_TRANSITION_MODIFIER = NOOP_TIMELINE_ROW_TRANSITION_MODIFIER;');

run(`class Timeline {${[
  'nearBottomFollow', 'canFollowTail', 'shouldFollowNewTail', 'armSelfSendFollow', 'selfSendFollowActive',
  'clearSelfSendFollow', 'glueBottom', 'smoothFollowBottom', 'canSmoothFollowTail',
  'prepareLiveTailEntrance', 'markLiveIncomingRows', 'timelineRowTransitionModifier', 'initialRowFadeArmed',
  'beginProgrammaticTailScroll', 'endProgrammaticTailScroll', 'isProgrammaticTailScrollActive',
  'stackFromEndWanted', 'rowBottomVp', 'invalidateScrollWork', 'publishGroupsNow',
  'handleTimelineTouch', 'handleTimelineWillScroll', 'handleTimelineDidScroll',
  'handleTimelineScrollStart', 'handleTimelineScrollStop'
].map((n) => method(sessionSrc, n)).join('\n')}} globalThis.Timeline = Timeline;`);

run(`class Page {${[
  'captureSendFollow', 'followNewTailIfAtBottom', 'scheduleBottomAfterLayout',
  'onMessagesSnapshot', 'applyInitialOrFollowLanding'
].map((n) => method(pageSrc, n)).join('\n')}} globalThis.Page = Page;`);

function advance(ms) {
  const until = now + ms;
  for (let i = 0; i < 500; i++) {
    const next = [...timers.entries()].sort((a, b) => a[1].at - b[1].at || a[0] - b[0])[0];
    if (!next || next[1].at > until) { now = until; return; }
    timers.delete(next[0]);
    now = next[1].at;
    next[1].fn();
  }
  assert.fail('timer loop overflow');
}

function makeGroup(id, rowId = id) {
  return { head: { id, rowId }, memberIds: [id] };
}

function setup({ rowCount = 20, startIdx = 10, endIdx = 19, effectMs = 240 } = {}) {
  timers.clear();
  animateCalls.length = 0;
  scrollActiveCalls.length = 0;
  placeholderCalls.length = 0;
  stickerPauseCalls.length = 0;

  const t = new ctx.Timeline();
  const p = new ctx.Page();
  const groups = Array.from({ length: rowCount }, (_, i) => makeGroup(100 + i, 1000 + i));
  const state = {
    bottom: 698,
    end: true,
    edgeCalls: 0,
    smoothCalls: [],
    refreshes: 0,
    tgsPaused: 0,
    playScrolling: [],
    composerStopped: 0,
    effectMs
  };
  const store = {
    getHasMoreNewer: () => false,
    getInitialHistoryState: () => 'ready',
    getOlderLoadState: () => '',
    isFilterFillCapped: () => false,
    getNewerLoadState: () => '',
    getInitialHistoryError: () => '',
    isInitialFillPending: () => false,
    prefetchOlder: () => {},
    flushScrollDeferredUpdate: () => {}
  };

  Object.assign(t, {
    bindings: {
      screenH: () => 800,
      bottomChromeH: () => 100,
      store: () => store,
      viewerOpen: () => false,
      pendingJumpId: () => 0,
      jumpLandingHolding: () => false,
      threadRootId: () => 0,
      onUserTimelineInput: () => {},
      topCard: { onPinnedUserScroll: () => {} },
      cancelImeFollow: () => {},
      keyboardVisible: () => false,
      flash: { cancelFlash: () => {}, syncFlashRect: () => {} },
      captureDrawerDismissTap: () => undefined,
      closeBottomPanels: () => {},
      imeTailPinned: () => false,
      translation: { onListSettled: () => {} },
      playSlot: { setScrolling: (v) => state.playScrolling.push(v), armSettle: () => {} },
      capMessageReuseBuckets: () => {},
      dismissKeyboardOnUserScroll: () => {},
      syncReturnState: () => {},
      onComposerListScroll: (stopped) => { if (stopped) state.composerStopped++; }
    },
    scroller: {
      isAtEnd: () => state.end,
      getItemRect: () => ({ width: 320, height: 60, y: state.bottom - 60 }),
      scrollEdge: () => { state.edgeCalls++; state.bottom = 698; state.end = true; },
      scrollToIndex: (index, smooth, align) => {
        state.smoothCalls.push({ index, smooth, align });
        state.bottom = 698;
        state.end = true;
      }
    },
    groups,
    groupsData: { setRows: () => {} },
    prependChunker: { shape: (_prev, target) => target },
    listViewportHeight: 800,
    indexGroupsLen: rowCount,
    curStartIdx: startIdx,
    curEndIdx: endIdx,
    atBottom: true,
    bottomFollowPending: false,
    pageVisible: true,
    didInitialScroll: true,
    stayAtUnread: false,
    listTouchActive: false,
    listUserScrollActive: false,
    timelineScrollActive: false,
    initialTimelineMasked: false,
    initialRowFadeArmedAt: 0,
    chatTgsScrollActive: false,
    preImeStackFromEnd: startIdx === 0 && endIdx >= rowCount - 1,
    programmaticTailScrollActive: false,
    programmaticTailScrollUntil: 0,
    programmaticTailScrollTimer: -1,
    pendingAppendAnimateMs: 0,
    liveIncomingModifiers: new Map(),
    scrollActionSeq: 1,
    userTouchSeq: 1,
    followIntentEpoch: 0,
    bottomLayoutFollowSeq: 0,
    selfSendFollowUntil: 0,
    selfSendFollowToken: 0,
    selfSendFollowActionSeq: 0,
    selfSendFollowTouchSeq: 0,
    scrollWorkEpoch: 0,
    scrollWorkTimers: new Set(),
    userScrollOffsetTotal: 0,
    initialTimelineRowRevealDelay: () => -1,
    spliceAppendGroups: (next) => { t.groups = next; },
    replaceTimelineGroups: (next) => { t.groups = next; },
    commitTimelineSnapshot: () => {},
    refreshAtBottom: () => state.refreshes++,
    finishInitialMessageStageForInteraction: () => {},
    pauseChatTgsForScroll: () => { state.tgsPaused++; },
    resumeChatTgsAfterScroll: () => {},
    scheduleScrollWork: () => {},
    accumulateNewerDrag: () => {},
    updateFloatDate: () => {},
    maybeTrimWindow: () => {},
    driveVisibleWork: () => {},
    flushQueuedOlderLoad: () => {}
  });

  Object.assign(p, {
    timeline: t,
    store,
    rowPresentations: { publish() {} },
    routeResumeWaiting: false,
    pendingScrollBottom: false,
    lastMaxId: 100 + rowCount - 1,
    freshSinceId: 0,
    freshClearSeq: 0,
    pendingJumpId: 0,
    viewerOpen: () => false,
    jumpLandingHolding: () => false,
    chatId: 42,
    isChannel: false,
    isGroup: false,
    chatEffectDuration: (_k, ms) => state.effectMs > 0 ? Math.min(state.effectMs, ms) : 0,
    syncComposerSlot: () => {},
    groupsWithClientJoinNotice: (list) => list.map((m) => makeGroup(m.id, m.rowId ?? m.id)),
    resolveResumeLandingChoice: () => false,
    capturePrependAnchorSample: () => ({ id: 0 }),
    captureAppendAnchorSample: () => ({ id: 0 }),
    restoreCapturedAnchors: () => {},
    publishSnapshotAndChrome: (_s, _l, nextGroups) => {
      t.publishGroupsNow(nextGroups);
      state.bottom += 60;
      state.end = false;
    },
    applyResumeLanding: () => false,
    consumeLiveIncomingMediaAndCommands: () => {},
    consumeJumpToLatestIntent: () => {},
    scheduleNewerTailRefresh: () => {},
    mediaSave: { onSnapshot: () => {} },
    landPendingJump: () => {},
    scheduleComposerEditorMount: () => {}
  });

  return { t, p, state, store };
}

function applyModifier(mod) {
  const applied = [];
  mod.applyNormalAttribute({
    transition(effect, onFinish) {
      applied.push({ effect, onFinish });
    }
  });
  return applied;
}

let passed = 0;
function check(name, fn) {
  try {
    fn();
    passed++;
  } catch (e) {
    e.message = `${name}: ${e.message}`;
    throw e;
  }
}

check('scrollable list: live arrival mounts asymmetric GPU transition before publish and runs B1 smooth scroll', () => {
  const { t, p, state, store } = setup({ rowCount: 20, startIdx: 10, endIdx: 19 });
  let modDuringPublish = null;
  const origPublish = p.publishSnapshotAndChrome;
  p.publishSnapshotAndChrome = (s, l, nextGroups, first) => {
    modDuringPublish = t.timelineRowTransitionModifier(nextGroups.length - 1, nextGroups[nextGroups.length - 1]);
    origPublish(s, l, nextGroups, first);
  };

  const nextList = [...t.groups.map((g) => g.head), { id: 120, rowId: 1020 }];
  p.onMessagesSnapshot(store, nextList, 'update');

  // Long list must NEVER wrap publish in animateToUI.
  assert.equal(animateCalls.length, 0);
  // Existing freshSinceId stays untouched (no full-screen @Computed rowPageInputs invalidation).
  assert.equal(p.freshSinceId, 0);

  // Older/scrolling rows get static NOOP singleton -> zero instance.transition() calls.
  const oldMod = t.timelineRowTransitionModifier(12, t.groups[12]);
  assert.equal(oldMod, ctx.NOOP_TIMELINE_ROW_TRANSITION_MODIFIER);
  assert.equal(applyModifier(oldMod).length, 0);

  // New row received its restrained light-slide modifier BEFORE publish.
  assert.ok(modDuringPublish && modDuringPublish.active);
  const calls = applyModifier(modDuringPublish);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].effect.kind, 'asymmetric');
  assert.equal(calls[0].effect.disappear.kind, 'IDENTITY');
  assert.equal(calls[0].effect.appear.left.anim.duration, ctx.LIVE_MESSAGE_ENTER_DURATION_MS);
  assert.equal(calls[0].effect.appear.left.anim.delay, ctx.LIVE_MESSAGE_ENTER_DELAY_MS);
  assert.equal(calls[0].effect.appear.right.translate.y, ctx.LIVE_MESSAGE_ENTER_TRANSLATE_Y);

  // After 16ms, B1 smooth scrollToIndex(last, true, END) fires instead of instant scrollEdge.
  advance(ctx.LIVE_TAIL_FOLLOW_DELAY_MS);
  assert.equal(state.smoothCalls.length, 1);
  assert.deepEqual(state.smoothCalls[0], { index: 20, smooth: true, align: 2 });
  assert.equal(state.edgeCalls, 0);
  assert.equal(t.isProgrammaticTailScrollActive(), true);

  // Programmatic scrollStart & didScroll do NOT trigger scroll degradation or freeze updates.
  t.handleTimelineScrollStart();
  t.handleTimelineWillScroll(12, 1, 7); // SCROLLER_ANIMATION
  t.handleTimelineDidScroll(12, 1);
  assert.equal(t.timelineScrollActive, false);
  assert.equal(scrollActiveCalls.length, 0);
  assert.equal(placeholderCalls.length, 0);
  assert.equal(stickerPauseCalls.length, 0);
  assert.equal(state.tgsPaused, 0);
  assert.equal(state.playScrolling.length, 0);

  // ScrollStop ends programmatic state lightly without invoking heavy scroll-stop teardown.
  t.handleTimelineScrollStop();
  assert.equal(t.isProgrammaticTailScrollActive(), false);
  assert.equal(scrollActiveCalls.length, 0);
  assert.equal(state.composerStopped, 1);

  // Transition onFinish cleans up rowId so future scroll-back builds get NOOP.
  calls[0].onFinish(true);
  assert.equal(t.timelineRowTransitionModifier(20, t.groups[20]), ctx.NOOP_TIMELINE_ROW_TRANSITION_MODIFIER);
});

check('user touch or drag mid-smooth-scroll immediately takes ownership and restores normal scroll mode', () => {
  const { t, p, store } = setup({ rowCount: 20, startIdx: 10, endIdx: 19 });
  p.onMessagesSnapshot(store, [...t.groups.map((g) => g.head), { id: 120, rowId: 1020 }], 'update');
  advance(ctx.LIVE_TAIL_FOLLOW_DELAY_MS);
  assert.equal(t.isProgrammaticTailScrollActive(), true);

  t.handleTimelineTouch({ type: 0 }); // TouchType.Down
  assert.equal(t.isProgrammaticTailScrollActive(), false);
  t.handleTimelineScrollStart();
  assert.equal(t.timelineScrollActive, true);
  assert.deepEqual(scrollActiveCalls, [true]);
});

check('consecutive live arrivals mid-flight are not blocked and extend B1 smooth push-up', () => {
  const { t, p, state, store } = setup({ rowCount: 20, startIdx: 10, endIdx: 19 });
  p.onMessagesSnapshot(store, [...t.groups.map((g) => g.head), { id: 120, rowId: 1020 }], 'update');
  advance(ctx.LIVE_TAIL_FOLLOW_DELAY_MS);
  assert.equal(state.smoothCalls.length, 1);
  t.handleTimelineScrollStart(); // suppressed by programmatic tail scroll

  // Second message arrives while first smooth scroll is still gliding.
  t.curEndIdx = 20;
  t.indexGroupsLen = 21;
  p.onMessagesSnapshot(store, [...t.groups.map((g) => g.head), { id: 121, rowId: 1021 }], 'update');
  advance(ctx.LIVE_TAIL_FOLLOW_DELAY_MS);
  assert.equal(state.smoothCalls.length, 2);
  assert.equal(state.smoothCalls[1].index, 21);
});

check('short underfilled list (stackFromEnd=true) uses one-shot animateToUI with zero transition delay and no leak', () => {
  const { t, p, store } = setup({ rowCount: 3, startIdx: 0, endIdx: 2 });
  p.onMessagesSnapshot(store, [...t.groups.map((g) => g.head), { id: 103, rowId: 1003 }], 'update');

  assert.equal(animateCalls.length, 1);
  assert.equal(animateCalls[0].duration, ctx.LIVE_MESSAGE_ENTER_DURATION_MS);
  assert.equal(t.pendingAppendAnimateMs, 0);

  const mod = t.timelineRowTransitionModifier(3, t.groups[3]);
  const calls = applyModifier(mod);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].effect.appear.left.anim.delay, 0);
});

check('send-ack replacing message id with same rowId never re-triggers entrance animation', () => {
  const { t, p, store } = setup({ rowCount: 20, startIdx: 10, endIdx: 19 });
  p.onMessagesSnapshot(store, [...t.groups.map((g) => g.head), { id: 120, rowId: 1020 }], 'update');
  const mod = t.timelineRowTransitionModifier(20, t.groups[20]);
  applyModifier(mod)[0].onFinish(true);
  assert.equal(t.timelineRowTransitionModifier(20, t.groups[20]), ctx.NOOP_TIMELINE_ROW_TRANSITION_MODIFIER);

  // Server confirms id 120 -> 5000 while keeping rowId 1020 and same group length.
  const ackList = t.groups.map((g, idx) => idx === 20 ? { id: 5000, rowId: 1020 } : g.head);
  p.onMessagesSnapshot(store, ackList, 'update');
  assert.equal(t.timelineRowTransitionModifier(20, t.groups[20]), ctx.NOOP_TIMELINE_ROW_TRANSITION_MODIFIER);
});

check('burst (>5 rows) and effects-off mode fall back to instant scrollEdge with NOOP row modifiers', () => {
  // Burst > 5 rows
  {
    const { t, p, state, store } = setup({ rowCount: 20, startIdx: 10, endIdx: 19 });
    const burst = [...t.groups.map((g) => g.head)];
    for (let i = 0; i < 6; i++) burst.push({ id: 200 + i, rowId: 2000 + i });
    p.onMessagesSnapshot(store, burst, 'update');
    assert.equal(t.timelineRowTransitionModifier(25, t.groups[25]), ctx.NOOP_TIMELINE_ROW_TRANSITION_MODIFIER);
    advance(32);
    assert.equal(state.smoothCalls.length, 0);
    assert.equal(state.edgeCalls, 1);
  }
  // Effects disabled / power saving
  {
    const { t, p, state, store } = setup({ rowCount: 20, startIdx: 10, endIdx: 19, effectMs: 0 });
    p.onMessagesSnapshot(store, [...t.groups.map((g) => g.head), { id: 120, rowId: 1020 }], 'update');
    assert.equal(t.timelineRowTransitionModifier(20, t.groups[20]), ctx.NOOP_TIMELINE_ROW_TRANSITION_MODIFIER);
    advance(32);
    assert.equal(state.smoothCalls.length, 0);
    assert.equal(state.edgeCalls, 1);
  }
});

check('ChatTimelineHost owns ListItem AttributeModifier and inner bubbles carry zero animateIn .transition()', () => {
  assert.ok(hostSrc.includes('.attributeModifier(this.session.timelineRowTransitionModifier('));
  assert.ok(hostSrc.includes('if (!this.session.isProgrammaticTailScrollActive())'));
  for (const rel of [
    'pages/chat/DrawnMessageRow',
    'pages/chat/LightweightPlainTextBubble',
    'pages/chat/MessageBubbleShell',
    'pages/chat/DrawnContentRow'
  ]) {
    const src = read(rel);
    assert.equal(/\.transition\([\s\S]{0,120}animateIn/.test(src), false, `${rel} must not retain inner bubble animateIn .transition()`);
  }
});

console.log(`PASS: ${passed} live message entrance & B1 smooth push-up cases.`);
