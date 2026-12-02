import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const path = 'entry/src/main/ets/services/HeadlessSync.ets';
const source = fs.readFileSync(path, 'utf8').replace(/^import .*;$/gm, '').replace(/\bexport /g, '');
const js = ts.transpileModule(source, { compilerOptions: { target: ts.ScriptTarget.ES2022 } }).outputText;

function scenario(ready = false) {
  const timers = new Map();
  let id = 0, unsubscribed = 0;
  const requests = [];
  const client = { send: async request => { requests.push(request['@type']); } };
  const runtime = { client, auth: { onStageChange(cb) {
    cb(ready ? 'ready' : 'init');
    return () => { unsubscribed++; };
  } } };
  const ctx = vm.createContext({ AppStorage: { setOrCreate() {} }, AuthStage: { Ready: 'ready' },
    initTdKit() {}, getTdClient: () => runtime.client, getAuthService: () => runtime.auth,
    logI() {}, logE() {},
    setTimeout(fn, wait) { timers.set(++id, { fn, wait }); return id; },
    clearTimeout(timer) { timers.delete(timer); }
  });
  vm.runInContext(js, ctx);
  return { runtime, requests, run: () => ctx.runHeadlessSync({}), timers,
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
    if (state === 'closed') s.runtime.client = undefined;
    if (state === 'replaced') s.runtime.client = { send: async req => nextRequests.push(req['@type']) };
    assert.equal(s.tick(), ready ? 15000 : 20000);
    await pending;
    assert.equal(s.unsubscribed, 1);
    assert.deepEqual(s.requests, state === 'original' ? ['close'] : []);
    assert.deepEqual(nextRequests, []);
  }
}

for (const field of ['client', 'auth']) {
  const s = scenario();
  s.runtime[field] = undefined;
  await s.run();
  assert.equal(s.timers.size, 0);
  assert.deepEqual(s.requests, []);
}
console.log('PASS: headless timeout and collection close only the owning runtime, handle missing services and remove listeners');
