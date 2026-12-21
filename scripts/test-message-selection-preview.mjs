// Exercise the production touch, hold and selection-preview handlers of each renderer.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const root = 'entry/src/main/ets/';
let now = 0, preflight = 0, canceledPreflights = 0, touchDrags = 0, allow = true;
const nop = () => {};
const ctx = vm.createContext({
  Date: { now: () => now }, TouchType: { Down: 0, Move: 1, Up: 2, Cancel: 3 },
  SourceType: { TouchScreen: 0 },
  messageGesturePolicy: scheme => ({ longPressSelects: scheme === 'tapFirst', longPressOpensMenu: scheme === 'classic' }),
  preflightMessageDrag: () => { preflight++; return () => { canceledPreflights++; }; }, startMessageTouchDrag: () => { touchDrags++; return allow; },
  messageDragType: () => 'general.plain-text', tableScrollTouched: () => false,
  logW: nop, probeHit: nop, preview: false, isEdgeSwipeStart: () => false, hitSenderAvatarColumn: () => false, menuPreviewCompact: () => false
});
function evaluate(source) {
  return vm.runInContext(ts.transpileModule(source, {compilerOptions: {target: ts.ScriptTarget.ES2022}}).outputText, ctx);
}
evaluate(fs.readFileSync(root + 'util/firstFinger.ets', 'utf8').replace(/\bexport /g, ''));
function methods(name, names) {
  const source = fs.readFileSync(root + 'pages/chat/' + name + '.ets', 'utf8').replace(/\bstruct /g, 'class ');
  const ast = ts.createSourceFile(name + '.ts', source, ts.ScriptTarget.Latest, true);
  const type = ast.statements.find(n => ts.isClassDeclaration(n) && n.name?.text === name);
  const selected = names.map(method => {
    const body = type?.members.find(m => m.name?.getText(ast) === method);
    assert.ok(body, name + '.' + method);
    return body.getText(ast);
  });
  function bind(method, attribute, offset) {
    assert.ok(offset >= 0, name + '.' + attribute);
    const callback = ts.createSourceFile(name + method + '.ts',
      source.slice(offset + attribute.length), ts.ScriptTarget.Latest, true);
    const arrow = callback.statements[0].expression;
    selected.push(method + '(' + arrow.parameters[0].getText(callback) + ')' + arrow.body.getText(callback));
  }
  if (name !== 'SelectionSession') {
    bind('nativeStart', '.onDragStart(', source.indexOf('.onDragStart('));
    if (name !== 'DrawnMessageRow') {
      const lastHold = source.lastIndexOf('LongPressGesture(');
      const outer = source.indexOf('.onAction(', lastHold);
      bind('bodyHold', '.onAction(', source.indexOf('.onAction(', source.indexOf('LongPressGesture({ fingers: 1, repeat: false, duration: MESSAGE_HOLD_MENU_MS }')));
      bind('outerHold', '.onAction(', outer);
      bind('outerTouch', '.onTouch(', source.indexOf('.onTouch(', outer));
      const avatar = source.indexOf('LongPressGesture().onAction((event: GestureEvent)');
      bind('avatarHold', '.onAction(', source.indexOf('.onAction(', avatar));
    }
  }
  return evaluate('(class {\n' + selected.join('\n') + '\n})');
}
const Gesture = evaluate(fs.readFileSync(root + 'util/messageDragGesture.ets', 'utf8')
  .replace(/\bexport /g, '') + '\nMessageDragGesture');
const Selection = methods('SelectionSession', ['beginPreview']);
function selection() {
  return Object.assign(new Selection(), {
    previewSequence: 0, previewIds: [], chosen: [], selectRow(ids) { this.chosen.push(...ids); }
  });
}
function tracked(name) {
  const drawn = name === 'DrawnMessageRow';
  const handlers = drawn ? ['dragTouch', 'longPress', 'invokeLongPress'] : ['onDragSourceTouch', 'onLongPress'];
  if (name === 'MessageBubbleShell') handlers.push('clearTransientState');
  if (name === 'LightweightPlainTextBubble') handlers.push('resetTransient');
  const Table = methods(name, [...handlers, 'aboutToRecycle']);
  return function row(selected, id = 3, draggable = true, scheme = 'tapFirst') {
    const msg = {id, rowId:id, text:'fixture', contentType: 'text'};
    const group = {head:msg, memberIds:draggable ? [id] : [id,id+1]};
    const data = {chatId:123, selectionActive:false};
    const host = Object.assign(new Table(), {
      dragGesture:new Gesture(), msg, group, rowGroup:group, data, rowData:data, memberIds:group.memberIds,
      chatId:123, touchChatId:123, touchRowId:id, touchX:8,
      deleteNodeKey:'row', presentationActive:false, layoutRetention:{release:nop}, leaveCapture:{reset:nop},
      interaction:{reset:nop}, channels:{detach:nop}, albumCanvas:{reset:nop}, media:{recycle:nop},
      detachMessageChannels:nop, detachChannels:nop, context:{resetInteraction:nop}, env:{gestureScheme:scheme},
      plan:{bubbleX:0,avatar:{width:0}}, rowToCanvasX:x=>x, reactionAt:()=>null,
      actions:{onPreviewMessages:ids=>selected.beginPreview(ids), onSelectMessages:ids=>selected.selectRow(ids)},
      painter:{reset:nop}, avatarPainter:{reset:nop}, foreground:{press:nop,reset:nop}, canDragMessage:()=>draggable, dragContentReady:()=>true,
      getUIContext:()=>({}), recordMenuOffset:nop, recordRowMenuOffset:nop, recordRowMenu:nop, askEditable:nop, askDeletable:nop, askReadInfo:nop,
      compactMenuContext:()=>false, hasLiveVideoSurface:()=>false, openMenu(){ this.menuShown=true; },
      notifyDragNeedsDownload(){ this.notices++; }, notices:0
    });
    function touch(type, time, dx=0, fingers=1, source=0) {
      now = time;
      const finger={id:1,x:8+dx,windowX:8+dx,windowY:10,y:10};
      const event={type,source,touches:type===2||type===3 ? []:Array(fingers).fill(finger),
        changedTouches:[finger],target:{area:{width:60}}};
      if (drawn) host.dragTouch(event); else host.onDragSourceTouch(event);
    }
    function hold(){
      now=420;
      const event={fingerList:[{localX:8,localY:10}],target:{area:{width:60}}};
      if (drawn) host.longPress(event); else host.bodyHold(event);
    }
    return {host,touch,hold};
  };
}
for (const name of ['MessageBubbleShell','DrawnContentRow','LightweightPlainTextBubble','DrawnMessageRow']) {
  const row=tracked(name);
  for (const draggable of [true,false]) {
    const s=selection(), r=row(s,3,draggable);
    const baseline=preflight;
    r.touch(0,0); r.hold();
    assert.equal(preflight-baseline,draggable ? 1:0,name+' preflights only a draggable body');
    const expected=draggable?[3]:[3,4];
    assert.deepEqual([...s.previewIds],expected,name+' previews the whole row');
    assert.deepEqual(s.chosen,[]);
    r.touch(2,500); r.touch(2,501);
    assert.deepEqual(s.chosen,expected,name+' commits once on stationary release');
    assert.equal(s.previewIds.length,0);
  }
  {
    const s=selection(), r=row(s), before=canceledPreflights;
    r.touch(0,0); r.touch(1,60,21);
    assert.equal(canceledPreflights,before+1,name+' releases an early scrolling contact before lift');
    r.touch(2,170,24);
    assert.equal(canceledPreflights,before+1);
  }
  for (const ending of ['cancel','multitouch','reset','drag','denied','missing']) {
    if (name==='LightweightPlainTextBubble' && ending==='missing') continue;
    const s=selection(), r=row(s);
    r.touch(0,0); r.hold();
    const started=touchDrags;
    if (ending==='cancel') r.touch(3,430);
    if (ending==='multitouch') r.touch(1,430,2,2);
    if (ending==='reset') r.host.aboutToRecycle();
    if (ending==='drag'||ending==='denied'||ending==='missing') {
      allow=ending!=='denied';
      if (ending==='missing') r.host.dragContentReady=()=>false;
      r.touch(1,480,50);
      assert.equal(touchDrags-started,ending==='missing'?0:1,name+' deliberate drag');
      if (ending==='missing') assert.equal(r.host.notices,1);
    }
    r.touch(2,520);
    assert.deepEqual(s.chosen,[],name+' '+ending+' does not select');
    assert.equal(s.previewIds.length,0,name+' '+ending+' clears preview');
    allow=true;
  }
  for (const finishOld of ['reset','release','drag']) {
    const s=selection(), first=row(s,1), second=row(s,2);
    first.touch(0,0); first.hold(); second.touch(0,0); second.hold();
    if (finishOld==='release') first.touch(2,520);
    else if (finishOld==='drag') first.touch(1,500,55);
    else first.host.aboutToRecycle();
    assert.deepEqual([...s.previewIds],[2],name+' later row keeps preview');
    assert.deepEqual(s.chosen,[]);
    second.touch(2,560); assert.deepEqual(s.chosen,[2]);
  }
  {
    const s = selection(), r = row(s);
    r.touch(0, 0); r.touch(3, 90); r.hold();
    assert.deepEqual(s.chosen, [], name + ' stale body hold cannot select after cancellation');
    assert.equal(s.previewIds.length, 0);
  }
  if (name !== 'DrawnMessageRow') {
    for (const fingerList of [new Array(1), [null], []]) {
      const s = selection(), r = row(s);
      r.host.outerHold({fingerList, target: {area: {width: 60}}});
      assert.deepEqual(s.chosen, [3], name + ' missing coordinate preserves whitespace hold');
      r.host.outerTouch({type: 0, touches: fingerList, changedTouches: []});
      const positions = [];
      Object.assign(r.host.msg, {senderIsUser: true, senderId: 2, senderName: 'sender'});
      r.host.actions.onAvatarLongPress = (_id, _name, y) => positions.push(y);
      r.host.avatarHold({fingerList});
      r.host.avatarHold({fingerList: [{globalY: 71}]});
      assert.deepEqual(positions, [undefined, 71], name + ' avatar uses coordinates only when available');
    }
    const s = selection(), r = row(s);
    r.touch(0, 0); r.hold(); r.touch(2, 500);
    assert.deepEqual(s.chosen, [3]);
    // After leaving selection, start a new contact on whitespace of the same row.
    now = 700;
    r.host.outerTouch({type: 0, touches: [{windowX: 8}], changedTouches: []});
    now = 1120;
    r.host.outerHold({fingerList: [{localX: 8}], target: {area: {width: 60}}});
    assert.deepEqual(s.chosen, [3, 3], name + ' the next whitespace hold acts on the same row');
  }
  const s=selection(), classic=row(s,1,true,'classic');
  classic.touch(0,0); classic.hold(); classic.touch(2,500);
  assert.ok(classic.host.menuShown || classic.host.context.msgContextMenuShown,name+' classic opens menu');
  assert.equal(s.previewIds.length,0); assert.deepEqual(s.chosen,[]);
}
console.log('PASS: four renderers commit stationary holds, preserve classic menus, clear previews on drag/cancel/reuse, and isolate overlapping rows');

// Replay the same renderers with the actual preflight, grant cancellation, native
// publisher and touch publisher. Only TDLib and the ArkUI drag controller are fake.
const requests = [], timers = new Map();
let timerId = 0, dataLoadParams, protectedMessage = false;
const client = {
  async send(request) {
    requests.push(request['@type']);
    if (request['@type'] === 'getMessageProperties') return {can_be_forwarded: !protectedMessage};
    assert.equal(request['@type'], 'getMessage');
    return {chat_id: request.chat_id, id: request.message_id, content: {
      '@type': 'messageText', text: {text: 'original message'}
    }};
  },
  onUpdate: () => nop
};
Object.assign(ctx, {
  getTdClient: () => client, getActiveTdAccountSlot: () => 'first',
  setTimeout(fn, delay) {
    timers.set(++timerId, {fn, at: now + delay});
    return timerId;
  },
  clearTimeout: id => timers.delete(id),
  DragResult: {DRAG_CANCELED: -1},
  udc: {PlainText: class {}, UnifiedData: class {
    constructor(record) { this.records = [record]; this.properties = {}; }
  }}
});
function advanceTo(time) {
  now = time;
  for (const [id, timer] of timers) {
    if (timer.at > time) continue;
    timers.delete(id);
    timer.fn();
  }
}
for (const name of ['util/messageDragOrigin', 'util/messageDrag', 'services/MessageDragSource']) {
  evaluate(fs.readFileSync(root + name + '.ets', 'utf8')
    .replace(/^import\s[\s\S]*?;\r?\n/gm, '').replace(/\bexport /g, ''));
}
const flush = () => new Promise(resolve => setImmediate(resolve));
for (const name of ['MessageBubbleShell', 'DrawnContentRow', 'LightweightPlainTextBubble', 'DrawnMessageRow']) {
  const row = tracked(name);
  for (const mouse of [false, true]) {
    for (const denied of [false, true]) {
      protectedMessage = denied;
      const selected = selection(), r = row(selected);
      let snapshots = 0;
      const event = {setDataLoadParams(params) { dataLoadParams = params; }, setResult: nop};
      r.host.getUIContext = () => ({
        getComponentSnapshot: () => ({getSync() { snapshots++; return {}; }}),
        getDragController: () => ({executeDrag(_item, opts) { dataLoadParams = opts.dataLoadParams; return Promise.resolve(); }})
      });
      dataLoadParams = undefined;
      r.touch(0, 0, 0, 1, mouse ? 1 : 0);
      if (mouse) {
        r.touch(1, 30, 16, 1, 1); // The native recognizer fires after mouse travel.
        await flush();
        const info = r.host.nativeStart(event);
        assert.equal(!!info.extraInfo, !denied, name + ' mouse grant survives travel until native recognizer');
      } else {
        advanceTo(200);
        await flush();
        r.hold();
        r.touch(1, 480, 50);
        assert.equal(snapshots, denied ? 0 : 1, name + ' touch grant survives until the snapshot');
      }
      assert.equal(!!r.host.draggingMessage, !denied, name + ' only an accepted publisher enters dragging UI');
      assert.equal(selected.previewIds.length, 0);
      assert.deepEqual(selected.chosen, []);
      r.touch(2, 540, 50);
      assert.equal(!!dataLoadParams, !denied);
      if (!denied) {
        const data = await dataLoadParams.delayedDataLoadHandler();
        assert.equal(data.records[0].textContent, 'original message', name + ' release preserves the claimed provider');
      }
    }
  }
  const since = requests.length;
  for (const terminal of ['early scroll', 'release', 'cancel', 'recycle', 'new contact']) {
    const r = row(selection());
    r.touch(0, 0);
    if (terminal === 'early scroll') r.touch(1, 30, 15);
    if (terminal === 'release') r.touch(2, 40);
    if (terminal === 'cancel') r.touch(3, 40);
    if (terminal === 'recycle') r.host.aboutToRecycle();
    if (terminal === 'new contact') {
      r.host.canDragMessage = () => false;
      r.touch(0, 40);
    }
    advanceTo(200);
  }
  assert.equal(requests.length, since, name + ' early termination releases the pending authorization');
}
console.log('PASS: four real renderer/publisher paths deliver granted touch and mouse drags, refuse protected messages, and cancel pending grants on scrolling, restart and recycle');
