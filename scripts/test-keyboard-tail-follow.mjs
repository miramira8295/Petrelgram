// Replay the compiled page's viewport events and the actual bindings consumed by its timeline.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { test } from 'node:test';
const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const root = process.env.KEYBOARD_FOLLOW_BUILD || 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets';
const read = rel => fs.readFileSync(path.join(root, rel + '.ts'), 'utf8');
const sources = {};
for (const name of ['ChatPage', 'ChatTimelineSession']) {
  const source = read('pages/chat/' + name);
  sources[name] = ts.createSourceFile(name, source, ts.ScriptTarget.Latest, true);
}
function find(node, predicate) {
  if (predicate(node)) return node;
  return ts.forEachChild(node, child => find(child, predicate));
}
function harnessClass(name, methods) {
  const ast = sources[name];
  const cls = find(ast, n => ts.isClassDeclaration(n) && n.name?.text === name);
  const members = new Map(cls.members.filter(ts.isMethodDeclaration).map(m => [m.name.getText(ast), m]));
  let extras = '';
  if (name === 'ChatPage') {
    const binding = find(ast, n => ts.isVariableDeclaration(n) && n.name.getText(ast) === 'timelineBindings');
    extras = 'bindForTest() {return ' + binding.initializer.getText(ast) + ';}';
    const surface = find(ast, n => ts.isNewExpression(n) && n.expression.getText(ast) === 'ChatPageSurface');
    const props = surface.arguments.find(ts.isObjectLiteralExpression);
    const callbacks = props.properties.filter(p => ['onViewportAreaChange','onResizeAreaChange'].includes(p.name.getText(ast)));
    extras += '\n surfaceBindingsForTest() {return {' + callbacks.map(p => p.getText(ast)).join(',') + '};}';
  }
  const pending = [...methods, ...Array.from(extras.matchAll(/\bthis\.(\w+)\(/g), m => m[1])], included = new Map();
  for (const key of pending) {
    if (!members.has(key) || included.has(key)) continue;
    const method = members.get(key);
    const src = method.getText(ast).replace(/^\s*@[^\n]+\n/gm, '');
    included.set(key, src);
    // New guard/helper methods must come from the same artifact as their callers.
    for (const call of src.matchAll(/\bthis\.(\w+)\(/g)) {
      if (members.has(call[1])) pending.push(call[1]);
    }
  }
  // Use production defaults for counters, ownership flags and newly introduced viewport state.
  const fields = [];
  for (const member of cls.members) {
    if (ts.isPropertyDeclaration(member) && member.initializer &&
        /^(?:-?[\d.]+|true|false|null)$/.test(member.initializer.getText(ast))) {
      fields.push(member.name.getText(ast) + '=' + member.initializer.getText(ast) + ';');
    }
    if (ts.isConstructorDeclaration(member)) {
      for (const stmt of member.body.statements) {
        const assignment = stmt.getText(ast).match(/^this\.(\w+) = (-?[\d.]+|true|false|null);$/);
        if (assignment) fields.push(assignment[1] + '=' + assignment[2] + ';');
      }
    }
  }
  return 'class ' + name + '{' + fields.join('\n') + [...included.values()].join('\n') + extras + '}globalThis.' + name + '=' + name + ';';
}
const input = harnessClass('ChatPage', ['onKeyboardHeightChanged','animateDrawerTo','syncDrawerFrameScroll','handleViewportHeightChange',
  'handleResizeAreaChange','updateBottomChromeHeight','beginComposerResizeIntent','onMessagesSnapshot','onUserTimelineInput','captureDrawerDismissTap','hasViewportResizePopupOpen','bottomPanelOpen','closeBottomPanels','composerBottomGap','clearPendingReadingScroll']);
const timeline = harnessClass('ChatTimelineSession', ['shouldFollowNewTail','refreshAtBottom','glueBottom',
  'prepareLiveTailEntrance','smoothFollowBottom','canSmoothFollowTail',
  'handleTimelineTouch','handleTimelineWillScroll','handleTimelineDidScroll','handleTimelineScrollStart',
  'handleTimelineScrollStop','handleTimelineAreaChange','invalidateScrollWork',
  'captureComposerResizeAnchor','composerResizeSample','composerResizeRemainder']);
const library = ['util/bottomFollow','util/atBottom','util/bottomSlot','util/chatBottomDismiss','util/drawerMetrics','util/stackFromEnd','util/liveMessageEntrance','util/foldContinuity','pages/chat/ComposerViewportState','pages/chat/EmojiDrawerState']
  .map(rel => read(rel).replace(/^import .*;\s*$/gm,'').replace(/^\s*@(?:Trace|ObservedV2)\s*$/gm,'').replace(/\bexport /g,''))
  .join('\n') + '\nglobalThis.Viewport=ComposerViewportState;globalThis.Drawer=EmojiDrawerState;';
const js = ts.transpileModule(library + '\n' + input + '\n' + timeline,
  { compilerOptions: { target: ts.ScriptTarget.ES2022 } }).outputText;
const noop = () => {};
function fixture() {
  let time = 10000, next = 0;
  const jobs = new Map();
  function schedule(fn, delay = 0) { const id = ++next; jobs.set(id, { fn, at: time + delay }); return id; }
  function advance(ms) {
    const until = time + ms;
    for (let count = 0; count < 1000; count++) {
      const first = [...jobs.entries()].sort((a,b) => a[1].at-b[1].at || a[0]-b[0])[0];
      if (!first || first[1].at > until) { time = until; return; }
      jobs.delete(first[0]); time = first[1].at; first[1].fn();
    }
    assert.fail('unbounded correction loop');
  }
  const runtime = vm.createContext({
    Date:{now:()=>time}, setTimeout:schedule, clearTimeout:id=>jobs.delete(id), holdPlayerJobs:noop,
    logW:noop, isResumeFragment:()=>false, Edge:{Bottom:1}, ScrollAlign:{START:0,CENTER:1,END:2}, KEYBOARD_SETTLE_MS:250, KEY_POWER_EFFECT_MENU:'menu', KEY_POWER_EFFECT_MESSAGE:'message', SLOT_EMOJI:'emoji',SLOT_ATTACH:'attach',SLOT_COMMANDS:'commands',SLOT_REPLY_KB:'replyKeyboard',SLOT_NONE:'none',slotIsDrawer:s=>['emoji','attach','commands'].includes(s),
    COMPOSER_GAP_TIGHT:6, composerDockBottomGap:n=>Math.max(8,Math.round(n*0.95)),
    chatEffectDurationOf:(_reduce,_key,duration)=>duration,
    createLiveMessageEntranceModifier:(durationMs,delayMs,onFinish)=>({active:durationMs>0,durationMs,delayMs,onFinish}),
    NO_JUMP_LANDING:0,TouchType:{Down:0,Up:1,Cancel:2}, ScrollState:{Idle:0,Scroll:1},
    ScrollSource:{DRAG:0,FLING:1,EDGE_EFFECT:2,OTHER_USER_INPUT:3,SCROLL_BAR:4,SCROLL_BAR_FLING:5,SCROLLER:6,SCROLLER_ANIMATION:7},
    ChatPageFrameCallback:class{constructor(fn){this.onFrame=fn;}},
    setScrollActive:noop, setStickerDecodePaused:noop, noteScrollPlaceholderMotion:noop,
    drawnStageMetrics:{begin:()=>0,end:noop},DrawnStage:{}
  });
  vm.runInContext(js,runtime);
  const state = { height:800, chrome:76, bottom:722, end:true, more:false, viewer:false, jump:false,
    rect:true, rectHeight:80, edgeCalls:0, id:1 };
  const target = () => state.height-state.chrome-2;
  const p = new runtime.ChatPage(), t = new runtime.ChatTimelineSession();
  const store = {getHasMoreNewer:()=>state.more,getInitialHistoryState:()=>'ready',getInitialHistoryError:()=>'',
    isFilterFillCapped:()=>false,getOlderLoadState:()=>'',getNewerLoadState:()=>'',isInitialFillPending:()=>false,
    prefetchOlder:noop,flushScrollDeferredUpdate:noop};
  Object.assign(p,{timeline:t,store,screenH:800,screenW:400,fullViewportH:800,curViewportH:800,
    keyboardH:0,lastKeyboardH:0,composerFocused:true,surfaceActive:true,appIsForeground:true,chatId:10,bottomChromeH:76,bottomChromeMeasured:true,
    bottomChromeLayoutSeq:0,lastComposerBottomGap:0,viewportResizeSettleTimer:-1,viewportScrollRemainder:0,
    pendingReadingScrollBy:0,pendingReadingRowId:0,pendingReadingBottom:0,pendingReadingScrollExpireAt:0,
    imeTailPinned:false,imeLayoutSeq:0,drawerClosingToIme:false,imeClosingToDrawer:false,
    drawerAnimSeq:0,drawerTargetHeight:0,imeBridgeTimer:-1,pendingJumpId:0,freshClearSeq:0,lastMaxId:1,
    rowPresentations:{publish:noop},routeResumeWaiting:false,pendingScrollBottom:false,syncComposerSlot:noop,
    groupsWithClientJoinNotice:list=>list.map(head=>({head})),resolveResumeLandingChoice:()=>false,
    capturePrependAnchorSample:()=>({id:0}),captureAppendAnchorSample:()=>({id:0}),restoreCapturedAnchors:noop,
    applyResumeLanding:()=>false,consumeLiveIncomingMediaAndCommands:noop,consumeJumpToLatestIntent:noop,
    scheduleNewerTailRefresh:noop,landPendingJump:noop,mediaSave:{onSnapshot:noop},scheduleComposerEditorMount:noop,
    publishSnapshotAndChrome(_store,_list,groups){t.groups=groups;state.bottom+=65;state.end=false;},
    viewerOpen:()=>state.viewer,jumpLandingHolding:()=>state.jump,
    syncOpenDrawerHeight:noop,syncComposerBottomGap:noop,
    attachPanelOpen:false,showEmojiPanel:false,emojiPanelClosing:false,membershipState:'writable',bottomSlot:'none',bottomSafe:32,
    replyKbVisible:()=>false,command:{commandPanelActive:()=>false,dismissPanel:noop},
    mention:{mentionItems:[],dismiss:noop},inline:{inlineResults:[],dismiss:noop},
    sticker:{stickerSuggestions:[],dismiss:noop},search:{mode:false,senders:{open:false,clear:noop}},
    closeCommandDrawer:noop,dismissReplyKeyboard:noop,closeAttachPanel:noop,setEmojiPanel:noop,
    composerController:{stopEditing:noop},getUIContext:()=>({postFrameCallback:frame=>schedule(()=>frame.onFrame(time),16),
      postDelayedFrameCallback:(frame,delay)=>schedule(()=>frame.onFrame(time),delay),
      getFocusController:()=>({clearFocus:noop})}),
    composerViewport:new runtime.Viewport(),emojiDrawer:new runtime.Drawer(),
    clearImeBridge:noop,syncReturnState:noop,closeBottomPanels:noop,capMessageReuseBuckets:noop});
  Object.assign(t,{groups:[{head:{id:1,rowId:1}}],bindings:p.bindForTest(),pageVisible:true,didInitialScroll:true,
    initialTimelineMasked:false,atBottom:true,bottomFollowPending:false,stayAtUnread:false,indexGroupsLen:1,
    curEndIdx:0,curStartIdx:0,listTouchActive:false,listUserScrollActive:false,timelineScrollActive:false,
    scrollActionSeq:0,followIntentEpoch:0,userTouchSeq:0,bottomLayoutFollowSeq:0,
    selfSendFollowUntil:0,selfSendFollowToken:0,scrollWorkEpoch:0,scrollWorkTimers:new Set(),
    programmaticTailScrollActive:false,programmaticTailScrollUntil:0,programmaticTailScrollTimer:-1,
    pendingAppendAnimateMs:0,liveIncomingModifiers:new Map(),
    scroller:{isAtEnd:()=>state.end,getItemRect:()=>state.rect?
      {x:0,y:state.bottom-state.rectHeight,width:400,height:state.rectHeight}:{x:0,y:0,width:0,height:0},
      scrollEdge:()=>{state.edgeCalls++;state.bottom=target();state.end=true;},
      scrollToIndex:()=>{state.edgeCalls++;state.bottom=target();state.end=true;},
      scrollBy:(_x,dy)=>{state.bottom-=dy;}},
    pauseForViewportResize:noop,resumeAfterViewportResize:noop,driveVisibleWork:noop,scheduleScrollWork:noop,
    newerGate:{armed:true},maybeTrimWindow:noop,updateFloatDate:noop,pauseChatTgsForScroll:noop,resumeChatTgsAfterScroll:noop,
    finishInitialMessageStageForInteraction:noop,clearSelfSendFollow:noop});
  Object.assign(t.bindings,{topCard:{onPinnedUserScroll:noop},flash:{cancelFlash:noop,syncFlashRect:noop},
    onTimelineDidScroll:noop,
    playSlot:{setViewportCenter:noop,setScrolling:noop,armSettle:noop},translation:{onListSettled:noop}});
  const surface = p.surfaceBindingsForTest();
  function viewport(height) {
    const old = state.height; state.height=height; surface.onViewportAreaChange?.(old,height);
    t.handleTimelineAreaChange({globalPosition:{y:0},height});
  }
  function keyboard(height) {
    p.keyboardH=height;p.onKeyboardHeightChanged();p.handleResizeAreaChange(p.curViewportH,800-height);
    viewport(800-height);
  }
  function drawer(height, duration=0) {
    p.bottomSlot=height>0?'emoji':'none';p.showEmojiPanel=height>0;
    p.animateDrawerTo('emoji',height,duration,p.emojiDrawer.shellHeight,0,0,1,1,false);
    advance(duration+16); viewport(800-height);
  }
  function incoming() {
    const before=state.edgeCalls;
    p.onMessagesSnapshot(store,[...t.groups.map(group=>group.head),{id:++state.id}],'update');
    advance(100);
    return state.edgeCalls>before;
  }
  p.composerViewport.setWindow(400,800);p.composerViewport.resize(800);p.publishComposerViewport();
  viewport(800);
  return {p,t,surface,state,advance,viewport,keyboard,drawer,incoming,target};
}
for (const kind of ['keyboard','drawer']) {
  test(kind+' open: an incoming message follows at the measured List bottom when native end is briefly false',()=>{
    const f=fixture();f[kind](310);f.advance(450);
    f.state.end=false; f.t.refreshAtBottom();
    assert.equal(f.state.bottom,f.target());
    assert.ok(f.incoming(),'message rejected at the actual viewport bottom');
    assert.equal(f.state.bottom,f.target());
  });
}
for (const duration of [0,160]) {
  test('drawer '+duration+'ms close preserves a previously proven tail through a late viewport notification',()=>{
    const f=fixture();f.drawer(310,duration);f.advance(500);
    // The final animation callback runs first; native end and the viewport area can arrive later.
    f.p.animateDrawerTo('emoji',0,duration,310,0,0,1,1,false);
    f.advance(duration+16);
    // Native anchoring has already moved the old last row through part of the expansion.
    // Applying the entire height difference as a history offset would count that movement twice.
    f.state.bottom+=180;f.state.end=false;f.t.refreshAtBottom();
    f.viewport(800);f.advance(550);
    assert.equal(f.state.bottom,f.target(),'last bubble and composer remain separated after settling');
    assert.ok(f.incoming());assert.equal(f.state.bottom,f.target());
  });
}
for (const guard of ['history','unread','jump','viewer','hidden','drag','long-last-message']) {
  test('resize respects '+guard+' while stale native end can still be true',()=>{
    const f=fixture();
    if (guard==='history') f.state.more=true;
    if (guard==='unread') f.t.stayAtUnread=true;
    if (guard==='jump') f.p.pendingJumpId=17;
    if (guard==='viewer') f.state.viewer=true;
    if (guard==='hidden') f.t.pageVisible=false;
    if (guard==='drag') f.t.listTouchActive=true;
    if (guard==='long-last-message') { f.state.bottom=2300;f.state.rectHeight=2400; }
    f.keyboard(310);f.advance(300);f.keyboard(0);f.advance(500);
    assert.equal(f.state.edgeCalls,0,'viewport correction took over the reading position');
    assert.equal(f.incoming(),false);
  });
}

test('system IME close can finish before ArkUI commits its final List height',()=>{
  const f=fixture();f.keyboard(310);f.advance(400);
  f.p.keyboardH=0;f.p.onKeyboardHeightChanged();f.advance(190);
  f.state.bottom+=180;f.state.end=false;f.t.refreshAtBottom();
  f.p.handleResizeAreaChange(490,800);f.viewport(800);f.advance(500);
  assert.equal(f.state.bottom,f.target());assert.ok(f.incoming());
});

function settledKeyboard(wasAtEnd = true) {
  const f = fixture();
  // The first row extends outside the List even after the keyboard closes.
  f.state.rectHeight = 1900;
  if (!wasAtEnd) {
    f.state.bottom += 400;
    f.state.end = false;
    f.t.refreshAtBottom();
  }
  f.keyboard(310);
  f.advance(3000);
  assert.equal(f.state.bottom - f.target(), wasAtEnd ? 0 : 400);
  return f;
}

function notifySystemBack(f) {
  f.p.keyboardH = 0;
  f.p.onKeyboardHeightChanged();
}

function notifyParentExpansion(f) {
  f.surface.onResizeAreaChange(490, 800);
  f.surface.onViewportAreaChange?.(490, 800);
}

function notifyListExpansion(f) {
  f.state.height = 800;
  f.t.handleTimelineAreaChange({ globalPosition: { y: 0 }, height: 800 });
}

// Native geometry can change before any JS callback, so rereading either oldH
// or newH after the fact cannot reconstruct whether this user was at the end.
for (const order of [
  ['keyboard', 'parent', 'list'],
  ['list', 'parent', 'keyboard'],
  ['parent', 'list', 'keyboard']
]) {
  test('a settled IME remembers the live tail when native row geometry changes first: ' + order.join(', '), () => {
    const f = settledKeyboard();
    f.state.height = 800;
    f.state.bottom += 125;
    f.state.end = false;
    f.t.refreshAtBottom();
    const callbacks = { keyboard: notifySystemBack, parent: notifyParentExpansion, list: notifyListExpansion };
    for (const key of order) {
      callbacks[key](f);
      f.advance(16);
    }
    f.advance(900);
    assert.equal(f.state.bottom, f.target(), 'the last bubble stays attached after 3s with the keyboard open');
    f.state.end = false;
    f.t.refreshAtBottom();
    assert.ok(f.incoming(), 'the next incoming message follows the previously attached conversation');
  });
}

test('a late child List expansion can finish after the parent and keyboard have both settled', () => {
  const f = settledKeyboard();
  notifySystemBack(f);
  notifyParentExpansion(f);
  // scrollEdge against the still-small native List only reaches 412vp.
  f.advance(1200);
  assert.equal(f.state.bottom, 412);
  f.state.bottom += 125;
  f.state.end = false;
  f.t.refreshAtBottom();
  notifyListExpansion(f);
  f.advance(900);
  assert.equal(f.state.bottom, f.target(), 'actual List resize completes the pending return to bottom');
  assert.ok(f.incoming());
});

test('a late native scroll after the List has its final height can still restore the attached tail', () => {
  const f = settledKeyboard();
  f.keyboard(0);
  f.advance(1600);
  const calls = f.state.edgeCalls;
  f.state.bottom -= 185;
  f.state.end = false;
  f.t.handleTimelineWillScroll(185, 1, 6);
  f.t.handleTimelineDidScroll(185, 1);
  f.advance(1000);
  assert.equal(f.state.bottom, f.target(), 'the gap remains even though no more height events will arrive');
  const finished = f.state.edgeCalls;
  assert.ok(finished > calls);
  f.advance(5000);
  assert.equal(f.state.edgeCalls, finished, 'a settled List does not poll or repeatedly scroll');
});

for (const originalPosition of ['already reading', 'drag away', 'drag away and return', 'return before native end updates']) {
  test('a close with stale geometry respects the last user position: ' + originalPosition, () => {
    const f = settledKeyboard(originalPosition !== 'already reading');
    function scroll(offset) {
      f.t.handleTimelineScrollStart();
      f.t.handleTimelineWillScroll(offset, 1, 3);
      f.state.bottom -= offset;
      f.state.end = f.state.bottom === f.target() && originalPosition !== 'return before native end updates';
      f.t.handleTimelineDidScroll(offset, 1);
      f.t.handleTimelineScrollStop();
    }
    if (originalPosition !== 'already reading') {
      scroll(-240);
      if (originalPosition === 'drag away and return' || originalPosition === 'return before native end updates') scroll(240);
      f.advance(1700);
    }
    const calls = f.state.edgeCalls;
    f.state.height = 800;
    f.state.bottom += 125;
    f.state.end = false;
    f.t.refreshAtBottom();
    notifyListExpansion(f);
    notifySystemBack(f);
    notifyParentExpansion(f);
    f.advance(900);
    if (originalPosition === 'drag away and return' || originalPosition === 'return before native end updates') {
      assert.equal(f.state.bottom, f.target(), 'returning to the actual end rearms the remembered position');
    } else {
      assert.equal(f.state.edgeCalls, calls, 'closing the keyboard cannot turn a reading position into a tail jump');
    }
  });
}
test('touch or wheel supersedes pending IME corrections even after the finger is lifted',()=>{
  for (const source of ['touch','wheel']) {
    const f=fixture();f.keyboard(310);
    if (source==='touch') {
      f.t.handleTimelineTouch({type:0});
      f.t.handleTimelineTouch({type:1});
    } else { f.t.handleTimelineWillScroll(90,1,3); }
    f.state.bottom=1100;f.state.end=false;f.t.refreshAtBottom();
    const calls=f.state.edgeCalls;
    f.advance(450);f.keyboard(0);f.advance(500);
    assert.equal(f.state.edgeCalls,calls,source);assert.equal(f.incoming(),false);
  }
});
test('an explicit fast return-to-latest is not created just by opening an input panel near the tail',()=>{
  const f=fixture();f.state.bottom=f.target()+95;f.state.end=false;f.t.atBottom=false;
  f.keyboard(280);f.advance(400);f.keyboard(0);f.advance(500);
  assert.equal(f.state.edgeCalls,0);
});

for (const returnToEnd of [true,false]) {
  test('system Back closes the IME after the wheel stopped '+(returnToEnd?'at the live tail':'120vp from the tail'),()=>{
    const f=fixture();
    f.keyboard(310);f.advance(700);
    function wheel(offset) {
      f.t.handleTimelineScrollStart();
      f.t.handleTimelineWillScroll(offset,1,3);
      f.state.bottom-=offset;
      f.state.end=f.state.bottom===f.target();
      f.t.handleTimelineDidScroll(offset,1);
      f.t.handleTimelineScrollStop();
    }
    // A wheel can scroll within one tall bubble without a Touch.Down or an index change.
    f.state.rectHeight=600;
    wheel(-120);
    if (returnToEnd) wheel(120);
    assert.equal(f.state.bottom-f.target(),returnToEnd?0:120);
    const before=f.state.edgeCalls;
    f.p.keyboardH=0;f.p.onKeyboardHeightChanged();
    f.advance(190);
    f.p.handleResizeAreaChange(490,800);f.viewport(800);f.advance(700);
    if (returnToEnd) {
      assert.equal(f.state.bottom,f.target(),'returning to the end must rearm the next IME transition');
      f.state.end=false;f.t.refreshAtBottom();
      assert.ok(f.incoming(),'incoming messages continue to follow without a new composer focus');
    } else {
      assert.equal(f.state.edgeCalls,before,'system Back cannot take over the reading position');
    }
  });
}

for (const [gap, nativeShift] of [[310,310],[400,310],[400,125],[400,0]]) {
  test('a tall final bubble retains its '+gap+'vp reading offset after ArkUI moved it '+nativeShift+'vp',()=>{
    const f=fixture();
    f.state.rectHeight=1900;
    f.state.bottom=f.target()+gap;f.state.end=false;f.t.refreshAtBottom();
    // The keyboard notification arrives while the previous layout is still measurable.
    f.p.keyboardH=310;f.p.onKeyboardHeightChanged();
    f.p.handleResizeAreaChange(800,490);
    f.state.bottom-=nativeShift;
    f.viewport(490);f.advance(700);
    assert.equal(f.state.bottom-f.target(),gap,'only the remaining native movement needs compensating');
    assert.equal(f.state.edgeCalls,0,'the last row is visible while its bottom is still offscreen');
  });
}
test('a different message at the saved row index invalidates the keyboard reading anchor',()=>{
  const f=fixture();
  f.state.rectHeight=1900;f.state.bottom=f.target()+400;f.state.end=false;f.t.refreshAtBottom();
  f.p.keyboardH=310;f.p.onKeyboardHeightChanged();f.p.handleResizeAreaChange(800,490);
  f.t.groups=[{head:{id:2,rowId:2}}];
  f.state.bottom-=125;
  const nativeBottom=f.state.bottom;
  f.viewport(490);f.advance(700);
  assert.equal(f.state.bottom,nativeBottom,'a replacement row cannot restore the previous reading position');
  assert.equal(f.state.edgeCalls,0);
});

for (const content of ['clipped window','clipped first bubble','short conversation']) {
  test('a late 170vp gap after the keyboard closes is checked against the visible content: '+content,()=>{
    const f=fixture();
    if (content==='clipped window') {
      f.t.groups=Array.from({length:10},(_,index)=>({head:{id:index+1,rowId:index+1}}));
      f.t.curStartIdx=6;f.t.curEndIdx=9;f.t.indexGroupsLen=10;
    } else if (content==='clipped first bubble') {
      f.state.rectHeight=1900;
    }
    f.keyboard(310);f.advance(700);
    f.keyboard(0);f.advance(200);
    const before=f.state.edgeCalls;
    f.state.bottom=f.target()-170;f.state.end=true;f.t.refreshAtBottom();
    f.advance(500);
    if (content==='short conversation') {
      assert.equal(f.state.edgeCalls,before,'all visible content already fits in the List');
    } else {
      assert.equal(f.state.bottom,f.target(),'late native movement left space below a scrollable conversation');
    }
  });
}

for (const action of ['tap','tap after prior scroll','tap during native layout scroll','drag','cancel']) {
  test('dismiss open emoji drawer from list: '+action,()=>{
    const f=fixture();
    if (action==='tap after prior scroll') {
      f.t.handleTimelineTouch({type:0});f.t.handleTimelineScrollStart();
      f.t.handleTimelineWillScroll(8,1,0);f.t.handleTimelineDidScroll(8,1);
      f.t.handleTimelineTouch({type:1});f.t.handleTimelineScrollStop();
      assert.ok(f.t.listUserScrollActive,'the previous gesture still owns the floating date display');
    }
    f.drawer(310);f.advance(500);
    const before=f.state.edgeCalls;
    f.p.closeBottomPanels=()=>{
      f.p.bottomSlot='none';f.p.showEmojiPanel=false;
      f.p.animateDrawerTo('emoji',0,0,310,0,0,1,1,false);
    };
    f.t.handleTimelineTouch({type:0});
    if (action==='drag') f.t.handleTimelineWillScroll(100,1,0);
    if (action==='tap during native layout scroll') {
      f.t.handleTimelineWillScroll(5,1,6);f.t.handleTimelineDidScroll(5,1);
      assert.ok(f.t.listUserScrollActive,'the List delivered a programmatic scroll during the tap');
    }
    f.state.bottom+=180;f.state.end=false;
    f.viewport(800);f.advance(50);
    assert.equal(f.state.edgeCalls,before,'active finger retains ownership');
    f.t.handleTimelineTouch({type:action==='cancel'?2:1});f.advance(550);
    if (action.startsWith('tap')) {
      assert.equal(f.state.bottom,f.target(),'a stationary tap can complete the drawer close');
      assert.ok(f.incoming());
    } else {
      assert.equal(f.state.edgeCalls,before,'drag/cancel cannot reacquire the old position');
    }
  });
}
test('an IME-to-emoji handoff keeps the live tail through both height callbacks and the next incoming message',()=>{
  const f=fixture();f.keyboard(310);f.advance(40);
  f.p.bottomSlot='emoji';f.p.showEmojiPanel=true;f.p.emojiDrawer.closingImeToDrawer=true;
  f.p.animateDrawerTo('emoji',310,120,310,12,0,0.9,1,false);
  f.p.keyboardH=0;f.p.onKeyboardHeightChanged();
  f.p.handleResizeAreaChange(490,800);f.advance(140);
  f.state.end=false;f.t.refreshAtBottom();
  assert.ok(f.incoming());assert.equal(f.state.bottom,f.target());
  f.drawer(0,120);f.advance(500);
  assert.equal(f.state.bottom,f.target());assert.ok(f.incoming());
});
test('a new message can arrive while the native last item has no measured rect after a resize',()=>{
  const f=fixture();f.keyboard(305);
  f.state.rect=false;f.state.end=false;f.t.refreshAtBottom();
  assert.ok(f.incoming());
  f.state.rect=true;f.advance(450);
  assert.equal(f.state.bottom,f.target());
});

test('atBottom counts a two-line text bubble offset (<=90vp) as already at bottom and rejects >90vp or history/tall bubbles',()=>{
  const f=fixture();
  for (const offset of [0, 60, 80, 90]) {
    f.state.bottom=f.target()+offset;f.state.end=false;f.t.refreshAtBottom();
    assert.equal(f.t.atBottom,true,'offset '+offset+'vp should count as atBottom');
  }
  f.state.bottom=f.target()+95;f.state.end=false;f.t.refreshAtBottom();
  assert.equal(f.t.atBottom,false,'95vp exceeds the unified two-line bubble tolerance');
  // Stale isAtEnd on a tall bubble far below the composer must not report atBottom.
  f.state.rectHeight=1900;f.state.bottom=f.target()+400;f.state.end=true;f.t.refreshAtBottom();
  assert.equal(f.t.atBottom,false);
  // Unloaded newer pages are never the live bottom even within 80vp.
  f.state.rectHeight=80;f.state.bottom=f.target()+80;f.state.more=true;f.state.end=false;f.t.refreshAtBottom();
  assert.equal(f.t.atBottom,false);
});

for (const offset of [60, 90]) {
  test('within two-line bubble tolerance ('+offset+'vp): keyboard, drawer, reply/composer chrome, and incoming message all push up to bottom',()=>{
    // 1. Keyboard open/close push-up
    const fk=fixture();fk.state.bottom=fk.target()+offset;fk.state.end=false;fk.t.refreshAtBottom();
    assert.equal(fk.t.atBottom,true);
    fk.keyboard(280);fk.advance(550);
    assert.equal(fk.state.bottom,fk.target(),'keyboard push-up at '+offset+'vp');
    fk.keyboard(0);fk.advance(550);
    assert.equal(fk.state.bottom,fk.target(),'keyboard close settle at '+offset+'vp');

    // 2. Emoji drawer push-up
    const fd=fixture();fd.state.bottom=fd.target()+offset;fd.state.end=false;fd.t.refreshAtBottom();
    fd.drawer(310);fd.advance(550);
    assert.equal(fd.state.bottom,fd.target(),'drawer push-up at '+offset+'vp');

    // 3. Reply/quote bar composer chrome growth push-up
    const fr=fixture();fr.state.bottom=fr.target()+offset;fr.state.end=false;fr.t.refreshAtBottom();
    fr.state.chrome=124;fr.p.updateBottomChromeHeight(124);fr.advance(550);
    assert.equal(fr.state.bottom,fr.target(),'reply bar chrome push-up at '+offset+'vp');

    // 4. Incoming message push-up
    const fm=fixture();fm.state.bottom=fm.target()+offset;fm.state.end=false;fm.t.refreshAtBottom();
    assert.ok(fm.incoming(),'incoming message push-up at '+offset+'vp');
    assert.equal(fm.state.bottom,fm.target());
  });
}

test('reply bar push-up beyond tolerance (120vp) preserves reading position without jumping to bottom',()=>{
  const f=fixture();f.state.bottom=f.target()+120;f.state.end=false;f.t.refreshAtBottom();
  assert.equal(f.t.atBottom,false);
  f.state.chrome=124;f.p.updateBottomChromeHeight(124);f.advance(550);
  assert.equal(f.state.edgeCalls,0,'reply strip beyond 90vp must not yank reader to bottom');
});

test('swipe/tap reply while keyboard is open still pushes list up when within two-line bubble tolerance',()=>{
  const f=fixture();f.keyboard(310);f.advance(500);
  // Touching a bubble to swipe/tap reply interrupts IME follow and nudges list up 50vp.
  f.t.handleTimelineTouch({type:0});
  f.state.bottom=f.target()+50;f.state.end=false;
  f.t.handleTimelineTouch({type:1});
  f.t.refreshAtBottom();
  assert.equal(f.t.atBottom,true);
  // onReplyTo clears the touch-down interruption and begins a composer resize intent.
  f.p.imeFollowInterruptedUntil=0;
  f.p.beginComposerResizeIntent();
  f.state.chrome=124;f.p.updateBottomChromeHeight(124);f.advance(550);
  assert.equal(f.state.bottom,f.target(),'reply strip pushes list cleanly above composer even with keyboard already open');
});

test('returning within two-line bubble tolerance (75vp) while keyboard is open rearms tail close',()=>{
  const f=fixture();f.keyboard(310);f.advance(700);
  f.state.rectHeight=600;
  function wheel(offset) {
    f.t.handleTimelineScrollStart();
    f.t.handleTimelineWillScroll(offset,1,3);
    f.state.bottom-=offset;
    f.state.end=f.state.bottom===f.target();
    f.t.handleTimelineDidScroll(offset,1);
    f.t.handleTimelineScrollStop();
  }
  wheel(-160);
  wheel(85);
  assert.equal(f.state.bottom-f.target(),75);
  assert.equal(f.t.atBottom,true);
  f.p.keyboardH=0;f.p.onKeyboardHeightChanged();f.advance(190);
  f.p.handleResizeAreaChange(490,800);f.viewport(800);f.advance(700);
  assert.equal(f.state.bottom,f.target(),'closing keyboard after returning within 75vp settles flush at bottom');
});

function multiRowReadingFixture() {
  const f = fixture();
  const rowH = 120;
  const count = 20;
  let scrollOffset = 360;
  f.t.groups = Array.from({ length: count }, (_, i) => ({ head: { id: i + 1, rowId: i + 1 } }));
  f.state.height = 898;
  f.state.chrome = 88;
  f.p.bottomChromeH = 88;
  f.p.screenH = 898;
  f.p.fullViewportH = 898;
  f.p.curViewportH = 898;
  f.p.composerViewport.setWindow(400, 898);
  f.p.composerViewport.resize(898);
  f.p.publishComposerViewport();
  f.t.listViewportHeight = 898;
  f.t.atBottom = false;
  f.state.end = false;
  // Realistic ArkUI List.getItemRect: returns {0,0,0,0} whenever an item lies completely
  // outside the current List viewport [0, state.height].
  function syncVisibleRange() {
    let start = -1, end = -1;
    for (let i = 0; i < f.t.groups.length; i++) {
      const y = i * rowH - scrollOffset;
      const b = y + rowH;
      if (b > 0 && y < f.state.height) {
        if (start < 0) start = i;
        end = i;
      }
    }
    f.t.curStartIdx = start;
    f.t.curEndIdx = end;
    f.t.indexGroupsLen = f.t.groups.length;
    f.t.viewportFirstRowId = start >= 0 ? f.t.groups[start].head.rowId : 0;
    f.t.viewportLastRowId = end >= 0 ? f.t.groups[end].head.rowId : 0;
  }
  f.t.scroller = {
    isAtEnd: () => false,
    getItemRect: (index) => {
      const y = index * rowH - scrollOffset;
      const b = y + rowH;
      if (index < 0 || index >= f.t.groups.length || b <= 0 || y >= f.state.height) {
        return { x: 0, y: 0, width: 0, height: 0 };
      }
      return { x: 0, y, width: 400, height: rowH };
    },
    scrollEdge: () => { f.state.edgeCalls++; },
    scrollToIndex: () => { f.state.edgeCalls++; },
    scrollBy: (_x, dy) => {
      const maxScroll = Math.max(0, f.t.groups.length * rowH + f.state.chrome + 2 - f.state.height);
      scrollOffset = Math.max(0, Math.min(maxScroll, scrollOffset + dy));
      syncVisibleRange();
    }
  };
  f.p.syncComposerBottomGap = () => {
    const nextChrome = f.p.keyboardH > 0 ? 64 : 88;
    f.state.chrome = nextChrome;
    f.p.bottomChromeH = nextChrome;
  };
  syncVisibleRange();
  function openIme(imeH = 366) {
    f.p.beginComposerResizeIntent();
    f.p.keyboardH = imeH;
    f.p.onKeyboardHeightChanged();
    const newH = 898 - imeH;
    f.p.handleResizeAreaChange(f.state.height, newH);
    f.state.height = newH;
    syncVisibleRange();
    f.t.handleTimelineAreaChange({ globalPosition: { y: 0 }, height: newH });
    f.advance(600);
  }
  function closeIme() {
    f.p.keyboardH = 0;
    f.p.onKeyboardHeightChanged();
    f.p.handleResizeAreaChange(f.state.height, 898);
    f.state.height = 898;
    syncVisibleRange();
    f.t.handleTimelineAreaChange({ globalPosition: { y: 0 }, height: 898 });
    f.advance(600);
  }
  return { f, openIme, closeIme, scrollOffset: () => scrollOffset, syncVisibleRange };
}

test('reading mid-thread or comment history does not sink after repeated keyboard open/close cycles when bottom rows clip off-screen', () => {
  const m = multiRowReadingFixture();
  const initialOffset = m.scrollOffset();
  for (let cycle = 0; cycle < 5; cycle++) {
    m.openIme(366);
    // Net composer lift is 366 (List shrink) - 24 (bottomChromeH gap shrink) = 342vp.
    assert.equal(m.scrollOffset(), initialOffset + 342, 'cycle ' + cycle + ' open must lift rows above keyboard');
    m.closeIme();
    assert.equal(m.scrollOffset(), initialOffset, 'cycle ' + cycle + ' close must return rows to exact starting position without sinking');
  }
  assert.equal(m.f.state.edgeCalls, 0);
});

test('a tail message arriving while scrolled up keeps the reading anchor valid on keyboard open/close, while a prepend still invalidates it', () => {
  const m = multiRowReadingFixture();
  const initialOffset = m.scrollOffset();
  // Live comment arrives at tail: groups grows without triggering onScrollIndex.
  m.f.t.groups = [...m.f.t.groups, { head: { id: 21, rowId: 21 } }];
  assert.notEqual(m.f.t.indexGroupsLen, m.f.t.groups.length);
  m.openIme(366);
  assert.equal(m.scrollOffset(), initialOffset + 342, 'tail append must not drop keyboard open anchor');
  m.closeIme();
  assert.equal(m.scrollOffset(), initialOffset, 'closing keyboard returns to exact pre-keyboard reading offset');

  // Prepend shifts every row index: viewportFirstRowId/LastRowId no longer match, so capture rejects stale indices.
  m.f.t.groups = [{ head: { id: 999, rowId: 999 } }, ...m.f.t.groups];
  assert.equal(m.f.t.captureComposerResizeAnchor(898), null, 'prepended stale indices must not capture a mismatched anchor');
});

test('comment thread stackFromEndWanted stays false even if imeTailPinned is true before preImeStackFromEnd updates', () => {
  const f = fixture();
  f.p.threadRootId = 12345;
  f.p.imeTailPinned = true;
  assert.equal(f.t.stackFromEndWanted(), false);
});

for (const settled of [true, false]) {
  test('tapping timeline with ' + (settled ? 'settled' : 'fresh') + ' keyboard defers dismiss until Up and keeps tail following', () => {
    const f = fixture();
    let stopCount = 0;
    f.p.composerController = { stopEditing: () => { stopCount++; } };
    f.p.closeBottomPanels = () => {
      const hadKb = f.p.keyboardH > 0;
      if (hadKb) { f.p.composerFocused = false; f.p.composerController.stopEditing(); }
      return hadKb;
    };
    f.keyboard(310);
    if (settled) f.advance(600);
    const stopBefore = stopCount;
    f.t.handleTimelineTouch({ type: 0 });
    assert.equal(stopCount, stopBefore, 'Touch.Down must not dismiss keyboard while listTouchActive freezes sync');
    f.t.handleTimelineTouch({ type: 1 });
    assert.equal(stopCount, stopBefore + 1, 'Touch.Up dismisses keyboard after releasing touch');
    assert.equal(f.p.imeTailPinned, true, 'Touch.Up re-arms imeTailPinned before closing');
    // Simulate system IME closing frame by frame after Touch.Up
    for (const h of [210, 100, 0]) {
      f.p.keyboardH = h;
      f.p.onKeyboardHeightChanged();
      f.p.handleResizeAreaChange(f.state.height, 800 - h);
      f.state.bottom += f.state.height - (800 - h);
      f.viewport(800 - h);
      f.advance(16);
    }
    f.advance(600);
    assert.equal(f.state.bottom, f.target(), 'tail remains flush with composer after tap-dismissing keyboard');
  });
}

test('tapping timeline with keyboard open while reading mid-history keeps exact anchor instead of snapping to bottom', () => {
  const m = multiRowReadingFixture();
  let stopCount = 0;
  m.f.p.composerController = { stopEditing: () => { stopCount++; } };
  m.f.p.closeBottomPanels = () => {
    const hadKb = m.f.p.keyboardH > 0;
    if (hadKb) { m.f.p.composerFocused = false; m.f.p.composerController.stopEditing(); }
    return hadKb;
  };
  const initialOffset = m.scrollOffset();
  m.openIme(366);
  assert.equal(m.scrollOffset(), initialOffset + 342);
  m.f.t.handleTimelineTouch({ type: 0 });
  assert.equal(stopCount, 0, 'Touch.Down must not dismiss while reading mid-history');
  m.f.t.handleTimelineTouch({ type: 1 });
  assert.equal(stopCount, 1);
  m.closeIme();
  assert.equal(m.scrollOffset(), initialOffset, 'mid-history reading position returns cleanly on keyboard tap-dismiss');
  assert.equal(m.f.state.edgeCalls, 0);
});

for (const mode of ['tail', 'mid-history']) {
  test('tapping timeline with animated emoji drawer (' + mode + ') syncs scroll in the same animation frame with zero overshoot', () => {
    const m = multiRowReadingFixture();
    m.f.p.syncComposerBottomGap = () => {
      const nextChrome = 58 + m.f.p.composerBottomGap();
      m.f.state.chrome = nextChrome;
      m.f.p.bottomChromeH = nextChrome;
    };
    const restChrome = 58 + 30;
    m.f.state.chrome = restChrome;
    m.f.p.bottomChromeH = restChrome;
    const origScrollBy = m.f.t.scroller.scrollBy;
    const origScrollEdge = m.f.t.scroller.scrollEdge;
    if (mode === 'tail') {
      m.f.t.scroller.scrollEdge = () => {
        origScrollEdge();
        const maxScroll = Math.max(0, 20 * 120 + m.f.state.chrome + 2 - m.f.state.height);
        origScrollBy(0, maxScroll - m.scrollOffset());
      };
      m.f.t.scroller.scrollEdge();
      m.f.t.atBottom = true;
    }
    const startOffset = m.scrollOffset();
    m.f.p.closeBottomPanels = () => {
      m.f.p.bottomSlot = 'none';
      m.f.p.showEmojiPanel = false;
      m.f.p.animateDrawerTo('emoji', 0, 190, 340, 0, 18, 1, 0.82, false);
      return true;
    };
    // Open drawer 0 -> 340 (outer Column stays 898; only inner Stack + List viewport shrinks to 558)
    m.f.p.bottomSlot = 'emoji';
    m.f.p.showEmojiPanel = true;
    m.f.p.emojiDrawer.activeSlot = 'emoji';
    m.f.p.animateDrawerTo('emoji', 340, 0, 0, 0, 0, 1, 1, false);
    m.f.state.height = 558;
    m.syncVisibleRange();
    m.f.t.handleTimelineAreaChange({ globalPosition: { y: 0 }, height: 558 });
    m.f.advance(550);
    const openOffset = m.scrollOffset();
    assert.equal(openOffset, startOffset + 316, 'opening 340 drawer with 24vp gap tightening lifts 316vp');

    // Now tap timeline to dismiss with 190ms animation
    const scrollDeltas = [];
    m.f.t.scroller.scrollBy = (x, dy) => {
      scrollDeltas.push(dy);
      return origScrollBy(x, dy);
    };
    m.f.t.handleTimelineTouch({ type: 0 });
    assert.equal(m.f.p.bottomSlot, 'emoji', 'Touch.Down must not close drawer prematurely');
    m.f.t.handleTimelineTouch({ type: 1 });
    assert.equal(m.f.p.bottomSlot, 'none', 'Touch.Up starts animated drawer close');

    // Step through every 16ms frame checking synced movement and monotonic non-overshoot
    for (let i = 0; i < 15; i++) {
      m.f.advance(16);
      const topH = m.f.p.emojiDrawer.resolvedTopHeight();
      const curH = m.f.p.emojiDrawer.shellHeight > 0 && topH > 0 ? topH : 898;
      if (curH !== m.f.state.height) {
        m.f.state.height = curH;
        m.syncVisibleRange();
        m.f.t.handleTimelineAreaChange({ globalPosition: { y: 0 }, height: curH });
      }
      assert.ok(m.scrollOffset() >= startOffset - 0.5, 'scroll offset must never overshoot below rest floor');
    }
    m.f.advance(600);
    assert.ok(scrollDeltas.some(d => d < 0), 'animated close drove negative scrollBy per VSync frame');
    assert.ok(Math.abs(m.scrollOffset() - startOffset) < 1,
      'drawer close settles at exact pre-open offset without bounce (got ' + m.scrollOffset() + ', want ' + startOffset + ')');
  });
}

test('dragging timeline while keyboard or drawer is open dismisses immediately on first DRAG without fighting finger', () => {
  for (const kind of ['keyboard', 'drawer']) {
    const f = fixture();
    let closed = 0;
    f.p.closeBottomPanels = () => {
      closed++;
      if (kind === 'keyboard') { f.p.keyboardH = 0; } else { f.p.bottomSlot = 'none'; f.p.showEmojiPanel = false; }
      return true;
    };
    if (kind === 'keyboard') f.keyboard(310); else f.drawer(310);
    f.advance(500);
    const callsBefore = f.state.edgeCalls;
    f.t.handleTimelineTouch({ type: 0 });
    assert.equal(closed, 0, kind + ' Touch.Down defers dismiss');
    f.t.handleTimelineWillScroll(40, 1, 0);
    assert.equal(closed, 1, kind + ' first DRAG dismisses immediately');
    f.t.handleTimelineTouch({ type: 1 });
    f.advance(550);
    assert.equal(f.state.edgeCalls, callsBefore, kind + ' drag retains finger ownership without snapping back');
  }
});

test('retained-focus keyboard open where List shrinks before onKeyboardHeightChanged still pushes live tail above composer', () => {
  const m = multiRowReadingFixture();
  const rowH = 120;
  const count = m.f.t.groups.length;
  // Scroll to exact live tail with keyboard closed and verify steady-state refresh records tail ownership.
  const restMaxScroll = count * rowH + m.f.state.chrome + 2 - m.f.state.height;
  m.f.t.scroller.scrollBy(0, restMaxScroll - m.scrollOffset());
  let atEnd = true;
  const origIsAtEnd = m.f.t.scroller.isAtEnd;
  m.f.t.scroller.isAtEnd = () => atEnd;
  m.f.t.scroller.scrollEdge = () => {
    m.f.state.edgeCalls++;
    const maxScroll = Math.max(0, count * rowH + m.f.state.chrome + 2 - m.f.state.height);
    m.f.t.scroller.scrollBy(0, maxScroll - m.scrollOffset());
    atEnd = true;
  };
  m.f.t.scroller.scrollToIndex = (index) => {
    m.f.state.edgeCalls++;
    const desired = Math.max(0, (index + 1) * rowH + m.f.state.chrome + 2 - m.f.state.height);
    m.f.t.scroller.scrollBy(0, desired - m.scrollOffset());
    atEnd = true;
  };
  m.f.t.refreshAtBottom();
  assert.equal(m.f.t.atBottom, true);
  assert.equal(m.f.t.composerAtTail, true, 'steady-state tail settlement records composerAtTail');

  // Re-open keyboard WITHOUT onFocus / beginComposerResizeIntent (TextArea retained focus).
  // ArkUI RESIZE shrinks the top-anchored List FIRST, pushing bottom rows off-screen and flipping atBottom=false.
  const newH = 898 - 366;
  m.f.state.height = newH;
  atEnd = false;
  m.syncVisibleRange();
  assert.ok(m.f.t.curEndIdx < count - 1, 'top-anchored shrink pushes newest rows off-screen');
  m.f.t.refreshAtBottom();
  assert.equal(m.f.t.atBottom, false, 'onScrollIndex during shrink flipped atBottom before onAreaChange');

  // List.onAreaChange fires BEFORE onKeyboardHeightChanged.
  m.f.t.handleTimelineAreaChange({ globalPosition: { y: 0 }, height: newH });
  m.f.p.keyboardH = 366;
  m.f.p.onKeyboardHeightChanged();
  m.f.p.handleResizeAreaChange(898, newH);
  m.f.advance(600);

  const lastRect = m.f.t.scroller.getItemRect(count - 1);
  const expectedBottom = newH - m.f.state.chrome - 2;
  assert.ok(lastRect.height > 0, 'last bubble must be back inside the resized viewport');
  assert.ok(Math.abs((lastRect.y + lastRect.height) - expectedBottom) <= 2,
    'last bubble settles flush above composer (got ' + (lastRect.y + lastRect.height) + ', want ' + expectedBottom + ')');
  assert.equal(m.f.t.atBottom, true);
  m.f.t.scroller.isAtEnd = origIsAtEnd;
});

test('retained-focus mid-history keyboard open where List shrinks first recovers reading anchor against oldH', () => {
  const m = multiRowReadingFixture();
  const initialOffset = m.scrollOffset();
  const newH = 898 - 366;
  // Shrink happens BEFORE onKeyboardHeightChanged and WITHOUT beginComposerResizeIntent.
  m.f.state.height = newH;
  m.syncVisibleRange();
  m.f.t.handleTimelineAreaChange({ globalPosition: { y: 0 }, height: newH });
  m.f.p.keyboardH = 366;
  m.f.p.onKeyboardHeightChanged();
  m.f.p.handleResizeAreaChange(898, newH);
  m.f.advance(600);
  assert.equal(m.scrollOffset(), initialOffset + 342, 'mid-history rows lift by exact net keyboard height');
  assert.equal(m.f.state.edgeCalls, 0);
});

test('scrollEdge virtual-scroll undershoot (~65vp behind composer) and async contentEndOffset lag snap flush via scrollToIndex', () => {
  const f = fixture();
  let snapIndexCalls = 0;
  let committedChrome = f.state.chrome;
  // Simulate ArkUI List whose scrollEdge stops 65vp short on unmeasured tail / stale contentEndOffset,
  // while scrollToIndex(last, false, END) measures the final row and aligns to committed contentEndOffset.
  f.t.scroller.scrollEdge = () => {
    f.state.edgeCalls++;
    if (f.state.bottom > f.state.height - committedChrome - 2 + 2) {
      f.state.bottom = f.state.height - committedChrome - 2 + 65;
      f.state.end = false;
    }
  };
  f.t.scroller.scrollToIndex = (_idx, _smooth, align) => {
    assert.equal(align, 2, 'snap must use ScrollAlign.END');
    snapIndexCalls++;
    f.state.edgeCalls++;
    f.state.bottom = f.state.height - committedChrome - 2;
    f.state.end = true;
  };
  // Keyboard opens and composer chrome height grows on the next render frame (e.g. reply/multiline bar).
  f.p.keyboardH = 310;
  f.p.onKeyboardHeightChanged();
  f.p.handleResizeAreaChange(800, 490);
  f.state.height = 490;
  f.state.bottom = 490 - 76 - 2 + 65; // buried behind composer after initial shrink
  f.state.end = false;
  f.t.handleTimelineAreaChange({ globalPosition: { y: 0 }, height: 490 });
  // Simulate bottomChromeH growing to 108vp where native contentEndOffset commits one VSync later.
  f.state.chrome = 108;
  f.p.updateBottomChromeHeight(108);
  committedChrome = 108;
  f.advance(16); // next VSync postFrameCallback runs after contentEndOffset committed
  assert.ok(snapIndexCalls >= 1, 'buried tail triggers ScrollAlign.END snap instead of relying only on scrollEdge');
  assert.equal(f.state.bottom, f.target(), 'post-frame sync lands flush above updated composer chrome');
  f.advance(600);
  assert.equal(f.state.bottom, f.target());
});

test('late native layout shift after keyboard open (>500ms, e.g. IME toolbar) restores flush tail', () => {
  const f = fixture();
  f.keyboard(310);
  f.advance(700); // onViewportResizeFrame already settled and cleared imeTailPinned
  assert.equal(f.p.imeTailPinned, false);
  const callsBefore = f.state.edgeCalls;
  // Native relayout pushes last bubble 64vp behind composer without another height change.
  f.state.bottom = f.target() + 64;
  f.state.end = false;
  f.t.handleTimelineWillScroll(-64, 1, 6);
  f.t.handleTimelineDidScroll(-64, 1);
  f.advance(600);
  assert.ok(f.state.edgeCalls > callsBefore, 'late post-open layout drift re-triggers tail correction');
  assert.equal(f.state.bottom, f.target(), 'last bubble is restored flush above composer');
});

test('in-flight smoothFollowBottom guard survives keyboard-open glueBottom so pending onScrollStart cannot freeze resize', () => {
  const f = fixture();
  f.t.groups = Array.from({ length: 20 }, (_, i) => ({ head: { id: i + 1, rowId: i + 1 } }));
  f.t.curStartIdx = 12;
  f.t.curEndIdx = 19;
  f.t.indexGroupsLen = 20;
  f.t.smoothFollowBottom('liveArrival');
  assert.equal(f.t.programmaticTailScrollActive, true);
  // Keyboard opens while the smooth scroll animation has not delivered onScrollStart yet.
  f.p.beginComposerResizeIntent();
  f.p.keyboardH = 310;
  f.p.onKeyboardHeightChanged();
  // Pending onScrollStart from the smooth tail scroll arrives now.
  f.t.handleTimelineScrollStart();
  assert.equal(f.t.timelineScrollActive, false, 'glueBottom must not drop active programmatic tail guard');
  f.p.handleResizeAreaChange(800, 490);
  f.viewport(490);
  f.advance(600);
  assert.equal(f.state.bottom, f.target(), 'keyboard resize completes cleanly without being blocked by timelineScrollActive');
});

test('ChatComposerInput wires TextArea Touch.Down to onEditorTouch so retained-focus re-taps pre-arm composer resize', () => {
  const inputSrc = fs.readFileSync('entry/src/main/ets/pages/chat/ChatComposerInput.ets', 'utf8');
  const hostSrc = fs.readFileSync('entry/src/main/ets/pages/chat/ChatComposerHost.ets', 'utf8');
  const pageSrc = fs.readFileSync('entry/src/main/ets/pages/chat/ChatPage.ets', 'utf8');
  assert.ok(inputSrc.includes('@Event onEditorTouch'), 'ChatComposerInput exposes onEditorTouch');
  assert.ok(inputSrc.includes('this.onEditorTouch()'), 'TextArea onTouch(Down) invokes onEditorTouch');
  assert.ok(hostSrc.includes('onEditorTouch: this.onEditorTouch'), 'ChatComposerHost forwards onEditorTouch');
  assert.ok(/onEditorTouch:\s*\(\):\s*void\s*=>\s*\{[\s\S]{0,160}this\.beginComposerResizeIntent\(\)/.test(pageSrc),
    'ChatPage arms beginComposerResizeIntent on TextArea touch down');
});

function asyncReadingFixture() {
  const f = fixture();
  const rowH = 120;
  const count = 20;
  let scrollOffset = 360;
  let queuedScrollBy = 0;
  const scrollByCalls = [];
  f.t.groups = Array.from({ length: count }, (_, i) => ({ head: { id: i + 1, rowId: i + 1 } }));
  f.state.height = 898;
  f.state.chrome = 88;
  f.p.bottomChromeH = 88;
  f.p.screenH = 898;
  f.p.fullViewportH = 898;
  f.p.curViewportH = 898;
  f.p.composerViewport.setWindow(400, 898);
  f.p.composerViewport.resize(898);
  f.p.publishComposerViewport();
  f.t.listViewportHeight = 898;
  f.t.atBottom = false;
  f.state.end = false;
  function syncVisibleRange() {
    let start = -1, end = -1;
    for (let i = 0; i < f.t.groups.length; i++) {
      const y = i * rowH - scrollOffset;
      const b = y + rowH;
      if (b > 0 && y < f.state.height) {
        if (start < 0) start = i;
        end = i;
      }
    }
    f.t.curStartIdx = start;
    f.t.curEndIdx = end;
    f.t.indexGroupsLen = f.t.groups.length;
    f.t.viewportFirstRowId = start >= 0 ? f.t.groups[start].head.rowId : 0;
    f.t.viewportLastRowId = end >= 0 ? f.t.groups[end].head.rowId : 0;
  }
  f.t.scroller = {
    isAtEnd: () => false,
    getItemRect: (index) => {
      const y = index * rowH - scrollOffset;
      const b = y + rowH;
      if (index < 0 || index >= f.t.groups.length || b <= 0 || y >= f.state.height) {
        return { x: 0, y: 0, width: 0, height: 0 };
      }
      return { x: 0, y, width: 400, height: rowH };
    },
    scrollEdge: () => { f.state.edgeCalls++; },
    scrollToIndex: () => { f.state.edgeCalls++; },
    // Simulate ArkUI asynchronous scrollBy: getItemRect stays unchanged until flushFrame().
    scrollBy: (_x, dy) => {
      scrollByCalls.push(dy);
      queuedScrollBy += dy;
    }
  };
  f.p.syncComposerBottomGap = () => {
    const nextChrome = f.p.keyboardH > 0 ? 64 : 88;
    f.state.chrome = nextChrome;
    f.p.bottomChromeH = nextChrome;
  };
  function flushFrame() {
    if (queuedScrollBy === 0) return;
    const applied = queuedScrollBy;
    queuedScrollBy = 0;
    const maxScroll = Math.max(0, f.t.groups.length * rowH + f.state.chrome + 2 - f.state.height);
    const prev = scrollOffset;
    scrollOffset = Math.max(0, Math.min(maxScroll, scrollOffset + applied));
    syncVisibleRange();
    if (scrollOffset !== prev) {
      f.t.handleTimelineDidScroll(scrollOffset - prev, 1);
    }
  }
  syncVisibleRange();
  return {
    f,
    flushFrame,
    scrollOffset: () => scrollOffset,
    queuedScrollBy: () => queuedScrollBy,
    scrollByCalls,
    clearCalls: () => { scrollByCalls.length = 0; },
    syncVisibleRange
  };
}

test('async scrollBy: closing keyboard in same frame as bottomChromeH update does not double-overshoot', () => {
  const m = asyncReadingFixture();
  const initialOffset = m.scrollOffset();
  // Open keyboard and commit frame
  m.f.p.beginComposerResizeIntent();
  m.f.p.keyboardH = 366;
  m.f.p.onKeyboardHeightChanged();
  m.f.p.handleResizeAreaChange(898, 532);
  m.f.state.height = 532;
  m.syncVisibleRange();
  m.f.t.handleTimelineAreaChange({ globalPosition: { y: 0 }, height: 532 });
  m.flushFrame();
  m.f.advance(600);
  assert.equal(m.scrollOffset(), initialOffset + 342);

  // Close keyboard: List grows 532->898 and bottomChromeH grows 64->88 in the SAME frame before scrollBy commits.
  m.clearCalls();
  m.f.p.keyboardH = 0;
  m.f.p.onKeyboardHeightChanged();
  m.f.p.handleResizeAreaChange(532, 898);
  m.f.state.height = 898;
  m.syncVisibleRange();
  m.f.t.handleTimelineAreaChange({ globalPosition: { y: 0 }, height: 898 });
  m.f.state.chrome = 88;
  m.f.p.updateBottomChromeHeight(88);
  assert.equal(m.queuedScrollBy(), -342, 'same-frame calls must total -342 instead of double-overshooting to ~-680');
  m.flushFrame();
  m.f.advance(600);
  assert.equal(m.scrollOffset(), initialOffset, 'returns exactly to initial reading offset');
  assert.ok(m.scrollByCalls.every(d => d <= 0), 'zero reverse overshoot corrections during keyboard close');
});

test('async scrollBy: opening keyboard in same frame as bottomChromeH update does not double-overshoot', () => {
  const m = asyncReadingFixture();
  const initialOffset = m.scrollOffset();
  m.f.p.beginComposerResizeIntent();
  m.f.p.keyboardH = 366;
  m.f.p.onKeyboardHeightChanged();
  m.f.p.handleResizeAreaChange(898, 532);
  m.f.state.height = 532;
  m.syncVisibleRange();
  m.f.t.handleTimelineAreaChange({ globalPosition: { y: 0 }, height: 532 });
  // Simulate same-frame bottomChromeH shrink (88 -> 64) before the first scrollBy commits.
  m.f.p.bottomChromeH = 88;
  m.f.state.chrome = 64;
  m.f.p.updateBottomChromeHeight(64);
  assert.equal(m.queuedScrollBy(), 342, 'same-frame calls must total +342 instead of double-overshooting to ~+680');
  m.flushFrame();
  m.f.advance(600);
  assert.equal(m.scrollOffset(), initialOffset + 342, 'lands exactly at lifted reading offset');
  assert.ok(m.scrollByCalls.every(d => d >= 0), 'zero reverse overshoot corrections during keyboard open');
});
