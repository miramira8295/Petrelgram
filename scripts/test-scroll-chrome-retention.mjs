import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';
const ts=(await import(process.env.TYPESCRIPT_MODULE||'typescript')).default;
const root='entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/pages/chat/';
function method(file,name){const s=fs.readFileSync(root+file+'.ts','utf8'),a=ts.createSourceFile(file,s,ts.ScriptTarget.Latest,true),c=a.statements.find(n=>ts.isClassDeclaration(n)&&n.name.text===file);return c.members.find(n=>n.name?.getText(a)===name).getText(a);}
const calls=[],children=[],glassHosts=[];let tapped=0;
const ui=name=>new Proxy({}, {get:(_,key)=>(...args)=>calls.push([name,key,...args])});
const enums=new Proxy({}, {get:(_,k)=>k});
const ctx=vm.createContext({Monitor:()=>()=>{},chatPlainFill:()=>({type:10001}),systemMaterialState:{chatEnabled:false},chatMaterialEnabled:level=>level>=-2&&level<=2,Context:{animation(){}},__Common__:ui('__Common__'),Stack:ui('Stack'),Row:ui('Row'),Column:ui('Column'),Text:ui('Text'),If:ui('If'),
 Button:ui('Button'),SymbolGlyph:ui('SymbolGlyph'),LoadingProgress:ui('LoadingProgress'),
 Visibility:enums,HitTestMode:enums,Alignment:enums,Direction:enums,TouchType:enums,FlexAlign:enums,FontWeight:enums,TextAlign:enums,VerticalAlign:enums,
 Color:enums,ButtonType:enums,Curve:enums,EffectScope:enums,EffectDirection:enums,
 BounceSymbolEffect:class{},ViewStackProcessor:{visualState(){}},$r:x=>x,
 COLOR_PRIMARY:'primary',COLOR_TEXT_PRIMARY:'text',COLOR_ON_PRIMARY:'white',KEY_POWER_SMOOTH_TRANSITIONS:'smooth',
 plainGlassFill:x=>x,plainBackdropBlur:()=>16,hdsVisualEffect:(kind,active)=>({kind,active}),powerAnimationDuration:()=>0,
 formatViewCount:n=>String(n),plural:()=>'',
 NativeGlassHost:class{constructor(_owner,params){glassHosts.push(params);}},
 ScrollFab:class{constructor(_owner,params){children.push(params);}},ViewPU:{create(){}},ViewV2:{create(){}}
});
const run=s=>vm.runInContext(ts.transpileModule(s,{compilerOptions:{target:ts.ScriptTarget.ES2020}}).outputText,ctx);
const init=o=>{o.observeComponentCreation2=cb=>cb(1,true);o.ifElseBranchUpdateFunction=(_,cb)=>cb();return o;};
// Replay the actual gesture subscription and both animation phases, with platform callbacks under test control.
let sensor, initialHand, subscriptions = 0, unsubscriptions = 0, timerSerial = 0;
const timers = new Map();
const animations = [];
Object.assign(ctx, {
 canIUse:()=>true,
 motion:{
  HoldingHandStatus:{LEFT_HAND_HELD:1,RIGHT_HAND_HELD:2},
  on(_type,cb){assert.equal(sensor,undefined);sensor=cb;subscriptions++;if(initialHand)cb(initialHand);},
  off(_type,cb){assert.equal(sensor,cb);sensor=undefined;unsubscriptions++;}
 },
 setTimeout(cb,ms){const id=++timerSerial;timers.set(id,{cb,ms});return id;},
 clearTimeout(id){timers.delete(id);}
});
const flushTimers=match=>{for(const [id,t] of [...timers]){if(match(t.ms)){timers.delete(id);t.cb();}}};
const compiled = name => fs.readFileSync(root+name+'.ts','utf8')
 .replace(/^import .*;\s*$/gm,'').replace(/^\s*@(ObservedV2|Trace)\s*$/gm,'').replace(/\bexport /g,'');
const members = ['commandSuggestionsVisible','composerPopupVisible','floatingActionsAllowed','showArrow','showMention',
 'syncFab','aboutToAppear','aboutToDisappear','floatingActions'].map(name=>method('ChatPageSurface',name))
 .join('\n').replace(/^\s*@(Computed|Monitor).*$/gm,'');
run(`${compiled('../../util/unreadBadge')}\n${compiled('../../util/holdingHandSetting')}\n${compiled('ChatHoldingHand')}\n${compiled('ChatFabPlacement')}\nclass Surface {${members}} globalThis.Surface=Surface; globalThis.Placement=ChatFabPlacement; globalThis.setHoldingHandEnabled=setHoldingHandEnabled;`);
const starts=[];
const placement=new ctx.Placement(()=>({animateTo(options,change){
 starts.push(placement.shiftX());
 change();animations.push(options.onFinish);
}}));
const surface=init(new ctx.Surface());Object.assign(surface,{search:{mode:false},emojiDrawer:{shellHeight:0},showEmojiPanel:false,
 fab:placement,chatInteractive:true,isGroup:false,selecting:false,
 timeline:{initialMessageTransitionSettled:true},membershipState:'writable',replyKeyboardVisible:false,command:{commandPanelActive:()=>false},
 hasReturnTarget:false,unreadMentions:{count:0,busy:false,next(){}},pendingJumpId:0,unreadBadge:3,scrollToBottomBusy:false,bottomChromeH:76,chromeIconColor:'ink',onReturnTap:()=>tapped++});
for(const [target,mention] of [[false,0],[true,0],[false,2],[true,2]]){
 surface.hasReturnTarget=target;surface.unreadMentions.count=mention;children.length=0;calls.length=0;surface.syncFab();surface.floatingActions();
 assert.equal(!!sensor,target||mention>0);
 assert.equal(children.length,1+(mention>0?1:0));assert.equal(children[0].active,target);
 const margins=calls.filter(c=>c[1]==='margin').map(c=>c[2]);
 assert.equal(margins[0].bottom,84);if(mention)assert.equal(margins[1].bottom,84+(target?60:0));
 assert.ok(margins.every(m=>m.right===14 && m.left===0));
}
assert.equal(subscriptions,1,'the two buttons share a single observer');
for(const gate of ['search','emoji','drawer']){
 surface.search.mode=gate==='search';surface.showEmojiPanel=gate==='emoji';surface.emojiDrawer.shellHeight=gate==='drawer'?100:0;
 children.length=0;surface.syncFab();surface.floatingActions();assert.equal(children.length,1);assert.equal(children[0].active,false);
 assert.equal(unsubscriptions,0,'deferred unsubscribe avoids churning motion.off during transient gates');
}
flushTimers(ms=>ms>=1000);
assert.equal(sensor,undefined,'idle timer eventually unsubscribes');
assert.equal(unsubscriptions,1);
run(`class Fab {${method('ScrollFab','initialRender')}} globalThis.Fab=Fab;`);
const fab=init(new ctx.Fab());Object.assign(fab,{active:false,busy:false,mention:false,unreadCount:3,iconColor:'ink',systemMaterialLevel:-4,onTap:()=>tapped++});
for(const material of [false,true])for(const active of [false,true])for(const busy of [false,true]){
 fab.systemMaterialLevel=material?0:-4;
 fab.active=active;fab.busy=busy;calls.length=0;glassHosts.length=0;fab.initialRender();
 assert.equal(glassHosts.length,1);
 assert.equal(glassHosts[0].effectsEnabled,material,'return control follows the opt-in in both directions');
 assert.ok(!calls.some(c=>['backdropBlur','backgroundEffect','shadow'].includes(c[1])));
 assert.ok(calls.some(c=>c[1]==='visibility'&&c[2]===(active?'Visible':'Hidden')));
 assert.ok(calls.some(c=>c[1]==='accessibilityLevel'&&c[2]===(active?'auto':'no-hide-descendants')));
 const before=tapped;for(const c of calls.filter(c=>c[1]==='onClick'))c[2]();
 assert.equal(tapped-before,active&&!busy?2:0,'hidden/busy button AND badge cannot dispatch');
}
const render = () => {
 children.length=0;calls.length=0;surface.syncFab();surface.floatingActions();
 const values = key=>calls.filter(c=>c[1]===key).map(c=>c[2]);
 assert.equal(values('direction')[0],'Ltr');
 assert.equal(values('clip')[0],true);
 return {margins:values('margin'),dx:values('translate').map(v=>v.x),align:values('alignContent')[0],hit:values('hitTestBehavior')[0]};
};
const setHand = hand=>{sensor(hand);flushTimers(ms=>ms<1000);};
const touch = (type,id)=>({type,changedTouches:[{id}]});
surface.emojiDrawer.shellHeight=0;initialHand=1;surface.aboutToAppear();
// Check the visible circle edge against the actual compiled positioning, including the badge.
const geometry = [];
for(const group of [false,true])for(const selecting of [false,true])for(const hand of [2,1]){
 surface.isGroup=group;surface.selecting=selecting;setHand(hand);
 const view=render();
 assert.equal(view.align,hand===1?'BottomStart':'BottomEnd');
 assert.deepEqual(view.margins.map(m=>m.bottom),[84,144]);
 for(const [i,m] of view.margins.entries()){
  calls.length=0;Object.assign(fab,{active:true,mention:false},children[i]);fab.initialRender();
  const attr=(name,key)=>calls.find(c=>c[0]===name && c[1]===key)[2];
  const outer=attr('Stack','width'), x=attr('Stack','position').x, circle=attr('Button','width');
  const distance=hand===1?m.left+x:m.right+outer-x-circle;
  geometry.push({group,selecting,hand,control:i?'@':'arrow',distance});
  if(!i)assert.equal(attr('Row','position').x+attr('Row','width'),x+circle);
 }
}
assert.deepEqual(geometry.filter(item=>item.distance!==14),[],'each visible circle must be 14vp from its edge');
assert.equal(calls.find(c=>c[0]==='Stack' && c[1]==='width')[2],46,'no asymmetric empty hit area');
// Root contact includes both the independent badge and the button.
const arrow=children[0],mention=children[1];
calls.length=0;Object.assign(fab,arrow);fab.initialRender();
const contact=calls.find(c=>c[0]==='Stack' && c[1]==='onTouch')[2];
contact(touch('Down',10));mention.onContact(touch('Down',11));
setHand(2);assert.equal(placement.left,true);
contact(touch('Up',10));await Promise.resolve();assert.equal(placement.left,true);
mention.onContact(touch('Cancel',11));await Promise.resolve();
assert.equal(render().align,'BottomEnd');assert.equal(animations.length,0,'reduced motion snaps only after release');
ctx.powerAnimationDuration=(_,duration)=>duration;
setHand(1);assert.deepEqual(render().dx,[60,60]);assert.equal(render().hit,'Transparent');
for (const params of children) {
 assert.equal(params.switchingSide,true);
 calls.length=0;Object.assign(fab,{active:true},params);fab.initialRender();
 assert.equal(calls.find(c=>c[0]==='Stack' && c[1]==='hitTestBehavior')[2],'Block',
   'a moving control blocks touches only within its bounds');
}
animations.shift()();assert.equal(render().align,'BottomStart');
assert.deepEqual(starts,[0,-60],'entry starts outside the opposite edge');
animations.shift()();assert.equal(render().hit,'Transparent');assert.ok(children.every(p=>!p.switchingSide));
setHand(2);assert.deepEqual(render().dx,[-60,-60]);
setHand(1);animations.shift()();animations.shift()();
assert.equal(render().align,'BottomStart','reversal during exit keeps the latest side');
setHand(2);const stale=animations.shift();
surface.chatInteractive=false;render();assert.equal(unsubscriptions,1,'quick toggle defers unsubscribe');
surface.chatInteractive=true;render();stale();
assert.equal(animations.length,0);assert.deepEqual(render().dx,[0,0]);assert.equal(render().hit,'Transparent');
children[1].onContact(touch('Down',12));setHand(1);assert.equal(animations.length,0);
surface.unreadMentions.count=0;render();assert.equal(animations.length,1,'removed mention releases its hold');
animations.shift()();surface.aboutToDisappear();animations.shift()();
flushTimers(ms=>ms>=1000);
assert.equal(sensor,undefined);assert.equal(animations.length,0);
ctx.powerAnimationDuration=()=>0;
// Holding-hand preference toggle: turning OFF immediately unsubscribes motion sensor
// and snaps FAB back to bottom-right; turning ON restores active sensor & left-hand tracking.
const prevSubs = subscriptions;
const prevUnsubs = unsubscriptions;
surface.hasReturnTarget = true;
surface.unreadMentions.count = 0;
surface.chatInteractive = true;
initialHand = 1;
const togglePlacement = new ctx.Placement(() => ({ animateTo(options, change) { change(); options.onFinish?.(); } }));
surface.fab = togglePlacement;
surface.syncFab();
assert.equal(subscriptions, prevSubs + 1, 'enabled holding hand subscribes motion sensor');
assert.equal(render().align, 'BottomStart', 'left hand moves FAB to bottom-left when enabled');
ctx.setHoldingHandEnabled(false);
assert.equal(sensor, undefined, 'disabling holding hand immediately unsubscribes motion sensor');
assert.equal(unsubscriptions, prevUnsubs + 1);
assert.equal(render().align, 'BottomEnd', 'disabling holding hand resets FAB to default right side');
surface.chatInteractive = false; surface.syncFab();
surface.chatInteractive = true; surface.syncFab();
assert.equal(subscriptions, prevSubs + 1, 'disabled holding hand does not re-subscribe sensor');
ctx.setHoldingHandEnabled(true);
assert.equal(subscriptions, prevSubs + 2, 're-enabling holding hand re-subscribes active FAB');
assert.equal(render().align, 'BottomStart', 're-enabling holding hand restores left-hand side');
surface.aboutToDisappear();
flushTimers(ms => ms >= 1000);
assert.equal(sensor, undefined);
console.log('PASS: 16 arrow/mention margins at 14vp, badge alignment, handedness, holds, reversal, preference toggle and teardown.');
const date=method('FloatingDateOverlay','initialRender');
assert.doesNotMatch(date,/ifElseBranchUpdateFunction/,'date subtree is resident even before first label');
assert.match(date,/no-hide-descendants/);assert.match(date,/state\.shown/);
console.log('PASS: retained return control, mention-only/both positions, drawer/search/emoji gates; material host and accessibility/click guards including badge; resident date subtree.');

run(`class Glass {${method('NativeGlassHost','initialRender')} ${method('NativeGlassHost','materialFeedbackActive')}} globalThis.Glass=Glass;`);
for(const tapHost of [false,true]) {
 const glass=init(new ctx.Glass());
 Object.assign(glass,{epoch:{epoch:0},effectsEnabled:false,tapHost,hostWidth:46,hostHeight:46,hostRadius:23,onHostTap:()=>tapped++});
 calls.length=0;glass.initialRender();
 assert.ok(calls.some(c=>c[1]==='backgroundColor'));
 assert.ok(!calls.some(c=>['backdropBlur','backgroundEffect','shadow','attributeModifier'].includes(c[1])));
 const before=tapped;for(const c of calls.filter(c=>c[1]==='onClick'))c[2]();
 assert.equal(tapped-before,tapHost?1:0,'plain fallback preserves delegated clicks without enabling effects');
}
console.log('PASS: real disabled glass host retains fill and delegated clicks without filters or material allocation.');

run(`class SharedGlass {${['initialRender','w','h','glassOn','restoreMaterialSize'].map(n=>method('SystemGlassSurface',n)).join('\n')}} globalThis.SharedGlass=SharedGlass;`);
const plain=init(new ctx.SharedGlass());
Object.assign(plain,{showBackdrop:true,effectsEnabled:false,plainOutline:true,radius:18,fixedWidth:0,fixedHeight:0,mw:0,mh:0,fill:false,content:()=>{}});
calls.length=0;glassHosts.length=0;plain.initialRender();
assert.equal(glassHosts.length,0,'plain surface must not create a second material/measurement subtree');
assert.ok(calls.some(c=>c[1]==='border'&&c[2].width===0.5));
const area=calls.find(c=>c[1]==='onAreaChange')[2];
for(let i=0;i<1000;i++)area({}, {width:300+i,height:48});
assert.equal(plain.mw,0);assert.equal(plain.mh,0,'disabled material geometry never publishes local size');
assert.ok(calls.some(c=>c[1]==='backgroundColor'&&c[2]?.type===10001));
// The same area need not be reported again when enabling glass. Restore from
// non-reactive measurements; switching off again never publishes size changes.
plain.effectsEnabled=true;plain.restoreMaterialSize();
assert.equal(plain.mw,1299);assert.equal(plain.mh,48);
plain.effectsEnabled=false;area({}, {width:320,height:64});
assert.equal(plain.mw,1299);assert.equal(plain.mh,48);
plain.effectsEnabled=true;plain.restoreMaterialSize();
assert.equal(plain.mw,320);assert.equal(plain.mh,64);
console.log('PASS: plain shared surface has no material child or size-state writes; on/off/on restores latest geometry without a new layout event.');

Object.assign(plain,{showBackdrop:false,effectsEnabled:true,fixedWidth:360,fixedHeight:60});
calls.length=0;glassHosts.length=0;plain.initialRender();
assert.equal(glassHosts.length,0,'turning off top blur removes the full-width title backdrop');
assert.ok(calls.some(c=>c[1]==='backgroundColor'&&c[2]===ctx.Color.Transparent));
assert.ok(calls.some(c=>c[1]==='border'&&c[2].width===0));

// Hidden pinned banner used to produce height -2 and leave a full-parent
// translucent surface alive. Replay real bindings, not just the height helper.
run(fs.readFileSync('entry/src/main/ets/util/chatChromeGeometry.ets','utf8').replace(/\bexport /g,''));
run(`class Banners {${['initialRender','hasContent','liveShowing','containerHeight','cardTransition'].map(n=>method('TopBanners',n)).join('\n')}} globalThis.Banners=Banners;`);
const surfaces=[];
ctx.SystemGlassSurface=class{constructor(_owner,params){surfaces.push(params);}};
const effect={combine(){return this;},animation(){return this;}};
ctx.TransitionEffect={OPACITY:effect,translate:()=>effect,scale:()=>effect,asymmetric:()=>effect};
const banners=init(new ctx.Banners());
let pinned=false,music=false;
Object.assign(banners,{appDark:false,actionBarKind:'',topicBarVisible:false,grabSlot:-1,grabDX:0,grabDY:0,cardWidth:366,
 topCard:{pinnedCount:1,pinnedVisible:()=>pinned,musicVisible:()=>music,liveGroupCallId:0,liveCallIsActive:false}});
for(let cycle=0;cycle<3;cycle++)for(let mask=0;mask<=15;mask++){
 pinned=!!(mask&1);music=!!(mask&2);const live=!!(mask&4),action=!!(mask&8);
 banners.topCard.liveGroupCallId=live?1:0;banners.topCard.liveCallIsActive=live;banners.actionBarKind=action?'join':'';
 surfaces.length=0;calls.length=0;banners.initialRender();
 const rows=Number(pinned||music)+Number(live)+Number(action);
 const height=rows?rows*54+(rows-1)*.5:0;
 assert.equal(banners.containerHeight(),height,'hidden banner height must be zero, never negative');
 assert.equal(surfaces.length,rows?1:0,'no material/background subtree when all rows collapse');
 const stackHeights=calls.filter(c=>c[0]==='Stack'&&c[1]==='height').map(c=>c[2]);
 assert.equal(stackHeights[0],height);
 assert.equal(calls.find(c=>c[0]==='Stack'&&c[1]==='margin')[2].bottom,rows?2:0);
 const stackClips=calls.filter(c=>c[0]==='Stack'&&c[1]==='clip').map(c=>c[2]);
 assert.equal(stackClips[0],false,'outer wrapper stays unclipped so the bubble can shrink into the header chevron');
 if(rows>0){assert.equal(stackClips[1],true,'active bubble keeps rounded clip during shrink transition');}
}
console.log('PASS: pinned/music/live/action combinations and repeated collapse remove background, clamp empty height/gap to zero and preserve active rows.');
