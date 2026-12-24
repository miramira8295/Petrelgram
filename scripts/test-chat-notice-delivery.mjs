// Replay the real notification service and publisher with controllable OS delays.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const ts = (await import(process.env.TYPESCRIPT_MODULE || 'typescript')).default;
const names = new Map();
function deferred() {
  let resolve;
  const promise = new Promise(r => { resolve = r; });
  return { promise, resolve };
}

let now = 1000, timerId = 0, publishGate, agentGate;
const timers = new Map(), tray = new Map(), sent = [], errors = [];
const tick = () => new Promise(resolve => setImmediate(resolve));
async function settle() {
  await tick();
  while (timers.size) {
    const [id, timer] = timers.entries().next().value;
    timers.delete(id);
    now = Math.max(now, timer.at);
    timer.fn();
    await tick();
  }
}
const sdk = {
  deviceInfo: { sdkApiVersion: 26 },
  notificationManager: {
    SlotType: { SOCIAL_COMMUNICATION: 1 }, ContentType: { NOTIFICATION_CONTENT_BASIC_TEXT: 1 },
    async getActiveNotifications() { return [...tray.values()]; },
    async getNotificationParameters(id, label) {
      const row = tray.get(label || ('legacy:' + id));
      if (!row) { throw { code: 1600007 }; }
      return { wantParameters: row.wantAgent.wants[0].parameters };
    },
    async publish(request) {
      const gate = publishGate;
      publishGate = undefined;
      if (gate) { await gate.promise; }
      const key = request.label || ('legacy:' + request.id);
      if (request.updateOnly && !tray.has(key)) { throw { code: 1600007 }; }
      request.extraInfo = { 'ohos.notificationManager.wantUri': request.wantAgent.wants[0].uri };
      tray.set(key, request);
      sent.push(request);
    },
    async cancel(id, label) {
      const key = label || ('legacy:' + id);
      if (tray.get(key)?.id !== id) { throw { code: 1600007 }; }
      tray.delete(key);
    },
    async cancelGroup(group) {
      for (const [label, row] of tray) {
        if (row.groupName === group) { tray.delete(label); }
      }
    }
  },
  wantAgent: {
    OperationType: { START_ABILITY: 1 }, WantAgentFlags: { UPDATE_PRESENT_FLAG: 1 },
    async getWantAgent(info) {
      const gate = agentGate;
      agentGate = undefined;
      if (gate) { await gate.promise; }
      return info;
    }
  },
  avatarPixelMap: () => undefined, logE: msg => errors.push(msg),
  formatPreview: message => message.content.text.text, str: key => key,
  scopeMuted: () => false, scopePreviewForKind: () => true
};
function load(name) {
  const ets = fs.readFileSync('entry/src/main/ets/' + name + '.ets', 'utf8');
  const js = ts.transpileModule(ets, { compilerOptions: {
    target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS
  } }).outputText;
  const sandbox = {
    exports: {}, require: key => names.get(key.split('/').at(-1)) || sdk,
    Date: { now: () => now }, AppStorage: { get: () => undefined },
    setTimeout(fn, ms) { timers.set(++timerId, { at: now + ms, fn }); return timerId; },
    clearTimeout(id) { timers.delete(id); }
  };
  vm.runInNewContext(js, sandbox, { filename: name });
  names.set(name.split('/').at(-1), sandbox.exports);
  return sandbox.exports;
}
load('util/notifyRate');
load('util/notificationText');
load('util/notificationPresence');
load('util/messageTopicScope');
load('util/notificationFilter');
load('util/inAppBannerSink');
load('store/ChatEntry');
load('store/ListKey');
const { NotificationService, AccountMessageNotices } = load('services/NotificationService');
const { SystemNotificationPublisher } = load('services/SystemNotificationPublisher');
const publisher = new SystemNotificationPublisher('test.app', 'EntryAbility');
function runtime(slot, inbox = new AccountMessageNotices()) {
  const callbacks = new Map();
  const client = { onUpdate(k, fn) { callbacks.set(k, fn); return () => callbacks.delete(k); } };
  const service = new NotificationService(client, { entryOf: () => undefined },
    publisher, () => false, slot, inbox);
  const content = text => ({ '@type': 'messageText', text: { text } });
  return {
    service,
    chat(chat, title, positions = [{ list: { '@type': 'chatListMain' }, order: '100' }]) {
      callbacks.get('updateNewChat')({ chat: { id: chat, title, positions } });
    },
    add(text, id, chat = 5) {
      callbacks.get('updateNewMessage')({ message: { chat_id: chat, id, content: content(text) } });
    },
    edit(text, id) { callbacks.get('updateMessageContent')({ chat_id: 5, message_id: id, new_content: content(text) }); },
    read() { callbacks.get('updateChatReadInbox')({ chat_id: 5, unread_count: 0 }); },
    remove(id, fromCache = false) {
      callbacks.get('updateDeleteMessages')({ chat_id: 5, message_ids: [id], from_cache: fromCache,
        is_permanent: !fromCache });
    },
    logout() {
      callbacks.get('updateAuthorizationState')({ authorization_state: { '@type': 'authorizationStateLoggingOut' } });
    }
  };
}

const a = runtime('a'), b = runtime('b'), ka = 'message/a/5', kb = 'message/b/5';
const newAgent = deferred(); agentGate = newAgent;
a.add('waiting for agent', 1); a.remove(1);
newAgent.resolve(); await settle();
assert.equal(tray.has(ka), false);
assert.equal(sent.length, 0);

const os = deferred(); publishGate = os;
a.add('already publishing', 2); await settle();
b.add('other account', 2); a.remove(2); a.add('after revoke', 3);
a.edit('edited before delivery', 3); os.resolve(); await settle();
assert.equal(tray.get(kb).wantAgent.wants[0].parameters.notifySlotId, 'b');
const first = tray.get(ka);
assert.equal(first.content.normal.text, 'edited before delivery');
assert.equal(first.wantAgent.wants[0].parameters.notifySlotId, 'a');
assert.equal(first.wantAgent.wants[0].parameters.notifyMessageId, 3);
assert.equal(first.updateOnly, false);
assert.notEqual(tray.get(kb).wantAgent.wants[0].uri, first.wantAgent.wants[0].uri);

a.remove(3, true); await settle(); assert.equal(tray.get(ka), first);
a.edit('edited in place', 3); await settle(); assert.equal(tray.get(ka).updateOnly, true);
tray.delete(ka); // Swiped away from the system tray.
a.edit('later edit', 3); a.add('same message again', 3); await settle();
assert.equal(tray.has(ka), false);
a.add('new message after dismissal', 4); await settle();
assert.equal(tray.get(ka).content.normal.text, 'new message after dismissal');

const boot = new AccountMessageNotices(publisher.restoreMessages('a'));
const a2 = runtime('a', boot);
a2.remove(4); await settle();
assert.equal(tray.has(ka), false);
assert.ok(tray.has(kb));
const block = deferred(); publishGate = block;
b.add('hold system queue', 9); await settle();
a2.add('discard this queued notification', 8); a2.read();
block.resolve(); await settle();
assert.equal(tray.has(ka), false);
a2.add('before logout', 9); await settle();
tray.set('download-card', { id: 1, label: 'download-card' });
tray.set('call/b', { id: 999001, label: 'call/b' });
tray.set('legacy:1006', { ...oldRow(1006, 'a', 1048576), groupName: 'messages_a' });
a2.logout(); a2.add('late after logout', 10); await settle();
assert.ok(tray.has('legacy:1006'), 'an uncertain old card in the same group is preserved');
assert.equal(tray.has(ka), false);
assert.ok(tray.has(kb) && tray.has('call/b') && tray.has('download-card'));
function oldRow(id, slot, msg) {
  return { id, notificationSlotType: 1, content: { normal: { title: 'old', text: 'old' } },
    wantAgent: { wants: [{ parameters: { notifySlotId: slot, notifyChatId: 5, notifyMessageId: msg } }] } };
}
const old = oldRow(1001, 'legacy', 1048576), previous = oldRow(1002, 'legacy', 2097152);
tray.set('legacy:1001', old);
tray.set('legacy:1002', previous);
tray.set('legacy:1003', oldRow(1003, 'other', 3145728));
tray.set('legacy:1004', oldRow(1004, 'legacy', 5242880)); // ID not derivable.
const legacy = runtime('legacy', new AccountMessageNotices(publisher.restoreMessages('legacy')));
legacy.remove(1048576, true); await settle(); assert.ok(tray.has('legacy:1001'));
legacy.remove(1048576); await settle(); assert.equal(tray.has('legacy:1001'), false);
assert.ok(tray.has('legacy:1002'));
legacy.add('first new version message', 3145728); await settle();
assert.equal(tray.has('legacy:1002'), false);
assert.ok(tray.has('message/legacy/5') && tray.has('legacy:1003') && tray.has('legacy:1004'));
const reused = oldRow(1010, 'reused', 10485760);
tray.set('legacy:1010', reused);
const reusedRuntime = runtime('reused', new AccountMessageNotices(publisher.restoreMessages('reused')));
await settle();
tray.set('legacy:1010', oldRow(1010, 'other', 10485760));
reusedRuntime.read(); await settle(); assert.ok(tray.has('legacy:1010'), 'ID taken over by another card is preserved');
sdk.deviceInfo.sdkApiVersion = 20;
const ambiguous = oldRow(1007, 'older-device', 7340032);
tray.set('legacy:1007', ambiguous);
const oldDevice = runtime('older-device', new AccountMessageNotices(publisher.restoreMessages('older-device')));
oldDevice.read(); await settle(); assert.ok(tray.has('legacy:1007'));
const pendingDiscovery = deferred();
const removedInbox = new AccountMessageNotices(pendingDiscovery.promise);
const removed = runtime('removed-while-restoring', removedInbox);
removed.add('obsolete', 1);
removedInbox.discard(publisher, 'removed-while-restoring');
pendingDiscovery.resolve([]); await settle();
removed.add('late update', 2); await settle();
assert.ok(!tray.has('message/removed-while-restoring/5') && tray.has(kb));
const tracked = runtime('tracked');
tracked.chat(77, '实时标题群');
tracked.add('无镜像时也要显示标题', 100, 77); await settle();
assert.equal(tray.get('message/tracked/77').content.normal.title, '实时标题群');
// whenIdle must wait until rate-limited queued publishes finish completely.
const drainGate = deferred(); publishGate = drainGate;
let drained = false;
tracked.add('排队1', 101, 77);
tracked.chat(78, '第二个群');
tracked.add('排队2', 102, 78);
const idlePromise = publisher.whenIdle().then(() => { drained = true; });
await tick();
assert.equal(drained, false, 'publisher is still busy publishing');
drainGate.resolve();
await settle();
await idlePromise;
assert.equal(drained, true);
assert.equal(tray.get('message/tracked/78').content.normal.title, '第二个群');
assert.deepEqual(errors, []);
console.log('PASS: queued/in-flight revoke/read, edits and dismissal, duplicate messages, account switch/logout, restart and scoped cancellation');
