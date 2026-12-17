// Exercise compiled downloadCenterThumbStore + DownloadApi.extractDownloadThumb
// under controlled TDLib transports and account switches.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const built = 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug/entry/src/main/ets/';
const modules = [
  'util/recentValues',
  'util/mediaThumbChannel',
  'util/downloadPriority',
  'store/DownloadApi',
  'util/downloadCenterThumbStore'
];
const code = ts.transpileModule(
  modules.map(file => fs.readFileSync(built + file + '.ts', 'utf8')
    .replace(/^import\b.*;\r?$/gm, '').replace(/^export /gm, '')).join('\n') + `
globalThis.DownloadCenterThumbLoader = DownloadCenterThumbLoader;
globalThis.extractDownloadThumb = extractDownloadThumb;
globalThis.publishThumbPath = publishThumbPath;
globalThis.thumbPathFor = thumbPathFor;
globalThis.requestThumbFile = requestThumbFile;
globalThis.isThumbFileFailed = isThumbFileFailed;
globalThis.subscribeThumbFileFailed = subscribeThumbFileFailed;
globalThis.cachedMessageThumb = cachedMessageThumb;
globalThis.subscribeMessageThumb = subscribeMessageThumb;
globalThis.requestMessageThumb = requestMessageThumb;
`,
  { compilerOptions: { target: ts.ScriptTarget.ES2020 } }
).outputText;

const tick = () => new Promise(resolve => setImmediate(resolve));

function deferred() {
  let resolve, reject;
  const promise = new Promise((res, rej) => { resolve = res; reject = rej; });
  return { promise, resolve, reject };
}

function createHarness() {
  const timers = new Map();
  let nextTimer = 0;
  let currentClient = null;
  const warnings = [];
  const ctx = vm.createContext({
    getTdClient: () => currentClient,
    str: k => k,
    formatPreview: () => '',
    logW: msg => warnings.push(msg),
    setTimeout(cb) { const id = ++nextTimer; timers.set(id, cb); return id; },
    clearTimeout(id) { timers.delete(id); }
  });
  vm.runInContext(code, ctx);

  function makeClient() {
    const calls = [];
    const handlers = new Map();
    const responses = new Map();
    const client = {
      calls,
      handlers,
      send(req) {
        calls.push(req);
        const key = `${req['@type']}:${req.file_id ?? req.message_id ?? ''}`;
        const custom = responses.get(key);
        if (custom) return custom(req);
        return Promise.resolve({});
      },
      onUpdate(type, cb) {
        if (!handlers.has(type)) handlers.set(type, new Set());
        handlers.get(type).add(cb);
        return () => handlers.get(type)?.delete(cb);
      },
      setHandler(type, id, fn) { responses.set(`${type}:${id}`, fn); },
      emitUpdate(type, payload) {
        for (const cb of (handlers.get(type) ?? [])) cb(payload);
      }
    };
    return client;
  }

  function switchClient() {
    currentClient = makeClient();
    return currentClient;
  }

  switchClient();
  return { ctx, warnings, switchClient, currentClient: () => currentClient };
}

// 1. Channel hit avoids RPC; already-local getFile skips downloadFile; remote getFile uses priority 16 + updateFile; 404 marks failed.
{
  const h = createHarness();
  const c = h.currentClient();
  const loader = new h.ctx.DownloadCenterThumbLoader();

  // Channel hit: zero RPCs.
  h.ctx.publishThumbPath(10, '/cached/10.jpg');
  loader.requestThumbFile(10);
  await tick();
  assert.equal(c.calls.length, 0);

  // Local getFile hit: zero downloadFile.
  c.setHandler('getFile', 11, () => Promise.resolve({
    id: 11, local: { is_downloading_completed: true, path: '/local/11.jpg' }
  }));
  loader.requestThumbFile(11);
  await tick();
  assert.equal(h.ctx.thumbPathFor(11), '/local/11.jpg');
  assert.equal(c.calls.filter(r => r['@type'] === 'downloadFile').length, 0);

  // Incomplete getFile -> downloadFile(priority=16) -> updateFile completion.
  c.setHandler('getFile', 12, () => Promise.resolve({
    id: 12, local: { is_downloading_completed: false, path: '' }
  }));
  c.setHandler('downloadFile', 12, req => {
    assert.equal(req.priority, 16);
    return Promise.resolve({ id: 12, local: { is_downloading_completed: false, is_downloading_active: true, path: '' } });
  });
  loader.requestThumbFile(12);
  await tick();
  assert.equal(h.ctx.thumbPathFor(12), '');
  c.emitUpdate('updateFile', {
    file: { id: 12, local: { is_downloading_completed: true, is_downloading_active: false, path: '/dl/12.jpg' } }
  });
  assert.equal(h.ctx.thumbPathFor(12), '/dl/12.jpg');

  // Missing file (404): marks failed and notifies subscriber without warning spam.
  const failedIds = [];
  loader.subscribeThumbFileFailed(13, id => failedIds.push(id));
  c.setHandler('getFile', 13, () => Promise.reject(Object.assign(new Error('Not Found'), { code: 404 })));
  loader.requestThumbFile(13);
  await tick();
  assert.equal(loader.isThumbFileFailed(13), true);
  assert.deepEqual(Array.from(failedIds), [13]);
  const callsBeforeSecond = c.calls.length;
  loader.requestThumbFile(13);
  await tick();
  assert.equal(c.calls.length, callsBeforeSecond);
  assert.deepEqual(Array.from(failedIds), [13, 13]);
  assert.equal(h.warnings.length, 0);
}

// 2. Bounded file concurrency (max 4 concurrent workers).
{
  const h = createHarness();
  const c = h.currentClient();
  const loader = new h.ctx.DownloadCenterThumbLoader();
  const pending = new Map();
  for (let id = 20; id <= 25; id++) {
    const d = deferred();
    pending.set(id, d);
    c.setHandler('getFile', id, () => d.promise);
    loader.requestThumbFile(id);
  }
  await tick();
  assert.deepEqual(c.calls.map(r => r.file_id), [20, 21, 22, 23]);
  pending.get(20).resolve({ id: 20, local: { is_downloading_completed: true, path: '/p/20.jpg' } });
  await tick();
  assert.deepEqual(c.calls.map(r => r.file_id), [20, 21, 22, 23, 24]);
  for (let id = 21; id <= 25; id++) {
    pending.get(id).resolve({ id, local: { is_downloading_completed: true, path: `/p/${id}.jpg` } });
  }
  await tick();
  assert.equal(h.ctx.thumbPathFor(25), '/p/25.jpg');
}

// 3. requestMessageThumb: extracts, caches/deduplicates, chains requestThumbFile, caches negative error, isolates account switch.
{
  const h = createHarness();
  const c1 = h.currentClient();
  const loader = new h.ctx.DownloadCenterThumbLoader();
  const events = [];
  loader.subscribeMessageThumb(-5, 100, 500, info => events.push({
    thumbFileId: info.thumbFileId, thumbPath: info.thumbPath, miniThumb: info.miniThumb
  }));
  c1.setHandler('getMessage', 100, () => Promise.resolve({
    id: 100,
    chat_id: -5,
    content: {
      '@type': 'messageVideo',
      video: {
        minithumbnail: { data: 'M100' },
        thumbnail: { file: { id: 601, local: { is_downloading_completed: false, path: '' } } }
      }
    }
  }));
  c1.setHandler('getFile', 601, () => Promise.resolve({
    id: 601, local: { is_downloading_completed: true, path: '/msg/601.jpg' }
  }));

  loader.requestMessageThumb(-5, 100, 500);
  loader.requestMessageThumb(-5, 100, 500);
  await tick();
  await tick();

  assert.equal(c1.calls.filter(r => r['@type'] === 'getMessage').length, 1);
  assert.equal(events.length, 1);
  assert.equal(events[0].thumbFileId, 601);
  assert.equal(events[0].miniThumb, 'data:image/jpeg;base64,M100');
  assert.equal(h.ctx.thumbPathFor(601), '/msg/601.jpg');
  assert.equal(loader.cachedMessageThumb(-5, 100, 500).thumbPath, '/msg/601.jpg');

  // getMessage failure caches empty result without throwing or retrying endlessly.
  c1.setHandler('getMessage', 101, () => Promise.reject(new Error('MESSAGE_NOT_FOUND')));
  loader.requestMessageThumb(-5, 101, 501);
  await tick();
  assert.equal(loader.cachedMessageThumb(-5, 101, 501).thumbFileId, 0);
  loader.requestMessageThumb(-5, 101, 501);
  await tick();
  assert.equal(c1.calls.filter(r => r['@type'] === 'getMessage' && r.message_id === 101).length, 1);

  // Account switch: stale in-flight reply from c1 must not leak into c2 cache or channel.
  const staleMsg = deferred();
  c1.setHandler('getMessage', 102, () => staleMsg.promise);
  loader.requestMessageThumb(-5, 102, 502);
  await tick();

  const c2 = h.switchClient();
  assert.equal(loader.cachedMessageThumb(-5, 100, 500), undefined);
  staleMsg.resolve({
    id: 102, chat_id: -5,
    content: { '@type': 'messagePhoto', photo: { sizes: [{ width: 320, height: 240, photo: { id: 602, local: { is_downloading_completed: true, path: '/stale/602.jpg' } } }] } }
  });
  await tick();
  assert.equal(loader.cachedMessageThumb(-5, 102, 502), undefined);
  assert.equal(h.ctx.thumbPathFor(602), '');
  assert.equal(c2.calls.length, 0);
}

console.log('PASS: download center thumbnail extraction, lazy file fetch, message backfill, concurrency cap and account isolation.');
