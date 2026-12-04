import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const path = 'entry/src/main/ets/services/HeadlessSync.ets';
const source = fs.readFileSync(path, 'utf8').replace(/^import .*;$/gm, '').replace(/\bexport /g, '');
const js = ts.transpileModule(source, { compilerOptions: { target: ts.ScriptTarget.ES2022 } }).outputText;

function scenario(ready = false, deferDrain = false) {
  const timers = new Map();
  let id = 0, unsubscribed = 0, releaseDrain = null;
  const requests = [], events = [];
  const appContext = { tag: 'app-ctx' };
  const abilityContext = { tag: 'ext-ctx', getApplicationContext: () => appContext };
  const client = { send: async request => { events.push(`send:${request['@type']}`); requests.push(request['@type']); } };
  const runtime = { client, auth: { onStageChange(cb) {
    cb(ready ? 'ready' : 'init');
    return () => { unsubscribed++; };
  } } };
  const ctx = vm.createContext({
    AppStorage: { setOrCreate(k, v) { events.push(`storage:${k}=${v}`); } },
    AuthStage: { Ready: 'ready' },
    ensureStringsFromContext(arg) {
      assert.equal(arg, appContext);
      events.push('strings');
    },
    initHeadlessSettings(arg) {
      assert.equal(arg, abilityContext);
      events.push('settings');
    },
    initTdKit(arg, headless) {
      assert.equal(arg, abilityContext);
      assert.equal(headless, true);
      events.push('tdkit:headless');
    },
    flushPendingNotifications(timeoutMs) {
      events.push(`drain:${timeoutMs}`);
      if (!deferDrain) { return Promise.resolve(); }
      return new Promise(resolve => { releaseDrain = resolve; });
    },
    getTdClient: () => runtime.client, getAuthService: () => runtime.auth,
    logI() {}, logE() {},
    setTimeout(fn, wait) { timers.set(++id, { fn, wait }); return id; },
    clearTimeout(timer) { timers.delete(timer); }
  });
  vm.runInContext(js, ctx);
  return { runtime, requests, events, run: () => ctx.runHeadlessSync(abilityContext), timers,
    releaseDrain: () => releaseDrain?.(),
    get unsubscribed() { return unsubscribed; },
    tick() {
      assert.equal(timers.size, 1);
      const [key, timer] = [...timers][0];
      timers.delete(key);
      timer.fn();
      return timer.wait;
    } };
}

for (const ready of [false, true]) {
  for (const state of ['original', 'closed', 'replaced']) {
    const s = scenario(ready), pending = s.run(), nextRequests = [];
    assert.deepEqual(s.events, ['storage:appIsForeground=false', 'strings', 'settings', 'tdkit:headless']);
    if (state === 'closed') s.runtime.client = undefined;
    if (state === 'replaced') s.runtime.client = { send: async req => nextRequests.push(req['@type']) };
    assert.equal(s.tick(), ready ? 15000 : 20000);
    await pending;
    assert.equal(s.unsubscribed, 1);
    assert.deepEqual(s.requests, state === 'original' ? ['close'] : []);
    assert.deepEqual(nextRequests, []);
  }
}

// Close must wait for pending notification drain before sending TDLib close.
{
  const s = scenario(true, true);
  let finished = false;
  const pending = s.run().then(() => { finished = true; });
  assert.equal(s.tick(), 15000);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(finished, false);
  assert.deepEqual(s.requests, []);
  assert.equal(s.events.at(-1), 'drain:5000');
  s.releaseDrain();
  await pending;
  assert.equal(finished, true);
  assert.deepEqual(s.requests, ['close']);
  assert.deepEqual(s.events.slice(-2), ['drain:5000', 'send:close']);
}

for (const field of ['client', 'auth']) {
  const s = scenario();
  s.runtime[field] = undefined;
  await s.run();
  assert.deepEqual(s.events, ['storage:appIsForeground=false', 'strings', 'settings', 'tdkit:headless']);
  assert.equal(s.timers.size, 0);
  assert.deepEqual(s.requests, []);
}
console.log('PASS: headless sync initializes strings/settings before headless TDLib, drains notification queue before close, and cleans listeners');
