import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const imported=await import(process.env.TYPESCRIPT_MODULE||'typescript'),ts=imported.default||imported;
const root='entry/src/main/ets/';
const compiled='entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/'+root;
const file=(id,path='')=>({id,size:100,local:{path,is_downloading_completed:path!==''}});
const requests=[], updates=new WeakMap(), notices=[];
let foreground=true;
let client={onUpdate(type,callback){
 if(!updates.has(this))updates.set(this,new Map());
 const events=updates.get(this);
 if(!events.has(type))events.set(type,new Set());
 events.get(type).add(callback);
 return ()=>events.get(type).delete(callback);
},send(request){return new Promise((resolve,reject)=>requests.push({request,resolve,reject}));}};
const update=event=>updates.get(client)?.get(event['@type']??'updateFile')?.forEach(callback=>callback(event));
const flush=()=>new Promise(resolve=>setImmediate(resolve));
const ctx=vm.createContext({getTdClient:()=>client,publishProgress(){},ViewV2:class{},ViewPU:class{},MEDIA_USER_PRIORITY:24,THUMBNAIL_PRIORITY:16,CHAT_AVATAR_PRIORITY:10,
 AppStorage:{get:()=>foreground},formatPreview:()=>'',util:{generateRandomUUID:()=>crypto.randomUUID()},displayFileName:name=>name,
 manualDownloadProgressText:(downloaded,total,completed)=>`${downloaded}/${total}/${completed}`,
 manualDownloadNotifier:{async show(notice){notices.push(notice);},async remove(){}},acquireTransferKeepAlive:()=>1,releaseTransferKeepAlive(){},
 setTimeout:()=>1,clearTimeout(){},logW(){}});
function load(path,names=[]){const source=fs.readFileSync(path,'utf8').replace(/^import\s[\s\S]*?;\r?\n/gm,'').replace(/\bexport /g,'')
 .replace(/@(?:Require|Param|Local|Computed|Event)\s*/g,'').replace(/@Monitor\([^)]*\)\s*/g,'');
 vm.runInContext(ts.transpileModule(source+names.map(n=>`\nglobalThis.${n}=${n};`).join(''),{compilerOptions:{target:ts.ScriptTarget.ES2020}}).outputText,ctx);}
load(root+'util/documentEmbedNavigation.ets');load(root+'util/drawnDocumentMedia.ets');load(root+'util/drawnDocumentWidget.ets',['drawnDocumentWidget']);
load(root+'store/DownloadApi.ets',['parseDownloadEntry']);
load(root+'util/downloadNotify.ets');load(root+'util/downloadCenterModel.ets');
load(root+'services/ManualDownloadNotifications.ets',['manualDownloadNotifications']);
load(root+'util/documentFileChannel.ets',['watchDocumentFile','documentFileState','requestDocumentFile','cancelDocumentFile']);
load(root+'util/documentMapCache.ets',['documentMapFile']);
const widget=ctx.drawnDocumentWidget({'@type':'pageBlockMap',location:{latitude:0,longitude:0},zoom:99,width:320,height:180},'map');
assert.ok(widget);assert.equal(widget.zoom,20);assert.equal(ctx.drawnDocumentWidget({'@type':'pageBlockMap',location:{latitude:91,longitude:0}},'bad'),null);
const one=ctx.documentMapFile(widget,9,300,180),two=ctx.documentMapFile(widget,9,300,180);
assert.equal(one,two);assert.equal(requests.length,1);requests[0].resolve(file(7));await one;
assert.equal((await ctx.documentMapFile(widget,9,300,180)).id,7);assert.equal(requests.length,1);
// Never let the previous account's metadata populate the new account's cache.
const old=ctx.documentMapFile(widget,9,400,180);
client={...client};const fresh=ctx.documentMapFile(widget,9,400,180);
requests[1].resolve(file(8));requests[2].resolve(file(9));await Promise.all([old,fresh]);
assert.equal((await ctx.documentMapFile(widget,9,400,180)).id,9);
// A -> B -> A may reuse the same client object; an epoch, not identity alone,
// must guard old pending map results and receiver unsubscriptions.
const accountA=client;
const lateA=ctx.documentMapFile(widget,9,500,180),lateJob=requests.at(-1);
client={...client};const middle=ctx.documentMapFile(widget,9,500,180),middleJob=requests.at(-1);
client=accountA;const newA=ctx.documentMapFile(widget,9,500,180),newJob=requests.at(-1);
newJob.resolve(file(12));await newA;lateJob.resolve(file(11));middleJob.resolve(file(13));await Promise.all([lateA,middle]);
assert.equal((await ctx.documentMapFile(widget,9,500,180)).id,12);
let currentEvents=0;const oldOff=ctx.watchDocumentFile(file(99),()=>{});
client={...client};ctx.documentFileState(file(99));client=accountA;
const currentOff=ctx.watchDocumentFile(file(99),()=>currentEvents++);oldOff();
update({file:file(99,'/current-account')});assert.equal(currentEvents,1);currentOff();
let activity=0,pixels=0;
const off=ctx.watchDocumentFile(file(10),()=>activity++,true),offPixels=ctx.watchDocumentFile(file(10),()=>pixels++);
ctx.requestDocumentFile(file(10),24,true);const oldRequest=requests.at(-1);
assert.equal(activity,1);assert.equal(pixels,0);
ctx.cancelDocumentFile(file(10));const cancel=requests.at(-1);cancel.resolve({});await flush();
assert.equal(activity,2);assert.equal(pixels,0);oldRequest.resolve(file(10,'/too-late'));await Promise.resolve();assert.equal(ctx.documentFileState(file(10)).path,'');
off();offPixels();
let opened=[],saved=[];
ctx.progressForOr=(_id,value)=>value;ctx.subscribeProgress=()=>()=>{};
Object.assign(ctx,{fileOpenMimeType:(_name,mime)=>mime,openLocalFile:async(_context,path)=>{opened.push(path);return true;},
 downloadSaveService:{saveDownloadedFile:(_context,path)=>saved.push(path),saveRemoteFile:(_context,id,chat,message)=>saved.push([id,chat,message])},showToast(){},$r:x=>x});
load(compiled+'pages/chat/DrawnDocumentFile.ts',['DrawnDocumentFile']);
const card=Object.create(ctx.DrawnDocumentFile.prototype),attachment=id=>({key:'f',kind:'file',file:file(id),name:'a.pdf',mimeType:'application/pdf',size:100});
Object.assign(card,{widget:attachment(20),chatId:-1003,messageId:45,visible:true,generation:0,off:null,path:'',failed:false,downloading:false,pending:'',opening:false,
 onClaim:()=>true,getUIContext:()=>({getHostContext:()=>({})})});
card.bind();card.tap(false);assert.equal(card.pending,'open');
const admit20=requests.at(-1);
assert.deepEqual({...admit20.request},{'@type':'addFileToDownloads',file_id:20,chat_id:-1003,message_id:45,priority:24});
assert.deepEqual([notices.at(-1).fileName,notices.at(-1).total],['a.pdf',100]);
card.widget=attachment(21);card.onSourceChanged();update({file:file(20,'/wrong')});assert.equal(opened.length,0);
admit20.resolve(file(20,'/wrong'));await flush();
assert.equal(notices.findLast(n=>n.fileId===20).completed,true);
card.tap(false);update({file:file(21,'/right')});await Promise.resolve();assert.deepEqual(opened,['/right']);
card.widget=attachment(22);card.onSourceChanged();card.tap(true);assert.deepEqual(saved,[[22,-1003,45]]);
card.downloading = true;
card.tap(false);
assert.equal(requests.at(-1).request['@type'], 'addFileToDownloads', 'idle file with a stale active indicator');
requests.at(-1).resolve(file(22));await flush();
card.downloading = false;
card.tap(false);
const pause22=requests.findLast(r=>r.request['@type']==='toggleDownloadIsPaused');
assert.deepEqual({...pause22.request},{'@type':'toggleDownloadIsPaused',file_id:22,is_paused:true});
pause22.resolve({});await flush();assert.equal(card.downloading,false);
update({file:{...file(22),local:{is_downloading_active:true}}});
assert.equal(card.downloading,false,'late raw transfer update cannot undo a manager pause');
card.tap(false);assert.equal(requests.at(-1).request.is_paused,false);requests.at(-1).resolve({});await flush();
assert.equal(card.downloading,true);
update({'@type':'updateFileDownload',file_id:22,is_paused:true,complete_date:0});
assert.equal(card.downloading,false);assert.equal(card.pending,'','external pause clears deferred open');
card.tap(false);requests.at(-1).resolve({});await flush();
foreground=false;update({file:file(22,'/finished-in-background')});foreground=true;
assert.deepEqual(opened,['/right']);assert.equal(card.pending,'');
card.widget=attachment(23);card.onSourceChanged();card.tap(false);
const denied=requests.at(-1);card.aboutToDisappear();denied.reject(new Error('rejected'));await flush();
assert.equal(ctx.manualDownloadNotifications.paused(client,23),undefined,'detached failure releases enrollment');
card.visible=true;card.widget=attachment(24);card.bind();card.tap(false);
requests.at(-1).resolve(file(24));await flush();card.aboutToDisappear();
update({file:file(24,'/finished-offscreen')});card.visible=true;card.bind();
assert.equal(requests.at(-1).request['@type'],'getFile');requests.at(-1).resolve(file(24,'/finished-offscreen'));await flush();
assert.equal(card.path,'/finished-offscreen');assert.deepEqual(opened,['/right']);
card.chatId=0;card.messageId=0;card.widget=attachment(25);card.bind();
const beforeStandalone=notices.length;
card.tap(false);assert.equal(requests.at(-1).request['@type'],'downloadFile');
card.tap(false);assert.equal(requests.at(-1).request['@type'],'cancelDownloadFile');assert.equal(notices.length,beforeStandalone);
card.aboutToDisappear();assert.equal(card.pending,'');
card.chatId=-1003;card.messageId=45;card.visible=true;card.widget=attachment(26);card.bind();
update({file:{...file(26),local:{is_downloading_active:true}}});card.tap(false);
const restoredPause=requests.at(-1);
assert.deepEqual({...restoredPause.request},{'@type':'toggleDownloadIsPaused',file_id:26,is_paused:true});
restoredPause.reject(Object.assign(new Error("Can't find file"),{code:400}));await flush();
assert.equal(requests.at(-1).request['@type'],'cancelDownloadFile','compatibility with a previous direct transfer');
requests.at(-1).resolve({});await flush();assert.equal(card.downloading,false);card.aboutToDisappear();
const documentBlock=(id,name)=>({'@type':'pageBlockDocument',document:{file_name:name,document:file(id)}});
const richMessage={id:45,chat_id:-1003,content:{'@type':'messageRichMessage',message:{blocks:[
 documentBlock(20,'first.pdf'),{'@type':'pageBlockDetails',blocks:[{'@type':'pageBlockList',items:[
 {blocks:[{'@type':'pageBlockCover',cover:documentBlock(21,'second.pdf')}]}]}]}]}}};
for(const [id,name] of [[20,'first.pdf'],[21,'second.pdf'],[999,'']]){
 assert.equal(ctx.parseDownloadEntry({file_id:id,message:richMessage}).fileName,name);
}
console.log('PASS: manager enrollment for channel files, pause/resume across surfaces, offscreen and background completion, silent standalone downloads and ID-matched nested names.');
console.log('PASS: map single-flight/cache/account boundaries, zero-coordinate validation, file activity-only notifications, cancel generation, reuse-safe open intent and background-save delegation.');
// Embedded voice uses a disjoint playback namespace without relaxing the
// ordinary message API's invalid-ID check or retaining UI owners in playback.
load(root+'services/VoicePlayback.ets',['VoicePlayback']);
const playback=Object.create(ctx.VoicePlayback.prototype);const started=[];
playback.toggleCurrent=()=>false;playback.play=(...args)=>started.push(args);
playback.toggleDocumentVoice(31,'/voice',12);assert.equal(started.length,1);assert.equal(started[0][0],-31);assert.equal(started[0][3],'voice');
playback.toggle(-31,'/ordinary-invalid',12);assert.equal(started.length,1);
playback.toggleDocumentVoice(0,'/invalid',12);assert.equal(started.length,1);
const voices=[];ctx.getVoicePlayback=()=>({toggleDocumentVoice:(...args)=>voices.push(args)});
load(compiled+'pages/chat/DrawnDocumentVoice.ts',['DrawnDocumentVoice']);
const voice=Object.create(ctx.DrawnDocumentVoice.prototype);
Object.assign(voice,{widget:{...attachment(50),kind:'voice',duration:12},visible:true,generation:0,off:null,path:'',failed:false,loading:false,pending:false,onClaim:()=>true});
voice.bind();voice.request();voice.widget={...attachment(51),kind:'voice',duration:20};voice.onSourceChanged();
update({file:file(50,'/stale-voice')});assert.equal(voices.length,0);
voice.request();update({file:file(51,'/voice-51')});assert.deepEqual(voices,[[51,'/voice-51',20]]);
voice.aboutToDisappear();assert.equal(voice.pending,false);
console.log('PASS: embedded voice ID isolation, ordinary invalid-ID rejection, source ownership and deferred-play cancellation.');
load(compiled+'pages/chat/DrawnDocumentPostAuthor.ts',['DrawnDocumentPostAuthor']);
const post=Object.create(ctx.DrawnDocumentPostAuthor.prototype);
const author=id=>({kind:'post-author',key:'post',name:'Author',avatar:file(id)});
Object.assign(post,{widget:author(100),visible:true,generation:0,off:null,path:''});
post.bind();post.widget=author(101);post.onSourceChanged();update({file:file(100,'/old-author')});assert.equal(post.path,'');
update({file:file(101,'/new-author')});assert.equal(post.path,'/new-author');
post.aboutToDisappear();update({file:file(101,'/late-author')});assert.equal(post.path,'/new-author');
post.widget={kind:'post-author',name:'No photo'};post.onSourceChanged();assert.equal(post.path,'');
const badDate=ctx.drawnDocumentWidget({'@type':'pageBlockEmbeddedPost',date:Infinity},'post');assert.equal(badDate.date,0);
console.log('PASS: compiled embedded-post author clears reused image, ignores stale/detached file delivery and accepts missing avatar/date.');
load(compiled+'pages/chat/DrawnDocumentArticleImage.ts',['DrawnDocumentArticleImage']);
const articleImage=Object.create(ctx.DrawnDocumentArticleImage.prototype);
Object.assign(articleImage,{widget:author(200),visible:false,generation:0,off:null,path:''});
const beforeImageRequests=requests.length;articleImage.bind();assert.equal(requests.length,beforeImageRequests,'offscreen thumbnail must not start IO');
articleImage.visible=true;articleImage.bind();articleImage.widget=author(201);articleImage.onSourceChanged();
update({file:file(200,'/stale-article')});assert.equal(articleImage.path,'');
update({file:file(201,'/right-article')});assert.equal(articleImage.path,'/right-article');
articleImage.aboutToDisappear();update({file:file(201,'/late-article')});assert.equal(articleImage.path,'/right-article');
console.log('PASS: related thumbnail does no offscreen IO, clears old pixels and ignores stale/recycled/detached delivery.');

// The long-post document now shares the ordinary file preview. Only its
// thumbnail may be auto-requested, and reused owners reject stale thumb paths.
const thumbCard=Object.create(ctx.DrawnDocumentFile.prototype);
const thumbAttachment=(id,thumb)=>({...attachment(id),name:'clip.mp4',mimeType:'video/mp4',thumbnailFile:file(thumb),thumbnailMini:'mini'});
Object.assign(thumbCard,{widget:thumbAttachment(300,301),chatId:3,messageId:45,visible:false,generation:0,off:null,offThumb:null,offProgress:null,path:'',thumbnailPath:'',failed:false,downloading:false,pending:'',opening:false,onClaim:()=>true,getUIContext:()=>({getHostContext:()=>({})})});
const beforeThumb=requests.length;thumbCard.bind();assert.equal(requests.length,beforeThumb,'offscreen file cover performs no IO');
thumbCard.visible=true;thumbCard.bind();assert.equal(requests.at(-1).request.file_id,301,'request thumbnail, never full video');
update({file:file(301,'/thumb-a')});assert.equal(thumbCard.thumbnailPath,'/thumb-a');assert.equal(thumbCard.path,'');
thumbCard.widget=thumbAttachment(302,303);thumbCard.onSourceChanged();assert.equal(thumbCard.thumbnailPath,'');
update({file:file(301,'/stale-a')});assert.equal(thumbCard.thumbnailPath,'');
update({file:file(303,'/thumb-b')});assert.equal(thumbCard.thumbnailPath,'/thumb-b');
thumbCard.aboutToDisappear();update({file:file(303,'/late-b')});assert.equal(thumbCard.thumbnailPath,'/thumb-b');
console.log('PASS: actual compiled long-post cover subscription, thumbnail-only visible IO, reused and detached thumbnail callback rejection.');
