import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import {ctx,load,compiled,ui,data,style,group,layoutCounters} from './test-drawn-text-row.mjs';
const ts=(await import(process.env.TYPESCRIPT_MODULE||'typescript')).default;
const g=group('🙂');Object.assign(g.head,{contentType:'sticker',rowId:71,photoWidth:512,photoHeight:256,photoFileId:22,stickerFileId:23,photoProgress:0,stickerProgress:0,stickerFormat:'tgs',stickerPath:'',photoPath:''});
const engine=new ctx.DrawnTextLayouts(),plan=engine.prepare(ui,g,data,style),slot=plan.caption.widgets[0],counts=layoutCounters();
assert.equal(slot.widget.kind,'message-sticker');assert.equal(slot.width,160);assert.equal(slot.height,80);assert.equal(plan.caption.source.blocks.length,1,'emoji alternative is not duplicated as caption');
for(let i=0;i<1000;i++)assert.equal(engine.prepare(ui,{...g,head:{...g.head,stickerPath:i%2?'/anim':'',photoPath:i%2?'/poster':'',stickerProgress:i%100}},data,style),plan);
assert.deepEqual(layoutCounters(),counts);
const narrow=engine.prepare(ui,g,{...data,contentWidth:130},style).caption.widgets[0];assert.ok(narrow.width<160);assert.equal(narrow.width/narrow.height,2);
// The footer follows the actual sticker, even when a name, quote or reactions
// widen the row. Both send directions retain their complete status bounds.
for (const [w,h] of [[512,512],[512,256],[256,512]]) {
  for (const outgoing of [false,true]) for (const withChrome of [false,true]) {
    const fixture=group('🙂');Object.assign(fixture.head,g.head,{photoWidth:w,photoHeight:h,isOutgoing:outgoing,
      senderName:withChrome?'A very long sender name':'',replyToMessageId:withChrome?30:0,
      replySenderName:'quoted sender',replyText:'a long quoted message that widens the row',
      reactions:withChrome?[{emoji:'👍',customEmojiId:'',count:123,chosen:false}]:[]});
    const p=new ctx.DrawnTextLayouts().prepare(ui,fixture,{...data,isGroup:withChrome},style);
    const tile=p.caption.widgets[0],r=p.footerBackdrop.rect,d=p.density;
    const bounds={left:(p.captionX+tile.x)*d,top:(p.captionY+tile.y)*d,
      right:(p.captionX+tile.x+tile.width)*d,bottom:(p.captionY+tile.y+tile.height)*d};
    assert.equal(p.onMedia,true);assert.ok(r.left>=bounds.left && r.top>=bounds.top);
    assert.ok(r.right<=bounds.right && r.bottom<=bounds.bottom,'time pill stays inside actual sticker');
    assert.ok(Math.abs(r.right-(bounds.right-4*d))<.01);
    assert.ok(Math.abs(r.bottom-(bounds.bottom-2*d))<.01);
    if(outgoing)assert.ok((p.statusX+p.statusSize*4/3)*d<=r.right);
    if(withChrome)assert.ok(p.chrome.reactionsY*d>=bounds.bottom+8*d,'reactions do not move time off the sticker');
  }
}
for(const [w,h] of [[16,512],[512,16]]) {
  const tiny=group('🙂');Object.assign(tiny.head,g.head,{photoWidth:w,photoHeight:h});
  const p=new ctx.DrawnTextLayouts().prepare(ui,tiny,data,style),tile=p.caption.widgets[0];
  assert.ok(p.footerY>=p.captionY+tile.y+tile.height,'extreme aspect ratios keep a readable footer');
  assert.ok(p.footerX+p.footerWidth<=p.width);
}
// Replay the actual compiled host: one native sticker BEFORE the time layer,
// and retained child bindings get the new message/geometry after row reuse.
const paintOrder=[],observers=[],updates=[];let child;
ctx.StickerMessageBubble=class {constructor(_parent,params){this.params=params;child=this;}};
ctx.ViewV2.create=()=>paintOrder.push('sticker');
ctx.__Common__=new Proxy({}, {get:()=>()=>{}});
ctx.Row=new Proxy({}, {get:(_t,key)=>(...args)=>{if(key==='drawModifier')paintOrder.push('foreground');}});
const host=Object.create(ctx.DrawnMessageRow.prototype);
for(const [key,value] of Object.entries({plan,rowGroup:g,rowData:data,kind:'text',sendState:'sent',views:'',env:{},
  actions:{},a11y:{active:false},interaction:{},jumpFocus:0,claimed:false,deleteCaptureSupported:false,footerPaintKey:'',
  canvasAttributes:{bind:()=>({})},painter:{bind:()=>({})},foreground:{bind:()=>({})},
  menuFx:{preview:()=>({}),menu:()=>({})},menu:()=>{},canDragMessage:()=>false,
  observeComponentCreation2:fn=>{observers.push(fn);fn(observers.length,true);},
  forEachUpdateFunction:(_id,items,fn)=>items.forEach(fn),
  ifElseBranchUpdateFunction:(_id,fn)=>fn(),updateStateVarsOfChildByElmtId:(_id,params)=>updates.push(params),
  presentationReady:()=>true}))Object.defineProperty(host,key,{value,writable:true,configurable:true});
host.canvasContent();assert.deepEqual(paintOrder,['sticker','foreground']);
assert.equal(child.params.contentOnly,true);assert.equal(child.params.onClaim(),true);assert.equal(host.claimed,true);
const replacement=group('🙂');Object.assign(replacement.head,g.head,{id:21,rowId:72,photoWidth:256,photoHeight:512});
host.rowGroup=replacement;host.plan=new ctx.DrawnTextLayouts().prepare(ui,replacement,data,style);
for(const observer of observers.slice())observer(1,false);
assert.ok(updates.some(params=>params.msg===replacement.head),'retained sticker child receives replacement identity');
console.log('PASS: sticker time overlays native content once; clicks claimed; retained native sticker updates after reuse.');

ctx.MessageBubbleContext=class{};ctx.chatEnv={powerSaving:false,reduceAnim:false,stickers:true,stickerAutoplay:true,animatedEmoji:true,emojiChat:true};
ctx.progressForOr=(_id,fallback)=>fallback;const callbacks=new Map();ctx.subscribeProgress=(id,fn)=>{callbacks.set(id,fn);return()=>{};};
const thumbPaths=new Map(),thumbCallbacks=new Map();
ctx.thumbPathFor=id=>thumbPaths.get(id)||'';
ctx.subscribeThumbPath=(id,fn)=>{thumbCallbacks.set(id,fn);return()=>{if(thumbCallbacks.get(id)===fn)thumbCallbacks.delete(id);};};
ctx.stickerFramesCached=()=>false;
load(compiled+'pages/chat/StickerMessageBubble.ts',['StickerMessageBubble']);
const local=Object.assign(Object.create(ctx.StickerMessageBubble.prototype),{
  msg:g.head,channelGeneration:0,attachedRowId:0,attachedPhotoFileId:0,attachedStickerFileId:0,
  livePhotoPath:'',liveStickerPath:'',livePhotoProgress:0,liveStickerProgress:0,
  unsubPhotoProgress:null,unsubPhotoPath:null,unsubStickerProgress:null,unsubStickerPath:null,
  contentRowId:0,contentType:'',contentFileId:0,contentFormat:'',contentPath:'',
  stickerPlaybackFailed:false,context:{gestureClaimed:false},contentOnly:true,onClaim:()=>true,
  env:ctx.chatEnv,getUIContext:()=>({vp2px:v=>v*3})
});
local.attachMessageChannels(g.head);const oldProgress=callbacks.get(23),oldPhotoPathCb=thumbCallbacks.get(22),oldStickerPathCb=thumbCallbacks.get(23),oldFailure=local.playbackFailure();oldProgress(40);assert.equal(local.liveStickerProgress,40);
// Live static/thumb path arriving via mediaThumbChannel updates immediately without msg rebuild.
oldPhotoPathCb('/live/thumb.webp');assert.equal(local.resolvedPhotoPath(),'/live/thumb.webp');
oldStickerPathCb('/live/anim.tgs');assert.equal(local.resolvedStickerPath(),'/live/anim.tgs');assert.equal(local.needsStickerSourceBadge(),false);
// Reusing to a new static WebP sticker clears stale paths and ignores old callbacks.
local.msg={...g.head,rowId:72,photoFileId:25,photoPath:'',stickerFormat:'webp',stickerFileId:0,stickerPath:'',stickerProgress:7};local.attachMessageChannels(local.msg);oldProgress(99);oldPhotoPathCb('/stale.webp');oldFailure();
assert.equal(local.liveStickerProgress,7);assert.equal(local.stickerPlaybackFailed,false);assert.equal(local.resolvedPhotoPath(),'');
thumbCallbacks.get(25)('/live/static.webp');assert.equal(local.resolvedPhotoPath(),'/live/static.webp');
// WebM sticker playing from disk frame cache must not stay stuck showing a loading spinner badge.
ctx.stickerFramesCached=()=>true;
local.msg={...g.head,rowId:73,photoFileId:26,photoPath:'',stickerFormat:'webm',stickerFileId:27,stickerPath:'',stickerUniqueId:'u_webm'};
local.attachMessageChannels(local.msg);assert.equal(local.stickerSourceReady(),true);assert.equal(local.needsStickerSourceBadge(),false);
ctx.stickerFramesCached=()=>false;
assert.equal(local.needsStickerSourceBadge(),true);
// Suspended animation with thumbnail already ready does not show animated source spinner.
thumbCallbacks.get(26)('/live/webm_thumb.webp');ctx.chatEnv.powerSaving=true;assert.equal(local.needsStickerSourceBadge(),false);ctx.chatEnv.powerSaving=false;
local.msg={...g.head,rowId:74,stickerFileId:24,stickerPath:'/new',stickerProgress:7};local.attachMessageChannels(local.msg);
local.playbackFailure()();assert.equal(local.stickerPlaybackFailed,true);local.stickerPlaybackFailed=false;const detached=local.playbackFailure();local.aboutToRecycle();detached();assert.equal(local.stickerPlaybackFailed,false);
local.onClaim=()=>false;assert.equal(local.claimContent(),false);

// Verify MessageStore re-applies cached resolved standalone custom emoji to subsequent arrivals.
const msSrc=fs.readFileSync(compiled+'store/MessageStore.ts','utf8');
const msAst=ts.createSourceFile('MessageStore.ts',msSrc,ts.ScriptTarget.Latest,true);
const msCls=msAst.statements.find(n=>ts.isClassDeclaration(n)&&n.name?.text==='MessageStore');
const msMethods=['applyResolvedCustomEmoji','resolveCustomEmojiId','completedPathOf'].map(name=>msCls.members.find(m=>m.name?.getText(msAst)===name).getText(msAst)).join('\n');
const msCtx=vm.createContext({
  customEmojiNeedsRepainting:()=>false,stickerSetIdOf:()=>'set_1',isVideoPath:p=>p.endsWith('.webm'),
  publishThumbPath:()=>{},cloneMessage:m=>({...m}),logI:()=>{},logE:()=>{}
});
vm.runInContext(ts.transpileModule(`class Store { ${msMethods} } globalThis.Store=Store;`,{compilerOptions:{target:ts.ScriptTarget.ES2020}}).outputText,msCtx);
let tdCalls=0,photoKicks=0,notifies=0;
const store=Object.assign(new msCtx.Store(),{
  closed:false,customEmojiRequested:new Set(),customEmojiFailed:new Set(),resolvedCustomEmojiStickers:new Map(),
  inlineCustomEmojiRepaintIds:new Set(),inlineCustomEmojiFileToId:new Map(),inlineCustomEmojiPathById:new Map(),
  completedFilePaths:new Map(),
  messages:[{id:1,rowId:1,contentType:'customEmoji',customEmojiId:'ce_9',photoFileId:0,photoPath:'',stickerFileId:0,stickerPath:''}],
  client:{send:req=>{tdCalls++;if(req['@type']==='getCustomEmojiStickers'){return Promise.resolve({stickers:[{format:{'@type':'stickerFormatWebp'},sticker:{id:501,remote:{unique_id:'u9'},local:{is_downloading_completed:true,path:'/ce9.webp'}}}]});}return Promise.resolve({});}},
  scheduleCustomEmojiHydrate:()=>{},applyInlineCustomEmojiPath:()=>{},markCustomEmojiResolveFailed:()=>{},
  requestPhotos:()=>{photoKicks++;},notifySoon:()=>{notifies++;}
});
store.resolveCustomEmojiId('ce_9',1);
await Promise.resolve();await Promise.resolve();
assert.equal(tdCalls,1);assert.equal(store.messages[0].contentType,'sticker');assert.equal(store.messages[0].photoPath,'/ce9.webp');
// Second arrival of the same standalone custom emoji in the same session must convert immediately without getting stuck.
store.messages.push({id:2,rowId:2,contentType:'customEmoji',customEmojiId:'ce_9',photoFileId:0,photoPath:'',stickerFileId:0,stickerPath:''});
store.resolveCustomEmojiId('ce_9',2);
assert.equal(tdCalls,1,'reuses cached resolution without extra TDLib round-trip');
assert.equal(store.messages[1].contentType,'sticker');assert.equal(store.messages[1].photoFileId,501);assert.equal(store.messages[1].photoPath,'/ce9.webp');
assert.ok(photoKicks>=2 && notifies>=2);
console.log('PASS: sticker source/ratio/narrow geometry, live thumb/tgs channels, webm cache badge, repeated customEmoji resolution, and recycle/selection guards.');
