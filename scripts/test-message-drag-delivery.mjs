// Exercise the production drag publisher. The boundary doubles are TDLib, files,
// ArkUI previews and the system's synchronous/delayed data handlers.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
let now = 1000, serial = 0, account = 'first', active = null, previews = 0;
let props = {}, message = {}, files = new Map(), dataLoadParams, photoDownload;
const timers = new Map(), calls = [], listeners = new Map();
const client = { async send(req) {
  calls.push(req['@type']);
  if (req['@type'] === 'getMessageProperties') return props;
  if (req['@type'] === 'getMessage') return message;
  if (req['@type'] === 'getFile') return files.get(req.file_id) || { id:req.file_id };
  if (req['@type'] === 'downloadFile') return photoDownload();
  throw new Error('unhandled request');
}, onUpdate(name, cb) {
  if (!listeners.has(name)) listeners.set(name, new Set());
  listeners.get(name).add(cb);
  return () => listeners.get(name).delete(cb);
}};
active = client;
function update(name, obj) { for (const fn of listeners.get(name) || []) fn(obj); }
function advance(ms) { now += ms; for (const [k,t] of [...timers]) if (t.at<=now) {timers.delete(k);t.fn();} }
const flush = () => new Promise(resolve => setImmediate(resolve));
class UnifiedData {
  constructor(first) { this.records = [first]; this.properties = {}; }
  addRecord(record) { this.records.push(record); }
}
const ctx = vm.createContext({
  Date:{ now:()=>now }, setTimeout(fn,ms){timers.set(++serial,{at:now+ms,fn});return serial;},
  clearTimeout(id){timers.delete(id);}, udc:{UnifiedData,PlainText:class{},Image:class{},Video:class{},Audio:class{},File:class{}},
  fileIo:{access:async()=>true},fileUri:{getUriFromPath:x=>x},DragResult:{DRAG_CANCELED:-1},
  getTdClient:()=>active,getActiveTdAccountSlot:()=>account
});
function load(name) {
  const ets=fs.readFileSync(path.join('entry/src/main/ets',name+'.ets'),'utf8').replace(/^import\s[\s\S]*?;\r?\n/gm,'').replace(/\bexport /g,'');
  vm.runInContext(ts.transpileModule(ets,{compilerOptions:{target:ts.ScriptTarget.ES2022}}).outputText,ctx);
}
load('util/messageDragOrigin');load('util/messageDrag');load('services/MessageDragSource');
const event={setResult(){},setDataLoadParams(p){dataLoadParams=p;}};
const touch={ getComponentSnapshot:()=>({getSync(){previews++;return {};}}),
  getDragController:()=>({executeDrag(_item,opts){dataLoadParams=opts.dataLoadParams;return Promise.resolve();}})};
const tag=ctx.messageDragOriginTag(account,50);
const textType='general.plain-text', photoType='general.image';
const perm={ can_be_forwarded:true,can_be_saved:true };
function text(value){return {id:70,chat_id:50,content:{'@type':'messageText',text:{text:value}}};}
function photo(caption='caption'){return {id:70,chat_id:50,content:{'@type':'messagePhoto',caption:{text:caption},photo:{sizes:[
  {width:10,height:10,photo:{id:10}},{width:80,height:50,photo:{id:80}}]}}};}
function file(id){return {id,local:{path:'/file/'+id,is_downloading_completed:true}};}
async function preflight() { const cancel=ctx.preflightMessageDrag(50,70,true);await flush(); return cancel; }
function configure(type){dataLoadParams=undefined; return !!ctx.configureMessageDrag(event,50,70,type).extraInfo;}
function check(data,value) { assert.ok(data);assert.equal(data.records[0].textContent,value);assert.equal(data.properties.tag,tag); }

// Short taps and an early scroll emit no queries. A late cancellation for one
// pointer must not cancel a new pointer on the *same* row.
message=text('approved');props=perm;
ctx.preflightMessageDrag(50,70)();advance(400);
assert.equal(calls.length,0);
const cancelOld=ctx.preflightMessageDrag(50,70);
const cancelNew=ctx.preflightMessageDrag(50,70);
cancelOld();advance(180);await flush();assert.equal(calls.length,2);
cancelNew();assert.equal([...listeners.values()].reduce((a,l)=>a+l.size,0),0);

// Both start paths wait for the same source grant; no snapshot or download on refusal.
for (const denied of [{}, {can_be_forwarded:false}, {...perm,has_protected_content_by_other_user:true}]) {
  props=denied;message=photo(); const before=calls.filter(c=>c==='downloadFile').length;
  await preflight();assert.equal(configure(photoType),false);
  assert.equal(ctx.startMessageTouchDrag(touch,1,50,70,photoType,'row',()=>{}),false);
  assert.equal(previews,0);assert.equal(calls.filter(c=>c==='downloadFile').length,before);
}
props=perm;message={...text('a'),id:71};await preflight();assert.equal(configure(textType),false);
message=text('approved');const cancel=await preflight();assert.ok(configure(textType));
const p=dataLoadParams;cancel();await flush();const reads=calls.length;
check(p.loadHandler(),'approved');check(await p.delayedDataLoadHandler(),'approved');
assert.equal(calls.length,reads);
update('updateMessageEdited',{chat_id:50,message_id:71});check(p.loadHandler(),'approved');
message=text('edited');update('updateMessageContent',{chat_id:50,message_id:70});
assert.equal(p.loadHandler(),null);check(await p.delayedDataLoadHandler(),'edited');
props={can_be_forwarded:false};update('updateChatHasProtectedContent',{chat_id:50});assert.equal(await p.delayedDataLoadHandler(),null);
props=perm;await preflight();assert.ok(configure(textType));const stale=dataLoadParams;await flush();
advance(1500);props={can_be_forwarded:false};assert.equal(await stale.delayedDataLoadHandler(),null);
account='second';assert.equal(stale.loadHandler(),null);assert.equal(await stale.delayedDataLoadHandler(),null);account='first';

// Original media and caption reuse the correct tag. Withheld/edited data during
// file I/O stays withheld even when a file has already completed downloading.
message=photo();props=perm;files=new Map([[80,file(80)],[10,file(10)]]);
await preflight();assert.ok(ctx.startMessageTouchDrag(touch,1,50,70,photoType,'row',()=>{}));assert.equal(previews,1);await flush();
for (const data of [dataLoadParams.loadHandler(),await dataLoadParams.delayedDataLoadHandler()]) {
  assert.equal(data.properties.tag,tag);assert.equal(data.records[0].imageUri,'/file/80');assert.equal(data.records[1].textContent,'caption');
}
files.clear();photoDownload=async()=>{throw new Error('unavailable');};
await preflight();assert.ok(configure(photoType));check(await dataLoadParams.delayedDataLoadHandler(),'caption');
files.set(10,file(10));await preflight();assert.ok(configure(photoType));const smaller=await dataLoadParams.delayedDataLoadHandler();
assert.equal(smaller.records[0].imageUri,'/file/10');assert.equal(smaller.properties.tag,tag);
files.clear();let done;
photoDownload=()=>new Promise(resolve=>{done=resolve;});await preflight();assert.ok(configure(photoType));await flush();
props={...perm,can_be_saved:false};update('updateChatPermissions',{chat_id:50});done(file(80));
assert.equal(await dataLoadParams.delayedDataLoadHandler(),null);
message=text('late delivery');props=perm;await preflight();assert.ok(configure(textType));await flush();
const late=dataLoadParams;advance(31000);
assert.equal(late.loadHandler(),null);check(await late.delayedDataLoadHandler(),'late delivery');
await preflight();assert.ok(configure(textType));await flush();const closed=dataLoadParams;
update('updateAuthorizationState',{authorization_state:{'@type':'authorizationStateLoggingOut'}});
assert.equal(closed.loadHandler(),null);assert.equal(await closed.delayedDataLoadHandler(),null);
console.log('PASS: short gestures, source-bound authorization, preview refusal, synchronous and delayed current content, original photo and caption, fallback, and revoked media');
