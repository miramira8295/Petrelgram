// Drive the real carrier host through TDLib updates, ArkWeb callbacks and its published WebView list.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const file = 'entry/src/main/ets/services/WebProxyHost.ets';
const compiled = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
  compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
}).outputText;
const ready = JSON.stringify({ t: 'petrel-shim-ready', v: 1 });
const close = JSON.stringify({ t: 'close' });
const documentUrl = 'https://relay.invalid/doc';
const settle = () => new Promise(resolve => setImmediate(resolve));

function fixture({ attachController = true } = {}) {
  const updates = new Map(), timers = new Map(), storage = new Map();
  const requests = [], frames = [];
  let timerId = 0, now = 1000, stops = 0, nextExecution;
  const sdk = {
    webview: { WebviewController: { initializeWebEngine() {}, prepareForPageLoad() {} } },
    systemDateTime: { getUptime: () => now, TimeType: { STARTUP: 0 } },
    KEY_CURRENT_NETWORK_TYPE: 'networkType', logI() {}, logW() {}
  };
  const env = {
    exports: {}, require: () => sdk, Date: { now: () => now },
    AppStorage: { get: key => storage.get(key), setOrCreate: (key, list) => storage.set(key, list) },
    setTimeout(fn, ms) { timers.set(++timerId, { at: now + ms, fn }); return timerId; },
    clearTimeout(id) { timers.delete(id); }
  };
  vm.runInNewContext(compiled, env, { filename: file });
  const { webProxyCarrierManager: host, KEY_WEB_PROXY_CARRIERS: key } = env.exports;
  const client = {
    onUpdate(type, fn) { updates.set(type, fn); return () => updates.delete(type); },
    async send(req) { requests.push(req); return {}; }
  };
  const page = vm.createContext({ window: {
    __petrelTdWebProxyDeliver(kind, payload) { frames.push([kind, payload]); },
    __petrelTdWebProxyStop() { stops++; }
  } });
  const controller = { runJavaScript(script) {
    const execute = () => String(vm.runInContext(script, page));
    const override = nextExecution;
    nextExecution = undefined;
    return override ? override(execute) : Promise.resolve(execute());
  } };
  const update = (kind, data) => updates.get('updateWebProxyCarrier' + kind)(data);
  function open() {
    update('Opened', { carrier: { id: 1, url: documentUrl, origin: 'https://relay.invalid' } });
    if (attachController) host.attachController(1, controller);
  }
  host.attach(client);
  open();
  return {
    host, client, frames, open, views: () => storage.get(key), stops: () => stops,
    attach: (next = controller) => host.attachController(1, next),
    begin: (url = documentUrl) => host.onPageBegin(1, url),
    up: (kind, data) => host.onPageMessage(1, kind, data), ready: () => host.onPageMessage(1, 'text', ready),
    down: data => update('Data', { carrier_id: 1, data }), close: () => update('Closed', { carrier_id: 1 }),
    error: () => host.onPageError(1, 'load_failed', 'fixture'),
    reported: () => requests.filter(r => r['@type'] === 'reportWebProxyCarrierError'),
    sent: () => requests.filter(r => r['@type'] === 'processWebProxyCarrierMessage'),
    nextExecution(fn) { nextExecution = fn; },
    advance(ms) {
      now += ms;
      for (const [id, timer] of timers) {
        if (timer.at <= now) { timers.delete(id); timer.fn(); }
      }
    }
  };
}

test('shim ready drains buffered frames in order and only real page messages reach TDLib', async () => {
  const f = fixture();
  f.down('AQ==');
  f.begin();
  f.down('Ag==');
  assert.deepEqual(f.frames, []);
  f.ready();
  f.up('text', 'hello');
  f.up('binary', 'Aw==');
  await settle();
  assert.deepEqual(f.frames, [['binary', 'AQ=='], ['binary', 'Ag==']]);
  assert.deepEqual(f.sent().map(r => [r.carrier_id, r.message['@type'], r.message.text ?? r.message.data]), [
    [1, 'webProxyCarrierMessageText', 'hello'], [1, 'webProxyCarrierMessageBinary', 'Aw==']
  ]);
  assert.equal(f.reported().length, 0);
});

for (const startsBlank of [true, false]) {
  test('a late first document begin preserves ready and in-flight delivery, initial blank=' + startsBlank, async () => {
    const f = fixture();
    if (startsBlank) f.begin('about:blank');
    f.down('AQ==');
    f.ready();
    f.begin();
    f.down('Ag==');
    await settle();
    assert.deepEqual(f.frames, [['binary', 'AQ=='], ['binary', 'Ag==']]);
    assert.equal(f.reported().length, 0);
  });
}

for (const nextUrl of [documentUrl, 'about:blank']) {
  test('navigation from a live document to ' + nextUrl + ' terminates the carrier once', () => {
    const f = fixture();
    f.begin();
    f.ready();
    f.begin(nextUrl);
    f.begin(nextUrl);
    f.down('AQ==');
    f.ready();
    assert.deepEqual(f.reported().map(r => [r.error['@type'], r.error.message]), [
      ['webProxyCarrierErrorLoadFailed', 'page reloaded']
    ]);
    assert.deepEqual(f.frames, []);
  });
}

test('repeated attachment preserves the in-flight frame, replacing the controller stops the old document', async () => {
  const f = fixture();
  let finish;
  f.ready();
  f.nextExecution(execute => {
    const result = execute();
    return new Promise(resolve => { finish = () => resolve(result); });
  });
  f.down('AQ==');
  f.down('Ag==');
  f.attach();
  assert.deepEqual(f.frames, [['binary', 'AQ==']]);
  const replacementCalls = [];
  f.attach({ async runJavaScript(script) { replacementCalls.push(script); return 'true'; } });
  finish();
  await settle();
  assert.deepEqual(f.reported().map(r => r.error['@type']), ['webProxyCarrierErrorLoadFailed']);
  assert.deepEqual(f.frames, [['binary', 'AQ==']]);
  assert.deepEqual(replacementCalls, []);
});

for (const completion of ['success', 'false', 'rejection']) {
  test('terminal error discards the queue and ignores late callbacks after JS ' + completion, async () => {
    const f = fixture();
    let finish;
    f.ready();
    f.nextExecution(execute => {
      const result = execute();
      return new Promise((resolve, reject) => {
        finish = () => completion === 'rejection' ? reject(new Error('old controller')) :
          resolve(completion === 'success' ? result : 'false');
      });
    });
    f.down('AQ==');
    f.down('Ag==');
    f.error();
    f.error();
    f.host.onPageEnd(1);
    f.begin();
    f.down('Aw==');
    f.ready();
    f.up('text', 'late');
    f.up('binary', 'BA==');
    finish();
    await settle();
    f.ready();
    assert.deepEqual({ sent: f.sent().length, frames: f.frames, stops: f.stops() },
      { sent: 0, frames: [['binary', 'AQ==']], stops: 1 });
    assert.deepEqual(f.reported().map(r => [r.carrier_id, r.error['@type']]), [[1, 'webProxyCarrierErrorLoadFailed']]);
  });
}

for (const failure of ['false', 'rejection', 'throw']) {
  test('a live JS ' + failure + ' reports one failure and stops further delivery', async () => {
    const f = fixture();
    f.ready();
    f.nextExecution(() => {
      if (failure === 'false') return Promise.resolve('false');
      if (failure === 'rejection') return Promise.reject(new Error('controller lost'));
      throw new Error('controller threw');
    });
    f.down('AQ==');
    await settle();
    f.ready();
    f.down('Ag==');
    f.up('text', 'late');
    assert.deepEqual(f.reported().map(r => r.error['@type']), ['webProxyCarrierErrorLoadFailed']);
    assert.equal(f.sent().length, 0);
    assert.deepEqual(f.frames, []);
  });
}

for (const phase of ['ready', 'failed', 'before ready']) {
  test('a document that sent a message gets one close and 200 ms grace when ' + phase, () => {
    const f = fixture();
    if (phase !== 'before ready') f.ready();
    f.up('binary', 'AQ==');
    if (phase === 'failed') f.error();
    f.close();
    f.advance(100);
    f.close();
    f.ready();
    f.down('Ag==');
    f.up('text', 'late');
    f.advance(99);
    assert.deepEqual({ views: f.views().length, frames: f.frames }, { views: 1, frames: [['text', close]] });
    assert.equal(f.sent().length, 1);
    f.advance(1);
    assert.equal(f.views().length, 0);
  });
}

for (const attaches of [true, false]) {
  test('page sent before controller attachment: ' + (attaches ? 'late attach closes once' : 'grace expires'), () => {
    const f = fixture({ attachController: false });
    f.up('text', 'early');
    f.close();
    f.advance(100);
    assert.equal(f.views().length, 1);
    if (attaches) { f.attach(); f.attach(); }
    f.close();
    f.advance(99);
    assert.deepEqual(f.frames, attaches ? [['text', close]] : []);
    assert.equal(f.views().length, 1);
    f.advance(1);
    assert.equal(f.views().length, 0);
    f.attach();
    assert.deepEqual(f.frames, attaches ? [['text', close]] : []);
  });
}

test('ready alone does not count as an upstream message and the unused view is removed immediately', () => {
  const unused = fixture();
  unused.ready();
  unused.close();
  assert.equal(unused.views().length, 0);
  assert.deepEqual(unused.frames, []);
});

test('the grace period never writes to an unmounted controller', () => {
  const unmounted = fixture();
  unmounted.up('text', 'hi');
  unmounted.host.detachController(1);
  unmounted.close();
  unmounted.attach();
  unmounted.advance(199);
  assert.equal(unmounted.views().length, 1);
  unmounted.advance(1);
  assert.equal(unmounted.views().length, 0);
  assert.deepEqual(unmounted.frames, []);
});

test('reopening the same TDLib id invalidates old view callbacks and cancels its disposal timer', () => {
  const f = fixture();
  const old = f.views()[0];
  assert.equal(f.host.currentCarrierId(old), 1);
  f.ready();
  f.up('text', 'hi');
  f.close();
  f.open();
  const current = f.views()[0];
  assert.equal(f.host.currentCarrierId(old), 0);
  assert.equal(f.host.currentCarrierId(current), 1);
  f.up('text', 'new');
  f.host.onPageError(f.host.currentCarrierId(old), 'terminated');
  f.advance(200);
  assert.equal(f.views()[0], current);
  assert.equal(f.reported().length, 0);
  f.host.detach(f.client);
  assert.equal(f.host.currentCarrierId(current), 0);
});
