import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const view = ts.createSourceFile('WebProxyCarrierView.ts',
  readFileSync('entry/src/main/ets/pages/common/WebProxyCarrierView.ets', 'utf8'), ts.ScriptTarget.Latest, true);
const builder = view.statements.find(node => ts.isFunctionDeclaration(node) && node.name?.text === 'buildCarrierShimScript');
assert.ok(builder);
const compiled = ts.transpileModule(builder.getText(view), { compilerOptions: { target: ts.ScriptTarget.ES2020 } });
const buildScript = vm.runInNewContext(compiled.outputText + '\nbuildCarrierShimScript');
const origin = 'https://relay.invalid';
const closeMessage = '{"t":"close"}';

function openPage({ pageOrigin = origin, isTop = true } = {}) {
  const sent = [];
  const timers = [];
  const page = vm.createContext({
    location: { origin: pageOrigin }, atob, btoa, setTimeout: fn => timers.push(fn),
    __petrelTdWebProxy: { post: (kind, data) => sent.push([kind, data]) }
  });
  page.window = page;
  page.top = isTop ? page : {};
  vm.runInContext(buildScript(origin, 'TelegramWebProxy'), page);
  for (const fn of timers) { fn(); }
  return {
    page, sent, bridge: page.TelegramWebProxy,
    sendByte: value => page.__petrelTdWebProxyDeliver('binary', Buffer.from([value]).toString('base64')),
    close: () => page.__petrelTdWebProxyDeliver('text', closeMessage)
  };
}

test('healthy shim preserves binary FIFO and the ready handshake', () => {
  const { bridge, sent, sendByte } = openPage();
  assert.deepEqual(sent.map(([, data]) => JSON.parse(data).t), ['petrel-shim-ready']);
  const received = [];
  sendByte(1);
  sendByte(2);
  bridge.onmessage = event => received.push(new Uint8Array(event.data)[0]);
  sendByte(3);
  assert.deepEqual(received, [1, 2, 3]);
  bridge.postMessage('connected');
  assert.deepEqual(sent.at(-1), ['text', 'connected']);
});

test('only the expected top-level origin receives the shim', () => {
  for (const options of [{ isTop: false }, { pageOrigin: 'https://other.invalid' }]) {
    const { bridge, sent } = openPage(options);
    assert.equal(bridge, undefined);
    assert.deepEqual(sent, []);
  }
});

test('close at full capacity supersedes queued data and reaches a late listener exactly once', () => {
  const { bridge, sent, sendByte, close } = openPage();
  for (let i = 0; i < 128; i++) { sendByte(i); }
  close();
  sendByte(1);
  close();
  const received = [];
  bridge.onmessage = event => received.push(event.data);
  bridge.postMessage('late');
  assert.deepEqual(received, [closeMessage]);
  assert.equal(sent.length, 1);
});

for (const limit of ['frames', 'bytes']) {
  test(`shim ${limit} overflow discards pending data, reports once, and still accepts close`, () => {
    const { page, bridge, sent, sendByte, close } = openPage();
    if (limit === 'frames') {
      for (let i = 0; i <= 128; i++) { sendByte(i); }
    } else {
      page.__petrelTdWebProxyDeliver('binary', Buffer.alloc(4 * 1024 * 1024).toString('base64'));
      sendByte(1);
    }
    assert.equal(sendByte(2), false);
    const received = [];
    bridge.onmessage = event => received.push(event.data);
    bridge.postMessage('late');
    close();
    close();
    assert.deepEqual(received, [closeMessage]);
    assert.deepEqual(sent.map(([, data]) => JSON.parse(data).t), ['petrel-shim-ready', 'petrel-shim-pending-overflow']);
  });
}

test('host stop clears the shim queue and preserves a pending close across repeated stops', () => {
  const { page, bridge, sendByte, close } = openPage();
  sendByte(1);
  page.__petrelTdWebProxyStop();
  assert.equal(sendByte(2), false);
  close();
  page.__petrelTdWebProxyStop();
  const received = [];
  bridge.onmessage = event => received.push(event.data);
  assert.deepEqual(received, [closeMessage]);
});
