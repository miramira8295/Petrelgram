import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const built = 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/';
const read = path => fs.readFileSync(built + path + '.ts', 'utf8');
const parse = path => ts.createSourceFile(path, read(path), ts.ScriptTarget.Latest, true);
const body = path => read(path).replace(/^import .*;$/gm, '').replace(/^export /gm, '');
function methods(path, cls, names) {
  const source = parse(path);
  const members = source.statements.find(n => n.name?.getText(source) === cls).members;
  return names.map(name => members.find(m => m.name?.getText(source) === name).getText(source)).join('\n');
}
function declaration(path, name) {
  const source = parse(path);
  return source.statements.find(node => node.name?.getText(source) === name).getText(source).replace(/^export /, '');
}

const viewer = 'pages/chat/MediaViewerOverlay';
function playerCallback() {
  const source = parse(viewer);
  function find(node) {
    if (ts.isNewExpression(node) && node.expression.getText(source) === 'VideoPlayerHost') {
      return node.arguments[1].properties.find(prop => prop.name?.getText(source) === 'onPlaybackControls').initializer.getText(source);
    }
    return ts.forEachChild(node, find);
  }
  return find(source);
}
const callback = playerCallback();
assert.ok(callback, 'viewer must supply its player callback');
const code = ts.transpileModule([
  ...['util/videoVariants', 'util/entryVideoVariant', 'util/mediaEntryKind', 'util/cacheRegistryModel'].map(body),
  declaration('services/BackgroundCache', 'registerMediaCache'),
  'globalThis.View = class {' + methods(viewer, 'MediaViewerOverlay', [
    'infoTitle', 'cacheRecordForCurrent', 'currentAlreadyCached', 'cacheCurrentInBackground', 'noteViewedVideo',
    'playingFileId', 'playingVariant', 'onPickQuality', 'videoFileId'
  ]) + ' callback(vm, playingId) {return ' + callback + ';}};',
  'globalThis.mergeRecord = (list, rec) => upsertCacheRecord(list, rec, CACHE_REGISTRY_CAP);'
].join('\n'), { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;
const noop = () => {};
const flush = () => new Promise(resolve => setImmediate(resolve));

function fixture(type) {
  let slot = 'A', client = {}, network = 'mobile', init = Promise.resolve(), records = [];
  const toasts = [], transfers = [], errors = [];
  const entry = { id: 91, contentType: type, text: 'caption',
    photoFileId: 8, photoPath: '/photos/thumb.jpg', photoFullFileId: 9, photoFullPath: '',
    videoFileId: 11, videoPath: '', videoFileSize: 60000, videoFileName: 'clip.mov', videoMimeType: 'video/quicktime',
    photoWidth: 1920, photoHeight: 1080, videoVariants: [
      { fileId: 12, width: 1280, height: 720, size: 9000, codec: 'h264' },
      { fileId: 13, width: 640, height: 360, size: 0, codec: 'h264' }
    ] };
  const ctx = vm.createContext({ DC_KIND_VIDEO: 'video', DC_KIND_PHOTO: 'photo', KEY_CURRENT_NETWORK_TYPE: 'network',
    AppStorage: { get: () => network }, currentCacheSlot: () => slot, getTdClient: () => client,
    session: 0, tasks: new Map(), pauseAllBackgroundCaches: noop, ensureCacheRegistry: () => init, markCachedMediaComplete: noop, noteCachedMedia: rec => { records = ctx.mergeRecord(records, rec); },
    setCachePaused: noop, setBackgroundCaching: noop, backgroundCacheNotifier: {bind: noop},
    ensureTask: noop, ensurePlaybackPreemptHook: noop, watchFiles: noop, watchNetwork: noop, applyGate: async id => { transfers.push(id); },
    str: s => s, showToast: key => toasts.push(key), logI: noop, logE: error => errors.push(error) });
  vm.runInContext(code, ctx);
  const overlay = Object.assign(new ctx.View(), { chatId: -10, viewerMsgId: entry.id, videoQuality: 0,
    downloadsMode: false, disappearing: false, entry: () => entry, getUIContext: () => ({getHostContext: () => ({})}) });
  return { entry, overlay, transfers, toasts, errors, records: () => Array.from(records),
    mount: () => overlay.callback({id: entry.id}, overlay.playingFileId())({}),
    wifi: () => { network = 'wifi'; }, switchAccount: () => { slot = 'B'; client = {}; },
    waitForInit() { let settle; init = new Promise(r => { settle = r; }); return settle; } };
}

for (const alreadyDone of [false, true]) {
  const f = fixture('photo');
  f.entry.photoFullPath = alreadyDone ? '/photos/full.jpg' : '';
  f.overlay.cacheCurrentInBackground();
  await flush();
  const [rec] = f.records();
  assert.deepEqual([rec.fileId, rec.chatId, rec.messageId, rec.background], [9, -10, 91, !alreadyDone]);
  assert.deepEqual(f.transfers, alreadyDone ? [] : [9], 'thumbnail alone does not complete the requested original');
  assert.deepEqual(f.toasts, [alreadyDone ? 'dc_background_cache_done' : 'dc_background_cache_started']);
}
{
  const f = fixture('photo');
  f.entry.photoFullFileId = 0;
  f.overlay.cacheCurrentInBackground();
  await flush();
  assert.deepEqual(f.records().map(r => r.fileId), [8]);
  assert.deepEqual(f.transfers, [], 'single-size already cached photo only records its source');
}
{
  const f = fixture('video');
  f.mount(); await flush();
  let [r] = f.records();
  assert.deepEqual([r.fileId, r.size, r.name, r.mimeType, r.background], [12, 9000, 'clip (720p).mp4', 'video/mp4', false]);
  f.overlay.onPickQuality(360);
  f.mount(); await flush();
  [r] = f.records();
  assert.deepEqual([r.fileId, r.size], [13, 0], 'unknown alternative size must not inherit the original size');
  f.overlay.callback({id: 91}, 13)(null);
  f.wifi();
  f.overlay.onPickQuality(0);
  f.mount(); await flush();
  [r] = f.records();
  assert.deepEqual([r.fileId, r.size, r.name, r.mimeType], [11, 60000, 'clip.mov', 'video/quicktime']);
  assert.deepEqual(f.records().map(x => x.fileId), [11, 13, 12]);
  assert.deepEqual(f.transfers, [], 'browsing distinct qualities never starts a background transfer');
}
for (const complete of [false, true]) {
  const f = fixture('video');
  f.overlay.onPickQuality(720);
  f.entry.videoPath = complete ? '/videos/full.mov' : '';
  f.mount(); await flush();
  f.overlay.cacheCurrentInBackground(); await flush();
  assert.deepEqual(f.records().map(r => [r.fileId, r.background]), [[11, !complete], [12, false]]);
  assert.deepEqual(f.transfers, complete ? [] : [11], 'explicit background caching addresses the original file');
}
{
  const f = fixture('video');
  for (const [chatId, messageId] of [[-101, 31], [-202, 72], [0, 30], [-303, 0]]) {
    f.overlay.chatId = chatId;
    f.entry.id = messageId;
    f.overlay.viewerMsgId = messageId;
    f.mount(); await flush();
    const [record] = f.records();
    assert.deepEqual([record.chatId, record.messageId], chatId === -101 ? [-101, 31] : [-202, 72],
      'the chat and message must come from one registration, including negative channel IDs');
  }
}
{
  const f = fixture('video');
  f.overlay.callback({id: 90}, 12)({});
  f.overlay.callback({id: 91}, 999)({});
  f.overlay.downloadsMode = true;
  f.mount(); await flush();
  assert.equal(f.records().length, 0, 'no record for stale cells, unknown files or synthetic download-viewer messages');
}
for (const complete of [false, true]) {
  const f = fixture('photo');
  f.entry.photoFullPath = complete ? '/photos/full.jpg' : '';
  const settle = f.waitForInit();
  f.overlay.cacheCurrentInBackground();
  f.switchAccount();
  settle(); await flush();
  assert.equal(f.records().length, 0, 'never index previous-account file IDs under the new account');
  assert.deepEqual(f.transfers, []); assert.deepEqual(f.toasts, []);
}
{
  const f = fixture('video');
  const settle = f.waitForInit();
  f.mount(); f.overlay.viewerMsgId = 92;
  settle(); await flush();
  assert.equal(f.records()[0].messageId, 91, 'a completed playback registration retains its originating cell');
}
// Real background service and persisted registry across fresh process instances.
const serviceCode = ts.transpileModule([
  ...['util/downloadPriority','util/cacheRegistryModel','util/backgroundCacheModel','util/downloadCenterModel','store/CacheRegistry','services/TransferCoordinator','services/BackgroundCache'].map(body),
  'globalThis.service={registerMediaCache,resumeBackgroundCachesOnce,stopBackgroundCache,cachedMediaRecords,isBackgroundCaching,beginVideoStreaming,endVideoStreaming};'
].join('\n'), {compilerOptions:{target:ts.ScriptTarget.ES2020}}).outputText;

function serviceFixture(prefs = new Map(), done = false, network = 'wifi', interceptSend = null) {
  const calls = [], sentReqs = [], titles = [], handlers = new Map(), timers = new Map(), netListeners = new Set();
  let timerId = 0;
  let currentNetwork = network;
  const record = {fileId:11, chatId:-10, messageId:91, name:'clip.mp4', kind:'video', size:2048,
    mimeType:'video/mp4', preview:'caption', background:true, paused:false, allowCellular:false, addedAt:1};
  const file = (id = 11, active = !done, bytes = done ? 2048 : 20) => ({id, size:2048, local:{is_downloading_completed:done,
    is_downloading_active:active, downloaded_size:bytes, path:done ? '/videos/clip.mp4' : ''}});
  const client = {
    onUpdate(kind, cb) { handlers.set(kind,cb); return () => handlers.delete(kind); },
    async send(req) {
      calls.push(req['@type']);
      sentReqs.push({ ...req });
      const overridden = interceptSend?.(req);
      if (overridden !== undefined) { return overridden; }
      if(req['@type']==='getMessage') {return {content:{'@type':'messageVideo',video:{video:{'@type':'file', id:11}}}};}
      return file(req.file_id ?? 11);
    }
  };
  const ctx = vm.createContext({accountRegistry:{activeSlotId:()=>'A'},getTdClient:()=>client,
    protectedChatIdSet:()=>new Set(),
    preferences:{getPreferences:async()=>({getSync:(k,defaultValue)=>prefs.get(k)??defaultValue,
      putSync:(k,v)=>prefs.set(k,v),deleteSync:k=>prefs.delete(k),flush:async()=>{}})},
    setTimeout(fn,ms){const id=++timerId; timers.set(id,{fn,ms}); return id;},clearTimeout:id=>timers.delete(id),
    logI:noop,logE:noop,logW:noop,backgroundCacheNotifier:{bind:noop,update:(_id,entry)=>titles.push(entry.title),completed:noop,remove:noop,failed:noop,paused:noop,afterFileRemoval:()=>noop},
    dcKindLabel:kind=>kind,KEY_CURRENT_NETWORK_TYPE:'network',KEY_BG_CACHE_WIFI_ONLY:'wifiOnly',
    AppStorage:{get:key=>key==='network'?currentNetwork:true},acquireTransferKeepAlive:()=>1,releaseTransferKeepAlive:noop,
    subscribeNetworkType:cb=>{netListeners.add(cb); return ()=>netListeners.delete(cb);},publishProgress:noop,progressPercent:()=>1,setDocumentThumbConcurrencyProvider:noop,resumeDocumentThumbs:noop
  });
  vm.runInContext(serviceCode,ctx);
  return {service:ctx.service,record,prefs,calls,sentReqs,titles,handlers,timers,file,
    setNetwork(next){currentNetwork=next; for(const cb of netListeners) cb(next);},
    runTimers(){for(const [id,t] of [...timers]) {if(t.ms!==400){ timers.delete(id); t.fn(); }}},
    persist(){for(const [id,t] of [...timers]) {if(t.ms===400){ timers.delete(id); t.fn(); }}},
    finish(){done=true;handlers.get('updateFile')({file:file()});}};
}
// Pass the actual player action's record into the background notification publisher.
{
  const view = fixture('video');
  view.entry.videoFileName = '17.mp4';
  view.overlay.cacheCurrentInBackground(); await flush();
  const [record] = view.records();
  const f = serviceFixture();
  await f.service.registerMediaCache({}, record);
  assert.equal(view.overlay.infoTitle(), '17.mp4');
  assert.equal(f.titles.at(-1), view.overlay.infoTitle());
  const g = serviceFixture();
  await g.service.registerMediaCache({}, {...record, name: ''});
  assert.equal(g.titles.at(-1), 'video');
  await g.service.registerMediaCache({}, {...record, background: false});
  assert.equal(g.titles.at(-1), '17.mp4', 'later playback metadata can name an active transfer');
}
for (const completeOnReceipt of [false,true]) {
  const f = serviceFixture(new Map(),completeOnReceipt);
  await f.service.registerMediaCache({},f.record);
  if(!completeOnReceipt) {
    assert.equal(f.service.isBackgroundCaching(11),true);
    f.finish();
  }
  assert.equal(f.service.isBackgroundCaching(11),false);
  f.persist();
  const [saved]=JSON.parse(f.prefs.get('records@A'));
  assert.deepEqual([saved.background,saved.paused,saved.chatId,saved.messageId],[false,false,-10,91]);
  const afterCleanup=serviceFixture(f.prefs,false);
  afterCleanup.service.resumeBackgroundCachesOnce({}); await flush();
  assert.deepEqual(afterCleanup.calls,[],'clearing a previously completed background file cannot restart its transfer');
}
{
  const legacy=serviceFixture();
  legacy.prefs.set('records@A',JSON.stringify([legacy.record]));
  const complete=serviceFixture(legacy.prefs,true);
  complete.service.resumeBackgroundCachesOnce({}); await flush(); complete.persist();
  assert.deepEqual(complete.calls,['getMessage','getFile']);
  assert.equal(JSON.parse(complete.prefs.get('records@A'))[0].background,false);
  const later=serviceFixture(complete.prefs,false);
  later.service.resumeBackgroundCachesOnce({}); await flush();
  assert.deepEqual(later.calls,[],'a legacy completed file is migrated before later cache eviction');
}
{
  const f=serviceFixture(new Map(),false,'mobile');
  await f.service.registerMediaCache({},f.record); f.persist();
  assert.deepEqual(f.calls,[],'waiting for Wi-Fi keeps its unfulfilled intent');
  assert.equal(JSON.parse(f.prefs.get('records@A'))[0].background,true);
  await f.service.stopBackgroundCache(11,true); f.persist();
  const [paused]=JSON.parse(f.prefs.get('records@A'));
  assert.deepEqual([paused.background,paused.paused],[true,true]);
  const later=serviceFixture(f.prefs);
  later.service.resumeBackgroundCachesOnce({}); await flush();
  assert.deepEqual(later.calls,[],'user pause survives relaunch');
}
// Interruption recovery: offline -> online re-arms; failed rearm does not leave a zombie task;
// explicit re-register and TDLib connectionStateReady restart stalled background cache.
{
  let failDownload = false;
  const f = serviceFixture(new Map(), false, 'wifi', req => {
    if (req['@type'] === 'downloadFile' && failDownload) {
      return Promise.reject(Object.assign(new Error('network interrupted'), { code: -1 }));
    }
  });
  await f.service.registerMediaCache({}, f.record);
  assert.equal(f.calls.filter(c => c === 'downloadFile').length, 1);
  // Drop offline while TDLib stops the transfer, then recover to Wi-Fi.
  f.setNetwork('none'); await flush();
  f.handlers.get('updateFile')({ file: f.file(11, false, 100) });
  f.setNetwork('wifi'); await flush();
  assert.equal(f.calls.filter(c => c === 'downloadFile').length, 2, 'returning online re-arms downloadFile');
  // Simulate TDLib stopping transfer and the rearm failing once.
  failDownload = true;
  f.handlers.get('updateFile')({ file: f.file(11, false, 100) });
  f.runTimers(); await flush();
  assert.equal(f.calls.filter(c => c === 'downloadFile').length, 3);
  // Recover network and explicitly re-trigger via registerMediaCache (or reconnect).
  failDownload = false;
  await f.service.registerMediaCache({}, f.record);
  assert.equal(f.calls.filter(c => c === 'downloadFile').length, 4, 'explicit re-request restarts stalled cache');
  // Streaming suppresses rearm fighting and resumes full download after streaming closes.
  f.service.beginVideoStreaming(11);
  f.handlers.get('updateFile')({ file: f.file(11, false, 200) });
  f.runTimers(); await flush();
  assert.equal(f.calls.filter(c => c === 'downloadFile').length, 4, 'active stream prevents background rearm fight');
  f.service.endVideoStreaming(11); await flush();
  assert.equal(f.calls.filter(c => c === 'downloadFile').length, 5, 'closing stream immediately re-arms background cache');
  // TDLib connectionStateReady restarts a stalled task even without OS network change.
  f.handlers.get('updateFile')({ file: f.file(11, false, 200) });
  f.handlers.get('updateConnectionState')({ state: { '@type': 'connectionStateReady' } });
  await flush();
  assert.equal(f.calls.filter(c => c === 'downloadFile').length, 6, 'TDLib reconnect re-arms stalled cache');
}
// Expired file reference (400) refreshes source message and retries with fresh file_id.
{
  let stale = true;
  const f = serviceFixture(new Map(), false, 'wifi', req => {
    if (req['@type'] === 'downloadFile' && req.file_id === 11 && stale) {
      stale = false;
      return Promise.reject(Object.assign(new Error('FILE_REFERENCE_EXPIRED'), { code: 400 }));
    }
    if (req['@type'] === 'getMessage') {
      return { content: { '@type': 'messageVideo', video: { video: { '@type': 'file', id: 22 } } } };
    }
  });
  await f.service.registerMediaCache({}, f.record);
  assert.deepEqual(f.sentReqs.map(r => [r['@type'], r.file_id ?? r.message_id]), [
    ['downloadFile', 11],
    ['getMessage', 91],
    ['downloadFile', 22]
  ]);
  assert.equal(f.service.isBackgroundCaching(22), true);
  assert.equal(f.service.isBackgroundCaching(11), false);
}
console.log('PASS: photo, mounted video quality, paired channel provenance, background completion, interruption recovery and account ownership.');
