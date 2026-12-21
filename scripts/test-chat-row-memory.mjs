import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const read = path => readFileSync(new URL('../' + path, import.meta.url), 'utf8');
const src = 'entry/src/main/ets/';
const channel = read(src + 'util/messageRowPresentationChannel.ets');
const js = ts.transpileModule(channel.replace(/^import [^;]+;$/gm, '').replace(/\bexport /g, ''), {
  compilerOptions: { target: ts.ScriptTarget.ES2020 }
}).outputText;

const context = vm.createContext({ drawnStageMetrics: { rowChanged() {} },
  DrawnRowChangeSource: { Presentation: 1 } });
const Channel = vm.runInContext(js + '\nMessageRowPresentations', context);

test('pages with the same message and row IDs have independent snapshots and listeners', () => {
  const first = new Channel();
  const second = new Channel();
  const group = label => ({ key: 'row', head: { id: 12, rowId: 7, translatedText: label }, photoPaths: [], photoFailed: [] });
  const a = group('first account'), b = group('second account'), updated = group('updated');
  first.publish([a]);
  second.publish([b]);
  const seen = [];
  const unsub = first.subscribe(7, () => assert.fail('received a closed-page callback'));
  const unsubLive = second.subscribe(7, value => seen.push(value));
  assert.equal(first.snapshot(7), a);
  assert.equal(second.snapshot(7), b);
  first.close();
  first.publish([updated]);
  first.subscribe(7, () => assert.fail('subscribed after disposal'))();
  unsub();
  first.close();
  assert.equal(first.snapshot(7), null);
  assert.equal(second.snapshot(7), b);
  second.publish([updated]);
  assert.deepEqual(seen, [updated]);
  assert.equal(second.snapshot(7), updated);
  unsubLive();
  second.close();
});

test('closing six sequential pages releases every one of their 12288 cached album groups', () => {
  const closed = [];
  for (let chat = 1; chat <= 6; chat++) {
    const page = new Channel();
    const groups = Array.from({ length: 2048 }, (_, rowId) => ({ head: { rowId } }));
    page.publish(groups);
    assert.equal(page.snapshot(2047), groups[2047]);
    page.close();
    closed.push(page);
  }
  for (const page of closed) {
    for (let row = 0; row < 2048; row++) {
      assert.equal(page.snapshot(row), null);
    }
  }
});

test('the API 26 pool is hoisted above navigation with dual-path gating and deferred scope eviction', () => {
  const index = read(src + 'pages/Index.ets');
  assert.match(index, /if \(globalReusePoolAvailable\(\)\)\s*\{\s*MainScreenPoolHost\(\);?\s*\} else \{\s*MainScreen\(\)/);
  const host = read(src + 'pages/main/MainScreenPoolHost.ets');
  assert.match(host, /reusePool: 'shared',\s*poolAccepts: \[ReusableMessageBubble\],\s*freezeWhenInactive: false/);
  assert.match(host, /attachRootMessageReusePool\(pool, ReusableMessageBubble\)/);
  assert.match(host, /detachRootMessageReusePool\(this\.rootPool\)/);
  const entry = read(src + 'pages/chat/ChatPageEntry.ets');
  assert.doesNotMatch(entry, /struct ChatPagePoolHost/);
  assert.match(entry, /export function ChatPageBuilder\(\): void\s*\{\s*ChatPageChrome\(\);?\s*\}/);
  const page = read(src + 'pages/chat/ChatPage.ets');
  assert.match(page, /rowPresentations: this\.rowPresentations/);
  assert.match(page, /this\.sessionLifecycle\.dispose\(\);\s*this\.rowPresentations\.close\(\);\s*scheduleEvictMessageReuseScope\(this\.reusePageScope\)/);
});
