import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';
const ts=(await import(process.env.TYPESCRIPT_MODULE||'typescript')).default;
const compiled='entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/pages/chat/';
function ast(file){return ts.createSourceFile(file,fs.readFileSync(compiled+file,'utf8'),ts.ScriptTarget.Latest,true);}
function methods(file,name,names){const a=ast(file),c=a.statements.find(n=>ts.isClassDeclaration(n)&&n.name.text===name);
 return names.map(k=>c.members.find(n=>ts.isMethodDeclaration(n)&&n.name.getText(a)===k).getText(a)).join('\n');}
const paint=[],glass=[],clicks=[];
const transition={combine(){return this;},animation(){return this;}};
const ctx=vm.createContext({chatPlainFill:()=>({type:10001}),systemMaterialState:{chatEnabled:false},immersiveMaterialAvailable:()=>true,
 Color:{Transparent:'transparent'},Alignment:{TopStart:0},HitTestMode:{Default:0,Block:1},Curve:{EaseOut:0},
 TransitionEffect:{OPACITY:transition,translate:()=>transition},KEY_POWER_SMOOTH_TRANSITIONS:'smooth',
 powerAnimationDuration:(_k,n)=>n,hdsVisualEffect:()=>undefined,chromeOutline:()=>({width:1}),
 NativeGlassHost:class{constructor(_parent,p){glass.push(p);}},ViewV2:{create(){}},
 SLOT_COMMANDS:'commands',SLOT_EMOJI:'emoji',SLOT_ATTACH:'attach',dismissTopSheet:()=>false,slotIsDrawer:()=>false});
for(const name of ['Stack','Column','If','__Common__','Row'])ctx[name]=new Proxy({}, {get:(_t,k)=>(...args)=>{
 if(k==='backgroundColor'||k==='hitTestBehavior')paint.push([name,k,args[0]]);
 if(k==='onClick')clicks.push(args[0]);
}});
const run=code=>vm.runInContext(ts.transpileModule(code,{compilerOptions:{target:ts.ScriptTarget.ES2020}}).outputText,ctx);
run(`class Panel {${methods('SuggestionPanel.ts','SuggestionPanel',['glassHostOn','initialRender'])}} globalThis.Panel=Panel;`);
const ui={observeComponentCreation2:fn=>fn(1,true),ifElseBranchUpdateFunction:(_id,fn)=>fn(),
 commandHeader(){},commandList(){},mentionList(){}};
for(const enabled of [false,true])for(const supported of [false,true])for(const dark of [false,true]){
 ctx.systemMaterialState.chatEnabled=enabled;ctx.immersiveMaterialAvailable=()=>supported;
 const p=new ctx.Panel();Object.assign(p,ui,{surfaceWidth:300,surfaceHeight:180,appDark:dark,commandMode:true});
 paint.length=glass.length=clicks.length=0;p.initialRender();
 assert.equal(glass.length,enabled&&supported?1:0);
 if(glass.length){assert.equal(glass[0].surface,'control');assert.equal(glass[0].dark,dark);}
 assert.equal(paint.find(x=>x[1]==='hitTestBehavior')[2],0,'panel must not block command children');
 if(!glass.length)assert.notEqual(paint.find(x=>x[1]==='backgroundColor')[2],'transparent');
}
const p=new ctx.Panel();Object.assign(p,ui,{surfaceWidth:0,surfaceHeight:0});assert.equal(p.glassHostOn(),false);
const candidates=[];
const surfaceAst=ast('ChatPageSurface.ts');
function find(n){if(ts.isCallExpression(n)&&n.expression.getText(surfaceAst)==='this.observeComponentCreation2'){
 const text=n.getText(surfaceAst);if(text.includes('if (this.composerPopupVisible())')&&text.includes('Row.onClick'))candidates.push(text);
 }ts.forEachChild(n,find);}
find(surfaceAst);assert.equal(candidates.length,0,'ChatPageSurface must not render a blocking Row overlay over messages');
run(fs.readFileSync('entry/src/main/ets/util/chatBottomDismiss.ets','utf8').replace(/^import[^\n]*\n/gm,'').replace(/\bexport /g,''));
run(`class Surface {${methods('ChatPageSurface.ts','ChatPageSurface',['commandSuggestionsVisible','composerPopupVisible','floatingActionsAllowed'])}} globalThis.Surface=Surface;`);
run(`class Session {${methods('ChatTimelineSession.ts','ChatTimelineSession',['interceptTimelineTouch'])}} globalThis.Session=Session;`);
run(`class DismissPage {${methods('ChatPage.ts','ChatPage',['bottomPanelOpen','closeBottomPanels'])}} globalThis.DismissPage=DismissPage;`);
let dismissed=0,active=true,replyDismissed=0;
const surface=new ctx.Surface();Object.assign(surface,ui,{timeline:{initialMessageTransitionSettled:true},membershipState:'writable',
 showEmojiPanel:false,replyKeyboardVisible:false,command:{commandPanelActive:()=>active,dismissPanel:()=>{dismissed++;active=false;}},
 mention:{mentionItems:[]},inline:{inlineResults:[]},sticker:{stickerSuggestions:[]},
 search:{mode:false,senders:{open:false}},emojiDrawer:{shellHeight:0}});
assert.equal(surface.composerPopupVisible(),true);assert.equal(surface.floatingActionsAllowed(),false);
active=false;assert.equal(surface.composerPopupVisible(),false);assert.equal(surface.floatingActionsAllowed(),true);
surface.replyKeyboardVisible=true;assert.equal(surface.composerPopupVisible(),true);assert.equal(surface.floatingActionsAllowed(),false);
surface.replyKeyboardVisible=false;
surface.mention.mentionItems=[{userId:1}];assert.equal(surface.composerPopupVisible(),true);assert.equal(surface.floatingActionsAllowed(),false);
surface.mention.mentionItems=[];
surface.inline.inlineResults=[{resultId:'1'}];assert.equal(surface.composerPopupVisible(),true);assert.equal(surface.floatingActionsAllowed(),false);
surface.inline.inlineResults=[];
surface.sticker.stickerSuggestions=[{fileId:1}];assert.equal(surface.composerPopupVisible(),true);assert.equal(surface.floatingActionsAllowed(),false);
surface.sticker.stickerSuggestions=[];
surface.search={mode:true,senders:{open:true}};assert.equal(surface.composerPopupVisible(),true);assert.equal(surface.floatingActionsAllowed(),false);
surface.search={mode:false,senders:{open:false}};
// Unified timeline interception replaces the blocking Row overlay for commands and reply keyboards.
ctx.TouchType={Down:0,Up:1,Move:2,Cancel:3};
const dismissPage=new ctx.DismissPage();
Object.assign(dismissPage,{keyboardH:0,bottomSlot:'none',attachPanelOpen:false,showEmojiPanel:false,emojiPanelClosing:false,
 emojiDrawer:{shellHeight:0,activeSlot:''},membershipState:'writable',
 command:surface.command,mention:{mentionItems:[],dismiss(){this.mentionItems=[];}},
 inline:{inlineResults:[],dismiss(){this.inlineResults=[];}},sticker:{stickerSuggestions:[],dismiss(){this.stickerSuggestions=[];}},
 search:{mode:false,senders:{open:false,clear(){this.open=false;}}},
 replyKbVisible:()=>surface.replyKeyboardVisible,
 dismissReplyKeyboard:()=>{replyDismissed++;surface.replyKeyboardVisible=false;},
 closeCommandDrawer(){this.bottomSlot='none';this.command.dismissPanel();},
 closeAttachPanel(){},setEmojiPanel(){},clearImeBridge(){},composerController:{stopEditing(){}},
 getUIContext:()=>({getFocusController:()=>({clearFocus(){}})})});
const timelineSession=new ctx.Session();
timelineSession.bindings={bottomPanelOpen:()=>dismissPage.bottomPanelOpen()};
active=true;
assert.equal(timelineSession.interceptTimelineTouch({type:ctx.TouchType.Down}),ctx.HitTestMode.Block);
dismissPage.closeBottomPanels();
assert.equal(dismissed,1);assert.equal(active,false);
assert.equal(timelineSession.interceptTimelineTouch({type:ctx.TouchType.Down}),ctx.HitTestMode.Default);
surface.replyKeyboardVisible=true;
assert.equal(timelineSession.interceptTimelineTouch({type:ctx.TouchType.Down}),ctx.HitTestMode.Block);
dismissPage.closeBottomPanels();
assert.equal(replyDismissed,1);assert.equal(dismissed,1,'reply close must not dispatch a command action');
assert.equal(timelineSession.interceptTimelineTouch({type:ctx.TouchType.Down}),ctx.HitTestMode.Default);
// Real system-back dispatcher closes commands before navigation/search/selection.
run(`class Page {${methods('ChatPage.ts','ChatPage',['handleBackPressed'])}} globalThis.Page=Page;`);
let captures=0;
const page=new ctx.Page();Object.assign(page,{beginComposerResizeIntent(){captures++;},bottomSlot:'commands',overlayState:{},viewer:{},viewerOpen:()=>false,
 command:surface.command,membershipState:'writable',showEmojiPanel:false,replyKbVisible:()=>false,
 selection:{active:false},search:{mode:false}});
active=true;assert.equal(page.handleBackPressed(),true);assert.equal(dismissed,2);assert.equal(captures,1);
assert.equal(page.handleBackPressed(),false);
// A higher sheet must retain priority over the command popup.
active=true;ctx.dismissTopSheet=()=>true;assert.equal(page.handleBackPressed(),true);assert.equal(active,true);
console.log('command panel: PASS (compiled material/capability/theme matrix, outside tap interception, child hit testing, return-button visibility and real back priority)');

ctx.dismissTopSheet=()=>false;
page.replyKbVisible=()=>true;page.dismissReplyKeyboard=()=>{replyDismissed++;};
assert.equal(page.handleBackPressed(),true);assert.equal(replyDismissed,2);
run(`class ReplyClose {${methods('ChatPage.ts','ChatPage',['dismissReplyKeyboard'])}} globalThis.ReplyClose=ReplyClose;`);
ctx.closeSlot=(current,target)=>current===target?'none':current;ctx.SLOT_REPLY_KB='replyKeyboard';
let stops=0,focusClears=0,commandCloses=0;
const close=new ctx.ReplyClose();Object.assign(close,{bottomSlot:'replyKeyboard',composerFocused:true,beginComposerResizeIntent(){captures++;},
 replyKeyboardSendingKey:'pending',replyKbVisible:()=>close.bottomSlot==='replyKeyboard',
 command:{dismissPanel:()=>commandCloses++},applyBottomSlot:next=>{close.bottomSlot=next;},
 composerController:{stopEditing:()=>stops++},getUIContext:()=>({getFocusController:()=>({clearFocus:()=>focusClears++})})});
close.dismissReplyKeyboard();close.dismissReplyKeyboard();
assert.equal(close.bottomSlot,'none');assert.equal(close.composerFocused,false);
assert.equal(close.replyKeyboardSendingKey,'pending','dismiss must preserve in-flight sending state');
assert.equal(stops,1);assert.equal(focusClears,1);assert.equal(commandCloses,1);assert.equal(captures,2);
// Actual compiled reply-panel material props and child hit testing.
const replyProps=[];ctx.SystemGlassSurface=class{constructor(_parent,p){replyProps.push(p);}};
ctx.PUV2ViewBase={contextStack:[]};ctx.Scroll=ctx.Column;ctx.BarState={Auto:0};
run(`class ReplyPanel {${methods('ReplyKeyboardPanel.ts','ReplyKeyboardPanel',['initialRender'])}} globalThis.ReplyPanel=ReplyPanel;`);
for(const enabled of [false,true])for(const supported of [false,true])for(const dark of [false,true]){
 ctx.systemMaterialState.chatEnabled=enabled;ctx.immersiveMaterialAvailable=()=>supported;
 const r=new ctx.ReplyPanel();Object.assign(r,ui,{rows:[],appDark:dark});paint.length=replyProps.length=0;
 r.initialRender();assert.equal(replyProps.length,1);assert.equal(replyProps[0].surface,'control');
 assert.equal(replyProps[0].dark,dark);assert.equal(replyProps[0].effectsEnabled,enabled&&supported);
 assert.equal(paint.find(x=>x[1]==='hitTestBehavior')[2],0);
}
console.log('reply panel: PASS (compiled material matrix, outside/back dismissal, idempotence, no cancellation of pending action or command reopening)');
