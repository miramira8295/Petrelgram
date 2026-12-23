// Exercise the compiled store, download parser, cache registry and list model using
// a controllable TDLib transport and a preferences map shared between page opens.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import { testDownloadCenterPresentation } from './download-center-presentation-cases.mjs';
const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const built = 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/';
const modules = ['util/protectedChatsModel', 'util/cacheRegistryModel', 'store/CacheRegistry',
  'util/downloadCenterModel', 'util/downloadCenterPaging', 'store/DownloadApi', 'store/DownloadCenterStore'];
const code = ts.transpileModule(modules.map(file => fs.readFileSync(built + file + '.ts', 'utf8')
  .replace(/^import\b.*;\r?$/gm, '').replace(/^export /gm, '')).join('\n') + `
globalThis.Store = DownloadCenterStore;
globalThis.note = noteCachedMedia;
globalThis.registered = cachedMediaRecords;
globalThis.background = setBackgroundCaching;
globalThis.pause = setCachePaused;
`, {compilerOptions:{target:ts.ScriptTarget.ES2020}}).outputText;
const tick = () => new Promise(resolve => setImmediate(resolve));
const noop = () => {};
const unsub = () => noop;
const bytes = 8 * 1024 * 1024;
function record(id, background = false) {
  return {fileId:id, chatId:-5, messageId:id+100, kind:'video', name:id+'.mp4', size:bytes,
    preview:'clip', mimeType:'video/mp4', background, addedAt:1000+id};
}
function file(id, downloaded = bytes, active = false) {
  return {id, size:bytes, local:{path:'/videos/'+id+'.mp4', downloaded_size:downloaded,
    is_downloading_active:active, is_downloading_completed:downloaded===bytes}};
}
function managed(id, done = false) {
  return {file_id:id, message:{id:100+id, chat_id:-5, content:{'@type':'messageVideo',video:{file_name:id+'.mp4'}}},
    add_date:10, complete_date:done?30:0, is_paused:false};
}
const timeout = () => Object.assign(new Error('request timeout'), {code:-1});
function deferred() {
  let resolve, reject;
  const promise = new Promise((res, rej) => { resolve=res; reject=rej; });
  return {promise, resolve, reject};
}
function setup(prefs = new Map()) {
  const events = new Map(), calls = [], timers = new Map();
  let nextTimer = 0;
  const state = {searched:()=>({files:[],next_offset:''}), getFile:id=>file(id)};
  const client = {
    async send(req) {
      calls.push(req);
      if(req['@type']==='searchFileDownloads') return state.searched(req);
      if(req['@type']==='deleteFile') return {};
      assert.equal(req['@type'], 'getFile');
      return state.getFile(req.file_id);
    },
    onUpdate(type, callback) { events.set(type,callback); return () => events.delete(type); }
  };
  const ctx = vm.createContext({
    getTdClient:()=>client, getChatStore:()=>({entryOf:()=>({title:'room'})}), accountRegistry:{activeSlotId:()=> 'slot'},
    getDetailedStorageUsage:async()=>({size:bytes}), storageStatistics:{getFreeSize:async()=>bytes},
    preferences:{getPreferences:async()=>({getSync:(k,d)=>prefs.get(k)??d, putSync:(k,v)=>prefs.set(k,v),
      deleteSync:k=>prefs.delete(k), flush:async()=>{}})},
    savedLocalTotalBytes:()=>0, isSavedLocal:()=>false, ensureSavedLocalRegistry:async()=>{},
    subscribeSavedLocal:unsub, subscribeNetworkType:unsub, subscribeBackgroundCache:unsub, backgroundCacheWaitReason:()=>'',
    CACHE_CLEAR_BLOCKED_ERR:'protected_groups_unavailable',
    canDestructiveCacheActionProceed:()=>true, ensureProtectedChats:async()=>true,
    isCacheFileProtected:()=>false, otherProtectedSourceForFile:()=>0,
    protectedChatIdSet:()=>new Set(), protectedChatIds:()=>[], protectedChatsState:()=>'ready',
    subscribeProtectedChats:unsub,
    acquireTransferKeepAlive:()=>1, releaseTransferKeepAlive:noop,
    manualDownloadNotifications:{afterFileRemoval:unsub, paused:()=>undefined},
    downloadSaveService:{afterFileRemoval:unsub}, afterBackgroundCacheRemoval:unsub,
    registerMediaCache:async (_context,entry)=>ctx.note(entry),
    AppStorage:{get:()=>''}, KEY_CURRENT_NETWORK_TYPE:'net', BG_WAIT_WIFI:'wait-wifi', BG_WAIT_NETWORK:'wait-network',
    logE:noop, logW:noop, logI:noop, formatPreview:()=> 'clip',
    setTimeout(cb) { timers.set(++nextTimer,cb); return nextTimer; },
    clearTimeout(n) { timers.delete(n); }
  });
  vm.runInContext(code,ctx);
  const store = new ctx.Store(() => state.onChange?.());
  const ids = () => Array.from(store.items(),it=>it.fileId);
  async function settle() {
    await tick();
    for (const [n,cb] of [...timers]) if(timers.delete(n)) cb();
    await tick();
  }
  return {state,store,ctx,calls,ids,events,settle,
    open:async()=>{store.load({}); await store.initialLoad; await settle();},
    note:(id,bg=false)=>ctx.note(record(id,bg)), emit:(type,u)=>events.get(type)?.(u)};
}

// A transient getFile error retains metadata across preference writes and a new store.
{
  const prefs=new Map();
  const f=setup(prefs); f.note(1); f.state.getFile=()=>{throw timeout();}; await f.open();
  assert.deepEqual(f.ids(),[1]); assert.ok(f.store.hasListError());
  assert.equal(f.ctx.registered().length,1);
  f.state.getFile=id=>file(id);
  await f.store.retryList({}); assert.ok(!f.store.hasListError()); assert.equal(f.store.items()[0].downloaded,bytes);
  f.store.dispose();
  const reopen=setup(prefs); await reopen.open();
  assert.deepEqual(reopen.ids(),[1]); assert.equal(reopen.store.items()[0].downloaded,bytes);
}

// zero bytes before playback starts, waiting background work, and a definitive invalid ID.
{
  const f=setup(); await f.open(); f.state.getFile=id=>file(id,0);
  f.note(10); f.note(11,true); f.ctx.background(11,true); await f.settle();
  assert.deepEqual(f.ids(),[11]); assert.equal(f.ctx.registered().length,2);
  f.emit('updateFile',{file:file(10,1024,true)}); assert.deepEqual(f.ids().sort(),[10,11]);
  f.state.getFile=()=>{throw Object.assign(new Error('Invalid file identifier'),{code:400});};
  f.note(12); await f.settle(); assert.equal(f.ids().includes(12),false); assert.ok(!f.store.hasListError());
  await f.store.retryList({}); assert.equal(f.calls.filter(req=>req.file_id===12).length,1);
}

// Completing a formerly explicit cache must not become a pending zero-byte task after
// eviction. A real paused zero-byte job and a waiting/retrying one keep their rows.
{
  const prefs=new Map(), f=setup(prefs);
  f.state.getFile=id=>file(id,id===42?bytes:0);
  f.note(42,true); f.note(43,true); f.ctx.pause(43,true); f.note(44,true); f.ctx.background(44,true);
  await f.open(); assert.deepEqual(f.ids().sort(),[42,43,44]);
  assert.equal(f.ctx.registered().find(r=>r.fileId===42).background,false);
  f.emit('updateFile',{file:file(42,0)}); await f.settle(); assert.deepEqual(f.ids().sort(),[43,44]);
  f.store.dispose();
  const reopen=setup(prefs); reopen.state.getFile=id=>file(id,0); await reopen.open();
  assert.deepEqual(reopen.ids(),[43],'only the still-paused task survives with no active transfer');
}

// When a newer file update/re-registration arrives, late getFile replies cannot undo it.
{
  const f=setup(); await f.open();
  const first=deferred(); f.state.getFile=()=>first.promise; f.note(5);
  f.emit('updateFile',{file:file(5)}); first.reject(timeout()); await f.settle();
  assert.equal(f.store.items()[0].state,'complete'); assert.ok(!f.store.hasListError());
  const older=deferred(); f.state.getFile=()=>older.promise; f.note(5);
  f.state.getFile=id=>file(id); f.note(5); await f.settle(); older.resolve(file(5,0)); await f.settle();
  assert.deepEqual(f.ids(),[5]); assert.equal(f.store.items()[0].state,'complete');
}

// A failed subsequent search page remains retryable at exactly the same offset.
{
  const f=setup(); let flaky=true;
  f.state.searched=req=>{
    if(req.only_active)return {files:[],next_offset:''};
    if(!req.offset)return {files:[managed(20,true)],next_offset:'page2'};
    if(flaky)throw timeout();
    return {files:[managed(21,true)],next_offset:''};
  };
  await f.open(); await f.store.loadMore({});
  assert.deepEqual(f.ids(),[20]); assert.ok(f.store.hasListError()); assert.equal(f.store.hasMore(),false);
  flaky=false; await f.store.retryList({});
  assert.deepEqual(f.ids().sort(),[20,21]); assert.ok(!f.store.hasListError());
  assert.deepEqual(f.calls.filter(q=>q.only_completed).map(q=>q.offset),['','page2','page2']);
}

// First-page failure is distinguishable from an ordinary empty result and clears after retry.
{
  const f=setup(); f.state.searched=()=>{throw timeout();}; await f.open();
  assert.deepEqual(f.ids(),[]); assert.ok(f.store.hasListError());
  f.state.searched=req=>({files:req.only_completed?[managed(22,true)]:[],next_offset:''});
  await f.store.retryList({}); assert.deepEqual(f.ids(),[22]); assert.ok(!f.store.hasListError());
}

// New entries, pause, completion and removal reach an already-open store. A stale
// query racing removal must not bring the item back or reset a newer decision.
{
  const f=setup(); f.state.getFile=id=>file(id,100,true); await f.open();
  f.emit('updateFileAddedToDownloads',{file_download:managed(30)}); await f.settle();
  assert.deepEqual(f.ids(),[30]); assert.equal(f.store.items()[0].state,'downloading');
  f.emit('updateFileDownload',{file_id:30,complete_date:0,is_paused:true});
  assert.equal(f.store.items()[0].state,'paused');
  f.state.getFile=id=>file(id);
  f.emit('updateFileDownload',{file_id:30,complete_date:40,is_paused:false}); await f.settle();
  assert.equal(f.store.items()[0].state,'complete'); assert.equal(f.store.items()[0].mtime,40000);
  const stale=deferred(); let reads=0;
  f.state.searched=()=>++reads===1?stale.promise:{files:[],next_offset:''};
  const refresh=f.store.loadManagerDonePage(true);
  f.emit('updateFileRemovedFromDownloads',{file_id:30}); stale.resolve({files:[managed(30,true)],next_offset:''});
  await refresh; assert.deepEqual(f.ids(),[]); assert.equal(reads,2);
  assert.equal(f.events.size,4); f.store.dispose(); assert.equal(f.events.size,0);
}

// Listener updates keep the same bounded provenance set as a fresh page.
{
  const f=setup(); for(let n=1;n<=300;n++)f.note(n);
  await f.open(); await f.store.loadAll({}); f.note(301); await f.settle();
  assert.equal(f.ctx.registered().length,300); assert.equal(f.ids().length,300); assert.equal(f.ids().includes(1),false);
}

// Delete a completed file, resume the remaining partial file and render on every
// publication, including the next throttled TDLib progress tick.
{
  const f = setup();
  f.note(1); f.note(2, true);
  f.state.getFile = id => file(id, id === 1 ? bytes : 100);
  await f.open();
  const [complete, partial] = [1, 2].map(id => f.store.items().find(item => item.fileId === id));
  f.state.onChange = () => f.store.items();
  await f.store.deleteCache(complete);
  await f.store.resume({}, partial);
  f.emit('updateFile', {file:file(2, 1024, true)});
  await f.settle();
  assert.deepEqual(f.ids(), [2]);
  assert.equal(f.store.items()[0].downloaded, 1024);
  await f.store.deleteCache(f.store.items()[0]);
  assert.deepEqual(f.ids(), []);
  assert.equal(f.store.hasMore(), false);
}

// Removing a loaded entry and promoting a file from an unloaded page must leave
// the next page starting at the first unseen ID, even with a preloaded background row.
{
  const f = setup();
  for (let id = 1; id <= 205; id++) { f.note(id, id === 2); }
  f.state.getFile = id => file(id, id === 2 ? 100 : bytes);
  await f.open();
  const firstPage = f.ids();
  assert.ok(firstPage.includes(2) && firstPage.includes(106) && !firstPage.includes(105));
  await f.store.deleteCache(f.store.items().find(item => item.fileId === 205));
  f.ctx.note({...record(1), addedAt:2000});
  await f.store.loadAll({});
  const remainingIds = Array.from({length:204}, (_, i) => i + 1);
  assert.deepEqual(f.ids().sort((a, b) => a - b), remainingIds);
  assert.equal(f.store.hasMore(), false);
  assert.equal(f.calls.filter(q => q['@type'] === 'getFile' && q.file_id === 105).length, 1);

  // Storage cleanup can evict every file while its provenance record remains.
  // The refreshed registry is paged again and produces no completed rows.
  f.ctx.clearCacheAndGetFreedBytes = async () => bytes;
  f.state.getFile = id => file(id, 0);
  assert.equal(await f.store.clearAllCache({}), bytes);
  await f.store.loadAll({});
  assert.deepEqual(f.ids(), []);
  assert.equal(f.store.hasMore(), false);
}

// TDLib 404 Not Found and 400 missing-file variants clear list errors and prune dead non-background records.
{
  const prefs = new Map();
  const f = setup(prefs);
  for (const id of [101, 102, 103, 104, 105]) { f.note(id, false); }
  f.note(106, true);
  f.ctx.pause(106, true);
  f.state.getFile = id => {
    if (id === 101 || id === 106) throw Object.assign(new Error('Not Found'), {code: 404});
    if (id === 102) throw Object.assign(new Error('File not found'), {code: 400});
    if (id === 103) throw Object.assign(new Error('Wrong file identifier'), {code: 400});
    if (id === 104) throw Object.assign(new Error('File identifier is invalid'), {code: 400});
    if (id === 105) throw Object.assign(new Error('Unknown file identifier'), {code: 400});
    return file(id);
  };
  await f.open();
  assert.deepEqual(f.ids(), []);
  assert.equal(f.store.hasListError(), false);
  assert.equal(f.store.hasListErrorForTab('all'), false);
  assert.equal(f.store.hasListErrorForTab('video'), false);
  assert.deepEqual(Array.from(f.ctx.registered(), r => r.fileId), [106]);
  const callsBeforeRetry = f.calls.filter(req => req['@type'] === 'getFile' && req.file_id >= 101 && req.file_id <= 106).length;
  await f.store.retryList({});
  const callsAfterRetry = f.calls.filter(req => req['@type'] === 'getFile' && req.file_id >= 101 && req.file_id <= 106).length;
  assert.equal(callsAfterRetry, callsBeforeRetry);
}

// Transient getFile error only scopes list error to all and the matching kind tab; search failure scopes all tabs.
{
  const f = setup();
  f.note(201, false);
  f.state.getFile = () => { throw timeout(); };
  await f.open();
  assert.equal(f.store.hasListError(), true);
  assert.equal(f.store.hasListErrorForTab('all'), true);
  assert.equal(f.store.hasListErrorForTab('video'), true);
  assert.equal(f.store.hasListErrorForTab('photo'), false);
  assert.equal(f.store.hasListErrorForTab('file'), false);

  const g = setup();
  g.state.searched = () => { throw timeout(); };
  await g.open();
  assert.equal(g.store.hasListErrorForTab('all'), true);
  assert.equal(g.store.hasListErrorForTab('photo'), true);
}

await testDownloadCenterPresentation();
console.log('PASS: download provenance, transient failures/retry, paging, live list updates, refresh ownership, bounded registry and presentation.');
