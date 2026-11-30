import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const requests = [];
const dialogs = [];
const toasts = [];
const opened = [];
let now = 0;
const ctx = vm.createContext({
  Date: { now: () => now },
  AppStorage: { get: () => undefined, setOrCreate() {} },
  mirrorChatEnvKey() {}, str: key => key, $r: key => key, logE() {},
  showToast: message => toasts.push(message),
  openWebUrl: (_context, url) => opened.push(url),
  KEY_EXTERNAL_LINK_ACTION: 'policy',
  getTdClient: () => ({
    send: request => new Promise((resolve, reject) => requests.push({ request, resolve, reject }))
  }),
  showDialog: options => new Promise((resolve, reject) => dialogs.push({ options, resolve, reject }))
});
for (const path of ['util/linkNav', 'util/linkTapGuard', 'util/messageLinkAction', 'util/externalLinkPolicy',
  'util/openTelegramLink', 'pages/chat/ChatMessageActionCoordinator']) {
  const source = fs.readFileSync(`entry/src/main/ets/${path}.ets`, 'utf8')
    .replace(/^import\s[\s\S]*?;\r?\n/gm, '').replace(/@(ObservedV2|Trace)\s*/g, '').replace(/\bexport /g, '');
  vm.runInContext(ts.transpileModule(source, {
    compilerOptions: { target: ts.ScriptTarget.ES2020 }
  }).outputText, ctx, { filename: path });
}

const coordinator = vm.runInContext('new ChatMessageActionCoordinator()', ctx);
coordinator.bind({ context: () => ({}) });
const url = 'https://t.me/addstickers/Cats';
const external = 'https://example.org';
const set = { id: 42, title: 'Cats', stickers: [] };
const flush = () => new Promise(resolve => setImmediate(resolve));
function request(type) {
  const next = requests.shift();
  assert.equal(next?.request['@type'], type);
  return next;
}
function tapPack() {
  coordinator.onLinkTap(url);
  return request('searchStickerSet');
}

for (const dismissal of ['close', 'back', 'install']) {
  tapPack().resolve(set);
  coordinator.onLinkTap(external);
  assert.equal(opened.length, 0, 'lookup in flight still debounces other links');
  await flush();
  assert.equal(ctx.linkNavBusyUrl(), '');
  const dialog = dialogs.shift();
  if (dismissal === 'back') { dialog.reject(new Error('dismissed')); }
  else { dialog.resolve({ index: dismissal === 'install' ? 1 : 0 }); }
  await flush();
  coordinator.onLinkTap(external);
  assert.deepEqual(opened.splice(0), [external], dismissal);
  if (dismissal === 'install') {
    const change = request('changeStickerSet');
    assert.equal(change.request.set_id, 42);
    change.resolve({});
    await flush();
  }
}
tapPack().reject(new Error('missing'));
await flush();
assert.equal(ctx.linkNavBusyUrl(), '');
assert.equal(toasts.at(-1), 'sticker_link_invalid');

for (const oldResult of ['success', 'failure']) {
  const old = tapPack();
  now += 10000;
  const retry = tapPack();
  const toastCount = toasts.length;
  if (oldResult === 'success') { old.resolve(set); } else { old.reject(new Error('late')); }
  await flush();
  assert.equal(ctx.linkNavBusyUrl(), url);
  assert.equal(dialogs.length, 0);
  assert.equal(toasts.length, toastCount);
  retry.resolve(set);
  await flush();
  dialogs.shift().resolve({ index: 0 });
}

// Profile/QR lookups of the same URL do not own the chat tap.
const chatLookup = tapPack();
ctx.openTelegramLink({}, url);
request('searchStickerSet').resolve(set);
await flush();
assert.equal(ctx.linkNavBusyUrl(), url);
dialogs.shift().resolve({ index: 0 });
ctx.endLinkNav(); // Page hidden before the pending chat response.
chatLookup.resolve(set);
await flush();
assert.equal(dialogs.length, 0);

// If only TDLib recognizes the URL, ownership must survive classification.
coordinator.onLinkTap('tg://resolve?domain=Catalog');
request('getInternalLinkType').resolve({ '@type': 'internalLinkTypeStickerSet', sticker_set_name: 'Cats' });
await flush();
request('searchStickerSet').resolve(set);
await flush();
assert.equal(ctx.linkNavBusyUrl(), '');
dialogs.shift().resolve({ index: 0 });
assert.equal(requests.length, 0);
console.log('PASS: sticker link lookup, dismissal, installation, same-URL retry, page exit and independent entry points');
